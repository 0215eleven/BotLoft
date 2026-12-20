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
    @State private var showHarkProjectsSheet = false
    @State private var showGeminiWebDirectLogin = false
    @State private var showGeminiOAuthLogin = false
    @State private var showDotDirectLogin = false
    @State private var showMuseDirectLogin = false
    /// Global y of the header's bottom edge / composer's top edge, for the edge scrims.
    @State private var chromeHeaderBottomY: CGFloat = 0
    @State private var chromeComposerTopY: CGFloat = 0
    @FocusState private var composerFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass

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
                HStack(spacing: 10) {
                    ShareLink(
                        item: Image(uiImage: item.image),
                        preview: SharePreview("BotLoft Image", image: Image(uiImage: item.image))
                    ) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.white.opacity(0.18), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Chat.Image.ShareOrSave", defaultValue: "Save or Share Image"))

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
                }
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
        .sheet(isPresented: $showGeminiWebDirectLogin) {
            GeminiWebDirectLoginSheet(store: store) {
                showGeminiWebDirectLogin = false
            }
        }
        .sheet(isPresented: $showGeminiOAuthLogin) {
            GeminiOAuthLoginSheet(store: store) {
                showGeminiOAuthLogin = false
            }
        }
        .sheet(isPresented: $showDotDirectLogin) {
            DotDirectLoginSheet(store: store) {
                showDotDirectLogin = false
            }
        }
        .sheet(isPresented: $showMuseDirectLogin) {
            MuseDirectLoginSheet(store: store) {
                showMuseDirectLogin = false
            }
        }
    }

    private func studioCanvas(for bot: SyncedBot) -> some View {
        let isTyping = store.typingByBotId[bot.id] == true
        let isDirectHark = store.isHarkDirectActive(for: bot)
        let isDirectGeminiWeb = store.isGeminiWebDirectActive(for: bot)
        let isDirectGeminiOAuth = store.isGeminiOAuthActive(for: bot)
        let isDirectDot = store.isDotDirectActive(for: bot)
        let isDirectMuse = store.isMuseDirectActive(for: bot)
        let canSend = store.canSend(to: bot)
        let canAttach = (store.connectionState.isBridgeConnected && !isDirectHark && !isDirectGeminiWeb && !isDirectGeminiOAuth && !isDirectDot && !isDirectMuse)
            || (isDirectGeminiWeb && store.isGeminiWebDirectSignedIn)
            || (isDirectGeminiOAuth && store.isGeminiOAuthSignedIn)
            || (isDirectDot && store.isDotDirectSignedIn && store.selectedDotModelId.isEmpty)
            || (isDirectMuse && store.isMuseDirectSignedIn)

        let refreshHandler: (() async -> Void)? = {
            if isDirectHark && store.isHarkDirectSignedIn {
                return {
                    await store.refreshHarkDirectHistory(for: bot, force: true)
                    store.refreshHarkProjects(for: bot)
                }
            }
            if isDirectGeminiWeb && store.isGeminiWebDirectSignedIn {
                return {
                    await store.refreshGeminiWebDirectHistory(for: bot, force: true)
                    await store.refreshGeminiWebConversations()
                }
            }
            if isDirectDot && store.isDotDirectSignedIn {
                return {
                    await store.refreshDotProfiles()
                    await store.refreshDotDirectHistory(for: bot, force: true)
                }
            }
            if isDirectMuse && store.isMuseDirectSignedIn {
                return {
                    await store.refreshMuseSessions()
                    await store.refreshMuseDirectHistory(for: bot, force: true)
                }
            }
            return nil
        }()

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
            onRefresh: refreshHandler
        )
        .onAppear {
            if isDirectHark && store.isHarkDirectSignedIn {
                Task { await store.refreshHarkDirectHistory(for: bot, force: false) }
                store.refreshHarkProjects(for: bot)
            } else if isDirectGeminiWeb && store.isGeminiWebDirectSignedIn {
                Task {
                    await store.refreshGeminiWebModels(force: false)
                    await store.refreshGeminiWebConversations()
                    await store.refreshGeminiWebDirectHistory(for: bot, force: false)
                }
            } else if isDirectDot && store.isDotDirectSignedIn {
                Task {
                    await store.refreshDotModels(force: false)
                    await store.refreshDotProfiles()
                    await store.refreshDotDirectHistory(for: bot, force: false)
                }
            } else if isDirectMuse && store.isMuseDirectSignedIn {
                Task {
                    await store.refreshMuseSessions()
                    await store.refreshMuseDirectHistory(for: bot, force: false)
                }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            if isDirectHark && store.isHarkDirectSignedIn {
                Task { await store.refreshHarkDirectHistory(for: bot, force: false) }
                store.refreshHarkProjects(for: bot)
            } else if isDirectGeminiWeb && store.isGeminiWebDirectSignedIn {
                Task {
                    await store.refreshGeminiWebDirectHistory(for: bot, force: false)
                    await store.refreshGeminiWebConversations()
                }
            } else if isDirectDot && store.isDotDirectSignedIn {
                Task {
                    await store.refreshDotProfiles()
                    await store.refreshDotDirectHistory(for: bot, force: false)
                }
            } else if isDirectMuse && store.isMuseDirectSignedIn {
                Task {
                    await store.refreshMuseSessions()
                    await store.refreshMuseDirectHistory(for: bot, force: false)
                }
            }
        }
        // Messages fade out under the status bar + header and above the composer.
        .overlay { ChatEdgeScrims(headerBottomY: chromeHeaderBottomY, composerTopY: chromeComposerTopY) }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                // Floating Liquid Glass header bar over scrolling messages
                chatHeaderBar(for: bot, canSend: canSend, isDirectHark: isDirectHark)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)

                if isDirectGeminiOAuth && store.isGeminiOAuthSignedIn {
                    geminiOAuthControlsBar(for: bot)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                }

                if bot.platformId == .hark, let projErr = store.harkProjectError, !projErr.isEmpty {
                    Text(projErr)
                        .font(ArkFont.medium(11))
                        .foregroundStyle(ArkTheme.rose)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 6)
                }

                if isDirectHark && !store.isHarkDirectSignedIn {
                    HarkDirectAuthBanner(expired: store.harkDirectAuthExpired) {
                        showHarkDirectLogin = true
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                } else if isDirectHark, let err = store.harkDirectStatusError, !err.isEmpty {
                    directStatusErrorPill(err) {
                        store.harkDirectStatusError = nil
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                }

                if isDirectGeminiWeb && !store.isGeminiWebDirectSignedIn {
                    GeminiWebDirectAuthBanner(expired: store.geminiWebDirectAuthExpired) {
                        showGeminiWebDirectLogin = true
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                } else if isDirectGeminiWeb, let err = store.geminiWebDirectStatusError, !err.isEmpty {
                    directStatusErrorPill(err) {
                        store.geminiWebDirectStatusError = nil
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                }

                if isDirectGeminiOAuth && !store.isGeminiOAuthSignedIn {
                    GeminiOAuthAuthBanner(expired: store.geminiOAuthAuthExpired) {
                        showGeminiOAuthLogin = true
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                } else if isDirectGeminiOAuth, let err = store.geminiOAuthStatusError, !err.isEmpty {
                    directStatusErrorPill(err) {
                        store.geminiOAuthStatusError = nil
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                }

                if isDirectDot && !store.isDotDirectSignedIn {
                    DotDirectAuthBanner(expired: store.dotDirectAuthExpired) {
                        showDotDirectLogin = true
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                } else if isDirectDot, let err = store.dotDirectStatusError, !err.isEmpty {
                    directStatusErrorPill(err) {
                        store.dotDirectStatusError = nil
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                }

                if isDirectMuse && !store.isMuseDirectSignedIn {
                    MuseDirectAuthBanner(expired: store.museDirectAuthExpired) {
                        showMuseDirectLogin = true
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                } else if isDirectMuse, let err = store.museDirectStatusError, !err.isEmpty {
                    directStatusErrorPill(err) {
                        store.museDirectStatusError = nil
                    }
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
            // Keep the header and composer in a readable column on iPad and in landscape.
            .frame(maxWidth: ChatLayoutMetrics.chromeMaxWidth)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { chromeHeaderBottomY = $0 }
            .task(id: "\(bot.id)-\(bot.activeSessionId ?? "")-\(isDirectHark)-\(store.isHarkDirectSignedIn)") {
                if isDirectHark && store.isHarkDirectSignedIn {
                    await store.refreshHarkDirectHistory(for: bot)
                }
            }
            .task(id: "\(bot.id)-\(bot.activeSessionId ?? "")-\(isDirectGeminiWeb)-\(store.isGeminiWebDirectSignedIn)") {
                if isDirectGeminiWeb && store.isGeminiWebDirectSignedIn {
                    await store.refreshGeminiWebModels(force: false)
                    await store.refreshGeminiWebConversations()
                    await store.refreshGeminiWebDirectHistory(for: bot)
                }
            }
            .task(id: "\(bot.id)-\(bot.activeSessionId ?? "")-\(isDirectDot)-\(store.isDotDirectSignedIn)-\(store.selectedDotModelId)") {
                if isDirectDot && store.isDotDirectSignedIn {
                    await store.refreshDotModels(force: false)
                    await store.refreshDotProfiles()
                    await store.refreshDotDirectHistory(for: bot)
                }
            }
            .task(id: "\(bot.id)-\(bot.activeSessionId ?? "")-\(isDirectMuse)-\(store.isMuseDirectSignedIn)") {
                if isDirectMuse && store.isMuseDirectSignedIn {
                    await store.refreshMuseSessions()
                    await store.refreshMuseDirectHistory(for: bot)
                }
            }
            .task(id: "\(bot.id)-\(isDirectHark)-\(store.isHarkDirectSignedIn)-\(store.canManageHarkProjects(for: bot))") {
                if bot.platformId == .hark && store.canManageHarkProjects(for: bot) {
                    store.refreshHarkProjects(for: bot)
                }
            }
        }
        .sheet(isPresented: $showHarkProjectsSheet) {
            HarkProjectsSheet(store: store, botId: bot.id)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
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
                                attachError = String(localized: "Chat.Attach.Unsupported", defaultValue: "This chat can't send photos or videos yet.")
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
                            canSend ? String.localizedStringWithFormat(String(localized: "Message %@…"), store.displayName(for: bot)) : String(localized: "Offline · Read Only"),
                            text: $draft,
                            axis: .vertical
                        )
                        .font(ArkFont.regular(15))
                        // Fewer lines in landscape, where the keyboard leaves little room for messages.
                        .lineLimit(1...(verticalSizeClass == .compact ? 3 : 5))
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
                            .keyboardShortcut(.return, modifiers: .command)
                            .padding(5)
                        }
                    }
                    .liquidGlassRect(cornerRadius: 26, interactive: true)
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 10)
            }
            // Keep the header and composer in a readable column on iPad and in landscape.
            .frame(maxWidth: ChatLayoutMetrics.chromeMaxWidth)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { chromeComposerTopY = $0 }
        }
        .background { ArkBackdrop() }
    }

    @ViewBuilder
    private func chatHeaderBar(for bot: SyncedBot, canSend: Bool, isDirectHark: Bool) -> some View {
        let canManageProjects = store.canManageHarkProjects(for: bot)
        let showHarkSegments = bot.platformId == .hark && (bot.harkProjects != nil || canManageProjects)

        if showHarkSegments {
            let projects = bot.harkProjects ?? []
            let mainProject = projects.first(where: \.isMain)
            let activeProject = projects.first(where: { $0.id == bot.activeSessionId })
            let isProjectSelected = activeProject != nil && activeProject?.isMain == false
            let busy = store.harkProjectBusyBotId == bot.id || store.harkDirectHistoryLoadingBotId == bot.id

            let segmented = HarkHeaderSegmentControl(
                isProjectSelected: isProjectSelected,
                projectTitle: isProjectSelected ? activeProject?.title : nil,
                isBusy: busy,
                canManage: canManageProjects,
                onSelectChat: {
                    if let main = mainProject, bot.activeSessionId != main.id {
                        store.switchHarkProject(for: bot, projectId: main.id)
                    } else if canManageProjects && bot.harkProjects == nil {
                        store.refreshHarkProjects(for: bot)
                    }
                },
                onTapProjects: {
                    if canManageProjects && bot.harkProjects == nil {
                        store.refreshHarkProjects(for: bot)
                    }
                    showHarkProjectsSheet = true
                }
            )

            LiquidGlassContainer(spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    // Preferred: ☰, Hark name capsule, and segmented pill on one line.
                    HStack(spacing: 8) {
                        headerBackButton
                        headerAgentCapsule(for: bot, compact: true)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 4)
                        segmented
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    // Fallback on narrow screens / large Dynamic Type: segmented pill centered right underneath.
                    VStack(spacing: 6) {
                        HStack(spacing: 10) {
                            headerBackButton
                            headerAgentCapsule(for: bot, compact: false)
                            Spacer(minLength: 4)
                        }
                        segmented
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
        } else {
            let showSwitcherPill = (store.isMuseDirectActive(for: bot) && store.isMuseDirectSignedIn)
                || (store.isDotDirectActive(for: bot) && store.isDotDirectSignedIn)
                || (store.isGeminiWebDirectActive(for: bot) && store.isGeminiWebDirectSignedIn)

            if showSwitcherPill {
                // Every direct agent keeps its switcher pill (model or session) in the same place,
                // the trailing edge of the header row, where Hark shows Chat / Projects.
                LiquidGlassContainer(spacing: 8) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            headerBackButton
                            headerAgentCapsule(for: bot, compact: true)
                                .fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: 4)
                            headerSwitcherPill(for: bot)
                                .fixedSize(horizontal: true, vertical: false)
                        }

                        // Fallback on narrow screens / large Dynamic Type: pill right-aligned underneath.
                        VStack(spacing: 6) {
                            HStack(spacing: 10) {
                                headerBackButton
                                headerAgentCapsule(for: bot, compact: false)
                                Spacer(minLength: 4)
                            }
                            headerSwitcherPill(for: bot)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                }
            } else {
                LiquidGlassContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        headerBackButton
                        headerAgentCapsule(for: bot, compact: false)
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
            }
        }
    }

    /// The one switcher pill a direct agent shows in the header: sessions for Muse, model for Dot and Gemini.
    @ViewBuilder
    private func headerSwitcherPill(for bot: SyncedBot) -> some View {
        if store.isMuseDirectActive(for: bot) {
            museDirectControlsBar(for: bot)
        } else if store.isDotDirectActive(for: bot) {
            dotDirectControlsBar(for: bot)
        } else {
            geminiWebDirectControlsBar(for: bot)
        }
    }

    private var headerBackButton: some View {
        Button(action: onBack) {
            Image(systemName: backIcon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 38, height: 38)
                .liquidGlassCircle(interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(backIcon == "chevron.left" ? String(localized: "Back") : String(localized: "Drawer.Open", defaultValue: "Open List"))
    }

    private func headerAgentCapsule(for bot: SyncedBot, compact: Bool) -> some View {
        agentSwitcher(current: bot) {
            HStack(spacing: compact ? 6 : 8) {
                AgentMarkTile(platform: bot.platformId, size: compact ? 26 : 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.displayName(for: bot))
                        .font(ArkFont.semibold(compact ? 14 : 14.5))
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
                if onSwitchBot != nil, store.visibleBots.count > 1 {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, compact ? 10 : 12)
            .padding(.vertical, 5)
            .frame(maxWidth: compact ? 155 : nil, alignment: .leading)
            .liquidGlassCapsule(interactive: false)
        }
    }

    /// Wraps the agent title capsule in a menu listing the other agents, so the user can hop
    /// between conversations without returning to the list.
    @ViewBuilder
    private func agentSwitcher<Label: View>(current bot: SyncedBot, @ViewBuilder label: () -> Label) -> some View {
        let others = store.visibleBots.filter { $0.id != bot.id }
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

    private func directStatusErrorPill(_ err: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ArkTheme.rose)
            Text(err)
                .font(ArkFont.medium(11.5))
                .foregroundStyle(ArkTheme.rose)
                .lineLimit(2)
            Spacer()
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .liquidGlassCard(cornerRadius: 14, accentBorder: ArkTheme.rose.opacity(0.35))
    }

    /// Floating sub-header bar for Gemini OAuth Direct: model selector + New Chat action.
    private func geminiOAuthControlsBar(for bot: SyncedBot) -> some View {
        let selectedModel = store.selectedGeminiOAuthModel
        return HStack(spacing: 8) {
            Spacer(minLength: 0)

            Menu {
                Section(String(localized: "GeminiWeb.Direct.ModelsSection", defaultValue: "Available Models")) {
                    ForEach(store.geminiOAuthModels) { model in
                        Button {
                            store.selectGeminiOAuthModel(id: model.id)
                        } label: {
                            if model.id == selectedModel.id {
                                Label(model.displayName, systemImage: "checkmark")
                            } else {
                                Text(model.displayName)
                            }
                        }
                    }
                }
                Divider()
                Button {
                    Task { await store.refreshGeminiOAuthModels(force: true) }
                } label: {
                    Label(String(localized: "GeminiWeb.Direct.RefreshModels", defaultValue: "Refresh Models"), systemImage: "arrow.clockwise")
                }
                Divider()
                Button {
                    store.startNewGeminiOAuthConversation(for: bot)
                } label: {
                    Label(String(localized: "New Chat"), systemImage: "square.and.pencil")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PlatformId.geminiOAuth.brandColor)
                    Text(selectedModel.displayName)
                        .font(ArkFont.semibold(11.5))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if store.geminiOAuthModelsLoading {
                ProgressView()
                    .controlSize(.mini)
            }
        }
    }

    /// Floating sub-header bar for Gemini Web Direct: live model selector (`otAQ7b`) + conversation switcher (`MaZiqc`).
    private func geminiWebDirectControlsBar(for bot: SyncedBot) -> some View {
        let selectedModel = store.selectedGeminiWebModel
        let modelLabel = selectedModel?.displayName ?? String(localized: "GeminiWeb.Direct.ModelAuto", defaultValue: "Auto")
        let busy = store.geminiWebDirectHistoryLoadingBotId == bot.id || store.geminiWebModelsLoading

        return HStack(spacing: 8) {
            Spacer(minLength: 0)

            Menu {
                Button {
                    store.selectGeminiWebModel(id: "")
                } label: {
                    if store.selectedGeminiWebModelId.isEmpty {
                        Label(String(localized: "GeminiWeb.Direct.ModelAutoServer", defaultValue: "Auto (Server Default)"), systemImage: "checkmark")
                    } else {
                        Text(String(localized: "GeminiWeb.Direct.ModelAutoServer", defaultValue: "Auto (Server Default)"))
                    }
                }

                if !store.geminiWebModels.isEmpty {
                    Section(String(localized: "GeminiWeb.Direct.ModelsSection", defaultValue: "Available Models")) {
                        ForEach(store.geminiWebModels) { model in
                            Button {
                                store.selectGeminiWebModel(id: model.id)
                            } label: {
                                if model.id == store.selectedGeminiWebModelId {
                                    Label(model.displayName, systemImage: "checkmark")
                                } else {
                                    Text(model.displayName)
                                }
                            }
                        }
                    }
                }

                Divider()
                Button {
                    Task { await store.refreshGeminiWebModels(force: true) }
                } label: {
                    Label(String(localized: "GeminiWeb.Direct.RefreshModels", defaultValue: "Refresh Models"), systemImage: "arrow.clockwise")
                }
                Divider()
                Button {
                    store.startNewGeminiWebConversation(for: bot)
                } label: {
                    Label(String(localized: "New Chat"), systemImage: "square.and.pencil")
                }
                Menu {
                    Button {
                        store.startNewGeminiWebConversation(for: bot)
                    } label: {
                        Label(String(localized: "New Chat"), systemImage: "square.and.pencil")
                    }

                    if !store.geminiWebConversations.isEmpty {
                        Section(String(localized: "GeminiWeb.Direct.ConversationsSection", defaultValue: "Recent Conversations")) {
                            ForEach(store.geminiWebConversations.prefix(20)) { conv in
                                Button {
                                    store.switchGeminiWebConversation(for: bot, conversationId: conv.conversationId)
                                } label: {
                                    if conv.conversationId == bot.activeSessionId {
                                        Label(conv.title, systemImage: "checkmark")
                                    } else {
                                        Text(conv.title)
                                    }
                                }
                            }
                        }
                    }

                    Divider()
                    Button {
                        Task {
                            await store.refreshGeminiWebConversations()
                            await store.refreshGeminiWebDirectHistory(for: bot, force: true)
                        }
                    } label: {
                        Label(String(localized: "Hark.Projects.Refresh", defaultValue: "Refresh List"), systemImage: "arrow.clockwise")
                    }
                } label: {
                    Label(String(localized: "Chat.Header.Conversations", defaultValue: "Conversations"), systemImage: "clock.arrow.circlepath")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PlatformId.geminiWeb.brandColor)
                    Text(modelLabel)
                        .font(ArkFont.semibold(11.5))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .frame(maxWidth: 160, alignment: .leading)
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)

            if busy {
                ProgressView()
                    .controlSize(.mini)
                    .padding(.trailing, 4)
            }
        }
    }

    /// Floating sub-header bar for ChatGPT Dot Direct: model selector (`model/list`) + Dot profile/session switcher.
    private func dotDirectControlsBar(for bot: SyncedBot) -> some View {
        let modelLabel: String = {
            if let m = store.selectedDotModel { return m.displayName }
            if !store.selectedDotModelId.isEmpty { return store.selectedDotModelId }
            return String(localized: "Dot.Direct.ModeRoom", defaultValue: "Dot Room")
        }()
        let busy = store.dotDirectHistoryLoadingBotId == bot.id || store.dotModelsLoading || store.dotProfilesLoading

        return HStack(spacing: 8) {
            Menu {
                Button {
                    store.selectDotModel(id: "")
                } label: {
                    if store.selectedDotModelId.isEmpty {
                        Label(String(localized: "Dot.Direct.ModeRoomDefault", defaultValue: "Dot Room (Default)"), systemImage: "checkmark")
                    } else {
                        Text(String(localized: "Dot.Direct.ModeRoomDefault", defaultValue: "Dot Room (Default)"))
                    }
                }

                if !store.dotModels.isEmpty {
                    Section(String(localized: "GeminiWeb.Direct.ModelsSection", defaultValue: "Available Models")) {
                        ForEach(store.dotModels) { model in
                            Button {
                                store.selectDotModel(id: model.id)
                            } label: {
                                if model.id == store.selectedDotModelId {
                                    Label(model.displayName, systemImage: "checkmark")
                                } else {
                                    Text(model.displayName)
                                }
                            }
                        }
                    }
                } else {
                    Section(String(localized: "GeminiWeb.Direct.ModelsSection", defaultValue: "Available Models")) {
                        Button {
                            store.selectDotModel(id: DotDirectProtocol.defaultNativeModel)
                        } label: {
                            if store.selectedDotModelId == DotDirectProtocol.defaultNativeModel {
                                Label(DotDirectProtocol.defaultNativeModel, systemImage: "checkmark")
                            } else {
                                Text(DotDirectProtocol.defaultNativeModel)
                            }
                        }
                    }
                }

                Divider()
                Button {
                    Task { await store.refreshDotModels(force: true) }
                } label: {
                    Label(String(localized: "GeminiWeb.Direct.RefreshModels", defaultValue: "Refresh Models"), systemImage: "arrow.clockwise")
                }
                Divider()
                Button {
                    Task { await store.startNewDotConversation(for: bot) }
                } label: {
                    Label(String(localized: "New Chat"), systemImage: "square.and.pencil")
                }
                Menu {
                    Button {
                        Task { await store.startNewDotConversation(for: bot) }
                    } label: {
                        Label(String(localized: "New Chat"), systemImage: "square.and.pencil")
                    }

                    if !store.dotProfiles.isEmpty {
                        Section(String(localized: "Dot.Direct.ProfilesSection", defaultValue: "Dot Profiles")) {
                            ForEach(store.dotProfiles) { profile in
                                Button {
                                    store.switchDotProfile(for: bot, profile: profile)
                                } label: {
                                    if profile.messagingRoomId == bot.activeSessionId {
                                        Label(profile.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(profile.displayName)
                                    }
                                }
                            }
                        }
                    }

                    Divider()
                    Button {
                        Task {
                            await store.refreshDotProfiles()
                            await store.refreshDotDirectHistory(for: bot, force: true)
                        }
                    } label: {
                        Label(String(localized: "Hark.Projects.Refresh", defaultValue: "Refresh List"), systemImage: "arrow.clockwise")
                    }
                } label: {
                    Label(String(localized: "Chat.Header.Conversations", defaultValue: "Conversations"), systemImage: "clock.arrow.circlepath")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "cpu")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PlatformId.dot.brandColor)
                    Text(modelLabel)
                        .font(ArkFont.semibold(11.5))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .frame(maxWidth: 160, alignment: .leading)
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            if busy {
                ProgressView()
                    .controlSize(.mini)
                    .padding(.trailing, 4)
            }
        }
    }

    /// Floating sub-header bar for Meta Muse Direct: session history switcher (right-aligned, compact; Muse has no new-chat).
    private func museDirectControlsBar(for bot: SyncedBot) -> some View {
        let activeSession = store.museSessions.first { $0.id == bot.activeSessionId }
        let sessionLabel = activeSession?.title ?? String(localized: "GeminiWeb.Direct.History", defaultValue: "History")
        let busy = store.museDirectHistoryLoadingBotId == bot.id || store.museSessionsLoading

        return HStack(spacing: 8) {
            Spacer(minLength: 0)

            Menu {
                if !store.museSessions.isEmpty {
                    Section(String(localized: "Muse.Direct.SessionsSection", defaultValue: "Muse Sessions")) {
                        ForEach(store.museSessions.filter { !$0.archived }.prefix(30)) { sess in
                            Button {
                                store.switchMuseSession(for: bot, sessionId: sess.id)
                            } label: {
                                if sess.id == bot.activeSessionId {
                                    Label(sess.title, systemImage: "checkmark")
                                } else {
                                    Text(sess.title)
                                }
                            }
                        }
                    }
                }

                Divider()
                Button {
                    Task {
                        await store.refreshMuseSessions()
                        await store.refreshMuseDirectHistory(for: bot, force: true)
                    }
                } label: {
                    Label(String(localized: "Hark.Projects.Refresh", defaultValue: "Refresh List"), systemImage: "arrow.clockwise")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PlatformId.metaMuse.brandColor)
                    Text(sessionLabel)
                        .font(ArkFont.medium(11.5))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .frame(maxWidth: 160, alignment: .leading)
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)


            if busy {
                ProgressView()
                    .controlSize(.mini)
                    .padding(.trailing, 4)
            }
        }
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
        if store.isGeminiWebDirectActive(for: bot) {
            if store.isGeminiWebDirectSignedIn {
                return String(localized: "Hark.Direct.Badge", defaultValue: "Direct")
            }
            if store.geminiWebDirectAuthExpired {
                return String(localized: "Hark.Direct.ExpiredBadge", defaultValue: "Direct · Expired")
            }
            return String(localized: "Hark.Direct.SignInBadge", defaultValue: "Direct · Sign In")
        }
        if store.isGeminiOAuthActive(for: bot) {
            if store.isGeminiOAuthSignedIn {
                return "OAuth"
            }
            if store.geminiOAuthAuthExpired {
                return String(localized: "Hark.Direct.ExpiredBadge", defaultValue: "Direct · Expired")
            }
            return String(localized: "Hark.Direct.SignInBadge", defaultValue: "Direct · Sign In")
        }
        if store.isDotDirectActive(for: bot) {
            if store.isDotDirectSignedIn {
                return String(localized: "Hark.Direct.Badge", defaultValue: "Direct")
            }
            if store.dotDirectAuthExpired {
                return String(localized: "Hark.Direct.ExpiredBadge", defaultValue: "Direct · Expired")
            }
            return String(localized: "Hark.Direct.SignInBadge", defaultValue: "Direct · Sign In")
        }
        if store.isMuseDirectActive(for: bot) {
            if store.isMuseDirectSignedIn {
                return String(localized: "Hark.Direct.Badge", defaultValue: "Direct")
            }
            if store.museDirectAuthExpired {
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


// MARK: - Hark Segmented Header Switcher & Projects Sheet

/// Hark-style dark translucent segmented capsule placed inside the chat top bar:
/// two segments — 「聊天」 (Main Chat) and 「项目」 (or the active project's truncated title).
/// The selected segment slides smoothly with a spring animation on a crisp white pill with dark text;
/// unselected text stays muted gray while keeping strong legibility in both dark and light themes.
private struct HarkHeaderSegmentControl: View {
    let isProjectSelected: Bool
    let projectTitle: String?
    let isBusy: Bool
    let canManage: Bool
    let onSelectChat: () -> Void
    let onTapProjects: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumbNamespace
    private let theme = ThemeStore.shared

    private var trackFill: Color {
        if colorScheme == .dark {
            return Color.black.opacity(0.48)
        }
        return Color(red: 0.12, green: 0.14, blue: 0.20).opacity(0.18)
    }

    private var trackThemeTint: Color {
        ArkTheme.accent.opacity(colorScheme == .dark ? 0.12 : 0.10)
    }

    private var trackBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.14)
            : Color(red: 0.10, green: 0.12, blue: 0.18).opacity(0.14)
    }

    private var activeTextColor: Color {
        Color(red: 0.08, green: 0.09, blue: 0.12)
    }

    private var inactiveTextColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.66)
            : Color(red: 0.20, green: 0.22, blue: 0.28).opacity(0.90)
    }

    private var projectLabel: String {
        if isProjectSelected, let title = projectTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        return String(localized: "Hark.Segment.Projects", defaultValue: "Projects")
    }

    var body: some View {
        let _ = theme.paletteId // ensure re-render when palette changes
        HStack(spacing: 2) {
            segmentButton(
                active: !isProjectSelected,
                title: String(localized: "Hark.Segment.Chat", defaultValue: "Chat"),
                showChevron: false,
                showSpinner: false,
                maxTextWidth: nil,
                action: onSelectChat
            )
            segmentButton(
                active: isProjectSelected,
                title: projectLabel,
                showChevron: true,
                showSpinner: isBusy,
                maxTextWidth: 92,
                action: onTapProjects
            )
        }
        .padding(3)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(trackFill))
                .overlay(Capsule().fill(trackThemeTint))
        }
        .overlay(
            Capsule()
                .strokeBorder(trackBorder, lineWidth: 0.75)
        )
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: isProjectSelected)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Hark.Projects.Switch", defaultValue: "Switch Hark Project"))
    }

    private func segmentButton(
        active: Bool,
        title: String,
        showChevron: Bool,
        showSpinner: Bool,
        maxTextWidth: CGFloat?,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 4) {
                if showSpinner {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(active ? activeTextColor : inactiveTextColor)
                        .scaleEffect(0.78)
                }
                Text(title)
                    .font(active ? ArkFont.semibold(12.5) : ArkFont.medium(12.5))
                    .foregroundStyle(active ? activeTextColor : inactiveTextColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: maxTextWidth)
                if showChevron && !showSpinner {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(active ? activeTextColor.opacity(0.65) : inactiveTextColor.opacity(0.78))
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background {
                if active {
                    Capsule()
                        .fill(Color.white)
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.14),
                            radius: 4,
                            y: 1.5
                        )
                        .matchedGeometryEffect(id: "hark-segment-thumb", in: thumbNamespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Bottom sheet listing Hark projects (active + collapsible archived), New Project creation,
/// and list refresh. Works identically in Desktop Bridge mode and Mobile Direct mode.
private struct HarkProjectsSheet: View {
    @Bindable var store: BotLoftStore
    let botId: String

    @Environment(\.dismiss) private var dismiss
    @State private var showNewProject = false
    @State private var newProjectTitle = ""
    @State private var showArchived = false

    private var bot: SyncedBot? {
        store.snapshot.bots.first { $0.id == botId }
    }

    var body: some View {
        ZStack {
            ArkBackdrop()

            if let bot {
                let projects = bot.harkProjects
                let canManage = store.canManageHarkProjects(for: bot)
                let isDirectActive = store.isHarkDirectActive(for: bot)
                let busy = store.harkProjectBusyBotId == bot.id || store.harkDirectHistoryLoadingBotId == bot.id
                let list = projects ?? []
                let activeProjects = list.filter { !$0.isMain && !$0.isArchived }
                let archivedProjects = list.filter { !$0.isMain && $0.isArchived }

                VStack(spacing: 0) {
                    // Sheet header
                    HStack(spacing: 10) {
                        Text(String(localized: "Hark.Projects.Section", defaultValue: "Hark Projects"))
                            .font(ArkFont.bold(18))
                            .tracking(-0.3)

                        Spacer(minLength: 6)

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            store.refreshHarkProjects(for: bot)
                            if isDirectActive && store.isHarkDirectSignedIn {
                                Task { await store.refreshHarkDirectHistory(for: bot, force: true) }
                            }
                        } label: {
                            Group {
                                if busy {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.system(size: 13, weight: .semibold))
                                }
                            }
                            .foregroundStyle(canManage ? .primary : .tertiary)
                            .frame(width: 34, height: 34)
                            .liquidGlassCircle(interactive: true)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canManage)
                        .accessibilityLabel(String(localized: "Hark.Projects.Refresh", defaultValue: "Refresh List"))

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            showNewProject = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "plus")
                                    .font(.system(size: 12, weight: .bold))
                                Text(String(localized: "Hark.Projects.New", defaultValue: "New Project"))
                                    .font(ArkFont.semibold(12.5))
                            }
                            .foregroundStyle(ArkTheme.onInk)
                            .padding(.horizontal, 13)
                            .frame(height: 34)
                            .background(ArkTheme.ink, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canManage)
                        .opacity(canManage ? 1 : 0.45)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 12)

                    if let error = store.harkProjectError, !error.isEmpty {
                        Text(error)
                            .font(ArkFont.medium(12))
                            .foregroundStyle(ArkTheme.rose)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 8)
                    }

                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if projects == nil {
                                HStack(spacing: 10) {
                                    ProgressView()
                                    Text(
                                        isDirectActive
                                            ? String(localized: "Hark.Projects.LoadingDirect", defaultValue: "Loading Hark projects…")
                                            : String(localized: "Hark.Projects.Loading", defaultValue: "Loading projects from your computer…")
                                    )
                                    .font(ArkFont.regular(13))
                                    .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 28)
                                .liquidGlassCard(cornerRadius: 18)
                            } else if activeProjects.isEmpty && archivedProjects.isEmpty {
                                VStack(spacing: 8) {
                                    Image(systemName: "folder.badge.plus")
                                        .font(.system(size: 26, weight: .medium))
                                        .foregroundStyle(ArkTheme.accent)
                                    Text(String(localized: "Hark.Projects.Empty", defaultValue: "No projects yet"))
                                        .font(ArkFont.semibold(14.5))
                                    Text(String(localized: "Hark.Projects.EmptyHint", defaultValue: "Create a project to keep separate tasks and context organized."))
                                        .font(ArkFont.regular(12.5))
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.center)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 26)
                                .liquidGlassCard(cornerRadius: 18)
                            } else {
                                if !activeProjects.isEmpty {
                                    VStack(spacing: 0) {
                                        ForEach(Array(activeProjects.enumerated()), id: \.element.id) { idx, project in
                                            if idx > 0 {
                                                Divider().padding(.leading, 44)
                                            }
                                            projectRow(project, bot: bot, canManage: canManage)
                                        }
                                    }
                                    .liquidGlassCard(cornerRadius: 18)
                                }

                                if !archivedProjects.isEmpty {
                                    VStack(spacing: 0) {
                                        Button {
                                            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                                                showArchived.toggle()
                                            }
                                        } label: {
                                            HStack(spacing: 10) {
                                                Image(systemName: "archivebox")
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 24)
                                                Text(
                                                    String.localizedStringWithFormat(
                                                        String(localized: "Hark.Projects.Archived", defaultValue: "Archived (%lld)"),
                                                        archivedProjects.count
                                                    )
                                                )
                                                .font(ArkFont.semibold(13.5))
                                                .foregroundStyle(.secondary)
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(.tertiary)
                                                    .rotationEffect(.degrees(showArchived ? 90 : 0))
                                            }
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 12)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)

                                        if showArchived {
                                            ForEach(archivedProjects) { project in
                                                Divider().padding(.leading, 44)
                                                projectRow(project, bot: bot, canManage: canManage)
                                            }
                                        }
                                    }
                                    .liquidGlassCard(cornerRadius: 18)
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 24)
                    }
                }
                .onAppear {
                    if archivedProjects.contains(where: { $0.id == bot.activeSessionId }) {
                        showArchived = true
                    }
                    if canManage {
                        store.refreshHarkProjects(for: bot)
                    }
                }
                .alert(String(localized: "Hark.Projects.New", defaultValue: "New Project"), isPresented: $showNewProject) {
                    TextField(String(localized: "Hark.Projects.NamePlaceholder", defaultValue: "Name (optional)"), text: $newProjectTitle)
                    Button(String(localized: "Cancel"), role: .cancel) { newProjectTitle = "" }
                    Button(String(localized: "Hark.Projects.Create", defaultValue: "Create")) {
                        let titleDraft = newProjectTitle
                        newProjectTitle = ""
                        store.createHarkProject(for: bot, title: titleDraft)
                        dismiss()
                    }
                } message: {
                    Text(String(localized: "Hark.Projects.NewHint", defaultValue: "Leave the name empty to let Hark name it from your first message."))
                }
            }
        }
    }

    private func projectRow(_ project: SyncedHarkProject, bot: SyncedBot, canManage: Bool) -> some View {
        let isSelected = project.id == bot.activeSessionId
        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            store.switchHarkProject(for: bot, projectId: project.id)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: project.isArchived ? "archivebox" : "folder")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? ArkTheme.accent : .secondary)
                    .frame(width: 24)
                Text(project.title)
                    .font(isSelected ? ArkFont.semibold(14) : ArkFont.regular(14))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ArkTheme.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(isSelected ? ArkTheme.accent.opacity(0.10) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canManage)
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

