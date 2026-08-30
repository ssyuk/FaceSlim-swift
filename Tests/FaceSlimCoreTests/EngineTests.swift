import XCTest
@testable import FaceSlimCore

// MARK: - Fakes

/// A deterministic stand-in for MediaPipe, so engine orchestration can be
/// tested without the real landmarker.
final class FakeLandmarkDetector: FaceLandmarkDetecting {
    let maximumFaces: Int
    var faces: [DetectedFace]
    private(set) var timestamps: [Int?] = []
    private(set) var closed = false

    init(maximumFaces: Int = 1, faces: [DetectedFace] = []) {
        self.maximumFaces = maximumFaces
        self.faces = faces
    }

    func detect(_ image: Image, timestampMilliseconds: Int?) -> [DetectedFace] {
        timestamps.append(timestampMilliseconds)
        return faces
    }

    func close() { closed = true }
}

/// Returns a fixed tensor, so preprocessing and post-processing can be checked
/// without a real ONNX model.
final class FakeONNXSession: ONNXSession {
    let inputName = "input"
    let outputNames = ["output"]
    let resolution = ProviderResolution(preference: "cpu",
                                        preferenceLabel: "CPU",
                                        available: ["CPUExecutionProvider"],
                                        providers: ["CPUExecutionProvider"],
                                        selectedProvider: "CPUExecutionProvider",
                                        fallbackReason: "override honored")
    var handler: (ONNXTensor) -> ONNXTensor
    private(set) var lastInput: ONNXTensor?

    init(handler: @escaping (ONNXTensor) -> ONNXTensor) {
        self.handler = handler
    }

    func run(input: ONNXTensor) throws -> ONNXTensor {
        lastInput = input
        return handler(input)
    }
}

// MARK: - Tensor conversion

final class TensorConvertTests: XCTestCase {

    func testNCHWLayoutAndNormalization() {
        var image = Image(width: 2, height: 1)
        image.setPixel(x: 0, y: 0, r: 255, g: 0, b: 0)
        image.setPixel(x: 1, y: 0, r: 0, g: 255, b: 0)

        let tensor = TensorConvert.nchw(image, scale: 1.0 / 255.0,
                                        mean: (0, 0, 0), std: (1, 1, 1))
        XCTAssertEqual(tensor.shape, [1, 3, 1, 2])
        // Planar: all R, then all G, then all B.
        XCTAssertEqual(tensor.data[0], 1.0, accuracy: 1e-6)   // R at pixel 0
        XCTAssertEqual(tensor.data[1], 0.0, accuracy: 1e-6)   // R at pixel 1
        XCTAssertEqual(tensor.data[2], 0.0, accuracy: 1e-6)   // G at pixel 0
        XCTAssertEqual(tensor.data[3], 1.0, accuracy: 1e-6)   // G at pixel 1
    }

    func testImageNetNormalizationMatchesBiSeNetPreprocessing() {
        let image = Image(width: 1, height: 1, fill: 255)
        let tensor = TensorConvert.nchw(image, scale: 1.0 / 255.0,
                                        mean: FaceParsingEngine.mean,
                                        std: FaceParsingEngine.std)
        XCTAssertEqual(tensor.data[0], (1.0 - 0.485) / 0.229, accuracy: 1e-5)
        XCTAssertEqual(tensor.data[1], (1.0 - 0.456) / 0.224, accuracy: 1e-5)
        XCTAssertEqual(tensor.data[2], (1.0 - 0.406) / 0.225, accuracy: 1e-5)
    }

    func testSignedUnitMatchesGFPGANPreprocessing() {
        let mid = Image(width: 1, height: 1, fill: 128)
        let tensor = TensorConvert.nchwSignedUnit(mid)
        // 128/127.5 - 1 = 0.00392...
        XCTAssertEqual(tensor.data[0], 128.0 / 127.5 - 1.0, accuracy: 1e-5)

        let black = TensorConvert.nchwSignedUnit(Image(width: 1, height: 1, fill: 0))
        XCTAssertEqual(black.data[0], -1.0, accuracy: 1e-6)
    }

