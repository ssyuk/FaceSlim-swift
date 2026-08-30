// Models.swift — 1:1 port of faceslim/models.py
//
// Model manifests, verified downloads, and ONNX provider diagnostics.
//
// Python stores each manifest as a dict and each registry as a dict-of-dicts.
// Swift dictionaries are unordered, but the registry order is load-bearing —
// it drives CLI `choices=`, combo-box population, and `all_model_configs()` —
// so each registry is an ordered array with a keyed lookup built from it.

import Foundation
#if canImport(FoundationNetworking)
// On Linux, URLSession lives in a module split out of Foundation.
import FoundationNetworking
#endif

public let modelManifestVersion = 1

// MARK: - Manifest

public struct ModelConfig: Equatable {
    public let key: String
    public let label: String
    /// "landmark" | "parser" | "matting" | "face_restoration" | "upscale"
    public let kind: String
    public let filename: String
    public let url: String
    public let source: String
    public let sourceURL: String
    public let license: String
    public let licenseURL: String
    public let sizeBytes: Int
    public let sha256: String

    public init(key: String, label: String, kind: String, filename: String, url: String,
                source: String, sourceURL: String, license: String, licenseURL: String,
                sizeBytes: Int, sha256: String) {
        self.key = key
        self.label = label
        self.kind = kind
        self.filename = filename
        self.url = url
        self.source = source
        self.sourceURL = sourceURL
        self.license = license
        self.licenseURL = licenseURL
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }

    /// `_model_path(cfg)`
    public var cachePath: String {
        return PathUtil.join(Runtime.modelDir, filename)
    }
}

public enum ModelRegistry {

    // ── Face landmarker ───────────────────────────────────────────────────
    public static let landmark = ModelConfig(
        key: "face_landmarker",
        label: "MediaPipe Face Landmarker",
        kind: "landmark",
        filename: "face_landmarker.task",
        url: "https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/latest/face_landmarker.task",
        source: "Google MediaPipe",
        sourceURL: "https://github.com/google-ai-edge/mediapipe",
        license: "Apache-2.0",
        licenseURL: "https://github.com/google-ai-edge/mediapipe/blob/master/LICENSE",
        sizeBytes: 3_758_596,
        sha256: "64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff")

    // ── Face parsing (BiSeNet) ────────────────────────────────────────────
    public static let parserModelsOrdered: [ModelConfig] = [
        ModelConfig(
            key: "bisenet_resnet18",
            label: "BiSeNet ResNet18 (fast)",
            kind: "parser",
            filename: "bisenet_face_parsing.onnx",
            url: "https://github.com/yakhyo/face-parsing/releases/download/weights/resnet18.onnx",
            source: "yakhyo/face-parsing",
            sourceURL: "https://github.com/yakhyo/face-parsing",
            license: "MIT",
            licenseURL: "https://github.com/yakhyo/face-parsing/blob/main/LICENSE",
            sizeBytes: 53_205_364,
            sha256: "0d9bd318e46987c3bdbfacae9e2c0f461cae1c6ac6ea6d43bbe541a91727e33f"),
        ModelConfig(
            key: "bisenet_resnet34",
            label: "BiSeNet ResNet34 (quality)",
            kind: "parser",
            filename: "bisenet_resnet34.onnx",
            url: "https://github.com/yakhyo/face-parsing/releases/download/weights/resnet34.onnx",
            source: "yakhyo/face-parsing",
            sourceURL: "https://github.com/yakhyo/face-parsing",
            license: "MIT",
            licenseURL: "https://github.com/yakhyo/face-parsing/blob/main/LICENSE",
            sizeBytes: 93_632_554,
            sha256: "5b805bba7b5660ab7070b5a381dcf75e5b3e04199f1e9387232a77a00095102e")
    ]

    public static let parserModels: [String: ModelConfig] = {
        var table: [String: ModelConfig] = [:]
        for config in parserModelsOrdered { table[config.key] = config }
        return table
    }()

