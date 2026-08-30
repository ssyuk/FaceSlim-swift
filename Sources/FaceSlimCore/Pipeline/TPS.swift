// TPS.swift — the thin-plate-spline warp solve.
//
// The Python has two paths that disagree numerically:
//   * CPU: `scipy.interpolate.RBFInterpolator(kernel='thin_plate_spline')`,
//     solved separately for dx and dy.
//   * GPU: a hand-rolled torch solve with an explicit ridge term.
//
// This port implements one CPU reference that matches SciPy, because SciPy is
// what the pinned build actually runs on any machine without CUDA — which
// includes every Mac. The Metal path added later is held to this same result.
//
// SciPy's formulation, for control points p_i and values d_i:
//
//     f(x) = sum_i w_i * phi(|x - p_i|) + P(x)
//     phi(r) = r^2 * log(r)                (thin plate spline, 2-D)
//     P      = a linear polynomial (degree 1) in x and y
//
// with the coefficients from the saddle-point system
//
//     [ K + s*I   P ] [ w ]   [ d ]
//     [ P^T       0 ] [ a ] = [ 0 ]
//
// where s is the smoothing parameter. Note SciPy adds smoothing to the diagonal
// of K, which is a ridge on the interpolation residual, not on the polynomial.

import Foundation

public struct Point2: Equatable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public static func - (lhs: Point2, rhs: Point2) -> Point2 {
        return Point2(lhs.x - rhs.x, lhs.y - rhs.y)
    }

    public static func + (lhs: Point2, rhs: Point2) -> Point2 {
        return Point2(lhs.x + rhs.x, lhs.y + rhs.y)
    }

    public static func * (lhs: Point2, rhs: Double) -> Point2 {
        return Point2(lhs.x * rhs, lhs.y * rhs)
    }

    public var norm: Double {
        return (x * x + y * y).squareRoot()
    }
}

public enum TPSError: Error {
    case singularSystem
    case tooFewControlPoints
}

/// A solved 2-D thin-plate spline: one set of coefficients per output axis.
public struct ThinPlateSpline {

    public let controlPoints: [Point2]
    /// Non-linear weights, one per control point, per axis.
    public let weightsX: [Double]
    public let weightsY: [Double]
    /// Affine tail `[constant, xCoefficient, yCoefficient]`, per axis.
    public let affineX: [Double]
    public let affineY: [Double]

    /// SciPy's `thin_plate_spline` kernel: `r^2 * log(r)`, with the removable
    /// singularity at r = 0 defined to be 0.
    @inline(__always)
    public static func kernel(_ distanceSquared: Double) -> Double {
        if distanceSquared <= 0 { return 0 }
        // r^2 * log(r) == 0.5 * r^2 * log(r^2)
        return 0.5 * distanceSquared * Foundation.log(distanceSquared)
    }

    /// Solves for the displacement field defined by `source -> target`.
    ///
    /// `smoothing` is SciPy's parameter; the pipeline passes
    /// `max(0.1, smoothing_slider / 100 * 50)`.
    public static func solve(source: [Point2],
                             displacement: [Point2],
                             smoothing: Double) throws -> ThinPlateSpline {
        let n = source.count
        guard n >= 3, displacement.count == n else {
            throw TPSError.tooFewControlPoints
        }

        let size = n + 3
        // Augmented system, solved once with two right-hand sides.
        var matrix = [Double](repeating: 0, count: size * size)
        var rhs = [Double](repeating: 0, count: size * 2)

        for i in 0..<n {
            for j in 0..<n {
                let dx = source[i].x - source[j].x
                let dy = source[i].y - source[j].y
                matrix[i * size + j] = kernel(dx * dx + dy * dy)
            }
            // Ridge on the diagonal — SciPy's `smoothing`.
            matrix[i * size + i] += smoothing

            // Polynomial block P = [1, x, y].
            matrix[i * size + n] = 1
            matrix[i * size + n + 1] = source[i].x
            matrix[i * size + n + 2] = source[i].y

            // P^T block.
            matrix[n * size + i] = 1
            matrix[(n + 1) * size + i] = source[i].x
            matrix[(n + 2) * size + i] = source[i].y

            rhs[i * 2] = displacement[i].x
            rhs[i * 2 + 1] = displacement[i].y
        }

        try solveInPlace(&matrix, &rhs, size: size, rightHandSides: 2)

        var weightsX = [Double](repeating: 0, count: n)
        var weightsY = [Double](repeating: 0, count: n)
        for i in 0..<n {
            weightsX[i] = rhs[i * 2]
            weightsY[i] = rhs[i * 2 + 1]
        }
        let affineX = [rhs[n * 2], rhs[(n + 1) * 2], rhs[(n + 2) * 2]]
        let affineY = [rhs[n * 2 + 1], rhs[(n + 1) * 2 + 1], rhs[(n + 2) * 2 + 1]]

        return ThinPlateSpline(controlPoints: source,
                               weightsX: weightsX,
                               weightsY: weightsY,
                               affineX: affineX,
                               affineY: affineY)
    }

