import XCTest
@testable import FaceSlimCore

/// Colour conversions checked against real `cv2.cvtColor` output.
///
/// RGB2GRAY and RGB2HSV reproduce OpenCV's fixed-point integer paths and must
/// match exactly. LAB goes through OpenCV's interpolated lookup tables, so a
/// small tolerance is allowed and asserted rather than assumed.
final class ColorConvertTests: XCTestCase {

    private var width = 0
    private var height = 0
    private var source = Image(width: 0, height: 0, data: [])
    private var cases: [String: Any] = [:]

    override func setUpWithError() throws {
        let fixture = try GoldenFixtures.load("color_convert.json")
        width = fixture["width"] as? Int ?? 0
        height = fixture["height"] as? Int ?? 0
        source = try GoldenFixtures.image(fixture["source"], width: width, height: height)
        cases = fixture["cases"] as? [String: Any] ?? [:]
    }

    func testRGBToGrayIsBitExact() throws {
        let expected = try GoldenFixtures.bytes(cases["rgb2gray"])
        let actual = ColorConvert.rgbToGrayBytes(source)
        assertBytesMatch(actual, expected, tolerance: 0, "RGB2GRAY")
    }

    func testRGBToHSVIsBitExact() throws {
        let expected = try GoldenFixtures.bytes(cases["rgb2hsv"])
        let actual = ColorConvert.rgbToHSV(source).data
        assertBytesMatch(actual, expected, tolerance: 0, "RGB2HSV")
    }

    func testHSVToRGBIsBitExact() throws {
        let hsv = try GoldenFixtures.image(cases["hsv_input"], width: width, height: height)
        let expected = try GoldenFixtures.bytes(cases["hsv2rgb"])
        let actual = ColorConvert.hsvToRGB(hsv).data
        assertBytesMatch(actual, expected, tolerance: 0, "HSV2RGB")
    }

    func testRGBToLABWithinTolerance() throws {
        let expected = try GoldenFixtures.bytes(cases["rgb2lab"])
        let actual = ColorConvert.rgbToLAB(source).data
        // OpenCV evaluates Lab through interpolated LUTs; the float reference
        // formula agrees to within a couple of levels.
        assertBytesMatch(actual, expected, tolerance: 2, "RGB2LAB")
    }

    func testLABToRGBWithinTolerance() throws {
        let lab = try GoldenFixtures.image(cases["lab_input"], width: width, height: height)
        let expected = try GoldenFixtures.bytes(cases["lab2rgb"])
        let actual = ColorConvert.labToRGB(lab).data
        assertBytesMatch(actual, expected, tolerance: 3, "LAB2RGB")
    }

    // ── Properties the fixtures cannot cover ──────────────────────────────

    func testSwapRedBlueIsItsOwnInverse() {
        let once = ColorConvert.swapRedBlue(source)
        XCTAssertEqual(ColorConvert.swapRedBlue(once), source)
        XCTAssertNotEqual(once, source)
    }

    func testHSVRoundTripStaysClose() {
        let hsv = ColorConvert.rgbToHSV(source)
        let back = ColorConvert.hsvToRGB(hsv)
        // 8-bit HSV is lossy; OpenCV shows the same magnitude of drift.
        let deviation = compareBytes(back.data, source.data, tolerance: 6)
        XCTAssertEqual(deviation.exceeding, 0, "HSV round trip: \(deviation)")
    }

    func testHSVChannelRanges() {
        let hsv = ColorConvert.rgbToHSV(source)
        for index in 0..<(width * height) {
            XCTAssertLessThan(hsv.data[index * 3], 180, "H must be in [0,180)")
        }
    }

    func testGrayscaleOfPureChannelsMatchesLumaWeights() {
        var probe = Image(width: 3, height: 1)
        probe.setPixel(x: 0, y: 0, r: 255, g: 0, b: 0)
        probe.setPixel(x: 1, y: 0, r: 0, g: 255, b: 0)
        probe.setPixel(x: 2, y: 0, r: 0, g: 0, b: 255)
        let gray = ColorConvert.rgbToGrayBytes(probe)
        // (255*4899 + 8192) >> 14 etc.
        XCTAssertEqual(Int(gray[0]), (255 * 4899 + 8192) >> 14)
        XCTAssertEqual(Int(gray[1]), (255 * 9617 + 8192) >> 14)
        XCTAssertEqual(Int(gray[2]), (255 * 1868 + 8192) >> 14)
    }
}
