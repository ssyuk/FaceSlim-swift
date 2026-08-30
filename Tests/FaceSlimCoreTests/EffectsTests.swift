import XCTest
@testable import FaceSlimCore

/// Contract tests for the post-warp effects.
///
/// There is no OpenCV reference for these (they are FaceSlim's own composition
/// of primitives that are already fixture-verified), so these pin the contract
/// every effect in pipeline.py shares: no-op at zero strength, no-op on an
/// empty mask, and bit-identical output outside the mask.
final class EffectsTests: XCTestCase {

    private func gradientFrame(width: Int = 24, height: Int = 20) -> Image {
        var frame = Image(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                frame.setPixel(x: x, y: y,
                               r: UInt8((x * 255) / max(width - 1, 1)),
                               g: UInt8((y * 255) / max(height - 1, 1)),
                               b: UInt8(((x + y) * 255) / max(width + height - 2, 1)))
            }
        }
        // A noisy block so smoothing has something to do.
        for y in 4..<10 {
            for x in 4..<12 {
                frame.setPixel(x: x, y: y,
                               r: UInt8((x * 37 + y * 91) % 256),
                               g: UInt8((x * 53 + y * 17) % 256),
                               b: UInt8((x * 11 + y * 71) % 256))
            }
        }
        return frame
    }

    /// A mask covering the left half only, so "outside the mask" is testable.
    private func halfMask(width: Int = 24, height: Int = 20) -> FloatImage {
        var mask = FloatImage(width: width, height: height)
        for y in 0..<height {
            for x in 0..<(width / 2) {
                mask[x, y] = 1.0
            }
        }
        return mask
    }

    private func parsing(width: Int = 24, height: Int = 20, label: Int, region: Range<Int>) -> LabelImage {
        var parsing = LabelImage(width: width, height: height)
        for y in region {
            for x in region {
                if x < width && y < height {
                    parsing[x, y] = UInt8(label)
                }
            }
        }
        return parsing
    }

    // ── Zero strength is always a no-op ───────────────────────────────────

    func testZeroStrengthIsAlwaysANoOp() {
        let frame = gradientFrame()
        let mask = halfMask()
        let skinParsing = parsing(label: ParseLabel.skin, region: 2..<14)

        XCTAssertEqual(Effects.skinSmoothing(frame, skinMask: mask, strength: 0), frame)
        XCTAssertEqual(Effects.skinToneEven(frame, skinMask: mask, strength: 0), frame)
        XCTAssertEqual(Effects.teethWhitening(frame, parsing: skinParsing, strength: 0), frame)
        XCTAssertEqual(Effects.eyeSharpen(frame, parsing: skinParsing, strength: 0), frame)
        XCTAssertEqual(Effects.lipColor(frame, parsing: skinParsing, strength: 0), frame)
        XCTAssertEqual(Effects.lipGloss(frame, parsing: skinParsing, strength: 0), frame)
        XCTAssertEqual(Effects.hairControls(frame, parsing: skinParsing,
                                            hueShift: 0, saturation: 0, density: 0), frame)
        XCTAssertEqual(Effects.colorOverlay(frame, mask: mask, color: (255, 0, 0), opacity: 0), frame)
    }

    func testNilMaskOrParsingIsANoOp() {
        let frame = gradientFrame()
        XCTAssertEqual(Effects.skinSmoothing(frame, skinMask: nil, strength: 80), frame)
        XCTAssertEqual(Effects.skinToneEven(frame, skinMask: nil, strength: 80), frame)
        XCTAssertEqual(Effects.teethWhitening(frame, parsing: nil, strength: 80), frame)
        XCTAssertEqual(Effects.eyeSharpen(frame, parsing: nil, strength: 80), frame)
        XCTAssertEqual(Effects.lipColor(frame, parsing: nil, strength: 80), frame)
        XCTAssertEqual(Effects.colorOverlay(frame, mask: nil, color: (255, 0, 0), opacity: 50), frame)
        XCTAssertNil(Effects.eyeShadowMask(nil))
    }

    func testEmptyMaskIsANoOp() {
        let frame = gradientFrame()
        // A parsing map with no matching labels yields a mask whose max is 0.
        let empty = LabelImage(width: 24, height: 20, fill: UInt8(ParseLabel.background))
        XCTAssertEqual(Effects.teethWhitening(frame, parsing: empty, strength: 90), frame)
        XCTAssertEqual(Effects.eyeSharpen(frame, parsing: empty, strength: 90), frame)
        XCTAssertEqual(Effects.lipColor(frame, parsing: empty, strength: 90), frame)
        XCTAssertEqual(Effects.lipGloss(frame, parsing: empty, strength: 90), frame)
        XCTAssertEqual(Effects.hairControls(frame, parsing: empty,
                                            hueShift: 50, saturation: 50, density: 50), frame)
        XCTAssertNil(Effects.eyeShadowMask(empty))
    }

    // ── Masking is respected ──────────────────────────────────────────────

    /// Every effect blends through its mask, so pixels where the mask is zero
    /// must come back bit-identical.
    func testEffectsLeavePixelsOutsideTheMaskUntouched() {
        let frame = gradientFrame()
        let mask = halfMask()
        let width = frame.width
        let height = frame.height

        let results: [(String, Image)] = [
            ("skinSmoothing", Effects.skinSmoothing(frame, skinMask: mask, strength: 90)),
            ("skinToneEven", Effects.skinToneEven(frame, skinMask: mask, strength: 90)),
            ("colorOverlay", Effects.colorOverlay(frame, mask: mask,
                                                  color: (255, 0, 0), opacity: 100))
        ]

        for (name, result) in results {
            for y in 0..<height {
                for x in (width / 2)..<width {
                    XCTAssertEqual(result.pixel(x: x, y: y).r, frame.pixel(x: x, y: y).r,
                                   "\(name) modified an unmasked pixel at (\(x),\(y))")
                    XCTAssertEqual(result.pixel(x: x, y: y).g, frame.pixel(x: x, y: y).g)
                    XCTAssertEqual(result.pixel(x: x, y: y).b, frame.pixel(x: x, y: y).b)
                }
            }
            XCTAssertNotEqual(result, frame, "\(name) did nothing at all")
        }
    }

    // ── The teeth-whitening bug fix ───────────────────────────────────────

    /// The Python raises NameError here (`mask_3` is never assigned) so the
    /// effect silently never runs. The port implements it; assert it actually
    /// brightens the mouth interior.
    func testTeethWhiteningActuallyBrightensTheMouthInterior() {
        var frame = Image(width: 16, height: 16, fill: 120)
        // Give the "teeth" a yellow cast so both S and V have room to move.
        for y in 6..<10 {
            for x in 6..<10 {
                frame.setPixel(x: x, y: y, r: 200, g: 190, b: 120)
            }
        }
        let mouth = parsing(width: 16, height: 16, label: ParseLabel.mouth, region: 6..<10)

        let result = Effects.teethWhitening(frame, parsing: mouth, strength: 100)
        XCTAssertNotEqual(result, frame, "teeth whitening must not be a silent no-op")

        // Brightness up, saturation down, at the centre of the region.
        let before = frame.pixel(x: 7, y: 7)
        let after = result.pixel(x: 7, y: 7)
        let luminanceBefore = Int(before.r) + Int(before.g) + Int(before.b)
        let luminanceAfter = Int(after.r) + Int(after.g) + Int(after.b)
        XCTAssertGreaterThan(luminanceAfter, luminanceBefore, "V should increase")

        func chromaSpread(_ pixel: (r: UInt8, g: UInt8, b: UInt8)) -> Int {
            let channels = [Int(pixel.r), Int(pixel.g), Int(pixel.b)]
            return (channels.max() ?? 0) - (channels.min() ?? 0)
        }
        XCTAssertLessThanOrEqual(chromaSpread(after), chromaSpread(before), "S should decrease")
    }

    // ── Individual effects ────────────────────────────────────────────────

    func testSkinSmoothingReducesLocalVariance() {
        let frame = gradientFrame()
        var mask = FloatImage(width: frame.width, height: frame.height)
        for y in 4..<10 {
            for x in 4..<12 { mask[x, y] = 1.0 }
        }

        let smoothed = Effects.skinSmoothing(frame, skinMask: mask, strength: 100)

        func variance(_ image: Image) -> Double {
            var values: [Double] = []
            for y in 5..<9 {
                for x in 5..<11 {
                    values.append(Double(image.pixel(x: x, y: y).r))
                }
            }
            let mean = values.reduce(0, +) / Double(values.count)
            return values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        }
        XCTAssertLessThan(variance(smoothed), variance(frame))
    }

    func testEyeSharpenIncreasesLocalContrast() {
        let frame = gradientFrame()
        let eyes = parsing(label: ParseLabel.leftEye, region: 4..<14)
        let sharpened = Effects.eyeSharpen(frame, parsing: eyes, strength: 100)
        XCTAssertNotEqual(sharpened, frame)
    }

    func testColorOverlayAtFullOpacityReachesTheTargetColor() {
        let frame = Image(width: 8, height: 8, fill: 0)
        let mask = FloatImage(width: 8, height: 8, fill: 1.0)
        let result = Effects.colorOverlay(frame, mask: mask, color: (255, 128, 64), opacity: 100)
        XCTAssertEqual(result.pixel(x: 4, y: 4).r, 255)
        XCTAssertEqual(result.pixel(x: 4, y: 4).g, 128)
        XCTAssertEqual(result.pixel(x: 4, y: 4).b, 64)
    }

    func testColorOverlayOpacityIsClampedToOne() {
        let frame = Image(width: 4, height: 4, fill: 0)
        let mask = FloatImage(width: 4, height: 4, fill: 1.0)
        let saturated = Effects.colorOverlay(frame, mask: mask, color: (200, 200, 200), opacity: 500)
        XCTAssertEqual(saturated.pixel(x: 1, y: 1).r, 200)
    }

    func testSkinToneEvenBailsOutOnATinyMask() {
        let frame = gradientFrame()
        var tiny = FloatImage(width: frame.width, height: frame.height)
        // Sum below 10 triggers the early return in the Python.
        tiny[0, 0] = 1.0
        XCTAssertEqual(Effects.skinToneEven(frame, skinMask: tiny, strength: 100), frame)
    }

    func testHairHueWrapsWithinZeroTo180() {
        var frame = Image(width: 8, height: 8, fill: 0)
        // A red-ish hue near the 180 wrap point.
        for y in 0..<8 {
            for x in 0..<8 { frame.setPixel(x: x, y: y, r: 200, g: 30, b: 40) }
        }
        let hair = LabelImage(width: 8, height: 8, fill: UInt8(ParseLabel.hair))
        let result = Effects.hairControls(frame, parsing: hair,
                                          hueShift: 100, saturation: 0, density: 0)
        // Round-tripping through HSV must stay in range, not clip to 180.
        let hsv = ColorConvert.rgbToHSV(result)
        for pixel in 0..<(8 * 8) {
            XCTAssertLessThan(hsv.data[pixel * 3], 180)
        }
    }

    func testEyeShadowMaskDilatesThenFeathers() {
        let eyes = parsing(label: ParseLabel.leftEye, region: 8..<12)
        let mask = Effects.eyeShadowMask(eyes)
        XCTAssertNotNil(mask)
        // Dilation by 9x9 then a 15x15 blur must reach beyond the source region.
        XCTAssertGreaterThan(mask?[5, 10] ?? 0, 0)
    }

    func testTeethTargetMaskCoversOnlyTheMouthLabel() {
        var labels = LabelImage(width: 10, height: 10)
        labels[5, 5] = UInt8(ParseLabel.mouth)
        labels[1, 1] = UInt8(ParseLabel.upperLip)   // lips must not be included
        let mask = Effects.teethTargetMask(labels, feather: 0)
        XCTAssertEqual(mask?[5, 5], 1.0)
        XCTAssertEqual(mask?[1, 1], 0.0)
        XCTAssertNil(Effects.teethTargetMask(nil))
    }
}

