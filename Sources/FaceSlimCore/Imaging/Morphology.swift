// Morphology.swift — `cv2.dilate` and `cv2.Canny`.
//
// The pipeline uses exactly one of each:
//   * dilate with a 9x9 rectangular kernel, on the eye-shadow mask
//   * Canny(40, 120) on the thresholded teeth mask, to draw its outline

import Foundation

public enum Morphology {

    /// `cv2.dilate(mask, np.ones((k, k), np.uint8), iterations=1)` — a
    /// rectangular structuring element, so this is a separable max filter.
    /// OpenCV's default border for morphology extends with -inf (i.e. it does
    /// not let outside pixels win), which for a max filter means ignoring them.
    public static func dilate(_ plane: FloatImage, kernelSize: Int) -> FloatImage {
        if plane.isEmpty || kernelSize <= 1 { return plane }
        let radius = kernelSize / 2

        var horizontal = FloatImage(width: plane.width, height: plane.height)
        for y in 0..<plane.height {
            for x in 0..<plane.width {
                var best = -Float.greatestFiniteMagnitude
                for k in -radius...radius {
                    let sx = x + k
                    if sx < 0 || sx >= plane.width { continue }
                    best = max(best, plane[sx, y])
                }
                horizontal[x, y] = best
            }
        }

        var out = FloatImage(width: plane.width, height: plane.height)
        for y in 0..<plane.height {
            for x in 0..<plane.width {
                var best = -Float.greatestFiniteMagnitude
                for k in -radius...radius {
                    let sy = y + k
                    if sy < 0 || sy >= plane.height { continue }
                    best = max(best, horizontal[x, sy])
                }
                out[x, y] = best
            }
        }
        return out
    }

    /// `cv2.Canny(src, low, high)` with the default 3x3 Sobel and L1 gradient
    /// magnitude (`L2gradient=False`, OpenCV's default).
    ///
    /// Returns 0/255 bytes, like OpenCV.
    public static func canny(_ image: [UInt8],
                             width: Int,
                             height: Int,
                             lowThreshold: Double,
                             highThreshold: Double) -> [UInt8] {
        if width <= 0 || height <= 0 { return [] }
        var low = lowThreshold
        var high = highThreshold
        if low > high { swap(&low, &high) }

        // Sobel gradients with replicated borders (OpenCV's Canny default).
        var gradientX = [Int](repeating: 0, count: width * height)
        var gradientY = [Int](repeating: 0, count: width * height)
        let border = BorderMode.replicate

        @inline(__always)
        func at(_ x: Int, _ y: Int) -> Int {
            let sx = border.clampIndex(x, width) ?? 0
            let sy = border.clampIndex(y, height) ?? 0
            return Int(image[sy * width + sx])
        }

        for y in 0..<height {
            for x in 0..<width {
                let tl = at(x - 1, y - 1), tc = at(x, y - 1), tr = at(x + 1, y - 1)
                let ml = at(x - 1, y), mr = at(x + 1, y)
                let bl = at(x - 1, y + 1), bc = at(x, y + 1), br = at(x + 1, y + 1)
                gradientX[y * width + x] = (tr + 2 * mr + br) - (tl + 2 * ml + bl)
                gradientY[y * width + x] = (bl + 2 * bc + br) - (tl + 2 * tc + tr)
            }
        }

        // L1 magnitude, then non-maximum suppression along the quantised
        // gradient direction. Both the direction test and the asymmetric
        // comparisons below are OpenCV's: the horizontal and vertical cases use
        // `>` on one neighbour and `>=` on the other, which decides how ties on
        // a plateau resolve. Using `>=` on both sides thickens the edges.
        var magnitude = [Int](repeating: 0, count: width * height)
        for index in magnitude.indices {
            magnitude[index] = abs(gradientX[index]) + abs(gradientY[index])
        }

        let cannyShift = 15
        // tan(22.5 degrees) in Q15.
        let tg22 = Int(0.4142135623730950488016887242097 * Double(1 << cannyShift) + 0.5)

        let lowInt = Int(low.rounded(.down))
        let highInt = Int(high.rounded(.down))

        // 0 = suppressed, 1 = weak, 2 = strong
        var mark = [UInt8](repeating: 0, count: width * height)
        var strongStack: [Int] = []

        // OpenCV never marks the outermost ring as an edge.
        for y in 1..<max(1, height - 1) {
            for x in 1..<max(1, width - 1) {
                let index = y * width + x
                let m = magnitude[index]
                if m <= lowInt { continue }

                let xs = gradientX[index]
                let ys = gradientY[index]
                let ax = abs(xs)
                let ay = abs(ys) << cannyShift

                var isMaximum = false
                let tg22x = ax * tg22
                if ay < tg22x {
                    // Gradient is mostly horizontal: compare left and right.
                    isMaximum = m > magnitude[index - 1] && m >= magnitude[index + 1]
                } else {
                    let tg67x = tg22x + (ax << (cannyShift + 1))
                    if ay > tg67x {
                        // Mostly vertical: compare up and down.
                        isMaximum = m > magnitude[index - width] && m >= magnitude[index + width]
                    } else {
                        // Diagonal; the sign of gx^gy picks which diagonal.
                        let s = ((xs ^ ys) < 0) ? -1 : 1
                        isMaximum = m > magnitude[index - width - s] && m > magnitude[index + width + s]
                    }
                }
                if !isMaximum { continue }

                if m > highInt {
                    mark[index] = 2
                    strongStack.append(index)
                } else {
                    mark[index] = 1
                }
            }
        }

        // Hysteresis: promote weak pixels 8-connected to a strong one.
        while let index = strongStack.popLast() {
            let x = index % width
            let y = index / width
            for dy in -1...1 {
                for dx in -1...1 {
                    if dx == 0 && dy == 0 { continue }
                    let nx = x + dx
                    let ny = y + dy
                    if nx < 0 || nx >= width || ny < 0 || ny >= height { continue }
                    let neighbour = ny * width + nx
                    if mark[neighbour] == 1 {
                        mark[neighbour] = 2
                        strongStack.append(neighbour)
                    }
                }
            }
        }

        return mark.map { $0 == 2 ? 255 : 0 }
    }

    /// Convenience for the teeth-hint outline:
    /// `cv2.Canny((mask > threshold).astype(np.uint8) * 255, low, high)`
    public static func canny(mask: FloatImage,
                             threshold: Float,
                             lowThreshold: Double,
                             highThreshold: Double) -> [UInt8] {
        let binary = mask.data.map { $0 > threshold ? UInt8(255) : UInt8(0) }
        return canny(binary,
                     width: mask.width,
                     height: mask.height,
                     lowThreshold: lowThreshold,
                     highThreshold: highThreshold)
    }
}
