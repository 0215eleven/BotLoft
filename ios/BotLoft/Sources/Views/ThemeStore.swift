import Observation
import SwiftUI
import UIKit

// MARK: - Appearance Mode (Light / Dark / Follow System)

enum ArkAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return String(localized: "Follow System")
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var uiStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// MARK: - Color Palettes

/// One color theme: an accent pair plus three soft "glow" tones that form the layered ambient
/// gradient behind the Liquid Glass chrome, each with a light and a dark variant.
struct ArkPalette: Identifiable, Equatable {
    let id: String
    let nameKey: String.LocalizationValue
    let accentLight: UIColor
    let accentDark: UIColor
    let accent2Light: UIColor
    let accent2Dark: UIColor
    /// Three glow tones (top-leading, top-trailing, lower) for the light canvas.
    let glowLight: [UIColor]
    /// Three glow tones for the dark canvas, deep and low-saturation so text keeps contrast.
    let glowDark: [UIColor]

    static func == (lhs: ArkPalette, rhs: ArkPalette) -> Bool { lhs.id == rhs.id }

    var name: String { String(localized: nameKey) }

    var accentUI: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? accentDark : accentLight }
    }

    var accent2UI: UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? accent2Dark : accent2Light }
    }

    func glow(_ index: Int, dark: Bool) -> Color {
        let list = dark ? glowDark : glowLight
        return Color(uiColor: list[index % list.count])
    }

    /// Soft accent-tinted fill for the user's own chat bubble.
    var userBubbleUI: UIColor {
        UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return ArkPalette.blend(UIColor(white: 0.135, alpha: 1), self.accentDark, 0.20)
            }
            return ArkPalette.blend(UIColor(red: 0.955, green: 0.960, blue: 0.972, alpha: 1), self.accentLight, 0.11)
        }
    }

    static func blend(_ base: UIColor, _ top: UIColor, _ amount: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        base.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        top.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(
            red: r1 + (r2 - r1) * amount,
            green: g1 + (g2 - g1) * amount,
            blue: b1 + (b2 - b1) * amount,
            alpha: 1
        )
    }

    private static func hex(_ value: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    static let aurora = ArkPalette(
        id: "aurora",
        nameKey: "Aurora",
        accentLight: hex(0x5B63F5), accentDark: hex(0x8C93FF),
        accent2Light: hex(0xB36BEA), accent2Dark: hex(0xC79BFF),
        glowLight: [hex(0xD4DAFF), hex(0xF4D9EE), hex(0xFFE6CF)],
        glowDark: [hex(0x272C66), hex(0x3A1F4A), hex(0x2E2419)]
    )

    static let mist = ArkPalette(
        id: "mist",
        nameKey: "Mist",
        accentLight: hex(0x0E9F9A), accentDark: hex(0x3FD6CB),
        accent2Light: hex(0x3B82F6), accent2Dark: hex(0x7CB2FF),
        glowLight: [hex(0xC6EEE9), hex(0xD5E6FF), hex(0xEAF6DC)],
        glowDark: [hex(0x0E3836), hex(0x14294B), hex(0x1C2E1D)]
    )

    static let sunset = ArkPalette(
        id: "sunset",
        nameKey: "Sunset",
        accentLight: hex(0xEA5B3F), accentDark: hex(0xFF8A6E),
        accent2Light: hex(0xF0A13A), accent2Dark: hex(0xFFC46B),
        glowLight: [hex(0xFFDACB), hex(0xFFEABF), hex(0xF8D5E4)],
        glowDark: [hex(0x45201A), hex(0x433214), hex(0x41192C)]
    )

    static let sakura = ArkPalette(
        id: "sakura",
        nameKey: "Sakura",
        accentLight: hex(0xD9488A), accentDark: hex(0xFF85B8),
        accent2Light: hex(0x9B6CF0), accent2Dark: hex(0xBFA0FF),
        glowLight: [hex(0xFAD6E5), hex(0xE7DCFF), hex(0xFFE4E8)],
        glowDark: [hex(0x481D31), hex(0x2C2050), hex(0x421E27)]
    )

    static let forest = ArkPalette(
        id: "forest",
        nameKey: "Forest",
        accentLight: hex(0x23935F), accentDark: hex(0x5AD394),
        accent2Light: hex(0x7A9E2E), accent2Dark: hex(0xB4D86A),
        glowLight: [hex(0xD1ECDB), hex(0xE8F1CD), hex(0xD6E8F0)],
        glowDark: [hex(0x123525), hex(0x2A3513), hex(0x112D37)]
    )

    static let graphite = ArkPalette(
        id: "graphite",
        nameKey: "Graphite",
        accentLight: hex(0x3F4654), accentDark: hex(0xC9CED8),
        accent2Light: hex(0x7A8394), accent2Dark: hex(0x8E97A8),
        glowLight: [hex(0xE2E5EB), hex(0xECE9E4), hex(0xDFE6EC)],
        glowDark: [hex(0x23262D), hex(0x29261F), hex(0x1D242B)]
    )

    static let all: [ArkPalette] = [.aurora, .mist, .sunset, .sakura, .forest, .graphite]
}

// MARK: - Theme Store (persisted)

/// Single source of truth for the app's appearance. `@Observable`, so any SwiftUI body that reads
/// `ArkTheme.accent`, `ArkBackdrop`, etc. re-renders when the user picks another theme.
@Observable
final class ThemeStore {
    static let shared = ThemeStore()

    private static let modeKey = "botloft.theme.mode"
    private static let paletteKey = "botloft.theme.palette"

    var mode: ArkAppearanceMode {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
            applyWindowStyle()
        }
    }

    var paletteId: String {
        didSet {
            UserDefaults.standard.set(paletteId, forKey: Self.paletteKey)
            applyWindowTint()
        }
    }

    var palette: ArkPalette {
        ArkPalette.all.first { $0.id == paletteId } ?? .aurora
    }

    private init() {
        let defaults = UserDefaults.standard
        mode = ArkAppearanceMode(rawValue: defaults.string(forKey: Self.modeKey) ?? "") ?? .system
        paletteId = defaults.string(forKey: Self.paletteKey) ?? ArkPalette.aurora.id
    }

    /// Pushes the chosen style to every window so UIKit-hosted cells, sheets and alerts follow it,
    /// and so switching back to "Follow System" reliably clears an earlier override.
    func applyWindowStyle() {
        forEachWindow { $0.overrideUserInterfaceStyle = mode.uiStyle }
    }

    func applyWindowTint() {
        let tint = palette.accentUI
        forEachWindow { $0.tintColor = tint }
    }

    func applyAll() {
        applyWindowStyle()
        applyWindowTint()
    }

    private func forEachWindow(_ body: (UIWindow) -> Void) {
        // Theme changes only ever come from the UI (main thread).
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated {
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene else { continue }
                for window in windowScene.windows {
                    body(window)
                }
            }
        }
    }
}
