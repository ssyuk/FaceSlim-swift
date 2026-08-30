// Resize.swift — the four `cv2.resize` interpolation modes the pipeline uses.
//
// Source-coordinate conventions follow OpenCV exactly:
//   NEAREST : sx = floor(dx * srcW / dstW)          (no half-pixel shift —
//             this is an OpenCV quirk and differs from PIL)
//   LINEAR  : fx = (dx + 0.5) * scale - 0.5, clamped to the edge
//   CUBIC   : same mapping as LINEAR, 4-tap Catmull-Rom with A = -0.75
//   AREA    : exact box average over [dx*scale, (dx+1)*scale)
//
// Out-of-range taps replicate the edge, matching how `resize` builds its
// coefficient tables. `remap` uses a different border rule and lives in
// Remap.swift.

import Foundation

public enum Interpolation {
    case nearest
    case linear
    case area
    case cubic
}

public enum Resize {

    /// OpenCV's cubic coefficients (`interpolateCubic`, A = -0.75).
    @inline(__always)
    static func cubicCoefficients(_ x: Float) -> (Float, Float, Float, Float) {
        let a: Float = -0.75
        let c0 = ((a * (x + 1) - 5 * a) * (x + 1) + 8 * a) * (x + 1) - 4 * a
        let c1 = ((a + 2) * x - (a + 3)) * x * x + 1
        let c2 = ((a + 2) * (1 - x) - (a + 3)) * (1 - x) * (1 - x) + 1
        let c3 = 1 - c0 - c1 - c2
        return (c0, c1, c2, c3)
    }

    @inline(__always)
    private static func clampIndex(_ index: Int, _ extent: Int) -> Int {
        if index < 0 { return 0 }
        if index >= extent { return extent - 1 }
        return index
    }

    // MARK: - RGB

    public static func resize(_ image: Image,
                              width: Int,
                              height: Int,
                              interpolation: Interpolation) -> Image {
        if width <= 0 || height <= 0 { return Image(width: 0, height: 0, data: []) }
        if image.isEmpty { return Image(width: width, height: height) }
        if image.width == width && image.height == height { return image }

        switch interpolation {
        case .nearest:
            return resizeNearest(image, width: width, height: height)
        case .linear:
            return resizeSeparable(image, width: width, height: height, cubic: false)
        case .cubic:
            return resizeSeparable(image, width: width, height: height, cubic: true)
        case .area:
            // The box filter is applied per axis and needs no special case for
            // upscaling: when scale < 1 the destination cell falls inside a
            // single source pixel, so the span collapses to one tap of weight 1
            // and the result is nearest-neighbour — which is exactly what
            // OpenCV produces for an INTER_AREA upscale.
            return resizeArea(image, width: width, height: height)
        }
    }

    private static func resizeNearest(_ image: Image, width: Int, height: Int) -> Image {
        var out = Image(width: width, height: height)
        let scaleX = Double(image.width) / Double(width)
        let scaleY = Double(image.height) / Double(height)
        var xOffsets = [Int](repeating: 0, count: width)
        for dx in 0..<width {
            xOffsets[dx] = min(Int((Double(dx) * scaleX).rounded(.down)), image.width - 1)
        }
        for dy in 0..<height {
            let sy = min(Int((Double(dy) * scaleY).rounded(.down)), image.height - 1)
            let sourceRow = sy * image.width * Image.channels
            let destinationRow = dy * width * Image.channels
            for dx in 0..<width {
                let source = sourceRow + xOffsets[dx] * Image.channels
                let destination = destinationRow + dx * Image.channels
                out.data[destination] = image.data[source]
                out.data[destination + 1] = image.data[source + 1]
                out.data[destination + 2] = image.data[source + 2]
            }
        }
        return out
    }

