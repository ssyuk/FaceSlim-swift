import XCTest
@testable import FaceSlimCore

/// Ports the CLI half of CliAndManifestTests. The CLI is a documented
/// interface, so the flag surface and the printed strings are both pinned.
final class CLIParsingTests: XCTestCase {

    func testParsesInputAsVariadic() throws {
        let arguments = try CLI.parse(["--input", "a.jpg", "b.mp4", "--preset", "Moderate"])
        XCTAssertEqual(arguments.input, ["a.jpg", "b.mp4"])
        XCTAssertEqual(arguments.preset, "Moderate")
    }

    func testShortFlags() throws {
        let arguments = try CLI.parse(["-i", "a.jpg", "-o", "/out", "-p", "Beauty"])
        XCTAssertEqual(arguments.input, ["a.jpg"])
        XCTAssertEqual(arguments.output, "/out")
        XCTAssertEqual(arguments.preset, "Beauty")
    }

    /// Every CLI parameter must have a flag, and each flag must map to the
    /// dest the Python declares.
    func testEveryCLIParameterHasAFlag() {
        let mapped = Set(CLI.parameterFlags.values)
        for key in cliParamKeys {
            XCTAssertTrue(mapped.contains(key), "\(key) has no CLI flag")
        }
        XCTAssertEqual(mapped.count, cliParamKeys.count)
    }

    func testFlagNamesMatchThePythonSpelling() {
        XCTAssertEqual(CLI.parameterFlags["--face-width"], "face_width")
        XCTAssertEqual(CLI.parameterFlags["--eye-enlarge"], "eye_enlarge")
        XCTAssertEqual(CLI.parameterFlags["--bg-protect"], "bg_protect")
        XCTAssertEqual(CLI.parameterFlags["--matting-refine"], "matting_refine")
        // The post-stage sliders use shortened flags.
        XCTAssertEqual(CLI.parameterFlags["--post-strength"], "post_stage_strength")
        XCTAssertEqual(CLI.parameterFlags["--post-fidelity"], "post_stage_fidelity")
        XCTAssertEqual(CLI.parameterFlags["--post-tile"], "post_stage_tile")
    }

    func testParameterFlagsParseIntegers() throws {
        let arguments = try CLI.parse(["--jaw", "50", "--skin-smooth", "35"])
        XCTAssertEqual(arguments.paramOverrides["jaw"], 50)
        XCTAssertEqual(arguments.paramOverrides["skin_smooth"], 35)
    }

    func testChoiceFlagsAreValidated() {
        XCTAssertThrowsError(try CLI.parse(["--video-compare", "diagonal"]))
        XCTAssertThrowsError(try CLI.parse(["--parser-model", "bisenet_resnet99"]))
        XCTAssertThrowsError(try CLI.parse(["--onnx-provider", "metal"]))
        XCTAssertThrowsError(try CLI.parse(["--post-stage", "nope"]))
        XCTAssertThrowsError(try CLI.parse(["--locale", "fr"]))
        XCTAssertThrowsError(try CLI.parse(["--redownload-model", "not_a_model"]))
    }

    func testValidChoices() throws {
        XCTAssertEqual(try CLI.parse(["--video-compare", "side_by_side"]).videoCompare, .sideBySide)
        XCTAssertEqual(try CLI.parse(["--parser-model", "bisenet_resnet34"]).parserModel,
                       "bisenet_resnet34")
        XCTAssertEqual(try CLI.parse(["--onnx-provider", "cpu"]).onnxProvider, "cpu")
        XCTAssertEqual(try CLI.parse(["--post-stage", "gfpgan_1.4"]).postStageModel, "gfpgan_1.4")
        XCTAssertEqual(try CLI.parse(["--locale", "pseudo"]).locale, "pseudo")
        XCTAssertEqual(try CLI.parse(["--redownload-model", "all"]).redownloadModel, "all")
    }

