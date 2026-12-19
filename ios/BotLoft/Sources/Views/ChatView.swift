import AVKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let maxVideoAttachmentBytes = 8 * 1024 * 1024

private struct PreviewableImageItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct PreviewableVideoItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct ChatView: View {
    @Bindable var store: BotLoftStore
    let botId: String
    let onBack: () -> Void
    /// Switch directly to another agent without going back to the list.
    var onSwitchBot: ((String) -> Void)? = nil
    /// Leading header button icon: "line.3.horizontal" when it opens the side drawer.
    var backIcon: String = "chevron.left"

    @State private var draft = ""
    @State private var selectedPickerItems: [PhotosPickerItem] = []
    @State private var pendingAttachments: [MobileOutboundAttachment] = []
    @State private var attachError: String?
    @State private var previewImageItem: PreviewableImageItem?
    @State private var previewVideoItem: PreviewableVideoItem?
    @State private var showHarkDirectLogin = false
    /// Global y of the header's bottom edge / composer's top edge, for the edge scrims.
    @State private var chromeHeaderBottomY: CGFloat = 0
    @State private var chromeComposerTopY: CGFloat = 0
    @FocusState private var composerFocused: Bool
    @Environment(\.scenePhase) private var scenePhase

    private var bot: SyncedBot? {
        store.snapshot.bots.first { $0.id == botId }
    }

    private var messages: [SyncedMessage] {
        store.snapshot.messages[botId] ?? []
    }

    private var botApprovals: [PendingApprovalItem] {
        guard let bot else { return [] }
        return store.pendingApprovals.filter { $0.accountId == bot.activeAccountId }
    }

