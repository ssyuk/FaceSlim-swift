import XCTest
@testable import FaceSlimCore

/// Ports the assertions in tests/test_accessibility.py, plus the consistency
/// checks that keep the catalog and the pipeline from drifting apart.
final class UICatalogTests: XCTestCase {

    /// The catalog's defaults must reproduce DEFAULT_PARAMS exactly. If a
    /// slider is added to one and not the other, the UI and the pipeline
    /// disagree about the starting state.
    func testCatalogDefaultsMatchDefaultParams() {
        let catalogDefaults = UICatalog.defaultParams()
        let pipelineDefaults = Params.defaults

        for slider in UICatalog.sliders {
            XCTAssertEqual(catalogDefaults[slider.key], pipelineDefaults[slider.key],
                           "default mismatch for \(slider.key)")
        }
        XCTAssertEqual(Set(catalogDefaults.ints.keys), Set(defaultParamInts.keys),
                       "the catalog and DEFAULT_PARAMS must cover the same keys")
    }

    /// Every slider key must be a real CLI parameter, so a slider always has a
    /// corresponding flag.
    func testEverySliderKeyIsACLIParameter() {
        for slider in UICatalog.sliders {
            XCTAssertTrue(cliParamKeys.contains(slider.key),
                          "\(slider.key) is a slider but not a CLI parameter")
        }
    }

    /// And the reverse: every CLI parameter must be reachable from the UI.
    func testEveryCLIParameterHasASlider() {
        for key in cliParamKeys {
            XCTAssertNotNil(UICatalog.slidersByKey[key],
                            "\(key) is a CLI parameter with no slider")
        }
    }

    func testSliderCountAndGrouping() {
        XCTAssertEqual(UICatalog.sliders.count, 28)
        XCTAssertEqual(UICatalog.sliders(in: .faceReshaping).count, 9)
        XCTAssertEqual(UICatalog.sliders(in: .aiBeauty).count, 15)
        XCTAssertEqual(UICatalog.sliders(in: .quality).count, 4)
    }

    func testSliderKeysAreUnique() {
        let keys = UICatalog.sliders.map { $0.key }
        XCTAssertEqual(Set(keys).count, keys.count, "duplicate slider keys would collide in params")
    }

    /// FxPlug identifies parameters positionally, so the first entries are
    /// pinned. Appending is safe; reordering silently remaps saved projects.
    func testSliderOrderIsStable() {
        XCTAssertEqual(UICatalog.sliders.prefix(9).map { $0.key },
                       ["jaw", "cheeks", "chin", "face_width", "forehead", "nose",
                        "eye_enlarge", "lip_plump", "expression_neutralize"])
        XCTAssertEqual(UICatalog.sliders.last?.key, "matting_refine")
    }

    func testPostStageTileIsTheOnlySliderAbove100() {
        for slider in UICatalog.sliders {
            if slider.key == "post_stage_tile" {
                XCTAssertEqual(slider.maximum, 1024)
                XCTAssertEqual(slider.defaultValue, 512)
            } else {
                XCTAssertEqual(slider.maximum, 100, "\(slider.key) should top out at 100")
            }
            XCTAssertEqual(slider.minimum, 0)
        }
    }

    func testSliderMaximumsAgreeWithTheClampingRules() {
        for slider in UICatalog.sliders {
            XCTAssertEqual(slider.maximum, paramUpperBound(slider.key),
                           "\(slider.key): the slider range and the clamp must agree")
        }
    }

    func testDefaultsAreWithinRange() {
        for slider in UICatalog.sliders {
            XCTAssertGreaterThanOrEqual(slider.defaultValue, slider.minimum, slider.key)
            XCTAssertLessThanOrEqual(slider.defaultValue, slider.maximum, slider.key)
        }
    }

    // ── Accessibility ─────────────────────────────────────────────────────

    /// Port of `test_main_window_controls_have_accessible_metadata`.
    func testEveryControlHasAccessibleMetadata() {
        XCTAssertEqual(Accessibility.auditCatalog(), [])
    }

