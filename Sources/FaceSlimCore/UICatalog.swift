// UICatalog.swift — the declarative form of faceslim/ui.py.
//
// The Python builds its sliders imperatively inside `_build_ui`, so the slider
// set, the tab order, the accessibility metadata, and the QSettings keys are
// scattered across a 1,400-line method. This port turns that into one table.
//
// The catalog is the SINGLE SOURCE OF TRUTH for three consumers:
//   1. the FxPlug 4 plug-in, which registers a parameter per entry
//   2. an optional SwiftUI preview app
//   3. the CLI, whose flags must stay in step with the parameter keys
//
// ORDER IS AN API. FxPlug identifies parameters by a numeric ID, and a project
// saved by a user stores those IDs. Reordering or removing an entry silently
// remaps existing projects, so entries may only be appended.

import Foundation

/// One slider from `_make_slider(layout, key, label, max_v, default, tip)`.
public struct SliderDefinition {
    /// The params-dictionary key, e.g. "jaw".
    public let key: String
    /// The untranslated label; run it through `tr()` for display.
    public let label: String
    public let minimum: Int
    public let maximum: Int
    public let defaultValue: Int
    /// The Qt tooltip, reused as the accessibility description.
    public let tooltip: String
    /// Which group box the slider sits in.
    public let group: SliderGroup

    public init(key: String,
                label: String,
                maximum: Int = 100,
                defaultValue: Int = 0,
                tooltip: String,
                group: SliderGroup) {
        self.key = key
        self.label = label
        self.minimum = 0
        self.maximum = maximum
        self.defaultValue = defaultValue
        self.tooltip = tooltip
        self.group = group
    }

    /// `self._set_accessible(s, f"{label} slider", tip or f"Adjust {label}.")`
    public var accessibleName: String { return "\(label) slider" }
    public var accessibleDescription: String {
        return tooltip.isEmpty ? "Adjust \(label)." : tooltip
    }
    /// `self.settings.value(f"s/{k}", ...)`
    public var settingsKey: String { return "s/\(key)" }
}

/// The group boxes in the Reshape tab.
public enum SliderGroup: String, CaseIterable {
    case faceReshaping = "Face Reshaping"
    case aiBeauty = "AI Beauty"
    case quality = "Quality"
}

public enum UICatalog {

