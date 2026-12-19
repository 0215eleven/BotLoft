import SwiftUI
import UIKit

// Side drawer + chat card, modeled on the Link Harness iOS drawer.
//
// The sidebar (agent / room list) sits underneath; the current conversation is a full-screen card
// on top. Panning right from the card's left edge (or calling `isOpen = true`, e.g. the hamburger
// button) slides the card right to reveal the list; panning left anywhere, tapping the exposed
// strip of the card, or picking a row slides it back. The pan follows the finger, projects its
// velocity, and springs to the nearer end (so a half swipe snaps back). While moving, the card
// gets screen-matching rounded corners, scales to ~92 % and gains a shadow; the sidebar slides in
// from -30 pt and fades up from 60 %. Every value is a continuous function of `progress`, and all
// of it is applied as render-only effects (ignored by layout) so a pan never re-lays out the
// conversation. The backdrop, dim layer, card mask and shadow all extend to the physical screen
// edges (status bar / home indicator included); only the content itself respects the safe area.

struct SidebarDrawerConfiguration {
    var revealFraction: CGFloat = 0.82
    var edgeActivationWidth: CGFloat = 44
    /// Sidebar parallax: starts this far left of its resting spot and follows to 0.
    var sidebarClosedOffset: CGFloat = -30
    var sidebarClosedOpacity: CGFloat = 0.6
    var cardOpenScale: CGFloat = 0.92
    var sidebarDimOpacity: CGFloat = 0.45
}

/// Approximate corner radius of the physical display, so the moving card reads as a miniature of
/// the screen and the switch from "full screen" to "card" has no visible corner jump.
/// (No private `_displayCornerRadius`; derived from the top safe-area inset instead.)
enum DisplayCorner {
    static func radius(topInset: CGFloat) -> CGFloat {
        switch topInset {
        case 59...: return 55   // Dynamic Island phones (14 Pro … 17)
        case 47...: return 47   // notch phones (12 … 14)
        case 44...: return 40   // X / XS / 11 Pro
        case 21...: return 18   // iPads with rounded displays
        default: return 0       // square-cornered displays (SE, home-button iPads)
        }
    }
}

/// Drawer position. Only the small motion modifiers read `progress`, so a pan sample doesn't
/// re-evaluate the conversation or the list.
@Observable
final class SidebarDrawerMotion {
    private(set) var progress: CGFloat
    /// 0 closed, 1 open, 0.5 anywhere in between. Changes once per gesture, not every frame.
    private(set) var restingProgress: CGFloat

    init(progress: CGFloat) {
        self.progress = progress
        restingProgress = Self.resting(progress)
    }

    func move(to next: CGFloat) {
        progress = next
        let resting = Self.resting(next)
        if restingProgress != resting { restingProgress = resting }
    }

    private static func resting(_ progress: CGFloat) -> CGFloat {
        progress <= 0.001 ? 0 : progress >= 0.999 ? 1 : 0.5
    }
}

/// Lets the card's content claim the left-edge swipe (e.g. a web page that can go back: edge swipe
/// = back, otherwise = open the drawer) and lets the open drawer's bot list claim row left-swipes
/// without colliding with the drawer close pan.
final class DrawerGestureGate: @unchecked Sendable {
    static let shared = DrawerGestureGate()
    /// Only touched on the main thread (SwiftUI views and UIKit gesture delegates).
    var contentOwnsLeftEdge = false
    /// Global/window frame of the flat bot list scroll area while visible in the open drawer.
    var botListSwipeRect: CGRect = .zero
}

struct SidebarDrawer<Sidebar: View, Content: View>: View {
    @Binding var isOpen: Bool
    var configuration = SidebarDrawerConfiguration()
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion = SidebarDrawerMotion(progress: 0)
    @State private var dragStartProgress: CGFloat?
    @State private var dragDisposition: DragDisposition?
    @State private var animationGeneration = 0
    @State private var isAnimating = false
    @State private var feedbackTrigger = 0
    @State private var screenWidth: CGFloat = 390
    @State private var safeInsets = EdgeInsets()

    private var revealWidth: CGFloat { max(screenWidth * configuration.revealFraction, 1) }
    private var contentAcceptsTouches: Bool {
        !isOpen && motion.restingProgress == 0 && !isAnimating && dragStartProgress == nil
    }
    private var sidebarAcceptsTouches: Bool {
        isOpen && motion.restingProgress == 1 && !isAnimating && dragStartProgress == nil
    }

