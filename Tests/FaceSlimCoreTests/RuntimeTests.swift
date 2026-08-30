import XCTest
@testable import FaceSlimCore

/// Phase 1 — runtime paths, render log, and the posixpath-faithful helpers.
final class RuntimeTests: XCTestCase {

    func testVersionMatchesPythonPackage() {
        XCTAssertEqual(Runtime.version, "1.28.0")
    }

    func testMediaExtensionSets() {
        XCTAssertTrue(Runtime.imageExts.contains(".jpeg"))
        XCTAssertTrue(Runtime.videoExts.contains(".m4v"))
        XCTAssertEqual(Runtime.imageExts.count, 7)
        XCTAssertEqual(Runtime.videoExts.count, 8)
        XCTAssertEqual(Runtime.mediaExts.count, 15)
        XCTAssertTrue(Runtime.imageExts.isDisjoint(with: Runtime.videoExts))
    }

    func testIptcDigitalSourceType() {
        XCTAssertEqual(
            Runtime.iptcDigitalSourceType,
            "http://cv.iptc.org/newscodes/digitalsourcetype/algorithmicallyEnhanced")
    }

    func testConfigDirEndsWithDotFaceslim() {
        XCTAssertTrue(Runtime.configDir.hasSuffix("/.faceslim"), Runtime.configDir)
        XCTAssertEqual(Runtime.presetsDir, Runtime.configDir + "/presets")
    }

    // ── Render log ────────────────────────────────────────────────────────

    func testRenderLogWritesSortedJsonLine() throws {
        let tmp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let previous = Runtime.renderLogPath
        Runtime.renderLogPath = PathUtil.join(tmp, "render.log")
        defer { Runtime.renderLogPath = previous }

        Runtime.logRenderEvent(
            kind: "cli_unsupported_media",
            message: "Unsupported file type",
            context: ["input": .string("/tmp/notes.txt"), "job_index": .int(0)])

        let text = try String(contentsOfFile: Runtime.renderLogPath, encoding: .utf8)
        let line = text.split(separator: "\n").first.map(String.init) ?? ""
        XCTAssertFalse(line.isEmpty)

        // Keys are emitted in sorted order, as `sort_keys=True` does in Python.
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        let record = try XCTUnwrap(object)
        XCTAssertEqual(record["kind"] as? String, "cli_unsupported_media")
        XCTAssertEqual(record["message"] as? String, "Unsupported file type")
        XCTAssertEqual(record["version"] as? String, "1.28.0")
        let context = try XCTUnwrap(record["context"] as? [String: Any])
        XCTAssertEqual(context["input"] as? String, "/tmp/notes.txt")
        XCTAssertEqual(context["job_index"] as? Int, 0)
        XCTAssertNil(record["traceback"])

        // Slashes must not be escaped (Python's json.dumps leaves them bare).
        XCTAssertTrue(line.contains("/tmp/notes.txt"), line)
    }

    func testRenderLogAppendsAndCarriesTraceback() throws {
        let tmp = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        let previous = Runtime.renderLogPath
        Runtime.renderLogPath = PathUtil.join(tmp, "render.log")
        defer { Runtime.renderLogPath = previous }

        Runtime.logRenderEvent(kind: "first", message: "one")
        Runtime.logRenderEvent(kind: "second", message: "two", excText: "Traceback ...")

        let text = try String(contentsOfFile: Runtime.renderLogPath, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].contains("\"kind\":\"first\""))
        XCTAssertTrue(lines[1].contains("\"traceback\":\"Traceback ...\""))
    }

    private func makeTemporaryDirectory() throws -> String {
        let path = PathUtil.join(NSTemporaryDirectory(), "faceslim-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }
}

/// The path helpers replace `os.path`; these cases are taken straight from
/// CPython's `posixpath` behaviour because the port depends on it.
final class PathUtilTests: XCTestCase {

    func testBasenameAndDirname() {
        XCTAssertEqual(PathUtil.basename("a/b"), "b")
        XCTAssertEqual(PathUtil.basename("a/"), "")
        XCTAssertEqual(PathUtil.basename("foo"), "foo")
        XCTAssertEqual(PathUtil.basename("/foo"), "foo")

        XCTAssertEqual(PathUtil.dirname("a/b"), "a")
        XCTAssertEqual(PathUtil.dirname("foo"), "")
        XCTAssertEqual(PathUtil.dirname("/foo"), "/")
        XCTAssertEqual(PathUtil.dirname("/a/b/c"), "/a/b")
    }

    func testSplitextMatchesPython() {
        XCTAssertEqual(PathUtil.splitext("photo.JPG").root, "photo")
        XCTAssertEqual(PathUtil.splitext("photo.JPG").ext, ".JPG")
        XCTAssertEqual(PathUtil.splitext("archive.tar.gz").ext, ".gz")
        XCTAssertEqual(PathUtil.splitext("noext").ext, "")
        // A leading dot is not an extension.
        XCTAssertEqual(PathUtil.splitext(".bashrc").ext, "")
        XCTAssertEqual(PathUtil.splitext(".bashrc").root, ".bashrc")
        XCTAssertEqual(PathUtil.splitext("dir.d/file").ext, "")
    }

    func testExtIsLowercasedWithLeadingDot() {
        XCTAssertEqual(PathUtil.ext("/media/CLIP.MP4"), ".mp4")
        XCTAssertEqual(PathUtil.ext("plain"), "")
        XCTAssertTrue(Runtime.videoExts.contains(PathUtil.ext("/media/CLIP.MP4")))
    }

    func testStem() {
        XCTAssertEqual(PathUtil.stem("/in/photo.jpg"), "photo")
        XCTAssertEqual(PathUtil.stem("photo.jpg"), "photo")
    }

    func testJoinFollowsPosixRules() {
        XCTAssertEqual(PathUtil.join("a", "b"), "a/b")
        XCTAssertEqual(PathUtil.join("a/", "b"), "a/b")
        XCTAssertEqual(PathUtil.join("", "b"), "b")
        // An absolute right-hand side wins, exactly like os.path.join.
        XCTAssertEqual(PathUtil.join("a", "/b"), "/b")
        XCTAssertEqual(PathUtil.join("a", "b", "c"), "a/b/c")
    }

    func testNormpath() {
        XCTAssertEqual(PathUtil.normpath("a//b/./c"), "a/b/c")
        XCTAssertEqual(PathUtil.normpath("a/b/../c"), "a/c")
        XCTAssertEqual(PathUtil.normpath("/a/../.."), "/")
        XCTAssertEqual(PathUtil.normpath("../x"), "../x")
        XCTAssertEqual(PathUtil.normpath(""), ".")
        XCTAssertEqual(PathUtil.normpath("/"), "/")
    }

    func testAbspathLeavesAbsolutePathsAlone() {
        XCTAssertEqual(PathUtil.abspath("/tmp/./x"), "/tmp/x")
        XCTAssertTrue(PathUtil.abspath("relative").hasPrefix("/"))
    }

    func testExistingParentWalksUpToARealDirectory() {
        let parent = PathUtil.existingParent("/tmp/definitely/not/here/output.mp4")
        XCTAssertTrue(PathUtil.isDirectory(parent), parent)
    }

    func testDiskFreeBytesIsPositive() {
        let free = PathUtil.diskFreeBytes(NSTemporaryDirectory())
        XCTAssertNotNil(free)
        XCTAssertGreaterThan(free ?? 0, 0)
    }
}
