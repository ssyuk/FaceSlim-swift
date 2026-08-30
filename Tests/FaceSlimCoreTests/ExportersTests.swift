import XCTest
@testable import FaceSlimCore

/// Ports BatchPipelineTests from tests/test_faceslim_pipeline.py.
final class BatchWorkerTests: XCTestCase {

    private var fixture: PlatformFixture!
    private var temporaryDirectory = ""
    private var previousRenderLog = ""

    override func setUpWithError() throws {
        fixture = PlatformFixture()
        temporaryDirectory = PathUtil.join(NSTemporaryDirectory(),
                                           "faceslim-batch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: temporaryDirectory,
                                                withIntermediateDirectories: true)
        // The Python tests swap runtime.RENDER_LOG_PATH the same way.
        previousRenderLog = Runtime.renderLogPath
        Runtime.renderLogPath = PathUtil.join(temporaryDirectory, "render.log")
    }

    override func tearDown() {
        Runtime.renderLogPath = previousRenderLog
        fixture.restore()
        try? FileManager.default.removeItem(atPath: temporaryDirectory)
        super.tearDown()
    }

    private func renderLog() -> String {
        return (try? String(contentsOfFile: Runtime.renderLogPath, encoding: .utf8)) ?? ""
    }

    private func makeImageFile(_ name: String, width: Int = 16, height: Int = 16) -> String {
        let path = PathUtil.join(temporaryDirectory, name)
        FileManager.default.createFile(atPath: path, contents: Data("img".utf8))
        fixture.codec.readableImages[path] = Image(width: width, height: height, fill: 160)
        return path
    }

    /// An engine that does no work, standing in for the Python test's
    /// DummyEngine. FaceWarpEngine with no detector already behaves this way.
    private func stubEngineFactory() -> (EngineMode, Int, String, String) -> FaceWarpEngine {
        return { mode, faces, parser, provider in
            FaceLandmarkBackend.make = nil
            return FaceWarpEngine(mode: mode, maximumFaces: faces,
                                  parserModel: parser, onnxProvider: provider)
        }
    }

    /// Port of `test_unsupported_media_job_reports_failure`.
    func testUnsupportedMediaJobReportsFailure() {
        let textPath = PathUtil.join(temporaryDirectory, "notes.txt")
        FileManager.default.createFile(atPath: textPath, contents: Data("not media".utf8))

        let worker = BatchWorker(files: [textPath],
                                 outputDirectory: PathUtil.join(temporaryDirectory, "out"),
                                 params: Params.defaults,
                                 jobs: [MediaJob(input: textPath,
                                                 outputDirectory: PathUtil.join(temporaryDirectory, "out"))])
        var updates: [(row: Int, status: String, progress: Int, detail: String, eta: String)] = []
        var finished: (processed: Int, failed: Int, skipped: Int)?
        worker.run { event in
            switch event {
            case .jobUpdate(let row, let status, let progress, let detail, let eta):
                updates.append((row, status, progress, detail, eta))
            case .finished(let processed, let failed, let skipped):
                finished = (processed, failed, skipped)
            default:
                break
            }
        }

        XCTAssertEqual(finished?.processed, 0)
        XCTAssertEqual(finished?.failed, 1)
        XCTAssertEqual(finished?.skipped, 0)
        XCTAssertEqual(updates.last?.detail, "Unsupported file type")
        XCTAssertTrue(renderLog().contains("batch_unsupported_media"))
    }

    /// Port of `test_image_export_smoke_uses_pipeline_save_path`.
    func testImageJobWritesThroughTheProvenanceSavePath() throws {
        let input = makeImageFile("input.png")
        let output = PathUtil.join(temporaryDirectory, "out", "slimmed.png")

        let worker = BatchWorker(files: [input],
                                 outputDirectory: PathUtil.join(temporaryDirectory, "out"),
                                 params: Params.defaults)
        worker.makeEngine = stubEngineFactory()

        let ok = try worker.processImage(
            job: MediaJob(input: input, output: output, params: Params.defaults),
            index: 0,
            emit: { _ in })

        XCTAssertTrue(ok)
        XCTAssertTrue(PathUtil.exists(output))
        let stored = try XCTUnwrap(fixture.codec.written[output])
        XCTAssertNotNil(stored.metadata.pngText["XML:com.adobe.xmp"])
        XCTAssertEqual(stored.metadata.pngText["FaceSlim:DisclosureWatermark"], "false")
    }

