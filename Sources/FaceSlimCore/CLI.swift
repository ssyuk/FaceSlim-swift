// CLI.swift — 1:1 port of faceslim/cli.py.
//
// Hand-rolled argument parsing rather than swift-argument-parser, to keep
// FaceSlimCore dependency-free. Flag names, dests, choices, and the printed
// output formats all match the Python; the CLI is a documented interface and
// scripts depend on the exact strings.

import Foundation

public struct CLIArguments {
    public var input: [String] = []
    public var output: String?
    public var preset: String?

    /// Only the flags the user actually passed; absent means "leave the preset
    /// or default alone", which is why these are optional.
    public var paramOverrides: [String: Int] = [:]
    public var postStageModel: String?

    public var faces: Int?
    public var facePresets: [String] = []
    public var faceParams: [String] = []
    public var manifest: String?
    public var watermark = false
    public var stripMetadata = false
    public var videoCompare: CompareMode = .none
    public var parserModel: String = ModelRegistry.defaultParserModel
    public var onnxProvider: String?

    public var providerDiagnostics = false
    public var listModels = false
    public var redownloadModel: String?
    public var locale: String?
    public var listPresets = false
    public var help = false

    public init() {}
}

public enum CLIError: Error, CustomStringConvertible {
    case unknownArgument(String)
    case missingValue(String)
    case invalidValue(String, String)
    case invalidChoice(String, String, [String])

    public var description: String {
        switch self {
        case .unknownArgument(let flag):
            return "unrecognized arguments: \(flag)"
        case .missingValue(let flag):
            return "argument \(flag): expected one argument"
        case .invalidValue(let flag, let value):
            return "argument \(flag): invalid value: '\(value)'"
        case .invalidChoice(let flag, let value, let choices):
            return "argument \(flag): invalid choice: '\(value)' (choose from "
                + choices.map { "'\($0)'" }.joined(separator: ", ") + ")"
        }
    }
}

public enum CLI {

    /// Maps each `--flag` to the params key it sets. Mirrors the argparse
    /// `dest=` values, including the dash-to-underscore renames.
    static let parameterFlags: [String: String] = [
        "--jaw": "jaw",
        "--cheeks": "cheeks",
        "--chin": "chin",
        "--face-width": "face_width",
        "--forehead": "forehead",
        "--nose": "nose",
        "--eye-enlarge": "eye_enlarge",
        "--lip-plump": "lip_plump",
        "--expression-neutralize": "expression_neutralize",
        "--skin-smooth": "skin_smooth",
        "--teeth-whiten": "teeth_whiten",
        "--eye-sharpen": "eye_sharpen",
        "--skin-tone-even": "skin_tone_even",
        "--lip-color": "lip_color",
        "--under-eye": "under_eye",
        "--hair-hue": "hair_hue",
        "--hair-saturation": "hair_saturation",
        "--hair-density": "hair_density",
        "--blush": "blush",
        "--lip-gloss": "lip_gloss",
        "--eye-shadow": "eye_shadow",
        "--smoothing": "smoothing",
        "--temporal": "temporal",
        "--bg-protect": "bg_protect",
        "--matting-refine": "matting_refine",
        "--post-strength": "post_stage_strength",
        "--post-fidelity": "post_stage_fidelity",
        "--post-tile": "post_stage_tile"
    ]

    // MARK: - Parsing

