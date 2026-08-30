// I18n.swift — 1:1 port of faceslim/i18n.py
//
// Localization helpers for FaceSlim UI and CLI strings.

import Foundation

public enum I18n {

    public static let translations: [String: [String: String]] = [
        "en": [:]
    ]

    private static var currentLocaleValue: String = {
        let raw = ProcessInfo.processInfo.environment["FACESLIM_LOCALE"] ?? "en"
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? "en" : trimmed
    }()

    public static func setLocale(_ locale: String?) {
        let trimmed = (locale ?? "en").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        currentLocaleValue = trimmed.isEmpty ? "en" : trimmed
    }

    public static func currentLocale() -> String {
        return currentLocaleValue
    }

    public static func pseudoLocalize(_ text: String) -> String {
        return "[!! \(text) !!]"
    }

    /// Port of `tr`.
    public static func tr(_ text: String) -> String {
        if currentLocaleValue == "pseudo" || currentLocaleValue == "qps" {
            return pseudoLocalize(text)
        }
        let table = translations[currentLocaleValue] ?? translations["en"]!
        return table[text] ?? text
    }

    /// Port of `MAIN_UI_TEXT_LIMITS`.
    public static let mainUITextLimits: [String: Int] = [
        "Webcam": 24,
        "Load File": 26,
        "Stop": 20,
        "Undo": 20,
        "Redo": 20,
        "A/B Compare": 30,
        "Virtual Cam": 30,
        "Refresh Models": 34,
        "Redownload": 30,
        "Post-Stage:": 30,
        "Parser Model:": 34,
        "ONNX Provider:": 34,
        "Benchmark": 30,
        "Export Video": 32,
        "Cancel Export": 34,
        "Save Screenshot": 36,
        "Before/After GIF": 38
    ]

    public struct OverflowEntry: Equatable {
        public let text: String
        public let localized: String
        public let limit: Int

        public init(text: String, localized: String, limit: Int) {
            self.text = text
            self.localized = localized
            self.limit = limit
        }
    }

    /// Port of `pseudo_locale_overflow_report`.
    public static func pseudoLocaleOverflowReport(textLimits: [String: Int]? = nil) -> [OverflowEntry] {
        let limits = textLimits ?? mainUITextLimits
        var report: [OverflowEntry] = []
        for text in limits.keys.sorted() {
            let limit = limits[text]!
            let localized = pseudoLocalize(text)
            if localized.count > limit {
                report.append(OverflowEntry(text: text, localized: localized, limit: limit))
            }
        }
        return report
    }
}

/// Free function so call sites read like the Python `tr(...)`.
public func tr(_ text: String) -> String {
    return I18n.tr(text)
}
