// Runtime.swift — 1:1 port of faceslim/runtime.py
//
// Runtime paths, version, and diagnostics for FaceSlim.

import Foundation

/// Minimal JSON tree used for render-log context payloads.
///
/// Python writes `json.dumps(record, ensure_ascii=True, sort_keys=True)`; this
/// enum plus `JSONSerialization` with `.sortedKeys` reproduces that shape.
public enum JSONValue: Equatable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    public var foundationObject: Any {
        switch self {
        case .string(let value):
            return value
        case .int(let value):
            return NSNumber(value: value)
        case .double(let value):
            return value.isFinite ? NSNumber(value: value) : NSNull()
        case .bool(let value):
            return NSNumber(value: value)
        case .null:
            return NSNull()
        case .array(let values):
            return values.map { $0.foundationObject }
        case .object(let values):
            var result: [String: Any] = [:]
            for (key, value) in values {
                result[key] = value.foundationObject
            }
            return result
        }
    }

    /// Builds a `JSONValue` from a parsed `JSONSerialization` object.
    public static func from(_ object: Any) -> JSONValue {
        switch object {
        case let value as String:
            return .string(value)
        case let value as NSNumber:
            // JSONSerialization boxes booleans as NSNumber on both Darwin and
            // swift-corelibs-foundation. `objCType` is the one discriminator
            // available on both: booleans report "c". (Int8 also reports "c",
            // but JSON never produces one.) CFBooleanGetTypeID is Darwin-only.
            if String(cString: value.objCType) == "c" {
                return .bool(value.boolValue)
            }
            let doubleValue = value.doubleValue
            if doubleValue == doubleValue.rounded(), abs(doubleValue) < 9.2e18 {
                return .int(value.intValue)
            }
            return .double(doubleValue)
        case let value as [Any]:
            return .array(value.map { JSONValue.from($0) })
        case let value as [String: Any]:
            var result: [String: JSONValue] = [:]
            for (key, element) in value {
                result[key] = JSONValue.from(element)
            }
            return .object(result)
        default:
            return .null
        }
    }

    // Convenience accessors mirroring `dict.get(...)` use sites in the Python code.
    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let value): return value
        case .double(let value): return Int(value)
        case .bool(let value): return value ? 1 : 0
        case .string(let value): return Int(value)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        switch self {
        case .bool(let value): return value
        case .int(let value): return value != 0
        default: return nil
        }
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

public enum Runtime {

    // ── Version ───────────────────────────────────────────────────────────
    public static let version = "1.28.0"

    // ── Paths ─────────────────────────────────────────────────────────────

    /// Directory containing the running executable (the Python `APP_DIR`).
    public static let appDir: String = {
        if let override = ProcessInfo.processInfo.environment["FACESLIM_APP_DIR"], !override.isEmpty {
            return override
        }
        return Bundle.main.bundlePath
    }()

    /// `%APPDATA%/.faceslim` on Windows, `~/.faceslim` everywhere else —
    /// exactly what `os.environ.get('APPDATA', os.path.expanduser('~'))` yields.
    public static let configDir: String = {
        let base = ProcessInfo.processInfo.environment["APPDATA"] ?? NSHomeDirectory()
        return PathUtil.join(base, ".faceslim")
    }()

    public static let presetsDir: String = PathUtil.join(configDir, "presets")

    /// True when FaceSlim runs from inside a bundle (`.app`, `.fxplug`, `.plugin`).
    /// This is the Swift equivalent of PyInstaller's `sys.frozen`: a bundled
    /// payload must not write models next to a read-only executable.
    public static let isBundled: Bool = {
        let ext = PathUtil.ext(Bundle.main.bundlePath)
        return ext == ".app" || ext == ".fxplug" || ext == ".plugin"
            || ext == ".bundle" || ext == ".framework"
    }()

    /// Where model artifacts are cached. Mutable for the same reason
    /// `renderLogPath` is: tests redirect it so they never hash — or worse,
    /// download — a real multi-megabyte model.
    public static var modelDir: String = {
        if let override = ProcessInfo.processInfo.environment["FACESLIM_MODEL_DIR"], !override.isEmpty {
            return override
        }
        return isBundled ? PathUtil.join(configDir, "models") : appDir
    }()

    /// Mutable so tests can redirect it, matching the Python tests that swap
    /// `runtime_module.RENDER_LOG_PATH`.
    public static var renderLogPath: String = PathUtil.join(appDir, "render.log")

    public static let crashLogPath: String = PathUtil.join(appDir, "crash.log")

    public static let iptcDigitalSourceType =
        "http://cv.iptc.org/newscodes/digitalsourcetype/algorithmicallyEnhanced"