    func testAppendingFlags() throws {
        let arguments = try CLI.parse([
            "--face-preset", "1=Subtle", "--face-preset", "2=Beauty",
            "--face-param", "1:jaw=35"
        ])
        XCTAssertEqual(arguments.facePresets, ["1=Subtle", "2=Beauty"])
        XCTAssertEqual(arguments.faceParams, ["1:jaw=35"])
    }

    func testBooleanFlags() throws {
        let arguments = try CLI.parse(["--watermark", "--strip-metadata", "--list-presets"])
        XCTAssertTrue(arguments.watermark)
        XCTAssertTrue(arguments.stripMetadata)
        XCTAssertTrue(arguments.listPresets)
    }

    func testDefaults() throws {
        let arguments = try CLI.parse([])
        XCTAssertEqual(arguments.videoCompare, .none)
        XCTAssertEqual(arguments.parserModel, "bisenet_resnet18")
        XCTAssertNil(arguments.onnxProvider, "unset means 'use the saved setting'")
        XCTAssertFalse(arguments.watermark)
        XCTAssertTrue(arguments.paramOverrides.isEmpty,
                      "no flag means leave the preset or default alone")
    }

    func testUnknownArgumentIsRejected() {
        XCTAssertThrowsError(try CLI.parse(["--not-a-flag"])) { error in
            XCTAssertTrue("\(error)".contains("unrecognized"), "\(error)")
        }
    }

    func testMissingValueIsRejected() {
        XCTAssertThrowsError(try CLI.parse(["--jaw"]))
        XCTAssertThrowsError(try CLI.parse(["--output"]))
    }

    func testNonIntegerParameterValueIsRejected() {
        XCTAssertThrowsError(try CLI.parse(["--jaw", "lots"]))
    }
}

/// The informational commands, whose output scripts depend on.
final class CLIOutputTests: XCTestCase {

    override func tearDown() {
        I18n.setLocale("en")
        super.tearDown()
    }

    /// Port of `test_list_presets_cli_exits_without_model_download`.
    func testListPresetsOutput() {
        let text = CLI.listPresetsText()
        XCTAssertTrue(text.contains("FaceSlim v\(Runtime.version)"))
        XCTAssertTrue(text.contains("Available Presets"))
        XCTAssertTrue(text.contains("Built-in:"))
        XCTAssertTrue(text.contains("Glamour"))
    }

    /// Preset values print in declaration order, not sorted — Python iterates
    /// the dict, and sorting would silently change the documented output.
    func testPresetValuesPrintInDeclarationOrder() {
        let text = CLI.listPresetsText()
        let subtle = text.split(separator: "\n").first { $0.contains("Subtle") }
        XCTAssertEqual(subtle?.trimmingCharacters(in: .whitespaces),
                       "Subtle          jaw=15, cheeks=10, chin=5, face_width=10")
    }

    func testZeroValuedPresetKeysAreOmitted() {
        let text = CLI.listPresetsText()
        let slimNose = text.split(separator: "\n").first { $0.contains("Slim Nose") }
        XCTAssertEqual(slimNose?.trimmingCharacters(in: .whitespaces),
                       "Slim Nose       nose=50",
                       "keys at 0 are filtered out")
    }

    /// Port of `test_list_presets_cli_supports_pseudo_locale`.
    func testPseudoLocaleReachesTheListing() {
        I18n.setLocale("pseudo")
        let text = CLI.listPresetsText()
        XCTAssertTrue(text.contains("[!! FaceSlim !!]"), text)
        XCTAssertTrue(text.contains("[!! Available Presets !!]"), text)
        XCTAssertTrue(text.contains("[!! Built-in !!]"), text)
    }

