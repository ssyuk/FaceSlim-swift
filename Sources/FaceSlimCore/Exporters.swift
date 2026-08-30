// Exporters.swift — 1:1 port of faceslim/exporters.py.
//
// The Python uses six QThread subclasses that communicate through pyqtSignals.
// Swift replaces the threads with `Task` and the signals with an event enum
// delivered through a callback, but every payload and every cancellation rule
// is preserved:
//
//   VideoThread              -> PreviewWorker
//   ExportThread             -> ExportWorker
//   BatchThread              -> BatchWorker
//   GifExportThread          -> GifExportWorker
//   ProviderDiagnosticsThread-> ProviderDiagnosticsWorker
//   ModelRedownloadThread    -> ModelRedownloadWorker

import Foundation

// MARK: - Export (single video)

/// `ExportThread`'s signals.
public enum ExportEvent {
    /// `progress = pyqtSignal(int)` — 0-100.
    case progress(Int)
    /// `status = pyqtSignal(str)`
    case status(String)
    /// `finished = pyqtSignal(str)` — the output path.
    case finished(String)
    /// `error = pyqtSignal(str)`
    case error(String)
}

/// Port of `ExportThread`.
public final class ExportWorker {

    public let input: String
    public let output: String
    public let params: Params
    public let maxFaces: Int
    public let watermark: Bool
    public let compareMode: CompareMode
    public let parserModel: String
    public let onnxProvider: String

    private let cancelled = LockedBox(false)

    public init(input: String,
                output: String,
                params: Params,
                maxFaces: Int = 1,
                watermark: Bool = false,
                compareMode: CompareMode = .none,
                parserModel: String? = nil,
                onnxProvider: String? = nil) {
        self.input = input
        self.output = output
        self.params = params
        self.maxFaces = maxFaces
        self.watermark = watermark
        self.compareMode = compareMode
        self.parserModel = ModelRegistry.parserModelKey(parserModel)
        self.onnxProvider = onnxProviderKey(onnxProvider)
    }

    /// `cancel()`
    public func cancel() {
        cancelled.value = true
    }

    public var isCancelled: Bool { return cancelled.value }

    /// `run()` — synchronous so callers choose their own concurrency.
    public func run(emit: (ExportEvent) -> Void) {
        let preflight = Preflight.mediaJob(inputPath: input,
                                           outputPath: output,
                                           compareMode: compareMode,
                                           params: params)
        emit(.status(Preflight.summary(preflight)))
        if !preflight.ok {
            let message = Preflight.failureMessage(preflight)
            Runtime.logRenderEvent(kind: "export_preflight_failed",
                                   message: message,
                                   context: ["input": .string(input), "output": .string(output)])
            emit(.error("Preflight failed: \(message) (see render.log)"))
            return
        }

        guard let media = Platform.media else {
            emit(.error("No media backend registered"))
            return
        }
        guard let reader = media.openReader(path: input) else {
            let message = "Cannot open input"
            Runtime.logRenderEvent(kind: "export_open_failed",
                                   message: message,
                                   context: ["input": .string(input), "output": .string(output)])
            emit(.error("\(message) (see render.log)"))
            return
        }
        defer { reader.close() }

        let properties = reader.properties
        let total = properties.frameCount
        var fps = properties.fps
        if fps <= 0 || !fps.isFinite { fps = 30 }
        let outputSize = Preflight.videoOutputSize(width: properties.width,
                                                   height: properties.height,
                                                   mode: compareMode,
                                                   params: params)

        guard let writer = media.openWriter(path: output,
                                            width: outputSize.width,
                                            height: outputSize.height,
                                            fps: fps) else {
            emit(.error("Cannot open output writer: \(output) (see render.log)"))
            return
        }

        let engine = FaceWarpEngine(mode: .video,
                                    maximumFaces: maxFaces,
                                    parserModel: parserModel,
                                    onnxProvider: onnxProvider)
        // `eng.grid_scale = 6` — a coarser TPS lattice for export throughput.
        engine.gridScale = 6
        defer { engine.close() }

        emit(.status(total > 0 ? "Exporting \(total) frames..." : "Exporting..."))
        let hasEffects = hasEffectiveProcessing(params)
        let start = Date()
        var index = 0

        while true {
            if cancelled.value {
                emit(.status("Export cancelled"))
                break
            }
            guard let frame = reader.readFrame() else { break }
            let faces = engine.detect(frame)
            var processed = hasEffects ? engine.warp(frame, faces: faces, params: params) : frame
            processed = Compare.composeCompareFrame(original: frame,
                                                    processed: processed,
                                                    mode: compareMode)
            processed = Compare.applyDisclosureWatermark(processed, enabled: watermark)
            _ = writer.write(processed)
            index += 1

            if total > 0 {
                emit(.progress(Int(Double(index) / Double(total) * 100)))
                let elapsed = Date().timeIntervalSince(start)
                if index > 1 {
                    let eta = (elapsed / Double(index)) * Double(total - index)
                    let minutes = Int(eta) / 60
                    let seconds = Int(eta) % 60
                    emit(.status("Frame \(index)/\(total) | ETA: \(minutes)m \(seconds)s"))
                }
            }
        }

        writer.close()
        if cancelled.value { return }

        muxAudio(emit: emit)
        let elapsed = Date().timeIntervalSince(start)
        emit(.status("Done in \(Int(elapsed) / 60)m \(Int(elapsed) % 60)s"))
        emit(.finished(output))
    }

