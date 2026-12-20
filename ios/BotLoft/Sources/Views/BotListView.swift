import SwiftUI
import UIKit

struct BotListView: View {
    @Bindable var store: BotLoftStore
    @Binding var showQRScanner: Bool
    @Binding var showAddPicker: Bool
    let onPickPlatform: (PlatformId) -> Void
    let onSelectBot: (String) -> Void
    /// Inside the side drawer: no own backdrop / top bar (the drawer supplies them).
    var embedded: Bool = false
    /// Conversation currently shown in the chat card, highlighted in the drawer list.
    var selectedBotId: String? = nil
    /// Whether the enclosing drawer is currently open (resets any revealed row when closed).
    var drawerOpen: Bool = true

    @State private var glowBreath = false
    @State private var openSwipeBotId: String? = nil
    @State private var pendingDeleteBot: SyncedBot? = nil
    @State private var pendingRenameBot: SyncedBot? = nil
    @State private var renameText: String = ""
    @State private var pendingDirectLoginPlatform: PlatformId? = nil
    @State private var scrollViewportRect: CGRect = .zero
    @State private var rowsStackRect: CGRect = .zero

    var body: some View {
        ZStack(alignment: .top) {
            if !embedded {
                ArkBackdrop()
            }

            Group {
                if store.snapshot.bots.isEmpty {
                    signatureOnboarding
                } else if store.visibleBots.isEmpty {
                    allBotsHiddenState
                } else {
                    workspaceFeed
                }
            }
            .liquidGlassScrollEdge()
            .safeAreaInset(edge: .top, spacing: 0) {
                if !embedded {
                    topBar
                }
            }
        }
        .onChange(of: selectedBotId) { _, _ in
            if openSwipeBotId != nil {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                    openSwipeBotId = nil
                }
            }
        }
        .onChange(of: drawerOpen) { _, open in
            if !open && openSwipeBotId != nil {
                openSwipeBotId = nil
            }
        }
        .onDisappear {
            openSwipeBotId = nil
            DrawerGestureGate.shared.botListSwipeRect = .zero
        }
        #if DEBUG
        .task {
            if let swipeBot = ProcessInfo.processInfo.environment["BOTLOFT_TEST_SWIPE_BOT"],
               !swipeBot.isEmpty {
                try? await Task.sleep(nanoseconds: 450_000_000)
                if store.visibleBots.contains(where: { $0.id == swipeBot }) {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        openSwipeBotId = swipeBot
                    }
                }
            }
        }
        #endif
        .alert(
            String(localized: "BotList.Rename.Title", defaultValue: "Rename"),
            isPresented: Binding(
                get: { pendingRenameBot != nil },
                set: { if !$0 { pendingRenameBot = nil } }
            )
        ) {
            TextField(
                String(localized: "BotList.Rename.Placeholder", defaultValue: "Name"),
                text: $renameText
            )
            Button(String(localized: "Cancel"), role: .cancel) {
                pendingRenameBot = nil
            }
            Button(String(localized: "BotList.Rename.Save", defaultValue: "Save")) {
                if let target = pendingRenameBot {
                    store.renameBot(botId: target.id, to: renameText)
                }
                pendingRenameBot = nil
            }
        } message: {
            Text(String(localized: "BotList.Rename.Message", defaultValue: "Only changes the name on this device. Leave empty to restore the default name."))
        }
        .confirmationDialog(
            String(localized: "Remove Standalone Bot?"),
            isPresented: Binding(
                get: { pendingDeleteBot != nil },
                set: { if !$0 { pendingDeleteBot = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Remove and Clear Local Sign-In"), role: .destructive) {
                guard let target = pendingDeleteBot else { return }
                pendingDeleteBot = nil
                Task {
                    await WebBotSessionPool.shared.deleteStandaloneBot(botId: target.id, from: store)
                }
            }
            Button(String(localized: "Cancel"), role: .cancel) {
                pendingDeleteBot = nil
            }
        } message: {
            Text(String(localized: "Removes this standalone bot and its cookies from this device only. The desktop app is unaffected."))
        }
        .sheet(item: $pendingDirectLoginPlatform) { platform in
            switch platform {
            case .hark:
                HarkDirectLoginSheet(store: store) {
                    pendingDirectLoginPlatform = nil
                }
            case .geminiWeb:
                GeminiWebDirectLoginSheet(store: store) {
                    pendingDirectLoginPlatform = nil
                }
            case .geminiOAuth:
                GeminiOAuthLoginSheet(store: store) {
                    pendingDirectLoginPlatform = nil
                }
            case .dot:
                DotDirectLoginSheet(store: store) {
                    pendingDirectLoginPlatform = nil
                }
            case .metaMuse:
                MuseDirectLoginSheet(store: store) {
                    pendingDirectLoginPlatform = nil
                }
            default:
                EmptyView()
            }
        }
    }

    // MARK: - Editorial Header Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image("BotLoftLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)

                Text("BotLoft")
                    .font(ArkFont.bold(19))
                    .tracking(-0.4)
                    .foregroundStyle(.primary)
            }

            if !store.snapshot.bots.isEmpty {
                inlineConnectionChip
            }

            Spacer(minLength: 4)

            LiquidGlassContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        showAddPicker = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .liquidGlassCircle(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Add Standalone Agent"))
                    // QR pairing lives in the Add Agent sheet (and Settings), not in the top bar.
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var inlineConnectionChip: some View {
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
            }
        } label: {
            HStack(spacing: 4) {
                LivingPulseDot(
                    color: dotColor,
                    size: 6,
                    animated: store.signedInDirectCount > 0 || store.connectionState.isBridgeConnected
                )
                Text(label)
                    .font(ArkFont.medium(11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 7)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .liquidGlassCapsule(interactive: store.pairedDesktop != nil)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Signature Living Onboarding (Pick Any Platform Right Away!)

    private let onboardingColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    private var signatureOnboarding: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                // Compact living 4-color prismatic orbital emblem
                ZStack {
                    Circle()
                        .fill(ArkTheme.prismBlue.opacity(0.18))
                        .frame(width: 78, height: 78)
                        .blur(radius: 18)
                        .offset(x: -16, y: -8)
                    Circle()
                        .fill(ArkTheme.prismViolet.opacity(0.16))
                        .frame(width: 76, height: 76)
                        .blur(radius: 18)
                        .offset(x: 16, y: -6)
                    Circle()
                        .fill(ArkTheme.prismAmber.opacity(0.14))
                        .frame(width: 70, height: 70)
                        .blur(radius: 16)
                        .offset(x: -12, y: 12)
                    Circle()
                        .fill(ArkTheme.prismTeal.opacity(0.14))
                        .frame(width: 70, height: 70)
                        .blur(radius: 16)
                        .offset(x: 14, y: 12)

                    Circle()
                        .strokeBorder(ArkTheme.hairline, style: StrokeStyle(lineWidth: 1, dash: [3, 5]))
                        .frame(width: 98, height: 98)
                        .scaleEffect(glowBreath ? 1.03 : 0.98)
                        .animation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true), value: glowBreath)

                    Image("BotLoftLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .shadow(color: .black.opacity(0.16), radius: 14, y: 8)
                }
                .frame(height: 122)
                .padding(.top, 2)
                .onAppear { glowBreath = true }

                VStack(spacing: 5) {
                    Text(String(localized: "Your AI Workspace on iPhone"))
                        .font(ArkFont.bold(21))
                        .tracking(-0.5)

                    Text(String(localized: "Choose a platform to start. No desktop required."))
                        .font(ArkFont.regular(12.5))
                        .foregroundStyle(.secondary)
                }

                // Instant 2-column Interactive Platform Picker Grid right on Launch!
                LazyVGrid(columns: onboardingColumns, spacing: 10) {
                    ForEach(PlatformId.pickerOrder) { platform in
                        PlatformPickerCard(
                            platform: platform,
                            isAdded: store.hasStandaloneWebBot(for: platform)
                        ) {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onPickPlatform(platform)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)

                Text(String(localized: "Direct access · Separate sessions · No relay servers"))
                    .font(ArkFont.mono(10))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 14)
                    .padding(.bottom, 92)
            }
        }
    }

    // MARK: - Flat Conversation List (Link Harness drawer style)
    // One row per agent, placed straight on the drawer backdrop. No grouped card, no filter chips;
    // only the current conversation gets a soft rounded highlight.

    private struct BotSection: Identifiable {
        let id: String
        let title: String
        let bots: [SyncedBot]
    }

    private var sections: [BotSection] {
        let bots = store.visibleBots
        var result: [BotSection] = []
        let pinned = bots.filter { $0.pinned == true }
        let rest = bots.filter { $0.pinned != true }
        if !pinned.isEmpty {
            result.append(BotSection(id: "__pinned", title: String(localized: "Pinned"), bots: pinned))
        }
        if store.snapshot.groups.isEmpty {
            if !rest.isEmpty {
                result.append(BotSection(id: "__all", title: String(localized: "All"), bots: rest))
            }
        } else {
            for group in store.snapshot.groups {
                let members = rest.filter { $0.groupId == group.id }
                if !members.isEmpty {
                    result.append(BotSection(id: group.id, title: group.displayName(), bots: members))
                }
            }
            let knownIds = Set(store.snapshot.groups.map(\.id))
            let ungrouped = rest.filter { !knownIds.contains($0.groupId) }
            if !ungrouped.isEmpty {
                result.append(BotSection(id: "__other", title: String(localized: "Other"), bots: ungrouped))
            }
        }
        return result
    }

    private var allBotsHiddenState: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 40)
            Image(systemName: "eye.slash")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.secondary)
            Text(String(localized: "BotList.AllHidden.Title", defaultValue: "All Agents Hidden"))
                .font(ArkFont.semibold(15))
                .foregroundStyle(.primary)
            Text(String(localized: "BotList.AllHidden.Subtitle", defaultValue: "Restore hidden agents anytime in Settings."))
                .font(ArkFont.regular(12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    store.unhideAllBots()
                }
            } label: {
                Text(String(localized: "Settings.HiddenAgents.RestoreAll", defaultValue: "Restore All"))
                    .font(ArkFont.semibold(13))
                    .foregroundStyle(ArkTheme.onInk)
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(ArkTheme.ink, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            DrawerGestureGate.shared.botListSwipeRect = .zero
        }
    }

    private var workspaceFeed: some View {
        let sections = self.sections
        // A lone section needs no title (e.g. a single "Workspace" group).
        let showHeaders = sections.count > 1
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIdx, section in
                    if showHeaders {
                        sectionHeader(section.title)
                            .padding(.horizontal, 12)
                            .padding(.top, sectionIdx == 0 ? 4 : 16)
                            .padding(.bottom, 4)
                    }
                    ForEach(section.bots) { bot in
                        let isWeb = bot.isStandaloneWeb
                        SwipeableBotRow(
                            botId: bot.id,
                            openBotId: $openSwipeBotId,
                            actionTitle: isWeb
                                ? String(localized: "BotList.Swipe.Delete", defaultValue: "Delete")
                                : String(localized: "BotList.Swipe.Hide", defaultValue: "Hide"),
                            actionIcon: isWeb ? "trash.fill" : "eye.slash.fill",
                            actionColor: isWeb
                                ? Color(uiColor: .systemRed)
                                : Color(uiColor: UIColor { trait in
                                    trait.userInterfaceStyle == .dark
                                        ? UIColor(red: 0.30, green: 0.33, blue: 0.40, alpha: 1)
                                        : UIColor(red: 0.42, green: 0.45, blue: 0.52, alpha: 1)
                                }),
                            onTap: {
                                onSelectBot(bot.id)
                            },
                            onAction: {
                                if isWeb {
                                    pendingDeleteBot = bot
                                } else {
                                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                        store.hideBot(botId: bot.id)
                                    }
                                }
                            }
                        ) {
                            flatBotRow(bot)
                                .contextMenu {
                                    Button {
                                        renameText = store.displayName(for: bot)
                                        pendingRenameBot = bot
                                    } label: {
                                        Label(
                                            String(localized: "BotList.Context.Rename", defaultValue: "Rename"),
                                            systemImage: "pencil"
                                        )
                                    }
                                    if isWeb && bot.platformId.supportsNativeMobileDirect {
                                        Button {
                                            if let result = store.convertWebBotToNativeDirect(botId: bot.id) {
                                                onSelectBot(result.bot.id)
                                                if result.needsLogin {
                                                    pendingDirectLoginPlatform = result.bot.platformId
                                                }
                                            }
                                        } label: {
                                            Label(
                                                String(localized: "BotList.Context.SwitchToNativeDirect", defaultValue: "Switch to Native Direct"),
                                                systemImage: "bolt.horizontal.fill"
                                            )
                                        }
                                    }
                                    if !isWeb && bot.platformId.supportsNativeMobileDirect {
                                        Button {
                                            if let result = store.convertNativeDirectToWebSession(botId: bot.id) {
                                                onSelectBot(result.id)
                                            }
                                        } label: {
                                            Label(
                                                String(localized: "BotList.Context.SwitchToWebSession", defaultValue: "Switch to Web Session"),
                                                systemImage: "safari"
                                            )
                                        }
                                    }
                                    if isWeb {
                                        Button(role: .destructive) {
                                            pendingDeleteBot = bot
                                        } label: {
                                            Label(
                                                String(localized: "BotList.Swipe.Delete", defaultValue: "Delete"),
                                                systemImage: "trash"
                                            )
                                        }
                                    } else {
                                        Button {
                                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                                store.hideBot(botId: bot.id)
                                            }
                                        } label: {
                                            Label(
                                                String(localized: "BotList.Swipe.Hide", defaultValue: "Hide"),
                                                systemImage: "eye.slash"
                                            )
                                        }
                                    }
                                }
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)
            .padding(.bottom, 28)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { rect in
                rowsStackRect = rect
                syncBotListSwipeRect()
            }
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: { rect in
            scrollViewportRect = rect
            syncBotListSwipeRect()
        }
        .refreshable {
            await store.reconnectDesktop()
        }
    }

    private func syncBotListSwipeRect() {
        let visibleRows = scrollViewportRect.intersection(rowsStackRect)
        DrawerGestureGate.shared.botListSwipeRect = visibleRows.isNull ? .zero : visibleRows
    }

    private func sectionHeader(_ title: String, trailing: String? = nil) -> some View {
        HStack {
            Text(title)
                .font(ArkFont.semibold(11.5))
                .foregroundStyle(.secondary)
            if let trailing {
                Text(trailing)
                    .font(ArkFont.mono(10.5))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding(.horizontal, 2)
    }

    private func flatBotRow(_ bot: SyncedBot) -> some View {
        let status = store.status(for: bot)
        let lastMsg = store.snapshot.messages[bot.id]?.last
        let isTyping = store.typingByBotId[bot.id] == true
        let pendingCount = (store.snapshot.approvals[bot.activeAccountId] ?? []).filter { $0.status == "pending" }.count
        let isSelected = bot.id == selectedBotId
        let title = BotDisplayName.dedupe(store.displayName(for: bot))
        let showBadge = !BotDisplayName.mentionsPlatform(title, platform: bot.platformId)

        return HStack(spacing: 11) {
            BotAvatarView(bot: bot, status: status, size: 40)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if bot.pinned == true {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                    Text(title)
                        .font(ArkFont.semibold(14))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if showBadge {
                        PlatformBadgePill(platform: bot.platformId)
                    }
                    Spacer(minLength: 4)
                    if let ts = lastMsg?.createdAt, ts > 0 {
                        Text(Self.formatShortTime(ts))
                            .font(ArkFont.mono(10.5))
                            .foregroundStyle(.tertiary)
                            .fixedSize()
                    }
                }

                HStack(spacing: 6) {
                    if isTyping {
                        Text(String(localized: "Generating…"))
                            .font(ArkFont.medium(12.5))
                            .foregroundStyle(ArkTheme.accent)
                    } else {
                        Text(
                            bot.isStandaloneWeb
                                ? String.localizedStringWithFormat(String(localized: "Web Session · %@"), URL(string: bot.standaloneUrl ?? "")?.host ?? bot.platformId.displayName)
                                : (cleanPreview(lastMsg?.text) ?? bot.platformId.displayName)
                        )
                            .font(ArkFont.regular(12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if pendingCount > 0 {
                        Text(String.localizedStringWithFormat(String(localized: "%lld Approvals"), pendingCount))
                            .font(ArkFont.semibold(10))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(ArkTheme.amber, in: Capsule())
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(ArkTheme.accent.opacity(0.14))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func cleanPreview(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func formatShortTime(_ ms: Double) -> String {
        let date = Date(timeIntervalSince1970: ms / 1000)
        let fmt = DateFormatter()
        fmt.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM/dd"
        return fmt.string(from: date)
    }
}

/// Display-name cleanup for list rows: "Muse · Muse" -> "Muse", and lets the row skip a platform
/// pill that would only repeat the name ("Hark" + "Hark").
enum BotDisplayName {
    static func dedupe(_ raw: String) -> String {
        let parts = raw
            .components(separatedBy: "·")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count > 1 else { return raw.trimmingCharacters(in: .whitespacesAndNewlines) }
        var seen = Set<String>()
        var kept: [String] = []
        for part in parts where seen.insert(part.lowercased()).inserted {
            kept.append(part)
        }
        return kept.joined(separator: " · ")
    }

    static func mentionsPlatform(_ name: String, platform: PlatformId) -> Bool {
        let lower = name.lowercased()
        return [platform.shortLabel, platform.displayName]
            .map { $0.lowercased() }
            .contains { !$0.isEmpty && lower.contains($0) }
    }
}

// MARK: - Custom Flat Row Swipe-to-Delete / Hide (Gesture-Safe Inside SidebarDrawer)

private struct SwipeableBotRow<Content: View>: View {
    let botId: String
    @Binding var openBotId: String?
    let actionTitle: String
    let actionIcon: String
    let actionColor: Color
    let onTap: () -> Void
    let onAction: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var dragTranslation: CGFloat = 0
    @State private var isDragging = false

    private let actionWidth: CGFloat = 78

    private var isRevealed: Bool { openBotId == botId }

    private var effectiveOffset: CGFloat {
        let base: CGFloat = isRevealed ? -actionWidth : 0
        let raw = base + dragTranslation
        if raw > 0 {
            return raw * 0.14
        }
        if raw < -actionWidth {
            let extra = -actionWidth - raw
            return -actionWidth - extra * 0.25
        }
        return raw
    }

    var body: some View {
        let offset = effectiveOffset
        let revealedWidth = max(0, -offset - 6)

        ZStack(alignment: .trailing) {
            Button {
                if openBotId != nil {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        openBotId = nil
                    }
                } else {
                    onTap()
                }
            } label: {
                content()
            }
            .buttonStyle(.plain)
            .offset(x: offset)
            .modifier(
                RowSwipePanModifier(
                    isRevealed: isRevealed,
                    onBegan: handlePanBegan,
                    onChanged: handlePanChanged,
                    onEnded: handlePanEnded
                )
            )

            if revealedWidth > 1 {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        openBotId = nil
                    }
                    onAction()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: actionIcon)
                            .font(.system(size: 14, weight: .semibold))
                        Text(actionTitle)
                            .font(ArkFont.semibold(11.5))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .frame(width: actionWidth - 6)
                    .frame(maxHeight: .infinity)
                    .background(actionColor, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
                .frame(width: revealedWidth, alignment: .trailing)
                .clipped()
                .padding(.vertical, 2)
                .accessibilityLabel(actionTitle)
            }
        }
        .clipped()
        .onChange(of: openBotId) { _, newId in
            if newId != botId && !isDragging && dragTranslation != 0 {
                dragTranslation = 0
            }
        }
    }

    private func handlePanBegan() {
        if let open = openBotId, open != botId {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                openBotId = nil
            }
        }
        isDragging = true
        dragTranslation = 0
    }

    private func handlePanChanged(_ translationX: CGFloat) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            dragTranslation = translationX
        }
    }

    private func handlePanEnded(_ translationX: CGFloat, _ velocityX: CGFloat, _ cancelled: Bool) {
        let base: CGFloat = isRevealed ? -actionWidth : 0
        let projected = base + translationX + velocityX * 0.14
        let shouldOpen = !cancelled && projected <= -actionWidth * 0.45
        let didToggle = shouldOpen != isRevealed
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            dragTranslation = 0
            isDragging = false
            if shouldOpen {
                openBotId = botId
            } else if openBotId == botId {
                openBotId = nil
            }
        }
        if didToggle {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }
}

private struct RowSwipePanModifier: ViewModifier {
    let isRevealed: Bool
    let onBegan: () -> Void
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat, CGFloat, Bool) -> Void

    @State private var fallbackActive = false

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.gesture(
                RowHorizontalPanGesture(
                    isRevealed: isRevealed,
                    onBegan: onBegan,
                    onChanged: onChanged,
                    onEnded: onEnded
                )
            )
        } else {
            content.simultaneousGesture(
                DragGesture(minimumDistance: 10, coordinateSpace: .local)
                    .onChanged { value in
                        let dx = value.translation.width
                        let dy = value.translation.height
                        if !fallbackActive {
                            guard abs(dx) > abs(dy) * 1.15 else { return }
                            guard isRevealed || dx < 0 else { return }
                            fallbackActive = true
                            onBegan()
                        }
                        onChanged(dx)
                    }
                    .onEnded { value in
                        guard fallbackActive else { return }
                        fallbackActive = false
                        let velocityX = (value.predictedEndTranslation.width - value.translation.width) / 0.2
                        onEnded(value.translation.width, velocityX, false)
                    }
            )
        }
    }
}

/// UIKit horizontal pan recognizer for flat rows so vertical ScrollView scrolling never stutters
/// and horizontal left-swipes cleanly claim touches without fighting SidebarDrawer.
@available(iOS 18.0, *)
private struct RowHorizontalPanGesture: UIGestureRecognizerRepresentable {
    let isRevealed: Bool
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
        context.coordinator.isRevealed = isRevealed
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
        var isRevealed = false

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view else { return false }
            let velocity = pan.velocity(in: view)
            guard abs(velocity.x) > abs(velocity.y) * 1.15 else { return false }
            if !isRevealed {
                return velocity.x < 0
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            false
        }
    }
}