    /// `_onnx_output_to_rgb` sniffs the output range. All three branches.
    func testOutputRangeDetection() {
        let plane = 4
        func tensor(_ values: [Float]) -> ONNXTensor {
            return ONNXTensor(shape: [1, 3, 2, 2], data: values)
        }

        // min < -0.05  ->  (x + 1) * 127.5
        let signed = tensor([Float](repeating: -1.0, count: 3 * plane))
        XCTAssertEqual(TensorConvert.rgbImage(from: signed)?.data.first, 0)

        // max <= 2.0  ->  x * 255
        let unit = tensor([Float](repeating: 1.0, count: 3 * plane))
        XCTAssertEqual(TensorConvert.rgbImage(from: unit)?.data.first, 255)

        // otherwise already 0-255
        let bytes = tensor([Float](repeating: 200.0, count: 3 * plane))
        XCTAssertEqual(TensorConvert.rgbImage(from: bytes)?.data.first, 200)
    }

    func testOutputTransposesPlanarToInterleaved() {
        // Two pixels: R plane [10, 20], G plane [30, 40], B plane [50, 60].
        let tensor = ONNXTensor(shape: [1, 3, 1, 2],
                                data: [10, 20, 30, 40, 50, 60])
        let image = TensorConvert.rgbImage(from: tensor)
        XCTAssertEqual(image?.pixel(x: 0, y: 0).r, 10)
        XCTAssertEqual(image?.pixel(x: 0, y: 0).g, 30)
        XCTAssertEqual(image?.pixel(x: 0, y: 0).b, 50)
        XCTAssertEqual(image?.pixel(x: 1, y: 0).r, 20)
    }

    func testRejectsUnusableShapes() {
        XCTAssertNil(TensorConvert.rgbImage(from: ONNXTensor(shape: [4], data: [1, 2, 3, 4])))
        XCTAssertNil(TensorConvert.rgbImage(from: ONNXTensor(shape: [1, 5, 1, 1],
                                                             data: [1, 2, 3, 4, 5])))
    }
}

// MARK: - Bounded cache

final class BoundedCacheTests: XCTestCase {

    /// The Python evicts `next(iter(dict))`, which is the oldest *inserted*
    /// key, not the least recently used.
    func testEvictsOldestInsertedEntry() {
        var cache = BoundedCache<Int, String>(limit: 3)
        cache[1] = "a"
        cache[2] = "b"
        cache[3] = "c"
        _ = cache[1]              // a read must not change eviction order
        cache[4] = "d"

        XCTAssertNil(cache[1], "oldest inserted key should have been evicted")
        XCTAssertEqual(cache[2], "b")
        XCTAssertEqual(cache[4], "d")
        XCTAssertEqual(cache.count, 3)
    }

    func testOverwriteDoesNotDuplicateOrder() {
        var cache = BoundedCache<Int, String>(limit: 2)
        cache[1] = "a"
        cache[1] = "a2"
        cache[2] = "b"
        XCTAssertEqual(cache[1], "a2")
        XCTAssertEqual(cache[2], "b")
        XCTAssertEqual(cache.count, 2)
    }
}

// MARK: - MODNet preprocessing

final class MattingPreprocessTests: XCTestCase {

    /// Port of `_preprocess`. Expected values were computed from the Python
    /// directly, because the rescale branch is easy to misread: it fires when
    /// the *longest* side is under 512 OR the *shortest* side is over 512, so a
    /// 400x300 image is scaled UP, not merely floored.
    func testPreprocessSizeSnapsToMultiplesOf32() {
        // Downscale: shortest side (1080) is over 512.
        let landscape = MattingRefinementEngine.preprocessSize(width: 1920, height: 1080)
        XCTAssertEqual(landscape.width, 896)
        XCTAssertEqual(landscape.height, 512)

        let portrait = MattingRefinementEngine.preprocessSize(width: 1080, height: 1920)
        XCTAssertEqual(portrait.width, 512)
        XCTAssertEqual(portrait.height, 896)

        // Upscale: longest side (400) is under 512.
        let small = MattingRefinementEngine.preprocessSize(width: 400, height: 300)
        XCTAssertEqual(small.width, 672)
        XCTAssertEqual(small.height, 512)

        // Left alone (apart from the /32 floor): 600 >= 512 and 400 <= 512.
        let inBand = MattingRefinementEngine.preprocessSize(width: 600, height: 400)
        XCTAssertEqual(inBand.width, 576)
        XCTAssertEqual(inBand.height, 384)

        for size in [landscape, portrait, small, inBand] {
            XCTAssertEqual(size.width % 32, 0)
            XCTAssertEqual(size.height % 32, 0)
        }
    }

