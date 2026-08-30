// Params.swift — 1:1 port of the parameter model in faceslim/pipeline.py
// (DEFAULT_PARAMS, EFFECT_PARAM_KEYS, CLI_PARAM_KEYS, the override coercion
// helpers, and the post-stage predicates).
//
// The Python `params` object is a single dict holding three different value
// kinds: ~25 integer sliders, the string `post_stage_model`, and an optional
// nested `face_params` map. `Params` keeps those three as separate storage but
// preserves the semantics the pipeline relies on — above all
// `params.get(key, 0)`, which yields 0 for any key that was never set.

import Foundation

public struct Params: Equatable {

    /// Integer slider values, keyed exactly as in Python.
    public private(set) var ints: [String: Int]

    /// `params['post_stage_model']`
    public var postStageModel: String

    /// `params['face_params']` — zero-based face index -> slider overrides.
    /// Absent in Python until a per-face override exists; an empty dictionary
    /// here means the same thing.
    public var faceParams: [Int: [String: Int]]

    public init(ints: [String: Int] = [:],
                postStageModel: String = postStageOff,
                faceParams: [Int: [String: Int]] = [:]) {
        self.ints = ints
        self.postStageModel = postStageModelKey(postStageModel)
        self.faceParams = faceParams
    }

    /// `params.get(key, 0)` — the pipeline reads every slider this way, so an
    /// unset key must read as 0 rather than trapping.
    public subscript(_ key: String) -> Int {
        get { return ints[key] ?? 0 }
        set { ints[key] = newValue }
    }

    /// `params.get(key, fallback)`
    public func value(_ key: String, default fallback: Int) -> Int {
        return ints[key] ?? fallback
    }

    public func has(_ key: String) -> Bool {
        return ints[key] != nil
    }

    /// `params.update(other)` for the integer keys.
    public mutating func update(_ other: [String: Int]) {
        for (key, value) in other {
            ints[key] = value
        }
    }

    public mutating func update(_ other: Params) {
        update(other.ints)
        postStageModel = other.postStageModel
        if !other.faceParams.isEmpty {
            faceParams = other.faceParams
        }
    }

    /// `DEFAULT_PARAMS.copy()`
    public static var defaults: Params {
        return Params(ints: defaultParamInts, postStageModel: postStageOff)
    }

    /// Merge of a face's override on top of the frame params, mirroring
    /// `FaceWarpEngine._params_for_face`: the override wins, and `face_params`
    /// is dropped from the result so nested lookups cannot recurse.
    public func forFace(_ index: Int) -> Params {
        guard let override = faceParams[index], !override.isEmpty else {
            return self
        }
        var merged = self
        merged.update(override)
        merged.faceParams = [:]
        return merged
    }
}

// MARK: - Key tables

/// `DEFAULT_PARAMS` minus `post_stage_model`, which lives in its own field.
public let defaultParamInts: [String: Int] = [
    "jaw": 0, "cheeks": 0, "chin": 0, "face_width": 0,
    "forehead": 0, "nose": 0, "eye_enlarge": 0, "lip_plump": 0,
    "smoothing": 50, "temporal": 50, "bg_protect": 70,
    "skin_smooth": 0, "teeth_whiten": 0, "eye_sharpen": 0,
    "skin_tone_even": 0, "lip_color": 0, "under_eye": 0,
    "hair_hue": 0, "hair_saturation": 0, "hair_density": 0,
    "blush": 0, "lip_gloss": 0, "eye_shadow": 0,
    "expression_neutralize": 0,
    "matting_refine": 0,
    "post_stage_strength": 50,
    "post_stage_fidelity": 70,
    "post_stage_tile": 512
]

/// `EFFECT_PARAM_KEYS` — order preserved from the Python tuple.
public let effectParamKeys: [String] = [
    "jaw", "cheeks", "chin", "face_width", "forehead", "nose", "eye_enlarge",
    "lip_plump", "skin_smooth", "teeth_whiten", "eye_sharpen",
    "skin_tone_even", "lip_color", "under_eye", "hair_hue",
    "hair_saturation", "hair_density", "blush", "lip_gloss", "eye_shadow",
    "expression_neutralize"
]

/// `POST_STAGE_PARAM_KEYS`
public let postStageParamKeys: [String] = [
    "post_stage_strength", "post_stage_fidelity", "post_stage_tile"
]

/// `CLI_PARAM_KEYS = EFFECT_PARAM_KEYS + ('smoothing', 'temporal', 'bg_protect', 'matting_refine') + POST_STAGE_PARAM_KEYS`
public let cliParamKeys: [String] =
    effectParamKeys + ["smoothing", "temporal", "bg_protect", "matting_refine"] + postStageParamKeys

/// The only parameter whose ceiling is not 100.
public let postStageTileKey = "post_stage_tile"
public let postStageTileMaximum = 1024

/// Upper bound applied by `coerce_param_overrides` / `parse_param_overrides`.
public func paramUpperBound(_ key: String) -> Int {
    return key == postStageTileKey ? postStageTileMaximum : 100
}

// MARK: - Post-stage predicates

/// `post_stage_enabled`
public func postStageEnabled(_ params: Params) -> Bool {
    return postStageModelKey(params.postStageModel) != postStageOff
}

/// `post_stage_upscale_factor`
public func postStageUpscaleFactor(_ params: Params) -> Int {
    return postStageModelKeys(params.postStageModel).contains("real_esrgan_x2") ? 2 : 1
}

