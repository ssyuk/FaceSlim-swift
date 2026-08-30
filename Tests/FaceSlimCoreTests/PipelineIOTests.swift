import XCTest
@testable import FaceSlimCore

/// Ports ProvenanceMetadataTests. The Python asserts on real PNG/JPEG bytes;
/// here the codec is faked, so the assertions target what FaceSlim itself
/// produces — the XMP packet, the EXIF tag values, and the PNG text chunks —
/// while the JPEG APP1 surgery is checked on real bytes because that code is
/// FaceSlim's, not the codec's.
final class ProvenanceTests: XCTestCase {

    private var fixture: PlatformFixture!
    private var temporaryDirectory = ""

    override func setUpWithError() throws {
        fixture = PlatformFixture()
        temporaryDirectory = PathUtil.join(NSTemporaryDirectory(),
                                           "faceslim-prov-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: temporaryDirectory,
                                                withIntermediateDirectories: true)
    }

    override func tearDown() {
        fixture.restore()
        try? FileManager.default.removeItem(atPath: temporaryDirectory)
        super.tearDown()
    }

    func testXMPCarriesIPTCTypeAndWatermarkFlag() {
        let xmp = Provenance.buildXMP(sourcePath: nil, preserveMetadata: false, watermark: true)
        let text = String(decoding: xmp, as: UTF8.self)

        XCTAssertTrue(text.contains(Runtime.iptcDigitalSourceType))
        XCTAssertTrue(text.contains("faceslim:DisclosureWatermark=\"true\""))
        XCTAssertTrue(text.contains("faceslim:SourceMetadataPreserved=\"false\""))
        XCTAssertTrue(text.contains("faceslim:Version=\"\(Runtime.version)\""))
        XCTAssertTrue(text.hasPrefix("<?xpacket begin="))
        XCTAssertTrue(text.hasSuffix("<?xpacket end=\"w\"?>"))
    }

    func testProvenanceDescriptionWording() {
        let context = ProvenanceContext(sourcePath: "/in/photo.jpg",
                                        preserveMetadata: true,
                                        watermark: false,
                                        editedAt: "2026-01-01T00:00:00Z")
        let description = context.fullDescription
        XCTAssertTrue(description.hasPrefix("AI modified by FaceSlim"))
        XCTAssertTrue(description.contains("Tool: FaceSlim v\(Runtime.version)"))
        XCTAssertTrue(description.contains("visual watermark: no"))
        XCTAssertTrue(description.contains("source metadata preserved: yes"))
        XCTAssertEqual(context.sourceFile, "photo.jpg")
    }

    func testXMLEscaping() {
        XCTAssertEqual(Provenance.xmlEscape("a & b < c > d"), "a &amp; b &lt; c &gt; d")
        XCTAssertEqual(Provenance.xmlEscape("say \"hi\"", escapeQuotes: true), "say &quot;hi&quot;")
    }

    func testXMPEscapesAFilenameWithMarkup() {
        let xmp = Provenance.buildXMP(sourcePath: "/in/a&b<c>.jpg")
        let text = String(decoding: xmp, as: UTF8.self)
        XCTAssertTrue(text.contains("a&amp;b&lt;c&gt;.jpg"))
        XCTAssertFalse(text.contains("a&b<c>.jpg"))
    }

    func testPNGExportCarriesTextChunks() throws {
        let output = PathUtil.join(temporaryDirectory, "out.png")
        let image = Image(width: 12, height: 12, fill: 180)

        let written = try Provenance.saveRGBImage(outputPath: output,
                                                  image: image,
                                                  sourcePath: nil,
                                                  preserveMetadata: false,
                                                  watermark: true)
        XCTAssertEqual(written, output)

        let stored = try XCTUnwrap(fixture.codec.written[output])
        XCTAssertEqual(stored.metadata.pngText["IPTC:DigitalSourceType"],
                       Runtime.iptcDigitalSourceType)
        XCTAssertEqual(stored.metadata.pngText["FaceSlim:SourceMetadataPreserved"], "false")
        XCTAssertEqual(stored.metadata.pngText["FaceSlim:DisclosureWatermark"], "true")
        XCTAssertNotNil(stored.metadata.pngText["XML:com.adobe.xmp"])
        XCTAssertTrue(stored.metadata.pngText["Software"]?.hasPrefix("FaceSlim v") ?? false)
        // PNG must not get EXIF.
        XCTAssertTrue(stored.metadata.exif.isEmpty)
    }