    // ── Supported media ───────────────────────────────────────────────────
    public static let imageExts: Set<String> = [".jpg", ".jpeg", ".png", ".bmp", ".tiff", ".tif", ".webp"]
    public static let videoExts: Set<String> = [".mp4", ".avi", ".mov", ".mkv", ".webm", ".wmv", ".flv", ".m4v"]
    public static var mediaExts: Set<String> { imageExts.union(videoExts) }

    /// Creates the config directories. Mirrors the `os.makedirs` calls that run
    /// at import time in `runtime.py`.
    public static func makeDirectories() {
        PathUtil.makeDirectories(presetsDir)
        PathUtil.makeDirectories(modelDir)
    }

    private static var didBootstrap = false

    /// Mirrors the import-time side effects of `runtime.py`
    /// (`os.makedirs(...)` plus `sys.excepthook = exception_handler`).
    public static func bootstrap() {
        if didBootstrap { return }
        didBootstrap = true
        makeDirectories()
        installCrashHandler()
    }

    // ── Crash handler ─────────────────────────────────────────────────────

    /// Port of `exception_handler`: append the failure to `crash.log` and print
    /// it. Process termination is left to the caller so library use is safe.
    public static func recordCrash(_ message: String) {
        let stamp = timestamp(format: "yyyy-MM-dd HH:mm:ss", utc: false)
        let bar = String(repeating: "=", count: 60)
        let text = "\n\(bar)\n\(stamp)\n\(bar)\n\(message)\n"
        appendToFile(path: crashLogPath, text: text)
        FileHandle.standardError.write(Data("CRASH: \(message)\n".utf8))
    }

    private static func installCrashHandler() {
        #if canImport(ObjectiveC)
        NSSetUncaughtExceptionHandler { exception in
            let reason = exception.reason ?? "<no reason>"
            let stack = exception.callStackSymbols.joined(separator: "\n")
            Runtime.recordCrash("\(exception.name.rawValue): \(reason)\n\(stack)")
        }
        #endif
    }

    // ── Process output ────────────────────────────────────────────────────

    /// Port of `_decode_process_output`.
    public static func decodeProcessOutput(_ data: Data?) -> String {
        guard let data = data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    // ── Render log ────────────────────────────────────────────────────────

    /// Port of `log_render_event`. Returns the log path, like the Python version.
    @discardableResult
    public static func logRenderEvent(kind: String,
                                      message: String,
                                      context: [String: JSONValue] = [:],
                                      excText: String? = nil) -> String {
        var record: [String: JSONValue] = [
            "timestamp": .string(timestamp(format: "yyyy-MM-dd'T'HH:mm:ss'Z'", utc: true)),
            "version": .string(version),
            "kind": .string(kind),
            "message": .string(message),
            "context": .object(context)
        ]
        if let excText = excText {
            record["traceback"] = .string(excText)
        }
        let object = JSONValue.object(record).foundationObject
        var options: JSONSerialization.WritingOptions = [.sortedKeys]
        if #available(macOS 10.15, iOS 13.0, *) {
            options.insert(.withoutEscapingSlashes)
        }
        if let data = try? JSONSerialization.data(withJSONObject: object, options: options) {
            appendToFile(path: renderLogPath, text: String(decoding: data, as: UTF8.self) + "\n")
        }
        return renderLogPath
    }

    // ── Helpers ───────────────────────────────────────────────────────────

    public static func timestamp(format: String, utc: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        formatter.timeZone = utc ? TimeZone(secondsFromGMT: 0) : TimeZone.current
        return formatter.string(from: Date())
    }

    static func appendToFile(path: String, text: String) {
        let data = Data(text.utf8)
        let manager = FileManager.default
        let directory = PathUtil.dirname(path)
        if !directory.isEmpty {
            PathUtil.makeDirectories(directory)
        }
        if manager.fileExists(atPath: path) {
            guard let handle = FileHandle(forWritingAtPath: path) else { return }
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            _ = manager.createFile(atPath: path, contents: data)
        }
    }
}

// MARK: - posixpath-faithful path helpers
//
// Swift's `NSString` path APIs are unavailable on Linux (no ObjC bridging), and
// `URL(fileURLWithPath:)` silently absolutises relative paths, which would
// change `dirname("foo")` from "" to the cwd. These are hand-written to match
// CPython's `posixpath` exactly so the port keeps the original semantics.

public enum PathUtil {

    /// `os.path.split(p)` — (head, tail).
    public static func split(_ path: String) -> (head: String, tail: String) {
        guard let index = path.lastIndex(of: "/") else {
            return ("", path)
        }
        let tail = String(path[path.index(after: index)...])
        var head = String(path[..<index])
        // posixpath strips trailing slashes from head unless head is all slashes.
        if !head.isEmpty && !head.allSatisfy({ $0 == "/" }) {
            while head.count > 1 && head.hasSuffix("/") {
                head.removeLast()
            }
        } else if head.isEmpty {
            head = "/"
        }
        return (head, tail)
    }

    /// `os.path.basename`
    public static func basename(_ path: String) -> String {
        return split(path).tail
    }