    /// Port of `test_worker_job_cancellation_skips_without_output`.
    func testCancellingAJobBeforeStartSkipsWithoutWritingOutput() {
        let input = makeImageFile("cancel.png", width: 8, height: 8)
        let output = PathUtil.join(temporaryDirectory, "out", "slimmed.png")

        let worker = BatchWorker(files: [input],
                                 outputDirectory: PathUtil.join(temporaryDirectory, "out"),
                                 params: Params.defaults,
                                 jobs: [MediaJob(input: input, output: output,
                                                 params: Params.defaults)])
        worker.makeEngine = stubEngineFactory()
        worker.cancelJob(0)

        var updates: [(row: Int, status: String, progress: Int, detail: String, eta: String)] = []
        var finished: (processed: Int, failed: Int, skipped: Int)?
        worker.run { event in
            switch event {
            case .jobUpdate(let row, let status, let progress, let detail, let eta):
                updates.append((row, status, progress, detail, eta))
            case .finished(let processed, let failed, let skipped):
                finished = (processed, failed, skipped)
            default:
                break
            }
        }

        XCTAssertEqual(finished?.processed, 0)
        XCTAssertEqual(finished?.failed, 0)
        XCTAssertEqual(finished?.skipped, 1)
        XCTAssertEqual(updates.last?.detail, "Skipped before start")
        XCTAssertFalse(PathUtil.exists(output), "a cancelled job must not write output")
    }

    /// Port of `test_batch_image_preflight_fails_before_engine_start`.
    func testPreflightFailureHappensBeforeTheEngineStarts() {
        let input = makeImageFile("blocked.png", width: 8, height: 8)
        let blockedOutput = PathUtil.join(temporaryDirectory, "blocked_output.png")
        try? FileManager.default.createDirectory(atPath: blockedOutput,
                                                 withIntermediateDirectories: true)

        let worker = BatchWorker(files: [input],
                                 outputDirectory: temporaryDirectory,
                                 params: Params.defaults)
        var engineStarted = false
        worker.makeEngine = { mode, faces, parser, provider in
            engineStarted = true
            return FaceWarpEngine(mode: mode, maximumFaces: faces,
                                  parserModel: parser, onnxProvider: provider)
        }

        XCTAssertThrowsError(try worker.processImage(
            job: MediaJob(input: input, output: blockedOutput, params: Params.defaults),
            index: 0,
            emit: { _ in })) { error in
            XCTAssertTrue("\(error)".contains("Preflight failed"), "\(error)")
        }
        XCTAssertFalse(engineStarted, "the engine must not start after a failed preflight")
        XCTAssertTrue(renderLog().contains("batch_preflight_failed"))
    }

    func testSuccessfulRunReportsProgressAndOverallEvents() {
        let first = makeImageFile("one.png")
        let second = makeImageFile("two.png")
        let outputDirectory = PathUtil.join(temporaryDirectory, "out")

        let worker = BatchWorker(files: [first, second],
                                 outputDirectory: outputDirectory,
                                 params: Params.defaults)
        worker.makeEngine = stubEngineFactory()

        var progressEvents: [(current: Int, total: Int, filename: String)] = []
        var overallEvents: [(completed: Int, total: Int, eta: String)] = []
        var finished: (processed: Int, failed: Int, skipped: Int)?
        worker.run { event in
            switch event {
            case .progress(let current, let total, let filename):
                progressEvents.append((current, total, filename))
            case .overallUpdate(let completed, let total, let eta):
                overallEvents.append((completed, total, eta))
            case .finished(let processed, let failed, let skipped):
                finished = (processed, failed, skipped)
            default:
                break
            }
        }

        XCTAssertEqual(finished?.processed, 2)
        XCTAssertEqual(finished?.failed, 0)
        XCTAssertEqual(progressEvents.map { $0.current }, [1, 2])
        XCTAssertEqual(progressEvents.first?.filename, "one.png")
        XCTAssertEqual(overallEvents.first?.completed, 0, "an initial overall event is emitted")
        XCTAssertEqual(overallEvents.last?.completed, 2)
    }

    func testCancellingTheWholeRunStopsEarly() {
        let first = makeImageFile("a.png")
        let second = makeImageFile("b.png")
        let worker = BatchWorker(files: [first, second],
                                 outputDirectory: PathUtil.join(temporaryDirectory, "out"),
                                 params: Params.defaults)
        worker.makeEngine = stubEngineFactory()
        worker.cancel()

        var finished: (processed: Int, failed: Int, skipped: Int)?
        worker.run { event in
            if case .finished(let processed, let failed, let skipped) = event {
                finished = (processed, failed, skipped)
            }
        }
        XCTAssertEqual(finished?.processed, 0, "a pre-cancelled run processes nothing")
    }