    var body: some View {
        Group {
            if let bot {
                studioCanvas(for: bot)
            } else {
                VStack(spacing: 12) {
                    Text(String(localized: "Agent Removed"))
                        .font(ArkFont.medium(14))
                        .foregroundStyle(.secondary)
                    Button(String(localized: "Back"), action: onBack)
                        .font(ArkFont.semibold(13))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ArkTheme.canvas.ignoresSafeArea())
            }
        }
        .fullScreenCover(item: $previewImageItem) { item in
            ZStack(alignment: .topTrailing) {
                Color.black.opacity(0.94).ignoresSafeArea()
                Image(uiImage: item.image)
                    .resizable()
                    .scaledToFit()
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onTapGesture { previewImageItem = nil }
                Button {
                    previewImageItem = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.18), in: Circle())
                }
                .buttonStyle(.plain)
                .padding(20)
            }
        }
        .sheet(item: $previewVideoItem) { item in
            NavigationStack {
                VideoPlayer(player: AVPlayer(url: item.url))
                    .ignoresSafeArea()
                    .navigationTitle(String(localized: "Video Preview"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(String(localized: "Done")) { previewVideoItem = nil }
                        }
                    }
            }
        }
        .sheet(isPresented: $showHarkDirectLogin) {
            HarkDirectLoginSheet(store: store) {
                showHarkDirectLogin = false
            }
        }
    }

    private func studioCanvas(for bot: SyncedBot) -> some View {
        let isTyping = store.typingByBotId[bot.id] == true
        let isDirectHark = store.isHarkDirectActive(for: bot)
        let canSend = store.canSend(to: bot)
        let canAttach = store.connectionState.isBridgeConnected && !isDirectHark

        return UIKitChatCollectionView(
            bot: bot,
            botStatus: store.status(for: bot),
            messages: messages,
            isTyping: isTyping,
            onOpenImage: { img in
                previewImageItem = PreviewableImageItem(image: img)
            },
            onOpenVideo: { part in
                if let url = materializeTempVideo(part) {
                    previewVideoItem = PreviewableVideoItem(url: url)
                } else {
                    attachError = String(localized: "The video is still syncing. Try again in a moment.")
                }
            },
            onRefresh: (isDirectHark && store.isHarkDirectSignedIn) ? {
                await store.refreshHarkDirectHistory(for: bot, force: true)
                store.refreshHarkProjects(for: bot)
            } : nil
        )
        .onAppear {
            if isDirectHark && store.isHarkDirectSignedIn {
                Task { await store.refreshHarkDirectHistory(for: bot, force: false) }
                store.refreshHarkProjects(for: bot)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active && isDirectHark && store.isHarkDirectSignedIn {
                Task { await store.refreshHarkDirectHistory(for: bot, force: false) }
                store.refreshHarkProjects(for: bot)
            }
        }
        // Messages fade out under the status bar + header and above the composer.
        .overlay { ChatEdgeScrims(headerBottomY: chromeHeaderBottomY, composerTopY: chromeComposerTopY) }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                // Floating Liquid Glass header bar over scrolling messages
                LiquidGlassContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button(action: onBack) {
                            Image(systemName: backIcon)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 38, height: 38)
                                .liquidGlassCircle(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(backIcon == "chevron.left" ? String(localized: "Back") : String(localized: "Drawer.Open", defaultValue: "Open List"))

                        agentSwitcher(current: bot) {
                            HStack(spacing: 8) {
                                AgentMarkTile(platform: bot.platformId, size: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(bot.name)
                                        .font(ArkFont.semibold(14.5))
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        LivingPulseDot(
                                            color: store.status(for: bot).dotColor,
                                            size: 5.5,
                                            animated: store.status(for: bot).isLive
                                        )
                                        Text(shortTransportLabel(for: bot))
                                            .font(ArkFont.medium(10.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                if onSwitchBot != nil, store.snapshot.bots.count > 1 {
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .liquidGlassCapsule(interactive: false)
                        }

                        Spacer(minLength: 4)

                        if bot.platformId.supportsQuickNewSession {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                store.startNewSession(for: bot)
                            } label: {
                                Image(systemName: "square.and.pencil")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(canSend ? .primary : .tertiary)
                                    .frame(width: 38, height: 38)
                                    .liquidGlassCircle(interactive: true)
                            }
                            .buttonStyle(.plain)
                            .disabled(!canSend)
                            .accessibilityLabel(String(localized: "New Chat"))
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                if bot.platformId == .hark {
                    HarkProjectBar(store: store, bot: bot)
                        .padding(.horizontal, 14)
                        .padding(.top, -2)
                        .padding(.bottom, 6)
                }

                if isDirectHark && !store.isHarkDirectSignedIn {
                    HarkDirectAuthBanner(expired: store.harkDirectAuthExpired) {
                        showHarkDirectLogin = true
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                } else if isDirectHark, let err = store.harkDirectStatusError, !err.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ArkTheme.rose)
                        Text(err)
                            .font(ArkFont.medium(11.5))
                            .foregroundStyle(ArkTheme.rose)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            store.harkDirectStatusError = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .liquidGlassCard(cornerRadius: 14, accentBorder: ArkTheme.rose.opacity(0.35))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                }

                // Floating editorial approval card(s)
                if !botApprovals.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(botApprovals) { item in
                            InlineApprovalCard(item: item) { decision in
                                Task { await store.decideApproval(item: item, decision: decision) }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 2)
                    .padding(.bottom, 6)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { chromeHeaderBottomY = $0 }
            .task(id: "\(bot.id)-\(bot.activeSessionId ?? "")-\(isDirectHark)-\(store.isHarkDirectSignedIn)") {
                if isDirectHark && store.isHarkDirectSignedIn {
                    await store.refreshHarkDirectHistory(for: bot)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let attachError, !attachError.isEmpty {
                    HStack {
                        Text(attachError)
                            .font(ArkFont.medium(11.5))
                            .foregroundStyle(ArkTheme.rose)
                        Spacer()
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 2)
                }

                if !pendingAttachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(pendingAttachments.enumerated()), id: \.offset) { idx, att in
                                PendingAttachmentChipView(attachment: att) {
                                    pendingAttachments.remove(at: idx)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                    }
                }

                // Floating Liquid Glass composer over scrolling messages
                LiquidGlassContainer(spacing: 8) {
                    HStack(alignment: .bottom, spacing: 6) {
                        if canAttach {
                            PhotosPicker(
                                selection: $selectedPickerItems,
                                maxSelectionCount: 4,
                                matching: .any(of: [.images, .videos])
                            ) {
                                Image(systemName: "plus")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 32, height: 32)
                                    .background(ArkTheme.subtleFill, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .padding(.leading, 5)
                            .padding(.vertical, 5)
                            .accessibilityLabel(String(localized: "Add Photo or Video"))
                            .onChange(of: selectedPickerItems) { _, items in
                                guard !items.isEmpty else { return }
                                attachError = nil
                                Task {
                                    await loadPickedItems(items)
                                    selectedPickerItems = []
                                }
                            }
                        } else {
                            Button {
                                attachError = String(localized: "Connect to the desktop app before sending photos or videos.")
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 32, height: 32)
                                    .background(ArkTheme.subtleFill, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canSend)
                            .padding(.leading, 5)
                            .padding(.vertical, 5)
                        }

                        TextField(
                            canSend ? String.localizedStringWithFormat(String(localized: "Message %@…"), bot.name) : String(localized: "Offline · Read Only"),
                            text: $draft,
                            axis: .vertical
                        )
                        .font(ArkFont.regular(15))
                        .lineLimit(1...5)
                        .focused($composerFocused)
                        .disabled(!canSend)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 10)

                        if isTyping {
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                store.stopGeneration(for: bot)
                            } label: {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 32, height: 32)
                                    .background(ArkTheme.rose, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .padding(5)
                        } else {
                            let trimmedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                            let ready = canSend && (!trimmedDraft.isEmpty || !pendingAttachments.isEmpty)
                            Button {
                                let textToSend = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                                let attachmentsToSend = pendingAttachments
                                guard !textToSend.isEmpty || !attachmentsToSend.isEmpty else { return }
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                draft = ""
                                pendingAttachments = []
                                attachError = nil
                                Task {
                                    await store.sendMessage(to: bot, text: textToSend, attachments: attachmentsToSend)
                                }
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 13.5, weight: .bold))
                                    .foregroundStyle(ready ? Color.white : Color.secondary)
                                    .frame(width: 32, height: 32)
                                    .background(
                                        ready ? AnyShapeStyle(ArkTheme.accentGradient) : AnyShapeStyle(ArkTheme.subtleFill),
                                        in: Circle()
                                    )
                                    .animation(.easeOut(duration: 0.15), value: ready)
                            }
                            .buttonStyle(.plain)
                            .disabled(!ready)
                            .padding(5)
                        }
                    }
                    .liquidGlassRect(cornerRadius: 26, interactive: true)
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 10)
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { chromeComposerTopY = $0 }
        }
        .background { ArkBackdrop() }
    }

    /// Wraps the agent title capsule in a menu listing the other agents, so the user can hop
    /// between conversations without returning to the list.
    @ViewBuilder
    private func agentSwitcher<Label: View>(current bot: SyncedBot, @ViewBuilder label: () -> Label) -> some View {
        let others = store.snapshot.bots.filter { $0.id != bot.id }
        if let onSwitchBot, !others.isEmpty {
            Menu {
                Section(String(localized: "Switch Agent")) {
                    ForEach(others) { other in
                        Button {
                            onSwitchBot(other.id)
                        } label: {
                            if let icon = AgentMark.menuImage(for: other.platformId) {
                                SwiftUI.Label {
                                    Text(other.name)
                                } icon: {
                                    Image(uiImage: icon)
                                }
                            } else {
                                Text(other.name)
                            }
                        }
                    }
                }
                Button {
                    onBack()
                } label: {
                    SwiftUI.Label(String(localized: "All Agents"), systemImage: "list.bullet")
                }
            } label: {
                HStack(spacing: 4) {
                    label()
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityHint(String(localized: "Switch Agent"))
        } else {
            label()
        }
    }

    private func loadPickedItems(_ items: [PhotosPickerItem]) async {
        var loaded: [MobileOutboundAttachment] = []
        var errMsg: String?
        for item in items {
            let contentTypes = item.supportedContentTypes
            let isMovie = contentTypes.contains { $0.conforms(to: .movie) || $0.conforms(to: .video) }
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self) else { continue }
                if isMovie {
                    if rawData.count > maxVideoAttachmentBytes {
                        errMsg = String(localized: "Trim the video to under 8 MB and try again.")
                        continue
                    }
                    let preferredExt = contentTypes.first?.preferredFilenameExtension ?? "mp4"
                    let mime = preferredExt.lowercased() == "mov" ? "video/quicktime" : "video/mp4"
                    let b64 = rawData.base64EncodedString()
                    loaded.append(
                        MobileOutboundAttachment(
                            name: "video_\(Int(Date().timeIntervalSince1970)).\(preferredExt)",
                            mimeType: mime,
                            dataUrl: "data:\(mime);base64,\(b64)",
                            size: rawData.count
                        )
                    )
                } else {
                    guard let uiImage = UIImage(data: rawData) else {
                        errMsg = String(localized: "Unsupported Image Format")
                        continue
                    }
                    let downscaled = downscaleImage(uiImage, maxDimension: 1600)
                    guard let jpegData = downscaled.jpegData(compressionQuality: 0.86) else { continue }
                    let b64 = jpegData.base64EncodedString()
                    loaded.append(
                        MobileOutboundAttachment(
                            name: "photo_\(Int(Date().timeIntervalSince1970))_\(loaded.count).jpg",
                            mimeType: "image/jpeg",
                            dataUrl: "data:image/jpeg;base64,\(b64)",
                            size: jpegData.count
                        )
                    )
                }
            } catch {
                errMsg = String.localizedStringWithFormat(String(localized: "Could not read media: %@"), error.localizedDescription)
            }
        }
        if !loaded.isEmpty {
            pendingAttachments = Array((pendingAttachments + loaded).prefix(4))
        }
        if let errMsg {
            attachError = errMsg
        }
    }

    private func downscaleImage(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let targetSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1.0
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private func materializeTempVideo(_ part: SyncedMediaPart) -> URL? {
        guard part.path.hasPrefix("data:"), let commaRange = part.path.range(of: ",") else { return nil }
        let header = String(part.path[part.path.index(part.path.startIndex, offsetBy: 5)..<commaRange.lowerBound]).lowercased()
        let ext: String
        if header.contains("quicktime") || header.contains("mov") {
            ext = "mov"
        } else if header.contains("webm") {
            ext = "webm"
        } else {
            ext = "mp4"
        }
        let b64 = String(part.path[commaRange.upperBound...])
        guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { return nil }
        let hash = UInt(bitPattern: part.path.hashValue)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("botloft_vid_\(hash).\(ext)")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url, options: .atomic)
        }
        return url
    }

    private func shortTransportLabel(for bot: SyncedBot) -> String {
        if store.isHarkDirectActive(for: bot) {
            if store.isHarkDirectSignedIn {
                return String(localized: "Hark.Direct.Badge", defaultValue: "Direct")
            }
            if store.harkDirectAuthExpired {
                return String(localized: "Hark.Direct.ExpiredBadge", defaultValue: "Direct · Expired")
            }
            return String(localized: "Hark.Direct.SignInBadge", defaultValue: "Direct · Sign In")
        }
        if case .connected(let host, _) = store.connectionState {
            if store.pairedDesktop?.isRelayActive == true {
                return String.localizedStringWithFormat(String(localized: "%@ · HTTPS Relay"), host)
            }
            return String.localizedStringWithFormat(String(localized: "%@ · Desktop Bridge"), host)
        }
        if case .connecting = store.connectionState {
            return String(localized: "Connecting")
        }
        return String(localized: "Offline")
    }
}

private struct PendingAttachmentChipView: View {
    let attachment: MobileOutboundAttachment
    let onRemove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if attachment.mimeType.hasPrefix("image/"),
                   let img = BotAvatarView.decodeBase64Image(attachment.dataUrl) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    VStack(spacing: 3) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text(attachment.name)
                            .font(ArkFont.regular(9))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ArkTheme.surface)
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(ArkTheme.hairline, lineWidth: 0.8)
            )

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(Color.black.opacity(0.68), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(3)
        }
    }
}

