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

/// Top and bottom fades for a chat over the themed backdrop. Messages scroll edge to edge, so
/// without this they run through the status bar, the floating header and the composer.
///
/// Draws a full-screen copy of `ArkBackdrop` (so the colors line up exactly with the page in
/// every theme, light or dark) plus a light blur, masked to two bands: solid-ish from the screen
/// top to the header's bottom edge and fading out `fadeExtent` below it; mirrored from the
/// screen bottom up to the composer's top edge and `fadeExtent` beyond. Edges are given in
/// global coordinates; never takes touches.
struct ChatEdgeScrims: View {
    let headerBottomY: CGFloat
    let composerTopY: CGFloat
    var topFadeExtent: CGFloat = 26
    var bottomFadeExtent: CGFloat = 20
    /// Opacity right at the header / composer edge (1 at the screen edge itself).
    var edgeOpacity: Double = 0.9

    var body: some View {
        GeometryReader { geo in
            let frame = geo.frame(in: .global)
            let height = max(frame.height, 1)
            let top = min(max(headerBottomY - frame.minY, 0), height)
            let bottom = composerTopY > 0 ? min(max(composerTopY - frame.minY, 0), height) : height
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                ArkBackdrop()
            }
            .mask {
                ZStack(alignment: .top) {
                    if top > 0 {
                        band(solid: top, fade: topFadeExtent, fromTop: true)
                    }
                    if bottom < height {
                        band(solid: height - bottom, fade: bottomFadeExtent, fromTop: false)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .frame(width: frame.width, height: height, alignment: .top)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func band(solid: CGFloat, fade: CGFloat, fromTop: Bool) -> some View {
        let total = solid + fade
        let edge = solid / total
        let stops: [Gradient.Stop] = [
            .init(color: .black, location: 0),
            .init(color: .black.opacity(edgeOpacity), location: edge),
            .init(color: .black.opacity(0), location: 1)
        ]
        return LinearGradient(stops: stops, startPoint: fromTop ? .top : .bottom, endPoint: fromTop ? .bottom : .top)
            .frame(height: total)
    }
}
