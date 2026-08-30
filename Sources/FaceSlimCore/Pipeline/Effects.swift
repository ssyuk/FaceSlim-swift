// Effects.swift — 1:1 port of the post-warp effect functions in
// faceslim/pipeline.py.
//
// Every effect follows the same contract as the Python:
//   * strength <= 0, or a missing mask, returns the frame untouched
//   * a mask whose maximum is below 0.01 returns the frame untouched
//   * the result is alpha-blended back through the mask, so pixels outside it
//     are bit-identical to the input
//
// The order these run in is fixed by FaceWarpEngine and is not commutative.

import Foundation

public enum Effects {

    /// `mask[:, :, np.newaxis]` clipped to [0, 1] — the universal blend factor.
    @inline(__always)
    static func blendFactor(_ mask: FloatImage) -> [Float] {
        return mask.data.map { Swift.min(1, Swift.max(0, $0)) }
    }

    /// `result * mask_3 + frame * (1 - mask_3)`
    static func blend(result: Image, original: Image, mask: FloatImage) -> Image {
        precondition(result.width == original.width && result.height == original.height)
        var out = Image(width: original.width, height: original.height)
        let factors = blendFactor(mask)
        for pixel in 0..<(original.width * original.height) {
            let alpha = factors[pixel]
            let inverse = 1 - alpha
            let base = pixel * Image.channels
            for channel in 0..<Image.channels {
                let value = Float(result.data[base + channel]) * alpha
                    + Float(original.data[base + channel]) * inverse
                out.data[base + channel] = clampToByte(value)
            }
        }
        return out
    }

    // MARK: - Skin smoothing

    /// `apply_skin_smoothing` — frequency-separation bilateral filter.
    public static func skinSmoothing(_ frame: Image, skinMask: FloatImage?, strength: Int) -> Image {
        guard strength > 0, let skinMask = skinMask, !frame.isEmpty else { return frame }

        let s = Float(strength) / 100.0
        let diameter = Int(5 + s * 10)               // 5-15
        let sigma = Double(20 + s * 55)              // 20-75

        let smooth = Blur.bilateral(frame,
                                    diameter: diameter,
                                    sigmaColor: sigma,
                                    sigmaSpace: sigma)

        // Keep 20-100% of the high-frequency detail so skin does not go plastic.
        let textureRetain = Swift.max(0, 1 - s * 0.8)
        var result = Image(width: frame.width, height: frame.height)
        for index in frame.data.indices {
            let original = Float(frame.data[index])
            let low = Float(smooth.data[index])
            result.data[index] = clampToByte(low + (original - low) * textureRetain)
        }
        return blend(result: result, original: frame, mask: skinMask)
    }

    // MARK: - Teeth

    /// `teeth_target_mask` — the mouth interior only, never the lips.
    public static func teethTargetMask(_ parsing: LabelImage?, feather: Int = 5) -> FloatImage? {
        guard let parsing = parsing else { return nil }
        let mask = parsing.mask(label: ParseLabel.mouth)
        if feather <= 0 { return mask }
        return Blur.gaussian(mask, ksize: Blur.featherKernelSize(feather), sigma: 0)
    }

    /// `apply_teeth_whitening`.
    ///
    /// The Python at pipeline.py:544 references `mask_3` without ever assigning
    /// it, so every call raises NameError and is swallowed by the broad except
    /// in FaceWarpEngine.warp — teeth whitening never runs there. This port
    /// implements the obviously intended blend; see Docs/PORTING.md.
    public static func teethWhitening(_ frame: Image, parsing: LabelImage?, strength: Int) -> Image {
        guard strength > 0, let parsing = parsing else { return frame }
        guard let mask = teethTargetMask(parsing, feather: 5), mask.maximum >= 0.01 else {
            return frame
        }

        let s = Float(strength) / 100.0
        var hsv = ColorConvert.rgbToHSV(frame)
        for pixel in 0..<(frame.width * frame.height) {
            let m = mask.data[pixel]
            let base = pixel * Image.channels
            let saturation = Float(hsv.data[base + 1]) * (1 - s * 0.5 * m)
            let value = Float(hsv.data[base + 2]) + s * 35.0 * m
            hsv.data[base + 1] = clampToByte(saturation)
            hsv.data[base + 2] = clampToByte(value)
        }
        let result = ColorConvert.hsvToRGB(hsv)
        return blend(result: result, original: frame, mask: mask)
    }

    // MARK: - Eyes