    func testAccessibleNamesAndDescriptions() {
        let jaw = UICatalog.slidersByKey["jaw"]
        XCTAssertEqual(jaw?.accessibleName, "Jaw Slimming slider")
        XCTAssertEqual(jaw?.accessibleDescription, "Narrows the jawline")
        XCTAssertEqual(jaw?.settingsKey, "s/jaw")
    }

    func testTabOrderCoversEveryControlAndSliderExactlyOnce() {
        let order = UICatalog.tabOrder
        XCTAssertEqual(Set(order).count, order.count, "the tab order must not repeat an entry")

        for slider in UICatalog.sliders {
            XCTAssertTrue(order.contains("slider:\(slider.key)"),
                          "\(slider.key) is missing from the tab order")
        }
        for control in UICatalog.controls {
            XCTAssertTrue(order.contains(control.identifier),
                          "\(control.identifier) is missing from the tab order")
        }
        XCTAssertEqual(order.first, "btn_webcam")
        XCTAssertEqual(order.last, "btn_batch_cancel")
    }

    func testControlIdentifiersAreUnique() {
        let identifiers = UICatalog.controls.map { $0.identifier }
        XCTAssertEqual(Set(identifiers).count, identifiers.count)
    }

    /// Port of `test_contrast_pairs_pass`.
    func testEveryContrastPairMeetsWCAG() {
        let failures = Accessibility.contrastReport()
            .filter { !$0.passes }
            .map { String(format: "%@ ratio=%.2f minimum=%.2f", $0.name, $0.ratio, $0.minimum) }
        XCTAssertEqual(failures, [])
    }

    func testContrastRatioAgainstKnownValues() {
        // Black on white is the maximum possible ratio.
        XCTAssertEqual(Accessibility.contrastRatio(foreground: "#000000", background: "#ffffff"),
                       21.0, accuracy: 0.01)
        // A colour against itself is 1:1.
        XCTAssertEqual(Accessibility.contrastRatio(foreground: "#89b4fa", background: "#89b4fa"),
                       1.0, accuracy: 1e-9)
        // The ratio is symmetric.
        XCTAssertEqual(Accessibility.contrastRatio(foreground: "#1e1e2e", background: "#cdd6f4"),
                       Accessibility.contrastRatio(foreground: "#cdd6f4", background: "#1e1e2e"),
                       accuracy: 1e-9)
    }

    func testHexParsingToleratesAMissingHash() {
        let withHash = Accessibility.hexRGB("#89b4fa")
        let without = Accessibility.hexRGB("89b4fa")
        XCTAssertEqual(withHash.r, without.r, accuracy: 1e-9)
        XCTAssertEqual(withHash.r, 137.0 / 255.0, accuracy: 1e-9)
        XCTAssertEqual(withHash.g, 180.0 / 255.0, accuracy: 1e-9)
        XCTAssertEqual(withHash.b, 250.0 / 255.0, accuracy: 1e-9)
    }

    func testRelativeLuminanceEndpoints() {
        XCTAssertEqual(Accessibility.relativeLuminance("#000000"), 0.0, accuracy: 1e-9)
        XCTAssertEqual(Accessibility.relativeLuminance("#ffffff"), 1.0, accuracy: 1e-9)
    }

    // ── Other UI constants ────────────────────────────────────────────────

    func testFaceCountAndPreviewScales() {
        XCTAssertEqual(UICatalog.minimumFaces, 1)
        XCTAssertEqual(UICatalog.maximumFaces, 5)
        XCTAssertEqual(UICatalog.previewScales, [1.0, 0.75, 0.5])
        XCTAssertEqual(UICatalog.previewScaleLabels.count, UICatalog.previewScales.count)
    }

    func testVideoCompareIndexMapping() {
        XCTAssertEqual(UICatalog.videoCompareModes, [.none, .split, .sideBySide])
        XCTAssertEqual(UICatalog.videoCompareLabels.count, UICatalog.videoCompareModes.count)
        // The saved setting is an index into that list.
        XCTAssertEqual(AppSettings(videoCompareIndex: 0).compareMode, .none)
        XCTAssertEqual(AppSettings(videoCompareIndex: 2).compareMode, .sideBySide)
        XCTAssertEqual(AppSettings(videoCompareIndex: 99).compareMode, .sideBySide,
                       "an out-of-range index must clamp, not trap")
    }
}

