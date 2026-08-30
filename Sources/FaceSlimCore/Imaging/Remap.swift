// Remap.swift — `cv2.remap`.
//
// Two call shapes exist in the pipeline:
//   * the CPU TPS warp — INTER_CUBIC with BORDER_REFLECT_101
//   * optical-flow displacement propagation — INTER_LINEAR with BORDER_REPLICATE
//
// Maps are absolute source coordinates in float32, matching `cv2.remap(src,
// map_x, map_y, ...)`.

import Foundation

public enum Remap {

    /// OpenCV does not interpolate at the exact float coordinate. `remap`
    /// converts the maps to fixed point first (`INTER_BITS = 5`), so the
    /// fractional part is snapped to a multiple of 1/32 and the interpolation
    /// coefficients come from a 32-entry table. Skipping this quantisation
    /// leaves a visible few-level bias on warped pixels.
    static let interBits = 5
    static let interTabSize = 1 << interBits   // 32

    /// Splits a map coordinate into (integer base, quantised fraction) the way
    /// `cv::remap` does.
    @inline(__always)
    static func quantize(_ coordinate: Float) -> (base: Int, fraction: Float) {
        // cvRound is round-half-to-even.
        let fixed = Int((Double(coordinate) * Double(interTabSize)).rounded(.toNearestOrEven))
        let base = fixed >> interBits
        let fractionIndex = fixed & (interTabSize - 1)
        return (base, Float(fractionIndex) / Float(interTabSize))
    }

    /// Remaps an 8-bit RGB image.
    public static func remap(_ image: Image,
                             mapX: FloatImage,
                             mapY: FloatImage,
                             interpolation: Interpolation,
                             border: BorderMode) -> Image {
        precondition(mapX.width == mapY.width && mapX.height == mapY.height,
                     "remap maps must share a shape")
        if image.isEmpty { return image }

        var out = Image(width: mapX.width, height: mapX.height)
        for y in 0..<mapX.height {
            for x in 0..<mapX.width {
                let sourceX = mapX[x, y]
                let sourceY = mapY[x, y]
                let destination = (y * out.width + x) * Image.channels
                switch interpolation {
                case .nearest:
                    let sx = Int(sourceX.rounded())
                    let sy = Int(sourceY.rounded())
                    for channel in 0..<Image.channels {
                        out.data[destination + channel] =
                            image.sample(x: sx, y: sy, channel: channel, border: border)
                    }
                case .linear, .area:
                    let sample = bilinearSample(image, x: sourceX, y: sourceY, border: border)
                    out.data[destination] = clampToByte(sample.0)
                    out.data[destination + 1] = clampToByte(sample.1)
                    out.data[destination + 2] = clampToByte(sample.2)
                case .cubic:
                    let sample = bicubicSample(image, x: sourceX, y: sourceY, border: border)
                    out.data[destination] = clampToByte(sample.0)
                    out.data[destination + 1] = clampToByte(sample.1)
                    out.data[destination + 2] = clampToByte(sample.2)
                }
            }
        }
        return out
    }

    /// Remaps a float plane — used to carry the cached displacement field
    /// through the optical-flow propagator.
    public static func remap(_ plane: FloatImage,
                             mapX: FloatImage,
                             mapY: FloatImage,
                             interpolation: Interpolation,
                             border: BorderMode) -> FloatImage {
        var out = FloatImage(width: mapX.width, height: mapX.height)
        for y in 0..<mapX.height {
            for x in 0..<mapX.width {
                let sourceX = mapX[x, y]
                let sourceY = mapY[x, y]
                if interpolation == .nearest {
                    out[x, y] = plane.sample(x: Int(sourceX.rounded()),
                                             y: Int(sourceY.rounded()),
                                             border: border)
                } else {
                    let x0 = Int(sourceX.rounded(.down))
                    let y0 = Int(sourceY.rounded(.down))
                    let fx = sourceX - Float(x0)
                    let fy = sourceY - Float(y0)
                    let p00 = plane.sample(x: x0, y: y0, border: border)
                    let p10 = plane.sample(x: x0 + 1, y: y0, border: border)
                    let p01 = plane.sample(x: x0, y: y0 + 1, border: border)
                    let p11 = plane.sample(x: x0 + 1, y: y0 + 1, border: border)
                    let top = p00 + (p10 - p00) * fx
                    let bottom = p01 + (p11 - p01) * fx
                    out[x, y] = top + (bottom - top) * fy
                }
            }
        }
        return out
    }

    // MARK: - Samplers

    @inline(__always)
    static func bilinearSample(_ image: Image,
                               x: Float,
                               y: Float,
                               border: BorderMode) -> (Float, Float, Float) {
        let (x0, fx) = quantize(x)
        let (y0, fy) = quantize(y)

        var result: [Float] = [0, 0, 0]
        for channel in 0..<Image.channels {
            let p00 = Float(image.sample(x: x0, y: y0, channel: channel, border: border))
            let p10 = Float(image.sample(x: x0 + 1, y: y0, channel: channel, border: border))
            let p01 = Float(image.sample(x: x0, y: y0 + 1, channel: channel, border: border))
            let p11 = Float(image.sample(x: x0 + 1, y: y0 + 1, channel: channel, border: border))
            let top = p00 + (p10 - p00) * fx
            let bottom = p01 + (p11 - p01) * fx
            result[channel] = top + (bottom - top) * fy
        }
        return (result[0], result[1], result[2])
    }

    @inline(__always)
    static func bicubicSample(_ image: Image,
                              x: Float,
                              y: Float,
                              border: BorderMode) -> (Float, Float, Float) {
        let (x0, fx) = quantize(x)
        let (y0, fy) = quantize(y)
        let cx = Resize.cubicCoefficients(fx)
        let cy = Resize.cubicCoefficients(fy)
        let xWeights = [cx.0, cx.1, cx.2, cx.3]
        let yWeights = [cy.0, cy.1, cy.2, cy.3]

        var result: [Float] = [0, 0, 0]
        for channel in 0..<Image.channels {
            var total: Float = 0
            for row in 0..<4 {
                var rowTotal: Float = 0
                for column in 0..<4 {
                    let value = Float(image.sample(x: x0 - 1 + column,
                                                   y: y0 - 1 + row,
                                                   channel: channel,
                                                   border: border))
                    rowTotal += xWeights[column] * value
                }
                total += yWeights[row] * rowTotal
            }
            result[channel] = total
        }
        return (result[0], result[1], result[2])
    }

    // MARK: - Identity maps

    /// `np.mgrid[0:h, 0:w]` producing the (mx, my) pair the warp starts from.
    public static func identityMaps(width: Int, height: Int) -> (x: FloatImage, y: FloatImage) {
        var mapX = FloatImage(width: width, height: height)
        var mapY = FloatImage(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                mapX[x, y] = Float(x)
                mapY[x, y] = Float(y)
            }
        }
        return (mapX, mapY)
    }
}