    /// `apply_eye_sharpen` — unsharp mask over the eye and brow parsing region.
    public static func eyeSharpen(_ frame: Image, parsing: LabelImage?, strength: Int) -> Image {
        guard strength > 0, let parsing = parsing else { return frame }
        let mask = Blur.gaussian(parsing.mask(labels: ParseLabelSet.eyeSharpen), ksize: 7, sigma: 0)
        if mask.maximum < 0.01 { return frame }

        let s = Float(strength) / 100.0
        let blurred = Blur.gaussian(frame, ksize: 0, sigma: 2.0)
        // cv2.addWeighted saturates per pixel before any later clipping.
        var sharpened = Image(width: frame.width, height: frame.height)
        let alpha = 1.0 + s * 1.5
        let beta = -s * 1.5
        for index in frame.data.indices {
            sharpened.data[index] = clampToByte(
                Float(frame.data[index]) * alpha + Float(blurred.data[index]) * beta)
        }
        return blend(result: sharpened, original: frame, mask: mask)
    }

    // MARK: - Skin tone

    /// `apply_skin_tone_even` — pull skin toward its mean colour, then reduce
    /// the redness bias in LAB.
    public static func skinToneEven(_ frame: Image, skinMask: FloatImage?, strength: Int) -> Image {
        guard strength > 0, let skinMask = skinMask else { return frame }
        if skinMask.maximum < 0.01 { return frame }

        let maskSum = skinMask.sum
        if maskSum < 10 { return frame }

        let s = Float(strength) / 100.0
        let pixelCount = frame.width * frame.height

        // Mask-weighted mean colour.
        var meanR = 0.0, meanG = 0.0, meanB = 0.0
        for pixel in 0..<pixelCount {
            let m = Double(skinMask.data[pixel])
            let base = pixel * Image.channels
            meanR += Double(frame.data[base]) * m
            meanG += Double(frame.data[base + 1]) * m
            meanB += Double(frame.data[base + 2]) * m
        }
        meanR /= maskSum; meanG /= maskSum; meanB /= maskSum
        let mean: [Float] = [Float(meanR), Float(meanG), Float(meanB)]

        // Blend at most 35% toward uniform; full replacement looks plastic.
        let blendStrength = s * 0.35
        var evened = Image(width: frame.width, height: frame.height)
        for pixel in 0..<pixelCount {
            let m = Swift.min(1, Swift.max(0, skinMask.data[pixel]))
            let amount = blendStrength * m
            let base = pixel * Image.channels
            for channel in 0..<Image.channels {
                let value = Float(frame.data[base + channel]) * (1 - amount) + mean[channel] * amount
                evened.data[base + channel] = clampToByte(value)
            }
        }

        // a channel: positive is red. Pull it down over the skin mask.
        var lab = ColorConvert.rgbToLAB(evened)
        for pixel in 0..<pixelCount {
            let base = pixel * Image.channels
            let adjusted = Float(lab.data[base + 1]) - s * 8.0 * skinMask.data[pixel]
            lab.data[base + 1] = clampToByte(adjusted)
        }
        let result = ColorConvert.labToRGB(lab)
        return blend(result: result, original: frame, mask: skinMask)
    }

    // MARK: - Lips

    /// `apply_lip_color` — saturation and a touch of brightness on the lips.
    public static func lipColor(_ frame: Image, parsing: LabelImage?, strength: Int) -> Image {
        guard strength > 0, let parsing = parsing else { return frame }
        let mask = Blur.gaussian(parsing.mask(labels: ParseLabelSet.lips), ksize: 5, sigma: 0)
        if mask.maximum < 0.01 { return frame }

        let s = Float(strength) / 100.0
        var hsv = ColorConvert.rgbToHSV(frame)
        for pixel in 0..<(frame.width * frame.height) {
            let m = mask.data[pixel]
            let base = pixel * Image.channels
            hsv.data[base + 1] = clampToByte(Float(hsv.data[base + 1]) + s * 40.0 * m)
            hsv.data[base + 2] = clampToByte(Float(hsv.data[base + 2]) + s * 10.0 * m)
        }
        let result = ColorConvert.hsvToRGB(hsv)
        return blend(result: result, original: frame, mask: mask)
    }

    /// `apply_lip_gloss` — lift L* on the lips, then a warm highlight overlay.
    public static func lipGloss(_ frame: Image, parsing: LabelImage?, strength: Int) -> Image {
        guard strength > 0, let parsing = parsing else { return frame }
        let mask = Blur.gaussian(parsing.mask(labels: ParseLabelSet.lips), ksize: 7, sigma: 0)
        if mask.maximum < 0.01 { return frame }

        let s = Float(strength) / 100.0
        var lab = ColorConvert.rgbToLAB(frame)
        for pixel in 0..<(frame.width * frame.height) {
            let base = pixel * Image.channels
            lab.data[base] = clampToByte(Float(lab.data[base]) + 20.0 * s * mask.data[pixel])
        }
        let glossy = ColorConvert.labToRGB(lab)
        return colorOverlay(glossy,
                            mask: mask,
                            color: (255, 215, 220),
                            opacity: Double(strength) * 0.12)
    }