    func testPreprocessSizeNeverGoesBelow32() {
        let tiny = MattingRefinementEngine.preprocessSize(width: 10, height: 10)
        XCTAssertGreaterThanOrEqual(tiny.width, 32)
        XCTAssertGreaterThanOrEqual(tiny.height, 32)
        XCTAssertEqual(tiny.width, 512, "a 10x10 input is scaled up to the 512 band")
    }
}

// MARK: - Tiled upscale

final class UpscaleTilingTests: XCTestCase {

    /// Port of `test_tiled_upscale_covers_last_row_and_column`.
    ///
    /// The Python regression was that the final partial tile was dropped,
    /// leaving the last row and column black.
    func testTiledUpscaleCoversLastRowAndColumn() {
        let stage = UpscalePostStage(stubbedSession: nil)
        // A deterministic 2x nearest, standing in for the model.
        stage.tileRunner = { tile in
            var out = Image(width: tile.width * 2, height: tile.height * 2)
            for y in 0..<out.height {
                for x in 0..<out.width {
                    let pixel = tile.pixel(x: x / 2, y: y / 2)
                    out.setPixel(x: x, y: y, r: pixel.r, g: pixel.g, b: pixel.b)
                }
            }
            return out
        }

        var image = Image(width: 131, height: 130, fill: 0)
        image.setPixel(x: 130, y: 129, r: 10, g: 20, b: 30)

        let upscaled = stage.upscale(image, tileSize: 128)

        XCTAssertEqual(upscaled.width, 262)
        XCTAssertEqual(upscaled.height, 260)
        let corner = upscaled.pixel(x: 261, y: 259)
        XCTAssertEqual(corner.r, 10)
        XCTAssertEqual(corner.g, 20)
        XCTAssertEqual(corner.b, 30)
    }

    func testSmallImageSkipsTiling() {
        let stage = UpscalePostStage(stubbedSession: nil)
        var calls = 0
        stage.tileRunner = { tile in
            calls += 1
            return Image(width: tile.width * 2, height: tile.height * 2, fill: 77)
        }
        let result = stage.upscale(Image(width: 64, height: 64, fill: 1), tileSize: 512)
        XCTAssertEqual(calls, 1, "an image inside one tile runs the model once")
        XCTAssertEqual(result.width, 128)
    }

    func testTileSizeIsClamped() {
        let stage = UpscalePostStage(stubbedSession: nil)
        stage.tileRunner = { tile in
            Image(width: tile.width * 2, height: tile.height * 2, fill: 5)
        }
        // 0 becomes the 512 default, so a 200px image needs no tiling.
        let result = stage.upscale(Image(width: 200, height: 200, fill: 1), tileSize: 0)
        XCTAssertEqual(result.width, 400)
    }
}

// MARK: - Temporal filters

final class OneEuroFilterTests: XCTestCase {

    /// Port of `test_filter_accepts_zero_timestamp` — 0.0 is a real timestamp,
    /// not a missing one.
    func testFilterAcceptsZeroTimestamp() {
        let filter = OneEuroFilter(frequency: 30)
        let points = [Point2(100, 200)]

        let first = filter.filter(points: points, timestamp: 0.0)
        let second = filter.filter(points: points, timestamp: 0.033)

        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
    }

    /// Port of `test_filter_reset_clears_state`.
    func testResetClearsState() {
        let filter = OneEuroFilter(frequency: 30)
        _ = filter.filter(points: [Point2(100, 200)], timestamp: 0.0)
        XCTAssertTrue(filter.hasState)
        filter.reset()
        XCTAssertFalse(filter.hasState)
        XCTAssertNil(filter.lastTimestamp)
    }

    func testFirstCallPassesThroughUnchanged() {
        let filter = OneEuroFilter()
        let points = [Point2(10, 20), Point2(30, 40)]
        let result = filter.filter(points: points, timestamp: 0.0)
        XCTAssertEqual(result[0].x, 10, accuracy: 1e-9)
        XCTAssertEqual(result[1].y, 40, accuracy: 1e-9)
    }