    public static func parse(_ arguments: [String]) throws -> CLIArguments {
        var result = CLIArguments()
        var index = 0

        func nextValue(for flag: String) throws -> String {
            index += 1
            guard index < arguments.count else { throw CLIError.missingValue(flag) }
            return arguments[index]
        }

        while index < arguments.count {
            let argument = arguments[index]

            if let key = parameterFlags[argument] {
                let raw = try nextValue(for: argument)
                guard let value = Int(raw) else {
                    throw CLIError.invalidValue(argument, raw)
                }
                result.paramOverrides[key] = value
                index += 1
                continue
            }

            switch argument {
            case "--help", "-h":
                result.help = true

            case "--input", "-i":
                // nargs='+' — consume until the next flag.
                index += 1
                var collected: [String] = []
                while index < arguments.count && !arguments[index].hasPrefix("-") {
                    collected.append(arguments[index])
                    index += 1
                }
                if collected.isEmpty { throw CLIError.missingValue(argument) }
                result.input.append(contentsOf: collected)
                continue

            case "--output", "-o":
                result.output = try nextValue(for: argument)
            case "--preset", "-p":
                result.preset = try nextValue(for: argument)

            case "--post-stage":
                let value = try nextValue(for: argument)
                let choices = postStageOptionsOrdered.map { $0.key }
                guard choices.contains(value) else {
                    throw CLIError.invalidChoice(argument, value, choices)
                }
                result.postStageModel = value

            case "--faces":
                let raw = try nextValue(for: argument)
                guard let value = Int(raw) else { throw CLIError.invalidValue(argument, raw) }
                result.faces = value

            case "--face-preset":
                result.facePresets.append(try nextValue(for: argument))
            case "--face-param":
                result.faceParams.append(try nextValue(for: argument))
            case "--manifest":
                result.manifest = try nextValue(for: argument)

            case "--watermark":
                result.watermark = true
            case "--strip-metadata":
                result.stripMetadata = true

            case "--video-compare":
                let value = try nextValue(for: argument)
                let choices = ["none", "split", "side_by_side"]
                guard choices.contains(value) else {
                    throw CLIError.invalidChoice(argument, value, choices)
                }
                result.videoCompare = CompareMode.parse(value)

            case "--parser-model":
                let value = try nextValue(for: argument)
                let choices = ModelRegistry.parserModelsOrdered.map { $0.key }
                guard choices.contains(value) else {
                    throw CLIError.invalidChoice(argument, value, choices)
                }
                result.parserModel = value

            case "--onnx-provider":
                let value = try nextValue(for: argument)
                let choices = onnxProviderOptionsOrdered.map { $0.key }
                guard choices.contains(value) else {
                    throw CLIError.invalidChoice(argument, value, choices)
                }
                result.onnxProvider = value

            case "--provider-diagnostics":
                result.providerDiagnostics = true
            case "--list-models":
                result.listModels = true

            case "--redownload-model":
                let value = try nextValue(for: argument)
                let choices = ["all"] + ModelRegistry.all.map { $0.key }
                guard choices.contains(value) else {
                    throw CLIError.invalidChoice(argument, value, choices)
                }
                result.redownloadModel = value

            case "--locale":
                let value = try nextValue(for: argument)
                let choices = ["en", "pseudo", "qps"]
                guard choices.contains(value) else {
                    throw CLIError.invalidChoice(argument, value, choices)
                }
                result.locale = value

            case "--list-presets":
                result.listPresets = true

            default:
                throw CLIError.unknownArgument(argument)
            }
            index += 1
        }
        return result
    }

    // MARK: - Informational commands