    public static let defaultParserModel = "bisenet_resnet18"

    // ── Matting (MODNet) ──────────────────────────────────────────────────
    public static let matte = ModelConfig(
        key: "modnet_photographic",
        label: "MODNet Photographic Matting",
        kind: "matting",
        filename: "modnet_photographic.onnx",
        url: "https://github.com/yakhyo/modnet/releases/download/weights/modnet_photographic.onnx",
        source: "yakhyo/modnet",
        sourceURL: "https://github.com/yakhyo/modnet",
        license: "Apache-2.0",
        licenseURL: "https://github.com/yakhyo/modnet/blob/main/LICENSE",
        sizeBytes: 25_969_398,
        sha256: "5069a5e306b9f5e9f4f2b0360264c9f8ea13b257c7c39943c7cf6a2ec3a102ae")

    // ── Restoration / upscale post-stage ──────────────────────────────────
    public static let restorationModelsOrdered: [ModelConfig] = [
        ModelConfig(
            key: "gfpgan_1.4",
            label: "GFPGAN 1.4 Face Restoration",
            kind: "face_restoration",
            filename: "gfpgan_1.4.onnx",
            url: "https://huggingface.co/facefusion/models-3.0.0/resolve/main/gfpgan_1.4.onnx",
            source: "TencentARC/GFPGAN via FaceFusion assets",
            sourceURL: "https://github.com/TencentARC/GFPGAN",
            license: "Apache-2.0",
            licenseURL: "https://github.com/TencentARC/GFPGAN/blob/master/LICENSE",
            sizeBytes: 340_299_087,
            sha256: "accc4757b26bdb89b32b4d3500d4f79c9dff97c1dd7c7104bf9dcb95e3311385"),
        ModelConfig(
            key: "real_esrgan_x2",
            label: "Real-ESRGAN 2x Upscale",
            kind: "upscale",
            filename: "real_esrgan_x2.onnx",
            url: "https://huggingface.co/facefusion/models-3.0.0/resolve/main/real_esrgan_x2.onnx",
            source: "xinntao/Real-ESRGAN via FaceFusion assets",
            sourceURL: "https://github.com/xinntao/Real-ESRGAN",
            license: "BSD-3-Clause",
            licenseURL: "https://github.com/xinntao/Real-ESRGAN/blob/master/LICENSE",
            sizeBytes: 69_552_244,
            sha256: "5be2d62ab3b0357986efb20a19638334c0e7a2a055ccbc52c77063da0482b3bb")
    ]

    public static let restorationModels: [String: ModelConfig] = {
        var table: [String: ModelConfig] = [:]
        for config in restorationModelsOrdered { table[config.key] = config }
        return table
    }()

    /// `all_model_configs()` — landmark, parsers sorted by key, matte,
    /// restoration sorted by key.
    public static var all: [ModelConfig] {
        return [landmark]
            + parserModelsOrdered.sorted { $0.key < $1.key }
            + [matte]
            + restorationModelsOrdered.sorted { $0.key < $1.key }
    }

    /// `model_config_by_key` — throws on an unknown key, like the Python KeyError.
    public static func config(forKey key: String) throws -> ModelConfig {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = all.first(where: { $0.key == trimmed }) else {
            throw FaceSlimError.unknownModel(key)
        }
        return match
    }

    // ── Parser selection helpers ──────────────────────────────────────────

    public static func parserModelKey(_ key: String?) -> String {
        guard let key = key, parserModels[key] != nil else { return defaultParserModel }
        return key
    }

    public static func parserModelLabel(_ key: String? = nil) -> String {
        return parserModels[parserModelKey(key)]!.label
    }

    public static func parserModelPath(_ key: String? = nil) -> String {
        return parserModels[parserModelKey(key)]!.cachePath
    }

    public static func parserModelReady(_ key: String? = nil) -> Bool {
        let config = parserModels[parserModelKey(key)]!
        return validateModelArtifact(atPath: config.cachePath, config: config).ok
    }

