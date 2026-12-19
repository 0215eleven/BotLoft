import SwiftUI
import UIKit

enum BotLoftTab: Hashable, CaseIterable {
    case chats
    case rooms
    case approvals
    case sync

    var label: String {
        switch self {
        case .chats: return String(localized: "Chats")
        case .rooms: return String(localized: "Rooms")
        case .approvals: return String(localized: "Approvals")
        case .sync: return String(localized: "Sync")
        }
    }

    var icon: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right.fill"
        case .rooms: return "person.3.fill"
        case .approvals: return "checkmark.shield.fill"
        case .sync: return "dot.radiowaves.left.and.right"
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

    private func handlePickPlatform(_ platform: PlatformId) {
        if platform == .orca || platform == .hermes { return }
        pendingWebPlatform = platform
    }

    private var showingDetail: Bool {
        (selectedTab == .chats && activeChatBotId != nil) ||
        (selectedTab == .rooms && activeRoomId != nil)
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
                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                    activeChatBotId = botId
                }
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
            .opacity(showingDetail ? 0 : 1)

            if let botId = activeChatBotId, selectedTab == .chats {
                Group {
                    if store.snapshot.bots.first(where: { $0.id == botId })?.isStandaloneWeb == true {
                        StandaloneBotWebView(store: store, botId: botId, onBack: closeChat)
                    } else {
                        ChatView(store: store, botId: botId, onBack: closeChat)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let roomId = activeRoomId, selectedTab == .rooms {
                RoomChatView(store: store, roomId: roomId, onBack: closeRoom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if !showingDetail {
                if #unavailable(iOS 26.0) {
                    floatingDock
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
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
                        activeChatBotId = created.id
                    }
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
        LiquidGlassContainer(spacing: 4) {
            HStack(spacing: 4) {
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
                        HStack(spacing: 6) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 14.5, weight: .semibold))

                                if badge > 0 {
                                    Text(badge > 9 ? "9+" : "\(badge)")
                                        .font(ArkFont.mono(9))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .frame(minWidth: 14, minHeight: 14)
                                        .background(ArkTheme.amber, in: Capsule())
                                        .offset(x: 7, y: -6)
                                }
                            }

                            if active {
                                Text(tab.label)
                                    .font(ArkFont.semibold(12.5))
                                    .lineLimit(1)
                                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                            }
                        }
                        .foregroundStyle(active ? Color.primary : Color.secondary)
                        .padding(.horizontal, active ? 16 : 14)
                        .frame(height: 42)
                        .background {
                            if active {
                                Capsule()
                                    .fill(Color.primary.opacity(0.11))
                                    .matchedGeometryEffect(id: "dock-pill", in: dockNamespace)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(5)
            .liquidGlassCapsule(interactive: true)
        }
    }
}