struct InlineApprovalCard: View {
    let item: PendingApprovalItem
    let onDecide: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ArkTheme.amber)
                Text(item.approval.title)
                    .font(ArkFont.semibold(12.5))
                    .lineLimit(1)
                Spacer()
            }

            if let detail = item.approval.detail, !detail.isEmpty {
                Text(detail)
                    .font(ArkFont.mono(10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 7) {
                actionPill(title: String(localized: "Allow"), style: .primary) { onDecide("allow_once") }
                actionPill(title: String(localized: "This Session"), style: .secondary) { onDecide("allow_session") }
                Spacer()
                actionPill(title: String(localized: "Deny"), style: .destructive) { onDecide("deny") }
            }
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: 18, accentBorder: ArkTheme.amber.opacity(0.45))
    }

    private enum PillStyle { case primary, secondary, destructive }

    private func actionPill(title: String, style: PillStyle, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            action()
        } label: {
            Text(title)
                .font(ArkFont.semibold(11.5))
                .padding(.horizontal, 12)
                .padding(.vertical, 5.5)
                .foregroundStyle(
                    style == .primary ? ArkTheme.onInk : (style == .destructive ? ArkTheme.rose : .primary)
                )
                .background(
                    style == .primary
                        ? ArkTheme.ink
                        : (style == .destructive ? ArkTheme.rose.opacity(0.10) : ArkTheme.subtleFill),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }
}