    /// Shared bilinear / bicubic path: build 1-D tap tables, then run
    /// horizontally into a float scratch buffer and vertically out of it.
    private static func resizeSeparable(_ image: Image,
                                        width: Int,
                                        height: Int,
                                        cubic: Bool) -> Image {
        let taps = cubic ? 4 : 2
        let (xIndices, xWeights) = axisTaps(sourceExtent: image.width,
                                            destinationExtent: width,
                                            cubic: cubic)
        let (yIndices, yWeights) = axisTaps(sourceExtent: image.height,
                                            destinationExtent: height,
                                            cubic: cubic)

        // Horizontal pass: rows of the source, resampled to the output width.
        var horizontal = [Float](repeating: 0, count: image.height * width * Image.channels)
        for sy in 0..<image.height {
            let sourceRow = sy * image.width * Image.channels
            let destinationRow = sy * width * Image.channels
            for dx in 0..<width {
                let tapBase = dx * taps
                var r: Float = 0, g: Float = 0, b: Float = 0
                for k in 0..<taps {
                    let weight = xWeights[tapBase + k]
                    if weight == 0 { continue }
                    let source = sourceRow + xIndices[tapBase + k] * Image.channels
                    r += weight * Float(image.data[source])
                    g += weight * Float(image.data[source + 1])
                    b += weight * Float(image.data[source + 2])
                }
                let destination = destinationRow + dx * Image.channels
                horizontal[destination] = r
                horizontal[destination + 1] = g
                horizontal[destination + 2] = b
            }
        }

        // Vertical pass.
        var out = Image(width: width, height: height)
        for dy in 0..<height {
            let tapBase = dy * taps
            let destinationRow = dy * width * Image.channels
            for dx in 0..<width {
                var r: Float = 0, g: Float = 0, b: Float = 0
                for k in 0..<taps {
                    let weight = yWeights[tapBase + k]
                    if weight == 0 { continue }
                    let source = (yIndices[tapBase + k] * width + dx) * Image.channels
                    r += weight * horizontal[source]
                    g += weight * horizontal[source + 1]
                    b += weight * horizontal[source + 2]
                }
                let destination = destinationRow + dx * Image.channels
                out.data[destination] = clampToByte(r)
                out.data[destination + 1] = clampToByte(g)
                out.data[destination + 2] = clampToByte(b)
            }
        }
        return out
    }

    /// Builds the per-output-sample source indices and weights for one axis.
    static func axisTaps(sourceExtent: Int,
                         destinationExtent: Int,
                         cubic: Bool) -> (indices: [Int], weights: [Float]) {
        let taps = cubic ? 4 : 2
        var indices = [Int](repeating: 0, count: destinationExtent * taps)
        var weights = [Float](repeating: 0, count: destinationExtent * taps)
        let scale = Double(sourceExtent) / Double(destinationExtent)

        for d in 0..<destinationExtent {
            var mapped = (Double(d) + 0.5) * scale - 0.5
            var base = Int(mapped.rounded(.down))
            var fraction = Float(mapped - Double(base))

            if !cubic {
                // OpenCV pins the fraction to 0 outside the valid range so the
                // edge sample is replicated rather than extrapolated.
                if base < 0 {
                    base = 0
                    fraction = 0
                }
                if base >= sourceExtent - 1 {
                    base = max(0, sourceExtent - 1)
                    fraction = 0
                }
                indices[d * taps] = clampIndex(base, sourceExtent)
                indices[d * taps + 1] = clampIndex(base + 1, sourceExtent)
                weights[d * taps] = 1 - fraction
                weights[d * taps + 1] = fraction
            } else {
                let coefficients = cubicCoefficients(fraction)
                let start = base - 1
                indices[d * taps] = clampIndex(start, sourceExtent)
                indices[d * taps + 1] = clampIndex(start + 1, sourceExtent)
                indices[d * taps + 2] = clampIndex(start + 2, sourceExtent)
                indices[d * taps + 3] = clampIndex(start + 3, sourceExtent)
                weights[d * taps] = coefficients.0
                weights[d * taps + 1] = coefficients.1
                weights[d * taps + 2] = coefficients.2
                weights[d * taps + 3] = coefficients.3
            }
            _ = mapped
            mapped = 0
        }
        return (indices, weights)
    }

    /// `cv2.INTER_AREA` — exact box filter, matching OpenCV's general path.
    private static func resizeArea(_ image: Image, width: Int, height: Int) -> Image {
        let scaleX = Double(image.width) / Double(width)
        let scaleY = Double(image.height) / Double(height)
        let xSpans = areaSpans(sourceExtent: image.width, destinationExtent: width, scale: scaleX)
        let ySpans = areaSpans(sourceExtent: image.height, destinationExtent: height, scale: scaleY)

        var out = Image(width: width, height: height)
        for dy in 0..<height {
            let ySpan = ySpans[dy]
            for dx in 0..<width {
                let xSpan = xSpans[dx]
                var r = 0.0, g = 0.0, b = 0.0
                for (sy, wy) in ySpan {
                    let row = sy * image.width * Image.channels
                    for (sx, wx) in xSpan {
                        let weight = wy * wx
                        let source = row + sx * Image.channels
                        r += weight * Double(image.data[source])
                        g += weight * Double(image.data[source + 1])
                        b += weight * Double(image.data[source + 2])
                    }
                }
                let destination = (dy * width + dx) * Image.channels
                out.data[destination] = clampToByte(r)
                out.data[destination + 1] = clampToByte(g)
                out.data[destination + 2] = clampToByte(b)
            }
        }
        return out
    }

