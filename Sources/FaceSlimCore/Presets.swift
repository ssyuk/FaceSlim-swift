// Presets.swift — 1:1 port of BUILT_IN_PRESETS, PresetManager, and
// ParamHistory from faceslim/pipeline.py.

import Foundation

/// `BUILT_IN_PRESETS`.
///
/// Two orders matter and both are preserved by storing ordered pairs rather
/// than dictionaries: the preset order (which `--list-presets` prints and the
/// Presets tab lays out) and the order of keys *within* a preset, which
/// `--list-presets` also prints. Python gets both from dict insertion order;
/// Swift dictionaries have none, so sorting here would silently change the
/// documented CLI output.
public let builtInPresetsOrdered: [(name: String, values: [(key: String, value: Int)])] = [
    ("Subtle",      [("jaw", 15), ("cheeks", 10), ("chin", 5),
                     ("face_width", 10), ("forehead", 0), ("nose", 0)]),
    ("Moderate",    [("jaw", 35), ("cheeks", 25), ("chin", 15),
                     ("face_width", 20), ("forehead", 0), ("nose", 0)]),
    ("Strong",      [("jaw", 60), ("cheeks", 45), ("chin", 30),
                     ("face_width", 35), ("forehead", 0), ("nose", 0)]),
    ("V-Shape",     [("jaw", 70), ("cheeks", 20), ("chin", 40),
                     ("face_width", 15), ("forehead", 0), ("nose", 0)]),
    ("Oval",        [("jaw", 40), ("cheeks", 35), ("chin", 20),
                     ("face_width", 30), ("forehead", 10), ("nose", 0)]),
    ("Slim Nose",   [("jaw", 0), ("cheeks", 0), ("chin", 0),
                     ("face_width", 0), ("forehead", 0), ("nose", 50)]),
    ("Full Sculpt", [("jaw", 50), ("cheeks", 40), ("chin", 25),
                     ("face_width", 25), ("forehead", 15), ("nose", 30)]),
    ("Beauty",      [("skin_smooth", 40), ("skin_tone_even", 25), ("teeth_whiten", 20),
                     ("eye_sharpen", 30), ("lip_color", 20)]),
    ("Glamour",     [("jaw", 30), ("cheeks", 20), ("nose", 20), ("eye_enlarge", 25),
                     ("lip_plump", 20), ("skin_smooth", 50), ("teeth_whiten", 30),
                     ("eye_sharpen", 35), ("lip_color", 30)])
]

public let builtInPresets: [String: [String: Int]] = {
    var table: [String: [String: Int]] = [:]
    for entry in builtInPresetsOrdered {
        var values: [String: Int] = [:]
        for pair in entry.values { values[pair.key] = pair.value }
        table[entry.name] = values
    }
    return table
}()

/// Port of `resolve_preset`. An empty name yields no overrides; an unknown name
/// raises, exactly like the Python `ValueError`.
public func resolvePreset(_ name: String?) throws -> [String: Int] {
    guard let name = name, !name.isEmpty else { return [:] }
    if let builtIn = builtInPresets[name] {
        return builtIn
    }
    let custom = PresetManager.listCustom()
    if let match = custom[name] {
        return match
    }
    throw FaceSlimError.unknownPreset(name)
}

// MARK: - Custom preset storage

public enum PresetManager {

    /// Port of the `os.path.basename(name).replace('..', '_').strip('. ')`
    /// sanitisation, which keeps a preset name from escaping PRESETS_DIR.
    public static func safeName(_ name: String) -> String {
        var candidate = PathUtil.basename(name).replacingOccurrences(of: "..", with: "_")
        while let first = candidate.first, first == "." || first == " " {
            candidate.removeFirst()
        }
        while let last = candidate.last, last == "." || last == " " {
            candidate.removeLast()
        }
        return candidate
    }