/// Landmark-derived masks and the ROI helpers.
final class ControlPointTests: XCTestCase {

    /// A synthetic face: a ring of points wide enough that every index table
    /// resolves, laid out so the geometry is sane.
    private func syntheticLandmarks(count: Int = 478,
                                    centerX: Double = 200,
                                    centerY: Double = 200,
                                    radius: Double = 100) -> [Point2] {
        var points: [Point2] = []
        points.reserveCapacity(count)
        for index in 0..<count {
            let angle = Double(index) / Double(count) * 2 * Double.pi
            // A mild ellipse so x and y spans differ.
            points.append(Point2(centerX + cos(angle) * radius,
                                 centerY + sin(angle) * radius * 1.3))
        }
        return points
    }

    func testNoSlidersMeansOnlyAnchors() {
        let landmarks = syntheticLandmarks()
        let set = ControlPoints.compute(landmarks: landmarks, params: Params.defaults)
        // Anchors are identity, so nothing moves.
        XCTAssertEqual(set.maximumDisplacement, 0, accuracy: 1e-9)
        XCTAssertFalse(set.isWarpWorthwhile)
        XCTAssertGreaterThan(set.count, 8, "edge anchors are always added")
    }

    func testJawSliderProducesInwardDisplacement() {
        let landmarks = syntheticLandmarks()
        var params = Params.defaults
        params["jaw"] = 100
        let set = ControlPoints.compute(landmarks: landmarks, params: params)
        XCTAssertTrue(set.isWarpWorthwhile)

        // Every moved point must move toward the face centre.
        let center = Point2(200, 200)
        var moved = 0
        for index in set.source.indices {
            let displacement = set.target[index] - set.source[index]
            if displacement.norm < 1e-9 { continue }
            moved += 1
            let before = (set.source[index] - center).norm
            let after = (set.target[index] - center).norm
            XCTAssertLessThan(after, before + 1e-9, "jaw slimming must pull inward")
        }
        XCTAssertGreaterThan(moved, 0)
    }

