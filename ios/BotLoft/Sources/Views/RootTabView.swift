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
        case .chats: return "bubble.left.and.bubble.right"
        case .rooms: return "rectangle.3.group.bubble"
        case .approvals: return "checkmark.shield"
        case .sync: return "gearshape"
        }
    }
}

/// Phone layout (modeled on Link Harness iOS): a side drawer with the agent / room list under a
/// full-screen chat card. The app opens on the chat card (last-used agent, else pinned, else
/// first). Swipe right from the card's left edge or tap the ☰ button to reveal the list; swipe
/// left, tap the card strip, or pick a row to go back. Approvals and Settings open from the
/// drawer's bottom bar, so no tab bar ever covers the composer.
struct RootTabView: View {
    @Bindable var store: BotLoftStore

    @State private var drawerOpen = false
    @State private var drawerSegment: BotLoftTab = .chats
    @State private var activeChatBotId: String? = nil
    @State private var activeRoomId: String? = nil
    /// Which conversation the chat card shows: an agent chat or a collaboration room.
    @State private var showingRoom = false

    @State private var showQRScanner = false
    @State private var showAddPicker = false
    @State private var showApprovals = false
    @State private var showSettings = false
    @State private var createRoomRequest = 0
    @State private var pendingWebPlatform: PlatformId? = nil

    @State private var didAutoOpenInitialChat = false
    @AppStorage("botloft.lastOpenedBotId") private var lastOpenedBotId: String = ""
    private let theme = ThemeStore.shared

    init(store: BotLoftStore) {
        self._store = Bindable(store)
    }

    private var hasBots: Bool { !store.snapshot.bots.isEmpty }

