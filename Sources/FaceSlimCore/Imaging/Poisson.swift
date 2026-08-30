// Poisson.swift — `cv2.seamlessClone(..., cv2.NORMAL_CLONE)`.
//
// The warp runs on an isolated ROI and has to be put back without a visible
// seam. OpenCV solves a Poisson equation over the masked region: keep the
// gradient field of the warped patch, but pin the boundary to the destination.
//
// OpenCV solves it with a DCT. This uses Gauss-Seidel with successive
// over-relaxation, which converges to the same solution and needs no FFT.
// Exact agreement with OpenCV is not expected and is not required: the Python
// itself falls back to a plain alpha blend whenever `cv2.error` is raised, so
// callers already tolerate two quite different composites here.

import Foundation

public enum Poisson {

    /// Iteration budget. The residual is checked as well, so easy cases stop
    /// early; this only bounds the worst case.
    public static var maximumIterations = 400
    /// Stop when the largest per-pixel update falls below this.
    public static var convergenceThreshold: Float = 0.05
    /// SOR relaxation factor. 1.0 is plain Gauss-Seidel; ~1.9 converges much
    /// faster on the large smooth regions a face ROI produces.
    public static var relaxation: Float = 1.9

    /// Port of `_composite_roi`.
    ///
    /// `mask` is the ROI-sized blend mask in [0, 1]. Its 3-pixel border is
    /// cleared first, which OpenCV requires and the Python does explicitly.
    /// Returns the full-frame composite.
    public static func seamlessClone(warpedROI: Image,
                                     frame: Image,
                                     mask: FloatImage,
                                     roi: ROI) -> Image {
        // Place the warped ROI into a full-frame canvas.
        var warpedFull = frame
        warpedFull.paste(warpedROI, at: roi)

        // Build the full-frame 8-bit mask with the border cleared.
        var maskBytes = [UInt8](repeating: 0, count: frame.width * frame.height)
        let border = 3
        var maskTotal = 0
        for y in 0..<mask.height {
            let frameY = roi.y1 + y
            if frameY < 0 || frameY >= frame.height { continue }
            for x in 0..<mask.width {
                let frameX = roi.x1 + x
                if frameX < 0 || frameX >= frame.width { continue }
                let isBorder = x < border || y < border
                    || x >= mask.width - border || y >= mask.height - border
                if isBorder { continue }
                let value = UInt8(clamping: Int((mask[x, y] * 255).rounded()))
                maskBytes[frameY * frame.width + frameX] = value
                maskTotal += Int(value)
            }
        }

        // `if np.sum(mask_full) < 100: return warped_full`
        if maskTotal < 100 {
            return warpedFull
        }

        if let solved = solve(source: warpedFull, destination: frame, mask: maskBytes) {
            return solved
        }
        // The Python catches cv2.error here and alpha-blends instead.
        return alphaBlend(source: warpedFull, destination: frame, mask: maskBytes)
    }

    /// `mask_f = mask/255; warped*mask_3 + frame*(1-mask_3)`
    public static func alphaBlend(source: Image, destination: Image, mask: [UInt8]) -> Image {
        var out = Image(width: destination.width, height: destination.height)
        for pixel in 0..<(destination.width * destination.height) {
            let alpha = Float(mask[pixel]) / 255.0
            let inverse = 1 - alpha
            let base = pixel * Image.channels
            for channel in 0..<Image.channels {
                out.data[base + channel] = clampToByte(
                    Float(source.data[base + channel]) * alpha
                        + Float(destination.data[base + channel]) * inverse)
            }
        }
        return out
    }

    /// Solves the Poisson system over the masked region, per channel.
    ///
    /// Interior pixels satisfy `laplacian(result) = laplacian(source)`; pixels
    /// outside the mask hold the destination value as a Dirichlet boundary.
    static func solve(source: Image, destination: Image, mask: [UInt8]) -> Image? {
        let width = source.width
        let height = source.height
        if width < 3 || height < 3 { return nil }

        // Interior = masked and not touching the frame edge.
        var interior = [Bool](repeating: false, count: width * height)
        var interiorIndices: [Int] = []
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let index = y * width + x
                if mask[index] > 127 {
                    interior[index] = true
                    interiorIndices.append(index)
                }
            }
        }
        if interiorIndices.isEmpty { return nil }

        var result = destination
        for channel in 0..<Image.channels {
            // Guidance field: the Laplacian of the source patch.
            var guidance = [Float](repeating: 0, count: width * height)
            for index in interiorIndices {
                let center = Float(source.data[index * Image.channels + channel])
                let left = Float(source.data[(index - 1) * Image.channels + channel])
                let right = Float(source.data[(index + 1) * Image.channels + channel])
                let up = Float(source.data[(index - width) * Image.channels + channel])
                let down = Float(source.data[(index + width) * Image.channels + channel])
                guidance[index] = 4 * center - left - right - up - down
            }

            // Start from the destination so unmasked neighbours are already the
            // boundary condition.
            var current = [Float](repeating: 0, count: width * height)
            for index in 0..<(width * height) {
                current[index] = Float(destination.data[index * Image.channels + channel])
            }

            for _ in 0..<maximumIterations {
                var largestUpdate: Float = 0
                for index in interiorIndices {
                    let neighbourSum = current[index - 1] + current[index + 1]
                        + current[index - width] + current[index + width]
                    let target = (neighbourSum + guidance[index]) * 0.25
                    let updated = current[index] + relaxation * (target - current[index])
                    let delta = abs(updated - current[index])
                    if delta > largestUpdate { largestUpdate = delta }
                    current[index] = updated
                }
                if largestUpdate < convergenceThreshold { break }
            }

            for index in interiorIndices {
                result.data[index * Image.channels + channel] = clampToByte(current[index])
            }
        }
        return result
    }
}
