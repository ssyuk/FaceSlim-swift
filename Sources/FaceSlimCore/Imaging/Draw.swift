// Draw.swift — the rasterisation the *masks* need.
//
// `cv2.fillPoly` and `cv2.ellipse` are used by the pipeline to build the
// under-eye, blush, and landmark-fallback face masks. Those are load-bearing
// pipeline state, not decoration, so they are implemented here rather than
// deferred to a platform drawing backend.
//
// Purely cosmetic drawing — text, landmark overlays, the compare divider handle
// — lives behind `DrawingBackend` instead.
//
// OpenCV's `LINE_AA` fill uses its own coverage rasteriser. This uses uniform
// supersampling, which differs by a fraction of a level along edges. Every mask
// built here is Gaussian-blurred immediately afterwards (13x13, 25x25), so the
// difference does not survive to the output.

import Foundation

public enum Draw {

    /// Supersampling factor per axis for antialiased coverage.
    static let coverageSamples = 4

    /// `cv2.fillPoly(mask, [polygon], value, cv2.LINE_AA)`
    ///
    /// Uses the even-odd rule, matching OpenCV's default for a single contour.
    public static func fillPolygon(_ mask: inout FloatImage,
                                   points: [Point2],
                                   value: Float,
                                   antialiased: Bool = true) {
        if points.count < 3 || mask.isEmpty { return }

        var minY = Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        var minX = Double.greatestFiniteMagnitude
        var maxX = -Double.greatestFiniteMagnitude
        for point in points {
            minY = min(minY, point.y); maxY = max(maxY, point.y)
            minX = min(minX, point.x); maxX = max(maxX, point.x)
        }
        let yStart = max(0, Int(minY.rounded(.down)))
        let yEnd = min(mask.height - 1, Int(maxY.rounded(.up)))
        let xStart = max(0, Int(minX.rounded(.down)))
        let xEnd = min(mask.width - 1, Int(maxX.rounded(.up)))
        if yStart > yEnd || xStart > xEnd { return }

        let samples = antialiased ? coverageSamples : 1
        let sampleWeight = 1.0 / Double(samples * samples)

        for y in yStart...yEnd {
            // Accumulate per-column coverage for this row.
            var coverage = [Double](repeating: 0, count: xEnd - xStart + 1)
            for subY in 0..<samples {
                let sampleY = Double(y) + (Double(subY) + 0.5) / Double(samples)
                let crossings = scanlineCrossings(points: points, y: sampleY)
                if crossings.isEmpty { continue }
                var index = 0
                while index + 1 < crossings.count {
                    let spanStart = crossings[index]
                    let spanEnd = crossings[index + 1]
                    index += 2
                    if spanEnd <= Double(xStart) || spanStart >= Double(xEnd + 1) { continue }
                    // Walk only the columns the span actually touches; scanning
                    // the whole row per span makes this quadratic in width.
                    let firstColumn = Swift.max(xStart, Int(spanStart.rounded(.down)))
                    let lastColumn = Swift.min(xEnd, Int(spanEnd.rounded(.up)))
                    if firstColumn > lastColumn { continue }
                    for x in firstColumn...lastColumn {
                        for subX in 0..<samples {
                            let sampleX = Double(x) + (Double(subX) + 0.5) / Double(samples)
                            if sampleX >= spanStart && sampleX < spanEnd {
                                coverage[x - xStart] += sampleWeight
                            }
                        }
                    }
                }
            }
            for x in xStart...xEnd {
                let amount = Float(min(1.0, coverage[x - xStart]))
                if amount > 0 {
                    mask[x, y] = max(mask[x, y], value * amount)
                }
            }
        }
    }

    /// Sorted x-coordinates where the polygon boundary crosses a scanline.
    private static func scanlineCrossings(points: [Point2], y: Double) -> [Double] {
        var crossings: [Double] = []
        let count = points.count
        for index in 0..<count {
            let a = points[index]
            let b = points[(index + 1) % count]
            // Half-open rule so a vertex is counted once.
            let lower = min(a.y, b.y)
            let upper = max(a.y, b.y)
            if y < lower || y >= upper { continue }
            if a.y == b.y { continue }
            let t = (y - a.y) / (b.y - a.y)
            crossings.append(a.x + t * (b.x - a.x))
        }
        crossings.sort()
        return crossings
    }

