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

    @State private var draft = ""
    @State private var selectedPickerItems: [PhotosPickerItem] = []
    @State private var pendingAttachments: [MobileOutboundAttachment] = []
    @State private var attachError: String?
    @State private var previewImageItem: PreviewableImageItem?
    @State private var previewVideoItem: PreviewableVideoItem?
    @State private var showSessionsSheet = false
    @FocusState private var composerFocused: Bool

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
        .sheet(isPresented: $showSessionsSheet) {
            if let bot {
                LinkHarnessSessionsSheet(bot: bot, store: store) {
                    showSessionsSheet = false
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
    }

    private func studioCanvas(for bot: SyncedBot) -> some View {
        let isTyping = store.typingByBotId[bot.id] == true
        let canSend = store.canSend(to: bot)
        let canAttach = store.connectionState.isBridgeConnected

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
            }
        )
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                // Floating Liquid Glass header bar over scrolling messages
                LiquidGlassContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button(action: onBack) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 38, height: 38)
                                .liquidGlassCircle(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Back"))

                        HStack(spacing: 8) {
                            PlatformIconView(platform: bot.platformId, size: 20)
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
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .liquidGlassCapsule(interactive: false)

                        Spacer(minLength: 4)

                        if bot.platformId == .linkHarness {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                showSessionsSheet = true
                            } label: {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: "desktopcomputer")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(canSend ? .primary : .tertiary)
                                        .frame(width: 38, height: 38)
                                        .liquidGlassCircle(interactive: true)
                                    if bot.takeover == true {
                                        Circle()
                                            .fill(ArkTheme.emerald)
                                            .frame(width: 8, height: 8)
                                            .overlay(Circle().stroke(ArkTheme.canvas, lineWidth: 1.5))
                                            .offset(x: -2, y: 2)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(!canSend)
                            .accessibilityLabel(String(localized: "PC Agent Sessions & Takeover"))
                        }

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
                                    .foregroundStyle(ready ? ArkTheme.onInk : .secondary)
                                    .frame(width: 32, height: 32)
                                    .background(ready ? ArkTheme.ink : ArkTheme.subtleFill, in: Circle())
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
        }
        .background { ArkBackdrop() }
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
        if case .connected(let host, _) = store.connectionState {
            if bot.platformId == .linkHarness {
                let mode = bot.takeover == true ? String(localized: "Takeover") : String(localized: "Observe")
                return "\(mode) · \(host)"
            }
            if store.pairedDesktop?.isRelayActive == true {
                return String.localizedStringWithFormat(String(localized: "%@ · HTTPS Relay"), host)
            }
            return String.localizedStringWithFormat(String(localized: "%@ · Desktop Bridge"), host)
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

private struct LinkHarnessSessionsSheet: View {
    let bot: SyncedBot
    @Bindable var store: BotLoftStore
    let onDismiss: () -> Void

    private var sessions: [SyncedBotSession] {
        bot.sessions ?? []
    }

    private var isTakeoverActive: Bool {
        bot.takeover == true
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(isTakeoverActive ? ArkTheme.emerald : Color.secondary.opacity(0.45))
                                    .frame(width: 8, height: 8)
                                Text(isTakeoverActive ? String(localized: "Takeover Active") : String(localized: "Observe Mode"))
                                    .font(ArkFont.semibold(14))
                            }
                            Text(
                                isTakeoverActive
                                    ? String(localized: "Messages sent from BotLoft drive this PC agent directly.")
                                    : String(localized: "Watching live output. Enable takeover or send a message to control it.")
                            )
                            .font(ArkFont.regular(12))
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            store.setTakeover(for: bot, enabled: !isTakeoverActive)
                        } label: {
                            Text(isTakeoverActive ? String(localized: "Release") : String(localized: "Take Over"))
                                .font(ArkFont.semibold(12.5))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .foregroundStyle(isTakeoverActive ? ArkTheme.rose : ArkTheme.onInk)
                                .background(
                                    isTakeoverActive ? ArkTheme.rose.opacity(0.12) : ArkTheme.ink,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text(String(localized: "Control Mode"))
                }

                Section {
                    if sessions.isEmpty {
                        Text(String(localized: "No active PC sessions synced yet. Start a new session below or open one on your PC."))
                            .font(ArkFont.regular(13))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(sessions) { session in
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                store.switchSession(for: bot, sessionId: session.id, takeover: true)
                                onDismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(session.title)
                                            .font(ArkFont.semibold(13.5))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            if let runtime = session.runtime, !runtime.isEmpty {
                                                Text(runtime)
                                                    .font(ArkFont.mono(10.5))
                                                    .foregroundStyle(.secondary)
                                            }
                                            if session.takeover == true {
                                                Text(String(localized: "Taken Over"))
                                                    .font(ArkFont.semibold(10))
                                                    .foregroundStyle(ArkTheme.emerald)
                                            }
                                            if let status = session.status, !status.isEmpty {
                                                Text(status)
                                                    .font(ArkFont.regular(10.5))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    Spacer()
                                    if session.active == true {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(ArkTheme.emerald)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text(String(localized: "PC Agent Sessions"))
                }
            }
            .navigationTitle(bot.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        store.startNewSession(for: bot)
                        onDismiss()
                    } label: {
                        Label(String(localized: "New Session"), systemImage: "square.and.pencil")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(String(localized: "Done"), action: onDismiss)
                }
            }
        }
    }
}