    func testJPEGExportCarriesEXIF() throws {
        let output = PathUtil.join(temporaryDirectory, "out.jpg")
        _ = try Provenance.saveRGBImage(outputPath: output,
                                        image: Image(width: 12, height: 12, fill: 90),
                                        sourcePath: nil,
                                        preserveMetadata: true,
                                        watermark: false)

        let stored = try XCTUnwrap(fixture.codec.written[output])
        XCTAssertTrue(stored.metadata.exif[Provenance.exifSoftware]?.contains("FaceSlim") ?? false)
        XCTAssertTrue(stored.metadata.exif[Provenance.exifImageDescription]?
            .contains("AI modified by FaceSlim") ?? false)
        XCTAssertNotNil(stored.metadata.exif[Provenance.exifUserComment])
        // JPEG must not get PNG text chunks.
        XCTAssertTrue(stored.metadata.pngText.isEmpty)
    }

    func testMissingExtensionBecomesPNG() throws {
        let output = PathUtil.join(temporaryDirectory, "noext")
        let written = try Provenance.saveRGBImage(outputPath: output,
                                                  image: Image(width: 4, height: 4, fill: 1))
        XCTAssertEqual(written, output + ".png")
        XCTAssertNotNil(fixture.codec.written[output + ".png"])
    }

    func testSourceMetadataIsPreservedWhenRequested() throws {
        let source = PathUtil.join(temporaryDirectory, "source.png")
        FileManager.default.createFile(atPath: source, contents: Data("src".utf8))
        fixture.codec.metadataByPath[source] = ImageMetadata(
            iccProfile: Data([1, 2, 3]),
            exif: [271: "CameraMaker"],
            pngText: ["Author": "Someone"])

        let output = PathUtil.join(temporaryDirectory, "kept.png")
        _ = try Provenance.saveRGBImage(outputPath: output,
                                        image: Image(width: 4, height: 4, fill: 1),
                                        sourcePath: source,
                                        preserveMetadata: true)

        let stored = try XCTUnwrap(fixture.codec.written[output])
        XCTAssertEqual(stored.metadata.iccProfile, Data([1, 2, 3]))
        XCTAssertEqual(stored.metadata.pngText["Author"], "Someone")
        // Provenance still wins on its own keys.
        XCTAssertEqual(stored.metadata.pngText["FaceSlim:DisclosureWatermark"], "false")
    }

    func testSourceMetadataIsDroppedWhenNotPreserving() throws {
        let source = PathUtil.join(temporaryDirectory, "source2.png")
        FileManager.default.createFile(atPath: source, contents: Data("src".utf8))
        fixture.codec.metadataByPath[source] = ImageMetadata(iccProfile: Data([9]),
                                                             pngText: ["Author": "Someone"])
        let output = PathUtil.join(temporaryDirectory, "stripped.png")
        _ = try Provenance.saveRGBImage(outputPath: output,
                                        image: Image(width: 4, height: 4, fill: 1),
                                        sourcePath: source,
                                        preserveMetadata: false)

        let stored = try XCTUnwrap(fixture.codec.written[output])
        XCTAssertNil(stored.metadata.iccProfile)
        XCTAssertNil(stored.metadata.pngText["Author"])
    }

    func testSaveWithoutCodecThrows() {
        Platform.imageCodec = nil
        XCTAssertThrowsError(try Provenance.saveRGBImage(
            outputPath: PathUtil.join(temporaryDirectory, "x.png"),
            image: Image(width: 2, height: 2, fill: 1)))
    }

    // ── JPEG APP1 surgery, on real bytes ─────────────────────────────────