    /// `MODEL_PATH`
    public static var landmarkPath: String { landmark.cachePath }
    /// `MODNET_PATH`
    public static var mattePath: String { matte.cachePath }
}

public enum FaceSlimError: Error, CustomStringConvertible, Equatable {
    case unknownModel(String)
    case unknownPreset(String)
    case invalidArgument(String)
    case modelUnavailable(String)

    public var description: String {
        switch self {
        case .unknownModel(let key): return "Unknown model: \(key)"
        case .unknownPreset(let name): return "Unknown preset: \(name)"
        case .invalidArgument(let message): return message
        case .modelUnavailable(let label): return "\(label) unavailable"
        }
    }
}

// MARK: - Artifact verification

public struct ArtifactValidation: Equatable {
    public let ok: Bool
    public let reason: String

    public init(ok: Bool, reason: String) {
        self.ok = ok
        self.reason = reason
    }
}

/// `_format_size`
public func formatModelSize(_ sizeBytes: Int) -> String {
    return String(format: "%.1f MB", Double(sizeBytes) / (1024.0 * 1024.0))
}

/// Port of `validate_model_artifact`. Takes the size and hash directly so the
/// tests can validate an arbitrary fixture, matching the Python tests that pass
/// a partial config dict.
public func validateModelArtifact(atPath path: String,
                                  expectedSize: Int,
                                  expectedSHA256: String) -> ArtifactValidation {
    if !PathUtil.exists(path) {
        return ArtifactValidation(ok: false, reason: "missing")
    }
    guard let actualSize = PathUtil.fileSize(path) else {
        return ArtifactValidation(ok: false, reason: "missing")
    }
    if actualSize != expectedSize {
        return ArtifactValidation(ok: false, reason: "size \(actualSize) bytes, expected \(expectedSize)")
    }
    guard let actualHash = SHA256Digest.hashFile(atPath: path) else {
        return ArtifactValidation(ok: false, reason: "missing")
    }
    let expected = expectedSHA256.lowercased()
    if actualHash.lowercased() != expected {
        return ArtifactValidation(ok: false, reason: "sha256 \(actualHash), expected \(expected)")
    }
    return ArtifactValidation(ok: true, reason: "verified")
}

public func validateModelArtifact(atPath path: String, config: ModelConfig) -> ArtifactValidation {
    return validateModelArtifact(atPath: path,
                                 expectedSize: config.sizeBytes,
                                 expectedSHA256: config.sha256)
}

// MARK: - Verified download

public enum ModelDownloader {

    /// Injection point for tests and for hosts that route traffic through a
    /// proxy. Returns nil on success, or an error description.
    public static var fetch: (_ url: String, _ destination: String) -> String? = { url, destination in
        guard let source = URL(string: url) else { return "invalid URL" }
        // The completion handler runs on a URLSession queue, so the result
        // crosses a concurrency boundary; a locked box keeps that legal under
        // strict concurrency checking.
        let result = LockedBox<String?>(nil)
        let semaphore = DispatchSemaphore(value: 0)
        let task = URLSession.shared.downloadTask(with: source) { temporary, response, error in
            defer { semaphore.signal() }
            if let error = error {
                result.value = error.localizedDescription
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                result.value = "HTTP \(http.statusCode)"
                return
            }
            guard let temporary = temporary else {
                result.value = "no data"
                return
            }
            do {
                PathUtil.removeQuietly(destination)
                try FileManager.default.moveItem(at: temporary,
                                                 to: URL(fileURLWithPath: destination))
            } catch {
                result.value = error.localizedDescription
            }
        }
        task.resume()
        semaphore.wait()
        return result.value
    }

