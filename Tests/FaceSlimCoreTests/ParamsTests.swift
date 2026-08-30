import XCTest
@testable import FaceSlimCore

/// Port of the parameter-handling assertions in tests/test_faceslim_pipeline.py
/// (CliAndManifestTests) plus the dict semantics the pipeline depends on.
final class ParamsTests: XCTestCase {

    // ── dict.get(key, 0) semantics ────────────────────────────────────────

    func testUnsetKeyReadsAsZero() {
        var params = Params()
        XCTAssertEqual(params["jaw"], 0)
        XCTAssertEqual(params["not_a_real_slider"], 0)
        params["jaw"] = 42
        XCTAssertEqual(params["jaw"], 42)
    }

    func testValueWithExplicitDefaultMatchesPythonGet() {
        let params = Params()
        // `params.get('smoothing', 50)` on an empty dict yields the fallback.
        XCTAssertEqual(params.value("smoothing", default: 50), 50)
        XCTAssertEqual(Params.defaults.value("smoothing", default: 0), 50)
    }

    func testDefaultsMatchPython() {
        let defaults = Params.defaults
        XCTAssertEqual(defaults["smoothing"], 50)
        XCTAssertEqual(defaults["temporal"], 50)
        XCTAssertEqual(defaults["bg_protect"], 70)
        XCTAssertEqual(defaults["post_stage_strength"], 50)
        XCTAssertEqual(defaults["post_stage_fidelity"], 70)
        XCTAssertEqual(defaults["post_stage_tile"], 512)
        XCTAssertEqual(defaults["jaw"], 0)
        XCTAssertEqual(defaults["matting_refine"], 0)
        XCTAssertEqual(defaults.postStageModel, "off")
        XCTAssertEqual(defaultParamInts.count, 28)
    }

    func testKeyTables() {
        XCTAssertEqual(effectParamKeys.count, 21)
        XCTAssertEqual(effectParamKeys.first, "jaw")
        XCTAssertEqual(effectParamKeys.last, "expression_neutralize")
        XCTAssertEqual(postStageParamKeys,
                       ["post_stage_strength", "post_stage_fidelity", "post_stage_tile"])
        XCTAssertEqual(cliParamKeys.count, 28)
        XCTAssertTrue(cliParamKeys.contains("bg_protect"))
        XCTAssertTrue(cliParamKeys.contains("post_stage_tile"))
        // post_stage_model is a string, so it is not a CLI *param* key.
        XCTAssertFalse(cliParamKeys.contains("post_stage_model"))
    }

    // ── Clamping ──────────────────────────────────────────────────────────

    func testParamOverridesClampToValidRange() {
        let overrides = coerceParamOverrides(["jaw": 200, "cheeks": -5])
        XCTAssertEqual(overrides.ints["jaw"], 100)
        XCTAssertEqual(overrides.ints["cheeks"], 0)
    }

    func testParamOverridesAllowTileUpTo1024() {
        XCTAssertEqual(coerceParamOverrides(["post_stage_tile": 768]).ints["post_stage_tile"], 768)
        XCTAssertEqual(coerceParamOverrides(["post_stage_tile": 5000]).ints["post_stage_tile"], 1024)
        // Every other key still tops out at 100.
        XCTAssertEqual(coerceParamOverrides(["smoothing": 5000]).ints["smoothing"], 100)
    }

    func testCoerceNormalizesDashesAndDropsUnknownKeys() {
        let overrides = coerceParamOverrides(["skin-smooth": 30, "totally_bogus": 12])
        XCTAssertEqual(overrides.ints["skin_smooth"], 30)
        XCTAssertNil(overrides.ints["totally_bogus"])
    }

    func testCoerceHandlesPostStageModelString() {
        let overrides = coerceParamOverrides(["post_stage_model": JSONValue.string("real_esrgan_x2")])
        XCTAssertEqual(overrides.postStageModel, "real_esrgan_x2")
        XCTAssertTrue(overrides.ints.isEmpty)
    }

    func testParseParamOverridesRejectsUnknownKey() {
        XCTAssertThrowsError(try parseParamOverrides(["not_a_param=5"]))
        XCTAssertThrowsError(try parseParamOverrides(["jaw"]))
    }

    func testParseParamOverridesClampsAndNormalizes() throws {
        let overrides = try parseParamOverrides(["jaw=250", "skin-smooth=40"])
        XCTAssertEqual(overrides["jaw"], 100)
        XCTAssertEqual(overrides["skin_smooth"], 40)
    }

    // ── Per-face overrides ────────────────────────────────────────────────

    func testFaceOverrideValidation() throws {
        let overrides = try parseFaceOverrides(
            facePresets: ["2=Beauty"],
            faceParams: ["1:jaw=35", "3:skin-smooth=20"])

        XCTAssertEqual(overrides[0]?["jaw"], 35)
        XCTAssertGreaterThan(overrides[1]?["skin_smooth"] ?? 0, 0)
        XCTAssertEqual(overrides[2]?["skin_smooth"], 20)
    }

    func testFaceOverrideRejectsUnknownParam() {
        XCTAssertThrowsError(try parseFaceOverrides(faceParams: ["1:not-a-param=5"]))
        XCTAssertThrowsError(try parseFaceOverrides(facePresets: ["2=NoSuchPreset"]))
        XCTAssertThrowsError(try parseFaceOverrides(faceParams: ["missing-colon=5"]))
    }

    func testParamsForFaceMergesAndDropsNesting() {
        var params = Params.defaults
        params["jaw"] = 10
        params.faceParams = [1: ["jaw": 55]]

        // Face 0 has no override, so it sees the frame params unchanged.
        XCTAssertEqual(params.forFace(0)["jaw"], 10)

        let face1 = params.forFace(1)
        XCTAssertEqual(face1["jaw"], 55)
        XCTAssertEqual(face1["bg_protect"], 70, "non-overridden keys survive the merge")
        XCTAssertTrue(face1.faceParams.isEmpty, "face_params must not recurse")
    }