    /// A minimal JPEG skeleton: SOI, one APP0, then SOS.
    private func syntheticJPEG(withXMP xmp: Data?) -> Data {
        var bytes: [UInt8] = [0xFF, 0xD8]
        // APP0/JFIF
        let app0Payload: [UInt8] = Array("JFIF\u{0}".utf8) + [1, 1, 0, 0, 1, 0, 1, 0, 0]
        let app0Length = app0Payload.count + 2
        bytes += [0xFF, 0xE0, UInt8(app0Length >> 8), UInt8(app0Length & 0xFF)] + app0Payload
        if let xmp = xmp {
            var payload = [UInt8](Provenance.jpegXMPHeader)
            payload += [UInt8](xmp)
            let length = payload.count + 2
            bytes += [0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + payload
        }
        // SOS then some entropy-coded bytes and EOI.
        bytes += [0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00]
        bytes += [0x12, 0x34, 0x56, 0xFF, 0xD9]
        return Data(bytes)
    }

    func testJPEGXMPIsInsertedRightAfterSOI() throws {
        let original = syntheticJPEG(withXMP: nil)
        let xmp = Provenance.buildXMP(watermark: true)
        let rewritten = try XCTUnwrap(Provenance.jpegInsertingXMP(original, xmp: xmp))

        let bytes = [UInt8](rewritten)
        XCTAssertEqual(bytes[0], 0xFF)
        XCTAssertEqual(bytes[1], 0xD8)
        XCTAssertEqual(bytes[2], 0xFF)
        XCTAssertEqual(bytes[3], 0xE1, "the XMP APP1 must come first")

        XCTAssertTrue(rewritten.range(of: Provenance.jpegXMPHeader) != nil)
        XCTAssertTrue(rewritten.range(of: Data(Runtime.iptcDigitalSourceType.utf8)) != nil)
        // The original APP0 and scan data survive.
        XCTAssertTrue(rewritten.range(of: Data("JFIF".utf8)) != nil)
        XCTAssertTrue(rewritten.range(of: Data([0x12, 0x34, 0x56])) != nil)
    }

    func testExistingXMPIsReplacedNotDuplicated() throws {
        let stale = Data("<x:xmpmeta>STALE</x:xmpmeta>".utf8)
        let original = syntheticJPEG(withXMP: stale)
        XCTAssertNotNil(original.range(of: Data("STALE".utf8)))

        let fresh = Provenance.buildXMP(watermark: false)
        let rewritten = try XCTUnwrap(Provenance.jpegInsertingXMP(original, xmp: fresh))

        XCTAssertNil(rewritten.range(of: Data("STALE".utf8)), "the old packet must be stripped")
        // Exactly one XMP header remains.
        var occurrences = 0
        var searchRange = rewritten.startIndex..<rewritten.endIndex
        while let found = rewritten.range(of: Provenance.jpegXMPHeader, in: searchRange) {
            occurrences += 1
            searchRange = found.upperBound..<rewritten.endIndex
        }
        XCTAssertEqual(occurrences, 1)
    }

    func testOversizedPacketIsRefused() {
        let original = syntheticJPEG(withXMP: nil)
        let huge = Data(repeating: 0x41, count: 70_000)
        XCTAssertNil(Provenance.jpegInsertingXMP(original, xmp: huge),
                     "a packet over the APP1 limit must be refused, not truncated")
    }

    func testNonJPEGInputIsLeftAlone() {
        let notJPEG = Data("not a jpeg at all".utf8)
        XCTAssertEqual(Provenance.jpegWithoutExistingXMP(notJPEG), notJPEG)
        XCTAssertNil(Provenance.jpegInsertingXMP(notJPEG, xmp: Data("x".utf8)))
    }
}

/// Ports MediaPreflightTests.
final class PreflightTests: XCTestCase {

    private var fixture: PlatformFixture!
    private var temporaryDirectory = ""

    override func setUpWithError() throws {
        fixture = PlatformFixture()
        temporaryDirectory = PathUtil.join(NSTemporaryDirectory(),
                                           "faceslim-pre-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: temporaryDirectory,
                                                withIntermediateDirectories: true)
    }

    override func tearDown() {
        fixture.restore()
        try? FileManager.default.removeItem(atPath: temporaryDirectory)
        super.tearDown()
    }

    private func makeImage(named name: String, width: Int = 12, height: Int = 12) -> String {
        let path = PathUtil.join(temporaryDirectory, name)
        FileManager.default.createFile(atPath: path, contents: Data("img".utf8))
        fixture.codec.readableImages[path] = Image(width: width, height: height, fill: 160)
        return path
    }

    func testImagePreflightRefusesDirectoryOutput() throws {
        let input = makeImage(named: "input.png")
        let outputDirectory = PathUtil.join(temporaryDirectory, "already_a_dir")
        try FileManager.default.createDirectory(atPath: outputDirectory,
                                                withIntermediateDirectories: true)

        let report = Preflight.mediaJob(inputPath: input, outputPath: outputDirectory)

        XCTAssertFalse(report.ok)
        XCTAssertEqual(report.kind, "image")
        XCTAssertTrue(Preflight.failureMessage(report).contains("directory"))
        XCTAssertTrue(Preflight.summary(report).contains("est output"))
    }

