import XCTest
@testable import FaceSlimCore

/// The model manifest verification in models.py depends entirely on SHA-256
/// matching `hashlib`, so this is checked against the published NIST vectors
/// plus a multi-block streaming case.
final class SHA256Tests: XCTestCase {

    func testEmptyInput() {
        XCTAssertEqual(
            SHA256Digest.hex(Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testAbc() {
        XCTAssertEqual(
            SHA256Digest.hex(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testTwoBlockMessage() {
        let message = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
        XCTAssertEqual(
            SHA256Digest.hex(Data(message.utf8)),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testMillionA() {
        // Exercises the streaming path across many blocks.
        var digest = SHA256Digest()
        let chunk = [UInt8](repeating: UInt8(ascii: "a"), count: 1000)
        for _ in 0..<1000 {
            digest.update(chunk)
        }
        XCTAssertEqual(
            SHA256Digest.hexString(digest.finalize()),
            "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testIncrementalUpdatesMatchSingleShot() {
        // Odd chunk sizes force the partial-buffer top-up path.
        let payload = (0..<5000).map { UInt8($0 % 251) }
        var streamed = SHA256Digest()
        var index = 0
        var size = 1
        while index < payload.count {
            let end = min(payload.count, index + size)
            streamed.update(Array(payload[index..<end]))
            index = end
            size = (size * 3) % 97 + 1
        }
        XCTAssertEqual(SHA256Digest.hexString(streamed.finalize()), SHA256Digest.hex(payload))
    }

    func testHashFileMatchesInMemory() throws {
        let path = PathUtil.join(NSTemporaryDirectory(), "faceslim-sha-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(atPath: path) }
        // Larger than the 1 MiB streaming chunk so the loop runs more than once.
        let payload = Data((0..<(1024 * 1024 + 12345)).map { UInt8($0 % 256) })
        try payload.write(to: URL(fileURLWithPath: path))

        XCTAssertEqual(SHA256Digest.hashFile(atPath: path), SHA256Digest.hex(payload))
    }

    func testHashFileReturnsNilForMissingFile() {
        XCTAssertNil(SHA256Digest.hashFile(atPath: "/nonexistent/faceslim/model.onnx"))
    }
}
