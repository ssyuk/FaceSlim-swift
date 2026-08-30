import Foundation
@testable import FaceSlimCore

/// An in-memory image codec, so the export, preflight, and batch paths can be
/// tested without ImageIO. Files are written as a trivial container the fake can
/// read back, which is enough to prove the pipeline's own logic.
final class FakeImageCodec: ImageCodec {

    struct Stored {
        var image: Image
        var metadata: ImageMetadata
        var xmp: Data
    }

    private(set) var written: [String: Stored] = [:]
    var readableImages: [String: Image] = [:]
    var metadataByPath: [String: ImageMetadata] = [:]
    var failWrites = false
    private(set) var gifWrites: [(path: String, frameCount: Int, duration: Int)] = []

    func read(path: String) -> Image? {
        if let image = readableImages[path] { return image }
        return written[path]?.image
    }

    func readHeader(path: String) -> (width: Int, height: Int, bands: Int)? {
        guard let image = read(path: path) else { return nil }
        return (image.width, image.height, 3)
    }

    func readMetadata(path: String) -> ImageMetadata? {
        return metadataByPath[path]
    }

    func write(_ request: ImageWriteRequest) -> String? {
        if failWrites { return "fake codec configured to fail" }
        PathUtil.makeDirectories(PathUtil.dirname(request.path))
        // Touch the file so existence checks behave realistically.
        FileManager.default.createFile(atPath: request.path,
                                       contents: Data("fake-image".utf8))
        written[request.path] = Stored(image: request.image,
                                       metadata: request.metadata,
                                       xmp: request.xmpPacket)
        return nil
    }

    func writeAnimatedGIF(path: String, frames: [Image], frameDurationMilliseconds: Int) -> String? {
        gifWrites.append((path, frames.count, frameDurationMilliseconds))
        FileManager.default.createFile(atPath: path, contents: Data("GIF89a".utf8))
        return nil
    }
}

/// A synthetic video source and sink.
final class FakeVideoReader: VideoReader {
    let properties: VideoProperties
    private var frames: [Image]
    private var index = 0

    init(frames: [Image], fps: Double = 30) {
        self.frames = frames
        let first = frames.first
        self.properties = VideoProperties(width: first?.width ?? 0,
                                          height: first?.height ?? 0,
                                          fps: fps,
                                          frameCount: frames.count)
    }

    func readFrame() -> Image? {
        guard index < frames.count else { return nil }
        defer { index += 1 }
        return frames[index]
    }

    func seek(toSeconds seconds: Double) {
        index = max(0, min(frames.count, Int(seconds * properties.fps)))
    }

    var positionSeconds: Double {
        return properties.fps > 0 ? Double(index) / properties.fps : 0
    }

    func close() {}
}

final class FakeVideoWriter: VideoWriter {
    private(set) var frames: [Image] = []
    private(set) var closed = false
    let path: String

    init(path: String) {
        self.path = path
        FileManager.default.createFile(atPath: path, contents: Data("fake-video".utf8))
    }

    func write(_ frame: Image) -> Bool {
        frames.append(frame)
        return true
    }

    func close() { closed = true }
}

final class FakeMediaBackend: MediaBackend {
    var readers: [String: [Image]] = [:]
    var fps: Double = 30
    var encodeSupported = true
    var muxFailure: String?
    private(set) var writers: [FakeVideoWriter] = []

    func openReader(path: String) -> VideoReader? {
        guard let frames = readers[path] else { return nil }
        return FakeVideoReader(frames: frames, fps: fps)
    }

    func openWriter(path: String, width: Int, height: Int, fps: Double) -> VideoWriter? {
        guard encodeSupported else { return nil }
        PathUtil.makeDirectories(PathUtil.dirname(path))
        let writer = FakeVideoWriter(path: path)
        writers.append(writer)
        return writer
    }

    func canEncode(path: String, width: Int, height: Int, fps: Double) -> Bool {
        guard encodeSupported else { return false }
        return Preflight.probeWritableOutput(path).ok
    }

    func muxAudio(renderedVideo: String, audioSource: String) -> String? {
        return muxFailure
    }
}

/// A drawing backend that records calls and paints a solid block where text
/// would go, so the watermark path is exercised deterministically.
final class FakeDrawingBackend: DrawingBackend {
    private(set) var drawnText: [String] = []

    func textSize(_ text: String, scale: Double, thickness: Int) -> (width: Int, height: Int, baseline: Int) {
        return (width: Int(Double(text.count) * 10 * scale),
                height: Int(14 * scale),
                baseline: max(1, Int(4 * scale)))
    }

    func drawText(_ text: String,
                  into image: inout Image,
                  originX: Int,
                  originY: Int,
                  scale: Double,
                  thickness: Int,
                  color: (UInt8, UInt8, UInt8)) {
        drawnText.append(text)
        let metrics = textSize(text, scale: scale, thickness: thickness)
        Draw.fillRectangle(&image,
                           x0: originX, y0: originY - metrics.height,
                           x1: originX + metrics.width, y1: originY,
                           color: color)
    }
}

/// Installs fakes for the duration of a test and restores whatever was there.
struct PlatformFixture {
    let codec = FakeImageCodec()
    let media = FakeMediaBackend()
    let drawing = FakeDrawingBackend()

    private let previousCodec: ImageCodec?
    private let previousMedia: MediaBackend?
    private let previousDrawing: DrawingBackend?

    init() {
        previousCodec = Platform.imageCodec
        previousMedia = Platform.media
        previousDrawing = Platform.drawing
        Platform.imageCodec = codec
        Platform.media = media
        Platform.drawing = drawing
    }

    func restore() {
        Platform.imageCodec = previousCodec
        Platform.media = previousMedia
        Platform.drawing = previousDrawing
    }
}