    func testImagePreflightSucceedsAndEstimates() {
        let input = makeImage(named: "ok.png", width: 100, height: 50)
        let output = PathUtil.join(temporaryDirectory, "out", "result.png")

        let report = Preflight.mediaJob(inputPath: input, outputPath: output)

        XCTAssertTrue(report.ok, "\(report.errors)")
        XCTAssertEqual(report.width, 100)
        XCTAssertEqual(report.height, 50)
        XCTAssertEqual(report.frameCount, 1)
        XCTAssertTrue(report.outputWritable)
        XCTAssertGreaterThan(report.estimatedOutputBytes ?? 0, 0)
        XCTAssertGreaterThan(report.estimatedMemoryBytes ?? 0, 0)
        XCTAssertGreaterThan(report.availableDiskBytes ?? 0, 0)
    }

    func testPostStageUpscaleDoublesReportedDimensions() {
        let input = makeImage(named: "up.png", width: 100, height: 50)
        var params = Params.defaults
        params.postStageModel = postStageRealESRGAN

        let report = Preflight.mediaJob(inputPath: input,
                                        outputPath: PathUtil.join(temporaryDirectory, "o.png"),
                                        params: params)
        XCTAssertEqual(report.width, 200)
        XCTAssertEqual(report.height, 100)
    }

    func testMissingInputAndUnsupportedType() {
        let missing = Preflight.mediaJob(inputPath: PathUtil.join(temporaryDirectory, "nope.png"),
                                         outputPath: PathUtil.join(temporaryDirectory, "o.png"))
        XCTAssertFalse(missing.ok)
        XCTAssertTrue(missing.errors.first?.contains("Input not found") ?? false)

        let textPath = PathUtil.join(temporaryDirectory, "notes.txt")
        FileManager.default.createFile(atPath: textPath, contents: Data("hi".utf8))
        let unsupported = Preflight.mediaJob(inputPath: textPath,
                                             outputPath: PathUtil.join(temporaryDirectory, "o.png"))
        XCTAssertFalse(unsupported.ok)
        XCTAssertEqual(unsupported.kind, "unknown")
        XCTAssertTrue(unsupported.errors.first?.contains("Unsupported media type") ?? false)
    }

    func testVideoPreflightReportsMetricsDiskAndCodec() {
        let input = PathUtil.join(temporaryDirectory, "input.mp4")
        FileManager.default.createFile(atPath: input, contents: Data("vid".utf8))
        fixture.media.readers[input] = [
            Image(width: 16, height: 16, fill: 80),
            Image(width: 16, height: 16, fill: 120)
        ]
        fixture.media.fps = 5

        let report = Preflight.mediaJob(inputPath: input,
                                        outputPath: PathUtil.join(temporaryDirectory, "out", "processed.mp4"),
                                        compareMode: .sideBySide)

        XCTAssertTrue(report.ok, "\(report.errors)")
        XCTAssertEqual(report.kind, "video")
        XCTAssertEqual(report.width, 16)
        XCTAssertEqual(report.outputWidth, 32, "side-by-side doubles the width")
        XCTAssertGreaterThanOrEqual(report.frameCount ?? 0, 1)
        XCTAssertGreaterThan(report.estimatedOutputBytes ?? 0, 0)
        XCTAssertGreaterThan(report.estimatedMemoryBytes ?? 0, 0)
        XCTAssertGreaterThan(report.availableDiskBytes ?? 0, 0)
        XCTAssertEqual(report.codecOK, true)
        XCTAssertTrue(Preflight.summary(report).contains("frames"))
    }

    func testVideoPreflightFailsWhenTheCodecIsUnavailable() {
        let input = PathUtil.join(temporaryDirectory, "input2.mp4")
        FileManager.default.createFile(atPath: input, contents: Data("vid".utf8))
        fixture.media.readers[input] = [Image(width: 8, height: 8, fill: 10)]
        fixture.media.encodeSupported = false

        let report = Preflight.mediaJob(inputPath: input,
                                        outputPath: PathUtil.join(temporaryDirectory, "o.mp4"))
        XCTAssertFalse(report.ok)
        XCTAssertEqual(report.codecOK, false)
    }

    // ── Formatters ────────────────────────────────────────────────────────

    func testFormatBytes() {
        XCTAssertEqual(Preflight.formatBytes(nil), "--")
        XCTAssertEqual(Preflight.formatBytes(-1), "--")
        XCTAssertEqual(Preflight.formatBytes(512), "512 B")
        XCTAssertEqual(Preflight.formatBytes(2048), "2.0 KB")
        XCTAssertEqual(Preflight.formatBytes(5 * 1024 * 1024), "5.0 MB")
    }