    /// Port of `_download_verified_model`.
    @discardableResult
    public static func downloadVerified(_ config: ModelConfig,
                                        optionalFailureNote: String? = nil) -> Bool {
        let path = config.cachePath
        let validation = validateModelArtifact(atPath: path, config: config)
        if validation.ok { return true }
        if PathUtil.exists(path) {
            FaceSlimLog.write("  Cached \(config.label) is invalid (\(validation.reason)); re-downloading.")
            PathUtil.removeQuietly(path)
        }

        let temporaryPath = "\(path).download-\(ProcessInfo.processInfo.processIdentifier).tmp"
        FaceSlimLog.write("Downloading \(config.label) (\(formatModelSize(config.sizeBytes)))...")
        PathUtil.makeDirectories(PathUtil.dirname(path))
        PathUtil.removeQuietly(temporaryPath)

        if let error = fetch(config.url, temporaryPath) {
            PathUtil.removeQuietly(temporaryPath)
            let note = optionalFailureNote.map { " (\($0))" } ?? ""
            FaceSlimLog.write("  \(config.label) download failed: \(error)\(note)")
            return false
        }

        let downloaded = validateModelArtifact(atPath: temporaryPath, config: config)
        if !downloaded.ok {
            PathUtil.removeQuietly(temporaryPath)
            FaceSlimLog.write("  Downloaded \(config.label) failed verification: \(downloaded.reason)")
            return false
        }
        do {
            PathUtil.removeQuietly(path)
            try FileManager.default.moveItem(atPath: temporaryPath, toPath: path)
        } catch {
            PathUtil.removeQuietly(temporaryPath)
            let note = optionalFailureNote.map { " (\($0))" } ?? ""
            FaceSlimLog.write("  \(config.label) download failed: \(error.localizedDescription)\(note)")
            return false
        }
        FaceSlimLog.write("  \(config.label) verified: sha256 \(String(config.sha256.prefix(12)))...")
        return true
    }
}

/// Mutable module state, matching the `HAS_BISENET` / `ACTIVE_PARSER_*` globals.
public enum ParserState {
    public static var hasBiSeNet = false
    public static var activeParserModel = ModelRegistry.defaultParserModel
    public static var activeParserPath = ModelRegistry.parserModelPath()
}

/// `ensure_model`
@discardableResult
public func ensureLandmarkModel() -> Bool {
    return ModelDownloader.downloadVerified(ModelRegistry.landmark)
}

/// `ensure_parsing_model`
@discardableResult
public func ensureParsingModel(_ modelKey: String? = nil) -> Bool {
    let key = ModelRegistry.parserModelKey(modelKey)
    let config = ModelRegistry.parserModels[key]!
    if ModelDownloader.downloadVerified(config, optionalFailureNote: "will use landmark fallback") {
        ParserState.hasBiSeNet = true
        ParserState.activeParserModel = key
        ParserState.activeParserPath = config.cachePath
        FaceSlimLog.write("  Face parsing model ready: \(config.label)")
        return true
    }
    ParserState.hasBiSeNet = false
    return false
}

/// `ensure_matting_model`
@discardableResult
public func ensureMattingModel() -> Bool {
    if ModelDownloader.downloadVerified(ModelRegistry.matte,
                                        optionalFailureNote: "matting refinement disabled") {
        FaceSlimLog.write("  MODNet matting model ready")
        return true
    }
    return false
}

/// `ensure_restoration_model`
@discardableResult
public func ensureRestorationModel(_ modelKey: String) -> Bool {
    guard let config = ModelRegistry.restorationModels[modelKey] else { return false }
    return ModelDownloader.downloadVerified(config,
                                            optionalFailureNote: "\(config.label) post-stage disabled")
}

/// `redownload_model`
@discardableResult
public func redownloadModel(_ modelKey: String) throws -> Bool {
    let config = try ModelRegistry.config(forKey: modelKey)
    PathUtil.removeQuietly(config.cachePath)
    return ModelDownloader.downloadVerified(config)
}

/// `redownload_models` — returns results in registry order so callers can print
/// them deterministically (Python relies on dict insertion order here).
public func redownloadModels(_ modelKey: String = "all") throws -> [(key: String, ok: Bool)] {
    let keys: [String] = (modelKey == "all")
        ? ModelRegistry.all.map { $0.key }
        : [modelKey]
    var results: [(key: String, ok: Bool)] = []
    for key in keys {
        results.append((key, try redownloadModel(key)))
    }
    return results
}