    /// Per-output-sample (sourceIndex, weight) list for the area filter.
    static func areaSpans(sourceExtent: Int,
                          destinationExtent: Int,
                          scale: Double) -> [[(Int, Double)]] {
        var spans: [[(Int, Double)]] = []
        spans.reserveCapacity(destinationExtent)
        for d in 0..<destinationExtent {
            let start = Double(d) * scale
            let end = min(start + scale, Double(sourceExtent))
            let cellWidth = end - start
            var entries: [(Int, Double)] = []
            var index = Int(start.rounded(.down))
            while Double(index) < end && index < sourceExtent {
                let overlapStart = max(start, Double(index))
                let overlapEnd = min(end, Double(index + 1))
                let overlap = overlapEnd - overlapStart
                if overlap > 1e-9 {
                    entries.append((index, overlap / cellWidth))
                }
                index += 1
            }
            if entries.isEmpty {
                entries.append((min(max(0, Int(start)), sourceExtent - 1), 1.0))
            }
            spans.append(entries)
        }
        return spans
    }

    // MARK: - Float planes

    /// Resizing masks and displacement fields. The pipeline only ever asks for
    /// cubic (displacement upsampling), nearest (parsing label maps), and area
    /// (matte downscaling) here.
    public static func resize(_ plane: FloatImage,
                              width: Int,
                              height: Int,
                              interpolation: Interpolation) -> FloatImage {
        if width <= 0 || height <= 0 { return FloatImage(width: 0, height: 0, data: []) }
        if plane.isEmpty { return FloatImage(width: width, height: height) }
        if plane.width == width && plane.height == height { return plane }

        if interpolation == .nearest {
            var out = FloatImage(width: width, height: height)
            let scaleX = Double(plane.width) / Double(width)
            let scaleY = Double(plane.height) / Double(height)
            for dy in 0..<height {
                let sy = min(Int((Double(dy) * scaleY).rounded(.down)), plane.height - 1)
                for dx in 0..<width {
                    let sx = min(Int((Double(dx) * scaleX).rounded(.down)), plane.width - 1)
                    out[dx, dy] = plane[sx, sy]
                }
            }
            return out
        }

        if interpolation == .area {
            let scaleX = Double(plane.width) / Double(width)
            let scaleY = Double(plane.height) / Double(height)
            let xSpans = areaSpans(sourceExtent: plane.width, destinationExtent: width, scale: scaleX)
            let ySpans = areaSpans(sourceExtent: plane.height, destinationExtent: height, scale: scaleY)
            var out = FloatImage(width: width, height: height)
            for dy in 0..<height {
                for dx in 0..<width {
                    var total = 0.0
                    for (sy, wy) in ySpans[dy] {
                        for (sx, wx) in xSpans[dx] {
                            total += wy * wx * Double(plane[sx, sy])
                        }
                    }
                    out[dx, dy] = Float(total)
                }
            }
            return out
        }

        let cubic = (interpolation == .cubic)
        let taps = cubic ? 4 : 2
        let (xIndices, xWeights) = axisTaps(sourceExtent: plane.width,
                                            destinationExtent: width,
                                            cubic: cubic)
        let (yIndices, yWeights) = axisTaps(sourceExtent: plane.height,
                                            destinationExtent: height,
                                            cubic: cubic)

        var horizontal = [Float](repeating: 0, count: plane.height * width)
        for sy in 0..<plane.height {
            for dx in 0..<width {
                var total: Float = 0
                let tapBase = dx * taps
                for k in 0..<taps {
                    total += xWeights[tapBase + k] * plane[xIndices[tapBase + k], sy]
                }
                horizontal[sy * width + dx] = total
            }
        }

        var out = FloatImage(width: width, height: height)
        for dy in 0..<height {
            let tapBase = dy * taps
            for dx in 0..<width {
                var total: Float = 0
                for k in 0..<taps {
                    total += yWeights[tapBase + k] * horizontal[yIndices[tapBase + k] * width + dx]
                }
                out[dx, dy] = total
            }
        }
        return out
    }

    /// Nearest-neighbour resize for label maps — `cv2.INTER_NEAREST` on the
    /// BiSeNet argmax output.
    public static func resize(_ labels: LabelImage, width: Int, height: Int) -> LabelImage {
        if width <= 0 || height <= 0 { return LabelImage(width: 0, height: 0, data: []) }
        if labels.width == width && labels.height == height { return labels }
        var out = LabelImage(width: width, height: height)
        let scaleX = Double(labels.width) / Double(width)
        let scaleY = Double(labels.height) / Double(height)
        for dy in 0..<height {
            let sy = min(Int((Double(dy) * scaleY).rounded(.down)), labels.height - 1)
            for dx in 0..<width {
                let sx = min(Int((Double(dx) * scaleX).rounded(.down)), labels.width - 1)
                out[dx, dy] = labels[sx, sy]
            }
        }
        return out
    }
}