    /// `PresetManager.list_custom` — every *.json in PRESETS_DIR, keyed by stem.
    /// Unreadable files are skipped silently, as in Python.
    public static func listCustom() -> [String: [String: Int]] {
        var presets: [String: [String: Int]] = [:]
        for entry in PathUtil.listDirectory(Runtime.presetsDir) where PathUtil.ext(entry) == ".json" {
            let path = PathUtil.join(Runtime.presetsDir, entry)
            guard let data = FileManager.default.contents(atPath: path),
                  let object = try? JSONSerialization.jsonObject(with: data),
                  let dictionary = object as? [String: Any] else {
                continue
            }
            var values: [String: Int] = [:]
            for (key, value) in dictionary {
                if let number = value as? NSNumber, String(cString: number.objCType) != "c" {
                    values[key] = number.intValue
                }
            }
            presets[PathUtil.stem(entry)] = values
        }
        return presets
    }

    /// `PresetManager.save` — returns the written path, or nil if the
    /// sanitised name was empty.
    @discardableResult
    public static func save(name: String, params: Params) -> String? {
        let safe = safeName(name)
        if safe.isEmpty { return nil }
        let path = PathUtil.join(Runtime.presetsDir, "\(safe).json")

        var object: [String: Any] = [:]
        for (key, value) in params.ints { object[key] = value }
        object["post_stage_model"] = params.postStageModel

        guard let data = try? JSONSerialization.data(
            withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        PathUtil.makeDirectories(Runtime.presetsDir)
        guard (try? data.write(to: URL(fileURLWithPath: path))) != nil else { return nil }
        return path
    }

    /// `PresetManager.delete`
    @discardableResult
    public static func delete(name: String) -> Bool {
        let safe = safeName(name)
        if safe.isEmpty { return false }
        let path = PathUtil.join(Runtime.presetsDir, "\(safe).json")
        if PathUtil.exists(path) {
            PathUtil.removeQuietly(path)
            return true
        }
        return false
    }

    /// `PresetManager.export_all` — `{"built_in": ..., "custom": ...}`
    @discardableResult
    public static func exportAll(to filepath: String) -> Bool {
        var builtIn: [String: Any] = [:]
        for entry in builtInPresetsOrdered { builtIn[entry.name] = entry.values }
        var custom: [String: Any] = [:]
        for (name, values) in listCustom() { custom[name] = values }
        let payload: [String: Any] = ["built_in": builtIn, "custom": custom]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return false
        }
        return (try? data.write(to: URL(fileURLWithPath: filepath))) != nil
    }

    /// `PresetManager.import_presets` — returns the number imported.
    @discardableResult
    public static func importPresets(from filepath: String) -> Int {
        guard let data = FileManager.default.contents(atPath: filepath),
              let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let custom = root["custom"] as? [String: Any] else {
            return 0
        }
        var imported = 0
        for (name, rawValues) in custom {
            guard let values = rawValues as? [String: Any] else { continue }
            var params = Params()
            for (key, value) in values {
                if key == "post_stage_model", let text = value as? String {
                    params.postStageModel = postStageModelKey(text)
                } else if let number = value as? NSNumber, String(cString: number.objCType) != "c" {
                    params[key] = number.intValue
                }
            }
            if save(name: name, params: params) != nil {
                imported += 1
            }
        }
        return imported
    }
}

// MARK: - Undo / redo

/// Port of `ParamHistory`. 50 levels, trims the redo tail on a new push, and
/// honours freeze/unfreeze so bulk parameter sets record one entry rather than
/// one per slider.
public struct ParamHistory {

    private var stack: [Params] = []
    private var position: Int = -1
    private let maximum: Int
    private var frozen = false

    public init(maxSize: Int = 50) {
        self.maximum = maxSize
    }

    public mutating func push(_ params: Params) {
        if frozen { return }
        // Drop any redo states beyond the cursor.
        if position + 1 < stack.count {
            stack.removeSubrange((position + 1)...)
        }
        stack.append(params)
        if stack.count > maximum {
            stack.removeFirst()
        }
        position = stack.count - 1
    }

    public mutating func undo() -> Params? {
        guard position > 0 else { return nil }
        position -= 1
        return stack[position]
    }

    public mutating func redo() -> Params? {
        guard position < stack.count - 1 else { return nil }
        position += 1
        return stack[position]
    }

    public mutating func freeze() { frozen = true }
    public mutating func unfreeze() { frozen = false }

    public var canUndo: Bool { return position > 0 }
    public var canRedo: Bool { return position < stack.count - 1 }
    public var count: Int { return stack.count }
}