    /// Port of `test_list_models_cli_exits_without_landmark_startup`.
    func testListModelsOutput() {
        let previousModelDir = Runtime.modelDir
        let temporary = PathUtil.join(NSTemporaryDirectory(), "faceslim-cli-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: temporary, withIntermediateDirectories: true)
        Runtime.modelDir = temporary
        defer {
            Runtime.modelDir = previousModelDir
            try? FileManager.default.removeItem(atPath: temporary)
        }

        let text = CLI.listModelsText(providerPreference: "cpu")
        XCTAssertTrue(text.contains("Model Inventory"))
        XCTAssertTrue(text.contains("Apache-2.0"))
        XCTAssertTrue(text.contains("CPUExecutionProvider"))
        XCTAssertTrue(text.contains("BSD-3-Clause"), "Real-ESRGAN's licence must appear")
        XCTAssertTrue(text.contains("MIT"), "BiSeNet's licence must appear")
    }

    func testUsageMentionsEveryChoiceList() {
        let usage = CLI.usage
        XCTAssertTrue(usage.contains("{none,split,side_by_side}"))
        XCTAssertTrue(usage.contains("{bisenet_resnet18,bisenet_resnet34}"))
        XCTAssertTrue(usage.contains("{auto,cpu,cuda,directml}"))
        XCTAssertTrue(usage.contains("{en,pseudo,qps}"))
    }

    func testPaddingMatchesPythonsFormatSpec() {
        // `f"{name:15s}"`
        XCTAssertEqual(CLI.padded("Subtle", to: 15), "Subtle         ")
        XCTAssertEqual(CLI.padded("A very long preset name", to: 15),
                       "A very long preset name", "longer names are not truncated")
    }

    func testNonZeroParamsDescriptionSkipsZeros() {
        var params = Params()
        params["jaw"] = 30
        params["cheeks"] = 0
        let description = CLI.nonZeroParamsDescription(params)
        XCTAssertTrue(description.contains("\"jaw\": 30"))
        XCTAssertFalse(description.contains("cheeks"))
        XCTAssertFalse(description.contains("post_stage_model"),
                       "an off post-stage is omitted")

        params.postStageModel = postStageGFPGAN
        XCTAssertTrue(CLI.nonZeroParamsDescription(params)
            .contains("\"post_stage_model\": \"gfpgan_1.4\""))
    }
}

/// End-to-end `CLI.main` behaviour.
final class CLIMainTests: XCTestCase {

    private var fixture: PlatformFixture!
    private var temporaryDirectory = ""
    private var previousModelDir = ""

    override func setUpWithError() throws {
        fixture = PlatformFixture()
        temporaryDirectory = PathUtil.join(NSTemporaryDirectory(),
                                           "faceslim-main-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: temporaryDirectory,
                                                withIntermediateDirectories: true)
        previousModelDir = Runtime.modelDir
        Runtime.modelDir = temporaryDirectory
    }

    override func tearDown() {
        Runtime.modelDir = previousModelDir
        fixture.restore()
        I18n.setLocale("en")
        try? FileManager.default.removeItem(atPath: temporaryDirectory)
        super.tearDown()
    }

    private func run(_ arguments: [String]) -> (code: Int, output: String) {
        var lines: [String] = []
        let code = CLI.main(arguments) { lines.append($0) }
        return (code, lines.joined(separator: "\n"))
    }

    func testNoArgumentsPrintsUsageAndSucceeds() {
        let result = run([])
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.output.contains("usage: FaceSlim"))
    }

    func testListPresetsExitsZeroWithoutTouchingModels() {
        let result = run(["--list-presets"])
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.output.contains("Glamour"))
        // No model was downloaded into the redirected cache.
        XCTAssertTrue(PathUtil.listDirectory(temporaryDirectory).isEmpty)
    }

    func testListModelsExitsZeroWithoutTouchingModels() {
        let result = run(["--list-models", "--onnx-provider", "cpu"])
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.output.contains("Model Inventory"))
        XCTAssertTrue(PathUtil.listDirectory(temporaryDirectory).isEmpty)
    }

    func testInvalidArgumentExitsTwo() {
        let result = run(["--bogus"])
        XCTAssertEqual(result.code, 2)
        XCTAssertTrue(result.output.contains("unrecognized"))
    }

    func testLocaleFlagAppliesBeforeListing() {
        let result = run(["--locale", "pseudo", "--list-presets"])
        XCTAssertEqual(result.code, 0)
        XCTAssertTrue(result.output.contains("[!! FaceSlim !!]"))
    }
}
