import SwiftUI
import UIKit

/// BotLoft Mobile Design System ("iOS 26 Liquid Glass + Clean Editorial Reading Canvas")
enum ArkTheme {
    /// Pure adaptive iOS canvas (crisp light / deep obsidian dark)
    static let canvas = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.039, green: 0.043, blue: 0.059, alpha: 1) // #0A0B0F
            : UIColor(red: 0.965, green: 0.969, blue: 0.980, alpha: 1) // #F6F7FA
    })

    // Subtle cool glass-ambient top wash for refraction behind Liquid Glass chrome
    static let backdropTop = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 20.0 / 255, green: 26.0 / 255, blue: 44.0 / 255, alpha: 1)
            : UIColor(red: 235.0 / 255, green: 240.0 / 255, blue: 253.0 / 255, alpha: 1)
    })

    static let backdropMid = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 13.0 / 255, green: 15.0 / 255, blue: 23.0 / 255, alpha: 1)
            : UIColor(red: 245.0 / 255, green: 247.0 / 255, blue: 252.0 / 255, alpha: 1)
    })

    static let surface = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.086, green: 0.094, blue: 0.125, alpha: 1) // #161820
            : UIColor.white
    })

    static let subtleFill = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.075)
            : UIColor(white: 0.0, alpha: 0.045)
    })

    static let hairline = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.10)
            : UIColor(white: 0.0, alpha: 0.075)
    })

    /// Specular glass border highlight
    static let glassBorder = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.16)
            : UIColor(white: 1.0, alpha: 0.72)
    })

    /// Primary ink (Deep Charcoal in Light / Porcelain White in Dark)
    static let ink = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.965, green: 0.969, blue: 0.980, alpha: 1)
            : UIColor(red: 0.075, green: 0.082, blue: 0.105, alpha: 1)
    })

    static let onInk = Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.075, green: 0.082, blue: 0.105, alpha: 1)
            : UIColor.white
    })

    /// Always-dark hardware surface
    static let obsidian = Color(red: 0.086, green: 0.090, blue: 0.114) // #16171D
    static let obsidianElevated = Color(red: 0.133, green: 0.141, blue: 0.176)

    /// Theme accent (follows the color theme picked in Settings; adapts to light / dark).
    static var accent: Color { Color(uiColor: ThemeStore.shared.palette.accentUI) }
    /// Secondary accent of the current color theme, used as the far stop of accent gradients.
    static var accent2: Color { Color(uiColor: ThemeStore.shared.palette.accent2UI) }
    /// Soft two-stop accent gradient for primary actions (send button, selected states).
    static var accentGradient: LinearGradient {
        LinearGradient(colors: [accent, accent2], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    static let emerald = Color(red: 0.063, green: 0.725, blue: 0.506) // #10B981
    static let amber = Color(red: 0.961, green: 0.620, blue: 0.043) // #F59E0B
    static let rose = Color(red: 0.937, green: 0.267, blue: 0.267) // #EF4444

    /// Soft 4-color prismatic palette inspired by BotLoft's 3D glass emblem
    static let prismBlue = Color(red: 0.25, green: 0.52, blue: 1.0)
    static let prismViolet = Color(red: 0.56, green: 0.32, blue: 0.98)
    static let prismAmber = Color(red: 0.98, green: 0.64, blue: 0.20)
    static let prismTeal = Color(red: 0.12, green: 0.76, blue: 0.68)

    static let cardShadow = Color.black.opacity(0.04)

    // MARK: - UIKit Dynamic Color Counterparts (for 120Hz UIKit chat & room cells)

    static let uiSurface = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.065)
            : UIColor(white: 1.0, alpha: 0.86)
    }

    /// User message bubble: neutral pill softly tinted with the current theme accent.
    static var uiUserBubble: UIColor { ThemeStore.shared.palette.userBubbleUI }

    static let uiSubtleFill = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.075)
            : UIColor(white: 0.0, alpha: 0.045)
    }

    static let uiHairline = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.11)
            : UIColor(white: 0.0, alpha: 0.075)
    }

    static let uiInk = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.965, green: 0.969, blue: 0.980, alpha: 1)
            : UIColor(red: 0.075, green: 0.082, blue: 0.105, alpha: 1)
    }

    static let uiOnInk = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(red: 0.075, green: 0.082, blue: 0.105, alpha: 1)
            : UIColor.white
    }

    static var uiAccent: UIColor { ThemeStore.shared.palette.accentUI }
    /// Stable signature of the current color theme, for render caches keyed by color.
    static var paletteSignature: String { ThemeStore.shared.paletteId }
    static let uiEmerald = UIColor(red: 0.063, green: 0.725, blue: 0.506, alpha: 1)
    static let uiRose = UIColor(red: 0.937, green: 0.267, blue: 0.267, alpha: 1)
}

