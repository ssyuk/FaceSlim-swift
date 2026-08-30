// BatchManifest.swift — 1:1 port of `load_batch_manifest`, `jobs_from_files`,
// and `media_files_from_paths`.
//
// A manifest supplies defaults at the top level and lets each entry override
// them. The layering is: DEFAULT_PARAMS, then the manifest preset/params, then
// the entry preset/params.

import Foundation

/// One unit of batch work — the dict the Python passes between threads.
public struct MediaJob {
    public var input: String
    public var outputDirectory: String?
    /// An explicit output path, which wins over `outputDirectory`.
    public var output: String?
    public var params: Params
    public var maxFaces: Int
    public var watermark: Bool
    public var preserveMetadata: Bool
    public var compareMode: CompareMode
    public var parserModel: String
    public var onnxProvider: String

    public init(input: String,
                outputDirectory: String? = nil,
                output: String? = nil,
                params: Params = Params.defaults,
                maxFaces: Int = 1,
                watermark: Bool = false,
                preserveMetadata: Bool = true,
                compareMode: CompareMode = .none,
                parserModel: String = ModelRegistry.defaultParserModel,
                onnxProvider: String = defaultONNXProvider) {
        self.input = input
        self.outputDirectory = outputDirectory
        self.output = output
        self.params = params
        self.maxFaces = maxFaces
        self.watermark = watermark
        self.preserveMetadata = preserveMetadata
        self.compareMode = compareMode
        self.parserModel = parserModel
        self.onnxProvider = onnxProvider
    }
}

public enum BatchManifest {

    /// `media_files_from_paths` — expands directories, keeps files, warns on
    /// anything missing. Sorted, as in the Python.
    public static func mediaFiles(from paths: [String]) -> [String] {
        var inputs: [String] = []
        for path in paths {
            if PathUtil.isDirectory(path) {
                for entry in PathUtil.listDirectory(path)
                where Runtime.mediaExts.contains(PathUtil.ext(entry)) {
                    inputs.append(PathUtil.join(path, entry))
                }
            } else if PathUtil.isFile(path) {
                inputs.append(path)
            } else {
                FaceSlimLog.write("Warning: \(path) not found, skipping")
            }
        }
        return inputs.sorted()
    }

    /// `jobs_from_files`
    public static func jobs(from files: [String],
                            outputDirectory: String,
                            params: Params,
                            maxFaces: Int = 1,
                            watermark: Bool = false,
                            preserveMetadata: Bool = true,
                            compareMode: CompareMode = .none,
                            parserModel: String? = nil,
                            onnxProvider: String? = nil) -> [MediaJob] {
        return files.map { file in
            MediaJob(input: file,
                     outputDirectory: outputDirectory,
                     output: nil,
                     params: params,
                     maxFaces: maxFaces,
                     watermark: watermark,
                     preserveMetadata: preserveMetadata,
                     compareMode: compareMode,
                     parserModel: ModelRegistry.parserModelKey(parserModel),
                     onnxProvider: onnxProviderKey(onnxProvider))
        }
    }

    /// `_manifest_path` — relative entries resolve against the manifest's own
    /// directory, not the working directory.
    static func resolve(_ baseDirectory: String, _ value: String?) -> String? {
        guard let value = value, !value.isEmpty else { return value }
        if PathUtil.isAbsolute(value) { return value }
        return PathUtil.abspath(PathUtil.join(baseDirectory, value))
    }

    public enum ManifestError: Error, CustomStringConvertible {
        case unreadable(String)
        case malformed(String)

        public var description: String {
            switch self {
            case .unreadable(let path): return "Cannot read manifest: \(path)"
            case .malformed(let detail): return "Malformed manifest: \(detail)"
            }
        }
    }

    /// Parses the `face_params` map, whose keys are 1-based face numbers as
    /// strings. Non-numeric keys are left alone by the Python; they simply never
    /// match a face index, so they are dropped here.
    static func parseFaceParams(_ raw: [String: JSONValue]) -> [Int: [String: Int]] {
        var result: [Int: [String: Int]] = [:]
        for (key, value) in raw {
            guard let faceNumber = Int(key), let object = value.objectValue else { continue }
            var overrides: [String: Int] = [:]
            for (paramKey, paramValue) in object {
                let normalized = normalizeParamKey(paramKey)
                if let intValue = paramValue.intValue, cliParamKeys.contains(normalized) {
                    overrides[normalized] = intValue
                }
            }
            result[faceNumber - 1] = overrides
        }
        return result
    }