    /// `_mux_audio` — best effort; the rendered video is always kept.
    private func muxAudio(emit: (ExportEvent) -> Void) {
        guard let media = Platform.media else { return }
        if let failure = media.muxAudio(renderedVideo: output, audioSource: input) {
            Runtime.logRenderEvent(kind: "audio_mux_failed",
                                   message: "FFmpeg audio mux failed; keeping rendered video.",
                                   context: ["input": .string(input),
                                             "output": .string(output),
                                             "detail": .string(failure)])
            emit(.status("Audio mux failed; video kept (see render.log)"))
        } else {
            emit(.status("Audio mux complete"))
        }
    }
}

// MARK: - Batch

/// `BatchThread`'s signals.
public enum BatchEvent {
    /// `progress = pyqtSignal(int, int, str)` — current, total, filename.
    case progress(current: Int, total: Int, filename: String)
    /// `job_update = pyqtSignal(int, str, int, str, str)` — row, status, percent, detail, eta.
    case jobUpdate(row: Int, status: String, progress: Int, detail: String, eta: String)
    /// `overall_update = pyqtSignal(int, int, str)` — completed, total, eta.
    case overallUpdate(completed: Int, total: Int, eta: String)
    /// `finished = pyqtSignal(int, int, int)` — processed, failed, skipped.
    case finished(processed: Int, failed: Int, skipped: Int)
    /// `error = pyqtSignal(str)`
    case error(String)
}

/// Port of `BatchThread`.
public final class BatchWorker {

    public let outputDirectory: String
    public let params: Params
    public let maxFaces: Int
    public let watermark: Bool
    public let preserveMetadata: Bool
    public let compareMode: CompareMode
    public let parserModel: String
    public let onnxProvider: String
    private let files: [String]
    private let providedJobs: [MediaJob]?

    private let cancelled = LockedBox(false)
    private let cancelledJobs = LockedBox(Set<Int>())

    /// Injection point so tests can substitute a stub engine, mirroring the
    /// Python tests that monkey-patch `exporter_module.FaceWarpEngine`.
    public var makeEngine: ((_ mode: EngineMode,
                             _ maxFaces: Int,
                             _ parserModel: String,
                             _ onnxProvider: String) -> FaceWarpEngine)?

    public init(files: [String],
                outputDirectory: String,
                params: Params,
                maxFaces: Int = 1,
                watermark: Bool = false,
                preserveMetadata: Bool = true,
                compareMode: CompareMode = .none,
                jobs: [MediaJob]? = nil,
                parserModel: String? = nil,
                onnxProvider: String? = nil) {
        self.files = files
        self.outputDirectory = outputDirectory
        self.params = params
        self.maxFaces = maxFaces
        self.watermark = watermark
        self.preserveMetadata = preserveMetadata
        self.compareMode = compareMode
        self.providedJobs = jobs
        self.parserModel = ModelRegistry.parserModelKey(parserModel)
        self.onnxProvider = onnxProviderKey(onnxProvider)
    }

    public func cancel() {
        cancelled.value = true
    }

    /// `cancel_job(index)`
    public func cancelJob(_ index: Int) {
        cancelledJobs.withLock { $0.insert(index) }
    }

    private func isJobCancelled(_ index: Int) -> Bool {
        return cancelledJobs.withLock { $0.contains(index) }
    }