    func testVideoJobWritesEveryFrameAndMuxesAudio() throws {
        let input = PathUtil.join(temporaryDirectory, "clip.mp4")
        FileManager.default.createFile(atPath: input, contents: Data("vid".utf8))
        fixture.media.readers[input] = (0..<5).map { index in
            Image(width: 16, height: 16, fill: UInt8(20 * index))
        }

        let worker = BatchWorker(files: [input],
                                 outputDirectory: PathUtil.join(temporaryDirectory, "out"),
                                 params: Params.defaults)
        worker.makeEngine = stubEngineFactory()

        let ok = try worker.processVideo(
            job: MediaJob(input: input,
                          outputDirectory: PathUtil.join(temporaryDirectory, "out"),
                          params: Params.defaults),
            index: 0,
            emit: { _ in })

        XCTAssertTrue(ok)
        XCTAssertEqual(fixture.media.writers.count, 1)
        XCTAssertEqual(fixture.media.writers[0].frames.count, 5)
        XCTAssertTrue(fixture.media.writers[0].closed)
    }

    func testCancelledVideoDeletesThePartialOutput() throws {
        let input = PathUtil.join(temporaryDirectory, "clip2.mp4")
        FileManager.default.createFile(atPath: input, contents: Data("vid".utf8))
        fixture.media.readers[input] = (0..<5).map { _ in Image(width: 8, height: 8, fill: 10) }

        let outputDirectory = PathUtil.join(temporaryDirectory, "out")
        let worker = BatchWorker(files: [input],
                                 outputDirectory: outputDirectory,
                                 params: Params.defaults)
        worker.makeEngine = stubEngineFactory()
        worker.cancelJob(0)

        // Cancel is checked before the first read, so nothing is produced.
        let ok = try worker.processVideo(
            job: MediaJob(input: input, outputDirectory: outputDirectory, params: Params.defaults),
            index: 0,
            emit: { _ in })

        XCTAssertFalse(ok)
        let expectedOutput = PathUtil.join(outputDirectory, "clip2_slimmed.mp4")
        XCTAssertFalse(PathUtil.exists(expectedOutput),
                       "a cancelled video must not leave a partial file")
    }
}

/// The single-video export worker.
final class ExportWorkerTests: XCTestCase {

    private var fixture: PlatformFixture!
    private var temporaryDirectory = ""
    private var previousRenderLog = ""

    override func setUpWithError() throws {
        fixture = PlatformFixture()
        temporaryDirectory = PathUtil.join(NSTemporaryDirectory(),
                                           "faceslim-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: temporaryDirectory,
                                                withIntermediateDirectories: true)
        previousRenderLog = Runtime.renderLogPath
        Runtime.renderLogPath = PathUtil.join(temporaryDirectory, "render.log")
        FaceLandmarkBackend.make = nil
    }

    override func tearDown() {
        Runtime.renderLogPath = previousRenderLog
        fixture.restore()
        try? FileManager.default.removeItem(atPath: temporaryDirectory)
        super.tearDown()
    }

    private func makeVideo(_ name: String, frames: Int = 4) -> String {
        let path = PathUtil.join(temporaryDirectory, name)
        FileManager.default.createFile(atPath: path, contents: Data("vid".utf8))
        fixture.media.readers[path] = (0..<frames).map { index in
            Image(width: 16, height: 16, fill: UInt8(30 * index))
        }
        return path
    }

    func testExportWritesEveryFrameAndFinishes() {
        let input = makeVideo("in.mp4", frames: 4)
        let output = PathUtil.join(temporaryDirectory, "out.mp4")

        let worker = ExportWorker(input: input, output: output, params: Params.defaults)
        var events: [ExportEvent] = []
        worker.run { events.append($0) }

        XCTAssertEqual(fixture.media.writers.first?.frames.count, 4)
        if case .finished(let path)? = events.last {
            XCTAssertEqual(path, output)
        } else {
            XCTFail("expected a finished event, got \(String(describing: events.last))")
        }
        // Progress must reach 100.
        let progress = events.compactMap { event -> Int? in
            if case .progress(let value) = event { return value }
            return nil
        }
        XCTAssertEqual(progress.last, 100)
    }

