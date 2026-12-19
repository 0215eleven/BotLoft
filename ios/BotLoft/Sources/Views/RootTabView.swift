import SwiftUI
import UIKit

enum BotLoftTab: Hashable, CaseIterable {
    case chats
    case rooms
    case approvals
    case sync

    var label: String {
        switch self {
        case .chats: return String(localized: "Tab.Chats", defaultValue: "Chats")
        case .rooms: return String(localized: "Tab.Rooms", defaultValue: "Rooms")
        case .approvals: return String(localized: "Tab.Approvals", defaultValue: "Approvals")
        case .sync: return String(localized: "Tab.Settings", defaultValue: "Settings")
        }
    }

    var icon: String {
        switch self {
        // One family: outline symbols that switch to their .fill variant when selected.
        case .chats: return "bubble.left.and.bubble.right"
        case .rooms: return "rectangle.3.group.bubble"
        case .approvals: return "checkmark.shield"
        case .sync: return "gearshape"
        }
    }
}

struct RootTabView: View {
    @Bindable var store: BotLoftStore
    @State private var selectedTab: BotLoftTab = .chats
    @State private var activeChatBotId: String? = nil
    @State private var activeRoomId: String? = nil
    @State private var showQRScanner = false
    @State private var showAddPicker = false
    @State private var pendingWebPlatform: PlatformId? = nil
    @Namespace private var dockNamespace

    /// Interactive edge-swipe-back offset of the detail page (0 = fully shown).
    @State private var backDragOffset: CGFloat = 0
    @State private var containerWidth: CGFloat = 390
    /// Launch straight into a conversation once per app launch.
    @State private var didAutoOpenInitialChat = false
    @AppStorage("botloft.lastOpenedBotId") private var lastOpenedBotId: String = ""
    private let theme = ThemeStore.shared

    init(store: BotLoftStore) {
        self._store = Bindable(store)
    }

    private func handlePickPlatform(_ platform: PlatformId) {
        if platform == .orca || platform == .hermes { return }
        pendingWebPlatform = platform
    }

    private var showingDetail: Bool {
        (selectedTab == .chats && activeChatBotId != nil) ||
        (selectedTab == .rooms && activeRoomId != nil)
    }

