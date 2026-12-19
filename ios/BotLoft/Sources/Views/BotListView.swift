import SwiftUI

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

    @State private var glowBreath = false

    var body: some View {
        ZStack(alignment: .top) {
            if !embedded {
                ArkBackdrop()
            }

            Group {
                if store.snapshot.bots.isEmpty {
                    signatureOnboarding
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
                showQRScanner = true
            }
        } label: {
            HStack(spacing: 4) {
                LivingPulseDot(
                    color: dotColor,
                    size: 6,
                    animated: store.connectionState.isBridgeConnected
                )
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

                // Instant 2x3 Interactive Platform Picker Grid right on Launch!
                LazyVGrid(columns: onboardingColumns, spacing: 10) {
                    ForEach(PlatformId.pickerOrder) { platform in
                        PlatformPickerCard(platform: platform) {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onPickPlatform(platform)
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 18)

                // Tactile Obsidian secondary pill for Zero-Server Desktop QR Sync
                Button {
                    showQRScanner = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 14.5, weight: .semibold))
                        Text(String(localized: "Scan to Sync with Desktop"))
                            .font(ArkFont.semibold(13.5))
                    }
                    .foregroundStyle(ArkTheme.onInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(ArkTheme.ink, in: Capsule())
                    .shadow(color: .black.opacity(0.14), radius: 12, y: 5)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 18)
                .padding(.top, 16)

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
        let bots = store.snapshot.bots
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
                        Button {
                            onSelectBot(bot.id)
                        } label: {
                            flatBotRow(bot)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 1)
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)
            .padding(.bottom, 28)
        }
        .refreshable {
            await store.reconnectDesktop()
        }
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
        let title = BotDisplayName.dedupe(bot.name)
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
