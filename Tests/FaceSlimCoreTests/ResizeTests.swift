import XCTest
@testable import FaceSlimCore

/// `cv2.resize` parity across all four interpolation modes the pipeline uses,
/// checked against captured OpenCV output.
final class ResizeTests: XCTestCase {

    /// Deviation budget per mode. NEAREST is an index computation and must be
    /// exact; the resampling modes run in float where OpenCV uses fixed point,
    /// so a level or two of drift is expected and bounded here.
    private static let tolerances: [String: Int] = [
        "nearest": 0,
        "linear": 1,
        "area": 1,
        "cubic": 1
    ]

    func testMatchesOpenCVForEveryModeAndSize() throws {
        let fixture = try GoldenFixtures.load("resize.json")
        let width = fixture["width"] as? Int ?? 0
        let height = fixture["height"] as? Int ?? 0
        let source = try GoldenFixtures.image(fixture["source"], width: width, height: height)
        let cases = fixture["cases"] as? [[String: Any]] ?? []
        XCTAssertFalse(cases.isEmpty)

        for testCase in cases {
            let label = testCase["interpolation"] as? String ?? ""
            let destinationWidth = testCase["dst_width"] as? Int ?? 0
            let destinationHeight = testCase["dst_height"] as? Int ?? 0
            let expected = try GoldenFixtures.bytes(testCase["expected"])
            let mode = try XCTUnwrap(Self.mode(for: label))
            let tolerance = Self.tolerances[label] ?? 1

            let actual = Resize.resize(source,
                                       width: destinationWidth,
                                       height: destinationHeight,
                                       interpolation: mode)

            XCTAssertEqual(actual.width, destinationWidth)
            XCTAssertEqual(actual.height, destinationHeight)
            assertBytesMatch(actual.data, expected, tolerance: tolerance,
                             "resize \(label) \(width)x\(height)->\(destinationWidth)x\(destinationHeight)")
        }
    }

    private static func mode(for label: String) -> Interpolation? {
        switch label {
        case "nearest": return .nearest
        case "linear": return .linear
        case "area": return .area
        case "cubic": return .cubic
        default: return nil
        }
    }

    // ── Properties the fixtures cannot cover ──────────────────────────────

    func testIdentityResizeReturnsSameBuffer() {
        var source = Image(width: 4, height: 3)
        for index in source.data.indices { source.data[index] = UInt8(index % 251) }
        for mode in [Interpolation.nearest, .linear, .area, .cubic] {
            XCTAssertEqual(Resize.resize(source, width: 4, height: 3, interpolation: mode), source)
        }
    }

    func testFlatImageStaysFlat() {
        let source = Image(width: 8, height: 8, fill: 137)
        for mode in [Interpolation.nearest, .linear, .area, .cubic] {
            let scaled = Resize.resize(source, width: 5, height: 11, interpolation: mode)
            XCTAssertEqual(Set(scaled.data), [137], "mode \(mode) rippled a flat image")
        }
    }

    func testDegenerateSizesAreSafe() {
        let source = Image(width: 4, height: 4, fill: 10)
        XCTAssertTrue(Resize.resize(source, width: 0, height: 5, interpolation: .linear).isEmpty)
        XCTAssertTrue(Resize.resize(source, width: 5, height: -1, interpolation: .cubic).isEmpty)
        XCTAssertEqual(Resize.resize(source, width: 1, height: 1, interpolation: .area).count, 3)
    }

    func testFloatPlaneResizeIsSeparableAndFlatPreserving() {
        let plane = FloatImage(width: 8, height: 6, fill: 0.375)
        let scaled = Resize.resize(plane, width: 3, height: 9, interpolation: .cubic)
        XCTAssertEqual(scaled.width, 3)
        XCTAssertEqual(scaled.height, 9)
        for value in scaled.data {
            XCTAssertEqual(value, 0.375, accuracy: 1e-5)
        }
    }

    func testLabelResizeUsesNearestSoClassesSurvive() {
        var labels = LabelImage(width: 4, height: 4)
        for y in 0..<4 {
            for x in 0..<4 {
                labels[x, y] = UInt8((x + y) % 19)
            }
        }
        let scaled = Resize.resize(labels, width: 8, height: 8)
        // Nearest must never invent a class that was not present.
        let original = Set(labels.data)
        XCTAssertTrue(Set(scaled.data).isSubset(of: original))
    }

    func testCubicCoefficientsSumToOne() {
        for step in 0...10 {
            let x = Float(step) / 10.0
            let c = Resize.cubicCoefficients(x)
            XCTAssertEqual(c.0 + c.1 + c.2 + c.3, 1.0, accuracy: 1e-5)
        }
    }

    func testAreaSpanWeightsSumToOne() {
        for (source, destination) in [(16, 5), (16, 8), (100, 7), (9, 9)] {
            let scale = Double(source) / Double(destination)
            for span in Resize.areaSpans(sourceExtent: source, destinationExtent: destination, scale: scale) {
                let total = span.reduce(0.0) { $0 + $1.1 }
                XCTAssertEqual(total, 1.0, accuracy: 1e-9)
            }
        }
    }
}