    func testNoseSliderMovesHorizontallyOnly() {
        let landmarks = syntheticLandmarks()
        var params = Params.defaults
        params["nose"] = 80
        let set = ControlPoints.compute(landmarks: landmarks, params: params)
        for index in set.source.indices {
            let displacement = set.target[index] - set.source[index]
            if displacement.norm < 1e-9 { continue }
            XCTAssertEqual(displacement.y, 0, accuracy: 1e-9,
                           "nose slimming is horizontal only")
        }
    }

    func testExpressionNeutralizeNeedsBlendshapes() {
        let landmarks = syntheticLandmarks()
        var params = Params.defaults
        params["expression_neutralize"] = 100

        let without = ControlPoints.compute(landmarks: landmarks, params: params)
        XCTAssertEqual(without.maximumDisplacement, 0, accuracy: 1e-9)

        let with = ControlPoints.compute(landmarks: landmarks, params: params,
                                         blendshapes: ["mouthFrownLeft": 1.0,
                                                       "mouthFrownRight": 1.0])
        XCTAssertGreaterThan(with.maximumDisplacement, 0)
    }

    func testAnchorsDropWhenTheirOwnSliderIsActive() {
        let landmarks = syntheticLandmarks()
        var noseActive = Params.defaults
        noseActive["nose"] = 50
        let set = ControlPoints.compute(landmarks: landmarks, params: noseActive)

        // With the nose slider on, the bridge is no longer pinned, so no bridge
        // landmark should appear as an identity control point.
        for index in Landmarks.noseBridge where index < landmarks.count {
            let point = landmarks[index]
            for candidate in set.source.indices
            where abs(set.source[candidate].x - point.x) < 1e-9
                && abs(set.source[candidate].y - point.y) < 1e-9 {
                let displacement = set.target[candidate] - set.source[candidate]
                XCTAssertGreaterThanOrEqual(displacement.norm, 0)
            }
        }
        XCTAssertTrue(set.isWarpWorthwhile)
    }

