import XCTest
@testable import FaceSlimCore

/// Port of ModelManifestTests from tests/test_faceslim_pipeline.py.
final class ModelManifestTests: XCTestCase {

    func testValidatesExactSizeAndHash() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = PathUtil.join(directory, "model.bin")
        let payload = Data("verified model bytes".utf8)
        try payload.write(to: URL(fileURLWithPath: path))

        let validation = validateModelArtifact(atPath: path,
                                               expectedSize: payload.count,
                                               expectedSHA256: SHA256Digest.hex(payload))

        XCTAssertTrue(validation.ok)
        XCTAssertEqual(validation.reason, "verified")
    }

    func testRejectsHashMismatch() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = PathUtil.join(directory, "model.bin")
        let payload = Data("corrupt".utf8)
        try payload.write(to: URL(fileURLWithPath: path))

        let validation = validateModelArtifact(atPath: path,
                                               expectedSize: payload.count,
                                               expectedSHA256: String(repeating: "0", count: 64))

        XCTAssertFalse(validation.ok)
        XCTAssertTrue(validation.reason.contains("sha256"), validation.reason)
    }

    func testRejectsSizeMismatchBeforeHashing() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let path = PathUtil.join(directory, "model.bin")
        try Data("short".utf8).write(to: URL(fileURLWithPath: path))

        let validation = validateModelArtifact(atPath: path,
                                               expectedSize: 999,
                                               expectedSHA256: String(repeating: "0", count: 64))

        XCTAssertFalse(validation.ok)
        XCTAssertTrue(validation.reason.hasPrefix("size 5 bytes, expected 999"), validation.reason)
    }

    func testReportsMissingArtifact() {
        let validation = validateModelArtifact(atPath: "/nonexistent/model.onnx",
                                               expectedSize: 1,
                                               expectedSHA256: "ab")
        XCTAssertFalse(validation.ok)
        XCTAssertEqual(validation.reason, "missing")
    }

    func testFormatSize() {
        XCTAssertEqual(formatModelSize(3_758_596), "3.6 MB")
        XCTAssertEqual(formatModelSize(53_205_364), "50.7 MB")
    }

    private func makeTemporaryDirectory() throws -> String {
        let path = PathUtil.join(NSTemporaryDirectory(), "faceslim-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }
}

/// Port of ModelInventoryTests.
///
/// Every case here points `Runtime.modelDir` at an empty temporary directory.
/// Without that, the inventory hashes whatever real model artifacts happen to
/// be cached beside the test binary, which turns a millisecond assertion into a
/// 27-second SHA-256 of 53 MB.
final class ModelInventoryTests: XCTestCase {

    private var previousModelDir = ""
    private var temporaryModelDir = ""

    override func setUpWithError() throws {
        previousModelDir = Runtime.modelDir
        temporaryModelDir = PathUtil.join(NSTemporaryDirectory(),
                                          "faceslim-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: temporaryModelDir,
                                                withIntermediateDirectories: true)
        Runtime.modelDir = temporaryModelDir
    }

    override func tearDown() {
        Runtime.modelDir = previousModelDir
        try? FileManager.default.removeItem(atPath: temporaryModelDir)
        super.tearDown()
    }

    func testModelPathsUseConfiguredModelDirectory() {
        XCTAssertEqual(PathUtil.dirname(ModelRegistry.landmarkPath), Runtime.modelDir)
        XCTAssertEqual(PathUtil.dirname(ModelRegistry.parserModelPath("bisenet_resnet34")),
                       Runtime.modelDir)
        XCTAssertEqual(PathUtil.dirname(ModelRegistry.mattePath), Runtime.modelDir)
    }

    func testInventoryIncludesSourceLicenseHashAndProvider() {
        var inventory: [String: ModelInventoryItem] = [:]
        for item in modelInventory(providerPreference: "cpu") {
            inventory[item.key] = item
        }

        XCTAssertNotNil(inventory["face_landmarker"])
        XCTAssertEqual(inventory["face_landmarker"]?.license, "Apache-2.0")
        XCTAssertTrue(inventory["face_landmarker"]?.sourceURL.contains("mediapipe") ?? false)
        XCTAssertEqual(inventory["bisenet_resnet18"]?.license, "MIT")
        XCTAssertEqual(inventory["bisenet_resnet18"]?.provider, "CPUExecutionProvider")
        XCTAssertEqual(inventory["modnet_photographic"]?.sha256.count, 64)
        XCTAssertEqual(inventory["gfpgan_1.4"]?.license, "Apache-2.0")
        XCTAssertEqual(inventory["real_esrgan_x2"]?.license, "BSD-3-Clause")
    }

    func testLandmarkModelReportsMediaPipeProvider() {
        let landmark = modelInventory(providerPreference: "cpu").first { $0.key == "face_landmarker" }
        XCTAssertEqual(landmark?.provider, "MediaPipe Tasks / TFLite")
    }

    func testAllModelConfigsOrderAndCount() {
        let keys = ModelRegistry.all.map { $0.key }
        XCTAssertEqual(keys, [
            "face_landmarker",
            "bisenet_resnet18", "bisenet_resnet34",
            "modnet_photographic",
            "gfpgan_1.4", "real_esrgan_x2"
        ])
    }

    func testConfigLookupThrowsForUnknownKey() {
        XCTAssertThrowsError(try ModelRegistry.config(forKey: "nope")) { error in
            XCTAssertEqual(error as? FaceSlimError, .unknownModel("nope"))
        }
        XCTAssertEqual(try? ModelRegistry.config(forKey: "gfpgan_1.4").label,
                       "GFPGAN 1.4 Face Restoration")
    }

    func testInventoryTextCarriesEveryModel() {
        let text = modelInventoryText(providerPreference: "cpu")
        for config in ModelRegistry.all {
            XCTAssertTrue(text.contains(config.label), "missing \(config.label)")
        }
        XCTAssertTrue(text.contains("CPUExecutionProvider"))
        XCTAssertTrue(text.contains("Apache-2.0"))
    }

    func testParserModelKeyFallsBackToDefault() {
        XCTAssertEqual(ModelRegistry.parserModelKey(nil), "bisenet_resnet18")
        XCTAssertEqual(ModelRegistry.parserModelKey("bogus"), "bisenet_resnet18")
        XCTAssertEqual(ModelRegistry.parserModelKey("bisenet_resnet34"), "bisenet_resnet34")
        XCTAssertEqual(ModelRegistry.parserModelLabel("bisenet_resnet34"), "BiSeNet ResNet34 (quality)")
    }
}

/// Port of RuntimeProviderTests.
final class RuntimeProviderTests: XCTestCase {

    func testProviderOverrideFallsBackToCPUWhenUnavailable() {
        let resolution = resolveONNXProviders("cuda", available: ["CPUExecutionProvider"])

        XCTAssertEqual(resolution.preference, "cuda")
        XCTAssertEqual(resolution.providers, ["CPUExecutionProvider"])
        XCTAssertEqual(resolution.selectedProvider, "CPUExecutionProvider")
        XCTAssertTrue(resolution.fallbackReason.contains("unavailable"), resolution.fallbackReason)
    }

    func testDirectMLOverridePlacesCPUFallbackSecond() {
        let resolution = resolveONNXProviders(
            "directml", available: ["DmlExecutionProvider", "CPUExecutionProvider"])

        XCTAssertEqual(resolution.providers, ["DmlExecutionProvider", "CPUExecutionProvider"])
        XCTAssertEqual(resolution.selectedProvider, "DmlExecutionProvider")
        XCTAssertEqual(resolution.fallbackReason, "override honored")
    }

    func testAutoPrefersCudaThenDirectMLThenCPU() {
        let all = resolveONNXProviders(
            "auto", available: ["CPUExecutionProvider", "DmlExecutionProvider", "CUDAExecutionProvider"])
        XCTAssertEqual(all.selectedProvider, "CUDAExecutionProvider")
        XCTAssertEqual(all.providers,
                       ["CUDAExecutionProvider", "DmlExecutionProvider", "CPUExecutionProvider"])
        XCTAssertEqual(all.fallbackReason, "auto selected first available provider")

        let dml = resolveONNXProviders("auto", available: ["CPUExecutionProvider", "DmlExecutionProvider"])
        XCTAssertEqual(dml.selectedProvider, "DmlExecutionProvider")
    }

    func testAutoWithNoProvidersReportsNone() {
        let resolution = resolveONNXProviders("auto", available: [])
        XCTAssertTrue(resolution.providers.isEmpty)
        XCTAssertNil(resolution.selectedProvider)
        XCTAssertEqual(resolution.fallbackReason, "no ONNX providers available")
    }

    func testProviderKeyAcceptsShortNamesAndFullProviderNames() {
        XCTAssertEqual(onnxProviderKey(nil), "auto")
        XCTAssertEqual(onnxProviderKey(""), "auto")
        XCTAssertEqual(onnxProviderKey("CPU"), "cpu")
        XCTAssertEqual(onnxProviderKey("DmlExecutionProvider"), "directml")
        XCTAssertEqual(onnxProviderKey("nonsense"), "auto")
        XCTAssertEqual(onnxProviderLabel("cuda"), "CUDA")
    }

    func testAvailableProvidersAlwaysIncludeCPU() {
        let previous = ONNXRuntimeInfo.probeAvailableProviders
        defer { ONNXRuntimeInfo.probeAvailableProviders = previous }

        ONNXRuntimeInfo.probeAvailableProviders = { [] }
        XCTAssertEqual(ONNXRuntimeInfo.availableProviders(), ["CPUExecutionProvider"])

        ONNXRuntimeInfo.probeAvailableProviders = { ["CUDAExecutionProvider"] }
        XCTAssertEqual(ONNXRuntimeInfo.availableProviders(),
                       ["CUDAExecutionProvider", "CPUExecutionProvider"])
    }

    func testDiagnosticsListModelsWithoutBenchmark() {
        // Redirect the cache so the diagnostics do not hash real artifacts.
        let previousModelDir = Runtime.modelDir
        let temporary = PathUtil.join(NSTemporaryDirectory(), "faceslim-diag-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: temporary, withIntermediateDirectories: true)
        Runtime.modelDir = temporary
        defer {
            Runtime.modelDir = previousModelDir
            try? FileManager.default.removeItem(atPath: temporary)
        }

        let text = providerDiagnosticsText(providerPreference: "cpu",
                                           parserModel: ModelRegistry.defaultParserModel,
                                           runBenchmark: false,
                                           ensureParser: false)

        XCTAssertTrue(text.contains("Available ONNX providers"), text)
        XCTAssertTrue(text.contains("Provider preference: CPU"), text)
        XCTAssertTrue(text.contains("Face parsing"), text)
        XCTAssertTrue(text.contains("Matting"), text)
    }
}

/// Post-stage option registry, which the CLI `choices=` list depends on.
final class PostStageOptionTests: XCTestCase {

    func testOrderMatchesPythonDeclarationOrder() {
        XCTAssertEqual(postStageOptionsOrdered.map { $0.key },
                       ["off", "gfpgan_1.4", "real_esrgan_x2", "gfpgan_1.4_real_esrgan_x2"])
    }

    func testKeyNormalizationAndLabels() {
        XCTAssertEqual(postStageModelKey(nil), "off")
        XCTAssertEqual(postStageModelKey("bogus"), "off")
        XCTAssertEqual(postStageModelKey(" gfpgan_1.4 "), "gfpgan_1.4")
        XCTAssertEqual(postStageModelLabel("gfpgan_1.4_real_esrgan_x2"), "GFPGAN + Real-ESRGAN 2x")
    }

    func testModelsForEachOption() {
        XCTAssertEqual(postStageModelKeys("off"), [])
        XCTAssertEqual(postStageModelKeys("gfpgan_1.4"), ["gfpgan_1.4"])
        XCTAssertEqual(postStageModelKeys("gfpgan_1.4_real_esrgan_x2"),
                       ["gfpgan_1.4", "real_esrgan_x2"])
    }
}