    func testFilterDampsAStepChange() {
        let filter = OneEuroFilter(frequency: 30, minCutoff: 1.0, beta: 0.0)
        _ = filter.filter(points: [Point2(0, 0)], timestamp: 0.0)
        let stepped = filter.filter(points: [Point2(100, 0)], timestamp: 1.0 / 30.0)
        XCTAssertGreaterThan(stepped[0].x, 0)
        XCTAssertLessThan(stepped[0].x, 100, "a step must be damped, not passed through")
    }

    func testChangingPointCountResetsCleanly() {
        let filter = OneEuroFilter()
        _ = filter.filter(points: [Point2(1, 1)], timestamp: 0.0)
        let resized = filter.filter(points: [Point2(5, 5), Point2(6, 6)], timestamp: 0.1)
        XCTAssertEqual(resized.count, 2)
        XCTAssertEqual(resized[0].x, 5, accuracy: 1e-9)
    }
}

final class TemporalMaskSmootherTests: XCTestCase {

    func testFirstMaskPassesThrough() {
        let smoother = TemporalMaskSmoother(alpha: 0.35)
        let mask = FloatImage(width: 4, height: 4, fill: 1.0)
        XCTAssertEqual(smoother.smooth(mask), mask)
    }

    func testEMAMovesTowardTheNewMask() {
        let smoother = TemporalMaskSmoother(alpha: 0.5)
        _ = smoother.smooth(FloatImage(width: 2, height: 2, fill: 0.0))
        let blended = smoother.smooth(FloatImage(width: 2, height: 2, fill: 1.0))
        XCTAssertEqual(blended.data[0], 0.5, accuracy: 1e-6)
        let again = smoother.smooth(FloatImage(width: 2, height: 2, fill: 1.0))
        XCTAssertEqual(again.data[0], 0.75, accuracy: 1e-6)
    }

    func testShapeChangeResetsHistory() {
        let smoother = TemporalMaskSmoother(alpha: 0.5)
        _ = smoother.smooth(FloatImage(width: 2, height: 2, fill: 0.0))
        let resized = smoother.smooth(FloatImage(width: 4, height: 4, fill: 1.0))
        XCTAssertEqual(resized.data[0], 1.0, accuracy: 1e-6)
    }

    func testFacesAreTrackedIndependently() {
        let smoother = TemporalMaskSmoother(alpha: 0.5)
        _ = smoother.smooth(FloatImage(width: 2, height: 2, fill: 0.0), faceIndex: 0)
        let otherFace = smoother.smooth(FloatImage(width: 2, height: 2, fill: 1.0), faceIndex: 1)
        XCTAssertEqual(otherFace.data[0], 1.0, accuracy: 1e-6, "face 1 has its own history")
    }
}

final class OpticalFlowPropagatorTests: XCTestCase {

    func testKeyframeCadence() {
        let propagator = OpticalFlowPropagator(keyframeInterval: 4)
        XCTAssertTrue(propagator.shouldComputeFull())    // frame 0
        XCTAssertFalse(propagator.shouldComputeFull())   // 1
        XCTAssertFalse(propagator.shouldComputeFull())   // 2
        XCTAssertFalse(propagator.shouldComputeFull())   // 3
        XCTAssertTrue(propagator.shouldComputeFull())    // 4
    }

    func testPropagateReturnsNilWithoutAKeyframe() {
        let propagator = OpticalFlowPropagator()
        let frame = Image(width: 8, height: 8, fill: 100)
        let gray = ColorConvert.rgbToGrayBytes(frame)
        XCTAssertNil(propagator.propagate(gray: gray, width: 8, height: 8, originalFrame: frame))
    }

    /// Without a flow backend the propagator must return nil so the caller
    /// falls back to a full TPS solve — the same contract as the Python's
    /// `except: return None`.
    func testPropagateReturnsNilWithoutAFlowBackend() {
        let previous = OpticalFlowBackend.compute
        OpticalFlowBackend.compute = nil
        defer { OpticalFlowBackend.compute = previous }

        let propagator = OpticalFlowPropagator()
        let original = Image(width: 8, height: 8, fill: 100)
        let warped = Image(width: 8, height: 8, fill: 120)
        let gray = ColorConvert.rgbToGrayBytes(original)
        propagator.storeKeyframe(gray: gray, width: 8, height: 8,
                                 warped: warped, original: original)

        XCTAssertNil(propagator.propagate(gray: gray, width: 8, height: 8, originalFrame: original))
    }

