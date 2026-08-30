// AVFoundationMedia.swift — video IO backed by AVFoundation.
//
// Replaces cv2.VideoCapture / cv2.VideoWriter, and the ffmpeg subprocess the
// Python shells out to for the audio mux. AVFoundation can copy the source
// audio track directly, so no external binary is required.

import Foundation
import FaceSlimCore

#if canImport(AVFoundation) && canImport(CoreVideo) && canImport(CoreGraphics)
import AVFoundation
import CoreVideo
import CoreGraphics

// MARK: - Pixel buffer bridging

enum PixelBufferBridge {

    static func makeImage(from pixelBuffer: CVPixelBuffer) -> Image? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)

        // AVFoundation is configured for BGRA below, so unswizzle here.
        var image = Image(width: width, height: height)
        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                let source = row + x * 4
                let destination = (y * width + x) * Image.channels
                image.data[destination] = bytes[source + 2]      // R
                image.data[destination + 1] = bytes[source + 1]  // G
                image.data[destination + 2] = bytes[source]      // B
            }
        }
        return image
    }

    static func makePixelBuffer(from image: Image, pool: CVPixelBufferPool?) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        if let pool = pool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer)
        } else {
            let attributes: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true
            ]
            CVPixelBufferCreate(nil, image.width, image.height,
                                kCVPixelFormatType_32BGRA,
                                attributes as CFDictionary,
                                &pixelBuffer)
        }
        guard let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let width = min(image.width, CVPixelBufferGetWidth(buffer))
        let height = min(image.height, CVPixelBufferGetHeight(buffer))

        for y in 0..<height {
            let row = y * bytesPerRow
            for x in 0..<width {
                let source = (y * image.width + x) * Image.channels
                let destination = row + x * 4
                bytes[destination] = image.data[source + 2]      // B
                bytes[destination + 1] = image.data[source + 1]  // G
                bytes[destination + 2] = image.data[source]      // R
                bytes[destination + 3] = 255
            }
        }
        return buffer
    }
}

// MARK: - Reader

final class AVFoundationVideoReader: VideoReader {

    let properties: VideoProperties
    private let asset: AVAsset
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var frameIndex = 0

    init?(path: String) {
        let url = URL(fileURLWithPath: path)
        let asset = AVAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else { return nil }
        self.asset = asset

        let size = track.naturalSize.applying(track.preferredTransform)
        let width = Int(abs(size.width).rounded())
        let height = Int(abs(size.height).rounded())
        var fps = Double(track.nominalFrameRate)
        if fps <= 0 || !fps.isFinite { fps = 30.0 }
        let duration = CMTimeGetSeconds(asset.duration)
        let frameCount = (duration.isFinite && duration > 0) ? Int((duration * fps).rounded()) : 0

        self.properties = VideoProperties(width: width, height: height,
                                          fps: fps, frameCount: frameCount)
        if !startReading(from: .zero) { return nil }
    }

    @discardableResult
    private func startReading(from time: CMTime) -> Bool {
        reader?.cancelReading()
        guard let track = asset.tracks(withMediaType: .video).first,
              let newReader = try? AVAssetReader(asset: asset) else {
            return false
        }
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let newOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        newOutput.alwaysCopiesSampleData = false
        guard newReader.canAdd(newOutput) else { return false }
        newReader.add(newOutput)
        if time != .zero {
            newReader.timeRange = CMTimeRange(start: time, duration: .positiveInfinity)
        }
        guard newReader.startReading() else { return false }
        reader = newReader
        output = newOutput
        return true
    }

    func readFrame() -> Image? {
        guard let output = output,
              let sample = output.copyNextSampleBuffer(),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else {
            return nil
        }
        frameIndex += 1
        return PixelBufferBridge.makeImage(from: pixelBuffer)
    }

    func seek(toSeconds seconds: Double) {
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        if startReading(from: time) {
            frameIndex = Int(max(0, seconds) * properties.fps)
        }
    }

    var positionSeconds: Double {
        return properties.fps > 0 ? Double(frameIndex) / properties.fps : 0
    }

    func close() {
        reader?.cancelReading()
        reader = nil
        output = nil
    }
}

// MARK: - Writer

final class AVFoundationVideoWriter: VideoWriter {

    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let fps: Double
    private var frameIndex = 0
    private var started = false

