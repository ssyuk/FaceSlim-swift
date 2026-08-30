// ImageIOCodec.swift — the image codec backed by ImageIO.
//
// Replaces the Pillow half of `save_rgb_image`: reads pixels and metadata,
// writes PNG/JPEG/TIFF/WebP with EXIF, ICC, and PNG text chunks preserved, and
// writes the animated GIF the before/after export produces.
//
// XMP for JPEG is deliberately NOT written here — FaceSlimCore appends the APP1
// segment itself, because that is what the Python does and the byte layout is
// covered by tests.

import Foundation
import FaceSlimCore

#if canImport(ImageIO) && canImport(CoreGraphics)
import ImageIO
import CoreGraphics
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

final class ImageIOCodec: ImageCodec {

    // MARK: - Reading

    func read(path: String) -> Image? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return CoreGraphicsBridge.makeImage(from: cgImage)
    }

    /// Reads dimensions without decoding pixels — preflight only needs the header.
    func readHeader(path: String) -> (width: Int, height: Int, bands: Int)? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any] else {
            return nil
        }
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        // `len(image.getbands()) or 3`
        let hasAlpha = (properties[kCGImagePropertyHasAlpha] as? Bool) ?? false
        return (width, height, hasAlpha ? 4 : 3)
    }

    func readMetadata(path: String) -> ImageMetadata? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any] else {
            return nil
        }

        var metadata = ImageMetadata()
        if let profile = properties[kCGImagePropertyProfileName] as? Data {
            metadata.iccProfile = profile
        }
        if let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let comment = exif[kCGImagePropertyExifUserComment] as? String {
                metadata.exif[Provenance.exifUserComment] = comment
            }
        }
        if let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            if let software = tiff[kCGImagePropertyTIFFSoftware] as? String {
                metadata.exif[Provenance.exifSoftware] = software
            }
            if let description = tiff[kCGImagePropertyTIFFImageDescription] as? String {
                metadata.exif[Provenance.exifImageDescription] = description
            }
        }
        if let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
            for (key, value) in png {
                if let text = value as? String {
                    metadata.pngText[key as String] = text
                }
            }
        }
        return metadata
    }

    // MARK: - Writing

    private func destinationType(for ext: String) -> CFString {
        switch ext {
        case ".jpg", ".jpeg": return "public.jpeg" as CFString
        case ".tif", ".tiff": return "public.tiff" as CFString
        case ".webp": return "org.webmproject.webp" as CFString
        case ".bmp": return "com.microsoft.bmp" as CFString
        case ".gif": return "com.compuserve.gif" as CFString
        default: return "public.png" as CFString
        }
    }

    func write(_ request: ImageWriteRequest) -> String? {
        guard let cgImage = CoreGraphicsBridge.makeCGImage(from: request.image) else {
            return "Cannot build a CGImage for \(request.path)"
        }
        PathUtil.makeDirectories(PathUtil.dirname(request.path))

        let ext = PathUtil.ext(request.path)
        let type = destinationType(for: ext)
        guard let destination = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: request.path) as CFURL, type, 1, nil) else {
            return "Cannot create an image destination for \(request.path)"
        }

        var properties: [CFString: Any] = [:]
        if ext == ".jpg" || ext == ".jpeg" {
            properties[kCGImageDestinationLossyCompressionQuality] = request.quality
        }
        if let profile = request.metadata.iccProfile {
            properties[kCGImagePropertyProfileName] = profile
        }

        // EXIF/TIFF tags.
        if !request.metadata.exif.isEmpty {
            var tiff: [CFString: Any] = [:]
            var exif: [CFString: Any] = [:]
            if let software = request.metadata.exif[Provenance.exifSoftware] {
                tiff[kCGImagePropertyTIFFSoftware] = software
            }
            if let description = request.metadata.exif[Provenance.exifImageDescription] {
                tiff[kCGImagePropertyTIFFImageDescription] = description
            }
            if let comment = request.metadata.exif[Provenance.exifUserComment] {
                exif[kCGImagePropertyExifUserComment] = comment
            }
            if !tiff.isEmpty { properties[kCGImagePropertyTIFFDictionary] = tiff }
            if !exif.isEmpty { properties[kCGImagePropertyExifDictionary] = exif }
        }

        // PNG text chunks, including the XMP packet.
        if !request.metadata.pngText.isEmpty {
            var png: [CFString: Any] = [:]
            for (key, value) in request.metadata.pngText {
                png[key as CFString] = value
            }
            properties[kCGImagePropertyPNGDictionary] = png
        }

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        if !CGImageDestinationFinalize(destination) {
            return "Failed to write \(request.path)"
        }
        return nil
    }

    func writeAnimatedGIF(path: String, frames: [Image], frameDurationMilliseconds: Int) -> String? {
        if frames.isEmpty { return "No frames to write" }
        PathUtil.makeDirectories(PathUtil.dirname(path))

        guard let destination = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL,
            "com.compuserve.gif" as CFString,
            frames.count, nil) else {
            return "Cannot create a GIF destination for \(path)"
        }

        // `loop=0` — loop forever.
        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        let frameProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: Double(frameDurationMilliseconds) / 1000.0
            ]
        ]
        for frame in frames {
            guard let cgImage = CoreGraphicsBridge.makeCGImage(from: frame) else {
                return "Cannot build a CGImage for a GIF frame"
            }
            CGImageDestinationAddImage(destination, cgImage, frameProperties as CFDictionary)
        }
        if !CGImageDestinationFinalize(destination) {
            return "Failed to write \(path)"
        }
        return nil
    }
}
#endif
