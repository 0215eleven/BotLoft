import SwiftUI

/// Wraps adjacent Liquid Glass controls so iOS 26 merges and refracts them seamlessly.
/// Falls back cleanly to a transparent container on iOS 17–18.
struct LiquidGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 12, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

/// Applies Apple iOS 26 native Liquid Glass when available, with a crisp frosted-material fallback on iOS 17–18.
private struct LiquidGlassCapsuleModifier: ViewModifier {
    let interactive: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                if interactive {
                    content.glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                } else {
                    content.glassEffect(.regular.tint(tint), in: .capsule)
                }
            } else if interactive {
                content.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                content.glassEffect(.regular, in: .capsule)
            }
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(ArkTheme.glassBorder, lineWidth: 0.75)
                )
        }
    }
}

private struct LiquidGlassCircleModifier: ViewModifier {
    let interactive: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                if interactive {
                    content.glassEffect(.regular.tint(tint).interactive(), in: .circle)
                } else {
                    content.glassEffect(.regular.tint(tint), in: .circle)
                }
            } else if interactive {
                content.glassEffect(.regular.interactive(), in: .circle)
            } else {
                content.glassEffect(.regular, in: .circle)
            }
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(ArkTheme.glassBorder, lineWidth: 0.75)
                )
        }
    }
}

private struct LiquidGlassRectModifier: ViewModifier {
    let cornerRadius: CGFloat
    let interactive: Bool
    let tint: Color?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                if interactive {
                    content.glassEffect(.regular.tint(tint).interactive(), in: .rect(cornerRadius: cornerRadius))
                } else {
                    content.glassEffect(.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
                }
            } else if interactive {
                content.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
            } else {
                content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(ArkTheme.glassBorder, lineWidth: 0.75)
                )
        }
    }
}

/// Clean translucent card surface for grouped rows and cards without heavy drop shadows.
private struct LiquidGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    let accentBorder: Color?
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                shape
                    .fill(colorScheme == .dark ? Color.white.opacity(0.055) : Color.white.opacity(0.76))
                    .background(.ultraThinMaterial, in: shape)
            }
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    accentBorder ?? ArkTheme.glassBorder,
                    lineWidth: accentBorder != nil ? 1.0 : 0.65
                )
            )
    }
}

/// Enables iOS 26 native soft scroll-edge glass refraction behind floating headers/composers/tab bars.
private struct LiquidGlassScrollEdgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .all)
        } else {
            content
        }
    }
}

extension View {
    func liquidGlassCapsule(interactive: Bool = true, tint: Color? = nil) -> some View {
        modifier(LiquidGlassCapsuleModifier(interactive: interactive, tint: tint))
    }

    func liquidGlassCircle(interactive: Bool = true, tint: Color? = nil) -> some View {
        modifier(LiquidGlassCircleModifier(interactive: interactive, tint: tint))
    }

    func liquidGlassRect(cornerRadius: CGFloat, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(LiquidGlassRectModifier(cornerRadius: cornerRadius, interactive: interactive, tint: tint))
    }

    func liquidGlassCard(cornerRadius: CGFloat = 20, accentBorder: Color? = nil) -> some View {
        modifier(LiquidGlassCardModifier(cornerRadius: cornerRadius, accentBorder: accentBorder))
    }

    func liquidGlassScrollEdge() -> some View {
        modifier(LiquidGlassScrollEdgeModifier())
    }
}

struct FilterPillGlassStyle: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content
                .background(ArkTheme.ink, in: Capsule())
        } else {
            content
                .liquidGlassCapsule(interactive: true)
        }
    }
}

/// Backdrop for a floating top bar over scrolling content (chat / room messages). Blurs and
/// tints what scrolls beneath the bar, then fades out a little below it, so text never shows
/// crisp under the glass buttons. Extends into the top safe area; never takes touches.
struct TopChromeScrim: View {
    var fadeExtent: CGFloat = 22

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            ArkTheme.canvas.opacity(0.62)
        }
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: fadeExtent)
            }
        }
        .padding(.bottom, -fadeExtent)
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