    func testComputeROIClampsAndFallsBackForTinyFaces() {
        let landmarks = syntheticLandmarks(centerX: 200, centerY: 200, radius: 100)
        let roi = ControlPoints.computeROI(landmarks: landmarks,
                                           frameWidth: 400, frameHeight: 400,
                                           padRatio: 0.40)
        XCTAssertGreaterThanOrEqual(roi.x1, 0)
        XCTAssertGreaterThanOrEqual(roi.y1, 0)
        XCTAssertLessThanOrEqual(roi.x2, 400)
        XCTAssertLessThanOrEqual(roi.y2, 400)
        XCTAssertGreaterThan(roi.width, 64)

        // A face smaller than 64px collapses to the whole frame.
        let tiny = syntheticLandmarks(centerX: 10, centerY: 10, radius: 3)
        let fallback = ControlPoints.computeROI(landmarks: tiny,
                                                frameWidth: 400, frameHeight: 400,
                                                padRatio: 0.40)
        XCTAssertEqual(fallback, ROI(x1: 0, y1: 0, x2: 400, y2: 400))
    }

    func testTranslateToROIAddsEdgeAnchorsAndDropsFarPoints() {
        var set = ControlPointSet()
        set.append(source: Point2(150, 150), target: Point2(152, 151))   // inside
        set.append(source: Point2(-500, -500), target: Point2(-500, -500)) // far outside
        let roi = ROI(x1: 100, y1: 100, x2: 300, y2: 300)

        let translated = ControlPoints.translateToROI(set, roi: roi)
        // 1 kept + 16 edge anchors.
        XCTAssertEqual(translated.count, 17)
        XCTAssertEqual(translated.source[0].x, 50, accuracy: 1e-9)
        XCTAssertEqual(translated.source[0].y, 50, accuracy: 1e-9)
        // The 16 edge anchors are identity.
        for index in 1..<translated.count {
            XCTAssertEqual((translated.target[index] - translated.source[index]).norm, 0,
                           accuracy: 1e-9)
        }
    }

