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

    /// Every root-level sheet goes through this one item. Five separate `.sheet` modifiers on the
    /// same view used to get stuck: a sheet that asked for the next one (Add Agent → Scan QR,
    /// Add Web Agent → Scan QR) dismissed itself and set the next flag ~0.2 s later, while UIKit
    /// was still animating the dismissal. That presentation silently failed but its flag stayed
    /// `true`, so SwiftUI believed a sheet was still up and ignored every later request
    /// (Settings / Approvals buttons appeared dead after the first-run setup).
    @State private var activeSheet: RootSheet?
    /// A sheet requested while another is up or still dismissing; shown from `onDismiss`.
    @State private var queuedSheet: RootSheet?
    @State private var sheetDismissing = false
    @State private var createRoomRequest = 0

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
                    showQRScanner: sheetBinding(.qrScanner),
                    showAddPicker: sheetBinding(.addPicker),
                    onPickPlatform: handlePickPlatform,
                    onSelectBot: { openChat($0) }
                )
            }
        }
        .tint(ArkTheme.accent)
        // No `.preferredColorScheme` here: ThemeStore already sets the windows'
        // `overrideUserInterfaceStyle` (which sheets inherit). Changing preferredColorScheme on the
        // presenter while the Settings sheet is up re-applies the override to the presentation
        // and could leave it in a stale state.
        .onAppear {
            theme.applyAll()
            autoOpenInitialChatIfNeeded()
        }
        .task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            WebBotSessionPool.shared.prewarm(
                bots: store.visibleBots,
                activeBotId: activeChatBotId,
                lastOpenedBotId: lastOpenedBotId
            )
        }
        .onChange(of: store.visibleBots.map(\.id)) { _, ids in
            // First sync after launch, or the open agent was removed/hidden.
            if !didAutoOpenInitialChat {
                autoOpenInitialChatIfNeeded()
            } else if let current = activeChatBotId, !ids.contains(current) {
                activeChatBotId = ids.first
            } else if activeChatBotId == nil, let first = ids.first, !showingRoom {
                activeChatBotId = first
            }
        }
        .sheet(item: $activeSheet, onDismiss: presentQueuedSheet) { sheet in
            switch sheet {
            case .qrScanner:
                QRScannerSheet(store: store)
            case .addPicker:
                AddBotPickerSheet(
                    store: store,
                    onPickPlatform: handlePickPlatform,
                    onOpenScanner: { present(.qrScanner) }
                )
            case .connectionChoice(let platform):
                ConnectionChoiceSheet(platform: platform) {
                    if let existingWeb = store.visibleBots.first(where: { $0.platformId == platform && $0.isStandaloneWeb }) {
                        activeSheet = nil
                        drawerSegment = .chats
                        openChat(existingWeb.id)
                    } else if let existingNative = store.visibleBots.first(where: { $0.platformId == platform && !$0.isStandaloneWeb }),
                              let converted = store.convertNativeDirectToWebSession(botId: existingNative.id) {
                        // Reuse the current row so selecting Web cannot leave the user on
                        // the old native chat while a second Web row is created beside it.
                        activeSheet = nil
                        drawerSegment = .chats
                        openChat(converted.id)
                    } else {
                        present(.addWebBot(platform))
                    }
                } onDirect: {
                    if let existing = store.ensureLocalNativeBot(for: platform) {
                        activeSheet = nil
                        drawerSegment = .chats
                        openChat(existing.id)
                    } else {
                        present(.directLogin(platform))
                    }
                }
            case .roundtable:
                RoundtableView(store: store)
                    .presentationDragIndicator(.visible)
            case .approvals:
                ApprovalsView(store: store)
                    .presentationDragIndicator(.visible)
            case .settings:
                SettingsSheetHost(store: store)
                    .presentationDragIndicator(.visible)
            case .addWebBot(let platform):
                AddStandaloneWebBotSheet(
                    store: store,
                    platform: platform,
                    onCreated: { created in
                        drawerSegment = .chats
                        openChat(created.id)
                    },
                    onSwitchToQR: { present(.qrScanner) },
                    onSwitchToNativeDirect: platform.supportsNativeMobileDirect ? {
                        if let readyBot = store.ensureLocalNativeBot(for: platform) {
                            drawerSegment = .chats
                            openChat(readyBot.id)
                        } else {
                            present(.directLogin(platform))
                        }
                    } : nil
                )
            case .directLogin(let platform):
                DirectLoginSheetRouter(store: store, platform: platform) {
                    activeSheet = nil
                    if let readyBot = store.ensureLocalNativeBot(for: platform) {
                        drawerSegment = .chats
                        openChat(readyBot.id)
                    }
                }
            }
        }
        .onChange(of: activeSheet) { old, new in
            // Dismissal started (swipe, Close button or `dismiss()`); onDismiss ends it.
            if old != nil && new == nil { sheetDismissing = true }
        }
        #if DEBUG
        .task {
            switch ProcessInfo.processInfo.environment["BOTLOFT_TEST_TAB"] {
            case "approvals": present(.approvals)
            case "sync": present(.settings)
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
                    StandaloneBotWebView(
                        store: store,
                        botId: botId,
                        onBack: openDrawer,
                        backIcon: "line.3.horizontal",
                        onSwitchToNativeDirect: { platform in
                            if let readyBot = store.ensureLocalNativeBot(for: platform) {
                                drawerSegment = .chats
                                openChat(readyBot.id)
                            } else {
                                present(.directLogin(platform))
                            }
                        }
                    )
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
            // The backdrop is drawn full-bleed by SidebarDrawer itself (behind the whole drawer),
            // so it reaches the top of the status bar instead of stopping at the safe area.
            Group {
                if drawerSegment == .rooms {
                    RoomsView(
                        store: store,
                        onOpenScanner: { present(.qrScanner) },
                        onSelectRoom: { openRoom($0) },
                        embedded: true,
                        selectedRoomId: showingRoom ? activeRoomId : nil,
                        createRoomRequest: createRoomRequest
                    )
                } else {
                    BotListView(
                        store: store,
                        showQRScanner: sheetBinding(.qrScanner),
                        showAddPicker: sheetBinding(.addPicker),
                        onPickPlatform: handlePickPlatform,
                        onSelectBot: { botId in
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            openChat(botId)
                        },
                        embedded: true,
                        selectedBotId: showingRoom ? nil : activeChatBotId,
                        drawerOpen: drawerOpen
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
                ConnectionStatusChip(store: store, onOpenSettings: { present(.settings) })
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
                    title: String(localized: "Drawer.Roundtable", defaultValue: "Roundtable"),
                    icon: "person.3"
                ) {
                    present(.roundtable)
                }
            }

            Spacer(minLength: 6)

            // Plain HStack, no GlassEffectContainer / interactive glass: inside the drawer an
            // interactive `.glassEffect` swallowed the tap (the button's hit area collapsed to the
            // bare SF Symbol and the action never fired), so these two never opened anything.
            HStack(spacing: 8) {
                if store.pairedDesktop != nil || !store.pendingApprovals.isEmpty {
                    drawerCircleButton(tab: .approvals, badge: store.pendingApprovals.count) {
                        present(.approvals)
                    }
                }
                if drawerSegment != .rooms {
                    drawerPlainCircleButton(
                        icon: "plus",
                        label: String(localized: "Drawer.AddAgent", defaultValue: "Add Agent")
                    ) {
                        present(.addPicker)
                    }
                }
                drawerCircleButton(tab: .sync, badge: 0) {
                    present(.settings)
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

    private func drawerPlainCircleButton(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 46, height: 46)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(ArkTheme.glassBorder, lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(DrawerPressStyle())
        .accessibilityLabel(label)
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
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(ArkTheme.glassBorder, lineWidth: 0.75))
                .contentShape(Circle())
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
        .buttonStyle(DrawerPressStyle())
        .accessibilityLabel(tab.label)
    }

    // MARK: - Navigation

    private func handlePickPlatform(_ platform: PlatformId) {
        if platform == .orca || platform == .hermes { return }
        if platform == .geminiOAuth {
            if let existing = store.openOrEnsureNativeGeminiOAuthBot() {
                drawerSegment = .chats
                openChat(existing.id)
            } else {
                present(.directLogin(.geminiOAuth))
            }
            return
        }
        // Web-First: tapping a platform opens its native web shell immediately in 1 tap.
        // If already added, tapping it again from the `+` sheet lets the user add another session
        // or switch to Native Direct; otherwise create & open immediately.
        if store.hasStandaloneWebBot(for: platform) {
            present(.addWebBot(platform))
            return
        }
        let created = store.ensureStandaloneWebBot(for: platform)
        drawerSegment = .chats
        openChat(created.id)
    }

    // MARK: - Sheets

    private func present(_ sheet: RootSheet) {
        if activeSheet == sheet { return }
        if activeSheet != nil || sheetDismissing {
            // Never stack a presentation on one that is still on screen or animating away.
            queuedSheet = sheet
            activeSheet = nil
            // Safety net: if UIKit never reports the dismissal, don't leave the queue stuck.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                if activeSheet == nil, queuedSheet != nil { presentQueuedSheet() }
            }
        } else {
            activeSheet = sheet
        }
    }

    private func presentQueuedSheet() {
        sheetDismissing = false
        guard let next = queuedSheet else { return }
        queuedSheet = nil
        DispatchQueue.main.async { activeSheet = next }
    }

    /// Bool bridge for child views that still take `showQRScanner` / `showAddPicker` bindings.
    private func sheetBinding(_ sheet: RootSheet) -> Binding<Bool> {
        Binding(
            get: { activeSheet == sheet },
            set: { show in
                if show { present(sheet) } else if activeSheet == sheet { activeSheet = nil }
            }
        )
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
        let bots = store.visibleBots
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
            #if DEBUG
            drawerOpen = ProcessInfo.processInfo.environment["BOTLOFT_TEST_TAB"] == "drawer"
            #else
            drawerOpen = false
            #endif
        }
    }
}

// MARK: - Drawer pieces

private enum RootSheet: Identifiable, Equatable {
    case qrScanner
    case addPicker
    case roundtable
    case approvals
    case settings
    case connectionChoice(PlatformId)
    case addWebBot(PlatformId)
    case directLogin(PlatformId)

    var id: String {
        switch self {
        case .qrScanner: return "qr"
        case .addPicker: return "add"
        case .roundtable: return "roundtable"
        case .approvals: return "approvals"
        case .settings: return "settings"
        case .connectionChoice(let platform): return "connection-\(platform.rawValue)"
        case .addWebBot(let platform): return "web-\(platform.rawValue)"
        case .directLogin(let platform): return "direct-\(platform.rawValue)"
        }
    }
}

private struct ConnectionChoiceSheet: View {
    @Environment(\.dismiss) private var dismiss
    let platform: PlatformId
    let onWeb: () -> Void
    let onDirect: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Capsule()
                .fill(ArkTheme.hairline)
                .frame(width: 38, height: 4)
                .padding(.top, 8)

            PlatformIconView(platform: platform, size: 40)
                .padding(.top, 6)

            VStack(spacing: 5) {
                Text(String(localized: "AddAgent.Connection.Title", defaultValue: "Choose connection method"))
                    .font(ArkFont.bold(19))
                Text(platform.displayName)
                    .font(ArkFont.regular(13))
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 10) {
                Button(action: onWeb) {
                    connectionChoiceRow(
                        title: String(localized: "AddAgent.Connection.Web", defaultValue: "Web Session"),
                        subtitle: String(localized: "AddAgent.Connection.WebSubtitle", defaultValue: "Open the official website in an isolated in-app session."),
                        icon: "safari"
                    )
                }
                .buttonStyle(.plain)

                Button(action: onDirect) {
                    connectionChoiceRow(
                        title: String(localized: "AddAgent.Connection.Direct", defaultValue: "Native Direct"),
                        subtitle: String(localized: "AddAgent.Connection.DirectSubtitle", defaultValue: "Connect directly from this iPhone."),
                        icon: "bolt.horizontal.fill"
                    )
                }
                .buttonStyle(.plain)
            }

            Button(String(localized: "Cancel")) { dismiss() }
                .font(ArkFont.medium(14))
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .presentationDetents([.height(330)])
        .presentationDragIndicator(.hidden)
    }

    private func connectionChoiceRow(title: String, subtitle: String, icon: String) -> some View {
        HStack(spacing: 13) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(ArkTheme.accent)
                .frame(width: 34, height: 34)
                .background(ArkTheme.accent.opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(ArkFont.semibold(14))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(ArkFont.regular(11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(ArkTheme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(ArkTheme.hairline, lineWidth: 0.8))
    }
}

private struct DirectLoginSheetRouter: View {
    @Bindable var store: BotLoftStore
    let platform: PlatformId
    let onDismiss: () -> Void

    var body: some View {
        switch platform {
        case .hark:
            HarkDirectLoginSheet(store: store, onDismiss: onDismiss)
        case .geminiWeb:
            GeminiWebDirectLoginSheet(store: store, onDismiss: onDismiss)
        case .geminiOAuth:
            GeminiOAuthLoginSheet(store: store, onDismiss: onDismiss)
        case .dot:
            DotDirectLoginSheet(store: store, onDismiss: onDismiss)
        case .metaMuse:
            MuseDirectLoginSheet(store: store, onDismiss: onDismiss)
        default:
            EmptyView()
        }
    }
}

/// Visible pressed state for drawer buttons (they no longer use interactive glass).
private struct DrawerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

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

/// On-device direct status chip (falls back to desktop status only if a desktop is paired).
struct ConnectionStatusChip: View {
    @Bindable var store: BotLoftStore
    let onOpenSettings: () -> Void

    var body: some View {
        let dotColor: Color = {
            if store.pairedDesktop != nil {
                switch store.connectionState {
                case .connected: return ArkTheme.emerald
                case .connecting: return ArkTheme.amber
                case .offline, .unpaired: return store.hasStandaloneBots ? ArkTheme.emerald : .gray
                }
            }
            return store.signedInDirectCount > 0 || store.hasStandaloneBots ? ArkTheme.emerald : ArkTheme.accent
        }()
        let label: String = {
            if store.pairedDesktop != nil {
                switch store.connectionState {
                case .connected(let host, _): return host
                case .connecting: return String(localized: "Connecting")
                case .offline(let host):
                    return store.hasStandaloneBots
                        ? String(localized: "Status.OnDevice", defaultValue: "On-Device")
                        : String.localizedStringWithFormat(String(localized: "%@ · Offline"), host)
                case .unpaired:
                    return String(localized: "Status.OnDevice", defaultValue: "On-Device")
                }
            }
            if store.signedInDirectCount > 0 {
                return String.localizedStringWithFormat(
                    String(localized: "Status.DirectCount", defaultValue: "Direct · %lld"),
                    store.signedInDirectCount
                )
            }
            return String(localized: "Status.OnDevice", defaultValue: "On-Device")
        }()

        return Button {
            if store.pairedDesktop != nil, !store.connectionState.isBridgeConnected {
                Task { await store.reconnectDesktop() }
            } else {
                onOpenSettings()
            }
        } label: {
            HStack(spacing: 4) {
                LivingPulseDot(color: dotColor, size: 6, animated: store.signedInDirectCount > 0 || store.connectionState.isBridgeConnected)
                Text(label)
                    .font(ArkFont.medium(11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 7)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(ArkTheme.glassBorder, lineWidth: 0.75))
            .contentShape(Capsule())
        }
        .buttonStyle(DrawerPressStyle())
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