    // ── Post-stage predicates ─────────────────────────────────────────────

    func testHasEffectiveProcessing() {
        XCTAssertFalse(hasEffectiveProcessing(Params.defaults),
                       "defaults set only quality knobs, which are not effects")

        var withEffect = Params.defaults
        withEffect["jaw"] = 1
        XCTAssertTrue(hasEffectiveProcessing(withEffect))

        var withPostStage = Params.defaults
        withPostStage.postStageModel = "gfpgan_1.4"
        XCTAssertTrue(hasEffectiveProcessing(withPostStage))
    }

    func testUpscaleFactorAndOutputDimensions() {
        var params = Params.defaults
        XCTAssertEqual(postStageUpscaleFactor(params), 1)

        params.postStageModel = "real_esrgan_x2"
        XCTAssertEqual(postStageUpscaleFactor(params), 2)
        let size = postStageOutputDimensions(width: 320, height: 240, params: params)
        XCTAssertEqual(size.width, 640)
        XCTAssertEqual(size.height, 480)

        params.postStageModel = "gfpgan_1.4"
        XCTAssertEqual(postStageUpscaleFactor(params), 1, "GFPGAN alone does not resize")

        params.postStageModel = "gfpgan_1.4_real_esrgan_x2"
        XCTAssertEqual(postStageUpscaleFactor(params), 2)
    }

    func testParamsFromPresetAndOverrides() throws {
        var overrides = ParamOverrides()
        overrides.ints["jaw"] = 22
        let params = try paramsFromPresetAndOverrides(presetName: "Beauty", overrides: overrides)

        XCTAssertEqual(params["skin_smooth"], 40, "preset applied")
        XCTAssertEqual(params["jaw"], 22, "override wins over preset and defaults")
        XCTAssertEqual(params["bg_protect"], 70, "defaults survive")
    }
}

/// Presets and the undo/redo stack.
final class PresetTests: XCTestCase {

    func testBuiltInPresetOrderAndContents() {
        XCTAssertEqual(builtInPresetsOrdered.map { $0.name },
                       ["Subtle", "Moderate", "Strong", "V-Shape", "Oval",
                        "Slim Nose", "Full Sculpt", "Beauty", "Glamour"])
        XCTAssertEqual(builtInPresets["Glamour"]?["skin_smooth"], 50)
        XCTAssertEqual(builtInPresets["V-Shape"]?["jaw"], 70)
        XCTAssertEqual(builtInPresets["Slim Nose"]?["nose"], 50)
    }

    func testResolvePreset() throws {
        XCTAssertEqual(try resolvePreset("Moderate")["jaw"], 35)
        XCTAssertTrue(try resolvePreset(nil).isEmpty)
        XCTAssertTrue(try resolvePreset("").isEmpty)
        XCTAssertThrowsError(try resolvePreset("Nope")) { error in
            XCTAssertEqual(error as? FaceSlimError, .unknownPreset("Nope"))
        }
    }

    /// Expectations checked against CPython:
    ///   os.path.basename(n).replace('..', '_').strip('. ')
    func testSafeNameBlocksPathEscape() {
        XCTAssertEqual(PresetManager.safeName("../../etc/passwd"), "passwd")
        XCTAssertEqual(PresetManager.safeName("  spaced  "), "spaced")
        XCTAssertEqual(PresetManager.safeName("My Preset"), "My Preset")
        // ".." collapses to "_" before the strip, so these do not become empty.
        XCTAssertEqual(PresetManager.safeName("..."), "_")
        XCTAssertEqual(PresetManager.safeName(".."), "_")
        XCTAssertEqual(PresetManager.safeName("./.."), "_")
        // Only an all-dots/space name that survives the replace becomes empty.
        XCTAssertEqual(PresetManager.safeName(" . "), "")
        XCTAssertEqual(PresetManager.safeName(""), "")
    }

    func testParamHistoryUndoRedo() {
        var history = ParamHistory()
        var a = Params.defaults
        var b = Params.defaults
        b["jaw"] = 10
        var c = Params.defaults
        c["jaw"] = 20

        history.push(a)
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)

        history.push(b)
        history.push(c)
        XCTAssertTrue(history.canUndo)

        XCTAssertEqual(history.undo()?["jaw"], 10)
        XCTAssertEqual(history.undo()?["jaw"], 0)
        XCTAssertNil(history.undo(), "cannot undo past the first entry")
        XCTAssertTrue(history.canRedo)
        XCTAssertEqual(history.redo()?["jaw"], 10)
        XCTAssertEqual(history.redo()?["jaw"], 20)
        XCTAssertNil(history.redo())

        // A push after undoing trims the redo tail.
        _ = history.undo()
        a["jaw"] = 99
        history.push(a)
        XCTAssertFalse(history.canRedo)
    }

    func testParamHistoryFreezeSuppressesPushes() {
        var history = ParamHistory()
        history.push(Params.defaults)
        history.freeze()
        var changed = Params.defaults
        changed["jaw"] = 5
        history.push(changed)
        XCTAssertEqual(history.count, 1)
        history.unfreeze()
        history.push(changed)
        XCTAssertEqual(history.count, 2)
    }

    func testParamHistoryCapsAtFiftyEntries() {
        var history = ParamHistory(maxSize: 50)
        for index in 0..<60 {
            var params = Params.defaults
            params["jaw"] = index
            history.push(params)
        }
        XCTAssertEqual(history.count, 50)
    }
}