// MARK: - Hark project picker

/// Hark keeps separate projects (conversations); the desktop picks one per bot. This bar shows the
/// active project and switches / creates projects through the desktop bridge, which reloads that
/// project's history and routes later messages to it. The choice lives on the desktop (it
/// persists the bot's active project), so it is remembered across launches and devices.
private struct HarkProjectBar: View {
    @Bindable var store: BotLoftStore
    let bot: SyncedBot

    @State private var showNewProject = false
    @State private var newProjectTitle = ""

    private var projects: [SyncedHarkProject]? { bot.harkProjects }
    private var canManage: Bool { store.canManageHarkProjects(for: bot) }
    private var isDirectActive: Bool { store.isHarkDirectActive(for: bot) }
    private var busy: Bool {
        store.harkProjectBusyBotId == bot.id || store.harkDirectHistoryLoadingBotId == bot.id
    }

    private func title(_ project: SyncedHarkProject) -> String {
        project.isMain ? String(localized: "Hark.Projects.Main", defaultValue: "Main Chat") : project.title
    }

    private var currentTitle: String {
        if let current = projects?.first(where: { $0.id == bot.activeSessionId }) { return title(current) }
        return String(localized: "Hark.Projects.Label", defaultValue: "Project")
    }

    var body: some View {
        if projects != nil || canManage {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 0) {
                    menu
                    Spacer(minLength: 0)
                }
                if let error = store.harkProjectError, !error.isEmpty {
                    Text(error)
                        .font(ArkFont.medium(11))
                        .foregroundStyle(ArkTheme.rose)
                        .lineLimit(2)
                        .padding(.horizontal, 4)
                }
            }
            .task(id: "\(bot.id)-\(isDirectActive)-\(store.isHarkDirectSignedIn)-\(canManage)") {
                if canManage { store.refreshHarkProjects(for: bot) }
            }
            .alert(String(localized: "Hark.Projects.New", defaultValue: "New Project"), isPresented: $showNewProject) {
                TextField(String(localized: "Hark.Projects.NamePlaceholder", defaultValue: "Name (optional)"), text: $newProjectTitle)
                Button(String(localized: "Cancel"), role: .cancel) { newProjectTitle = "" }
                Button(String(localized: "Hark.Projects.Create", defaultValue: "Create")) {
                    store.createHarkProject(for: bot, title: newProjectTitle)
                    newProjectTitle = ""
                }
            } message: {
                Text(String(localized: "Hark.Projects.NewHint", defaultValue: "Leave the name empty to let Hark name it from your first message."))
            }
        }
    }

    private var menu: some View {
        let list = projects ?? []
        let visible = list.filter { !$0.isArchived || $0.id == bot.activeSessionId }
        let archived = list.filter { $0.isArchived && $0.id != bot.activeSessionId }

        return Menu {
            if projects == nil {
                Text(
                    isDirectActive
                        ? String(localized: "Hark.Projects.LoadingDirect", defaultValue: "Loading Hark projects…")
                        : String(localized: "Hark.Projects.Loading", defaultValue: "Loading projects from your computer…")
                )
            } else {
                Section(String(localized: "Hark.Projects.Section", defaultValue: "Hark Projects")) {
                    ForEach(visible) { project in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            store.switchHarkProject(for: bot, projectId: project.id)
                        } label: {
                            if project.id == bot.activeSessionId {
                                Label(title(project), systemImage: "checkmark")
                            } else {
                                Text(title(project))
                            }
                        }
                        .disabled(!canManage)
                    }
                }
                if !archived.isEmpty {
                    Menu {
                        ForEach(archived) { project in
                            Button(title(project)) {
                                store.switchHarkProject(for: bot, projectId: project.id)
                            }
                            .disabled(!canManage)
                        }
                    } label: {
                        Label(
                            String.localizedStringWithFormat(String(localized: "Hark.Projects.Archived", defaultValue: "Archived (%lld)"), archived.count),
                            systemImage: "archivebox"
                        )
                    }
                }
            }
            Divider()
            Button {
                showNewProject = true
            } label: {
                Label(String(localized: "Hark.Projects.New", defaultValue: "New Project"), systemImage: "plus")
            }
            .disabled(!canManage)
            Button {
                store.refreshHarkProjects(for: bot)
                if isDirectActive && store.isHarkDirectSignedIn {
                    Task { await store.refreshHarkDirectHistory(for: bot, force: true) }
                }
            } label: {
                Label(String(localized: "Hark.Projects.Refresh", defaultValue: "Refresh List"), systemImage: "arrow.clockwise")
            }
            .disabled(!canManage)
        } label: {
            HStack(spacing: 6) {
                if busy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(ArkTheme.accent)
                }
                Text(currentTitle)
                    .font(ArkFont.medium(12.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .frame(height: 30)
            .frame(maxWidth: 260, alignment: .leading)
            .liquidGlassCapsule(interactive: true)
            .contentShape(Capsule())
        }
        .accessibilityLabel(String(localized: "Hark.Projects.Switch", defaultValue: "Switch Hark Project"))
        .accessibilityValue(currentTitle)
    }
}