    var body: some View {
        ZStack(alignment: .leading) {
            // Full-bleed theme backdrop (top of the status bar to the bottom edge). It lives here,
            // at the root of the drawer, so nothing between it and the window can stop it at the
            // safe-area frame.
            ArkBackdrop()

            DrawerDimLayer(motion: motion, maxOpacity: configuration.sidebarDimOpacity)

            sidebar()
                .frame(width: revealWidth)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .modifier(SidebarMotionModifier(motion: motion, configuration: configuration))
                .allowsHitTesting(sidebarAcceptsTouches)
                .accessibilityHidden(!sidebarAcceptsTouches)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(CardMotionModifier(
                    motion: motion,
                    configuration: configuration,
                    revealWidth: revealWidth,
                    insets: safeInsets
                ))
                .allowsHitTesting(contentAcceptsTouches)
                .accessibilityHidden(!contentAcceptsTouches)

            // Only the visible strip of the card closes the drawer.
            CloseArea(motion: motion, revealWidth: revealWidth)
                .onTapGesture(perform: closeFromOverlay)
                .allowsHitTesting(sidebarAcceptsTouches)
                .accessibilityLabel(String(localized: "Drawer.Close", defaultValue: "Close Sidebar"))
                .accessibilityAddTraits(.isButton)
                .accessibilityHidden(!sidebarAcceptsTouches)
                .ignoresSafeArea()
        }
        .contentShape(Rectangle())
        .modifier(DrawerPanModifier(
            progress: motion.restingProgress,
            edgeActivationWidth: configuration.edgeActivationWidth,
            onBegan: beginPan,
            onChanged: updatePan,
            onEnded: endPan,
            fallbackGesture: fallbackDragGesture
        ))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            screenWidth = max(width, 1)
        }
        .onGeometryChange(for: EdgeInsets.self) { proxy in
            proxy.safeAreaInsets
        } action: { insets in
            safeInsets = insets
        }
        .onChange(of: isOpen) { _, open in
            let target: CGFloat = open ? 1 : 0
            guard abs(motion.progress - target) > 0.001 else { return }
            if open { dismissKeyboard() }
            settle(to: target, feedback: false)
        }
        .onAppear {
            motion.move(to: isOpen ? 1 : 0)
        }
        .sensoryFeedback(.impact(weight: .light, intensity: 1), trigger: feedbackTrigger)
    }

    // MARK: Pan handling

    private func beginPan() {
        animationGeneration &+= 1
        dragStartProgress = motion.progress
        dismissKeyboard()
    }

    private func updatePan(_ translationX: CGFloat) {
        guard let dragStartProgress else { return }
        let next = (dragStartProgress + translationX / revealWidth).clamped(to: 0...1)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { motion.move(to: next) }
    }

    private func endPan(_ translationX: CGFloat, _ velocityX: CGFloat, _ cancelled: Bool) {
        defer { resetDrag() }
        guard let dragStartProgress else { return }
        let projected = dragStartProgress + (translationX + velocityX * 0.2) / revealWidth
        let target: CGFloat
        if cancelled {
            target = motion.progress >= 0.5 ? 1 : 0
        } else {
            target = projected >= 0.5 ? 1 : 0
        }
        settle(to: target, progressVelocity: velocityX / revealWidth, feedback: !cancelled)
    }

    /// iOS 17 fallback (iOS 18+ uses a UIKit pan recognizer that decides direction before it begins).
    private var fallbackDragGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                if dragDisposition == nil {
                    let dx = value.translation.width
                    if abs(dx) <= abs(value.translation.height) {
                        dragDisposition = .vertical
                    } else if canBeginHorizontalDrag(startLocation: value.startLocation, dx: dx) {
                        dragDisposition = .horizontal
                        beginPan()
                    } else {
                        dragDisposition = .rejected
                    }
                }
                guard dragDisposition == .horizontal else { return }
                updatePan(value.translation.width)
            }
            .onEnded { value in
                if dragDisposition == .horizontal {
                    let velocity = (value.predictedEndTranslation.width - value.translation.width) / 0.2
                    endPan(value.translation.width, velocity, false)
                } else {
                    resetDrag()
                }
            }
    }

    private func canBeginHorizontalDrag(startLocation: CGPoint, dx: CGFloat) -> Bool {
        if motion.progress <= 0.001 {
            return !DrawerGestureGate.shared.contentOwnsLeftEdge && startLocation.x <= configuration.edgeActivationWidth && dx > 0
        }
        if motion.progress >= 0.999 {
            guard dx < 0 else { return false }
            if DrawerGestureGate.shared.botListSwipeRect.contains(startLocation) {
                return false
            }
            return true
        }
        return true
    }

    private func resetDrag() {
        dragStartProgress = nil
        dragDisposition = nil
    }

    private func closeFromOverlay() {
        guard motion.progress > 0.001 else { return }
        settle(to: 0, feedback: true)
    }

    /// Springs to the target, carrying the finger's velocity, then commits `isOpen`.
    private func settle(to rawTarget: CGFloat, progressVelocity: CGFloat = 0, feedback: Bool) {
        let target = rawTarget.clamped(to: 0...1)
        if feedback && abs(motion.progress - target) > 0.001 { feedbackTrigger &+= 1 }
        let remaining = target - motion.progress
        let initialVelocity: Double = abs(remaining) > 0.001
            ? min(max(Double(progressVelocity / remaining), -8), 8)
            : 0

        animationGeneration &+= 1
        let generation = animationGeneration
        isAnimating = true

        let completion = {
            guard generation == animationGeneration else { return }
            isAnimating = false
            motion.move(to: target)
            let open = target == 1
            if isOpen != open { isOpen = open }
        }

        if reduceMotion {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { motion.move(to: target) }
            completion()
        } else {
            withAnimation(
                .interpolatingSpring(Spring(response: 0.4, dampingRatio: 0.85), initialVelocity: initialVelocity),
                completionCriteria: .removed
            ) {
                motion.move(to: target)
            } completion: {
                completion()
            }
            // `.removed` completions can be dropped (e.g. a sheet covers the window mid-spring);
            // a stuck `isAnimating` would leave the drawer refusing every touch.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                completion()
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private enum DragDisposition {
    case horizontal, vertical, rejected
}

// MARK: - Motion modifiers

/// Dims the backdrop under the closed card; fades out as the drawer opens.
private struct DrawerDimLayer: View {
    let motion: SidebarDrawerMotion
    let maxOpacity: CGFloat

    var body: some View {
        ArkTheme.canvas
            .opacity(maxOpacity * (1 - motion.progress))
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct SidebarMotionModifier: ViewModifier {
    let motion: SidebarDrawerMotion
    let configuration: SidebarDrawerConfiguration

    func body(content: Content) -> some View {
        let p = motion.progress
        content
            .opacity(configuration.sidebarClosedOpacity + (1 - configuration.sidebarClosedOpacity) * p)
            // Parallax: -30 pt → 0, render-only.
            .modifier(DrawerCardTransform(x: configuration.sidebarClosedOffset * (1 - p), scale: 1).ignoredByLayout())
    }
}

private struct CardMotionModifier: ViewModifier {
    let motion: SidebarDrawerMotion
    let configuration: SidebarDrawerConfiguration
    let revealWidth: CGFloat
    /// The drawer's safe-area insets; the card's mask, shadow and border extend past the content
    /// frame by these so the card's top edge is the screen's top edge, not the status-bar line.
    let insets: EdgeInsets

    func body(content: Content) -> some View {
        let p = motion.progress
        // Constant radius equal to the display's own: at rest the screen corners clip the same
        // curve, so there is no jump when movement starts or ends, and it scales with the card.
        let radius = DisplayCorner.radius(topInset: insets.top)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let bleed = EdgeInsets(top: -insets.top, leading: -insets.leading, bottom: -insets.bottom, trailing: -insets.trailing)

        content
            .mask {
                shape.padding(bleed)
            }
            .background {
                shape
                    .fill(ArkTheme.canvas)
                    .padding(bleed)
                    .shadow(color: .black.opacity(0.32 * p), radius: 24, x: -6, y: 0)
                    .allowsHitTesting(false)
            }
            .overlay {
                shape
                    .strokeBorder(ArkTheme.hairline, lineWidth: 1)
                    .padding(bleed)
                    .opacity(min(p * 3, 1))
                    .allowsHitTesting(false)
            }
            // Translation + scale as one render-only effect: the conversation keeps its layout
            // (and its global frame, which the chat chrome measures) for the whole swipe.
            .modifier(DrawerCardTransform(
                x: revealWidth * p,
                scale: 1 - (1 - configuration.cardOpenScale) * p,
                insets: insets
            ).ignoredByLayout())
    }
}

/// Scale about the leading edge's vertical centre of the *screen* (not the safe-area frame), then
/// translate. Animatable on both values so springs interpolate continuously.
private struct DrawerCardTransform: GeometryEffect {
    var x: CGFloat
    var scale: CGFloat
    var insets = EdgeInsets()

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(x, scale) }
        set { x = newValue.first; scale = newValue.second }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        // Pivot at the screen's vertical midpoint, expressed in the content's coordinates.
        let pivotY = (size.height + insets.bottom - insets.top) / 2
        let pivotX = -insets.leading
        var t = CGAffineTransform(translationX: x, y: 0)
        t = t.translatedBy(x: pivotX, y: pivotY)
        t = t.scaledBy(x: scale, y: scale)
        t = t.translatedBy(x: -pivotX, y: -pivotY)
        return ProjectionTransform(t)
    }
}

/// Screen-space strip covered by the visible card while the drawer is open.
private struct CloseArea: View {
    let motion: SidebarDrawerMotion
    let revealWidth: CGFloat

    var body: some View {
        let region = CloseRegion(leadingEdge: revealWidth * motion.progress)
        region.fill(Color.clear)
            .contentShape(region)
    }
}

private struct CloseRegion: Shape {
    var leadingEdge: CGFloat
    var animatableData: CGFloat {
        get { leadingEdge }
        set { leadingEdge = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let inset = min(max(leadingEdge, 0), rect.width)
        return Path(CGRect(x: rect.minX + inset, y: rect.minY, width: rect.width - inset, height: rect.height))
    }
}

// MARK: - Pan recognizer

private struct DrawerPanModifier<Fallback: Gesture>: ViewModifier {
    let progress: CGFloat
    let edgeActivationWidth: CGFloat
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat, Bool) -> Void
    let fallbackGesture: Fallback

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(
                SidebarDrawerPanGesture(
                    progress: progress,
                    edgeActivationWidth: edgeActivationWidth,
                    onBegan: onBegan,
                    onChanged: onChanged,
                    onEnded: onEnded
                )
            )
        } else {
            content.simultaneousGesture(fallbackGesture)
        }
    }
}