    var body: some View {
        Group {
            if hasBots || !store.snapshot.collaborationRooms.isEmpty {
                SidebarDrawer(isOpen: $drawerOpen) {
                    drawerSidebar
                } content: {
                    chatCard
                }
            } else {
                // Nothing synced yet: the original onboarding (pair / add an agent), full screen.
                BotListView(
                    store: store,
                    showQRScanner: $showQRScanner,
                    showAddPicker: $showAddPicker,
                    onPickPlatform: handlePickPlatform,
                    onSelectBot: { openChat($0) }
                )
            }
        }
        .tint(ArkTheme.accent)
        .preferredColorScheme(theme.mode.colorScheme)
        .onAppear {
            theme.applyAll()
            autoOpenInitialChatIfNeeded()
        }
        .onChange(of: store.snapshot.bots.map(\.id)) { _, ids in
            // First sync after launch, or the open agent was removed on desktop.
            if !didAutoOpenInitialChat {
                autoOpenInitialChatIfNeeded()
            } else if let current = activeChatBotId, !ids.contains(current) {
                activeChatBotId = ids.first
            } else if activeChatBotId == nil, let first = ids.first, !showingRoom {
                activeChatBotId = first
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
        .sheet(isPresented: $showApprovals) {
            ApprovalsView(store: store)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheetHost(store: store)
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $pendingWebPlatform) { platform in
            AddStandaloneWebBotSheet(
                store: store,
                platform: platform,
                onCreated: { created in
                    drawerSegment = .chats
                    openChat(created.id)
                },
                onSwitchToQR: { showQRScanner = true }
            )
        }
        #if DEBUG
        .task {
            switch ProcessInfo.processInfo.environment["BOTLOFT_TEST_TAB"] {
            case "approvals": showApprovals = true
            case "sync": showSettings = true
            case "drawer": drawerOpen = true
            default: break
            }
            if let openBot = ProcessInfo.processInfo.environment["BOTLOFT_TEST_OPEN_BOT"], !openBot.isEmpty {
                try? await Task.sleep(nanoseconds: 350_000_000)
                if store.snapshot.bots.contains(where: { $0.id == openBot }) {
                    openChat(openBot)
                }
            }
        }
        #endif
    }

    // MARK: - Chat card

    @ViewBuilder
    private var chatCard: some View {
        if showingRoom, let roomId = activeRoomId {
            RoomChatView(store: store, roomId: roomId, onBack: openDrawer, backIcon: "line.3.horizontal")
                .id("room-\(roomId)")
        } else if let botId = activeChatBotId, store.snapshot.bots.contains(where: { $0.id == botId }) {
            Group {
                if store.snapshot.bots.first(where: { $0.id == botId })?.isStandaloneWeb == true {
                    StandaloneBotWebView(store: store, botId: botId, onBack: openDrawer, backIcon: "line.3.horizontal")
                } else {
                    ChatView(
                        store: store,
                        botId: botId,
                        onBack: openDrawer,
                        onSwitchBot: { newId in
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            openChat(newId)
                        },
                        backIcon: "line.3.horizontal"
                    )
                }
            }
            .id(botId)
        } else {
            emptyCard
        }
    }

    /// Card shown when nothing is selected (e.g. only rooms are synced and none is open yet).
    private var emptyCard: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "sidebar.left")
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(.secondary)
            Button {
                openDrawer()
            } label: {
                Text(String(localized: "Drawer.Open", defaultValue: "Open List"))
                    .font(ArkFont.semibold(13.5))
                    .foregroundStyle(ArkTheme.onInk)
                    .padding(.horizontal, 18)
                    .frame(height: 40)
                    .background(ArkTheme.ink, in: Capsule())
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            Button(action: openDrawer) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .liquidGlassCircle(interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .accessibilityLabel(String(localized: "Drawer.Open", defaultValue: "Open List"))
        }
        .background { ArkBackdrop() }
    }

    // MARK: - Drawer

    private var drawerSidebar: some View {
        ZStack(alignment: .top) {
            ArkBackdrop()

            Group {
                if drawerSegment == .rooms {
                    RoomsView(
                        store: store,
                        onOpenScanner: { showQRScanner = true },
                        onSelectRoom: { openRoom($0) },
                        embedded: true,
                        selectedRoomId: showingRoom ? activeRoomId : nil,
                        createRoomRequest: createRoomRequest
                    )
                } else {
                    BotListView(
                        store: store,
                        showQRScanner: $showQRScanner,
                        showAddPicker: $showAddPicker,
                        onPickPlatform: handlePickPlatform,
                        onSelectBot: { botId in
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            openChat(botId)
                        },
                        embedded: true,
                        selectedBotId: showingRoom ? nil : activeChatBotId
                    )
                }
            }
            // Fill the column even when the list / empty state is short, so the header hugs the
            // top safe area and the bottom bar sits on the bottom one (never vertically centered).
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .safeAreaInset(edge: .top, spacing: 0) {
                drawerHeader
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                drawerBottomBar
            }
        }
    }

    private var drawerHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image("BotLoftLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text("BotLoft")
                    .font(ArkFont.bold(20))
                    .tracking(-0.4)
                Spacer(minLength: 6)
                ConnectionStatusChip(store: store, onPair: { showQRScanner = true })
            }

            DrawerSegmentedControl(selection: $drawerSegment)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var drawerBottomBar: some View {
        HStack(spacing: 10) {
            if drawerSegment == .rooms {
                if store.canCreateRooms {
                    primaryPill(
                        title: String(localized: "Drawer.NewRoom", defaultValue: "New Room"),
                        icon: "plus.bubble"
                    ) {
                        createRoomRequest &+= 1
                    }
                }
            } else {
                primaryPill(
                    title: String(localized: "Drawer.AddAgent", defaultValue: "Add Agent"),
                    icon: "square.and.pencil"
                ) {
                    showAddPicker = true
                }
            }

            Spacer(minLength: 6)

            LiquidGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    drawerCircleButton(tab: .approvals, badge: store.pendingApprovals.count) {
                        showApprovals = true
                    }
                    drawerCircleButton(tab: .sync, badge: 0) {
                        showSettings = true
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func primaryPill(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                Text(title)
                    .font(ArkFont.semibold(14))
                    .lineLimit(1)
            }
            .foregroundStyle(ArkTheme.onInk)
            .padding(.horizontal, 18)
            .frame(height: 46)
            .background(ArkTheme.ink, in: Capsule())
            .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
    }

    private func drawerCircleButton(tab: BotLoftTab, badge: Int, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: tab.icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 46, height: 46)
                .liquidGlassCircle(interactive: true)
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 9 ? "9+" : "\(badge)")
                            .font(ArkFont.mono(9))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(ArkTheme.amber, in: Capsule())
                            .offset(x: 2, y: -2)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.label)
    }