    func testFormatDuration() {
        XCTAssertEqual(Preflight.formatDuration(nil), "--")
        XCTAssertEqual(Preflight.formatDuration(-5), "--")
        XCTAssertEqual(Preflight.formatDuration(45), "45s")
        XCTAssertEqual(Preflight.formatDuration(125), "2m 5s")
        XCTAssertEqual(Preflight.formatDuration(3700), "1h 1m")
        XCTAssertEqual(Preflight.formatDuration(Double.infinity), "--")
    }

    func testFormatTimecode() {
        XCTAssertEqual(Preflight.formatTimecode(nil), "--:--")
        XCTAssertEqual(Preflight.formatTimecode(65), "1:05")
        XCTAssertEqual(Preflight.formatTimecode(3725), "1:02:05")
    }

    func testVideoOutputSizeCombinesCompareAndUpscale() {
        var params = Params.defaults
        XCTAssertEqual(Preflight.videoOutputSize(width: 320, height: 240,
                                                 mode: .none, params: params).width, 320)
        XCTAssertEqual(Preflight.videoOutputSize(width: 320, height: 240,
                                                 mode: .sideBySide, params: params).width, 640)
        params.postStageModel = postStageRealESRGAN
        let both = Preflight.videoOutputSize(width: 320, height: 240,
                                             mode: .sideBySide, params: params)
        XCTAssertEqual(both.width, 1280)
        XCTAssertEqual(both.height, 480)
    }

    func testJobOutputPathPrefersExplicitOutput() {
        var job = MediaJob(input: "/in/clip.mp4")
        XCTAssertEqual(Preflight.jobOutputPath(job: job, outputDirectory: "/out",
                                               sourcePath: "/in/clip.mp4", outputExtension: ".mp4"),
                       "/out/clip_slimmed.mp4")
        job.output = "/explicit/result.mp4"
        XCTAssertEqual(Preflight.jobOutputPath(job: job, outputDirectory: "/out",
                                               sourcePath: "/in/clip.mp4", outputExtension: ".mp4"),
                       "/explicit/result.mp4")
    }
}

/// Ports the manifest half of CliAndManifestTests.
final class BatchManifestTests: XCTestCase {

    private var temporaryDirectory = ""

    override func setUpWithError() throws {
        temporaryDirectory = PathUtil.join(NSTemporaryDirectory(),
                                           "faceslim-manifest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: temporaryDirectory,
                                                withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: temporaryDirectory)
        super.tearDown()
    }