/// Decides horizontal intent before recognizing, so drawer pans cancel row taps without
/// stealing vertical scrolling from the list or the conversation.
@available(iOS 18.0, *)
private struct SidebarDrawerPanGesture: UIGestureRecognizerRepresentable {
    let progress: CGFloat
    let edgeActivationWidth: CGFloat
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat, Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.cancelsTouchesInView = true
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.progress = progress
        context.coordinator.edgeActivationWidth = max(edgeActivationWidth, 0)
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translationX = recognizer.translation(in: recognizer.view).x
        let velocityX = recognizer.velocity(in: recognizer.view).x
        switch recognizer.state {
        case .began: onBegan()
        case .changed: onChanged(translationX)
        case .ended: onEnded(translationX, velocityX, false)
        case .cancelled: onEnded(translationX, velocityX, true)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var progress: CGFloat = 0
        var edgeActivationWidth: CGFloat = 0

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let velocity = pan.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) else { return false }
            if progress <= 0.001 {
                if DrawerGestureGate.shared.contentOwnsLeftEdge { return false }
                let translation = pan.translation(in: view)
                let initialX = pan.location(in: view).x - translation.x
                return initialX <= edgeActivationWidth && velocity.x > 0
            }
            if progress >= 0.999 {
                guard velocity.x < 0 else { return false }
                let translation = pan.translation(in: view)
                let initialInView = CGPoint(
                    x: pan.location(in: view).x - translation.x,
                    y: pan.location(in: view).y - translation.y
                )
                let initialInWindow = view.window.map { view.convert(initialInView, to: $0) } ?? initialInView
                if DrawerGestureGate.shared.botListSwipeRect.contains(initialInWindow) {
                    return false
                }
                return true
            }
            return true
        }

        // Let the edge pan win over the system / text-view gestures it overlaps.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
