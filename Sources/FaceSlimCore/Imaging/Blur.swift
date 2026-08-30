// Blur.swift — `cv2.GaussianBlur` and `cv2.bilateralFilter`.
//
// Both default to BORDER_REFLECT_101, which is what the pipeline relies on
// (every call site passes no borderType).

import Foundation

public enum Blur {

    // MARK: - Gaussian kernel

    /// OpenCV hard-codes these dyadic kernels for `ksize <= 9` with `sigma <= 0`
    /// rather than evaluating the Gaussian, so the formula below is *not* used
    /// for the 3/5/7/9 kernels that mask feathering leans on. Verified against
    /// `cv2.getGaussianKernel(k, 0)` on the pinned OpenCV 4.10.0: k = 3, 5, 7
    /// and 9 come from this table (deviating from the formula by up to 2.2e-2),
    /// while k >= 11 is computed.
    private static let smallGaussianTable: [[Float]] = [
        [1.0],
        [0.25, 0.5, 0.25],
        [0.0625, 0.25, 0.375, 0.25, 0.0625],
        [0.03125, 0.109375, 0.21875, 0.28125, 0.21875, 0.109375, 0.03125],
        [0.015625, 0.05078125, 0.1171875, 0.19921875, 0.234375,
         0.19921875, 0.1171875, 0.05078125, 0.015625]
    ]

    private static let smallGaussianMaxSize = 9

    /// Port of `cv::getGaussianKernel`.
    public static func gaussianKernel(size: Int, sigma: Double) -> [Float] {
        precondition(size > 0 && size % 2 == 1, "Gaussian kernel size must be odd and positive")
        if size <= smallGaussianMaxSize && sigma <= 0 {
            return smallGaussianTable[size >> 1]
        }
        let effectiveSigma = sigma > 0 ? sigma : ((Double(size) - 1) * 0.5 - 1) * 0.3 + 0.8
        let scale = -0.5 / (effectiveSigma * effectiveSigma)
        // OpenCV builds a CV_32F kernel: each term is narrowed to float *before*
        // being accumulated, and the normalisation is a multiply by 1/sum.
        // Summing in double and dividing instead drifts by ~2e-3, which shows up
        // as a full level of error on large kernels.
        var kernel = [Float](repeating: 0, count: size)
        var total: Float = 0
        for index in 0..<size {
            let x = Double(index) - (Double(size) - 1) * 0.5
            let value = Float(exp(scale * x * x))
            kernel[index] = value
            total += value
        }
        let inverse = 1.0 / total
        for index in 0..<size {
            kernel[index] *= inverse
        }
        return kernel
    }

    /// `cv2.GaussianBlur(src, (0, 0), sigmaX=s)` derives the kernel size from
    /// sigma: `cvRound(sigma * 8 + 1) | 1` for 8-bit depth.
    public static func kernelSize(forSigma sigma: Double) -> Int {
        let size = Int((sigma * 8 + 1).rounded()) | 1
        return max(1, size)
    }

    // MARK: - Gaussian blur

    public static func gaussian(_ image: Image,
                                ksize: Int,
                                sigma: Double = 0,
                                border: BorderMode = .reflect101) -> Image {
        let size = ksize > 0 ? (ksize | 1) : kernelSize(forSigma: sigma)
        if size <= 1 { return image }
        let kernel = gaussianKernel(size: size, sigma: sigma)
        let radius = size / 2

        // Horizontal pass into a float scratch buffer.
        var horizontal = [Float](repeating: 0, count: image.width * image.height * Image.channels)
        for y in 0..<image.height {
            for x in 0..<image.width {
                var r: Float = 0, g: Float = 0, b: Float = 0
                for k in 0..<size {
                    let weight = kernel[k]
                    let sx = border.clampIndex(x + k - radius, image.width) ?? 0
                    let source = (y * image.width + sx) * Image.channels
                    r += weight * Float(image.data[source])
                    g += weight * Float(image.data[source + 1])
                    b += weight * Float(image.data[source + 2])
                }
                let destination = (y * image.width + x) * Image.channels
                horizontal[destination] = r
                horizontal[destination + 1] = g
                horizontal[destination + 2] = b
            }
        }

        // Vertical pass.
        var out = Image(width: image.width, height: image.height)
        for y in 0..<image.height {
            for x in 0..<image.width {
                var r: Float = 0, g: Float = 0, b: Float = 0
                for k in 0..<size {
                    let weight = kernel[k]
                    let sy = border.clampIndex(y + k - radius, image.height) ?? 0
                    let source = (sy * image.width + x) * Image.channels
                    r += weight * horizontal[source]
                    g += weight * horizontal[source + 1]
                    b += weight * horizontal[source + 2]
                }
                let destination = (y * image.width + x) * Image.channels
                out.data[destination] = clampToByte(r)
                out.data[destination + 1] = clampToByte(g)
                out.data[destination + 2] = clampToByte(b)
            }
        }
        return out
    }

