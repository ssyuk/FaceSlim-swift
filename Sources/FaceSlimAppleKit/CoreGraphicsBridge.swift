// CoreGraphicsBridge.swift — RGB8 <-> CGImage, and the text drawing backend.

import Foundation
import FaceSlimCore

#if canImport(CoreGraphics)
import CoreGraphics

public enum CoreGraphicsBridge {

    /// `Image` is tightly packed RGB; CoreGraphics wants a 4-byte-aligned
    /// context, so this goes through RGBA and drops the alpha on the way back.
    public static func makeCGImage(from image: Image) -> CGImage? {
        if image.isEmpty { return nil }
        let width = image.width
        let height = image.height
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for pixel in 0..<(width * height) {
            let source = pixel * Image.channels
            let destination = pixel * 4
            rgba[destination] = image.data[source]
            rgba[destination + 1] = image.data[source + 1]
            rgba[destination + 2] = image.data[source + 2]
            rgba[destination + 3] = 255
        }

        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        return CGImage(width: width,
                       height: height,
                       bitsPerComponent: 8,
                       bitsPerPixel: 32,
                       bytesPerRow: width * 4,
                       space: colorSpace,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider,
                       decode: nil,
                       shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    /// Decodes any CGImage into the packed RGB the pipeline expects.
    public static func makeImage(from cgImage: CGImage) -> Image? {
        let width = cgImage.width
        let height = cgImage.height
        if width <= 0 || height <= 0 { return nil }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)

        let drawn: Bool = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: colorSpace,
                                          bitmapInfo: bitmapInfo.rawValue) else {
                return false
            }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        if !drawn { return nil }

        var image = Image(width: width, height: height)
        for pixel in 0..<(width * height) {
            let source = pixel * 4
            let destination = pixel * Image.channels
            image.data[destination] = rgba[source]
            image.data[destination + 1] = rgba[source + 1]
            image.data[destination + 2] = rgba[source + 2]
        }
        return image
    }
}
#endif

#if canImport(CoreGraphics) && canImport(CoreText)
import CoreText

/// `cv2.putText` with FONT_HERSHEY_SIMPLEX, rendered with CoreText instead.
///
/// Hershey is a stroke font from the 1960s that OpenCV embeds; reimplementing
/// it would add hundreds of lines of glyph data to draw two short labels. The
/// system font is used instead, with the scale mapped so the rendered size
/// matches OpenCV closely enough for the badge and overlay text.
final class CoreGraphicsDrawing: DrawingBackend {

    /// OpenCV's FONT_HERSHEY_SIMPLEX is about 22px tall at scale 1.0.
    private static let pointsPerScaleUnit: CGFloat = 22.0

    private func font(scale: Double) -> CTFont {
        return CTFontCreateWithName("Helvetica-Bold" as CFString,
                                    CGFloat(scale) * Self.pointsPerScaleUnit,
                                    nil)
    }

    private func line(_ text: String, scale: Double) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font(scale: scale)
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        return CTLineCreateWithAttributedString(attributed)
    }

    func textSize(_ text: String, scale: Double, thickness: Int) -> (width: Int, height: Int, baseline: Int) {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line(text, scale: scale), &ascent, &descent, &leading)
        // OpenCV reports the height above the baseline and the baseline drop
        // separately, which is what callers position against.
        return (width: Int(width.rounded()),
                height: Int(ascent.rounded()),
                baseline: max(1, Int(descent.rounded())))
    }

    func drawText(_ text: String,
                  into image: inout Image,
                  originX: Int,
                  originY: Int,
                  scale: Double,
                  thickness: Int,
                  color: (UInt8, UInt8, UInt8)) {
        let width = image.width
        let height = image.height
        if width <= 0 || height <= 0 { return }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for pixel in 0..<(width * height) {
            let source = pixel * Image.channels
            let destination = pixel * 4
            rgba[destination] = image.data[source]
            rgba[destination + 1] = image.data[source + 1]
            rgba[destination + 2] = image.data[source + 2]
            rgba[destination + 3] = 255
        }

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)

        rgba.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress,
                                          width: width,
                                          height: height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: width * 4,
                                          space: colorSpace,
                                          bitmapInfo: bitmapInfo.rawValue) else {
                return
            }
            // OpenCV's origin is top-left with y growing down; CoreGraphics is
            // bottom-left with y growing up.
            context.textMatrix = .identity
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)

            let foreground = CGColor(red: CGFloat(color.0) / 255.0,
                                     green: CGFloat(color.1) / 255.0,
                                     blue: CGFloat(color.2) / 255.0,
                                     alpha: 1.0)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font(scale: scale),
                .foregroundColor: foreground
            ]
            let attributed = NSAttributedString(string: text, attributes: attributes)
            let textLine = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: CGFloat(originX), y: CGFloat(originY))
            CTLineDraw(textLine, context)
        }

        for pixel in 0..<(width * height) {
            let source = pixel * 4
            let destination = pixel * Image.channels
            image.data[destination] = rgba[source]
            image.data[destination + 1] = rgba[source + 1]
            image.data[destination + 2] = rgba[source + 2]
        }
    }
}
#endif