/// `has_effective_processing`
public func hasEffectiveProcessing(_ params: Params) -> Bool {
    for key in effectParamKeys where abs(params[key]) > 0 {
        return true
    }
    return postStageEnabled(params)
}

/// `post_stage_output_dimensions`
public func postStageOutputDimensions(width: Int, height: Int, params: Params) -> (width: Int, height: Int) {
    let factor = postStageUpscaleFactor(params)
    return (width * factor, height * factor)
}

// MARK: - Override coercion

/// `coerce_param_overrides` — normalizes "-" to "_", clamps into range, and
/// silently drops keys that are not CLI parameters. `post_stage_model` is
/// handled separately because it is a string.
public struct ParamOverrides: Equatable {
    public var ints: [String: Int] = [:]
    public var postStageModel: String?

    public init(ints: [String: Int] = [:], postStageModel: String? = nil) {
        self.ints = ints
        self.postStageModel = postStageModel
    }

    public var isEmpty: Bool { return ints.isEmpty && postStageModel == nil }
}

public func normalizeParamKey(_ key: String) -> String {
    return key.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: "_")
}

/// Port of `coerce_param_overrides`. Unknown keys are dropped, not rejected —
/// this is the manifest path, which must tolerate extra fields.
public func coerceParamOverrides(_ values: [String: JSONValue]) -> ParamOverrides {
    var overrides = ParamOverrides()
    for (rawKey, rawValue) in values {
        let key = normalizeParamKey(rawKey)
        if cliParamKeys.contains(key) {
            guard let intValue = rawValue.intValue else { continue }
            overrides.ints[key] = max(0, min(intValue, paramUpperBound(key)))
        } else if key == "post_stage_model" {
            overrides.postStageModel = postStageModelKey(rawValue.stringValue)
        }
    }
    return overrides
}

public func coerceParamOverrides(_ values: [String: Int]) -> ParamOverrides {
    var mapped: [String: JSONValue] = [:]
    for (key, value) in values { mapped[key] = .int(value) }
    return coerceParamOverrides(mapped)
}

/// Port of `parse_param_overrides` — the strict CLI form. Unlike the manifest
/// path this *raises* on an unknown key.
public func parseParamOverrides(_ raw: [String]) throws -> [String: Int] {
    var overrides: [String: Int] = [:]
    for item in raw {
        guard let separator = item.firstIndex(of: "=") else {
            throw FaceSlimError.invalidArgument("Expected key=value, got \(item)")
        }
        let key = normalizeParamKey(String(item[..<separator]))
        let valueText = String(item[item.index(after: separator)...])
        guard cliParamKeys.contains(key) else {
            throw FaceSlimError.invalidArgument("Unknown parameter: \(key)")
        }
        guard let value = Int(valueText.trimmingCharacters(in: .whitespaces)) else {
            throw FaceSlimError.invalidArgument("Expected key=value, got \(item)")
        }
        overrides[key] = max(0, min(value, paramUpperBound(key)))
    }
    return overrides
}

/// Port of `parse_face_overrides`.
///
/// `--face-preset 2=Beauty` applies a preset to face index 1 (the CLI is
/// 1-based, the dictionary is 0-based). `--face-param 1:jaw=35` overrides one
/// slider. Note that, matching Python, the `face_param` path does NOT clamp —
/// only `parse_param_overrides` and `coerce_param_overrides` do.
public func parseFaceOverrides(facePresets: [String] = [],
                               faceParams: [String] = []) throws -> [Int: [String: Int]] {
    var overrides: [Int: [String: Int]] = [:]

    for item in facePresets {
        guard let separator = item.firstIndex(of: "=") else {
            throw FaceSlimError.invalidArgument("Expected FACE=PRESET, got \(item)")
        }
        let faceText = String(item[..<separator]).trimmingCharacters(in: .whitespaces)
        let presetName = String(item[item.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
        guard let faceNumber = Int(faceText) else {
            throw FaceSlimError.invalidArgument("Expected FACE=PRESET, got \(item)")
        }
        let index = max(0, faceNumber - 1)
        let preset = try resolvePreset(presetName)
        overrides[index, default: [:]].merge(preset) { _, new in new }
    }

    for item in faceParams {
        guard let colon = item.firstIndex(of: ":"), item.contains("=") else {
            throw FaceSlimError.invalidArgument("Expected FACE:key=value, got \(item)")
        }
        let faceText = String(item[..<colon]).trimmingCharacters(in: .whitespaces)
        let rest = String(item[item.index(after: colon)...])
        guard let equals = rest.firstIndex(of: "=") else {
            throw FaceSlimError.invalidArgument("Expected FACE:key=value, got \(item)")
        }
        let key = normalizeParamKey(String(rest[..<equals]))
        let valueText = String(rest[rest.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
        guard cliParamKeys.contains(key) else {
            throw FaceSlimError.invalidArgument("Unknown parameter: \(key)")
        }
        guard let faceNumber = Int(faceText), let value = Int(valueText) else {
            throw FaceSlimError.invalidArgument("Expected FACE:key=value, got \(item)")
        }
        overrides[max(0, faceNumber - 1), default: [:]][key] = value
    }

    return overrides
}

/// Port of `params_from_preset_and_overrides`.
public func paramsFromPresetAndOverrides(presetName: String? = nil,
                                         overrides: ParamOverrides = ParamOverrides()) throws -> Params {
    var params = Params.defaults
    if let presetName = presetName, !presetName.isEmpty {
        params.update(try resolvePreset(presetName))
    }
    params.update(overrides.ints)
    if let postStage = overrides.postStageModel {
        params.postStageModel = postStageModelKey(postStage)
    }
    return params
}