    /// Every slider, in the order `_build_ui` creates them.
    ///
    /// APPEND ONLY — see the note at the top of this file.
    public static let sliders: [SliderDefinition] = [
        // ── Face Reshaping ────────────────────────────────────────────────
        SliderDefinition(key: "jaw", label: "Jaw Slimming",
                         tooltip: "Narrows the jawline", group: .faceReshaping),
        SliderDefinition(key: "cheeks", label: "Cheek Slimming",
                         tooltip: "Reduces cheek fullness", group: .faceReshaping),
        SliderDefinition(key: "chin", label: "Chin Reshape",
                         tooltip: "Lifts and narrows the chin", group: .faceReshaping),
        SliderDefinition(key: "face_width", label: "Overall Width",
                         tooltip: "Reduces overall face width", group: .faceReshaping),
        SliderDefinition(key: "forehead", label: "Forehead Slim",
                         tooltip: "Narrows the forehead", group: .faceReshaping),
        SliderDefinition(key: "nose", label: "Nose Slim",
                         tooltip: "Narrows the nose bridge and tip", group: .faceReshaping),
        SliderDefinition(key: "eye_enlarge", label: "Eye Enlarge",
                         tooltip: "Enlarges eyes outward from iris center", group: .faceReshaping),
        SliderDefinition(key: "lip_plump", label: "Lip Plump",
                         tooltip: "Plumps lips outward from lip center", group: .faceReshaping),
        SliderDefinition(key: "expression_neutralize", label: "Expression Neutralize",
                         tooltip: "Blendshape-guided dampening of frowns and raised or lowered brows",
                         group: .faceReshaping),

        // ── AI Beauty ─────────────────────────────────────────────────────
        SliderDefinition(key: "skin_smooth", label: "Skin Smoothing",
                         tooltip: "Frequency-separation bilateral filter on skin mask",
                         group: .aiBeauty),
        SliderDefinition(key: "skin_tone_even", label: "Skin Tone Even",
                         tooltip: "Reduces redness and blotchiness via LAB color correction",
                         group: .aiBeauty),
        SliderDefinition(key: "teeth_whiten", label: "Teeth Whitening",
                         tooltip: "HSV brightness boost in mouth region", group: .aiBeauty),
        SliderDefinition(key: "eye_sharpen", label: "Eye Sharpen",
                         tooltip: "Unsharp mask on eyes and brows for crisp detail",
                         group: .aiBeauty),
        SliderDefinition(key: "lip_color", label: "Lip Color",
                         tooltip: "Boosts lip saturation and warmth", group: .aiBeauty),
        SliderDefinition(key: "under_eye", label: "Under-Eye Smooth",
                         tooltip: "Dedicated smoothing below the eyes", group: .aiBeauty),
        SliderDefinition(key: "hair_hue", label: "Hair Hue Shift",
                         tooltip: "Subtle hue shift on parsed hair region", group: .aiBeauty),
        SliderDefinition(key: "hair_saturation", label: "Hair Saturation",
                         tooltip: "Boosts parsed hair color intensity", group: .aiBeauty),
        SliderDefinition(key: "hair_density", label: "Hair Density Hint",
                         tooltip: "Darkens parsed hair region for a denser look", group: .aiBeauty),
        SliderDefinition(key: "blush", label: "Blush Overlay",
                         tooltip: "Procedural cheek blush opacity", group: .aiBeauty),
        SliderDefinition(key: "lip_gloss", label: "Lip Gloss",
                         tooltip: "Adds soft lip highlight and warmth", group: .aiBeauty),
        SliderDefinition(key: "eye_shadow", label: "Eye Shadow",
                         tooltip: "Procedural eye shadow opacity", group: .aiBeauty),
        SliderDefinition(key: "post_stage_strength", label: "Post Strength",
                         defaultValue: 50,
                         tooltip: "Blend amount for optional restoration or upscale stage",
                         group: .aiBeauty),
        SliderDefinition(key: "post_stage_fidelity", label: "Identity Fidelity",
                         defaultValue: 70,
                         tooltip: "Higher values preserve more original face detail",
                         group: .aiBeauty),
        SliderDefinition(key: "post_stage_tile", label: "Upscale Tile",
                         maximum: 1024, defaultValue: 512,
                         tooltip: "Real-ESRGAN tile size for large images or video frames",
                         group: .aiBeauty),

        // ── Quality ───────────────────────────────────────────────────────
        SliderDefinition(key: "smoothing", label: "Warp Smoothing",
                         defaultValue: 50,
                         tooltip: "Displacement field smoothness", group: .quality),
        SliderDefinition(key: "temporal", label: "Temporal Stability",
                         defaultValue: 50,
                         tooltip: "Landmark jitter reduction (higher=smoother)", group: .quality),
        SliderDefinition(key: "bg_protect", label: "Background Protection",
                         defaultValue: 70,
                         tooltip: "Prevents warping background - blends face region only",
                         group: .quality),
        SliderDefinition(key: "matting_refine", label: "Matting Refine",
                         tooltip: "MODNet portrait matte edge refinement for ROI warp masks",
                         group: .quality)
    ]

    public static let slidersByKey: [String: SliderDefinition] = {
        var table: [String: SliderDefinition] = [:]
        for slider in sliders { table[slider.key] = slider }
        return table
    }()

    public static func sliders(in group: SliderGroup) -> [SliderDefinition] {
        return sliders.filter { $0.group == group }
    }

