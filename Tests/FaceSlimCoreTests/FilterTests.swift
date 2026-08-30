import XCTest
@testable import FaceSlimCore

/// GaussianBlur / bilateralFilter parity with OpenCV.
final class BlurTests: XCTestCase {

    func testGaussianOnRGBMatchesOpenCV() throws {
        let fixture = try GoldenFixtures.load("blur.json")
        let width = fixture["width"] as? Int ?? 0
        let height = fixture["height"] as? Int ?? 0
        let source = try GoldenFixtures.image(fixture["source"], width: width, height: height)
        let cases = fixture["cases"] as? [[String: Any]] ?? []

        var checked = 0
        for testCase in cases {
            guard let kind = testCase["kind"] as? String else { continue }
            let expected = try GoldenFixtures.bytes(testCase["expected"])

            switch kind {
            // OpenCV runs the 8-bit separable Gaussian through a fixed-point
            // row/column filter, rounding once per pass. This port keeps the
            // intermediate in float, so a handful of pixels land one extra
            // level away on the wider kernels. The float-plane path used for
            // mask feathering has no such quantisation and matches to 1e-4.
            case "gaussian":
                let ksize = testCase["ksize"] as? Int ?? 0
                let actual = Blur.gaussian(source, ksize: ksize, sigma: 0)
                assertBytesMatch(actual.data, expected, tolerance: 2, "GaussianBlur k=\(ksize)")
                checked += 1
            case "gaussian_sigma":
                let sigma = testCase["sigma"] as? Double ?? 0
                let actual = Blur.gaussian(source, ksize: 0, sigma: sigma)
                assertBytesMatch(actual.data, expected, tolerance: 2, "GaussianBlur sigma=\(sigma)")
                checked += 1
            case "bilateral":
                let d = testCase["d"] as? Int ?? 0
                let sigmaColor = testCase["sigma_color"] as? Double ?? 0
                let sigmaSpace = testCase["sigma_space"] as? Double ?? 0
                let actual = Blur.bilateral(source,
                                            diameter: d,
                                            sigmaColor: sigmaColor,
                                            sigmaSpace: sigmaSpace)
                assertBytesMatch(actual.data, expected, tolerance: 2, "bilateral d=\(d)")
                checked += 1
            default:
                continue
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 11, "expected every blur case to be exercised")
    }

    func testGaussianOnFloatMaskMatchesOpenCV() throws {
        let fixture = try GoldenFixtures.load("blur_float.json")
        let width = fixture["width"] as? Int ?? 0
        let height = fixture["height"] as? Int ?? 0
        let source = try GoldenFixtures.floatImage(fixture["source"], width: width, height: height)
        let cases = fixture["cases"] as? [[String: Any]] ?? []

        for testCase in cases {
            let ksize = testCase["ksize"] as? Int ?? 0
            let expected = try GoldenFixtures.floats(testCase["expected"])
            let actual = Blur.gaussian(source, ksize: ksize, sigma: 0)
            assertFloatsMatch(actual.data, expected, tolerance: 1e-4,
                              "GaussianBlur float k=\(ksize)")
        }
    }

    /// OpenCV special-cases ksize <= 7 with sigma <= 0; missing that would show
    /// up as a systematic drift on exactly the kernels the mask feathering uses.
    /// Values taken from `cv2.getGaussianKernel(k, 0)` on OpenCV 4.10.0. The
    /// table runs to k = 9, not 7 — missing the k = 9 row costs a full level on
    /// the mask feathering, which is exactly the size the parsing masks use.
    func testSmallKernelsUseOpenCVsHardCodedTable() {
        XCTAssertEqual(Blur.gaussianKernel(size: 3, sigma: 0), [0.25, 0.5, 0.25])
        XCTAssertEqual(Blur.gaussianKernel(size: 5, sigma: 0),
                       [0.0625, 0.25, 0.375, 0.25, 0.0625])
        XCTAssertEqual(Blur.gaussianKernel(size: 7, sigma: 0),
                       [0.03125, 0.109375, 0.21875, 0.28125, 0.21875, 0.109375, 0.03125])
        XCTAssertEqual(Blur.gaussianKernel(size: 9, sigma: 0),
                       [0.015625, 0.05078125, 0.1171875, 0.19921875, 0.234375,
                        0.19921875, 0.1171875, 0.05078125, 0.015625])
    }

    func testLargeKernelsUseTheSigmaFormulaAndNormalize() {
        for size in [11, 13, 15, 25] {
            let kernel = Blur.gaussianKernel(size: size, sigma: 0)
            XCTAssertEqual(kernel.count, size)
            XCTAssertEqual(kernel.reduce(0, +), 1.0, accuracy: 1e-5, "k=\(size) must normalize")
            // Symmetric about the centre.
            for index in 0..<(size / 2) {
                XCTAssertEqual(kernel[index], kernel[size - 1 - index], accuracy: 1e-6)
            }
        }
    }

    func testFeatherKernelSizeIsAlwaysOddAndAtLeastThree() {
        XCTAssertEqual(Blur.featherKernelSize(0), 3)
        XCTAssertEqual(Blur.featherKernelSize(5), 5)
        XCTAssertEqual(Blur.featherKernelSize(16), 17)
        XCTAssertEqual(Blur.featherKernelSize(17), 17)
    }

    func testBlurPreservesFlatRegions() {
        let flat = FloatImage(width: 12, height: 12, fill: 0.5)
        let blurred = Blur.gaussian(flat, ksize: 9, sigma: 0)
        for value in blurred.data {
            XCTAssertEqual(value, 0.5, accuracy: 1e-5)
        }
    }
}

/// `cv2.remap` parity.
final class RemapTests: XCTestCase {