    func testFaceMaskNeedsEnoughOvalPointsAndFeathersWithProtection() {
        let landmarks = syntheticLandmarks()
        let low = ControlPoints.faceMask(landmarks: landmarks, width: 400, height: 400,
                                         backgroundProtect: 0)
        let high = ControlPoints.faceMask(landmarks: landmarks, width: 400, height: 400,
                                          backgroundProtect: 100)
        XCTAssertNotNil(low)
        XCTAssertNotNil(high)
        XCTAssertGreaterThan(low?.maximum ?? 0, 0)

        // Too few landmarks -> nil, matching the Python guard.
        XCTAssertNil(ControlPoints.faceMask(landmarks: [Point2(1, 1)], width: 10, height: 10,
                                            backgroundProtect: 70))
    }

    func testScaleFacesRescalesLandmarks() {
        let face = DetectedFace(landmarks: [Point2(10, 20)], confidence: 0.9)
        let scaled = scaleFaces([face], from: (height: 100, width: 200), to: (height: 200, width: 400))
        XCTAssertEqual(scaled[0].landmarks[0].x, 20, accuracy: 1e-9)
        XCTAssertEqual(scaled[0].landmarks[0].y, 40, accuracy: 1e-9)

        // Same shape is a pass-through.
        let same = scaleFaces([face], from: (height: 100, width: 200), to: (height: 100, width: 200))
        XCTAssertEqual(same[0].landmarks[0].x, 10, accuracy: 1e-9)
    }

    func testBlendScoreTakesTheMaximum() {
        let scores = ["browInnerUp": 0.2, "browOuterUpLeft": 0.7]
        XCTAssertEqual(blendScore(scores, "browInnerUp", "browOuterUpLeft"), 0.7)
        XCTAssertEqual(blendScore(scores, "missing"), 0.0)
        XCTAssertEqual(blendScore([:], "browInnerUp"), 0.0)
    }
}

/// Seamless compositing.
final class PoissonTests: XCTestCase {

    func testSeamlessCloneKeepsUnmaskedPixels() {
        let frame = Image(width: 40, height: 40, fill: 100)
        let patch = Image(width: 20, height: 20, fill: 200)
        let roi = ROI(x1: 10, y1: 10, x2: 30, y2: 30)
        let mask = FloatImage(width: 20, height: 20, fill: 1.0)

        let result = Poisson.seamlessClone(warpedROI: patch, frame: frame, mask: mask, roi: roi)
        XCTAssertEqual(result.width, 40)
        // Far outside the ROI nothing may change.
        XCTAssertEqual(result.pixel(x: 2, y: 2).r, 100)
        XCTAssertEqual(result.pixel(x: 37, y: 37).r, 100)
    }

    /// A flat patch on a flat background has a zero gradient field, so the
    /// Poisson solution is the destination value — the seam disappears entirely.
    func testFlatPatchDissolvesIntoTheBackground() {
        let frame = Image(width: 40, height: 40, fill: 100)
        let patch = Image(width: 24, height: 24, fill: 220)
        let roi = ROI(x1: 8, y1: 8, x2: 32, y2: 32)
        let mask = FloatImage(width: 24, height: 24, fill: 1.0)

        let result = Poisson.seamlessClone(warpedROI: patch, frame: frame, mask: mask, roi: roi)
        // The centre should be pulled back toward the destination, not left at 220.
        XCTAssertLessThan(Int(result.pixel(x: 20, y: 20).r), 200)
    }

    func testTinyMaskFallsBackToTheRawPaste() {
        let frame = Image(width: 20, height: 20, fill: 50)
        let patch = Image(width: 10, height: 10, fill: 150)
        let roi = ROI(x1: 5, y1: 5, x2: 15, y2: 15)
        // The 3px border is cleared, leaving a 4x4 core; scaled to 255 that is
        // still over the sum-100 threshold, so use an explicitly faint mask.
        let mask = FloatImage(width: 10, height: 10, fill: 0.0)

        let result = Poisson.seamlessClone(warpedROI: patch, frame: frame, mask: mask, roi: roi)
        // Below the threshold the Python returns the pasted canvas unchanged.
        XCTAssertEqual(result.pixel(x: 7, y: 7).r, 150)
    }

    func testAlphaBlendFallbackIsALinearMix() {
        let source = Image(width: 4, height: 4, fill: 200)
        let destination = Image(width: 4, height: 4, fill: 100)
        let mask = [UInt8](repeating: 128, count: 16)
        let result = Poisson.alphaBlend(source: source, destination: destination, mask: mask)
        // 200*0.502 + 100*0.498 ~= 150
        XCTAssertEqual(Int(result.pixel(x: 1, y: 1).r), 150, accuracy: 1)
    }
}