/// The QSettings load/save rules.
final class AppSettingsTests: XCTestCase {

    func testDefaultsWhenTheStoreIsEmpty() {
        let settings = AppSettings.load(from: InMemorySettingsStore())
        XCTAssertEqual(settings.maxFaces, 1)
        XCTAssertFalse(settings.watermark)
        XCTAssertFalse(settings.teethHint)
        XCTAssertEqual(settings.videoCompareIndex, 0)
        XCTAssertEqual(settings.parserModel, "bisenet_resnet18")
        XCTAssertEqual(settings.onnxProvider, "auto")
        XCTAssertEqual(settings.params.postStageModel, "off")
        XCTAssertFalse(settings.responsibleUseAcknowledged)
        // Slider defaults come from the catalog.
        XCTAssertEqual(settings.params["bg_protect"], 70)
        XCTAssertEqual(settings.params["jaw"], 0)
    }

    func testRoundTrip() {
        let store = InMemorySettingsStore()
        var settings = AppSettings()
        settings.params["jaw"] = 42
        settings.params["post_stage_tile"] = 768
        settings.params.postStageModel = postStageGFPGAN
        settings.maxFaces = 4
        settings.watermark = true
        settings.teethHint = true
        settings.videoCompareIndex = 2
        settings.parserModel = "bisenet_resnet34"
        settings.onnxProvider = "cpu"
        settings.responsibleUseAcknowledged = true

        settings.save(to: store)
        let loaded = AppSettings.load(from: store)

        XCTAssertEqual(loaded.params["jaw"], 42)
        XCTAssertEqual(loaded.params["post_stage_tile"], 768)
        XCTAssertEqual(loaded.params.postStageModel, postStageGFPGAN)
        XCTAssertEqual(loaded.maxFaces, 4)
        XCTAssertTrue(loaded.watermark)
        XCTAssertTrue(loaded.teethHint)
        XCTAssertEqual(loaded.videoCompareIndex, 2)
        XCTAssertEqual(loaded.parserModel, "bisenet_resnet34")
        XCTAssertEqual(loaded.onnxProvider, "cpu")
        XCTAssertTrue(loaded.responsibleUseAcknowledged)
    }

    /// The keys are verbatim from the Python so a Swift build reads settings a
    /// Python build wrote.
    func testSettingsKeysAreUnchangedFromThePythonSchema() {
        XCTAssertEqual(SettingsKey.organization, "FaceSlim")
        XCTAssertEqual(SettingsKey.application, "FaceSlim")
        XCTAssertEqual(SettingsKey.responsibleUseAcknowledged, "responsible_use_ack_v1")
        XCTAssertEqual(SettingsKey.maxFaces, "max_faces")
        XCTAssertEqual(SettingsKey.watermark, "watermark")
        XCTAssertEqual(SettingsKey.teethHint, "teeth_hint")
        XCTAssertEqual(SettingsKey.videoCompare, "video_compare")
        XCTAssertEqual(SettingsKey.parserModel, "parser_model")
        XCTAssertEqual(SettingsKey.onnxProvider, "onnx_provider")
        XCTAssertEqual(SettingsKey.postStageModel, "post_stage_model")
        XCTAssertEqual(SettingsKey.slider("jaw"), "s/jaw")
    }

    func testStoredValuesAreNormalizedOnLoad() {
        let store = InMemorySettingsStore()
        store.set("nonsense", forKey: SettingsKey.parserModel)
        store.set("nonsense", forKey: SettingsKey.onnxProvider)
        store.set("nonsense", forKey: SettingsKey.postStageModel)

        let loaded = AppSettings.load(from: store)
        XCTAssertEqual(loaded.parserModel, "bisenet_resnet18")
        XCTAssertEqual(loaded.onnxProvider, "auto")
        XCTAssertEqual(loaded.params.postStageModel, "off")
    }
}
