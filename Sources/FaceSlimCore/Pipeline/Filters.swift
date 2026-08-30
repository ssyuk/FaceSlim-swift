// Filters.swift — the three frame-to-frame stateful helpers from
// faceslim/pipeline.py: OneEuroFilter, TemporalMaskSmoother, and
// OpticalFlowPropagator.
//
// All three exist only in video mode. In image mode the Python leaves them nil,
// which is what makes per-frame rendering deterministic — the property the
// FxPlug plug-in relies on, since Final Cut renders frames out of order and in
// parallel.

import Foundation

// MARK: - One-Euro

/// Port of `OneEuroFilter`, applied to the landmark array to damp jitter.
///
/// Filters a whole point set at once, matching the Python where `x` is an
/// (N, 2) array and the adaptive cutoff is evaluated elementwise.
public final class OneEuroFilter {

    public var frequency: Double
    public var minCutoff: Double
    public var beta: Double
    public var derivativeCutoff: Double

    private var previousValue: [Double]?
    private var previousDerivative: [Double]?
    private var previousTime: Double?

    public init(frequency: Double = 30.0,
                minCutoff: Double = 1.0,
                beta: Double = 0.007,
                derivativeCutoff: Double = 1.0) {
        self.frequency = frequency
        self.minCutoff = minCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    public func setBeta(_ value: Double) {
        beta = value
    }

    /// `x_prev` / `t_prev`, exposed for the reset assertions the Python tests make.
    public var hasState: Bool { return previousValue != nil }
    public var lastTimestamp: Double? { return previousTime }

    public func reset() {
        previousValue = nil
        previousDerivative = nil
        previousTime = nil
    }

    @inline(__always)
    private func alpha(cutoff: Double) -> Double {
        let r = 2 * Double.pi * cutoff / frequency
        return r / (r + 1)
    }

    /// `__call__(x, t=None)`
    public func filter(_ values: [Double], timestamp: Double?) -> [Double] {
        // A timestamp of 0.0 is valid and must not be treated as "absent" —
        // the Python test pins exactly this.
        guard let previous = previousValue, let previousDx = previousDerivative else {
            previousValue = values
            previousDerivative = [Double](repeating: 0, count: values.count)
            previousTime = timestamp ?? Date().timeIntervalSince1970
            return values
        }
        if values.count != previous.count {
            previousValue = values
            previousDerivative = [Double](repeating: 0, count: values.count)
            previousTime = timestamp ?? Date().timeIntervalSince1970
            return values
        }

        if let timestamp = timestamp, let previousTime = previousTime {
            let delta = timestamp - previousTime
            if delta > 0 { frequency = 1.0 / delta }
        }
        previousTime = timestamp ?? Date().timeIntervalSince1970

        let derivativeAlpha = alpha(cutoff: derivativeCutoff)
        var smoothedDerivative = [Double](repeating: 0, count: values.count)
        var result = [Double](repeating: 0, count: values.count)

        for index in values.indices {
            let derivative = (values[index] - previous[index]) * frequency
            let smoothed = derivativeAlpha * derivative + (1 - derivativeAlpha) * previousDx[index]
            smoothedDerivative[index] = smoothed

            let cutoff = minCutoff + beta * abs(smoothed)
            let a = alpha(cutoff: cutoff)
            result[index] = a * values[index] + (1 - a) * previous[index]
        }

        previousValue = result
        previousDerivative = smoothedDerivative
        return result
    }

    /// Convenience for the landmark array: flattens to [x, y, x, y, ...].
    public func filter(points: [Point2], timestamp: Double?) -> [Point2] {
        var flat = [Double](repeating: 0, count: points.count * 2)
        for index in points.indices {
            flat[index * 2] = points[index].x
            flat[index * 2 + 1] = points[index].y
        }
        let filtered = filter(flat, timestamp: timestamp)
        var result = [Point2]()
        result.reserveCapacity(points.count)
        for index in points.indices {
            result.append(Point2(filtered[index * 2], filtered[index * 2 + 1]))
        }
        return result
    }
}

// MARK: - Temporal mask smoothing

/// Port of `TemporalMaskSmoother` — an EMA over the parsing mask so its
/// boundary does not flicker between frames.
public final class TemporalMaskSmoother {

    public let alpha: Float
    private var previous: [Int: FloatImage] = [:]

    public init(alpha: Float = 0.3) {
        self.alpha = alpha
    }