// MARK: - Post-stage options

public let postStageOff = "off"
public let postStageGFPGAN = "gfpgan_1.4"
public let postStageRealESRGAN = "real_esrgan_x2"
public let postStageGFPGANRealESRGAN = "gfpgan_1.4_real_esrgan_x2"

public struct PostStageOption {
    public let key: String
    public let label: String
    public let models: [String]
}

/// Declaration order drives the CLI `choices=` list and the combo box.
public let postStageOptionsOrdered: [PostStageOption] = [
    PostStageOption(key: postStageOff, label: "Off", models: []),
    PostStageOption(key: postStageGFPGAN, label: "GFPGAN face restore", models: ["gfpgan_1.4"]),
    PostStageOption(key: postStageRealESRGAN, label: "Real-ESRGAN 2x", models: ["real_esrgan_x2"]),
    PostStageOption(key: postStageGFPGANRealESRGAN,
                    label: "GFPGAN + Real-ESRGAN 2x",
                    models: ["gfpgan_1.4", "real_esrgan_x2"])
]

public let postStageOptions: [String: PostStageOption] = {
    var table: [String: PostStageOption] = [:]
    for option in postStageOptionsOrdered { table[option.key] = option }
    return table
}()

/// `post_stage_model_key`
public func postStageModelKey(_ value: String?) -> String {
    let key = (value ?? postStageOff).trimmingCharacters(in: .whitespacesAndNewlines)
    return postStageOptions[key] != nil ? key : postStageOff
}

/// `post_stage_model_label`
public func postStageModelLabel(_ value: String? = nil) -> String {
    return postStageOptions[postStageModelKey(value)]!.label
}

/// `post_stage_model_keys`
public func postStageModelKeys(_ value: String? = nil) -> [String] {
    return postStageOptions[postStageModelKey(value)]!.models
}

// MARK: - ONNX providers

public struct ONNXProviderOption {
    public let key: String
    public let label: String
    /// nil for "auto"
    public let provider: String?
}

public let onnxProviderOptionsOrdered: [ONNXProviderOption] = [
    ONNXProviderOption(key: "auto", label: "Auto", provider: nil),
    ONNXProviderOption(key: "cpu", label: "CPU", provider: "CPUExecutionProvider"),
    ONNXProviderOption(key: "cuda", label: "CUDA", provider: "CUDAExecutionProvider"),
    ONNXProviderOption(key: "directml", label: "DirectML", provider: "DmlExecutionProvider")
]

public let onnxProviderOptions: [String: ONNXProviderOption] = {
    var table: [String: ONNXProviderOption] = [:]
    for option in onnxProviderOptionsOrdered { table[option.key] = option }
    return table
}()

public let defaultONNXProvider = "auto"

public let onnxAutoProviderOrder = [
    "CUDAExecutionProvider",
    "DmlExecutionProvider",
    "CPUExecutionProvider"
]

/// `onnx_provider_key` — accepts either a short key ("cuda") or a full provider
/// name ("CUDAExecutionProvider").
public func onnxProviderKey(_ value: String?) -> String {
    guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
        return defaultONNXProvider
    }
    let lowered = raw.lowercased()
    if onnxProviderOptions[lowered] != nil {
        return lowered
    }
    for option in onnxProviderOptionsOrdered where option.provider == raw {
        return option.key
    }
    return defaultONNXProvider
}

/// `onnx_provider_label`
public func onnxProviderLabel(_ value: String? = nil) -> String {
    return onnxProviderOptions[onnxProviderKey(value)]!.label
}

public enum ONNXRuntimeInfo {
    /// Set by an adapter (FaceSlimAppleKit wires ONNX Runtime here). Without
    /// one, only the CPU provider is reported — which is what
    /// `available_onnx_providers` guarantees anyway.
    public static var probeAvailableProviders: (() -> [String])?