    /// With a zero-flow backend, propagation reproduces the stored displacement.
    func testZeroFlowReproducesTheStoredDisplacement() {
        let previous = OpticalFlowBackend.compute
        OpticalFlowBackend.compute = { _, _, width, height in
            OpticalFlowField(dx: FloatImage(width: width, height: height, fill: 0),
                             dy: FloatImage(width: width, height: height, fill: 0))
        }
        defer { OpticalFlowBackend.compute = previous }

        let propagator = OpticalFlowPropagator()
        let original = Image(width: 8, height: 8, fill: 100)
        let warped = Image(width: 8, height: 8, fill: 120)
        let gray = ColorConvert.rgbToGrayBytes(original)
        propagator.storeKeyframe(gray: gray, width: 8, height: 8,
                                 warped: warped, original: original)

        let propagated = propagator.propagate(gray: gray, width: 8, height: 8,
                                              originalFrame: original)
        XCTAssertNotNil(propagated)
        XCTAssertEqual(propagated?.pixel(x: 4, y: 4).r, 120)
    }

    func testResetClearsEverything() {
        let propagator = OpticalFlowPropagator(keyframeInterval: 4)
        _ = propagator.shouldComputeFull()
        _ = propagator.shouldComputeFull()
        propagator.reset()
        XCTAssertTrue(propagator.shouldComputeFull(), "the counter restarts at a keyframe")
    }
}

// MARK: - Engine orchestration

final class FaceWarpEngineTests: XCTestCase {

    override func tearDown() {
        FaceLandmarkBackend.make = nil
        super.tearDown()
    }

    private func syntheticFace(centerX: Double = 200, centerY: Double = 200) -> DetectedFace {
        var points: [Point2] = []
        for index in 0..<478 {
            let angle = Double(index) / 478.0 * 2 * Double.pi
            points.append(Point2(centerX + cos(angle) * 90, centerY + sin(angle) * 110))
        }
        return DetectedFace(landmarks: points, confidence: 0.95)
    }

    func testImageModeHasNoTemporalState() {
        let engine = FaceWarpEngine(mode: .image)
        XCTAssertNil(engine.maskSmoother, "image mode must be frame-independent")
        XCTAssertNil(engine.flowPropagator)
    }

    func testVideoModeEnablesTemporalState() {
        let engine = FaceWarpEngine(mode: .video)
        XCTAssertNotNil(engine.maskSmoother)
        XCTAssertNotNil(engine.flowPropagator)
    }

    func testVideoModeAdvancesTimestampBy33ms() {
        let detector = FakeLandmarkDetector(faces: [])
        FaceLandmarkBackend.make = { _, _, _ in detector }
        let engine = FaceWarpEngine(mode: .video)

        let frame = Image(width: 16, height: 16, fill: 50)
        _ = engine.detect(frame)
        _ = engine.detect(frame)
        _ = engine.detect(frame)

        XCTAssertEqual(detector.timestamps, [33, 66, 99])
    }

    func testImageModePassesNoTimestamp() {
        let detector = FakeLandmarkDetector(faces: [])
        FaceLandmarkBackend.make = { _, _, _ in detector }
        let engine = FaceWarpEngine(mode: .image)
        _ = engine.detect(Image(width: 8, height: 8, fill: 1))
        XCTAssertEqual(detector.timestamps, [nil])
    }

    func testNoDetectorYieldsNoFaces() {
        FaceLandmarkBackend.make = nil
        let engine = FaceWarpEngine(mode: .image)
        XCTAssertTrue(engine.detect(Image(width: 8, height: 8, fill: 1)).isEmpty)
    }

    func testWarpWithNoEffectiveParamsLeavesTheFrameAlone() {
        let engine = FaceWarpEngine(mode: .image)
        var frame = Image(width: 64, height: 64, fill: 90)
        for y in 20..<40 {
            for x in 20..<40 { frame.setPixel(x: x, y: y, r: 200, g: 150, b: 120) }
        }
        let result = engine.warp(frame, faces: [syntheticFace(centerX: 32, centerY: 32)],
                                 params: Params.defaults)
        XCTAssertEqual(result, frame)
    }