    /// Builds the params object the catalog's defaults describe. This must
    /// agree with `DEFAULT_PARAMS`; a test asserts it does.
    public static func defaultParams() -> Params {
        var params = Params()
        for slider in sliders {
            params[slider.key] = slider.defaultValue
        }
        params.postStageModel = postStageOff
        return params
    }

    // MARK: - Non-slider controls

    /// The buttons, checkboxes, combo boxes, and spin boxes that carry
    /// accessibility metadata in `_apply_accessibility_metadata`.
    public struct ControlDefinition {
        public let identifier: String
        public let accessibleName: String
        public let accessibleDescription: String

        public init(_ identifier: String, _ name: String, _ description: String) {
            self.identifier = identifier
            self.accessibleName = name
            self.accessibleDescription = description
        }
    }

    /// Verbatim from `_apply_accessibility_metadata`'s `named` list, in order.
    public static let controls: [ControlDefinition] = [
        ControlDefinition("btn_webcam", "Start webcam", "Start live webcam preview."),
        ControlDefinition("btn_load", "Load media file", "Open an image or video file."),
        ControlDefinition("btn_stop", "Stop preview", "Stop the current webcam or video preview."),
        ControlDefinition("btn_undo", "Undo adjustment", "Undo the last parameter change."),
        ControlDefinition("btn_redo", "Redo adjustment", "Redo the next parameter change."),
        ControlDefinition("btn_cmp", "A/B compare",
                          "Toggle draggable split before and after comparison."),
        ControlDefinition("btn_virtualcam", "Virtual camera",
                          "Stream the processed preview to a virtual camera."),
        ControlDefinition("combo_parser_model", "Parser model",
                          "Choose the BiSeNet face parsing model."),
        ControlDefinition("combo_onnx_provider", "ONNX runtime provider",
                          "Choose automatic, CPU, CUDA, or DirectML ONNX inference."),
        ControlDefinition("btn_provider_bench", "Benchmark ONNX provider",
                          "Run a one-frame ONNX provider benchmark."),
        ControlDefinition("combo_model_redownload", "Model redownload selector",
                          "Choose one model or all models for redownload."),
        ControlDefinition("btn_model_refresh", "Refresh model inventory",
                          "Refresh model verification, source, license, and cache status."),
        ControlDefinition("btn_model_redownload", "Redownload model",
                          "Redownload the selected model artifact and verify its hash."),
        ControlDefinition("combo_post_stage", "Post-stage model",
                          "Choose optional GFPGAN restoration, Real-ESRGAN upscale, both, or off."),
        ControlDefinition("chk_lm", "Show landmarks",
                          "Overlay detected face landmarks on the preview."),
        ControlDefinition("chk_conf", "Show confidence",
                          "Overlay face detection confidence on the preview."),
        ControlDefinition("chk_teeth_hint", "Show teeth mask",
                          "Overlay the whitening target mask in preview only."),
        ControlDefinition("spin_faces", "Maximum faces",
                          "Choose how many faces FaceSlim should process."),
        ControlDefinition("combo_scale", "Preview scale",
                          "Reduce preview resolution for faster playback."),
        ControlDefinition("preset_combo", "Custom preset selector",
                          "Choose a saved custom preset."),
        ControlDefinition("btn_exp_video", "Export video",
                          "Render the current video with active settings."),
        ControlDefinition("btn_exp_cancel", "Cancel export", "Cancel the active video export."),
        ControlDefinition("btn_exp_img", "Save screenshot",
                          "Save the current processed preview as a PNG image."),
        ControlDefinition("btn_exp_gif", "Export before after GIF",
                          "Export a two-frame before and after GIF."),
        ControlDefinition("chk_watermark", "Disclosure watermark",
                          "Add a visible AI modified disclosure badge."),
        ControlDefinition("combo_video_compare", "Video export layout",
                          "Choose normal, split, or side-by-side video export."),
        ControlDefinition("btn_batch", "Select files for batch",
                          "Choose image or video files for batch processing."),
        ControlDefinition("btn_batch_folder", "Process folder",
                          "Process every supported media file in a folder."),
        ControlDefinition("btn_batch_manifest", "Run manifest", "Run a JSON batch manifest."),
        ControlDefinition("btn_batch_cancel", "Cancel batch", "Cancel the active batch run.")
    ]