    /// `available_onnx_providers` — CPU is always present.
    public static func availableProviders() -> [String] {
        var providers = probeAvailableProviders?() ?? []
        if !providers.contains("CPUExecutionProvider") {
            providers.append("CPUExecutionProvider")
        }
        return providers
    }
}

public struct ProviderResolution: Equatable {
    public let preference: String
    public let preferenceLabel: String
    public let available: [String]
    public let providers: [String]
    public let selectedProvider: String?
    public let fallbackReason: String
}

/// Port of `resolve_onnx_providers`.
public func resolveONNXProviders(_ preference: String? = nil,
                                 available: [String]? = nil) -> ProviderResolution {
    let key = onnxProviderKey(preference)
    let availableProviders = available ?? ONNXRuntimeInfo.availableProviders()
    let option = onnxProviderOptions[key]!

    var providers: [String]
    var selected: String?
    var reason: String

    if key == "auto" {
        providers = onnxAutoProviderOrder.filter { availableProviders.contains($0) }
        if providers.isEmpty, let first = availableProviders.first {
            providers = [first]
        }
        selected = providers.first
        reason = selected != nil
            ? "auto selected first available provider"
            : "no ONNX providers available"
    } else {
        let requested = option.provider
        if let requested = requested, availableProviders.contains(requested) {
            providers = [requested]
            if requested != "CPUExecutionProvider" && availableProviders.contains("CPUExecutionProvider") {
                providers.append("CPUExecutionProvider")
            }
            selected = requested
            reason = "override honored"
        } else if availableProviders.contains("CPUExecutionProvider") {
            providers = ["CPUExecutionProvider"]
            selected = "CPUExecutionProvider"
            reason = "\(option.label) unavailable; using CPUExecutionProvider"
        } else {
            providers = Array(availableProviders.prefix(1))
            selected = providers.first
            reason = "\(option.label) unavailable; using \(selected ?? "none")"
        }
    }

    return ProviderResolution(
        preference: key,
        preferenceLabel: option.label,
        available: availableProviders,
        providers: providers,
        selectedProvider: selected,
        fallbackReason: reason)
}

// MARK: - Diagnostics

/// `model_runtime_provider`
public func modelRuntimeProvider(_ config: ModelConfig, providerPreference: String? = nil) -> String {
    if config.kind == "landmark" {
        return "MediaPipe Tasks / TFLite"
    }
    return resolveONNXProviders(providerPreference).selectedProvider ?? "unavailable"
}

public struct ModelInventoryItem {
    public let key: String
    public let label: String
    public let kind: String
    public let filename: String
    public let source: String
    public let sourceURL: String
    public let downloadURL: String
    public let license: String
    public let licenseURL: String
    public let expectedSize: Int
    public let sha256: String
    public let cachePath: String
    public let status: String
    public let verified: Bool
    public let provider: String
}

/// `model_inventory`
public func modelInventory(providerPreference: String? = nil) -> [ModelInventoryItem] {
    return ModelRegistry.all.map { config in
        let validation = validateModelArtifact(atPath: config.cachePath, config: config)
        let status: String
        if validation.ok {
            status = "verified"
        } else if validation.reason == "missing" {
            status = "downloadable"
        } else {
            status = "invalid (\(validation.reason))"
        }
        return ModelInventoryItem(
            key: config.key,
            label: config.label,
            kind: config.kind,
            filename: config.filename,
            source: config.source,
            sourceURL: config.sourceURL,
            downloadURL: config.url,
            license: config.license,
            licenseURL: config.licenseURL,
            expectedSize: config.sizeBytes,
            sha256: config.sha256,
            cachePath: config.cachePath,
            status: status,
            verified: validation.ok,
            provider: modelRuntimeProvider(config, providerPreference: providerPreference))
    }
}