    /// `smooth(mask, face_idx=0)`. A shape change resets that face's history.
    public func smooth(_ mask: FloatImage, faceIndex: Int = 0) -> FloatImage {
        guard let prior = previous[faceIndex],
              prior.width == mask.width, prior.height == mask.height else {
            previous[faceIndex] = mask
            return mask
        }
        var smoothed = mask
        for index in smoothed.data.indices {
            smoothed.data[index] = alpha * mask.data[index] + (1 - alpha) * prior.data[index]
        }
        previous[faceIndex] = smoothed
        return smoothed
    }

    public func reset() {
        previous.removeAll()
    }
}

// MARK: - Optical flow propagation

/// A dense optical flow field.
public struct OpticalFlowField {
    public var dx: FloatImage
    public var dy: FloatImage

    public init(dx: FloatImage, dy: FloatImage) {
        self.dx = dx
        self.dy = dy
    }
}

/// The `cv2.calcOpticalFlowFarneback` seam.
///
/// The Python calls Farneback with (0.5, 3, 15, 3, 5, 1.2, 0) and, critically,
/// wraps the whole propagation in `try/except` that returns None on any
/// failure — in which case the caller simply recomputes the full TPS warp. So a
/// missing backend is a supported state, not an error.
public enum OpticalFlowBackend {
    public static var compute: ((_ previous: [UInt8],
                                 _ next: [UInt8],
                                 _ width: Int,
                                 _ height: Int) -> OpticalFlowField?)?
}

/// Port of `OpticalFlowPropagator`.
///
/// Rather than solving TPS on every frame, a keyframe stores the displacement
/// the warp produced (`warped - original`), and interim frames push that field
/// forward with optical flow.
public final class OpticalFlowPropagator {

    public let interval: Int
    private var frameCount = 0
    private var previousGray: [UInt8]?
    private var previousSize: (width: Int, height: Int)?
    /// The per-channel difference the last keyframe's warp produced.
    private var lastDisplacement: [Float]?
    private var displacementSize: (width: Int, height: Int)?

    public init(keyframeInterval: Int = 5) {
        self.interval = max(1, keyframeInterval)
    }

    /// `should_compute_full()` — true on keyframes. Advances the counter.
    public func shouldComputeFull() -> Bool {
        let isKeyframe = (frameCount % interval == 0)
        frameCount += 1
        return isKeyframe
    }

    /// `store_keyframe(frame_gray, warped, original)`
    public func storeKeyframe(gray: [UInt8], width: Int, height: Int,
                              warped: Image, original: Image) {
        previousGray = gray
        previousSize = (width, height)
        var difference = [Float](repeating: 0, count: warped.data.count)
        for index in warped.data.indices {
            difference[index] = Float(warped.data[index]) - Float(original.data[index])
        }
        lastDisplacement = difference
        displacementSize = (warped.width, warped.height)
    }

    /// `propagate(frame_gray, original_frame)` — nil means "no usable
    /// keyframe", and the caller falls back to a full solve.
    public func propagate(gray: [UInt8], width: Int, height: Int,
                          originalFrame: Image) -> Image? {
        guard let displacement = lastDisplacement,
              let displacementSize = displacementSize,
              let previous = previousGray,
              let previousSize = previousSize else {
            return nil
        }
        guard previousSize.width == width, previousSize.height == height else {
            previousGray = gray
            self.previousSize = (width, height)
            return nil
        }
        guard displacementSize.width == originalFrame.width,
              displacementSize.height == originalFrame.height else {
            return nil
        }
        guard let flow = OpticalFlowBackend.compute?(previous, gray, width, height) else {
            previousGray = gray
            return nil
        }

        // map = identity + flow, then warp the displacement field through it.
        var mapX = FloatImage(width: width, height: height)
        var mapY = FloatImage(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                mapX[x, y] = Float(x) + flow.dx[x, y]
                mapY[x, y] = Float(y) + flow.dy[x, y]
            }
        }

        var result = Image(width: originalFrame.width, height: originalFrame.height)
        for channel in 0..<Image.channels {
            var plane = FloatImage(width: originalFrame.width, height: originalFrame.height)
            for pixel in 0..<(originalFrame.width * originalFrame.height) {
                plane.data[pixel] = displacement[pixel * Image.channels + channel]
            }
            let warpedPlane = Remap.remap(plane, mapX: mapX, mapY: mapY,
                                          interpolation: .linear, border: .replicate)
            for pixel in 0..<(originalFrame.width * originalFrame.height) {
                let base = pixel * Image.channels + channel
                result.data[base] = clampToByte(
                    Float(originalFrame.data[base]) + warpedPlane.data[pixel])
            }
        }

        previousGray = gray
        return result
    }

    public func reset() {
        frameCount = 0
        previousGray = nil
        previousSize = nil
        lastDisplacement = nil
        displacementSize = nil
    }
}