    /// Evaluates the spline at one point.
    public func evaluate(_ point: Point2) -> Point2 {
        var dx = affineX[0] + affineX[1] * point.x + affineX[2] * point.y
        var dy = affineY[0] + affineY[1] * point.x + affineY[2] * point.y
        for index in controlPoints.indices {
            let ux = point.x - controlPoints[index].x
            let uy = point.y - controlPoints[index].y
            let phi = ThinPlateSpline.kernel(ux * ux + uy * uy)
            if phi == 0 { continue }
            dx += weightsX[index] * phi
            dy += weightsY[index] * phi
        }
        return Point2(dx, dy)
    }

    /// Evaluates on a coarse lattice, mirroring `np.mgrid[0:h:sc, 0:w:sc]`
    /// followed by `np.column_stack([gx.ravel(), gy.ravel()])`.
    ///
    /// Returns the dx and dy planes at lattice resolution.
    public func evaluateGrid(width: Int, height: Int, step: Int) -> (dx: FloatImage, dy: FloatImage) {
        let gridWidth = max(1, (width + step - 1) / step)
        let gridHeight = max(1, (height + step - 1) / step)
        var dx = FloatImage(width: gridWidth, height: gridHeight)
        var dy = FloatImage(width: gridWidth, height: gridHeight)
        for row in 0..<gridHeight {
            let y = Double(row * step)
            for column in 0..<gridWidth {
                let value = evaluate(Point2(Double(column * step), y))
                dx[column, row] = Float(value.x)
                dy[column, row] = Float(value.y)
            }
        }
        return (dx, dy)
    }
}

// MARK: - Dense linear solve

/// Gaussian elimination with partial pivoting, `rightHandSides` columns solved
/// together. `matrix` is row-major `size x size`; `rhs` is row-major
/// `size x rightHandSides` and is overwritten with the solution.
///
/// Control-point counts here are ~60-140, so a dense direct solve is the right
/// tool; it is also what makes the result reproducible across platforms, which
/// an iterative solver would not be.
func solveInPlace(_ matrix: inout [Double],
                  _ rhs: inout [Double],
                  size: Int,
                  rightHandSides: Int) throws {
    for column in 0..<size {
        // Pivot on the largest magnitude in this column.
        var pivotRow = column
        var pivotValue = abs(matrix[column * size + column])
        for row in (column + 1)..<size {
            let candidate = abs(matrix[row * size + column])
            if candidate > pivotValue {
                pivotValue = candidate
                pivotRow = row
            }
        }
        if pivotValue < 1e-12 {
            throw TPSError.singularSystem
        }
        if pivotRow != column {
            for k in 0..<size {
                matrix.swapAt(column * size + k, pivotRow * size + k)
            }
            for k in 0..<rightHandSides {
                rhs.swapAt(column * rightHandSides + k, pivotRow * rightHandSides + k)
            }
        }

        let pivot = matrix[column * size + column]
        for row in (column + 1)..<size {
            let factor = matrix[row * size + column] / pivot
            if factor == 0 { continue }
            matrix[row * size + column] = 0
            for k in (column + 1)..<size {
                matrix[row * size + k] -= factor * matrix[column * size + k]
            }
            for k in 0..<rightHandSides {
                rhs[row * rightHandSides + k] -= factor * rhs[column * rightHandSides + k]
            }
        }
    }

    // Back substitution.
    for column in stride(from: size - 1, through: 0, by: -1) {
        let pivot = matrix[column * size + column]
        for k in 0..<rightHandSides {
            var total = rhs[column * rightHandSides + k]
            for j in (column + 1)..<size {
                total -= matrix[column * size + j] * rhs[j * rightHandSides + k]
            }
            rhs[column * rightHandSides + k] = total / pivot
        }
    }
}
