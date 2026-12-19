import SwiftUI
import UIKit

// Side drawer + chat card, modeled on the Link Harness iOS drawer.
//
// The sidebar (agent / room list) sits underneath; the current conversation is a full-screen card
// on top. Panning right from the card's left edge (or calling `isOpen = true`, e.g. the hamburger
// button) slides the card right to reveal the list; panning left anywhere, tapping the exposed
// strip of the card, or picking a row slides it back. The pan follows the finger, projects its
// velocity, and springs to the nearer end (so a half swipe snaps back). While moving, the card
// gets rounded corners, a slight scale, and a shadow; the sidebar scales up from 95 %.

struct SidebarDrawerConfiguration {
    var revealFraction: CGFloat = 0.82
    var edgeActivationWidth: CGFloat = 44
    var sidebarClosedScale: CGFloat = 0.95
    var cardOpenScale: CGFloat = 0.965
    var cardCornerRadius: CGFloat = 34
    var sidebarDimOpacity: CGFloat = 0.45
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

    private var revealWidth: CGFloat { max(screenWidth * configuration.revealFraction, 1) }
    private var contentAcceptsTouches: Bool {
        !isOpen && motion.restingProgress == 0 && !isAnimating && dragStartProgress == nil
    }
    private var sidebarAcceptsTouches: Bool {
        isOpen && motion.restingProgress == 1 && !isAnimating && dragStartProgress == nil
    }

    var body: some View {
        ZStack(alignment: .leading) {
            ArkTheme.canvas.ignoresSafeArea()

            sidebar()
                .frame(width: revealWidth)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .modifier(SidebarMotionModifier(motion: motion, configuration: configuration))
                .allowsHitTesting(sidebarAcceptsTouches)
                .accessibilityHidden(!sidebarAcceptsTouches)

            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(CardMotionModifier(motion: motion, configuration: configuration, revealWidth: revealWidth))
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
                    } else if canBeginHorizontalDrag(startX: value.startLocation.x, dx: dx) {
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

    private func canBeginHorizontalDrag(startX: CGFloat, dx: CGFloat) -> Bool {
        if motion.progress <= 0.001 { return startX <= configuration.edgeActivationWidth && dx > 0 }
        if motion.progress >= 0.999 { return dx < 0 }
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
                .interpolatingSpring(Spring(response: 0.34, dampingRatio: 0.9), initialVelocity: initialVelocity),
                completionCriteria: .removed
            ) {
                motion.move(to: target)
            } completion: {
                completion()
            }
            // `.removed` completions can be dropped (e.g. a sheet covers the window mid-spring);
            // a stuck `isAnimating` would leave the drawer refusing every touch.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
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

private struct SidebarMotionModifier: ViewModifier {
    let motion: SidebarDrawerMotion
    let configuration: SidebarDrawerConfiguration

    func body(content: Content) -> some View {
        let p = motion.progress
        content
            .overlay {
                ArkTheme.canvas
                    .opacity(configuration.sidebarDimOpacity * (1 - p))
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .scaleEffect(configuration.sidebarClosedScale + (1 - configuration.sidebarClosedScale) * p, anchor: .leading)
    }
}

private struct CardMotionModifier: ViewModifier {
    let motion: SidebarDrawerMotion
    let configuration: SidebarDrawerConfiguration
    let revealWidth: CGFloat

    func body(content: Content) -> some View {
        let p = motion.progress
        let moving = p > 0.001
        let radius = moving ? configuration.cardCornerRadius : 0
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        content
            // Full-screen mask (ignoring safe areas) so the card's own backdrop is clipped at
            // the screen edges, not at the safe-area frame.
            .mask {
                shape.ignoresSafeArea()
            }
            .background {
                // Constant shadow on the card shape only; its layer fades with progress.
                shape
                    .fill(ArkTheme.canvas)
                    .shadow(color: .black.opacity(0.30), radius: 20, x: -4, y: 0)
                    .opacity(p)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .overlay {
                shape
                    .strokeBorder(ArkTheme.hairline, lineWidth: 1)
                    .opacity(p)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            .scaleEffect(1 - (1 - configuration.cardOpenScale) * p, anchor: .leading)
            // Keep the translation out of layout so text never re-wraps mid-swipe.
            .modifier(DrawerTranslation(x: revealWidth * p).ignoredByLayout())
    }
}

private struct DrawerTranslation: GeometryEffect {
    var x: CGFloat

    var animatableData: CGFloat {
        get { x }
        set { x = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: x, y: 0))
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
                let translation = pan.translation(in: view)
                let initialX = pan.location(in: view).x - translation.x
                return initialX <= edgeActivationWidth && velocity.x > 0
            }
            if progress >= 0.999 { return velocity.x < 0 }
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
