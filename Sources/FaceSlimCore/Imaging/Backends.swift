// Backends.swift — the platform seams.
//
// Everything in FaceSlimCore that needs the operating system goes through one
// of these. FaceSlimAppleKit registers implementations backed by ImageIO,
// AVFoundation, CoreGraphics/CoreText, and Vision; without them the core still
// builds and the affected features report themselves unavailable rather than
// crashing — the same posture the Python takes when an optional import fails.

import Foundation

// MARK: - Image codecs

/// Metadata carried from a source image so exports can preserve it, mirroring
/// what the Python reads out of `PIL.Image.info` and `getexif()`.
public struct ImageMetadata {
    /// Raw ICC profile bytes, copied through untouched.
    public var iccProfile: Data?
    /// EXIF tag number -> value, for the tags the pipeline rewrites (270, 305, 37510).
    public var exif: [Int: String]
    /// PNG text chunks (key -> value).
    public var pngText: [String: String]

    public init(iccProfile: Data? = nil,
                exif: [Int: String] = [:],
                pngText: [String: String] = [:]) {
        self.iccProfile = iccProfile
        self.exif = exif
        self.pngText = pngText
    }
}

/// What `save_rgb_image` needs from the platform.
public struct ImageWriteRequest {
    public var path: String
    public var image: Image
    /// Metadata to embed. Provenance is already merged in by the caller.
    public var metadata: ImageMetadata
    /// The XMP packet to embed (PNG text chunk, or a JPEG APP1 segment).
    public var xmpPacket: Data
    /// JPEG only.
    public var quality: Double
    /// JPEG only — `subsampling=1` in the Python.
    public var chromaSubsampling: Int

    public init(path: String,
                image: Image,
                metadata: ImageMetadata,
                xmpPacket: Data,
                quality: Double = 0.95,
                chromaSubsampling: Int = 1) {
        self.path = path
        self.image = image
        self.metadata = metadata
        self.xmpPacket = xmpPacket
        self.quality = quality
        self.chromaSubsampling = chromaSubsampling
    }
}

public protocol ImageCodec: AnyObject {
    /// `cv2.imread` + `cvtColor(BGR2RGB)` — nil when the file is unreadable.
    func read(path: String) -> Image?
    /// Reads dimensions and band count without decoding pixels, for preflight.
    func readHeader(path: String) -> (width: Int, height: Int, bands: Int)?
    /// Reads the metadata the export path preserves.
    func readMetadata(path: String) -> ImageMetadata?
    /// Writes an image with metadata. Returns nil on success, else a message.
    func write(_ request: ImageWriteRequest) -> String?
    /// Writes an animated GIF — the before/after comparison export.
    func writeAnimatedGIF(path: String, frames: [Image], frameDurationMilliseconds: Int) -> String?
}

// MARK: - Video

public struct VideoProperties {
    public var width: Int
    public var height: Int
    /// 0 or non-finite in the source becomes 30.0, as in the Python.
    public var fps: Double
    /// 0 when the container does not report it.
    public var frameCount: Int

    public init(width: Int, height: Int, fps: Double, frameCount: Int) {
        self.width = width
        self.height = height
        self.fps = fps
        self.frameCount = frameCount
    }

    /// `(frame_count / fps) if frame_count > 0 else None`
    public var durationSeconds: Double? {
        guard frameCount > 0, fps > 0 else { return nil }
        return Double(frameCount) / fps
    }
}

/// `cv2.VideoCapture`
public protocol VideoReader: AnyObject {
    var properties: VideoProperties { get }
    /// `cap.read()` — nil at end of stream.
    func readFrame() -> Image?
    /// `cap.set(CAP_PROP_POS_MSEC, ...)`
    func seek(toSeconds seconds: Double)
    /// `cap.get(CAP_PROP_POS_MSEC)` in seconds.
    var positionSeconds: Double { get }
    /// `cap.release()`
    func close()
}

/// `cv2.VideoWriter` with the mp4v fourcc.
public protocol VideoWriter: AnyObject {
    func write(_ frame: Image) -> Bool
    func close()
}

public protocol MediaBackend: AnyObject {
    func openReader(path: String) -> VideoReader?
    func openWriter(path: String, width: Int, height: Int, fps: Double) -> VideoWriter?
    /// Whether a writer can be opened at this size — the codec preflight probe.
    func canEncode(path: String, width: Int, height: Int, fps: Double) -> Bool
    /// The ffmpeg audio mux. Returns nil on success, else a message.
    func muxAudio(renderedVideo: String, audioSource: String) -> String?
}

// MARK: - Drawing (cosmetic only)

/// Text and overlay drawing. Mask rasterisation lives in `Draw` instead,
/// because it is pipeline state rather than decoration.
public protocol DrawingBackend: AnyObject {
    /// `cv2.getTextSize(text, FONT_HERSHEY_SIMPLEX, scale, thickness)`
    func textSize(_ text: String, scale: Double, thickness: Int) -> (width: Int, height: Int, baseline: Int)
    /// `cv2.putText(..., FONT_HERSHEY_SIMPLEX, scale, color, thickness, LINE_AA)`
    /// `origin` is the text baseline's left end, as in OpenCV.
    func drawText(_ text: String,
                  into image: inout Image,
                  originX: Int,
                  originY: Int,
                  scale: Double,
                  thickness: Int,
                  color: (UInt8, UInt8, UInt8))
}

// MARK: - Registry

/// Where the platform layer plugs itself in. `FaceSlimAppleKit.install()` sets
/// all of these; leaving them nil is a supported configuration.
public enum Platform {
    public static var imageCodec: ImageCodec?
    public static var media: MediaBackend?
    public static var drawing: DrawingBackend?

    /// True when image import/export is possible at all.
    public static var hasImageCodec: Bool { return imageCodec != nil }
    public static var hasMedia: Bool { return media != nil }

    /// Resets every backend — used by tests.
    public static func reset() {
        imageCodec = nil
        media = nil
        drawing = nil
    }
}