    /// `--list-presets`
    public static func listPresetsText() -> String {
        var lines: [String] = []
        lines.append("")
        lines.append("\(tr("FaceSlim")) v\(Runtime.version) - \(tr("Available Presets")):")
        lines.append("")
        lines.append("\(tr("Built-in")):")
        for entry in builtInPresetsOrdered {
            // Declaration order, not sorted — the Python iterates the dict.
            let description = entry.values
                .filter { $0.value > 0 }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: ", ")
            lines.append("  \(padded(entry.name, to: 15)) \(description)")
        }
        let custom = PresetManager.listCustom()
        if !custom.isEmpty {
            lines.append("")
            lines.append("\(tr("Custom")):")
            // Custom presets come from JSON, whose key order Swift's parser does
            // not preserve, so these are sorted. Recorded in Docs/PORTING.md.
            for name in custom.keys.sorted() {
                let values = custom[name] ?? [:]
                let description = values.keys.sorted()
                    .filter { (values[$0] ?? 0) > 0 }
                    .map { "\($0)=\(values[$0]!)" }
                    .joined(separator: ", ")
                lines.append("  \(padded(name, to: 15)) \(description)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// `f"{name:15s}"`
    static func padded(_ text: String, to width: Int) -> String {
        if text.count >= width { return text }
        return text + String(repeating: " ", count: width - text.count)
    }

    /// `--list-models`
    public static func listModelsText(providerPreference: String?) -> String {
        return "\n\(tr("FaceSlim")) v\(Runtime.version) - \(tr("Model Inventory"))\n\n"
            + modelInventoryText(providerPreference: providerPreference)
    }

    /// `--provider-diagnostics`
    public static func providerDiagnosticsCommandText(providerPreference: String?,
                                                      parserModel: String?) -> String {
        return "\nFaceSlim v\(Runtime.version) - ONNX Provider Diagnostics\n\n"
            + providerDiagnosticsText(providerPreference: providerPreference,
                                      parserModel: parserModel,
                                      runBenchmark: true,
                                      ensureParser: true)
    }

    public static let usage = """
    usage: FaceSlim [-h] [--input INPUT [INPUT ...]] [--output OUTPUT] [--preset PRESET]
                    [--jaw JAW] [--cheeks CHEEKS] [--chin CHIN] [--face-width FACE_WIDTH]
                    [--forehead FOREHEAD] [--nose NOSE] [--eye-enlarge EYE_ENLARGE]
                    [--lip-plump LIP_PLUMP] [--expression-neutralize EXPRESSION_NEUTRALIZE]
                    [--skin-smooth SKIN_SMOOTH] [--teeth-whiten TEETH_WHITEN]
                    [--eye-sharpen EYE_SHARPEN] [--skin-tone-even SKIN_TONE_EVEN]
                    [--lip-color LIP_COLOR] [--under-eye UNDER_EYE] [--hair-hue HAIR_HUE]
                    [--hair-saturation HAIR_SATURATION] [--hair-density HAIR_DENSITY]
                    [--blush BLUSH] [--lip-gloss LIP_GLOSS] [--eye-shadow EYE_SHADOW]
                    [--smoothing SMOOTHING] [--temporal TEMPORAL] [--bg-protect BG_PROTECT]
                    [--matting-refine MATTING_REFINE] [--post-stage POST_STAGE]
                    [--post-strength POST_STRENGTH] [--post-fidelity POST_FIDELITY]
                    [--post-tile POST_TILE] [--faces FACES] [--face-preset FACE=PRESET]
                    [--face-param FACE:key=value] [--manifest MANIFEST] [--watermark]
                    [--strip-metadata] [--video-compare {none,split,side_by_side}]
                    [--parser-model {bisenet_resnet18,bisenet_resnet34}]
                    [--onnx-provider {auto,cpu,cuda,directml}] [--provider-diagnostics]
                    [--list-models] [--redownload-model MODEL] [--locale {en,pseudo,qps}]
                    [--list-presets]

    FaceSlim v\(Runtime.version) - AI Face Slimming & Reshaping Suite

    Examples:
      faceslim                                          # Show this help
      faceslim --input video.mp4 --preset Moderate
      faceslim --input photo.jpg --jaw 50 --cheeks 30
      faceslim --input ./photos/ --output ./results/ --preset Strong
      faceslim --input a.mp4 b.jpg --faces 3 --preset "Full Sculpt"
    """

    // MARK: - Processing

    public struct ProcessResult {
        public var processed = 0
        public var failed = 0
        public var outputDirectory = ""
        /// The process exit code: 1 when anything failed, as in the Python.
        public var exitCode: Int { return failed > 0 ? 1 : 0 }
    }

    /// Port of `cli_process`.
    public static func process(_ arguments: CLIArguments,
                               emit: (String) -> Void) throws -> ProcessResult {
        let parserModel = ModelRegistry.parserModelKey(arguments.parserModel)
        let onnxProvider = onnxProviderKey(arguments.onnxProvider)

        var overrides = ParamOverrides(ints: [:], postStageModel: arguments.postStageModel)
        for (key, value) in arguments.paramOverrides {
            overrides.ints[key] = max(0, min(value, paramUpperBound(key)))
        }
        var params = try paramsFromPresetAndOverrides(presetName: arguments.preset,
                                                      overrides: overrides)
        let faceOverrides = try parseFaceOverrides(facePresets: arguments.facePresets,
                                                   faceParams: arguments.faceParams)
        if !faceOverrides.isEmpty {
            params.faceParams = faceOverrides
        }

        let maxFaces = arguments.faces ?? 1

        var jobs: [MediaJob]
        var inputs: [String]
        if let manifest = arguments.manifest {
            jobs = try BatchManifest.load(manifestPath: manifest,
                                          fallbackOutput: arguments.output,
                                          fallbackParserModel: parserModel,
                                          fallbackONNXProvider: onnxProvider)
            inputs = jobs.map { $0.input }
        } else {
            inputs = BatchManifest.mediaFiles(from: arguments.input)
            jobs = []
        }

        if inputs.isEmpty {
            emit("No input files found")
            var result = ProcessResult()
            result.failed = 1
            return result
        }

        let outputDirectory = arguments.output
            ?? PathUtil.join(PathUtil.dirname(inputs[0]), "faceslim_output")
        PathUtil.makeDirectories(outputDirectory)

        if arguments.manifest == nil {
            jobs = BatchManifest.jobs(from: inputs,
                                      outputDirectory: outputDirectory,
                                      params: params,
                                      maxFaces: maxFaces,
                                      watermark: arguments.watermark,
                                      preserveMetadata: !arguments.stripMetadata,
                                      compareMode: arguments.videoCompare,
                                      parserModel: parserModel,
                                      onnxProvider: onnxProvider)
        }

        emit("")
        emit("FaceSlim v\(Runtime.version) - CLI Mode")
        emit("  ONNX Provider: \(onnxProviderLabel(onnxProvider))")
        emit("  Post-stage: \(postStageModelLabel(params.postStageModel))")
        emit("  Files: \(inputs.count)")
        emit("  Params: \(nonZeroParamsDescription(params))")
        emit("  Output: \(outputDirectory)")
        emit("")

        var result = ProcessResult()
        result.outputDirectory = outputDirectory

        let worker = BatchWorker(files: inputs,
                                 outputDirectory: outputDirectory,
                                 params: params,
                                 maxFaces: maxFaces,
                                 watermark: arguments.watermark,
                                 preserveMetadata: !arguments.stripMetadata,
                                 compareMode: arguments.videoCompare,
                                 jobs: jobs,
                                 parserModel: parserModel,
                                 onnxProvider: onnxProvider)

        var currentName = ""
        worker.run { event in
            switch event {
            case .progress(let current, let total, let filename):
                currentName = filename
                emit("  [\(current)/\(total)] \(filename)")
            case .jobUpdate(_, let status, _, let detail, _):
                if status == "Failed" {
                    emit("    FAIL (\(detail))")
                } else if status == "Done" {
                    emit("    OK")
                } else if detail.hasPrefix("Preflight:") {
                    emit("    \(detail)")
                }
            case .finished(let processed, let failed, _):
                result.processed = processed
                result.failed = failed
            case .error(let message):
                emit("ERROR: \(message) (\(currentName))")
                result.failed += 1
            default:
                break
            }
        }

        emit("")
        emit("Done: \(result.processed) processed, \(result.failed) failed")
        emit("Output: \(outputDirectory)")
        if result.failed > 0 {
            emit("Render diagnostics: \(Runtime.renderLogPath)")
        }
        return result
    }

    /// `json.dumps({k: v for k, v in params.items() if v != 0}, indent=2)`
    static func nonZeroParamsDescription(_ params: Params) -> String {
        let entries = params.ints.keys.sorted()
            .filter { (params.ints[$0] ?? 0) != 0 }
            .map { "\"\($0)\": \(params.ints[$0]!)" }
        var parts = entries
        if params.postStageModel != postStageOff {
            parts.append("\"post_stage_model\": \"\(params.postStageModel)\"")
        }
        return "{" + parts.joined(separator: ", ") + "}"
    }

    // MARK: - Entry point

    /// Port of `main()`. Returns the process exit code.
    public static func main(_ rawArguments: [String], emit: (String) -> Void) -> Int {
        Runtime.bootstrap()

        let arguments: CLIArguments
        do {
            arguments = try parse(rawArguments)
        } catch {
            emit("\(error)")
            return 2
        }

        if let locale = arguments.locale {
            I18n.setLocale(locale)
        }
        if arguments.help || rawArguments.isEmpty {
            emit(usage)
            return 0
        }

        if arguments.listPresets {
            emit(listPresetsText())
            return 0
        }
        if arguments.listModels {
            emit(listModelsText(providerPreference: arguments.onnxProvider))
            return 0
        }
        if let modelKey = arguments.redownloadModel {
            emit("\nFaceSlim v\(Runtime.version) - Model Redownload\n")
            do {
                let results = try redownloadModels(modelKey)
                for entry in results {
                    emit("  \(entry.key): \(entry.ok ? "OK" : "FAILED")")
                }
                emit("\n" + modelInventoryText(providerPreference: arguments.onnxProvider))
                return results.allSatisfy { $0.ok } ? 0 : 1
            } catch {
                emit("ERROR: \(error)")
                return 1
            }
        }
        if arguments.providerDiagnostics {
            emit(providerDiagnosticsCommandText(providerPreference: arguments.onnxProvider,
                                                parserModel: arguments.parserModel))
            return 0
        }

        if arguments.input.isEmpty && arguments.manifest == nil {
            // The Python launches the GUI here; the Swift port has no GUI, so
            // it prints usage instead. The FxPlug plug-in is the UI.
            emit(usage)
            return 0
        }

        // `ensure_model()` — fatal, because nothing works without landmarks.
        if !ensureLandmarkModel() {
            emit("ERROR: Model not available. Download from:\n  \(ModelRegistry.landmark.url)")
            return 1
        }
        // Non-fatal: falls back to the landmark mask.
        if ONNXBackend.makeSession != nil {
            _ = ensureParsingModel(arguments.parserModel)
        }

        do {
            let result = try process(arguments, emit: emit)
            return result.exitCode
        } catch {
            emit("ERROR: \(error)")
            return 1
        }
    }
}