    /// Port of `_apply_tab_order`. Sliders sit between the transport row and
    /// the model controls, as in the Python.
    public static var tabOrder: [String] {
        var order = ["btn_webcam", "btn_load", "btn_stop", "btn_undo", "btn_redo",
                     "btn_cmp", "btn_virtualcam", "timeline_slider"]
        order.append(contentsOf: sliders.map { "slider:\($0.key)" })
        order.append(contentsOf: [
            "combo_parser_model", "combo_onnx_provider", "btn_provider_bench",
            "combo_model_redownload", "btn_model_refresh", "btn_model_redownload",
            "combo_post_stage",
            "chk_lm", "chk_conf", "chk_teeth_hint",
            "spin_faces", "combo_scale", "preset_combo",
            "btn_exp_video", "btn_exp_cancel", "btn_exp_img", "btn_exp_gif",
            "chk_watermark", "combo_video_compare",
            "btn_batch", "btn_batch_folder", "btn_batch_manifest", "btn_batch_cancel"
        ])
        return order
    }

    // MARK: - Other UI constants

    /// `self.spin_faces.setRange(1, 5)`
    public static let minimumFaces = 1
    public static let maximumFaces = 5

    /// `self.combo_scale.addItems(["100%", "75%", "50%"])` and the matching
    /// `scales = [1.0, 0.75, 0.5]`.
    public static let previewScales: [Double] = [1.0, 0.75, 0.5]
    public static let previewScaleLabels = ["100%", "75%", "50%"]

    /// `self.combo_video_compare.addItems([...])` and
    /// `['none', 'split', 'side_by_side'][index]`.
    public static let videoCompareModes: [CompareMode] = [.none, .split, .sideBySide]
    public static let videoCompareLabels = ["Normal", "Split", "Side-by-side"]

    /// The responsible-use gate text, shown once before first use.
    public static let responsibleUseTitle = "Responsible Use"
    public static let responsibleUseBody =
        "Use FaceSlim only on media you own or have permission to edit. "
        + "Do not misrepresent identity, consent, or material appearance changes. "
        + "Disclose altered media when context, platform rules, or local law requires it."
}

// MARK: - Settings

/// The QSettings schema. Keys are verbatim so a Swift build reads the settings
/// a Python build wrote.
public enum SettingsKey {
    public static let organization = "FaceSlim"
    public static let application = "FaceSlim"

    public static let responsibleUseAcknowledged = "responsible_use_ack_v1"
    public static let maxFaces = "max_faces"
    public static let watermark = "watermark"
    public static let teethHint = "teeth_hint"
    public static let videoCompare = "video_compare"
    public static let parserModel = "parser_model"
    public static let onnxProvider = "onnx_provider"
    public static let postStageModel = "post_stage_model"

    /// `s/<sliderKey>`
    public static func slider(_ key: String) -> String { return "s/\(key)" }
}

/// A minimal key-value store, so the core can persist settings without
/// depending on UserDefaults (which does not exist on Linux).
public protocol SettingsStore: AnyObject {
    func integer(forKey key: String) -> Int?
    func boolean(forKey key: String) -> Bool?
    func string(forKey key: String) -> String?
    func set(_ value: Int, forKey key: String)
    func set(_ value: Bool, forKey key: String)
    func set(_ value: String, forKey key: String)
}

/// An in-memory store — the default, and what tests use.
public final class InMemorySettingsStore: SettingsStore {
    private var integers: [String: Int] = [:]
    private var booleans: [String: Bool] = [:]
    private var strings: [String: String] = [:]

