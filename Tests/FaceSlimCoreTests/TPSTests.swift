import XCTest
@testable import FaceSlimCore

/// The TPS solve is checked against SciPy's `RBFInterpolator` with
/// `kernel='thin_plate_spline'`, which is what the Python CPU warp path uses.
final class TPSTests: XCTestCase {

    func testMatchesScipyRBFInterpolator() throws {
        let fixture = try GoldenFixtures.load("tps.json")
        let flatControl = try GoldenFixtures.doubles(fixture["control_points"])
        let flatDisplacement = try GoldenFixtures.doubles(fixture["displacements"])
        let flatGrid = try GoldenFixtures.doubles(fixture["grid_points"])
        let cases = try XCTUnwrap(fixture["cases"] as? [String: Any])

        var control: [Point2] = []
        for index in stride(from: 0, to: flatControl.count, by: 2) {
            control.append(Point2(flatControl[index], flatControl[index + 1]))
        }
        var displacement: [Point2] = []
        for index in stride(from: 0, to: flatDisplacement.count, by: 2) {
            displacement.append(Point2(flatDisplacement[index], flatDisplacement[index + 1]))
        }
        var grid: [Point2] = []
        for index in stride(from: 0, to: flatGrid.count, by: 2) {
            grid.append(Point2(flatGrid[index], flatGrid[index + 1]))
        }
        XCTAssertEqual(control.count, displacement.count)
        XCTAssertFalse(grid.isEmpty)

        var checked = 0
        for (key, value) in cases {
            let smoothing = Double(key.dropFirst()) ?? 0
            let entry = try XCTUnwrap(value as? [String: Any])
            let expectedX = try GoldenFixtures.floats(entry["dx"])
            let expectedY = try GoldenFixtures.floats(entry["dy"])

            let spline = try ThinPlateSpline.solve(source: control,
                                                   displacement: displacement,
                                                   smoothing: smoothing)
            var actualX: [Float] = []
            var actualY: [Float] = []
            for point in grid {
                let value = spline.evaluate(point)
                actualX.append(Float(value.x))
                actualY.append(Float(value.y))
            }

            // The fixture stores values rounded to 6 decimals; the solve itself
            // agrees far more tightly than the tolerance below.
            assertFloatsMatch(actualX, expectedX, tolerance: 1e-3, "TPS dx smoothing=\(smoothing)")
            assertFloatsMatch(actualY, expectedY, tolerance: 1e-3, "TPS dy smoothing=\(smoothing)")
            checked += 1
        }
        XCTAssertEqual(checked, 3, "expected all three smoothing settings")
    }

    // ── Properties ────────────────────────────────────────────────────────

    func testZeroSmoothingInterpolatesControlPointsExactly() throws {
        let control = [
            Point2(0, 0), Point2(100, 0), Point2(0, 100), Point2(100, 100),
            Point2(50, 50), Point2(25, 75), Point2(75, 25)
        ]
        let displacement = [
            Point2(1, -2), Point2(-3, 4), Point2(5, 1), Point2(0, 0),
            Point2(2, 2), Point2(-1, 3), Point2(4, -4)
        ]
        let spline = try ThinPlateSpline.solve(source: control,
                                               displacement: displacement,
                                               smoothing: 0)
        for index in control.indices {
            let value = spline.evaluate(control[index])
            XCTAssertEqual(value.x, displacement[index].x, accuracy: 1e-6)
            XCTAssertEqual(value.y, displacement[index].y, accuracy: 1e-6)
        }
    }

    func testZeroDisplacementProducesIdentityEverywhere() throws {
        let control = (0..<12).map { Point2(Double(($0 * 37) % 100), Double(($0 * 53) % 100)) }
        let spline = try ThinPlateSpline.solve(
            source: control,
            displacement: [Point2](repeating: Point2(0, 0), count: control.count),
            smoothing: 5.0)
        for probe in [Point2(10, 10), Point2(50, 90), Point2(-20, 130)] {
            let value = spline.evaluate(probe)
            XCTAssertEqual(value.x, 0, accuracy: 1e-9)
            XCTAssertEqual(value.y, 0, accuracy: 1e-9)
        }
    }

    /// A pure translation is in the polynomial span, so the spline must
    /// reproduce it exactly even far outside the control hull.
    func testConstantDisplacementIsReproducedByTheAffineTail() throws {
        let control = (0..<10).map { Point2(Double($0 * 11 % 90), Double($0 * 17 % 90)) }
        let shift = Point2(3.5, -2.25)
        let spline = try ThinPlateSpline.solve(
            source: control,
            displacement: [Point2](repeating: shift, count: control.count),
            smoothing: 0)
        for probe in [Point2(0, 0), Point2(500, -400)] {
            let value = spline.evaluate(probe)
            XCTAssertEqual(value.x, shift.x, accuracy: 1e-6)
            XCTAssertEqual(value.y, shift.y, accuracy: 1e-6)
        }
    }