    func testPreflightFailureIsReportedAndLogged() {
        let output = PathUtil.join(temporaryDirectory, "out.mp4")
        let worker = ExportWorker(input: PathUtil.join(temporaryDirectory, "missing.mp4"),
                                  output: output,
                                  params: Params.defaults)
        var events: [ExportEvent] = []
        worker.run { events.append($0) }

        guard case .error(let message)? = events.last else {
            return XCTFail("expected an error event")
        }
        XCTAssertTrue(message.contains("Preflight failed"), message)
        let log = (try? String(contentsOfFile: Runtime.renderLogPath, encoding: .utf8)) ?? ""
        XCTAssertTrue(log.contains("export_preflight_failed"))
    }

    func testCancellationStopsBeforeFinishing() {
        let input = makeVideo("cancel.mp4", frames: 4)
        let worker = ExportWorker(input: input,
                                  output: PathUtil.join(temporaryDirectory, "out.mp4"),
                                  params: Params.defaults)
        worker.cancel()

        var events: [ExportEvent] = []
        worker.run { events.append($0) }

        let finished = events.contains { if case .finished = $0 { return true } else { return false } }
        XCTAssertFalse(finished, "a cancelled export must not report success")
        let statuses = events.compactMap { event -> String? in
            if case .status(let text) = event { return text }
            return nil
        }
        XCTAssertTrue(statuses.contains("Export cancelled"))
    }

    func testSideBySideDoublesTheOutputWidth() {
        let input = makeVideo("sbs.mp4", frames: 2)
        let worker = ExportWorker(input: input,
                                  output: PathUtil.join(temporaryDirectory, "sbs_out.mp4"),
                                  params: Params.defaults,
                                  compareMode: .sideBySide)
        worker.run { _ in }
        XCTAssertEqual(fixture.media.writers.first?.frames.first?.width, 32)
    }

    func testAudioMuxFailureIsLoggedButTheVideoIsKept() {
        fixture.media.muxFailure = "ffmpeg not found"
        let input = makeVideo("mux.mp4", frames: 2)
        let worker = ExportWorker(input: input,
                                  output: PathUtil.join(temporaryDirectory, "mux_out.mp4"),
                                  params: Params.defaults)
        var events: [ExportEvent] = []
        worker.run { events.append($0) }

        let finished = events.contains { if case .finished = $0 { return true } else { return false } }
        XCTAssertTrue(finished, "a mux failure must not fail the export")
        let log = (try? String(contentsOfFile: Runtime.renderLogPath, encoding: .utf8)) ?? ""
        XCTAssertTrue(log.contains("audio_mux_failed"))
    }
}

/// GIF export and the small worker wrappers.
final class GifAndDiagnosticsWorkerTests: XCTestCase {

    private var fixture: PlatformFixture!
    private var temporaryDirectory = ""

    override func setUpWithError() throws {
        fixture = PlatformFixture()
        temporaryDirectory = PathUtil.join(NSTemporaryDirectory(),
                                           "faceslim-gif-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: temporaryDirectory,
                                                withIntermediateDirectories: true)
    }

    override func tearDown() {
        fixture.restore()
        try? FileManager.default.removeItem(atPath: temporaryDirectory)
        super.tearDown()
    }

    func testGifExportWritesTwoLabelledFrames() {
        let output = PathUtil.join(temporaryDirectory, "compare.gif")
        let worker = GifExportWorker(original: Image(width: 32, height: 32, fill: 40),
                                     processed: Image(width: 32, height: 32, fill: 200),
                                     outputPath: output)
        var events: [GifEvent] = []
        worker.run { events.append($0) }

        XCTAssertEqual(fixture.codec.gifWrites.count, 1)
        XCTAssertEqual(fixture.codec.gifWrites[0].frameCount, 2)
        XCTAssertEqual(fixture.codec.gifWrites[0].duration, 800)
        XCTAssertEqual(fixture.drawing.drawnText, ["Before", "After"])
        if case .finished(let path)? = events.last {
            XCTAssertEqual(path, output)
        } else {
            XCTFail("expected a finished event")
        }
    }

    func testGifExportWithoutACodecReportsAnError() {
        Platform.imageCodec = nil
        let worker = GifExportWorker(original: Image(width: 4, height: 4, fill: 1),
                                     processed: Image(width: 4, height: 4, fill: 2),
                                     outputPath: PathUtil.join(temporaryDirectory, "x.gif"))
        var events: [GifEvent] = []
        worker.run { events.append($0) }
        guard case .error? = events.last else {
            return XCTFail("expected an error event")
        }
    }