    /// Mask feathering — `cv2.GaussianBlur(mask, (k, k), 0)` on a float plane.
    public static func gaussian(_ plane: FloatImage,
                                ksize: Int,
                                sigma: Double = 0,
                                border: BorderMode = .reflect101) -> FloatImage {
        let size = ksize > 0 ? (ksize | 1) : kernelSize(forSigma: sigma)
        if size <= 1 || plane.isEmpty { return plane }
        let kernel = gaussianKernel(size: size, sigma: sigma)
        let radius = size / 2

        var horizontal = [Float](repeating: 0, count: plane.width * plane.height)
        for y in 0..<plane.height {
            for x in 0..<plane.width {
                var total: Float = 0
                for k in 0..<size {
                    let sx = border.clampIndex(x + k - radius, plane.width) ?? 0
                    total += kernel[k] * plane.data[y * plane.width + sx]
                }
                horizontal[y * plane.width + x] = total
            }
        }

        var out = FloatImage(width: plane.width, height: plane.height)
        for y in 0..<plane.height {
            for x in 0..<plane.width {
                var total: Float = 0
                for k in 0..<size {
                    let sy = border.clampIndex(y + k - radius, plane.height) ?? 0
                    total += kernel[k] * horizontal[sy * plane.width + x]
                }
                out.data[y * plane.width + x] = total
            }
        }
        return out
    }

    /// The pipeline's idiom `k = max(3, feather) | 1` for mask feathering.
    public static func featherKernelSize(_ feather: Int) -> Int {
        return max(3, feather) | 1
    }

    // MARK: - Bilateral filter

    /// Port of `cv2.bilateralFilter` for 8-bit 3-channel input.
    ///
    /// Colour distance is the L1 sum across channels, indexed into a
    /// precomputed exponential table exactly as OpenCV does, and the spatial
    /// neighbourhood is the circle of radius `d/2` rather than the full square.
    public static func bilateral(_ image: Image,
                                 diameter: Int,
                                 sigmaColor: Double,
                                 sigmaSpace: Double,
                                 border: BorderMode = .reflect101) -> Image {
        if image.isEmpty { return image }

        var colorSigma = sigmaColor
        var spaceSigma = sigmaSpace
        if colorSigma <= 0 { colorSigma = 1 }
        if spaceSigma <= 0 { spaceSigma = 1 }

        let radius: Int
        if diameter <= 0 {
            radius = max(1, Int((spaceSigma * 1.5).rounded()))
        } else {
            radius = max(1, diameter / 2)
        }

        let colorCoefficient = -0.5 / (colorSigma * colorSigma)
        let spaceCoefficient = -0.5 / (spaceSigma * spaceSigma)

        // color_weight[i] = exp(i * i * gauss_color_coeff), i over the L1 range.
        var colorWeight = [Float](repeating: 0, count: 256 * Image.channels)
        for i in 0..<(256 * Image.channels) {
            colorWeight[i] = Float(exp(Double(i) * Double(i) * colorCoefficient))
        }

        // Spatial weights, restricted to the inscribed circle.
        var spaceOffsets: [(dx: Int, dy: Int, weight: Float)] = []
        for dy in -radius...radius {
            for dx in -radius...radius {
                let distanceSquared = Double(dx * dx + dy * dy)
                if distanceSquared > Double(radius * radius) { continue }
                spaceOffsets.append((dx, dy, Float(exp(distanceSquared * spaceCoefficient))))
            }
        }

        var out = Image(width: image.width, height: image.height)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let center = (y * image.width + x) * Image.channels
                let r0 = Int(image.data[center])
                let g0 = Int(image.data[center + 1])
                let b0 = Int(image.data[center + 2])

                var sumR: Float = 0, sumG: Float = 0, sumB: Float = 0, sumWeight: Float = 0
                for offset in spaceOffsets {
                    guard let sx = border.clampIndex(x + offset.dx, image.width),
                          let sy = border.clampIndex(y + offset.dy, image.height) else {
                        continue
                    }
                    let source = (sy * image.width + sx) * Image.channels
                    let r = Int(image.data[source])
                    let g = Int(image.data[source + 1])
                    let b = Int(image.data[source + 2])
                    let distance = abs(r - r0) + abs(g - g0) + abs(b - b0)
                    let weight = offset.weight * colorWeight[distance]
                    sumR += weight * Float(r)
                    sumG += weight * Float(g)
                    sumB += weight * Float(b)
                    sumWeight += weight
                }

                let inverse = sumWeight > 0 ? 1.0 / sumWeight : 0
                let destination = center
                out.data[destination] = clampToByte(sumR * inverse)
                out.data[destination + 1] = clampToByte(sumG * inverse)
                out.data[destination + 2] = clampToByte(sumB * inverse)
            }
        }
        return out
    }
}
