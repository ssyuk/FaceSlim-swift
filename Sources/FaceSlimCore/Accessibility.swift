// Accessibility.swift — 1:1 port of the WCAG contrast machinery and the
// theme tokens from faceslim/ui.py.

import Foundation

/// The Catppuccin Mocha tokens from `DARK_STYLE`.
public enum Theme {
    public static let background = "#1e1e2e"      // base
    public static let mantle = "#181825"
    public static let crust = "#11111b"
    public static let surface0 = "#313244"
    public static let surface1 = "#45475a"
    public static let surface2 = "#585b70"
    public static let overlay0 = "#6c7086"
    public static let subtext = "#bac2de"
    public static let text = "#cdd6f4"
    public static let blue = "#89b4fa"
    public static let sapphire = "#74c7ec"
    public static let sky = "#89dceb"
    public static let green = "#a6e3a1"
    public static let teal = "#94e2d5"
    public static let yellow = "#f9e2af"
    public static let red = "#f38ba8"
    public static let maroon = "#eba0ac"
    public static let mauve = "#cba6f7"

    /// The QPalette role map applied in `cli.py`'s GUI branch.
    public static let paletteRoles: [(role: String, color: String)] = [
        ("Window", background),
        ("WindowText", text),
        ("Base", surface0),
        ("Text", text),
        ("Button", surface0),
        ("ButtonText", text),
        ("Highlight", blue),
        ("HighlightedText", background)
    ]
}

public struct ContrastPair {
    public let name: String
    public let foreground: String
    public let background: String
    public let minimum: Double
}

public struct ContrastResult {
    public let name: String
    public let foreground: String
    public let background: String
    public let minimum: Double
    public let ratio: Double

    public var passes: Bool { return ratio >= minimum }
}

public enum Accessibility {

    /// `ACCESSIBILITY_CONTRAST_PAIRS`
    public static let contrastPairs: [ContrastPair] = [
        ContrastPair(name: "Primary text on app background",
                     foreground: "#cdd6f4", background: "#1e1e2e", minimum: 4.5),
        ContrastPair(name: "Muted text on app background",
                     foreground: "#bac2de", background: "#1e1e2e", minimum: 4.5),
        ContrastPair(name: "Accent text on app background",
                     foreground: "#89b4fa", background: "#1e1e2e", minimum: 4.5),
        ContrastPair(name: "Primary button text",
                     foreground: "#1e1e2e", background: "#89b4fa", minimum: 4.5),
        ContrastPair(name: "Success button text",
                     foreground: "#1e1e2e", background: "#a6e3a1", minimum: 4.5),
        ContrastPair(name: "Danger button text",
                     foreground: "#1e1e2e", background: "#f38ba8", minimum: 4.5),
        ContrastPair(name: "Secondary button text",
                     foreground: "#cdd6f4", background: "#45475a", minimum: 4.5)
    ]

    /// `_hex_rgb`
    public static func hexRGB(_ color: String) -> (r: Double, g: Double, b: Double) {
        var text = color.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        let characters = Array(text)
        guard characters.count >= 6 else { return (0, 0, 0) }

        func component(_ start: Int) -> Double {
            let value = UInt8(String(characters[start...(start + 1)]), radix: 16) ?? 0
            return Double(value) / 255.0
        }
        return (component(0), component(2), component(4))
    }

    /// `_relative_luminance` — the WCAG 2.x transfer function.
    public static func relativeLuminance(_ color: String) -> Double {
        func channel(_ value: Double) -> Double {
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let rgb = hexRGB(color)
        return 0.2126 * channel(rgb.r) + 0.7152 * channel(rgb.g) + 0.0722 * channel(rgb.b)
    }

    /// `contrast_ratio`
    public static func contrastRatio(foreground: String, background: String) -> Double {
        let first = relativeLuminance(foreground)
        let second = relativeLuminance(background)
        let lighter = max(first, second)
        let darker = min(first, second)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// `accessibility_contrast_report`
    public static func contrastReport() -> [ContrastResult] {
        return contrastPairs.map { pair in
            ContrastResult(name: pair.name,
                           foreground: pair.foreground,
                           background: pair.background,
                           minimum: pair.minimum,
                           ratio: contrastRatio(foreground: pair.foreground,
                                                background: pair.background))
        }
    }

    /// The Swift equivalent of `accessibility_audit_window`: the Python walks a
    /// live widget tree, so here the catalog is audited instead. Returns the
    /// identifiers of any control missing a name or description.
    public static func auditCatalog() -> [String] {
        var missing: [String] = []
        for slider in UICatalog.sliders {
            if slider.accessibleName.trimmingCharacters(in: .whitespaces).isEmpty {
                missing.append("slider:\(slider.key)")
            }
            if slider.accessibleDescription.trimmingCharacters(in: .whitespaces).isEmpty {
                missing.append("slider:\(slider.key):description")
            }
        }
        for control in UICatalog.controls {
            if control.accessibleName.trimmingCharacters(in: .whitespaces).isEmpty {
                missing.append(control.identifier)
            }
            if control.accessibleDescription.trimmingCharacters(in: .whitespaces).isEmpty {
                missing.append("\(control.identifier):description")
            }
        }
        return missing
    }
}