    init?(path: String, width: Int, height: Int, fps: Double) {
        if width <= 0 || height <= 0 { return nil }
        PathUtil.removeQuietly(path)
        PathUtil.makeDirectories(PathUtil.dirname(path))

        guard let writer = try? AVAssetWriter(outputURL: URL(fileURLWithPath: path),
                                              fileType: .mp4) else {
            return nil
        }
        self.writer = writer
        self.fps = fps > 0 ? fps : 30

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false

        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                       sourcePixelBufferAttributes: attributes)
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        started = true
    }

    func write(_ frame: Image) -> Bool {
        guard started else { return false }
        // The adaptor consumes frames faster than it accepts them when the
        // encoder is busy; spinning here keeps the writer fed without dropping.
        while !input.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.002)
        }
        guard let buffer = PixelBufferBridge.makePixelBuffer(from: frame,
                                                             pool: adaptor.pixelBufferPool) else {
            return false
        }
        let time = CMTime(value: CMTimeValue(frameIndex), timescale: CMTimeScale(fps.rounded()))
        let ok = adaptor.append(buffer, withPresentationTime: time)
        frameIndex += 1
        return ok
    }

    func close() {
        guard started else { return }
        started = false
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()
    }
}

// MARK: - Backend

final class AVFoundationMedia: MediaBackend {

    func openReader(path: String) -> VideoReader? {
        return AVFoundationVideoReader(path: path)
    }

    func openWriter(path: String, width: Int, height: Int, fps: Double) -> VideoWriter? {
        return AVFoundationVideoWriter(path: path, width: width, height: height, fps: fps)
    }

    /// `_probe_video_writer` — the Python opens a throwaway writer to see
    /// whether the codec is usable. Here the output path is checked and the
    /// dimensions validated; H.264 is always present on Apple platforms.
    func canEncode(path: String, width: Int, height: Int, fps: Double) -> Bool {
        if width <= 0 || height <= 0 { return false }
        return Preflight.probeWritableOutput(path).ok
    }

    /// Replaces the ffmpeg subprocess: copies the rendered video track and the
    /// source audio track into a new file, then swaps it in.
    func muxAudio(renderedVideo: String, audioSource: String) -> String? {
        let videoAsset = AVAsset(url: URL(fileURLWithPath: renderedVideo))
        let audioAsset = AVAsset(url: URL(fileURLWithPath: audioSource))

        guard let videoTrack = videoAsset.tracks(withMediaType: .video).first else {
            return "No video track in the rendered file"
        }
        guard let audioTrack = audioAsset.tracks(withMediaType: .audio).first else {
            // `-map 1:a:0?` — the trailing '?' makes audio optional, so a source
            // with no audio is a success, not a failure.
            return nil
        }

        let composition = AVMutableComposition()
        guard let videoComposition = composition.addMutableTrack(
                withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioComposition = composition.addMutableTrack(
                withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return "Cannot build the mux composition"
        }

        // `-shortest`
        let duration = min(videoAsset.duration, audioAsset.duration)
        let range = CMTimeRange(start: .zero, duration: duration)
        do {
            try videoComposition.insertTimeRange(range, of: videoTrack, at: .zero)
            try audioComposition.insertTimeRange(range, of: audioTrack, at: .zero)
        } catch {
            return "Cannot assemble the mux composition: \(error)"
        }

        let temporary = PathUtil.splitext(renderedVideo).root + "_mux"
            + PathUtil.splitext(renderedVideo).ext
        PathUtil.removeQuietly(temporary)

        guard let session = AVAssetExportSession(asset: composition,
                                                 presetName: AVAssetExportPresetPassthrough) else {
            return "Cannot create an export session"
        }
        session.outputURL = URL(fileURLWithPath: temporary)
        session.outputFileType = .mp4

        let semaphore = DispatchSemaphore(value: 0)
        session.exportAsynchronously { semaphore.signal() }
        semaphore.wait()

        if session.status != .completed {
            PathUtil.removeQuietly(temporary)
            return "Audio mux export failed: \(session.error?.localizedDescription ?? "unknown")"
        }
        do {
            PathUtil.removeQuietly(renderedVideo)
            try FileManager.default.moveItem(atPath: temporary, toPath: renderedVideo)
        } catch {
            PathUtil.removeQuietly(temporary)
            return "Cannot replace the rendered video: \(error)"
        }
        return nil
    }
}
#endif
