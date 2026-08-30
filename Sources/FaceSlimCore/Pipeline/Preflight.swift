// Preflight.swift — 1:1 port of `preflight_media_job` and its formatters.
//
// Runs before any long render: checks the media is readable, estimates output
// size, memory and time, verifies the output path is writable, probes the video
// codec, and refuses when the disk cannot hold the result.

import Foundation

public enum CompareMode: String {
    case none
    case split
    case sideBySide = "side_by_side"

    /// The CLI accepts the snake_case spellings.
    public static func parse(_ value: String?) -> CompareMode {
        guard let value = value else { return .none }
        return CompareMode(rawValue: value) ?? .none
    }
}

// Constants from pipeline.py:1046-1049.
public let preflightDiskReserveBytes = 64 * 1024 * 1024
public let preflightDiskSafetyMultiplier = 1.25
public let preflightVideoBytesPerPixelFrame = 0.08
public let preflightImageBufferMultiplier = 5

public struct PreflightReport {
    public var ok = false
    public var input: String
    public var output: String
    /// "image" | "video" | "unknown"
    public var kind = "unknown"
    public var errors: [String] = []
    public var warnings: [String] = []

    public var inputSizeBytes: Int?
    public var estimatedOutputBytes: Int?
    public var estimatedMemoryBytes: Int?
    public var estimatedTimeSeconds: Int?
    public var availableDiskBytes: Int?
    public var requiredDiskBytes: Int?
    public var codecOK: Bool?
    public var outputWritable = false
    public var outputDetail: String?
    public var codecDetail: String?

    public var width: Int?
    public var height: Int?
    public var outputWidth: Int?
    public var outputHeight: Int?
    public var frameCount: Int?
    public var durationSeconds: Double?
    public var fps: Double?

    public init(input: String, output: String) {
        self.input = input
        self.output = output
        self.inputSizeBytes = PathUtil.fileSize(input)
    }
}

public enum Preflight {

    /// `format_bytes`
    public static func formatBytes(_ sizeBytes: Int?) -> String {
        guard let sizeBytes = sizeBytes, sizeBytes >= 0 else { return "--" }
        var value = Double(sizeBytes)
        let units = ["B", "KB", "MB", "GB", "TB"]
        for (index, unit) in units.enumerated() {
            if value < 1024 || index == units.count - 1 {
                if unit == "B" { return "\(Int(value)) \(unit)" }
                return String(format: "%.1f %@", value, unit)
            }
            value /= 1024
        }
        return String(format: "%.1f TB", value)
    }