/// Shared, static page backdrop. Not layered behind each row or message.
/// A neutral canvas with three large, very soft radial glows in the current color theme,
/// fading out toward the bottom so long reading surfaces stay calm and high-contrast.
struct ArkBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemeStore.shared.palette
        let dark = colorScheme == .dark
        GeometryReader { geo in
                    let w = max(geo.size.width, 1)
                    let h = max(geo.size.height, 1)
                    ZStack {
                        ArkTheme.canvas
                        RadialGradient(
                            colors: [palette.glow(0, dark: dark).opacity(dark ? 1.0 : 1), palette.glow(0, dark: dark).opacity(0)],
                            center: UnitPoint(x: 0.08, y: 0.0),
                            startRadius: 0,
                            endRadius: w * 0.95
                        )
                        RadialGradient(
                            colors: [palette.glow(1, dark: dark).opacity(dark ? 0.95 : 0.98), palette.glow(1, dark: dark).opacity(0)],
                            center: UnitPoint(x: 0.98, y: 0.10),
                            startRadius: 0,
                            endRadius: w * 0.85
                        )
                        RadialGradient(
                            colors: [palette.glow(2, dark: dark).opacity(dark ? 0.72 : 0.80), palette.glow(2, dark: dark).opacity(0)],
                            center: UnitPoint(x: 0.30, y: 0.62),
                            startRadius: 0,
                            endRadius: max(w, h) * 0.55
                        )
                        // Keep the theme visible through the reading area.
                        LinearGradient(
                            stops: [
                                .init(color: ArkTheme.canvas.opacity(0), location: 0.0),
                                .init(color: ArkTheme.canvas.opacity(0), location: 0.45),
                                .init(color: ArkTheme.canvas.opacity(dark ? 0.30 : 0.35), location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .frame(width: w, height: h)
        }
        .drawingGroup()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Custom bundled Plus Jakarta Sans + JetBrains Mono typography scale
enum ArkFont {
    static func bold(_ size: CGFloat) -> Font {
        .custom("PlusJakartaSans-Bold", size: size)
    }

    static func semibold(_ size: CGFloat) -> Font {
        .custom("PlusJakartaSans-SemiBold", size: size)
    }

    static func medium(_ size: CGFloat) -> Font {
        .custom("PlusJakartaSans-Medium", size: size)
    }

    static func regular(_ size: CGFloat) -> Font {
        .custom("PlusJakartaSans-Regular", size: size)
    }

    static func mono(_ size: CGFloat) -> Font {
        .custom("JetBrainsMono-Medium", size: size)
    }

    // The SwiftUI fonts above follow the system text size on their own (Font.custom scales).
    // UIKit fonts have a fixed size, so the chat and room lists scale theirs here.

    /// A UIKit point size adjusted to the user's text size setting (Dynamic Type).
    static func scaled(_ size: CGFloat) -> CGFloat {
        UIFontMetrics(forTextStyle: .body).scaledValue(for: size)
    }

    /// Largest growth for short labels (names, badges, captions), so a single-line label does
    /// not outgrow the bubble it sits on. Message text itself is not limited.
    static let maxLabelScale: CGFloat = 1.6

    static func scaledLabelSize(_ size: CGFloat) -> CGFloat {
        min(scaled(size), size * maxLabelScale)
    }

    static func uiBold(_ size: CGFloat) -> UIFont {
        let size = scaledLabelSize(size)
        return UIFont(name: "PlusJakartaSans-Bold", size: size) ?? UIFont.systemFont(ofSize: size, weight: .bold)
    }

    static func uiSemibold(_ size: CGFloat) -> UIFont {
        let size = scaledLabelSize(size)
        return UIFont(name: "PlusJakartaSans-SemiBold", size: size) ?? UIFont.systemFont(ofSize: size, weight: .semibold)
    }

    static func uiMedium(_ size: CGFloat) -> UIFont {
        let size = scaledLabelSize(size)
        return UIFont(name: "PlusJakartaSans-Medium", size: size) ?? UIFont.systemFont(ofSize: size, weight: .medium)
    }

    static func uiRegular(_ size: CGFloat) -> UIFont {
        let size = scaledLabelSize(size)
        return UIFont(name: "PlusJakartaSans-Regular", size: size) ?? UIFont.systemFont(ofSize: size, weight: .regular)
    }

    static func uiMono(_ size: CGFloat) -> UIFont {
        let size = scaledLabelSize(size)
        return UIFont(name: "JetBrainsMono-Medium", size: size) ?? UIFont.monospacedSystemFont(ofSize: size, weight: .medium)
    }
}

extension PlatformId {
    var brandUIColor: UIColor {
        switch self {
        case .grok: return UIColor(red: 0.16, green: 0.18, blue: 0.24, alpha: 1)
        case .metaMuse: return UIColor(red: 0.11, green: 0.45, blue: 0.96, alpha: 1)
        case .dot: return UIColor(red: 0.05, green: 0.60, blue: 0.48, alpha: 1)
        case .hark: return UIColor(red: 0.91, green: 0.40, blue: 0.16, alpha: 1)
        case .hermes: return UIColor(red: 0.47, green: 0.31, blue: 0.94, alpha: 1)
        case .antigravity: return UIColor(red: 0.25, green: 0.52, blue: 0.96, alpha: 1)
        case .cue: return UIColor(red: 0.26, green: 0.62, blue: 0.98, alpha: 1)
        case .orca: return UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1)
        case .geminiWeb: return UIColor(red: 0.26, green: 0.52, blue: 0.96, alpha: 1)
        }
    }
    var brandColor: Color {
        switch self {
        case .grok: return Color(red: 0.16, green: 0.18, blue: 0.24)
        case .metaMuse: return Color(red: 0.11, green: 0.45, blue: 0.96)
        case .dot: return Color(red: 0.05, green: 0.60, blue: 0.48)
        case .hark: return Color(red: 0.91, green: 0.40, blue: 0.16)
        case .hermes: return Color(red: 0.47, green: 0.31, blue: 0.94)
        case .antigravity: return Color(red: 0.25, green: 0.52, blue: 0.96)
        case .cue: return Color(red: 0.26, green: 0.62, blue: 0.98)
        case .orca: return Color(red: 0.13, green: 0.13, blue: 0.14)
        case .geminiWeb: return Color(red: 0.26, green: 0.52, blue: 0.96)
        }
    }
}

extension ConnectionStatus {
    var dotColor: Color {
        switch self {
        case .online: return ArkTheme.emerald
        case .busy: return ArkTheme.accent
        case .attention: return ArkTheme.amber
        case .offline: return .secondary.opacity(0.45)
        case .error: return ArkTheme.rose
        }
    }
}

/// Subtle breathing status dot that feels alive without being distracting
struct LivingPulseDot: View {
    let color: Color
    var size: CGFloat = 7
    var animated: Bool = true
    @State private var pulsing = false

    var body: some View {
        ZStack {
            if animated {
                Circle()
                    .fill(color.opacity(0.32))
                    .frame(width: size * 2.1, height: size * 2.1)
                    .scaleEffect(pulsing ? 1.15 : 0.65)
                    .opacity(pulsing ? 0.0 : 0.7)
                    .animation(.easeOut(duration: 1.9).repeatForever(autoreverses: false), value: pulsing)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 1.8, height: size * 1.8)
        .onAppear { pulsing = true }
    }
}

// MARK: - Monochrome agent marks
//
// Every agent is drawn with its own brand mark, flattened to a single-color template image
// (Assets: Mark<Platform>.imageset, template-rendering-intent = template) so the list, chips,
// headers and menus share one calm visual language. Color comes from the foreground style
// (ink: black in light, white in dark). Agents without a mark fall back to one SF Symbol.

extension PlatformId {
    /// Template (single-color) brand mark asset.
    var markImageName: String {
        switch self {
        case .metaMuse: return "MarkMuse"
        case .grok: return "MarkGrok"
        case .dot: return "MarkDot"
        case .hark: return "MarkHark"
        case .hermes: return "MarkHermes"
        case .antigravity: return "MarkAntigravity"
        case .cue: return "MarkCue"
        case .orca: return "MarkOrca"
        case .geminiWeb: return "MarkGeminiWeb"
        }
    }

    /// Optical size correction so solid round marks don't look bigger than open/line marks.
    var markOpticalScale: CGFloat {
        switch self {
        case .dot, .grok: return 0.86
        case .cue: return 0.92
        case .hermes: return 1.04
        default: return 1.0
        }
    }
}

enum AgentMark {
    /// Unified fallback for agents/runtimes without their own mark.
    static let fallbackSymbol = "sparkles"

    private static var menuCache: [String: UIImage] = [:]

    /// Small pre-sized template image for UIMenu / SwiftUI Menu rows (menus don't resize asset images).
    static func menuImage(for platform: PlatformId?, pointSize: CGFloat = 18) -> UIImage? {
        let key = "\(platform?.rawValue ?? "fallback")-\(pointSize)"
        if let cached = menuCache[key] { return cached }
        let image: UIImage?
        if let platform, let source = UIImage(named: platform.markImageName) {
            let side = pointSize * platform.markOpticalScale
            let canvas = CGSize(width: pointSize, height: pointSize)
            let renderer = UIGraphicsImageRenderer(size: canvas)
            image = renderer.image { _ in
                source.draw(in: CGRect(x: (pointSize - side) / 2, y: (pointSize - side) / 2, width: side, height: side))
            }.withRenderingMode(.alwaysTemplate)
        } else {
            image = UIImage(systemName: fallbackSymbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize * 0.8, weight: .semibold))?
                .withRenderingMode(.alwaysTemplate)
        }
        if let image { menuCache[key] = image }
        return image
    }

    /// Template mark for UIKit image views (tint with ArkTheme.uiInk).
    static func uiImage(for platform: PlatformId?) -> UIImage? {
        if let platform, let img = UIImage(named: platform.markImageName) {
            return img.withRenderingMode(.alwaysTemplate)
        }
        return UIImage(systemName: fallbackSymbol, withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))?
            .withRenderingMode(.alwaysTemplate)
    }

    /// Neutral tile fill shared by every avatar (no per-brand colors).
    static let tileFill = Color(uiColor: uiTileFill)
    static let uiTileFill = UIColor { trait in
        trait.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.09)
            : UIColor(white: 0.0, alpha: 0.05)
    }
}

/// Bare monochrome brand mark. Inherits the foreground style unless `color` is given,
/// so it follows e.g. the active/inactive state of a filter chip.
struct PlatformIconView: View {
    let platform: PlatformId?
    var size: CGFloat = 18
    var color: Color? = nil

    var body: some View {
        Group {
            if let platform, UIImage(named: platform.markImageName) != nil {
                Image(platform.markImageName)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size * platform.markOpticalScale, height: size * platform.markOpticalScale)
            } else {
                Image(systemName: AgentMark.fallbackSymbol)
                    .font(.system(size: size * 0.82, weight: .semibold))
            }
        }
        .frame(width: size, height: size)
        .modifier(OptionalForeground(color: color))
        .accessibilityHidden(true)
    }
}

