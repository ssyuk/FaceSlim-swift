import XCTest
import Foundation
@testable import FaceSlimCore

/// Loads the JSON dumps produced by `tools/gen_golden_fixtures.py`, which
/// capture real OpenCV / SciPy output. These are the reference the hand-written
/// Swift imaging primitives are measured against.
enum GoldenFixtures {

    static func load(_ name: String) throws -> [String: Any] {
        // SwiftPM copies the Fixtures directory into the test bundle. Fall back
        // to the source tree so the fixtures can also be regenerated and used
        // without a rebuild.
        var candidates: [String] = []
        if let resource = Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil) {
            candidates.append(resource.path)
        }
        if let resourceRoot = Bundle.module.resourceURL {
            candidates.append(resourceRoot.appendingPathComponent("Fixtures/\(name)").path)
        }
        candidates.append("Tests/FaceSlimCoreTests/Fixtures/\(name)")

        for path in candidates where FileManager.default.fileExists(atPath: path) {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw FixtureError.malformed(name)
            }
            return object
        }
        throw FixtureError.missing(name, candidates)
    }

    enum FixtureError: Error, CustomStringConvertible {
        case missing(String, [String])
        case malformed(String)

        var description: String {
            switch self {
            case .missing(let name, let tried):
                return "fixture \(name) not found; tried: \(tried.joined(separator: ", "))"
            case .malformed(let name):
                return "fixture \(name) is malformed"
            }
        }
    }

    static func bytes(_ object: Any?) throws -> [UInt8] {
        guard let array = object as? [Any] else { throw FixtureError.malformed("expected array") }
        return array.map { UInt8(clamping: ($0 as? NSNumber)?.intValue ?? 0) }
    }

    static func floats(_ object: Any?) throws -> [Float] {
        guard let array = object as? [Any] else { throw FixtureError.malformed("expected array") }
        return array.map { ($0 as? NSNumber)?.floatValue ?? 0 }
    }

    static func doubles(_ object: Any?) throws -> [Double] {
        guard let array = object as? [Any] else { throw FixtureError.malformed("expected array") }
        return array.map { ($0 as? NSNumber)?.doubleValue ?? 0 }
    }

    static func image(_ object: Any?, width: Int, height: Int) throws -> Image {
        return Image(width: width, height: height, data: try bytes(object))
    }

    static func floatImage(_ object: Any?, width: Int, height: Int) throws -> FloatImage {
        return FloatImage(width: width, height: height, data: try floats(object))
    }
}

// MARK: - Comparison helpers

/// Reports the worst absolute deviation and how many samples exceed `tolerance`.
struct ByteDeviation: CustomStringConvertible {
    var maximum: Int = 0
    var exceeding: Int = 0
    var total: Int = 0
    var firstIndex: Int = -1
    var firstActual: Int = 0
    var firstExpected: Int = 0

    var description: String {
        return "max=\(maximum) exceeding=\(exceeding)/\(total)"
            + (firstIndex >= 0 ? " first@\(firstIndex) actual=\(firstActual) expected=\(firstExpected)" : "")
    }
}

func compareBytes(_ actual: [UInt8], _ expected: [UInt8], tolerance: Int) -> ByteDeviation {
    var deviation = ByteDeviation()
    deviation.total = expected.count
    guard actual.count == expected.count else {
        deviation.maximum = 255
        deviation.exceeding = expected.count
        return deviation
    }
    for index in expected.indices {
        let delta = abs(Int(actual[index]) - Int(expected[index]))
        if delta > deviation.maximum { deviation.maximum = delta }
        if delta > tolerance {
            deviation.exceeding += 1
            if deviation.firstIndex < 0 {
                deviation.firstIndex = index
                deviation.firstActual = Int(actual[index])
                deviation.firstExpected = Int(expected[index])
            }
        }
    }
    return deviation
}

func assertBytesMatch(_ actual: [UInt8],
                      _ expected: [UInt8],
                      tolerance: Int = 0,
                      _ label: String,
                      file: StaticString = #filePath,
                      line: UInt = #line) {
    let deviation = compareBytes(actual, expected, tolerance: tolerance)
    XCTAssertEqual(actual.count, expected.count, "\(label): length", file: file, line: line)
    XCTAssertEqual(deviation.exceeding, 0,
                   "\(label): \(deviation) (tolerance \(tolerance))",
                   file: file, line: line)
}

func assertFloatsMatch(_ actual: [Float],
                       _ expected: [Float],
                       tolerance: Float,
                       _ label: String,
                       file: StaticString = #filePath,
                       line: UInt = #line) {
    XCTAssertEqual(actual.count, expected.count, "\(label): length", file: file, line: line)
    guard actual.count == expected.count else { return }
    var worst: Float = 0
    var worstIndex = -1
    for index in expected.indices {
        let delta = abs(actual[index] - expected[index])
        if delta > worst {
            worst = delta
            worstIndex = index
        }
    }
    XCTAssertLessThanOrEqual(
        worst, tolerance,
        "\(label): worst deviation \(worst) at \(worstIndex) exceeds \(tolerance)",
        file: file, line: line)
}