    private func engine(mode: EngineMode, job: MediaJob) -> FaceWarpEngine {
        if let factory = makeEngine {
            return factory(mode, job.maxFaces, job.parserModel, job.onnxProvider)
        }
        return FaceWarpEngine(mode: mode,
                              maximumFaces: job.maxFaces,
                              parserModel: job.parserModel,
                              onnxProvider: job.onnxProvider)
    }

    private func emitOverall(completed: Int, total: Int, startedAt: Date,
                             emit: (BatchEvent) -> Void) {
        var eta = "--"
        if completed > 0 && completed < total {
            let elapsed = Date().timeIntervalSince(startedAt)
            eta = Preflight.formatDuration((elapsed / Double(completed)) * Double(total - completed))
        }
        emit(.overallUpdate(completed: completed, total: total, eta: eta))
    }

    /// `run()`
    public func run(emit: (BatchEvent) -> Void) {
        var processed = 0
        var failed = 0
        var skipped = 0

        PathUtil.makeDirectories(outputDirectory)
        let jobs = providedJobs ?? BatchManifest.jobs(from: files,
                                                      outputDirectory: outputDirectory,
                                                      params: params,
                                                      maxFaces: maxFaces,
                                                      watermark: watermark,
                                                      preserveMetadata: preserveMetadata,
                                                      compareMode: compareMode,
                                                      parserModel: parserModel,
                                                      onnxProvider: onnxProvider)
        let total = jobs.count
        let startedAt = Date()
        emitOverall(completed: 0, total: total, startedAt: startedAt, emit: emit)

        for (index, job) in jobs.enumerated() {
            if cancelled.value { break }
            let filename = PathUtil.basename(job.input)

            if isJobCancelled(index) {
                skipped += 1
                emit(.jobUpdate(row: index, status: "Skipped", progress: 100,
                                detail: "Skipped before start", eta: "--"))
                emitOverall(completed: processed + failed + skipped, total: total,
                            startedAt: startedAt, emit: emit)
                continue
            }

            emit(.progress(current: index + 1, total: total, filename: filename))
            emit(.jobUpdate(row: index, status: "Processing", progress: 0,
                            detail: "Starting", eta: "--"))

            let ext = PathUtil.ext(job.input)
            do {
                if Runtime.imageExts.contains(ext) {
                    let ok = try processImage(job: job, index: index, emit: emit)
                    if ok {
                        processed += 1
                        emit(.jobUpdate(row: index, status: "Done", progress: 100,
                                        detail: "Complete", eta: "0s"))
                    } else {
                        skipped += 1
                        emit(.jobUpdate(row: index, status: "Skipped", progress: 100,
                                        detail: "Cancelled", eta: "--"))
                    }
                } else if Runtime.videoExts.contains(ext) {
                    let ok = try processVideo(job: job, index: index, emit: emit)
                    if ok {
                        processed += 1
                        emit(.jobUpdate(row: index, status: "Done", progress: 100,
                                        detail: "Complete", eta: "0s"))
                    } else {
                        skipped += 1
                        emit(.jobUpdate(row: index, status: "Skipped", progress: 100,
                                        detail: "Cancelled", eta: "--"))
                    }
                } else {
                    failed += 1
                    Runtime.logRenderEvent(kind: "batch_unsupported_media",
                                           message: "Unsupported file type",
                                           context: ["input": .string(job.input),
                                                     "job_index": .int(index)])
                    emit(.jobUpdate(row: index, status: "Failed", progress: 100,
                                    detail: "Unsupported file type", eta: "--"))
                }
            } catch {
                FaceSlimLog.write("Batch error \(filename): \(error)")
                Runtime.logRenderEvent(kind: "batch_job_failed",
                                       message: "\(error)",
                                       context: ["input": .string(job.input),
                                                 "job_index": .int(index)])
                failed += 1
                emit(.jobUpdate(row: index, status: "Failed", progress: 100,
                                detail: "\(error)", eta: "--"))
            }

            emitOverall(completed: processed + failed + skipped, total: total,
                        startedAt: startedAt, emit: emit)
        }

        emit(.finished(processed: processed, failed: failed, skipped: skipped))
    }