private struct GeminiOAuthAuthBanner: View {
    let expired: Bool
    let onTapSignIn: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: expired ? "exclamationmark.triangle.fill" : "person.badge.key.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(expired ? ArkTheme.amber : PlatformId.geminiOAuth.brandColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    expired
                        ? String(localized: "GeminiOAuth.ExpiredBannerTitle", defaultValue: "Gemini OAuth Authorization Expired")
                        : String(localized: "GeminiOAuth.SignInBannerTitle", defaultValue: "Authorize Gemini OAuth Direct")
                )
                .font(ArkFont.semibold(13))
                .foregroundStyle(.primary)
                Text(
                    expired
                        ? String(localized: "GeminiOAuth.ExpiredBannerSubtitle", defaultValue: "Re-authorize Google to continue direct chat on this iPhone.")
                        : String(localized: "GeminiOAuth.SignInBannerSubtitle", defaultValue: "Authorize with Google via in-app Safari — no computer or cookies needed.")
                )
                .font(ArkFont.regular(11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button(action: onTapSignIn) {
                Text(
                    expired
                        ? String(localized: "Hark.Direct.SignInAgain", defaultValue: "Sign In Again")
                        : String(localized: "GeminiOAuth.SignIn", defaultValue: "Authorize Google")
                )
                .font(ArkFont.semibold(12))
                .foregroundStyle(ArkTheme.onInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(ArkTheme.ink, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .liquidGlassCard(cornerRadius: 18, accentBorder: (expired ? ArkTheme.amber : PlatformId.geminiOAuth.brandColor).opacity(0.35))
    }
}

private struct GeminiWebDirectAuthBanner: View {
    let expired: Bool
    let onSignIn: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: expired ? "exclamationmark.triangle.fill" : "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(expired ? ArkTheme.amber : PlatformId.geminiWeb.brandColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(
                    expired
                        ? String(localized: "GeminiWeb.Direct.ExpiredBannerTitle", defaultValue: "Gemini Web Sign-In Expired")
                        : String(localized: "GeminiWeb.Direct.SignInBannerTitle", defaultValue: "Chat Directly with Gemini Web")
                )
                .font(ArkFont.semibold(12.5))
                .foregroundStyle(.primary)

                Text(
                    expired
                        ? String(localized: "GeminiWeb.Direct.ExpiredBannerSubtitle", defaultValue: "Sign in again to keep chatting while your computer is offline.")
                        : String(localized: "GeminiWeb.Direct.SignInBannerSubtitle", defaultValue: "Sign in on this iPhone to chat with Gemini Web even when your computer is offline.")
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
        .liquidGlassCard(cornerRadius: 18, accentBorder: (expired ? ArkTheme.amber : PlatformId.geminiWeb.brandColor).opacity(0.35))
    }
}

private struct DotDirectAuthBanner: View {
    let expired: Bool
    let onSignIn: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: expired ? "exclamationmark.triangle.fill" : "circle.hexagongrid.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(expired ? ArkTheme.amber : PlatformId.dot.brandColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(
                    expired
                        ? String(localized: "Dot.Direct.ExpiredBannerTitle", defaultValue: "ChatGPT Dot Sign-In Expired")
                        : String(localized: "Dot.Direct.SignInBannerTitle", defaultValue: "Chat Directly with ChatGPT Dot")
                )
                .font(ArkFont.semibold(12.5))
                .foregroundStyle(.primary)

                Text(
                    expired
                        ? String(localized: "Dot.Direct.ExpiredBannerSubtitle", defaultValue: "Sign in again to keep chatting while your computer is offline.")
                        : String(localized: "Dot.Direct.SignInBannerSubtitle", defaultValue: "Sign in on this iPhone to chat with ChatGPT Dot even when your computer is offline.")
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
        .liquidGlassCard(cornerRadius: 18, accentBorder: (expired ? ArkTheme.amber : PlatformId.dot.brandColor).opacity(0.35))
    }
}

private struct MuseDirectAuthBanner: View {
    let expired: Bool
    let onSignIn: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: expired ? "exclamationmark.triangle.fill" : "sparkles")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(expired ? ArkTheme.amber : PlatformId.metaMuse.brandColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(
                    expired
                        ? String(localized: "Muse.Direct.ExpiredBannerTitle", defaultValue: "Meta Muse Sign-In Expired")
                        : String(localized: "Muse.Direct.SignInBannerTitle", defaultValue: "Chat Directly with Meta Muse")
                )
                .font(ArkFont.semibold(12.5))
                .foregroundStyle(.primary)

                Text(
                    expired
                        ? String(localized: "Muse.Direct.ExpiredBannerSubtitle", defaultValue: "Sign in again to keep chatting while your computer is offline.")
                        : String(localized: "Muse.Direct.SignInBannerSubtitle", defaultValue: "Sign in on this iPhone to chat with Meta Muse even when your computer is offline.")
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
        .liquidGlassCard(cornerRadius: 18, accentBorder: (expired ? ArkTheme.amber : PlatformId.metaMuse.brandColor).opacity(0.35))
    }
}