    func testSmoothingRelaxesTheFit() throws {
        let control = (0..<20).map { Point2(Double($0 % 5) * 25, Double($0 / 5) * 25) }
        var displacement = [Point2](repeating: Point2(0, 0), count: control.count)
        displacement[7] = Point2(20, 20)   // one outlier

        let tight = try ThinPlateSpline.solve(source: control,
                                              displacement: displacement,
                                              smoothing: 0)
        let loose = try ThinPlateSpline.solve(source: control,
                                              displacement: displacement,
                                              smoothing: 50)
        let tightResidual = abs(tight.evaluate(control[7]).x - 20)
        let looseResidual = abs(loose.evaluate(control[7]).x - 20)
        XCTAssertLessThan(tightResidual, 1e-6)
        XCTAssertGreaterThan(looseResidual, tightResidual,
                             "smoothing must trade fit for stiffness")
    }

    func testTooFewControlPointsThrows() {
        XCTAssertThrowsError(try ThinPlateSpline.solve(
            source: [Point2(0, 0), Point2(1, 1)],
            displacement: [Point2(0, 0), Point2(0, 0)],
            smoothing: 0))
    }

    func testDuplicateControlPointsAreRejectedNotSilentlyWrong() {
        // Collinear/duplicate points make the polynomial block rank-deficient.
        // The lip contours deliberately avoid this by excluding shared corners.
        let control = [Point2(5, 5), Point2(5, 5), Point2(5, 5), Point2(5, 5)]
        let displacement = [Point2](repeating: Point2(1, 1), count: 4)
        XCTAssertThrowsError(try ThinPlateSpline.solve(source: control,
                                                       displacement: displacement,
                                                       smoothing: 0))
    }

    func testKernelHasNoSingularityAtZero() {
        XCTAssertEqual(ThinPlateSpline.kernel(0), 0)
        XCTAssertEqual(ThinPlateSpline.kernel(1), 0, accuracy: 1e-12)   // r=1 -> log(1)=0
        XCTAssertGreaterThan(ThinPlateSpline.kernel(4), 0)
    }

    func testEvaluateGridMatchesPointwiseEvaluation() throws {
        let control = (0..<9).map { Point2(Double($0 % 3) * 40, Double($0 / 3) * 40) }
        let displacement = (0..<9).map { Point2(Double($0) * 0.5, Double(8 - $0) * 0.25) }
        let spline = try ThinPlateSpline.solve(source: control,
                                               displacement: displacement,
                                               smoothing: 1.0)
        let step = 6
        let grid = spline.evaluateGrid(width: 60, height: 48, step: step)
        XCTAssertEqual(grid.dx.width, 10)
        XCTAssertEqual(grid.dx.height, 8)
        for row in 0..<grid.dx.height {
            for column in 0..<grid.dx.width {
                let expected = spline.evaluate(Point2(Double(column * step), Double(row * step)))
                XCTAssertEqual(Double(grid.dx[column, row]), expected.x, accuracy: 1e-4)
                XCTAssertEqual(Double(grid.dy[column, row]), expected.y, accuracy: 1e-4)
            }
        }
    }
}

/// The dense solver underneath the spline.
final class LinearSolveTests: XCTestCase {

    func testSolvesASmallSystem() throws {
        // [2 1; 1 3] x = [5; 10]  ->  x = [1; 3]
        var matrix: [Double] = [2, 1, 1, 3]
        var rhs: [Double] = [5, 10]
        try solveInPlace(&matrix, &rhs, size: 2, rightHandSides: 1)
        XCTAssertEqual(rhs[0], 1, accuracy: 1e-12)
        XCTAssertEqual(rhs[1], 3, accuracy: 1e-12)
    }

    func testSolvesMultipleRightHandSidesTogether() throws {
        var matrix: [Double] = [4, 0, 0, 5]
        var rhs: [Double] = [8, 4, 10, 15]   // row-major, 2 columns
        try solveInPlace(&matrix, &rhs, size: 2, rightHandSides: 2)
        XCTAssertEqual(rhs[0], 2, accuracy: 1e-12)
        XCTAssertEqual(rhs[1], 1, accuracy: 1e-12)
        XCTAssertEqual(rhs[2], 2, accuracy: 1e-12)
        XCTAssertEqual(rhs[3], 3, accuracy: 1e-12)
    }

    func testRequiresPivotingToSucceed() throws {
        // A zero leading pivot: only partial pivoting gets through this.
        var matrix: [Double] = [0, 1, 1, 0]
        var rhs: [Double] = [3, 7]
        try solveInPlace(&matrix, &rhs, size: 2, rightHandSides: 1)
        XCTAssertEqual(rhs[0], 7, accuracy: 1e-12)
        XCTAssertEqual(rhs[1], 3, accuracy: 1e-12)
    }

    func testSingularSystemThrows() {
        var matrix: [Double] = [1, 2, 2, 4]
        var rhs: [Double] = [1, 2]
        XCTAssertThrowsError(try solveInPlace(&matrix, &rhs, size: 2, rightHandSides: 1))
    }
}