/// `model_inventory_lines`
public func modelInventoryLines(providerPreference: String? = nil) -> [String] {
    return modelInventory(providerPreference: providerPreference).map { item in
        """
        \(item.label) [\(item.key)]
          status: \(item.status) | provider: \(item.provider)
          source: \(item.source) (\(item.sourceURL))
          license: \(item.license) (\(item.licenseURL))
          expected: \(item.expectedSize) bytes | sha256: \(String(item.sha256.prefix(12)))...
          cache: \(item.cachePath)
          download: \(item.downloadURL)
        """
    }
}

/// `model_inventory_text`
public func modelInventoryText(providerPreference: String? = nil) -> String {
    return modelInventoryLines(providerPreference: providerPreference).joined(separator: "\n\n")
}

public struct ONNXBenchmark {
    public let model: String
    public let provider: String?
    public let preference: String
    public let fallbackReason: String
    public let msPerFrame: Double
}

public enum ONNXBenchmarking {
    /// Wired up by the ONNX Runtime adapter. Without one, diagnostics fall back
    /// to the non-benchmark description, matching the Python behaviour when the
    /// benchmark raises.
    public static var run: ((_ modelPath: String, _ preference: String?, _ label: String) -> ONNXBenchmark?)?
}

/// Port of `provider_diagnostics_lines`.
public func providerDiagnosticsLines(providerPreference: String? = nil,
                                     parserModel: String? = nil,
                                     runBenchmark: Bool = false,
                                     ensureParser: Bool = false) -> [String] {
    let preference = onnxProviderKey(providerPreference)
    let parserKey = ModelRegistry.parserModelKey(parserModel)
    let resolution = resolveONNXProviders(preference)

    var lines = [
        "Available ONNX providers: " + (resolution.available.isEmpty
            ? "none"
            : resolution.available.joined(separator: ", ")),
        "Provider preference: \(resolution.preferenceLabel)"
    ]

    let parserLabel = ModelRegistry.parserModelLabel(parserKey)
    var parserReady = ModelRegistry.parserModelReady(parserKey)
    if ensureParser && !parserReady {
        parserReady = ensureParsingModel(parserKey)
    }
    if runBenchmark && parserReady,
       let benchmark = ONNXBenchmarking.run?(ModelRegistry.parserModelPath(parserKey), preference, parserLabel) {
        lines.append(String(format: "Face parsing (%@): %@, %.1f ms/frame, %@",
                            parserLabel,
                            benchmark.provider ?? "none",
                            benchmark.msPerFrame,
                            benchmark.fallbackReason))
    } else {
        lines.append("Face parsing (\(parserLabel)): "
            + (parserReady ? "model ready" : "model not cached")
            + ", would select \(resolution.selectedProvider ?? "none"), \(resolution.fallbackReason)")
    }

    let matteConfig = ModelRegistry.matte
    let mattingReady = validateModelArtifact(atPath: matteConfig.cachePath, config: matteConfig).ok
    if runBenchmark && mattingReady,
       let benchmark = ONNXBenchmarking.run?(matteConfig.cachePath, preference, matteConfig.label) {
        lines.append(String(format: "Matting (%@): %@, %.1f ms/frame, %@",
                            matteConfig.label,
                            benchmark.provider ?? "none",
                            benchmark.msPerFrame,
                            benchmark.fallbackReason))
    } else {
        lines.append("Matting (\(matteConfig.label)): "
            + (mattingReady ? "model ready" : "model not cached")
            + ", would select \(resolution.selectedProvider ?? "none"), \(resolution.fallbackReason)")
    }
    return lines
}

/// `provider_diagnostics_text`
public func providerDiagnosticsText(providerPreference: String? = nil,
                                    parserModel: String? = nil,
                                    runBenchmark: Bool = false,
                                    ensureParser: Bool = false) -> String {
    return providerDiagnosticsLines(providerPreference: providerPreference,
                                    parserModel: parserModel,
                                    runBenchmark: runBenchmark,
                                    ensureParser: ensureParser).joined(separator: "\n")
}