    // MARK: - Overlays

    /// `apply_color_overlay`
    public static func colorOverlay(_ frame: Image,
                                    mask: FloatImage?,
                                    color: (Float, Float, Float),
                                    opacity: Double) -> Image {
        guard opacity > 0, let mask = mask, mask.maximum >= 0.01 else { return frame }
        let strength = Float(Swift.min(Swift.max(opacity / 100.0, 0.0), 1.0))
        var out = Image(width: frame.width, height: frame.height)
        let channels: [Float] = [color.0, color.1, color.2]
        for pixel in 0..<(frame.width * frame.height) {
            let amount = Swift.min(1, Swift.max(0, mask.data[pixel])) * strength
            let base = pixel * Image.channels
            for channel in 0..<Image.channels {
                let value = Float(frame.data[base + channel]) * (1 - amount)
                    + channels[channel] * amount
                out.data[base + channel] = clampToByte(value)
            }
        }
        return out
    }

    // MARK: - Hair

    /// `apply_hair_controls` — hue shift, saturation boost, and a density hint
    /// (which just darkens) over the parsed hair region.
    public static func hairControls(_ frame: Image,
                                    parsing: LabelImage?,
                                    hueShift: Int,
                                    saturation: Int,
                                    density: Int) -> Image {
        guard let parsing = parsing else { return frame }
        if hueShift <= 0 && saturation <= 0 && density <= 0 { return frame }
        let mask = Blur.gaussian(parsing.mask(label: ParseLabel.hair), ksize: 9, sigma: 0)
        if mask.maximum < 0.01 { return frame }

        var hsv = ColorConvert.rgbToHSV(frame)
        for pixel in 0..<(frame.width * frame.height) {
            let m = mask.data[pixel]
            let base = pixel * Image.channels
            if hueShift > 0 {
                var hue = Float(hsv.data[base]) + (Float(hueShift) / 100.0) * 36.0 * m
                // Python's % on floats is always non-negative for a positive
                // modulus; Swift's truncatingRemainder is not.
                hue = hue.truncatingRemainder(dividingBy: 180.0)
                if hue < 0 { hue += 180.0 }
                hsv.data[base] = UInt8(clamping: Int(hue))
            }
            if saturation > 0 {
                hsv.data[base + 1] = clampToByte(
                    Float(hsv.data[base + 1]) + (Float(saturation) / 100.0) * 55.0 * m)
            }
            if density > 0 {
                hsv.data[base + 2] = clampToByte(
                    Float(hsv.data[base + 2]) * (1 - (Float(density) / 100.0) * 0.28 * m))
            }
        }
        let adjusted = ColorConvert.hsvToRGB(hsv)
        return blend(result: adjusted, original: frame, mask: mask)
    }

    // MARK: - Landmark-derived masks

    /// `make_under_eye_mask` — the infraorbital strip below each eye, optionally
    /// intersected with the skin parsing so it never bleeds onto the eye itself.
    public static func underEyeMask(landmarks: [Point2],
                                    roi: ROI,
                                    width: Int,
                                    height: Int,
                                    parsing: LabelImage?) -> FloatImage {
        var mask = FloatImage(width: width, height: height)
        let offset = Point2(Double(roi.x1), Double(roi.y1))

        // `face_h = max(24.0, np.ptp(lms[:min(468, len(lms)), 1]))`
        let limit = Swift.min(Landmarks.faceMeshPointCount, landmarks.count)
        var minY = Double.greatestFiniteMagnitude
        var maxY = -Double.greatestFiniteMagnitude
        for index in 0..<limit {
            minY = Swift.min(minY, landmarks[index].y)
            maxY = Swift.max(maxY, landmarks[index].y)
        }
        let faceHeight = Swift.max(24.0, limit > 0 ? maxY - minY : 0)

        for contour in [Landmarks.leftEyeContour, Landmarks.rightEyeContour] {
            var points: [Point2] = []
            for index in contour where index < landmarks.count {
                points.append(landmarks[index] - offset)
            }
            if points.count < 4 { continue }

            let centerY = points.reduce(0.0) { $0 + $1.y } / Double(points.count)
            var lower = points.filter { $0.y >= centerY }
            if lower.count < 2 { lower = points }
            lower.sort { $0.x < $1.x }

            let drop = Point2(0, faceHeight * 0.08)
            // Polygon: the lower lid, then the same points reversed and pushed
            // down — a strip rather than a closed blob.
            var polygon = lower
            polygon.append(contentsOf: lower.reversed().map { $0 + drop })
            // The Python casts to int32 before filling.
            let snapped = polygon.map { Point2(Double(Int($0.x)), Double(Int($0.y))) }
            Draw.fillPolygon(&mask, points: snapped, value: 1.0)
        }

        if let parsing = parsing, parsing.width == width, parsing.height == height {
            let skin = parsing.mask(labels: ParseLabelSet.skinSmooth)
            mask = mask.multiplied(by: skin)
        }
        return Blur.gaussian(mask, ksize: 13, sigma: 0)
    }