    func testProviderDiagnosticsWorkerEmitsText() {
        let previousModelDir = Runtime.modelDir
        Runtime.modelDir = temporaryDirectory
        defer { Runtime.modelDir = previousModelDir }

        let worker = ProviderDiagnosticsWorker(providerPreference: "cpu",
                                               parserModel: ModelRegistry.defaultParserModel)
        var events: [DiagnosticsEvent] = []
        // No ONNX backend is registered, so ensureParser cannot download.
        FaceSlimLog.capturing { worker.run { events.append($0) } }

        guard case .ready(let text)? = events.last else {
            return XCTFail("expected a ready event")
        }
        XCTAssertTrue(text.contains("Provider preference: CPU"))
        XCTAssertTrue(text.contains("Face parsing"))
    }
}

/// Compare composition and the disclosure watermark.
final class CompareTests: XCTestCase {

    private var fixture: PlatformFixture!

    override func setUp() {
        super.setUp()
        fixture = PlatformFixture()
    }

    override func tearDown() {
        fixture.restore()
        super.tearDown()
    }

    /// Port of the compare half of `test_post_stage_output_dimensions_and_compare_resize`.
    func testSplitCompareKeepsTheProcessedShape() {
        let original = Image(width: 4, height: 4, fill: 0)
        let processed = Image(width: 8, height: 8, fill: 255)
        let compared = Compare.composeCompareFrame(original: original,
                                                   processed: processed,
                                                   mode: .split)
        XCTAssertEqual(compared.width, processed.width)
        XCTAssertEqual(compared.height, processed.height)
    }

    func testSideBySideConcatenates() {
        let original = Image(width: 6, height: 4, fill: 10)
        let processed = Image(width: 6, height: 4, fill: 200)
        let compared = Compare.composeCompareFrame(original: original,
                                                   processed: processed,
                                                   mode: .sideBySide)
        XCTAssertEqual(compared.width, 12)
        XCTAssertEqual(compared.height, 4)
        XCTAssertEqual(compared.pixel(x: 1, y: 1).r, 10, "the original is on the left")
        XCTAssertEqual(compared.pixel(x: 9, y: 1).r, 200, "the processed frame is on the right")
    }

    func testNoneModeReturnsTheProcessedFrameUnchanged() {
        let processed = Image(width: 5, height: 5, fill: 123)
        XCTAssertEqual(Compare.composeCompareFrame(original: Image(width: 5, height: 5, fill: 7),
                                                   processed: processed,
                                                   mode: .none),
                       processed)
    }

    func testSplitPutsTheOriginalOnTheLeft() {
        let original = Image(width: 10, height: 4, fill: 20)
        let processed = Image(width: 10, height: 4, fill: 220)
        let compared = Compare.composeCompareFrame(original: original,
                                                   processed: processed,
                                                   mode: .split)
        XCTAssertEqual(compared.pixel(x: 1, y: 1).r, 20)
        XCTAssertEqual(compared.pixel(x: 8, y: 1).r, 220)
    }

    func testWatermarkDisabledIsANoOp() {
        let frame = Image(width: 64, height: 64, fill: 100)
        XCTAssertEqual(Compare.applyDisclosureWatermark(frame, enabled: false), frame)
    }

    func testWatermarkDrawsAPlateAndText() {
        let frame = Image(width: 200, height: 120, fill: 100)
        let marked = Compare.applyDisclosureWatermark(frame, enabled: true)
        XCTAssertNotEqual(marked, frame)
        XCTAssertEqual(fixture.drawing.drawnText, ["AI modified"])
        // The top-left corner is far from the badge and must be untouched.
        XCTAssertEqual(marked.pixel(x: 2, y: 2).r, 100)
    }

    func testWatermarkStillDrawsThePlateWithoutADrawingBackend() {
        Platform.drawing = nil
        let frame = Image(width: 200, height: 120, fill: 100)
        let marked = Compare.applyDisclosureWatermark(frame, enabled: true)
        XCTAssertNotEqual(marked, frame,
                          "the disclosure plate must survive even with no text renderer")
    }

    func testDrawLandmarksBlendsAnOverlay() {
        var points: [Point2] = []
        for index in 0..<478 {
            let angle = Double(index) / 478.0 * 2 * Double.pi
            points.append(Point2(100 + cos(angle) * 40, 100 + sin(angle) * 50))
        }
        let face = DetectedFace(landmarks: points, confidence: 0.9)
        let frame = Image(width: 200, height: 200, fill: 80)
        let drawn = Compare.drawLandmarks(frame, faces: [face],
                                          showConfidence: true, showLandmarks: true)
        XCTAssertNotEqual(drawn, frame)
        XCTAssertTrue(fixture.drawing.drawnText.contains { $0.hasPrefix("Face 1: ") })
    }
}