    /// `_process_image`
    func processImage(job: MediaJob, index: Int, emit: (BatchEvent) -> Void) throws -> Bool {
        if cancelled.value || isJobCancelled(index) { return false }

        let outputPath = Preflight.jobOutputPath(job: job,
                                                 outputDirectory: outputDirectory,
                                                 sourcePath: job.input,
                                                 outputExtension: ".png")
        let preflight = Preflight.mediaJob(inputPath: job.input,
                                           outputPath: outputPath,
                                           compareMode: job.compareMode,
                                           params: job.params)
        emit(.jobUpdate(row: index, status: "Processing", progress: 5,
                        detail: Preflight.summary(preflight), eta: "--"))
        if !preflight.ok {
            let message = Preflight.failureMessage(preflight)
            Runtime.logRenderEvent(kind: "batch_preflight_failed",
                                   message: message,
                                   context: ["input": .string(job.input),
                                             "output": .string(outputPath),
                                             "job_index": .int(index)])
            throw FaceSlimError.invalidArgument("Preflight failed: \(message)")
        }

        emit(.jobUpdate(row: index, status: "Processing", progress: 20,
                        detail: "Reading image", eta: "--"))
        guard let codec = Platform.imageCodec, let image = codec.read(path: job.input) else {
            throw FaceSlimError.invalidArgument("Cannot read \(job.input)")
        }

        let engine = engine(mode: .image, job: job)
        defer { engine.close() }

        emit(.jobUpdate(row: index, status: "Processing", progress: 55,
                        detail: "Processing image", eta: "--"))
        var (result, _) = engine.warpSingleImage(image, params: job.params)
        if cancelled.value || isJobCancelled(index) { return false }

        result = Compare.applyDisclosureWatermark(result, enabled: job.watermark)
        PathUtil.makeDirectories(PathUtil.dirname(outputPath))
        emit(.jobUpdate(row: index, status: "Processing", progress: 85,
                        detail: "Saving image", eta: "--"))
        _ = try Provenance.saveRGBImage(outputPath: outputPath,
                                        image: result,
                                        sourcePath: job.input,
                                        preserveMetadata: job.preserveMetadata,
                                        watermark: job.watermark)
        return true
    }

    /// `_process_video`
    func processVideo(job: MediaJob, index: Int, emit: (BatchEvent) -> Void) throws -> Bool {
        if cancelled.value || isJobCancelled(index) { return false }

        let outputPath = Preflight.jobOutputPath(job: job,
                                                 outputDirectory: outputDirectory,
                                                 sourcePath: job.input,
                                                 outputExtension: ".mp4")
        let preflight = Preflight.mediaJob(inputPath: job.input,
                                           outputPath: outputPath,
                                           compareMode: job.compareMode,
                                           params: job.params)
        emit(.jobUpdate(row: index, status: "Processing", progress: 5,
                        detail: Preflight.summary(preflight), eta: "--"))
        if !preflight.ok {
            let message = Preflight.failureMessage(preflight)
            Runtime.logRenderEvent(kind: "batch_preflight_failed",
                                   message: message,
                                   context: ["input": .string(job.input),
                                             "output": .string(outputPath),
                                             "job_index": .int(index)])
            throw FaceSlimError.invalidArgument("Preflight failed: \(message)")
        }

        guard let media = Platform.media, let reader = media.openReader(path: job.input) else {
            throw FaceSlimError.invalidArgument("Cannot open \(job.input)")
        }
        defer { reader.close() }

        let properties = reader.properties
        let total = properties.frameCount
        var fps = properties.fps
        if fps <= 0 || !fps.isFinite { fps = 30 }
        PathUtil.makeDirectories(PathUtil.dirname(outputPath))
        let outputSize = Preflight.videoOutputSize(width: properties.width,
                                                   height: properties.height,
                                                   mode: job.compareMode,
                                                   params: job.params)
        guard let writer = media.openWriter(path: outputPath,
                                            width: outputSize.width,
                                            height: outputSize.height,
                                            fps: fps) else {
            throw FaceSlimError.invalidArgument("Cannot open output writer: \(outputPath)")
        }

        let engine = engine(mode: .video, job: job)
        engine.gridScale = 6
        defer { engine.close() }

        let hasEffects = hasEffectiveProcessing(job.params)
        let startedAt = Date()
        var frameIndex = 0
        var completed = true

        while true {
            if cancelled.value || isJobCancelled(index) {
                completed = false
                break
            }
            guard let frame = reader.readFrame() else { break }
            let faces = engine.detect(frame)
            var processed = hasEffects ? engine.warp(frame, faces: faces, params: job.params) : frame
            processed = Compare.composeCompareFrame(original: frame,
                                                    processed: processed,
                                                    mode: job.compareMode)
            processed = Compare.applyDisclosureWatermark(processed, enabled: job.watermark)
            _ = writer.write(processed)
            frameIndex += 1

            if total > 0 {
                let percent = Int(Double(frameIndex) / Double(total) * 100)
                let stride = max(1, total / 50)
                if frameIndex == 1 || frameIndex == total || frameIndex % stride == 0 {
                    let elapsed = Date().timeIntervalSince(startedAt)
                    var eta = "--"
                    if frameIndex > 1 {
                        eta = Preflight.formatDuration(
                            (elapsed / Double(frameIndex)) * Double(total - frameIndex))
                    }
                    emit(.jobUpdate(row: index, status: "Processing", progress: percent,
                                    detail: "Frame \(frameIndex)/\(total)", eta: eta))
                }
            }
        }

        writer.close()
        // A cancelled video must not leave a partial file behind.
        if !completed && PathUtil.exists(outputPath) {
            PathUtil.removeQuietly(outputPath)
        }
        return completed
    }
}