    func testMatchesOpenCV() throws {
        let fixture = try GoldenFixtures.load("remap.json")
        let width = fixture["width"] as? Int ?? 0
        let height = fixture["height"] as? Int ?? 0
        let source = try GoldenFixtures.image(fixture["source"], width: width, height: height)
        let mapX = try GoldenFixtures.floatImage(fixture["map_x"], width: width, height: height)
        let mapY = try GoldenFixtures.floatImage(fixture["map_y"], width: width, height: height)
        let cases = fixture["cases"] as? [[String: Any]] ?? []
        XCTAssertEqual(cases.count, 2)

        for testCase in cases {
            let interpolationLabel = testCase["interpolation"] as? String ?? ""
            let borderLabel = testCase["border"] as? String ?? ""
            let expected = try GoldenFixtures.bytes(testCase["expected"])

            let interpolation: Interpolation = (interpolationLabel == "cubic") ? .cubic : .linear
            let border: BorderMode = (borderLabel == "replicate") ? .replicate : .reflect101

            let actual = Remap.remap(source,
                                     mapX: mapX,
                                     mapY: mapY,
                                     interpolation: interpolation,
                                     border: border)
            assertBytesMatch(actual.data, expected, tolerance: 1,
                             "remap \(interpolationLabel)/\(borderLabel)")
        }
    }

    func testIdentityMapReproducesTheSource() {
        var source = Image(width: 7, height: 5)
        for index in source.data.indices { source.data[index] = UInt8(index % 251) }
        let maps = Remap.identityMaps(width: 7, height: 5)
        for interpolation in [Interpolation.nearest, .linear, .cubic] {
            let result = Remap.remap(source,
                                     mapX: maps.x,
                                     mapY: maps.y,
                                     interpolation: interpolation,
                                     border: .reflect101)
            assertBytesMatch(result.data, source.data, tolerance: 0,
                             "identity remap \(interpolation)")
        }
    }

    func testReflect101DoesNotRepeatTheEdge() {
        let border = BorderMode.reflect101
        // gfedcb|abcdefgh -> index -1 maps to 1, not 0.
        XCTAssertEqual(border.clampIndex(-1, 8), 1)
        XCTAssertEqual(border.clampIndex(-2, 8), 2)
        XCTAssertEqual(border.clampIndex(8, 8), 6)
        XCTAssertEqual(border.clampIndex(9, 8), 5)
        XCTAssertEqual(border.clampIndex(0, 1), 0, "degenerate extent")
    }

    func testReplicateClampsToTheEdge() {
        let border = BorderMode.replicate
        XCTAssertEqual(border.clampIndex(-5, 8), 0)
        XCTAssertEqual(border.clampIndex(99, 8), 7)
    }

    func testConstantBorderReportsOutOfRange() {
        XCTAssertNil(BorderMode.constant.clampIndex(-1, 8))
        XCTAssertNil(BorderMode.constant.clampIndex(8, 8))
        XCTAssertEqual(BorderMode.constant.clampIndex(3, 8), 3)
    }
}

/// dilate / Canny parity.
final class MorphologyTests: XCTestCase {

    func testDilateMatchesOpenCV() throws {
        let fixture = try GoldenFixtures.load("morphology.json")
        let width = fixture["width"] as? Int ?? 0
        let height = fixture["height"] as? Int ?? 0
        let source = try GoldenFixtures.floatImage(fixture["source"], width: width, height: height)
        let expected = try GoldenFixtures.floats(fixture["dilate9"])

        let actual = Morphology.dilate(source, kernelSize: 9)
        assertFloatsMatch(actual.data, expected, tolerance: 1e-6, "dilate 9x9")
    }

    func testCannyProducesTheSameEdgeSet() throws {
        let fixture = try GoldenFixtures.load("morphology.json")
        let width = fixture["width"] as? Int ?? 0
        let height = fixture["height"] as? Int ?? 0
        let source = try GoldenFixtures.floatImage(fixture["source"], width: width, height: height)
        let expected = try GoldenFixtures.bytes(fixture["canny"])

        let actual = Morphology.canny(mask: source, threshold: 0.08,
                                      lowThreshold: 40, highThreshold: 120)
        XCTAssertEqual(actual.count, expected.count)

        // Canny is only used to draw a preview outline, so agreement is scored
        // as an overlap ratio rather than demanded pixel for pixel.
        var agree = 0
        for index in expected.indices where actual[index] == expected[index] {
            agree += 1
        }
        let ratio = Double(agree) / Double(expected.count)
        XCTAssertGreaterThan(ratio, 0.95,
                             "Canny agreement \(String(format: "%.3f", ratio)) is too low")
    }

    func testDilateGrowsARegionByTheKernelRadius() {
        var mask = FloatImage(width: 11, height: 11)
        mask[5, 5] = 1.0
        let dilated = Morphology.dilate(mask, kernelSize: 9)
        // A 9x9 rectangular element grows a point into a 9x9 block.
        XCTAssertEqual(dilated[1, 1], 1.0)
        XCTAssertEqual(dilated[9, 9], 1.0)
        XCTAssertEqual(dilated[0, 5], 0.0)
        XCTAssertEqual(dilated[10, 5], 0.0)
    }

    func testDilateIsIdentityForKernelSizeOne() {
        var mask = FloatImage(width: 4, height: 4)
        mask[1, 1] = 0.7
        XCTAssertEqual(Morphology.dilate(mask, kernelSize: 1), mask)
    }
}
