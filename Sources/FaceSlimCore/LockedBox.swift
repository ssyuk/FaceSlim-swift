// LockedBox.swift — a mutex-guarded reference cell.
//
// The Python code reaches for `threading.Lock` in two places (VideoThread's
// seek request and BatchThread's per-job cancellation set). Swift needs the
// same tool, plus a way to carry a value out of a URLSession completion
// handler without tripping strict concurrency checking.

import Foundation

public final class LockedBox<Value>: @unchecked Sendable {

    private let lock = NSLock()
    private var storage: Value

    public init(_ value: Value) {
        self.storage = value
    }

    public var value: Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }

    /// Read-modify-write under a single acquisition.
    @discardableResult
    public func withLock<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&storage)
    }

    /// Returns the current value and replaces it, like `VideoThread._take_seek`.
    public func take(replacingWith replacement: Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        let current = storage
        storage = replacement
        return current
    }
}
