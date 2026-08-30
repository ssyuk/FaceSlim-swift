// FxImageTileBridge.swift — FxImageTile <-> Image.
//
// FxPlug 4 hands frames over as IOSurface-backed tiles. The pipeline works on
// packed 8-bit RGB, so this converts in both directions.
//
// Note the vertical flip: FxPlug tiles are bottom-up (row 0 is the bottom of
// the image), while `Image` is top-down like every other buffer in the port.
// Getting this wrong renders an upside-down frame that still looks plausible in
// a thumbnail, so it is done in one place.

import Foundation
import FaceSlimCore

#if canImport(FxPlug)
import FxPlug
import Metal
import CoreVideo

enum FxImageTileBridge {

    enum BridgeError: Error, CustomStringConvertible {
        case noTexture
        case unsupportedFormat(String)

        var description: String {
            switch self {
            case .noTexture: return "FxImageTile has no Metal texture"
            case .unsupportedFormat(let detail): return "Unsupported tile format: \(detail)"
            }
        }
    }

    /// Reads a tile into a packed RGB image.
    static func makeImage(from tile: FxImageTile) -> Image? {
        guard let texture = tile.metalTexture else { return nil }
        let width = texture.width
        let height = texture.height
        if width <= 0 || height <= 0 { return nil }

        // FxPlug delivers float16 or 8-bit BGRA depending on the project's
        // colour depth; both are read through a byte buffer and normalised.
        switch texture.pixelFormat {
        case .bgra8Unorm, .bgra8Unorm_srgb:
            var raw = [UInt8](repeating: 0, count: width * height * 4)
            raw.withUnsafeMutableBytes { buffer in
                texture.getBytes(buffer.baseAddress!,
                                 bytesPerRow: width * 4,
                                 from: MTLRegionMake2D(0, 0, width, height),
                                 mipmapLevel: 0)
            }
            var image = Image(width: width, height: height)
            for y in 0..<height {
                // Flip: tile row 0 is the bottom of the image.
                let sourceRow = (height - 1 - y) * width * 4
                let destinationRow = y * width * Image.channels
                for x in 0..<width {
                    let source = sourceRow + x * 4
                    let destination = destinationRow + x * Image.channels
                    image.data[destination] = raw[source + 2]      // R
                    image.data[destination + 1] = raw[source + 1]  // G
                    image.data[destination + 2] = raw[source]      // B
                }
            }
            return image

        case .rgba16Float:
            var raw = [UInt16](repeating: 0, count: width * height * 4)
            raw.withUnsafeMutableBytes { buffer in
                texture.getBytes(buffer.baseAddress!,
                                 bytesPerRow: width * 8,
                                 from: MTLRegionMake2D(0, 0, width, height),
                                 mipmapLevel: 0)
            }
            var image = Image(width: width, height: height)
            for y in 0..<height {
                let sourceRow = (height - 1 - y) * width * 4
                let destinationRow = y * width * Image.channels
                for x in 0..<width {
                    let source = sourceRow + x * 4
                    let destination = destinationRow + x * Image.channels
                    image.data[destination] = clampToByte(float16ToFloat(raw[source]) * 255)
                    image.data[destination + 1] = clampToByte(float16ToFloat(raw[source + 1]) * 255)
                    image.data[destination + 2] = clampToByte(float16ToFloat(raw[source + 2]) * 255)
                }
            }
            return image

        default:
            return nil
        }
    }

    /// Writes a packed RGB image back into a tile.
    static func write(_ image: Image, to tile: FxImageTile) throws {
        guard let texture = tile.metalTexture else { throw BridgeError.noTexture }
        let width = min(image.width, texture.width)
        let height = min(image.height, texture.height)
        if width <= 0 || height <= 0 { return }

        switch texture.pixelFormat {
        case .bgra8Unorm, .bgra8Unorm_srgb:
            var raw = [UInt8](repeating: 255, count: texture.width * texture.height * 4)
            for y in 0..<height {
                let destinationRow = (texture.height - 1 - y) * texture.width * 4
                let sourceRow = y * image.width * Image.channels
                for x in 0..<width {
                    let source = sourceRow + x * Image.channels
                    let destination = destinationRow + x * 4
                    raw[destination] = image.data[source + 2]      // B
                    raw[destination + 1] = image.data[source + 1]  // G
                    raw[destination + 2] = image.data[source]      // R
                    raw[destination + 3] = 255
                }
            }
            raw.withUnsafeBytes { buffer in
                texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height),
                                mipmapLevel: 0,
                                withBytes: buffer.baseAddress!,
                                bytesPerRow: texture.width * 4)
            }

        case .rgba16Float:
            var raw = [UInt16](repeating: floatToFloat16(1.0),
                               count: texture.width * texture.height * 4)
            for y in 0..<height {
                let destinationRow = (texture.height - 1 - y) * texture.width * 4
                let sourceRow = y * image.width * Image.channels
                for x in 0..<width {
                    let source = sourceRow + x * Image.channels
                    let destination = destinationRow + x * 4
                    raw[destination] = floatToFloat16(Float(image.data[source]) / 255)
                    raw[destination + 1] = floatToFloat16(Float(image.data[source + 1]) / 255)
                    raw[destination + 2] = floatToFloat16(Float(image.data[source + 2]) / 255)
                    raw[destination + 3] = floatToFloat16(1.0)
                }
            }
            raw.withUnsafeBytes { buffer in
                texture.replace(region: MTLRegionMake2D(0, 0, texture.width, texture.height),
                                mipmapLevel: 0,
                                withBytes: buffer.baseAddress!,
                                bytesPerRow: texture.width * 8)
            }

        default:
            throw BridgeError.unsupportedFormat("\(texture.pixelFormat.rawValue)")
        }
    }

    /// Straight passthrough for the "nothing enabled" case.
    static func copy(from source: FxImageTile, to destination: FxImageTile) throws {
        guard let image = makeImage(from: source) else { throw BridgeError.noTexture }
        try write(image, to: destination)
    }

    // MARK: - Half-float

    private static func float16ToFloat(_ value: UInt16) -> Float {
        let sign = Float((value >> 15) & 1) == 0 ? Float(1) : Float(-1)
        let exponent = Int((value >> 10) & 0x1F)
        let mantissa = Int(value & 0x3FF)
        if exponent == 0 {
            return sign * Float(mantissa) * exp2(Float(-24))
        }
        if exponent == 0x1F {
            return mantissa == 0 ? sign * Float.infinity : Float.nan
        }
        return sign * (1 + Float(mantissa) / 1024) * exp2(Float(exponent - 15))
    }

    private static func floatToFloat16(_ value: Float) -> UInt16 {
        if value.isNaN { return 0x7E00 }
        let clamped = max(-65504, min(65504, value))
        if clamped == 0 { return clamped.sign == .minus ? 0x8000 : 0 }

        let sign: UInt16 = clamped < 0 ? 0x8000 : 0
        let magnitude = abs(clamped)
        let exponent = Int(floor(log2(magnitude)))
        if exponent < -14 {
            // Subnormal.
            let mantissa = UInt16((magnitude / exp2(Float(-24))).rounded())
            return sign | mantissa
        }
        let biased = UInt16(exponent + 15)
        let fraction = magnitude / exp2(Float(exponent)) - 1
        let mantissa = UInt16((fraction * 1024).rounded()) & 0x3FF
        return sign | (biased << 10) | mantissa
    }
}
#endif