    private func openChat(_ botId: String, animated: Bool = true) {
        lastOpenedBotId = botId
        if animated {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                activeChatBotId = botId
            }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { activeChatBotId = botId }
        }
    }

    /// On launch, skip the list and open the last-used agent (or the first one) directly.
    /// With no agents yet, the original list / onboarding stays.
    private func autoOpenInitialChatIfNeeded() {
        guard !didAutoOpenInitialChat else { return }
        didAutoOpenInitialChat = true
        let bots = store.snapshot.bots
        guard !bots.isEmpty, selectedTab == .chats, activeChatBotId == nil else { return }
        let target = bots.first { $0.id == lastOpenedBotId }
            ?? bots.first { $0.pinned == true }
            ?? bots[0]
        openChat(target.id, animated: false)
    }

    private func closeChat() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            activeChatBotId = nil
        }
    }

    private func closeRoom() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            activeRoomId = nil
        }
    }

    @ViewBuilder
    private var chatsRootView: some View {
        BotListView(
            store: store,
            showQRScanner: $showQRScanner,
            showAddPicker: $showAddPicker,
            onPickPlatform: handlePickPlatform,
            onSelectBot: { botId in
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                openChat(botId)
            }
        )
    }

    @ViewBuilder
    private var roomsRootView: some View {
        RoomsView(
            store: store,
            onOpenScanner: { showQRScanner = true },
            onSelectRoom: { roomId in
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    activeRoomId = roomId
                }
            }
        )
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .chats:
            chatsRootView
        case .rooms:
            roomsRootView
        case .approvals:
            ApprovalsView(store: store)
        case .sync:
            SyncSettingsView(store: store, showQRScanner: $showQRScanner)
        }
    }

    /// Fraction of the swipe-back gesture completed (0…1).
    private var backProgress: CGFloat {
        guard containerWidth > 0 else { return 0 }
        return min(1, max(0, backDragOffset / containerWidth))
    }

    /// Left-edge pan that drags the detail page off to the right, like a UINavigationController pop.
    /// The detail pages are custom overlays (no navigation stack), so the system
    /// interactivePopGestureRecognizer never existed for them; this restores the gesture.
    private func edgeSwipeBackGesture(onClose: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                let dx = value.translation.width
                // Ignore mostly-vertical drags so scrolling near the edge still works.
                if backDragOffset == 0, abs(value.translation.height) > abs(dx) { return }
                backDragOffset = max(0, dx)
            }
            .onEnded { value in
                let width = max(containerWidth, 1)
                let shouldClose = value.translation.width > width * 0.33
                    || value.predictedEndTranslation.width > width * 0.62
                if shouldClose {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.92)) {
                        backDragOffset = width
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            onClose()
                            backDragOffset = 0
                        }
                    }
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) {
                        backDragOffset = 0
                    }
                }
            }
    }

    private func edgeSwipeStrip(onClose: @escaping () -> Void) -> some View {
        Color.clear
            .frame(width: 20)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(edgeSwipeBackGesture(onClose: onClose))
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }

    @available(iOS 26.0, *)
    private var nativeLiquidGlassTabView: some View {
        TabView(selection: $selectedTab) {
            Tab(BotLoftTab.chats.label, systemImage: BotLoftTab.chats.icon, value: BotLoftTab.chats) {
                chatsRootView
            }
            Tab(BotLoftTab.rooms.label, systemImage: BotLoftTab.rooms.icon, value: BotLoftTab.rooms) {
                roomsRootView
            }
            Tab(BotLoftTab.approvals.label, systemImage: BotLoftTab.approvals.icon, value: BotLoftTab.approvals) {
                ApprovalsView(store: store)
            }
            .badge(store.pendingApprovals.count)
            Tab(BotLoftTab.sync.label, systemImage: BotLoftTab.sync.icon, value: BotLoftTab.sync) {
                SyncSettingsView(store: store, showQRScanner: $showQRScanner)
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(ArkTheme.accent)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ArkTheme.canvas.ignoresSafeArea()

            // Keep the source list mounted, so closing a detail returns to the same scroll position and filters.
            Group {
                if #available(iOS 26.0, *) {
                    nativeLiquidGlassTabView
                } else {
                    tabContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(!showingDetail)
            .accessibilityHidden(showingDetail)
            // While swiping back, the list fades in and slides from a slight parallax offset.
            .opacity(showingDetail ? Double(min(1, backProgress * 1.6)) : 1)
            .offset(x: showingDetail ? -(1 - backProgress) * containerWidth * 0.22 : 0)

            if let botId = activeChatBotId, selectedTab == .chats {
                Group {
                    if store.snapshot.bots.first(where: { $0.id == botId })?.isStandaloneWeb == true {
                        StandaloneBotWebView(store: store, botId: botId, onBack: closeChat)
                    } else {
                        ChatView(
                            store: store,
                            botId: botId,
                            onBack: closeChat,
                            onSwitchBot: { newId in
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                openChat(newId, animated: false)
                            }
                        )
                    }
                }
                .id(botId)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .shadow(color: .black.opacity(backDragOffset > 0 ? 0.16 : 0), radius: 18, x: -6)
                .offset(x: backDragOffset)
                .overlay(alignment: .leading) {
                    edgeSwipeStrip { activeChatBotId = nil }
                }
                .transition(.move(edge: .trailing))
            } else if let roomId = activeRoomId, selectedTab == .rooms {
                RoomChatView(store: store, roomId: roomId, onBack: closeRoom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .shadow(color: .black.opacity(backDragOffset > 0 ? 0.16 : 0), radius: 18, x: -6)
                    .offset(x: backDragOffset)
                    .overlay(alignment: .leading) {
                        edgeSwipeStrip { activeRoomId = nil }
                    }
                    .transition(.move(edge: .trailing))
            }

            if !showingDetail {
                if #unavailable(iOS 26.0) {
                    floatingDock
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            containerWidth = newWidth
        }
        .tint(ArkTheme.accent)
        .preferredColorScheme(theme.mode.colorScheme)
        .onAppear {
            theme.applyAll()
            autoOpenInitialChatIfNeeded()
        }
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet(store: store)
        }
        .sheet(isPresented: $showAddPicker) {
            AddBotPickerSheet(
                store: store,
                onPickPlatform: handlePickPlatform,
                onOpenScanner: { showQRScanner = true }
            )
        }
        .sheet(item: $pendingWebPlatform) { platform in
            AddStandaloneWebBotSheet(
                store: store,
                platform: platform,
                onCreated: { created in
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        selectedTab = .chats
                    }
                    openChat(created.id)
                },
                onSwitchToQR: { showQRScanner = true }
            )
        }
        #if DEBUG
        .task {
            switch ProcessInfo.processInfo.environment["BOTLOFT_TEST_TAB"] {
            case "approvals": selectedTab = .approvals
            case "sync": selectedTab = .sync
            default: break
            }
            if let openBot = ProcessInfo.processInfo.environment["BOTLOFT_TEST_OPEN_BOT"], !openBot.isEmpty {
                try? await Task.sleep(nanoseconds: 350_000_000)
                if store.snapshot.bots.contains(where: { $0.id == openBot }) {
                    activeChatBotId = openBot
                }
            }
        }
        #endif
    }

    private var floatingDock: some View {
        LiquidGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(BotLoftTab.allCases, id: \.self) { tab in
                    let active = selectedTab == tab
                    let badge = tab == .approvals ? store.pendingApprovals.count : 0

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.78)) {
                            activeChatBotId = nil
                            activeRoomId = nil
                            selectedTab = tab
                        }
                    } label: {
                        VStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: tab.icon)
                                    .symbolVariant(active ? .fill : .none)
                                    .font(.system(size: 17, weight: .medium))
                                    .frame(width: 26, height: 22)
                                    .foregroundStyle(active ? AnyShapeStyle(ArkTheme.accentGradient) : AnyShapeStyle(Color.secondary))

                                if badge > 0 {
                                    Text(badge > 9 ? "9+" : "\(badge)")
                                        .font(ArkFont.mono(9))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .frame(minWidth: 14, minHeight: 14)
                                        .background(ArkTheme.amber, in: Capsule())
                                        .offset(x: 8, y: -5)
                                }
                            }

                            Text(tab.label)
                                .font(ArkFont.semibold(10.5))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .foregroundStyle(active ? ArkTheme.accent : Color.secondary)
                        }
                        .frame(width: 66, height: 50)
                        .contentShape(Capsule())
                        .background {
                            if active {
                                Capsule()
                                    .fill(ArkTheme.accent.opacity(0.15))
                                    .matchedGeometryEffect(id: "dock-pill", in: dockNamespace)
                            }
                        }
                    }
                    .accessibilityLabel(tab.label)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .buttonStyle(.plain)
                }
            }
            .padding(5)
            .liquidGlassCapsule(interactive: true)
        }
    }
}