private struct HarkDirectAuthBanner: View {
    let expired: Bool
    let onSignIn: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: expired ? "exclamationmark.triangle.fill" : "bolt.horizontal.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(expired ? ArkTheme.amber : PlatformId.hark.brandColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(
                    expired
                        ? String(localized: "Hark.Direct.ExpiredBannerTitle", defaultValue: "Hark Sign-In Expired")
                        : String(localized: "Hark.Direct.SignInBannerTitle", defaultValue: "Chat Directly with Hark")
                )
                .font(ArkFont.semibold(12.5))
                .foregroundStyle(.primary)

                Text(
                    expired
                        ? String(localized: "Hark.Direct.ExpiredBannerSubtitle", defaultValue: "Sign in again to keep chatting while your computer is offline.")
                        : String(localized: "Hark.Direct.SignInBannerSubtitle", defaultValue: "Sign in on this iPhone to chat with Hark even when your computer is offline.")
                )
                .font(ArkFont.regular(11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }

            Spacer(minLength: 4)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onSignIn()
            } label: {
                Text(
                    expired
                        ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                        : String(localized: "Hark.Direct.SignIn", defaultValue: "Sign In")
                )
                .font(ArkFont.semibold(12))
                .foregroundStyle(ArkTheme.onInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(ArkTheme.ink, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .liquidGlassCard(cornerRadius: 18, accentBorder: (expired ? ArkTheme.amber : PlatformId.hark.brandColor).opacity(0.35))
    }
}