    private func writeManifest(_ json: String) throws -> String {
        let path = PathUtil.join(temporaryDirectory, "batch.json")
        try Data(json.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    func testManifestParsesDefaultsAndPerFileOverrides() throws {
        let manifest = try writeManifest("""
        {
          "preset": "Beauty",
          "parser_model": "bisenet_resnet34",
          "onnx_provider": "cpu",
          "post_stage_model": "gfpgan_1.4",
          "faces": 3,
          "watermark": true,
          "files": [{
            "input": "input.jpg",
            "output": "out/result.png",
            "post_stage_model": "gfpgan_1.4_real_esrgan_x2",
            "params": {"jaw": 22},
            "face_params": {"2": {"cheeks": 18}}
          }]
        }
        """)

        let jobs = try BatchManifest.load(manifestPath: manifest,
                                          fallbackOutput: PathUtil.join(temporaryDirectory, "fallback"))

        XCTAssertEqual(jobs.count, 1)
        let job = jobs[0]
        XCTAssertEqual(job.maxFaces, 3)
        XCTAssertTrue(job.watermark)
        XCTAssertEqual(job.parserModel, "bisenet_resnet34")
        XCTAssertEqual(job.onnxProvider, "cpu")
        XCTAssertEqual(job.params.postStageModel, "gfpgan_1.4_real_esrgan_x2",
                       "the entry overrides the manifest default")
        XCTAssertEqual(job.params["jaw"], 22)
        XCTAssertEqual(job.params["skin_smooth"], 40, "the Beauty preset still applies")
        XCTAssertEqual(job.params.faceParams[1]?["cheeks"], 18, "face keys are 1-based in JSON")
        XCTAssertTrue(job.input.hasSuffix("input.jpg"))
        XCTAssertTrue(job.output?.hasSuffix("out/result.png") ?? false)
    }

    func testRelativePathsResolveAgainstTheManifestDirectory() throws {
        let manifest = try writeManifest("""
        {"output": "results", "files": ["a.jpg", "sub/b.png"]}
        """)
        let jobs = try BatchManifest.load(manifestPath: manifest)

        XCTAssertEqual(jobs.count, 2, "a bare string entry is shorthand for {input: ...}")
        XCTAssertTrue(jobs[0].input.hasPrefix(temporaryDirectory))
        XCTAssertTrue(jobs[0].input.hasSuffix("a.jpg"))
        XCTAssertTrue(jobs[1].input.hasSuffix("sub/b.png"))
        XCTAssertTrue(jobs[0].outputDirectory?.hasSuffix("results") ?? false)
    }

    func testAbsolutePathsAreLeftAlone() throws {
        let manifest = try writeManifest("""
        {"files": [{"input": "/tmp/absolute.jpg"}]}
        """)
        let jobs = try BatchManifest.load(manifestPath: manifest)
        XCTAssertEqual(jobs[0].input, "/tmp/absolute.jpg")
    }

    func testJobsKeyIsAcceptedAsAnAliasForFiles() throws {
        let manifest = try writeManifest("""
        {"jobs": [{"input": "x.jpg"}]}
        """)
        XCTAssertEqual(try BatchManifest.load(manifestPath: manifest).count, 1)
    }

    func testManifestParamsAreClamped() throws {
        let manifest = try writeManifest("""
        {"params": {"jaw": 500, "cheeks": -20}, "files": ["a.jpg"]}
        """)
        let jobs = try BatchManifest.load(manifestPath: manifest)
        XCTAssertEqual(jobs[0].params["jaw"], 100)
        XCTAssertEqual(jobs[0].params["cheeks"], 0)
    }

    func testByteOrderMarkIsTolerated() throws {
        let path = PathUtil.join(temporaryDirectory, "bom.json")
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data("{\"files\": [\"a.jpg\"]}".utf8))
        try data.write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(try BatchManifest.load(manifestPath: path).count, 1)
    }

    func testUnknownPresetPropagatesAnError() throws {
        let manifest = try writeManifest("""
        {"preset": "NoSuchPreset", "files": ["a.jpg"]}
        """)
        XCTAssertThrowsError(try BatchManifest.load(manifestPath: manifest))
    }

    func testMissingAndMalformedManifests() {
        XCTAssertThrowsError(try BatchManifest.load(
            manifestPath: PathUtil.join(temporaryDirectory, "absent.json")))
        let bad = PathUtil.join(temporaryDirectory, "bad.json")
        FileManager.default.createFile(atPath: bad, contents: Data("{not json".utf8))
        XCTAssertThrowsError(try BatchManifest.load(manifestPath: bad))
    }

    func testMediaFilesFromPathsExpandsDirectoriesAndSorts() throws {
        let directory = PathUtil.join(temporaryDirectory, "media")
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for name in ["b.jpg", "a.mp4", "notes.txt", "c.PNG"] {
            FileManager.default.createFile(atPath: PathUtil.join(directory, name),
                                           contents: Data("x".utf8))
        }
        let files = BatchManifest.mediaFiles(from: [directory])
        XCTAssertEqual(files.map { PathUtil.basename($0) }, ["a.mp4", "b.jpg", "c.PNG"],
                       "non-media is dropped, case-insensitively matched, and sorted")
    }

    func testJobsFromFilesCarriesSettings() {
        var params = Params.defaults
        params["jaw"] = 30
        let jobs = BatchManifest.jobs(from: ["/in/a.jpg", "/in/b.mp4"],
                                      outputDirectory: "/out",
                                      params: params,
                                      maxFaces: 4,
                                      watermark: true,
                                      preserveMetadata: false,
                                      compareMode: .split,
                                      parserModel: "bisenet_resnet34",
                                      onnxProvider: "cpu")
        XCTAssertEqual(jobs.count, 2)
        XCTAssertEqual(jobs[0].maxFaces, 4)
        XCTAssertTrue(jobs[1].watermark)
        XCTAssertFalse(jobs[0].preserveMetadata)
        XCTAssertEqual(jobs[0].compareMode, .split)
        XCTAssertEqual(jobs[1].parserModel, "bisenet_resnet34")
        XCTAssertEqual(jobs[0].params["jaw"], 30)
    }
}