    // MARK: - Navigation

    private func handlePickPlatform(_ platform: PlatformId) {
        if platform == .orca || platform == .hermes { return }
        pendingWebPlatform = platform
    }

    private func openDrawer() {
        drawerOpen = true
    }

    /// Show an agent's conversation in the chat card and slide the drawer closed.
    private func openChat(_ botId: String) {
        lastOpenedBotId = botId
        activeChatBotId = botId
        showingRoom = false
        drawerOpen = false
    }

    private func openRoom(_ roomId: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        activeRoomId = roomId
        showingRoom = true
        drawerOpen = false
    }

    /// On launch, open the last-used agent (or the first pinned / first one) directly in the chat
    /// card. With nothing synced yet, this runs again on the first snapshot.
    private func autoOpenInitialChatIfNeeded() {
        guard !didAutoOpenInitialChat else { return }
        let bots = store.snapshot.bots
        guard !bots.isEmpty else { return }
        didAutoOpenInitialChat = true
        let target = bots.first { $0.id == lastOpenedBotId }
            ?? bots.first { $0.pinned == true }
            ?? bots[0]
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            activeChatBotId = target.id
            showingRoom = false
            drawerOpen = false
        }
    }
}

// MARK: - Drawer pieces

/// Glass two-way switch at the top of the drawer: 对话 / 群聊.
private struct DrawerSegmentedControl: View {
    @Binding var selection: BotLoftTab
    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 0) {
            segment(.chats)
            segment(.rooms)
        }
        .padding(4)
        .liquidGlassCapsule(interactive: false)
    }

    private func segment(_ tab: BotLoftTab) -> some View {
        let active = selection == tab
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                selection = tab
            }
        } label: {
            Text(tab.label)
                .font(active ? ArkFont.semibold(14) : ArkFont.medium(14))
                .foregroundStyle(active ? ArkTheme.accent : Color.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background {
                    if active {
                        Capsule()
                            .fill(ArkTheme.accent.opacity(0.16))
                            .matchedGeometryEffect(id: "drawer-segment", in: namespace)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Paired-computer status chip (like Link Harness's device picker): tap to reconnect or pair.
struct ConnectionStatusChip: View {
    @Bindable var store: BotLoftStore
    let onPair: () -> Void

    var body: some View {
        let dotColor: Color = {
            switch store.connectionState {
            case .connected: return ArkTheme.emerald
            case .connecting: return ArkTheme.amber
            case .offline, .unpaired: return store.hasStandaloneBots ? ArkTheme.emerald : .gray
            }
        }()
        let label: String = {
            switch store.connectionState {
            case .connected(let host, _): return host
            case .connecting: return String(localized: "Connecting")
            case .offline(let host): return store.hasStandaloneBots ? String(localized: "Standalone") : String.localizedStringWithFormat(String(localized: "%@ · Offline"), host)
            case .unpaired: return store.hasStandaloneBots ? String(localized: "Standalone") : String(localized: "Not Paired")
            }
        }()

        return Button {
            if store.pairedDesktop != nil, !store.connectionState.isBridgeConnected {
                Task { await store.reconnectDesktop() }
            } else if store.pairedDesktop == nil {
                onPair()
            }
        } label: {
            HStack(spacing: 4) {
                LivingPulseDot(color: dotColor, size: 6, animated: store.connectionState.isBridgeConnected)
                Text(label)
                    .font(ArkFont.medium(11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 7)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .liquidGlassCapsule(interactive: true)
        }
        .buttonStyle(.plain)
    }
}

/// Settings in a sheet, with its own QR scanner sheet so the two never fight over presentation.
private struct SettingsSheetHost: View {
    @Bindable var store: BotLoftStore
    @State private var showQRScanner = false

    var body: some View {
        SyncSettingsView(store: store, showQRScanner: $showQRScanner)
            .sheet(isPresented: $showQRScanner) {
                QRScannerSheet(store: store)
            }
    }
}