    /// `cv2.ellipse(mask, center, axes, 0, 0, 360, value, -1, cv2.LINE_AA)`
    /// — an axis-aligned filled ellipse.
    public static func fillEllipse(_ mask: inout FloatImage,
                                   centerX: Int,
                                   centerY: Int,
                                   radiusX: Int,
                                   radiusY: Int,
                                   value: Float,
                                   antialiased: Bool = true) {
        if mask.isEmpty || radiusX <= 0 || radiusY <= 0 { return }
        let xStart = max(0, centerX - radiusX)
        let xEnd = min(mask.width - 1, centerX + radiusX)
        let yStart = max(0, centerY - radiusY)
        let yEnd = min(mask.height - 1, centerY + radiusY)
        if xStart > xEnd || yStart > yEnd { return }

        let samples = antialiased ? coverageSamples : 1
        let sampleWeight = Float(1.0 / Double(samples * samples))
        let rx = Double(radiusX)
        let ry = Double(radiusY)

        for y in yStart...yEnd {
            for x in xStart...xEnd {
                var coverage: Float = 0
                for subY in 0..<samples {
                    let sampleY = Double(y) + (Double(subY) + 0.5) / Double(samples)
                    let normalizedY = (sampleY - Double(centerY)) / ry
                    for subX in 0..<samples {
                        let sampleX = Double(x) + (Double(subX) + 0.5) / Double(samples)
                        let normalizedX = (sampleX - Double(centerX)) / rx
                        if normalizedX * normalizedX + normalizedY * normalizedY <= 1.0 {
                            coverage += sampleWeight
                        }
                    }
                }
                if coverage > 0 {
                    mask[x, y] = max(mask[x, y], value * min(1, coverage))
                }
            }
        }
    }

    // MARK: - Solid drawing on RGB frames

    /// `cv2.line(image, p0, p1, color, thickness)` for the compare divider.
    public static func line(_ image: inout Image,
                            x0: Int, y0: Int,
                            x1: Int, y1: Int,
                            color: (UInt8, UInt8, UInt8),
                            thickness: Int) {
        let half = max(0, thickness / 2)
        let steps = max(abs(x1 - x0), abs(y1 - y0))
        if steps == 0 {
            fillRectangle(&image, x0: x0 - half, y0: y0 - half,
                          x1: x0 + half, y1: y0 + half, color: color)
            return
        }
        for step in 0...steps {
            let t = Double(step) / Double(steps)
            let x = Int((Double(x0) + t * Double(x1 - x0)).rounded())
            let y = Int((Double(y0) + t * Double(y1 - y0)).rounded())
            fillRectangle(&image, x0: x - half, y0: y - half,
                          x1: x + half, y1: y + half, color: color)
        }
    }

    /// `cv2.rectangle(image, p0, p1, color, -1)` — filled, inclusive bounds.
    public static func fillRectangle(_ image: inout Image,
                                     x0: Int, y0: Int,
                                     x1: Int, y1: Int,
                                     color: (UInt8, UInt8, UInt8)) {
        let left = max(0, min(x0, x1))
        let right = min(image.width - 1, max(x0, x1))
        let top = max(0, min(y0, y1))
        let bottom = min(image.height - 1, max(y0, y1))
        if left > right || top > bottom { return }
        for y in top...bottom {
            for x in left...right {
                image.setPixel(x: x, y: y, r: color.0, g: color.1, b: color.2)
            }
        }
    }

    /// `cv2.circle(image, center, radius, color, -1)` for landmark dots.
    public static func fillCircle(_ image: inout Image,
                                  centerX: Int, centerY: Int,
                                  radius: Int,
                                  color: (UInt8, UInt8, UInt8)) {
        if radius <= 0 { return }
        let xStart = max(0, centerX - radius)
        let xEnd = min(image.width - 1, centerX + radius)
        let yStart = max(0, centerY - radius)
        let yEnd = min(image.height - 1, centerY + radius)
        if xStart > xEnd || yStart > yEnd { return }
        let radiusSquared = radius * radius
        for y in yStart...yEnd {
            for x in xStart...xEnd {
                let dx = x - centerX
                let dy = y - centerY
                if dx * dx + dy * dy <= radiusSquared {
                    image.setPixel(x: x, y: y, r: color.0, g: color.1, b: color.2)
                }
            }
        }
    }
}