// MARK: - GIF

public enum GifEvent {
    case finished(String)
    case error(String)
}

/// Port of `GifExportThread` — a two-frame before/after comparison.
public final class GifExportWorker {

    public let original: Image
    public let processed: Image
    public let outputPath: String
    /// `duration=800` milliseconds.
    public let durationMilliseconds: Int

    public init(original: Image,
                processed: Image,
                outputPath: String,
                durationMilliseconds: Int = 800) {
        self.original = original
        self.processed = processed
        self.outputPath = outputPath
        self.durationMilliseconds = durationMilliseconds
    }

    public func run(emit: (GifEvent) -> Void) {
        guard let codec = Platform.imageCodec else {
            emit(.error("No image codec registered"))
            return
        }
        var before = original
        var after = processed
        labelFrame(&before, text: "Before")
        labelFrame(&after, text: "After")

        if let failure = codec.writeAnimatedGIF(path: outputPath,
                                                frames: [before, after],
                                                frameDurationMilliseconds: durationMilliseconds) {
            emit(.error(failure))
        } else {
            emit(.finished(outputPath))
        }
    }

    /// The label plate the Python draws with `cv2.rectangle` + `cv2.putText`.
    private func labelFrame(_ image: inout Image, text: String) {
        let metrics = Platform.drawing?.textSize(text, scale: 1.0, thickness: 2)
            ?? (width: text.count * 18, height: 22, baseline: 5)
        Draw.fillRectangle(&image, x0: 8, y0: 8,
                           x1: metrics.width + 20, y1: metrics.height + 20,
                           color: Compare.surface)
        Platform.drawing?.drawText(text,
                                   into: &image,
                                   originX: 14,
                                   originY: metrics.height + 14,
                                   scale: 1.0,
                                   thickness: 2,
                                   color: (255, 255, 255))
    }
}

// MARK: - Diagnostics and model management

public enum DiagnosticsEvent {
    case ready(String)
    case error(String)
}

/// Port of `ProviderDiagnosticsThread`.
public final class ProviderDiagnosticsWorker {

    public let providerPreference: String
    public let parserModel: String

    public init(providerPreference: String?, parserModel: String?) {
        self.providerPreference = onnxProviderKey(providerPreference)
        self.parserModel = ModelRegistry.parserModelKey(parserModel)
    }

    public func run(emit: (DiagnosticsEvent) -> Void) {
        let text = providerDiagnosticsText(providerPreference: providerPreference,
                                           parserModel: parserModel,
                                           runBenchmark: true,
                                           ensureParser: true)
        emit(.ready(text))
    }
}

public enum ModelDownloadEvent {
    case finished(String)
    case error(String)
}

/// Port of `ModelRedownloadThread`.
public final class ModelRedownloadWorker {

    public let modelKey: String

    public init(modelKey: String) {
        self.modelKey = modelKey
    }

    public func run(emit: (ModelDownloadEvent) -> Void) {
        do {
            let results = try redownloadModels(modelKey)
            let failures = results.filter { !$0.ok }.map { $0.key }
            if failures.isEmpty {
                emit(.finished("Downloaded: " + results.map { $0.key }.joined(separator: ", ")))
            } else {
                emit(.error("Failed to download: " + failures.joined(separator: ", ")))
            }
        } catch {
            emit(.error("\(error)"))
        }
    }
}