    /// `format_duration`
    public static func formatDuration(_ seconds: Double?) -> String {
        guard let seconds = seconds, seconds.isFinite, seconds >= 0 else { return "--" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m \(secs)s" }
        return "\(secs)s"
    }

    /// `format_timecode`
    public static func formatTimecode(_ seconds: Double?) -> String {
        guard let seconds = seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }

    /// `video_output_size`
    public static func videoOutputSize(width: Int,
                                       height: Int,
                                       mode: CompareMode,
                                       params: Params) -> (width: Int, height: Int) {
        let scaled = postStageOutputDimensions(width: width, height: height, params: params)
        if mode == .sideBySide {
            return (scaled.width * 2, scaled.height)
        }
        return scaled
    }

    /// `media_job_output_path`
    public static func jobOutputPath(job: MediaJob,
                                     outputDirectory: String,
                                     sourcePath: String,
                                     outputExtension: String) -> String {
        if let explicit = job.output, !explicit.isEmpty { return explicit }
        let directory = job.outputDirectory ?? outputDirectory
        return PathUtil.join(directory, PathUtil.stem(sourcePath) + "_slimmed" + outputExtension)
    }

    /// `_probe_writable_output`
    public static func probeWritableOutput(_ outputPath: String) -> (ok: Bool, detail: String) {
        if outputPath.isEmpty { return (false, "Missing output path") }
        if PathUtil.isDirectory(outputPath) {
            return (false, "Output path is a directory: \(outputPath)")
        }
        var parent = PathUtil.dirname(PathUtil.abspath(outputPath))
        if parent.isEmpty { parent = FileManager.default.currentDirectoryPath }
        if !PathUtil.makeDirectories(parent) {
            return (false, "Cannot create output directory: \(parent)")
        }
        let probe = PathUtil.join(parent, ".faceslim-write-test-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString).tmp")
        defer { PathUtil.removeQuietly(probe) }
        if FileManager.default.createFile(atPath: probe, contents: Data()) {
            return (true, "writable")
        }
        return (false, "Output is not writable: \(parent)")
    }

    /// `_add_disk_guardrail`
    static func addDiskGuardrail(_ report: inout PreflightReport, outputPath: String) {
        report.availableDiskBytes = PathUtil.diskFreeBytes(outputPath)
        guard let estimate = report.estimatedOutputBytes,
              let free = report.availableDiskBytes else { return }
        let required = Int(Double(estimate) * preflightDiskSafetyMultiplier) + preflightDiskReserveBytes
        report.requiredDiskBytes = required
        if free < required {
            report.errors.append("Insufficient disk space: need about \(formatBytes(required)), "
                + "available \(formatBytes(free))")
        }
    }

    /// Port of `preflight_media_job`.
    public static func mediaJob(inputPath: String,
                                outputPath: String,
                                compareMode: CompareMode = .none,
                                params: Params = Params.defaults) -> PreflightReport {
        var report = PreflightReport(input: inputPath, output: outputPath)

        let ext = PathUtil.ext(inputPath)
        if inputPath.isEmpty || !PathUtil.exists(inputPath) {
            report.errors.append("Input not found: \(inputPath)")
            return report
        }
        if !Runtime.mediaExts.contains(ext) {
            report.errors.append("Unsupported media type: \(ext.isEmpty ? "none" : ext)")
            return report
        }

        if Runtime.imageExts.contains(ext) {
            return imagePreflight(&report, inputPath: inputPath, outputPath: outputPath, params: params)
        }
        return videoPreflight(&report,
                              inputPath: inputPath,
                              outputPath: outputPath,
                              compareMode: compareMode,
                              params: params)
    }

    private static func imagePreflight(_ report: inout PreflightReport,
                                       inputPath: String,
                                       outputPath: String,
                                       params: Params) -> PreflightReport {
        report.kind = "image"
        guard let codec = Platform.imageCodec else {
            report.errors.append("Cannot read image header: no image codec registered")
            return report
        }
        guard let header = codec.readHeader(path: inputPath) else {
            report.errors.append("Cannot read image header: \(inputPath)")
            return report
        }

        let scaled = postStageOutputDimensions(width: header.width,
                                               height: header.height,
                                               params: params)
        let bands = max(3, header.bands)
        let pixelBytes = max(1, scaled.width * scaled.height * bands)
        let outExt = PathUtil.ext(outputPath)
        let estimatedOutput: Int
        if [".jpg", ".jpeg", ".webp"].contains(outExt) {
            estimatedOutput = max(64 * 1024, Int(Double(pixelBytes) * 0.7))
        } else {
            estimatedOutput = max(64 * 1024, scaled.width * scaled.height * 4)
        }
        let megapixels = Double(scaled.width * scaled.height) / 1_000_000.0
        let probe = probeWritableOutput(outputPath)

        report.width = scaled.width
        report.height = scaled.height
        report.frameCount = 1
        report.durationSeconds = 0
        report.fps = nil
        report.estimatedOutputBytes = estimatedOutput
        report.estimatedMemoryBytes = pixelBytes * preflightImageBufferMultiplier
        report.estimatedTimeSeconds = max(1, Int(ceil(max(0.2, megapixels * 0.8))))
        report.outputWritable = probe.ok
        report.outputDetail = probe.detail
        if !probe.ok { report.errors.append(probe.detail) }

        addDiskGuardrail(&report, outputPath: outputPath)
        report.ok = report.errors.isEmpty
        return report
    }

    private static func videoPreflight(_ report: inout PreflightReport,
                                       inputPath: String,
                                       outputPath: String,
                                       compareMode: CompareMode,
                                       params: Params) -> PreflightReport {
        report.kind = "video"
        guard let media = Platform.media else {
            report.errors.append("Cannot open video: no media backend registered")
            return report
        }
        guard let reader = media.openReader(path: inputPath) else {
            report.errors.append("Cannot open video: \(inputPath)")
            return report
        }
        defer { reader.close() }

        let properties = reader.properties
        let width = properties.width
        let height = properties.height
        var fps = properties.fps
        let frameCount = properties.frameCount

        if width <= 0 || height <= 0 {
            report.errors.append("Cannot determine video resolution")
        }
        if fps <= 0 || !fps.isFinite {
            fps = 30.0
            report.warnings.append("Video FPS is unknown; estimating at 30 FPS")
        }
        if frameCount <= 0 {
            report.warnings.append("Frame count is unknown; progress and size estimates are conservative")
        }

        let outputSize = videoOutputSize(width: width, height: height,
                                         mode: compareMode, params: params)
        let estimatedFrames = max(frameCount, 1)
        let estimatedOutput = max(
            max(report.inputSizeBytes ?? 0,
                Int(Double(outputSize.width * outputSize.height * estimatedFrames)
                    * preflightVideoBytesPerPixelFrame)),
            256 * 1024)
        let megapixels = Double(max(outputSize.width, 1) * max(outputSize.height, 1)) / 1_000_000.0
        let canEncode = media.canEncode(path: outputPath,
                                        width: outputSize.width,
                                        height: outputSize.height,
                                        fps: fps)
        let codecDetail = canEncode ? "mp4v writer available" : "Video writer is unavailable"

        report.width = width
        report.height = height
        report.outputWidth = outputSize.width
        report.outputHeight = outputSize.height
        report.frameCount = frameCount
        report.durationSeconds = frameCount > 0 ? Double(frameCount) / fps : nil
        report.fps = fps
        report.estimatedOutputBytes = estimatedOutput
        report.estimatedMemoryBytes = max(outputSize.width, 1) * max(outputSize.height, 1) * 3 * 8
        report.estimatedTimeSeconds = Int(ceil(Double(estimatedFrames) * max(0.03, megapixels * 0.08)))
        report.codecOK = canEncode
        report.codecDetail = codecDetail
        report.outputWritable = canEncode
        if !canEncode { report.errors.append(codecDetail) }

        addDiskGuardrail(&report, outputPath: outputPath)
        report.ok = report.errors.isEmpty
        return report
    }

    /// `format_preflight_summary`
    public static func summary(_ report: PreflightReport?) -> String {
        guard let report = report else { return "Preflight unavailable" }
        let size = "\(report.width ?? 0)x\(report.height ?? 0)"
        let outputSize = formatBytes(report.estimatedOutputBytes)
        let memory = formatBytes(report.estimatedMemoryBytes)
        let disk = formatBytes(report.availableDiskBytes)
        let eta = formatDuration(report.estimatedTimeSeconds.map(Double.init))

        if report.kind == "video" {
            let frames = (report.frameCount ?? 0) > 0 ? "\(report.frameCount!)" : "unknown"
            let fpsText = report.fps.map { String(format: "%.2f fps", $0) } ?? "unknown fps"
            let duration = formatTimecode(report.durationSeconds)
            let outSize = "\(report.outputWidth ?? 0)x\(report.outputHeight ?? 0)"
            let codec = (report.codecOK ?? false) ? "OK" : "failed"
            return "Preflight: video \(size)->\(outSize), \(frames) frames, \(duration), \(fpsText); "
                + "est output \(outputSize), est memory \(memory), est time \(eta), "
                + "free disk \(disk), codec \(codec)"
        }
        return "Preflight: image \(size); est output \(outputSize), est memory \(memory), "
            + "est time \(eta), free disk \(disk), "
            + "output \(report.outputWritable ? "writable" : "blocked")"
    }

    /// `preflight_failure_message`
    public static func failureMessage(_ report: PreflightReport?) -> String {
        guard let report = report else { return "preflight unavailable" }
        if report.errors.isEmpty { return "unknown preflight failure" }
        return report.errors.joined(separator: "; ")
    }
}