    /// Without a parser, a jaw warp still runs through the landmark-polygon
    /// mask and seamless clone.
    func testJawWarpChangesTheFrame() {
        let engine = FaceWarpEngine(mode: .image)
        var frame = Image(width: 400, height: 400, fill: 60)
        for y in 100..<300 {
            for x in 100..<300 {
                frame.setPixel(x: x, y: y,
                               r: UInt8((x * 3) % 256), g: UInt8((y * 5) % 256), b: 140)
            }
        }
        var params = Params.defaults
        params["jaw"] = 80

        let result = engine.warp(frame, faces: [syntheticFace()], params: params)
        XCTAssertNotEqual(result, frame, "a strong jaw warp must change pixels")
        XCTAssertEqual(result.width, 400)
        XCTAssertEqual(result.height, 400)
    }

    func testWarpSingleImageWithoutFacesStillRunsPostStage() {
        FaceLandmarkBackend.make = { _, _, _ in FakeLandmarkDetector(faces: []) }
        let engine = FaceWarpEngine(mode: .image)
        let frame = Image(width: 16, height: 16, fill: 100)
        let (result, faces) = engine.warpSingleImage(frame, params: Params.defaults)
        XCTAssertTrue(faces.isEmpty)
        XCTAssertEqual(result, frame, "post-stage off means the frame is untouched")
    }

    func testCloseClosesTheDetector() {
        let detector = FakeLandmarkDetector(faces: [])
        FaceLandmarkBackend.make = { _, _, _ in detector }
        let engine = FaceWarpEngine(mode: .image)
        engine.close()
        XCTAssertTrue(detector.closed)
    }

    /// The displacement is quantised to 5px so small landmark jitter reuses a
    /// cached solve.
    func testCacheKeyQuantizesDisplacement() {
        var a = ControlPointSet()
        a.append(source: Point2(0, 0), target: Point2(1, 1))
        var b = ControlPointSet()
        b.append(source: Point2(0, 0), target: Point2(2, 2))
        XCTAssertEqual(FaceWarpEngine.cacheKey(a), FaceWarpEngine.cacheKey(b),
                       "sub-5px differences must share a cache entry")

        var far = ControlPointSet()
        far.append(source: Point2(0, 0), target: Point2(20, 20))
        XCTAssertNotEqual(FaceWarpEngine.cacheKey(a), FaceWarpEngine.cacheKey(far))
    }

    func testLandmarkHashQuantizes() {
        let points = [Point2(0, 0), Point2(1, 1)]
        let nearby = [Point2(0, 0), Point2(2, 2)]
        XCTAssertEqual(FaceWarpEngine.landmarkHash(points, count: 2, divisor: 8.0),
                       FaceWarpEngine.landmarkHash(nearby, count: 2, divisor: 8.0))
    }

    func testFaceCacheClearsOnlyFrameDependentEntries() {
        var cache = FaceCache()
        cache.roiKey = "geometry"
        cache.parsingROI = LabelImage(width: 2, height: 2)
        cache.skinMaskROI = FloatImage(width: 2, height: 2)
        cache.roiBounds = ROI(x1: 0, y1: 0, x2: 2, y2: 2)

        cache.clearFrameDependent()

        XCTAssertNil(cache.parsingROI)
        XCTAssertNil(cache.skinMaskROI)
        XCTAssertNil(cache.roiBounds)
        XCTAssertEqual(cache.roiKey, "geometry", "TPS geometry caches must survive")
    }

    func testPerFaceParamsAreUsed() {
        let engine = FaceWarpEngine(mode: .image, maximumFaces: 2)
        var frame = Image(width: 400, height: 400, fill: 60)
        for y in 50..<350 {
            for x in 50..<350 { frame.setPixel(x: x, y: y, r: UInt8(x % 256), g: 100, b: 200) }
        }
        var params = Params.defaults
        params.faceParams = [0: ["jaw": 90]]

        let result = engine.warp(frame,
                                 faces: [syntheticFace(centerX: 150, centerY: 150)],
                                 params: params)
        XCTAssertNotEqual(result, frame, "the per-face override must take effect")
    }
}