    /// `make_blush_mask` — an ellipse over each cheek group.
    public static func blushMask(landmarks: [Point2],
                                 roi: ROI,
                                 width: Int,
                                 height: Int) -> FloatImage {
        var mask = FloatImage(width: width, height: height)
        let offset = Point2(Double(roi.x1), Double(roi.y1))

        for cheek in [Landmarks.leftCheek, Landmarks.rightCheek] {
            var points: [Point2] = []
            for index in cheek where index < landmarks.count {
                points.append(landmarks[index] - offset)
            }
            if points.count < 3 { continue }

            let centerX = points.reduce(0.0) { $0 + $1.x } / Double(points.count)
            let centerY = points.reduce(0.0) { $0 + $1.y } / Double(points.count)
            let spanX = (points.map { $0.x }.max() ?? 0) - (points.map { $0.x }.min() ?? 0)
            let spanY = (points.map { $0.y }.max() ?? 0) - (points.map { $0.y }.min() ?? 0)
            let radiusX = Swift.max(10, Int(spanX * 0.45))
            let radiusY = Swift.max(8, Int(spanY * 0.55))

            Draw.fillEllipse(&mask,
                             centerX: Int(centerX),
                             centerY: Int(centerY),
                             radiusX: radiusX,
                             radiusY: radiusY,
                             value: 1.0)
        }
        return Blur.gaussian(mask, ksize: 25, sigma: 0)
    }

    /// `make_eye_shadow_mask` — the eye and brow region, dilated then feathered.
    /// Returns nil when the parsing found nothing, matching the Python.
    public static func eyeShadowMask(_ parsing: LabelImage?) -> FloatImage? {
        guard let parsing = parsing else { return nil }
        let mask = parsing.mask(labels: ParseLabelSet.eyeShadowSource)
        if mask.maximum < 0.01 { return nil }
        let dilated = Morphology.dilate(mask, kernelSize: 9)
        return Blur.gaussian(dilated, ksize: 15, sigma: 0)
    }

    // MARK: - Teeth hint overlay (preview only)

    /// `apply_teeth_hint_overlay` — tints the whitening target and outlines it.
    public static func teethHintOverlay(_ frame: Image, mask: FloatImage?) -> Image {
        guard let mask = mask, mask.maximum >= 0.01 else { return frame }
        let overlayColor: [Float] = [137, 180, 250]
        let edgeColor: [Float] = [243, 139, 168]

        var out = Image(width: frame.width, height: frame.height)
        for pixel in 0..<(frame.width * frame.height) {
            let amount = Swift.min(1, Swift.max(0, mask.data[pixel])) * 0.38
            let base = pixel * Image.channels
            for channel in 0..<Image.channels {
                let value = Float(frame.data[base + channel]) * (1 - amount)
                    + overlayColor[channel] * amount
                out.data[base + channel] = clampToByte(value)
            }
        }

        let edges = Morphology.canny(mask: mask, threshold: 0.08,
                                     lowThreshold: 40, highThreshold: 120)
        for pixel in 0..<(frame.width * frame.height) where edges[pixel] > 0 {
            let base = pixel * Image.channels
            for channel in 0..<Image.channels {
                out.data[base + channel] = clampToByte(edgeColor[channel])
            }
        }
        return out
    }

    /// `apply_teeth_hint_rois`
    public static func teethHintROIs(_ frame: Image,
                                     hints: [(roi: ROI, mask: FloatImage)]) -> Image {
        if hints.isEmpty { return frame }
        var result = frame
        for hint in hints {
            if hint.roi.isEmpty { continue }
            let region = result.cropped(hint.roi)
            if region.isEmpty { continue }
            if hint.mask.width != region.width || hint.mask.height != region.height { continue }
            result.paste(teethHintOverlay(region, mask: hint.mask), at: hint.roi)
        }
        return result
    }
}