    /// Port of `load_batch_manifest`.
    public static func load(manifestPath: String,
                            fallbackOutput: String? = nil,
                            fallbackParserModel: String? = nil,
                            fallbackONNXProvider: String? = nil) throws -> [MediaJob] {
        guard let data = FileManager.default.contents(atPath: manifestPath) else {
            throw ManifestError.unreadable(manifestPath)
        }
        // The Python opens with encoding="utf-8-sig", so a BOM is tolerated.
        var payload = data
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        if payload.count >= 3, [UInt8](payload.prefix(3)) == bom {
            payload = payload.dropFirst(3)
        }
        guard let object = try? JSONSerialization.jsonObject(with: payload),
              let root = JSONValue.from(object).objectValue else {
            throw ManifestError.malformed(manifestPath)
        }

        let baseDirectory = PathUtil.dirname(PathUtil.abspath(manifestPath))

        // ── Manifest-level defaults ───────────────────────────────────────
        var defaultParams = try paramsFromPresetAndOverrides(
            presetName: root["preset"]?.stringValue,
            overrides: coerceParamOverrides(root["params"]?.objectValue ?? [:]))
        if let postStage = root["post_stage_model"]?.stringValue, !postStage.isEmpty {
            defaultParams.postStageModel = postStageModelKey(postStage)
        }
        let defaultParserModel = ModelRegistry.parserModelKey(
            root["parser_model"]?.stringValue ?? fallbackParserModel)
        let defaultProvider = onnxProviderKey(
            root["onnx_provider"]?.stringValue ?? fallbackONNXProvider)
        if let faceParams = root["face_params"]?.objectValue, !faceParams.isEmpty {
            defaultParams.faceParams = parseFaceParams(faceParams)
        }
        let defaultOutput = resolve(baseDirectory,
                                    root["output"]?.stringValue
                                        ?? fallbackOutput
                                        ?? "faceslim_output") ?? "faceslim_output"
        let defaultFaces = root["faces"]?.intValue ?? 1
        let defaultWatermark = root["watermark"]?.boolValue ?? false
        let defaultPreserve = root["preserve_metadata"]?.boolValue ?? true
        let defaultCompare = CompareMode.parse(root["video_compare"]?.stringValue)

        // `data.get("files") or data.get("jobs") or []`
        let entries = root["files"]?.arrayValue ?? root["jobs"]?.arrayValue ?? []

        var jobs: [MediaJob] = []
        for entry in entries {
            // A bare string is shorthand for {"input": ...}.
            let fields: [String: JSONValue]
            if let text = entry.stringValue {
                fields = ["input": .string(text)]
            } else if let object = entry.objectValue {
                fields = object
            } else {
                continue
            }

            let inputValue = fields["input"]?.stringValue ?? fields["path"]?.stringValue
            guard let input = resolve(baseDirectory, inputValue), !input.isEmpty else { continue }

            var params = defaultParams
            if let preset = fields["preset"]?.stringValue, !preset.isEmpty {
                params.update(try resolvePreset(preset))
            }
            if let overrides = fields["params"]?.objectValue {
                let coerced = coerceParamOverrides(overrides)
                params.update(coerced.ints)
                if let postStage = coerced.postStageModel {
                    params.postStageModel = postStage
                }
            }
            if let postStage = fields["post_stage_model"]?.stringValue, !postStage.isEmpty {
                params.postStageModel = postStageModelKey(postStage)
            }
            if let faceParams = fields["face_params"]?.objectValue {
                params.faceParams = parseFaceParams(faceParams)
            }

            let outputDirectory = resolve(baseDirectory,
                                          fields["output_dir"]?.stringValue) ?? defaultOutput
            let explicitOutput = fields["output"]?.stringValue.flatMap {
                resolve(baseDirectory, $0)
            }

            jobs.append(MediaJob(
                input: input,
                outputDirectory: outputDirectory,
                output: explicitOutput,
                params: params,
                maxFaces: fields["faces"]?.intValue ?? defaultFaces,
                watermark: fields["watermark"]?.boolValue ?? defaultWatermark,
                preserveMetadata: fields["preserve_metadata"]?.boolValue ?? defaultPreserve,
                compareMode: fields["video_compare"].flatMap { CompareMode.parse($0.stringValue) }
                    ?? defaultCompare,
                parserModel: ModelRegistry.parserModelKey(
                    fields["parser_model"]?.stringValue ?? defaultParserModel),
                onnxProvider: onnxProviderKey(
                    fields["onnx_provider"]?.stringValue ?? defaultProvider)))
        }
        return jobs
    }
}