    public init() {}

    public func integer(forKey key: String) -> Int? { return integers[key] }
    public func boolean(forKey key: String) -> Bool? { return booleans[key] }
    public func string(forKey key: String) -> String? { return strings[key] }
    public func set(_ value: Int, forKey key: String) { integers[key] = value }
    public func set(_ value: Bool, forKey key: String) { booleans[key] = value }
    public func set(_ value: String, forKey key: String) { strings[key] = value }
}

/// The application state the Python keeps on `FaceSlimApp` and persists in
/// `closeEvent`. Extracted so both the FxPlug host and a preview app can reuse
/// the load/save rules rather than reimplementing them.
public struct AppSettings {
    public var params: Params
    public var maxFaces: Int
    public var watermark: Bool
    public var teethHint: Bool
    public var videoCompareIndex: Int
    public var parserModel: String
    public var onnxProvider: String
    public var responsibleUseAcknowledged: Bool

    public init(params: Params = UICatalog.defaultParams(),
                maxFaces: Int = 1,
                watermark: Bool = false,
                teethHint: Bool = false,
                videoCompareIndex: Int = 0,
                parserModel: String = ModelRegistry.defaultParserModel,
                onnxProvider: String = defaultONNXProvider,
                responsibleUseAcknowledged: Bool = false) {
        self.params = params
        self.maxFaces = maxFaces
        self.watermark = watermark
        self.teethHint = teethHint
        self.videoCompareIndex = videoCompareIndex
        self.parserModel = parserModel
        self.onnxProvider = onnxProvider
        self.responsibleUseAcknowledged = responsibleUseAcknowledged
    }

    public var compareMode: CompareMode {
        let index = max(0, min(UICatalog.videoCompareModes.count - 1, videoCompareIndex))
        return UICatalog.videoCompareModes[index]
    }

    /// Port of `_load_settings`.
    public static func load(from store: SettingsStore) -> AppSettings {
        var settings = AppSettings()
        for slider in UICatalog.sliders {
            settings.params[slider.key] = store.integer(forKey: SettingsKey.slider(slider.key))
                ?? slider.defaultValue
        }
        settings.maxFaces = store.integer(forKey: SettingsKey.maxFaces) ?? 1
        settings.watermark = store.boolean(forKey: SettingsKey.watermark) ?? false
        settings.teethHint = store.boolean(forKey: SettingsKey.teethHint) ?? false
        settings.videoCompareIndex = store.integer(forKey: SettingsKey.videoCompare) ?? 0
        settings.parserModel = ModelRegistry.parserModelKey(
            store.string(forKey: SettingsKey.parserModel))
        settings.onnxProvider = onnxProviderKey(store.string(forKey: SettingsKey.onnxProvider))
        settings.params.postStageModel = postStageModelKey(
            store.string(forKey: SettingsKey.postStageModel))
        settings.responsibleUseAcknowledged =
            store.boolean(forKey: SettingsKey.responsibleUseAcknowledged) ?? false
        return settings
    }

    /// Port of `_save_settings`.
    public func save(to store: SettingsStore) {
        for slider in UICatalog.sliders {
            store.set(params[slider.key], forKey: SettingsKey.slider(slider.key))
        }
        store.set(maxFaces, forKey: SettingsKey.maxFaces)
        store.set(watermark, forKey: SettingsKey.watermark)
        store.set(teethHint, forKey: SettingsKey.teethHint)
        store.set(videoCompareIndex, forKey: SettingsKey.videoCompare)
        store.set(parserModel, forKey: SettingsKey.parserModel)
        store.set(onnxProvider, forKey: SettingsKey.onnxProvider)
        store.set(params.postStageModel, forKey: SettingsKey.postStageModel)
        store.set(responsibleUseAcknowledged, forKey: SettingsKey.responsibleUseAcknowledged)
    }
}