    /// `os.path.dirname`
    public static func dirname(_ path: String) -> String {
        let head = split(path).head
        // posixpath.dirname("foo") == ""
        if head == "/" && !path.hasPrefix("/") { return "" }
        return head
    }

    /// `os.path.splitext(p)` — (root, ext). A leading dot is not an extension.
    public static func splitext(_ path: String) -> (root: String, ext: String) {
        let name = basename(path)
        // Find the last dot that is not part of a leading run of dots.
        guard let dotIndex = name.lastIndex(of: ".") else {
            return (path, "")
        }
        let beforeDot = name[..<dotIndex]
        if beforeDot.isEmpty || beforeDot.allSatisfy({ $0 == "." }) {
            return (path, "")
        }
        let extLength = name.distance(from: dotIndex, to: name.endIndex)
        let splitIndex = path.index(path.endIndex, offsetBy: -extLength)
        return (String(path[..<splitIndex]), String(path[splitIndex...]))
    }

    /// `os.path.splitext(path)[1].lower()` — includes the leading dot, or "".
    public static func ext(_ path: String) -> String {
        return splitext(path).ext.lowercased()
    }

    /// `os.path.splitext(os.path.basename(path))[0]`
    public static func stem(_ path: String) -> String {
        return splitext(basename(path)).root
    }

    /// `os.path.join` (two-component form, which is all the Python code uses).
    public static func join(_ base: String, _ component: String) -> String {
        if component.hasPrefix("/") { return component }
        if base.isEmpty { return component }
        if base.hasSuffix("/") { return base + component }
        return base + "/" + component
    }

    public static func join(_ base: String, _ components: String...) -> String {
        var result = base
        for component in components {
            result = join(result, component)
        }
        return result
    }

    public static func isAbsolute(_ path: String) -> Bool {
        return path.hasPrefix("/")
    }

    /// `os.path.normpath` — collapse duplicate separators, "." and "..".
    public static func normpath(_ path: String) -> String {
        if path.isEmpty { return "." }
        let isAbs = path.hasPrefix("/")
        // POSIX says a path starting with exactly two slashes may be treated
        // specially; CPython preserves it. Match that.
        let leadingSlashes = path.prefix(while: { $0 == "/" }).count
        var stack: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            let piece = String(component)
            if piece == "." { continue }
            if piece == ".." {
                if let last = stack.last, last != ".." {
                    stack.removeLast()
                } else if !isAbs {
                    stack.append("..")
                }
                continue
            }
            stack.append(piece)
        }
        var prefix = ""
        if isAbs {
            prefix = leadingSlashes == 2 ? "//" : "/"
        }
        let joined = stack.joined(separator: "/")
        if joined.isEmpty {
            return isAbs ? prefix : "."
        }
        return prefix + joined
    }

    /// `os.path.abspath`
    public static func abspath(_ path: String) -> String {
        if isAbsolute(path) {
            return normpath(path)
        }
        return normpath(join(FileManager.default.currentDirectoryPath, path))
    }

    // ── Filesystem ────────────────────────────────────────────────────────

    public static func exists(_ path: String) -> Bool {
        return FileManager.default.fileExists(atPath: path)
    }

    public static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        let found = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        return found && isDir.boolValue
    }

    public static func isFile(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        let found = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        return found && !isDir.boolValue
    }

    /// Port of `_safe_file_size` — nil instead of raising OSError.
    public static func fileSize(_ path: String) -> Int? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attributes[.size] as? NSNumber else {
            return nil
        }
        return size.intValue
    }

    /// `sorted(os.listdir(path))` — empty on failure, like the Python guards.
    public static func listDirectory(_ path: String) -> [String] {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            return []
        }
        return entries.sorted()
    }

    @discardableResult
    public static func makeDirectories(_ path: String) -> Bool {
        if path.isEmpty { return true }
        do {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            return true
        } catch {
            return false
        }
    }

    /// Port of `_remove_quietly`.
    public static func removeQuietly(_ path: String?) {
        guard let path = path, !path.isEmpty else { return }
        if FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    /// `shutil.disk_usage(_existing_parent(path)).free`
    public static func diskFreeBytes(_ path: String) -> Int? {
        let target = existingParent(path)
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: target),
              let free = attributes[.systemFreeSize] as? NSNumber else {
            return nil
        }
        return free.intValue
    }

    /// Port of `_existing_parent`.
    public static func existingParent(_ path: String?) -> String {
        let cwd = FileManager.default.currentDirectoryPath
        var target = abspath((path?.isEmpty == false) ? path! : ".")
        if isDirectory(target) {
            return target
        }
        target = dirname(target)
        if target.isEmpty {
            return cwd
        }
        while !target.isEmpty && !exists(target) {
            let parent = dirname(target)
            if parent == target { break }
            target = parent
        }
        return target.isEmpty ? cwd : target
    }
}