private struct OptionalForeground: ViewModifier {
    let color: Color?
    func body(content: Content) -> some View {
        if let color { content.foregroundStyle(color) } else { content }
    }
}

/// Unified agent avatar: monochrome mark on a neutral rounded square, optional status dot.
struct AgentMarkTile: View {
    let platform: PlatformId?
    var size: CGFloat = 40
    var status: ConnectionStatus? = nil

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(AgentMark.tileFill)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                        .strokeBorder(ArkTheme.hairline, lineWidth: 0.8)
                )
                .overlay(
                    PlatformIconView(platform: platform, size: size * 0.54, color: ArkTheme.ink)
                )
                .frame(width: size, height: size)

            if let status {
                Circle()
                    .fill(status.dotColor)
                    .frame(width: max(8.5, size * 0.22), height: max(8.5, size * 0.22))
                    .overlay(Circle().stroke(ArkTheme.surface, lineWidth: 1.8))
                    .offset(x: 1.5, y: 1.5)
            }
        }
    }
}

struct BotAvatarView: View {
    let bot: SyncedBot
    let status: ConnectionStatus
    var size: CGFloat = 40

    // Emoji / custom avatars are intentionally not drawn here: every agent uses its own
    // monochrome brand mark so the list reads as one consistent set.
    var body: some View {
        AgentMarkTile(platform: bot.platformId, size: size, status: status)
            .accessibilityLabel(BotNameOverrides.displayName(for: bot))
    }

    static func decodeBase64Image(_ raw: String) -> UIImage? {
        RenderCache.shared.decodedImage(for: raw)
    }
}

struct PlatformBadgePill: View {
    let platform: PlatformId

    var body: some View {
        Text(platform.shortLabel)
            .font(ArkFont.semibold(10))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2.5)
            .background(platform.brandColor.opacity(0.10), in: Capsule())
            .foregroundStyle(platform.brandColor)
    }
}
