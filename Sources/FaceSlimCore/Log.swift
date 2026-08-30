// Log.swift — stdout diagnostics.
//
// The Python modules report progress with bare `print(...)` calls (model
// downloads, provider selection, per-face warp failures). Routing them through
// one sink keeps that behaviour while letting tests capture the output instead
// of polluting the test log.

import Foundation

public enum FaceSlimLog {

    /// Defaults to `print`. Tests swap this to collect lines.
    public static var sink: (String) -> Void = { message in
        print(message)
    }

    public static func write(_ message: String) {
        sink(message)
    }

    /// Runs `body` with output captured, then restores the previous sink.
    /// Returns everything written during the call.
    @discardableResult
    public static func capturing<T>(_ body: () throws -> T) rethrows -> (value: T, lines: [String]) {
        var collected: [String] = []
        let previous = sink
        sink = { message in collected.append(message) }
        defer { sink = previous }
        let value = try body()
        return (value, collected)
    }
}
