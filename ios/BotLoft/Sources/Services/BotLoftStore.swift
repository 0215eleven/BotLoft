import Foundation
import Observation
import UserNotifications

public enum BridgeConnectionState: Equatable {
    case unpaired
    case connecting
    case connected(hostName: String, activeHost: String)
    case offline(hostName: String)

    public var isBridgeConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

public struct PendingApprovalItem: Identifiable, Equatable {
    public var id: String { "\(accountId)::\(approval.id)" }
    public let accountId: String
    public let botName: String
    public let platformId: PlatformId
    public let approval: SyncedApproval
}

/// Serializes workspace cache JSON encoding and atomic file writes off the main actor.
private actor DiskCacheWriter {
    func write(_ snapshot: WorkspaceSnapshot, to url: URL) {
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }

    func remove(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

@Observable
@MainActor
public final class BotLoftStore {
    public var snapshot: WorkspaceSnapshot = .empty
    public var pairedDesktop: PairedDesktopInfo?
    public var connectionState: BridgeConnectionState = .unpaired
    public var typingByBotId: [String: Bool] = [:]
    public var desktopCapabilities: Set<String> = []
    public var lastError: String?
    public var pairingBusy = false

    // MARK: - Direct Hark State (Mobile Direct Mode)
    public var harkDirectCredentials: HarkDirectCredentials?
    public var preferDirectHark: Bool {
        didSet {
            UserDefaults.standard.set(preferDirectHark, forKey: HarkDirectAuth.preferDirectDefaultsKey)
        }
    }
    public var harkDirectAuthExpired = false
    public var harkDirectStatusError: String?
    public var harkDirectHistoryLoadingBotId: String?

    // MARK: - Direct Gemini Web State (Mobile Direct Mode)
    public var geminiWebDirectCredentials: GeminiWebDirectCredentials?
    public var preferDirectGeminiWeb: Bool {
        didSet {
            UserDefaults.standard.set(preferDirectGeminiWeb, forKey: GeminiWebDirectAuth.preferDirectDefaultsKey)
        }
    }
    public var geminiWebDirectAuthExpired = false
    public var geminiWebDirectStatusError: String?
    public var geminiWebDirectHistoryLoadingBotId: String?
    public var geminiWebModels: [GeminiWebModelOption] = []
    public var geminiWebModelsLoading = false
    public var selectedGeminiWebModelId: String {
        didSet {
            UserDefaults.standard.set(selectedGeminiWebModelId, forKey: GeminiWebDirectAuth.selectedModelIdDefaultsKey)
        }
    }
    public var geminiWebConversations: [GeminiWebConversationSummary] = []
    public var geminiWebConversationsLoading = false

    // MARK: - Locally Hidden Bots (Desktop-synced & Native Direct only)
    public static let hiddenBotIdsDefaultsKey = "botloft.hiddenBotIds"
    public private(set) var hiddenBotIds: Set<String> = []

    private let bridge = DesktopBridgeClient()
    private let cacheWriter = DiskCacheWriter()
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt: Int = 0
    private var cacheSaveTask: Task<Void, Never>?
    private var pendingDeltas: [String: SyncedMessage] = [:]
    private var deltaFlushTask: Task<Void, Never>?
    private var harkDirectWatchTasks: [String: Task<Void, Never>] = [:]
    private var harkDirectWatchTokens: [String: UUID] = [:]
    private var harkDirectGeneration: [String: UInt64] = [:]
    private var pendingDirectHarkProjects: [String: [HarkPendingProject]] = [:]
    private var geminiWebDirectTasks: [String: Task<Void, Never>] = [:]
    private var geminiWebDirectGeneration: [String: UInt64] = [:]

    private static var cacheUrl: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BotArk", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("workspace-cache.json")
    }

    public init() {
        self.pairedDesktop = KeychainStore.loadPairedDesktop()
        self.harkDirectCredentials = KeychainStore.loadHarkDirectCredentials()
        self.preferDirectHark = UserDefaults.standard.bool(forKey: HarkDirectAuth.preferDirectDefaultsKey)
        self.geminiWebDirectCredentials = KeychainStore.loadGeminiWebDirectCredentials()
        self.preferDirectGeminiWeb = UserDefaults.standard.bool(forKey: GeminiWebDirectAuth.preferDirectDefaultsKey)
        self.selectedGeminiWebModelId = UserDefaults.standard.string(forKey: GeminiWebDirectAuth.selectedModelIdDefaultsKey) ?? ""
        let savedHidden = UserDefaults.standard.stringArray(forKey: Self.hiddenBotIdsDefaultsKey) ?? []
        self.hiddenBotIds = Set(savedHidden)
        loadCacheFromDisk()
        if let desktop = pairedDesktop {
            connectionState = .offline(hostName: desktop.hostName)
            Task { await reconnectDesktop() }
        }
    }

    // MARK: - Derived Helpers

    /// Bots visible in the sidebar list and agent switcher (excludes locally hidden non-standalone bots).
    public var visibleBots: [SyncedBot] {
        snapshot.bots.filter { $0.isStandaloneWeb || !hiddenBotIds.contains($0.id) }
    }

    /// Non-standalone bots currently hidden on this device (restorable in Settings).
    public var hiddenBots: [SyncedBot] {
        snapshot.bots.filter { !$0.isStandaloneWeb && hiddenBotIds.contains($0.id) }
    }

    /// Locally hides a desktop-synced or native Hark direct bot on this device only.
    /// Does not modify desktop or server state. Standalone web bots use deletion instead.
    public func hideBot(botId: String) {
        if let bot = snapshot.bots.first(where: { $0.id == botId }), bot.isStandaloneWeb {
            return
        }
        guard hiddenBotIds.insert(botId).inserted else { return }
        persistHiddenBotIds()
    }

    /// Restores a previously hidden bot back into the sidebar list.
    public func unhideBot(botId: String) {
        guard hiddenBotIds.remove(botId) != nil else { return }
        persistHiddenBotIds()
    }

    /// Restores all locally hidden bots back into the sidebar list.
    public func unhideAllBots() {
        guard !hiddenBotIds.isEmpty else { return }
        hiddenBotIds.removeAll()
        persistHiddenBotIds()
    }

    private func persistHiddenBotIds() {
        if hiddenBotIds.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.hiddenBotIdsDefaultsKey)
        } else {
            UserDefaults.standard.set(Array(hiddenBotIds).sorted(), forKey: Self.hiddenBotIdsDefaultsKey)
        }
    }

    public var pendingApprovals: [PendingApprovalItem] {
        var list: [PendingApprovalItem] = []
        for (accountId, items) in snapshot.approvals {
            let bot = snapshot.bots.first { $0.activeAccountId == accountId }
            let acc = snapshot.accounts[accountId]
            let platform = bot?.platformId ?? acc?.platformId ?? .metaMuse
            let name = bot?.name ?? acc?.displayName ?? platform.displayName
            for apr in items where apr.status == "pending" {
                list.append(PendingApprovalItem(accountId: accountId, botName: name, platformId: platform, approval: apr))
            }
        }
        return list
    }

    public var isHarkDirectSignedIn: Bool {
        harkDirectCredentials?.hasSessionCookie == true && !harkDirectAuthExpired
    }

    public func isHarkDirectActive(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .hark, !bot.isStandaloneWeb else { return false }
        return preferDirectHark || !connectionState.isBridgeConnected
    }

    public var isGeminiWebDirectSignedIn: Bool {
        geminiWebDirectCredentials?.hasSigningCookie == true && !geminiWebDirectAuthExpired
    }

    public func isGeminiWebDirectActive(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .geminiWeb, !bot.isStandaloneWeb else { return false }
        return preferDirectGeminiWeb || !connectionState.isBridgeConnected
    }

    public var selectedGeminiWebModel: GeminiWebModelOption? {
        guard !selectedGeminiWebModelId.isEmpty else { return nil }
        return geminiWebModels.first { $0.id == selectedGeminiWebModelId }
    }

    public func status(for bot: SyncedBot) -> ConnectionStatus {
        if bot.isStandaloneWeb { return .online }
        if isHarkDirectActive(for: bot) {
            return isHarkDirectSignedIn ? .online : .offline
        }
        if isGeminiWebDirectActive(for: bot) {
            return isGeminiWebDirectSignedIn ? .online : .offline
        }
        // The snapshot's account status is the desktop's last report; while the bridge to that
        // computer is down it is stale, so don't show a green "online" dot next to "Offline".
        guard connectionState.isBridgeConnected else { return .offline }
        if let acc = snapshot.accounts[bot.activeAccountId] {
            return acc.status
        }
        return .offline
    }

    public var hasStandaloneBots: Bool {
        snapshot.bots.contains(where: \.isStandaloneWeb) || isHarkDirectSignedIn || isGeminiWebDirectSignedIn
    }

    public func canSend(to bot: SyncedBot) -> Bool {
        if bot.isStandaloneWeb { return true }
        if isHarkDirectActive(for: bot) { return isHarkDirectSignedIn }
        if isGeminiWebDirectActive(for: bot) { return isGeminiWebDirectSignedIn }
        return connectionState.isBridgeConnected
    }

    public func transportSummary(for bot: SyncedBot) -> String {
        if bot.isStandaloneWeb {
            return String(localized: "Direct Connection from This Device")
        }
        if isHarkDirectActive(for: bot) {
            if isHarkDirectSignedIn {
                return String(localized: "Hark.Direct.TransportSummary", defaultValue: "Direct from this iPhone · Hark")
            }
            if harkDirectAuthExpired {
                return String(localized: "Hark.Direct.SessionExpired", defaultValue: "Your Hark sign-in expired. Please sign in again.")
            }
            return String(localized: "Hark.Direct.NotSignedIn", defaultValue: "Sign in to Hark to chat directly from this iPhone.")
        }
        if isGeminiWebDirectActive(for: bot) {
            if isGeminiWebDirectSignedIn {
                return String(localized: "GeminiWeb.Direct.TransportSummary", defaultValue: "Direct from this iPhone · Gemini Web")
            }
            if geminiWebDirectAuthExpired {
                return String(localized: "GeminiWeb.Direct.SessionExpired", defaultValue: "Your Gemini Web sign-in expired. Please sign in again.")
            }
            return String(localized: "GeminiWeb.Direct.NotSignedIn", defaultValue: "Sign in to Gemini Web to chat directly from this iPhone.")
        }
        if case .connected(let hostName, _) = connectionState {
            if pairedDesktop?.isRelayActive == true {
                return String.localizedStringWithFormat(String(localized: "Connected via HTTPS Relay · %@"), hostName)
            }
            return String.localizedStringWithFormat(String(localized: "Connected through %@"), hostName)
        }
        return String(localized: "Offline read-only cache. Reconnects when the desktop is reachable.")
    }

    // MARK: - QR Pairing & Desktop Reconnection (LAN + Self-Hosted HTTPS Relay)

    public func pair(withUri rawUri: String) async {
        guard let payload = PairingPayload.parse(rawUri) else {
            lastError = String(localized: "Invalid QR code. Scan the pairing code in BotLoft’s desktop Mobile Sync settings.")
            return
        }
        pairingBusy = true
        lastError = nil
        defer { pairingBusy = false }

        do {
            let (info, initialSnapshot) = try await bridge.pair(payload: payload)
            self.pairedDesktop = info
            self.desktopCapabilities = Set(info.serverCapabilities ?? [])
            KeychainStore.savePairedDesktop(info)
            applySnapshot(initialSnapshot)
            connectionState = .connected(hostName: info.hostName, activeHost: info.activeHost)
            openLiveSocket(for: info)
            if ProcessInfo.processInfo.environment["BOTLOFT_TEST_PAIR_URI"] == nil {
                requestNotificationPermission()
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func updateRelayUrl(_ rawUrl: String?) async throws {
        guard var desktop = pairedDesktop else { return }
        let trimmed = rawUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            desktop.relayUrl = nil
        } else {
            guard let normalized = PairingPayload.normalizeRelayUrl(trimmed) else {
                throw DesktopBridgeError.serverError(
                    String(localized: "Relay URL must start with https:// (without query or credentials).")
                )
            }
            desktop.relayUrl = normalized
        }
        self.pairedDesktop = desktop
        KeychainStore.savePairedDesktop(desktop)
        await reconnectDesktop()
    }

    public func reconnectDesktop() async {
        guard var desktop = pairedDesktop else {
            connectionState = .unpaired
            return
        }
        connectionState = .connecting
        lastError = nil

        var hostsToTry: [String] = []
        if !desktop.isRelayActive && !desktop.activeHost.isEmpty {
            hostsToTry.append(desktop.activeHost)
        }
        for h in desktop.candidateHosts where !hostsToTry.contains(h) {
            hostsToTry.append(h)
        }

        if let best = await bridge.probeBestHost(hosts: hostsToTry, port: desktop.port, relayUrl: desktop.relayUrl) {
            desktop.activeHost = best
            self.pairedDesktop = desktop
            KeychainStore.savePairedDesktop(desktop)
            do {
                let (fresh, capabilities) = try await bridge.fetchSnapshotState(desktop: desktop)
                desktop.serverCapabilities = capabilities
                self.pairedDesktop = desktop
                KeychainStore.savePairedDesktop(desktop)
                desktopCapabilities = Set(capabilities)
                applySnapshot(fresh)
                reconnectAttempt = 0
                connectionState = .connected(hostName: desktop.hostName, activeHost: best)
                openLiveSocket(for: desktop)
                return
            } catch DesktopBridgeError.unauthorized {
                lastError = DesktopBridgeError.unauthorized.localizedDescription
                connectionState = .offline(hostName: desktop.hostName)
                return
            } catch {
                lastError = error.localizedDescription
            }
        }
        connectionState = .offline(hostName: desktop.hostName)
    }

    public func unpairDesktop() {
        reconnectTask?.cancel()
        reconnectTask = nil
        Task { await bridge.disconnectWebSocket() }
        KeychainStore.clearPairedDesktop()
        pairedDesktop = nil
        desktopCapabilities = []
        connectionState = .unpaired
    }

    public func wipeAllLocalData() {
        unpairDesktop()
        signOutHarkDirect()
        signOutGeminiWebDirect()
        KeychainStore.clearLegacyDirectHermesCredentials()
        cacheSaveTask?.cancel()
        cacheSaveTask = nil
        deltaFlushTask?.cancel()
        deltaFlushTask = nil
        pendingDeltas.removeAll()
        RenderCache.shared.clearAll()
        snapshot = .empty
        typingByBotId = [:]
        desktopCapabilities = []
        hiddenBotIds.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.hiddenBotIdsDefaultsKey)
        let url = Self.cacheUrl
        let writer = cacheWriter
        Task.detached(priority: .utility) {
            await writer.remove(at: url)
        }
    }

    #if DEBUG
    /// Populates a realistic offline workspace snapshot for iOS Simulator UI verification / screenshots.
    public func loadSimulatorDemoFixture(activeHarkProjectId: String? = nil) {
        let now = Date().timeIntervalSince1970 * 1000
        let grp = SyncedGroup(id: "grp_demo", name: "Workspace")
        var harkBot = SyncedBot(
            id: "demo_hark_1",
            platformId: .hark,
            name: "Hark",
            groupId: grp.id,
            pinned: true,
            activeAccountId: "acc_demo_hark",
            activeSessionId: activeHarkProjectId ?? "proj_main",
            lastActivityAt: now - 60_000
        )
        harkBot.harkProjects = [
            SyncedHarkProject(id: "proj_main", title: "Main Chat", main: true, archived: false),
            SyncedHarkProject(id: "proj_launch", title: "BotLoft 发布计划", main: false, archived: false),
            SyncedHarkProject(id: "proj_research", title: "iOS 液态玻璃调研", main: false, archived: false),
            SyncedHarkProject(id: "proj_old", title: "2026 Q3 复盘", main: false, archived: true)
        ]

        let webBot = SyncedBot(
            id: "demo_web_1",
            platformId: .grok,
            name: "Grok Web",
            groupId: grp.id,
            activeAccountId: "acc_demo_web",
            standaloneUrl: "https://grok.com",
            lastActivityAt: now - 300_000
        )

        let desktopBot = SyncedBot(
            id: "demo_desktop_1",
            platformId: .metaMuse,
            name: "Muse",
            groupId: grp.id,
            activeAccountId: "acc_demo_muse",
            lastActivityAt: now - 900_000
        )

        let dotBot = SyncedBot(
            id: "demo_dot_1",
            platformId: .dot,
            name: "Dot",
            groupId: grp.id,
            activeAccountId: "acc_demo_dot",
            lastActivityAt: now - 1_800_000
        )

        var snap = WorkspaceSnapshot.empty
        snap.groups = [grp]
        snap.bots = [harkBot, webBot, desktopBot, dotBot]
        snap.accounts = [
            "acc_demo_hark": SyncedAccount(id: "acc_demo_hark", platformId: .hark, displayName: "Hark", handle: "@hark", status: .online),
            "acc_demo_web": SyncedAccount(id: "acc_demo_web", platformId: .grok, displayName: "Grok Web", handle: "grok.com", status: .online),
            "acc_demo_muse": SyncedAccount(id: "acc_demo_muse", platformId: .metaMuse, displayName: "Muse", handle: "@muse", status: .online),
            "acc_demo_dot": SyncedAccount(id: "acc_demo_dot", platformId: .dot, displayName: "Dot", handle: "@dot", status: .online)
        ]
        snap.messages = [
            "demo_hark_1": [
                SyncedMessage(id: "m1", botId: "demo_hark_1", accountId: "acc_demo_hark", role: "user", text: "帮我整理一下今天 iOS 新版的发布清单。", createdAt: now - 180_000, delivery: "sent"),
                SyncedMessage(id: "m2", botId: "demo_hark_1", accountId: "acc_demo_hark", role: "bot", text: "已经整理好三项重点：\n1. 左侧列表支持左滑删除网页会话与本地隐藏助手\n2. 顶部栏升级为「聊天 / 项目」分段胶囊切换器\n3. 设置页支持随时恢复已隐藏的助手", createdAt: now - 120_000, delivery: "sent"),
                SyncedMessage(id: "m3", botId: "demo_hark_1", accountId: "acc_demo_hark", role: "user", text: "切到项目里也能保留上下文对吧？", createdAt: now - 80_000, delivery: "sent"),
                SyncedMessage(id: "m4", botId: "demo_hark_1", accountId: "acc_demo_hark", role: "bot", text: "是的，点击顶部「项目」可以直接在项目列表里切换或新建项目，切回「聊天」即回到主会话。", createdAt: now - 60_000, delivery: "sent")
            ],
            "demo_desktop_1": [
                SyncedMessage(id: "m5", botId: "demo_desktop_1", accountId: "acc_demo_muse", role: "bot", text: "桌面端已同步最新工作区消息。", createdAt: now - 900_000, delivery: "sent")
            ],
            "demo_dot_1": [
                SyncedMessage(id: "m6", botId: "demo_dot_1", accountId: "acc_demo_dot", role: "bot", text: "已为你准备好今日待办摘要。", createdAt: now - 1_800_000, delivery: "sent")
            ]
        ]

        self.snapshot = snap
        self.connectionState = .connected(hostName: "MacBook Pro", activeHost: "127.0.0.1")
    }
    #endif

    // MARK: - Encrypted AirDrop Offline Bundle Import (.botloft-sync)

    public func importOfflineBundle(fileData: Data, transferKey: String) throws {
        let outer = try JSONDecoder().decode(OfflineSyncOuterBundle.self, from: fileData)
        guard outer.format == "botark-sync-v1" else {
            throw DesktopBridgeError.invalidResponse(String.localizedStringWithFormat(String(localized: "Unsupported sync bundle format: %@"), outer.format))
        }
        let plainData = try SyncCrypto.decryptAesGcmCombined(outer.payload, keyBase64Url: transferKey)
        let inner = try JSONDecoder().decode(OfflineSyncInnerPayload.self, from: plainData)
        applySnapshot(inner.snapshot)
        lastError = nil
    }

    // MARK: - Standalone Web Bots (No Computer Needed)

    @discardableResult
    public func addStandaloneWebBot(platformId: PlatformId, name: String, customUrl: String? = nil) -> SyncedBot {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? platformId.displayName : trimmedName
        let rawUrl = (customUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? customUrl!.trimmingCharacters(in: .whitespacesAndNewlines)
            : platformId.defaultHomeUrl
        let finalUrl = rawUrl.hasPrefix("http://") || rawUrl.hasPrefix("https://")
            ? rawUrl
            : "https://\(rawUrl)"
        let host = URL(string: finalUrl)?.host ?? finalUrl

        let suffix = UUID().uuidString.prefix(8).lowercased()
        let accountId = "acc_ios_\(platformId.rawValue)_\(suffix)"
        let botId = "bot_ios_\(platformId.rawValue)_\(suffix)"

        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }

        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: platformId,
            displayName: displayName,
            handle: host,
            status: .online
        )
        let bot = SyncedBot(
            id: botId,
            platformId: platformId,
            name: displayName,
            groupId: groupId,
            activeAccountId: accountId,
            standaloneUrl: finalUrl
        )
        snapshot.bots.insert(bot, at: 0)
        snapshot.messages[botId] = []
        saveCacheToDisk()
        return bot
    }

    public func removeStandaloneBot(botId: String) {
        guard let removed = snapshot.bots.first(where: { $0.id == botId }) else { return }
        snapshot.bots.removeAll { $0.id == botId }
        snapshot.accounts.removeValue(forKey: removed.activeAccountId)
        snapshot.messages.removeValue(forKey: botId)
        saveCacheToDisk()
    }

    /// Converts an existing standalone Web Session bot into a native direct bot on this device.
    /// Returns `(convertedBot, needsLogin)` so the UI can immediately present the platform's
    /// direct login sheet if the user has not signed in natively yet.
    @discardableResult
    public func convertWebBotToNativeDirect(botId: String) -> (bot: SyncedBot, needsLogin: Bool)? {
        guard let idx = snapshot.bots.firstIndex(where: { $0.id == botId }) else { return nil }
        let existing = snapshot.bots[idx]
        guard existing.isStandaloneWeb, existing.platformId.supportsNativeMobileDirect else { return nil }

        let targetPlatform = existing.platformId
        WebBotSessionPool.shared.remove(botId: botId)

        // If another native bot for the same platform already exists, remove the duplicate web row and focus it.
        if let existingNative = snapshot.bots.first(where: { $0.platformId == targetPlatform && !$0.isStandaloneWeb }) {
            removeStandaloneBot(botId: botId)
            unhideBot(botId: existingNative.id)
            let needsLogin: Bool = switch targetPlatform {
            case .hark: !isHarkDirectSignedIn
            case .geminiWeb: !isGeminiWebDirectSignedIn
            default: false
            }
            return (existingNative, needsLogin)
        }

        snapshot.bots[idx].standaloneUrl = nil
        snapshot.messages[botId] = snapshot.messages[botId] ?? []
        if var acc = snapshot.accounts[existing.activeAccountId] {
            switch targetPlatform {
            case .hark:
                acc.handle = harkDirectCredentials?.handle ?? "app.hark.com"
                acc.status = isHarkDirectSignedIn ? .online : .offline
            case .geminiWeb:
                acc.handle = geminiWebDirectCredentials?.email ?? "gemini.google.com"
                acc.status = isGeminiWebDirectSignedIn ? .online : .offline
            default:
                break
            }
            snapshot.accounts[existing.activeAccountId] = acc
        }
        let converted = snapshot.bots[idx]
        saveCacheToDisk()
        let needsLogin: Bool = switch targetPlatform {
        case .hark: !isHarkDirectSignedIn
        case .geminiWeb: !isGeminiWebDirectSignedIn
        default: false
        }
        return (converted, needsLogin)
    }

    // MARK: - Messaging & Approvals (Desktop Bridge via LAN or HTTPS Relay)

    public func sendMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment] = []
    ) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else { return }

        let optimisticMedia: [SyncedMediaPart]? = attachments.isEmpty ? nil : attachments.map { att in
            let kind: String
            if att.mimeType.hasPrefix("image/") {
                kind = "image"
            } else if att.mimeType.hasPrefix("video/") {
                kind = "video"
            } else if att.mimeType.hasPrefix("audio/") {
                kind = "audio"
            } else {
                kind = "file"
            }
            return SyncedMediaPart(kind: kind, path: att.dataUrl, name: att.name, mimeType: att.mimeType)
        }

        let clientMsgId = "ios_msg_\(UUID().uuidString.lowercased())"
        var userMsg = SyncedMessage(
            id: clientMsgId,
            botId: bot.id,
            accountId: bot.activeAccountId,
            role: "user",
            text: trimmed,
            createdAt: Date().timeIntervalSince1970 * 1000,
            delivery: "sending",
            media: optimisticMedia
        )
        if isHarkDirectActive(for: bot) {
            await sendDirectHarkMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        if isGeminiWebDirectActive(for: bot) {
            await sendDirectGeminiWebMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        if let desktop = pairedDesktop, connectionState.isBridgeConnected {
            userMsg.isLocalRelayMessage = true
            appendOrUpdateMessage(botId: bot.id, message: userMsg)
            do {
                let messageId = try await bridge.sendMessage(
                    desktop: desktop,
                    botId: bot.id,
                    text: trimmed,
                    clientMessageId: clientMsgId,
                    attachments: attachments
                )
                if messageId != clientMsgId {
                    // Older desktops publish their own ID in the next snapshot.
                    snapshot.messages[bot.id]?.removeAll { $0.id == clientMsgId && $0.isLocalRelayMessage }
                }
            } catch {
                if let index = snapshot.messages[bot.id]?.firstIndex(where: { $0.id == clientMsgId && $0.isLocalRelayMessage }) {
                    snapshot.messages[bot.id]?[index].delivery = "failed"
                    snapshot.messages[bot.id]?[index].error = error.localizedDescription
                }
            }
            return
        }
        appendOrUpdateMessage(botId: bot.id, message: userMsg)

        if !attachments.isEmpty && trimmed.isEmpty {
            markMessageDelivery(botId: bot.id, messageId: clientMsgId, delivery: "failed", error: String(localized: "A desktop connection is required to send photos or videos."))
            return
        }

        markMessageDelivery(botId: bot.id, messageId: clientMsgId, delivery: "failed", error: String(localized: "Connect to the desktop app to message this platform."))
    }

    @discardableResult
    private func bumpHarkDirectGeneration(for botId: String) -> UInt64 {
        let next = (harkDirectGeneration[botId] ?? 0) &+ 1
        harkDirectGeneration[botId] = next
        return next
    }

    @discardableResult
    private func bumpGeminiWebDirectGeneration(for botId: String) -> UInt64 {
        let next = (geminiWebDirectGeneration[botId] ?? 0) &+ 1
        geminiWebDirectGeneration[botId] = next
        return next
    }

    public func stopGeneration(for bot: SyncedBot) {
        bumpHarkDirectGeneration(for: bot.id)
        harkDirectWatchTokens.removeValue(forKey: bot.id)
        if let watchTask = harkDirectWatchTasks.removeValue(forKey: bot.id) {
            watchTask.cancel()
        }
        bumpGeminiWebDirectGeneration(for: bot.id)
        if let gwTask = geminiWebDirectTasks.removeValue(forKey: bot.id) {
            gwTask.cancel()
        }
        pendingDeltas.removeValue(forKey: bot.id)
        typingByBotId[bot.id] = false
        if !isHarkDirectActive(for: bot) && !isGeminiWebDirectActive(for: bot),
           let desktop = pairedDesktop, connectionState.isBridgeConnected {
            Task { await bridge.stopGeneration(desktop: desktop, botId: bot.id) }
        }
    }

    public func startNewSession(for bot: SyncedBot) {
        if isGeminiWebDirectActive(for: bot) {
            startNewGeminiWebConversation(for: bot)
            return
        }
        if !isHarkDirectActive(for: bot), let desktop = pairedDesktop, connectionState.isBridgeConnected {
            Task { await bridge.startNewSession(desktop: desktop, botId: bot.id) }
        } else if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            bumpHarkDirectGeneration(for: bot.id)
            snapshot.bots[idx].activeSessionId = nil
            snapshot.messages[bot.id] = []
            saveCacheToDisk()
        }
    }

    // MARK: - Direct Hark (Mobile Direct Native Chat)

    public static let localDirectHarkBotId = "bot_ios_hark_direct"

    public func completeHarkDirectLogin(_ credentials: HarkDirectCredentials) {
        harkDirectCredentials = credentials
        harkDirectAuthExpired = false
        harkDirectStatusError = nil
        KeychainStore.saveHarkDirectCredentials(credentials)
        ensureNativeHarkBotIfNeeded(credentials: credentials)
    }

    public func signOutHarkDirect() {
        for (_, task) in harkDirectWatchTasks {
            task.cancel()
        }
        let allBotIds = Set(snapshot.bots.map(\.id)).union(harkDirectGeneration.keys)
        for botId in allBotIds {
            bumpHarkDirectGeneration(for: botId)
        }
        harkDirectWatchTasks.removeAll()
        harkDirectWatchTokens.removeAll()
        pendingDirectHarkProjects.removeAll()
        harkDirectCredentials = nil
        harkDirectAuthExpired = false
        harkDirectStatusError = nil
        KeychainStore.clearHarkDirectCredentials()
        for bot in snapshot.bots where bot.platformId == .hark && !bot.isStandaloneWeb {
            typingByBotId[bot.id] = false
        }
    }

    private func ensureNativeHarkBotIfNeeded(credentials: HarkDirectCredentials) {
        if snapshot.bots.contains(where: { $0.platformId == .hark && !$0.isStandaloneWeb }) {
            return
        }
        let accountId = "acc_ios_hark_direct"
        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }
        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: .hark,
            displayName: credentials.displayName ?? "Hark",
            handle: credentials.handle ?? "app.hark.com",
            status: .online
        )
        let bot = SyncedBot(
            id: Self.localDirectHarkBotId,
            platformId: .hark,
            name: "Hark",
            groupId: groupId,
            activeAccountId: accountId
        )
        snapshot.bots.insert(bot, at: 0)
        if snapshot.messages[bot.id] == nil {
            snapshot.messages[bot.id] = []
        }
        saveCacheToDisk()
    }

    public func refreshHarkDirectHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isHarkDirectActive(for: bot),
              let credentials = harkDirectCredentials,
              isHarkDirectSignedIn else { return }

        harkDirectHistoryLoadingBotId = bot.id
        defer {
            if harkDirectHistoryLoadingBotId == bot.id {
                harkDirectHistoryLoadingBotId = nil
            }
        }

        do {
            let latestBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
            let startGeneration = harkDirectGeneration[latestBot.id] ?? 0
            let conversationId = try await resolveDirectHarkConversationId(for: latestBot, credentials: credentials)
            try await reconcileHarkDirectHistory(
                botId: latestBot.id,
                accountId: latestBot.activeAccountId,
                conversationId: conversationId,
                credentials: credentials,
                force: force,
                expectedGeneration: startGeneration
            )
        } catch let err as HarkDirectError where err.isAuthFailure {
            harkDirectAuthExpired = true
            harkDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            harkDirectStatusError = error.localizedDescription
        }
    }

    /// Full transcript reconciliation via `/api/sync/poll?first=1`.
    /// Called after every watch completion/timeout, on returning to chat, on project switch,
    /// and on pull-to-refresh so no server reply is ever missed.
    private func reconcileHarkDirectHistory(
        botId: String,
        accountId: String,
        conversationId: String,
        credentials: HarkDirectCredentials,
        force: Bool,
        expectedGeneration: UInt64? = nil
    ) async throws {
        let history = try await HarkDirectClient.shared.fetchHistory(
            credentials: credentials,
            conversationId: conversationId
        )
        // Discard stale poll if a newer send, project switch, project create, stop, or sign-out
        // occurred while this reconciliation request was in flight.
        if let expectedGeneration, (harkDirectGeneration[botId] ?? 0) != expectedGeneration {
            return
        }
        // Guard against stale response if user switched projects while the poll was in flight.
        if let currentBot = snapshot.bots.first(where: { $0.id == botId }),
           let activeCid = currentBot.activeSessionId,
           !activeCid.isEmpty,
           activeCid != conversationId {
            return
        }
        // Avoid clobbering an active streaming watch unless explicitly forced (e.g. pull-to-refresh).
        if !force && harkDirectWatchTasks[botId] != nil {
            return
        }

        let synced = history.map { $0.toSyncedMessage(botId: botId, accountId: accountId) }
        // Preserve any local user message still in `"sending"` state if the server hasn't indexed it yet.
        let sendingLocal = (snapshot.messages[botId] ?? []).filter { msg in
            msg.isUser && msg.delivery == "sending" && !synced.contains(where: { $0.id == msg.id })
        }
        let merged = synced + sendingLocal
        if !merged.isEmpty || (snapshot.messages[botId]?.isEmpty ?? true) || force {
            pendingDeltas.removeValue(forKey: botId)
            snapshot.messages[botId] = merged
            harkDirectStatusError = nil
            scheduleCacheSave()
        }
    }

    private func resolveDirectHarkConversationId(
        for bot: SyncedBot,
        credentials: HarkDirectCredentials
    ) async throws -> String {
        if let existing = bot.activeSessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !existing.isEmpty {
            return existing
        }
        let resolved = try await HarkDirectClient.shared.resolveMainConversationId(credentials: credentials)
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }),
           (snapshot.bots[idx].activeSessionId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            snapshot.bots[idx].activeSessionId = resolved
            scheduleCacheSave()
        }
        return resolved
    }

    private func sendDirectHarkMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment],
        optimisticUserMsg: SyncedMessage
    ) async {
        appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)

        if !attachments.isEmpty {
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: String(localized: "Hark.Direct.AttachmentsDesktopOnly", defaultValue: "Direct mode currently supports text only. Connect to the desktop app to send photos or videos.")
            )
            return
        }

        guard let credentials = harkDirectCredentials, isHarkDirectSignedIn else {
            let err = harkDirectAuthExpired ? HarkDirectError.sessionExpired : HarkDirectError.notSignedIn
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: err.localizedDescription
            )
            return
        }

        harkDirectStatusError = nil
        let existingIds = Set((snapshot.messages[bot.id] ?? []).map(\.id))
        let sendGeneration = bumpHarkDirectGeneration(for: bot.id)

        do {
            let latestBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
            let conversationId = try await resolveDirectHarkConversationId(for: latestBot, credentials: credentials)
            guard harkDirectGeneration[bot.id] == sendGeneration else { return }

            let ack = try await HarkDirectClient.shared.sendMessage(
                credentials: credentials,
                conversationId: conversationId,
                text: text
            )
            // If user switched/created a project, stopped, signed out, or started a newer send
            // while sendMessage was awaiting its acknowledgment, discard cleanly so we never
            // write this old project's message or start an orphan watch into the new project.
            guard harkDirectGeneration[bot.id] == sendGeneration else { return }
            if let currentActive = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId,
               !currentActive.isEmpty,
               currentActive != conversationId {
                return
            }

            // Reconcile optimistic user message with server-assigned ID if provided.
            if let serverUserId = ack.userMessageId, !serverUserId.isEmpty {
                var list = snapshot.messages[bot.id] ?? []
                if let idx = list.firstIndex(where: { $0.id == optimisticUserMsg.id }) {
                    list[idx] = SyncedMessage(
                        id: serverUserId,
                        botId: bot.id,
                        accountId: latestBot.activeAccountId,
                        role: "user",
                        text: text,
                        createdAt: optimisticUserMsg.createdAt,
                        delivery: "sent"
                    )
                    snapshot.messages[bot.id] = list
                }
            } else {
                markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
            }
            scheduleCacheSave()

            // Cancel any prior watch cleanly; tag this watch with a unique token so a cancelled
            // prior watch can NEVER clear the new watch's task entry or typing indicator.
            harkDirectWatchTasks[bot.id]?.cancel()
            let watchToken = UUID()
            harkDirectWatchTokens[bot.id] = watchToken
            typingByBotId[bot.id] = true

            let botId = bot.id
            let accountId = latestBot.activeAccountId
            let botName = latestBot.name

            let watchTask = Task { @MainActor [weak self] in
                guard let self else { return }
                var shouldReconcile = false
                do {
                    let result = try await HarkDirectClient.shared.watchReply(
                        credentials: credentials,
                        conversationId: conversationId,
                        sendAck: ack,
                        afterMessageIds: existingIds
                    ) { msg, isDone in
                        await MainActor.run {
                            guard self.harkDirectWatchTokens[botId] == watchToken,
                                  self.harkDirectGeneration[botId] == sendGeneration else { return }
                            let synced = msg.toSyncedMessage(botId: botId, accountId: accountId)
                            if isDone {
                                self.pendingDeltas.removeValue(forKey: botId)
                                self.typingByBotId[botId] = false
                                self.appendOrUpdateMessage(botId: botId, message: synced)
                                self.scheduleCacheSave()
                                if !synced.text.isEmpty {
                                    self.postLocalNotification(title: botName, body: String(synced.text.prefix(120)))
                                }
                            } else {
                                if self.typingByBotId[botId] != true {
                                    self.typingByBotId[botId] = true
                                }
                                if !synced.text.isEmpty || !(synced.tools?.isEmpty ?? true) {
                                    self.pendingDeltas[botId] = synced
                                    self.scheduleDeltaFlush()
                                }
                            }
                        }
                    }

                    guard self.harkDirectWatchTokens[botId] == watchToken,
                          self.harkDirectGeneration[botId] == sendGeneration else { return }
                    self.harkDirectWatchTokens.removeValue(forKey: botId)
                    self.harkDirectWatchTasks.removeValue(forKey: botId)
                    self.typingByBotId[botId] = false
                    if let reply = result.reply {
                        let synced = reply.toSyncedMessage(botId: botId, accountId: accountId)
                        self.pendingDeltas.removeValue(forKey: botId)
                        self.appendOrUpdateMessage(botId: botId, message: synced)
                        self.scheduleCacheSave()
                    }
                    switch result.outcome {
                    case .completed:
                        self.harkDirectStatusError = nil
                        shouldReconcile = true
                    case .cancelled:
                        self.harkDirectStatusError = nil
                    case .failed, .timedOut:
                        self.harkDirectStatusError = result.errorMessage ?? HarkDirectError.timedOut.localizedDescription
                        shouldReconcile = true
                    }
                } catch let err as HarkDirectError where err.isAuthFailure {
                    guard self.harkDirectWatchTokens[botId] == watchToken,
                          self.harkDirectGeneration[botId] == sendGeneration else { return }
                    self.harkDirectWatchTokens.removeValue(forKey: botId)
                    self.harkDirectWatchTasks.removeValue(forKey: botId)
                    self.typingByBotId[botId] = false
                    self.harkDirectAuthExpired = true
                    self.harkDirectStatusError = err.localizedDescription
                } catch is CancellationError {
                    guard self.harkDirectWatchTokens[botId] == watchToken,
                          self.harkDirectGeneration[botId] == sendGeneration else { return }
                    self.harkDirectWatchTokens.removeValue(forKey: botId)
                    self.harkDirectWatchTasks.removeValue(forKey: botId)
                    self.typingByBotId[botId] = false
                } catch {
                    guard self.harkDirectWatchTokens[botId] == watchToken,
                          self.harkDirectGeneration[botId] == sendGeneration else { return }
                    self.harkDirectWatchTokens.removeValue(forKey: botId)
                    self.harkDirectWatchTasks.removeValue(forKey: botId)
                    self.typingByBotId[botId] = false
                    self.harkDirectStatusError = error.localizedDescription
                    shouldReconcile = true
                }

                // Always reconcile with `/api/sync/poll?first=1` after watch finishes or times out
                // so any reply missed by SSE/ID matching is pulled cleanly into the chat UI,
                // while discarding the poll if a newer send or project switch supersedes this turn.
                if shouldReconcile && self.harkDirectGeneration[botId] == sendGeneration {
                    try? await self.reconcileHarkDirectHistory(
                        botId: botId,
                        accountId: accountId,
                        conversationId: conversationId,
                        credentials: credentials,
                        force: false,
                        expectedGeneration: sendGeneration
                    )
                    if self.harkDirectGeneration[botId] == sendGeneration,
                       let updatedBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                        self.refreshHarkProjects(for: updatedBot)
                    }
                }
            }
            harkDirectWatchTasks[bot.id] = watchTask
        } catch let err as HarkDirectError where err.isAuthFailure {
            guard harkDirectGeneration[bot.id] == sendGeneration else { return }
            harkDirectAuthExpired = true
            harkDirectStatusError = err.localizedDescription
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
        } catch {
            guard harkDirectGeneration[bot.id] == sendGeneration else { return }
            harkDirectStatusError = error.localizedDescription
            markMessageDelivery(botId: bot.id, messageId: optimisticUserMsg.id, delivery: "failed", error: error.localizedDescription)
        }
    }

    // MARK: - Hark projects (desktop bridge or direct on-device API)

    /// Bot whose Hark project switch / create is in flight (drives the header spinner).
    public var harkProjectBusyBotId: String?
    public var harkProjectError: String?

    public func canManageHarkProjects(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .hark, !bot.isStandaloneWeb else { return false }
        if isHarkDirectActive(for: bot) {
            return isHarkDirectSignedIn
        }
        return pairedDesktop != nil && connectionState.isBridgeConnected
    }

    public func switchHarkProject(for bot: SyncedBot, projectId: String) {
        guard canManageHarkProjects(for: bot), bot.activeSessionId != projectId else { return }
        harkProjectError = nil
        harkProjectBusyBotId = bot.id

        if isHarkDirectActive(for: bot) {
            bumpHarkDirectGeneration(for: bot.id)
            harkDirectWatchTokens.removeValue(forKey: bot.id)
            harkDirectWatchTasks.removeValue(forKey: bot.id)?.cancel()
            pendingDeltas.removeValue(forKey: bot.id)
            typingByBotId[bot.id] = false
            if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                snapshot.bots[idx].activeSessionId = projectId
            }
            snapshot.messages[bot.id] = []
            scheduleCacheSave()
            let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
            Task {
                await refreshHarkDirectHistory(for: updatedBot, force: true)
                if harkProjectBusyBotId == bot.id { harkProjectBusyBotId = nil }
            }
            return
        }

        guard let desktop = pairedDesktop else { return }
        // Optimistic: the desktop confirms with a snapshot carrying the new activeSessionId and
        // that project's history.
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = projectId
        }
        snapshot.messages[bot.id] = []
        Task {
            do {
                try await bridge.switchHarkProject(desktop: desktop, botId: bot.id, projectId: projectId)
            } catch {
                harkProjectError = error.localizedDescription
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if harkProjectBusyBotId == bot.id { harkProjectBusyBotId = nil }
        }
    }

    public func createHarkProject(for bot: SyncedBot, title: String) {
        guard canManageHarkProjects(for: bot) else { return }
        harkProjectError = nil
        harkProjectBusyBotId = bot.id
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)

        if isHarkDirectActive(for: bot) {
            guard let credentials = harkDirectCredentials, isHarkDirectSignedIn else {
                harkProjectBusyBotId = nil
                return
            }
            let createGeneration = bumpHarkDirectGeneration(for: bot.id)
            harkDirectWatchTokens.removeValue(forKey: bot.id)
            harkDirectWatchTasks.removeValue(forKey: bot.id)?.cancel()
            pendingDeltas.removeValue(forKey: bot.id)
            typingByBotId[bot.id] = false
            Task {
                do {
                    let newId = try await HarkDirectClient.shared.createProject(
                        credentials: credentials,
                        title: trimmed
                    )
                    guard harkDirectGeneration[bot.id] == createGeneration else {
                        if harkProjectBusyBotId == bot.id { harkProjectBusyBotId = nil }
                        return
                    }
                    let displayTitle = trimmed.isEmpty ? "新项目" : trimmed
                    var pending = pendingDirectHarkProjects[bot.id] ?? []
                    pending.insert(HarkPendingProject(id: newId, title: displayTitle), at: 0)
                    pendingDirectHarkProjects[bot.id] = pending

                    bumpHarkDirectGeneration(for: bot.id)
                    if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                        snapshot.bots[idx].activeSessionId = newId
                        let existingRows = snapshot.bots[idx].harkProjects ?? []
                        snapshot.bots[idx].harkProjects = HarkProjectsMerge.merge(rows: existingRows, pending: pending)
                    }
                    snapshot.messages[bot.id] = []
                    scheduleCacheSave()

                    if let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) {
                        await refreshHarkDirectProjectsNow(for: updatedBot, credentials: credentials)
                        await refreshHarkDirectHistory(for: updatedBot, force: true)
                    }
                } catch let err as HarkDirectError where err.isAuthFailure {
                    harkDirectAuthExpired = true
                    harkProjectError = err.localizedDescription
                } catch {
                    harkProjectError = error.localizedDescription
                }
                if harkProjectBusyBotId == bot.id { harkProjectBusyBotId = nil }
            }
            return
        }

        guard let desktop = pairedDesktop else { return }
        Task {
            do {
                try await bridge.createHarkProject(desktop: desktop, botId: bot.id, title: trimmed)
            } catch {
                harkProjectError = error.localizedDescription
            }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if harkProjectBusyBotId == bot.id { harkProjectBusyBotId = nil }
        }
    }

    public func refreshHarkProjects(for bot: SyncedBot) {
        guard canManageHarkProjects(for: bot) else { return }
        if isHarkDirectActive(for: bot) {
            guard let credentials = harkDirectCredentials, isHarkDirectSignedIn else { return }
            Task {
                await refreshHarkDirectProjectsNow(for: bot, credentials: credentials)
            }
            return
        }
        guard let desktop = pairedDesktop else { return }
        Task { await bridge.refreshHarkProjects(desktop: desktop, botId: bot.id) }
    }

    private func refreshHarkDirectProjectsNow(
        for bot: SyncedBot,
        credentials: HarkDirectCredentials
    ) async {
        do {
            let rows = try await HarkDirectClient.shared.listProjects(credentials: credentials)
            let pending = pendingDirectHarkProjects[bot.id] ?? []
            let merged = HarkProjectsMerge.merge(rows: rows, pending: pending)
            pendingDirectHarkProjects[bot.id] = HarkProjectsMerge.prune(rows: rows, pending: pending)

            if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                snapshot.bots[idx].harkProjects = merged
                let active = snapshot.bots[idx].activeSessionId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if active.isEmpty, let fallback = merged.first(where: \.isMain) ?? merged.first {
                    snapshot.bots[idx].activeSessionId = fallback.id
                }
                scheduleCacheSave()
            }
            harkProjectError = nil
        } catch let err as HarkDirectError where err.isAuthFailure {
            harkDirectAuthExpired = true
            harkProjectError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            harkProjectError = error.localizedDescription
        }
    }

    // MARK: - Direct Gemini Web (Mobile Direct Native Chat)

    public static let localDirectGeminiWebBotId = "bot_ios_gemini_web_direct"

    public func completeGeminiWebDirectLogin(_ credentials: GeminiWebDirectCredentials) {
        geminiWebDirectCredentials = credentials
        geminiWebDirectAuthExpired = false
        geminiWebDirectStatusError = nil
        KeychainStore.saveGeminiWebDirectCredentials(credentials)
        ensureNativeGeminiWebBotIfNeeded(credentials: credentials)
        Task {
            await refreshGeminiWebModels(force: true)
            await refreshGeminiWebConversations()
        }
    }

    public func signOutGeminiWebDirect() {
        for (_, task) in geminiWebDirectTasks {
            task.cancel()
        }
        let allBotIds = Set(snapshot.bots.map(\.id)).union(geminiWebDirectGeneration.keys)
        for botId in allBotIds {
            bumpGeminiWebDirectGeneration(for: botId)
        }
        geminiWebDirectTasks.removeAll()
        geminiWebDirectCredentials = nil
        geminiWebDirectAuthExpired = false
        geminiWebDirectStatusError = nil
        geminiWebModels = []
        geminiWebConversations = []
        KeychainStore.clearGeminiWebDirectCredentials()
        Task { await GeminiWebDirectClient.shared.clearCaches() }
        for bot in snapshot.bots where bot.platformId == .geminiWeb && !bot.isStandaloneWeb {
            typingByBotId[bot.id] = false
        }
    }

    private func ensureNativeGeminiWebBotIfNeeded(credentials: GeminiWebDirectCredentials) {
        if let existingIdx = snapshot.bots.firstIndex(where: { $0.platformId == .geminiWeb && !$0.isStandaloneWeb }) {
            let accId = snapshot.bots[existingIdx].activeAccountId
            if var acc = snapshot.accounts[accId] {
                acc.displayName = credentials.displayName ?? acc.displayName
                acc.handle = credentials.email ?? acc.handle
                acc.status = .online
                snapshot.accounts[accId] = acc
            }
            unhideBot(botId: snapshot.bots[existingIdx].id)
            saveCacheToDisk()
            return
        }
        let accountId = "acc_ios_gemini_web_direct"
        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }
        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: .geminiWeb,
            displayName: credentials.displayName ?? "Gemini Web",
            handle: credentials.email ?? "gemini.google.com",
            status: .online
        )
        let bot = SyncedBot(
            id: Self.localDirectGeminiWebBotId,
            platformId: .geminiWeb,
            name: "Gemini Web",
            groupId: groupId,
            activeAccountId: accountId
        )
        snapshot.bots.insert(bot, at: 0)
        if snapshot.messages[bot.id] == nil {
            snapshot.messages[bot.id] = []
        }
        saveCacheToDisk()
    }

    public func refreshGeminiWebModels(force: Bool = false) async {
        guard let credentials = geminiWebDirectCredentials, isGeminiWebDirectSignedIn else { return }
        if geminiWebModelsLoading && !force { return }
        geminiWebModelsLoading = true
        defer { geminiWebModelsLoading = false }
        do {
            let fetched = try await GeminiWebDirectClient.shared.listModels(credentials: credentials, forceRefresh: force)
            geminiWebModels = fetched
            if !selectedGeminiWebModelId.isEmpty && !fetched.contains(where: { $0.id == selectedGeminiWebModelId }) {
                selectedGeminiWebModelId = ""
            }
        } catch let err as GeminiWebDirectError where err.isAuthFailure {
            geminiWebDirectAuthExpired = true
            geminiWebDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            // Keep existing cached model list on transient errors.
        }
    }

    public func selectGeminiWebModel(id: String) {
        selectedGeminiWebModelId = id
    }

    public func refreshGeminiWebConversations() async {
        guard let credentials = geminiWebDirectCredentials, isGeminiWebDirectSignedIn else { return }
        geminiWebConversationsLoading = true
        defer { geminiWebConversationsLoading = false }
        do {
            let list = try await GeminiWebDirectClient.shared.listConversations(credentials: credentials, pageSize: 30)
            geminiWebConversations = list
            geminiWebDirectStatusError = nil
        } catch let err as GeminiWebDirectError where err.isAuthFailure {
            geminiWebDirectAuthExpired = true
            geminiWebDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            geminiWebDirectStatusError = error.localizedDescription
        }
    }

    public func switchGeminiWebConversation(for bot: SyncedBot, conversationId: String) {
        guard isGeminiWebDirectActive(for: bot) else { return }
        let normalized = GeminiWebDirectProtocol.normalizeConversationId(conversationId)
        guard !normalized.isEmpty else { return }
        bumpGeminiWebDirectGeneration(for: bot.id)
        geminiWebDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = normalized
        }
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
        let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
        Task {
            await refreshGeminiWebDirectHistory(for: updatedBot, force: true)
        }
    }

    public func startNewGeminiWebConversation(for bot: SyncedBot) {
        guard isGeminiWebDirectActive(for: bot) else { return }
        bumpGeminiWebDirectGeneration(for: bot.id)
        geminiWebDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = nil
        }
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
    }

    public func refreshGeminiWebDirectHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isGeminiWebDirectActive(for: bot),
              let credentials = geminiWebDirectCredentials,
              isGeminiWebDirectSignedIn else { return }
        if !force && geminiWebDirectTasks[bot.id] != nil { return }

        let sessionId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId
        guard let sessionId, !sessionId.isEmpty else { return }

        let gen = geminiWebDirectGeneration[bot.id] ?? 0
        geminiWebDirectHistoryLoadingBotId = bot.id
        defer {
            if geminiWebDirectHistoryLoadingBotId == bot.id {
                geminiWebDirectHistoryLoadingBotId = nil
            }
        }

        do {
            let transcript = try await GeminiWebDirectClient.shared.getConversation(
                credentials: credentials,
                conversationId: sessionId
            )
            guard (geminiWebDirectGeneration[bot.id] ?? 0) == gen else { return }
            var mapped = GeminiWebDirectProtocol.toSyncedMessages(
                transcript: transcript,
                botId: bot.id,
                accountId: bot.activeAccountId
            )
            // Download any authenticated Google media URLs (generated images) into data: URIs so UI renders & saves them.
            for idx in mapped.indices {
                if let media = mapped[idx].media, !media.isEmpty {
                    let resolved = await GeminiWebDirectClient.shared.resolveMediaParts(
                        credentials: credentials,
                        parts: media
                    )
                    mapped[idx].media = resolved
                }
            }
            guard (geminiWebDirectGeneration[bot.id] ?? 0) == gen else { return }
            if !mapped.isEmpty {
                snapshot.messages[bot.id] = mapped
                if let lastTs = mapped.last?.createdAt,
                   let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                    snapshot.bots[idx].lastActivityAt = max(snapshot.bots[idx].lastActivityAt, lastTs)
                }
                scheduleCacheSave()
            }
            geminiWebDirectStatusError = nil
        } catch let err as GeminiWebDirectError where err.isAuthFailure {
            geminiWebDirectAuthExpired = true
            geminiWebDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            geminiWebDirectStatusError = error.localizedDescription
        }
    }

    private func sendDirectGeminiWebMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment],
        optimisticUserMsg: SyncedMessage
    ) async {
        guard let credentials = geminiWebDirectCredentials, isGeminiWebDirectSignedIn else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: String(localized: "GeminiWeb.Direct.NotSignedIn", defaultValue: "Sign in to Gemini Web to chat directly from this iPhone.")
            )
            return
        }

        let generation = bumpGeminiWebDirectGeneration(for: bot.id)
        geminiWebDirectTasks.removeValue(forKey: bot.id)?.cancel()

        var sentUserMsg = optimisticUserMsg
        sentUserMsg.delivery = "accepted"
        appendOrUpdateMessage(botId: bot.id, message: sentUserMsg)

        let replyId = "geminiweb_reply_\(UUID().uuidString.prefix(12))"
        let placeholderReply = SyncedMessage(
            id: replyId,
            botId: bot.id,
            accountId: bot.activeAccountId,
            role: "bot",
            text: "",
            createdAt: Date().timeIntervalSince1970 * 1000,
            tools: [
                SyncedToolCall(id: "\(replyId)_thinking", name: "Thinking", status: "running", summary: nil)
            ]
        )
        appendOrUpdateMessage(botId: bot.id, message: placeholderReply)
        typingByBotId[bot.id] = true
        geminiWebDirectStatusError = nil

        let activeSessionId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId
        let chosenModel = selectedGeminiWebModel
        let botId = bot.id
        let accountId = bot.activeAccountId

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let finalSnap = try await GeminiWebDirectClient.shared.streamMessage(
                    credentials: credentials,
                    text: text,
                    conversationId: activeSessionId,
                    model: chosenModel,
                    attachments: attachments
                ) { [weak self] partial in
                    await MainActor.run {
                        guard let self, (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                        let msg = SyncedMessage(
                            id: replyId,
                            botId: botId,
                            accountId: accountId,
                            role: "bot",
                            text: partial.renderedTextWithCitations,
                            createdAt: placeholderReply.createdAt,
                            tools: partial.tools.isEmpty ? nil : partial.tools,
                            media: partial.media.isEmpty ? nil : partial.media
                        )
                        self.appendOrUpdateMessage(botId: botId, message: msg)
                    }
                }

                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                let resolvedMedia: [SyncedMediaPart]
                if finalSnap.media.isEmpty {
                    resolvedMedia = []
                } else {
                    resolvedMedia = await GeminiWebDirectClient.shared.resolveMediaParts(
                        credentials: credentials,
                        parts: finalSnap.media
                    )
                }
                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }

                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                let finalMsg = SyncedMessage(
                    id: finalSnap.candidateId.isEmpty ? replyId : finalSnap.candidateId,
                    botId: botId,
                    accountId: accountId,
                    role: "bot",
                    text: finalSnap.renderedTextWithCitations,
                    createdAt: Date().timeIntervalSince1970 * 1000,
                    tools: finalSnap.tools.isEmpty ? nil : finalSnap.tools,
                    media: resolvedMedia.isEmpty ? nil : resolvedMedia
                )
                if finalMsg.id != replyId {
                    self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                }
                self.appendOrUpdateMessage(botId: botId, message: finalMsg)

                if !finalSnap.conversationId.isEmpty {
                    let normConvId = GeminiWebDirectProtocol.normalizeConversationId(finalSnap.conversationId)
                    if let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                        self.snapshot.bots[idx].activeSessionId = normConvId
                        self.snapshot.bots[idx].lastActivityAt = Date().timeIntervalSince1970 * 1000
                    }
                }
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
                self.scheduleCacheSave()

                // Refresh conversation list in the background so new chats appear immediately.
                await self.refreshGeminiWebConversations()
            } catch let err as GeminiWebDirectError where err.isAuthFailure {
                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                self.geminiWebDirectAuthExpired = true
                self.geminiWebDirectStatusError = err.localizedDescription
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
            } catch is CancellationError {
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
            } catch let err as GeminiWebDirectError {
                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
                if case .cancelled = err {
                    return
                }
                self.geminiWebDirectStatusError = err.localizedDescription
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
                // Reconcile against history in case server completed generation despite stream drop.
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshGeminiWebDirectHistory(for: currentBot, force: true)
                }
            } catch {
                guard (self.geminiWebDirectGeneration[botId] ?? 0) == generation else { return }
                self.geminiWebDirectStatusError = error.localizedDescription
                self.typingByBotId[botId] = false
                self.geminiWebDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: error.localizedDescription)
            }
        }
        geminiWebDirectTasks[botId] = task
    }

    public var canSendToRooms: Bool {
        connectionState.isBridgeConnected
    }

    public var canCreateRooms: Bool {
        connectionState.isBridgeConnected &&
        desktopCapabilities.contains(DesktopBridgeClient.roomCreateCapability)
    }

    /// Synced desktop bots eligible for new collaboration rooms: excludes Orca
    /// (1-1 only on desktop), phone-local standalone bots, and offline bots.
    public var eligibleRoomBots: [SyncedBot] {
        snapshot.bots.filter { bot in
            bot.platformId.supportsCollabRooms &&
            !bot.isStandaloneWeb &&
            !bot.id.hasPrefix("bot_ios_") &&
            status(for: bot).isLive
        }
    }

    public static func validateRoomCreation(
        title: String,
        goal: String,
        memberIds: [String],
        turnLimit: Int
    ) -> String? {
        var seen = Set<String>()
        for id in memberIds {
            let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty || !seen.insert(clean).inserted {
                return String(localized: "Each member can only be selected once.")
            }
        }
        if memberIds.count < CreateRoomRequest.minMembers || memberIds.count > CreateRoomRequest.maxMembers {
            return String.localizedStringWithFormat(
                String(localized: "Choose %lld–%lld members"),
                CreateRoomRequest.minMembers,
                CreateRoomRequest.maxMembers
            )
        }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).count > CreateRoomRequest.titleMaxChars {
            return String.localizedStringWithFormat(
                String(localized: "Room name must be at most %lld characters."),
                CreateRoomRequest.titleMaxChars
            )
        }
        if goal.trimmingCharacters(in: .whitespacesAndNewlines).count > CreateRoomRequest.goalMaxChars {
            return String.localizedStringWithFormat(
                String(localized: "Goal must be at most %lld characters."),
                CreateRoomRequest.goalMaxChars
            )
        }
        if turnLimit < CreateRoomRequest.minTurnLimit || turnLimit > CreateRoomRequest.maxTurnLimit {
            return String.localizedStringWithFormat(
                String(localized: "Turn limit must be between %lld and %lld."),
                CreateRoomRequest.minTurnLimit,
                CreateRoomRequest.maxTurnLimit
            )
        }
        return nil
    }

    @discardableResult
    public func createRoom(
        title: String,
        goal: String,
        memberIds: [String],
        mode: RoomReplyMode,
        turnLimit: Int,
        clientRequestId: String = RoomCreateRequestTracker.makeClientRequestId()
    ) async throws -> String {
        if let validationError = Self.validateRoomCreation(
            title: title,
            goal: goal,
            memberIds: memberIds,
            turnLimit: turnLimit
        ) {
            throw DesktopBridgeError.serverError(validationError)
        }
        guard canCreateRooms, let desktop = pairedDesktop else {
            throw DesktopBridgeError.serverError(
                String(localized: "This desktop does not support creating rooms yet. Update BotLoft Desktop and reconnect.")
            )
        }
        let request = CreateRoomRequest(
            title: title,
            goal: goal,
            memberIds: memberIds,
            mode: mode,
            turnLimit: turnLimit,
            clientRequestId: clientRequestId
        )
        let response = try await bridge.createRoom(desktop: desktop, request: request)
        guard let roomId = response.roomId else {
            throw DesktopBridgeError.invalidResponse(String(localized: "Missing room ID"))
        }
        if let room = response.room {
            var rooms = snapshot.rooms ?? []
            if let idx = rooms.firstIndex(where: { $0.id == room.id }) {
                rooms[idx] = room
            } else {
                rooms.insert(room, at: 0)
            }
            snapshot.rooms = rooms
        }
        return roomId
    }

    public func sendRoomMessage(roomId: String, text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let desktop = pairedDesktop, connectionState.isBridgeConnected else {
            lastError = String(localized: "Connect to the desktop app to message collaboration rooms.")
            return
        }
        let clientMsgId = "ios_room_\(UUID().uuidString.lowercased())"
        var userMsg = SyncedRoomMessage(
            id: clientMsgId,
            author: "User",
            text: trimmed,
            createdAt: Date().timeIntervalSince1970 * 1000,
            delivery: "sending"
        )
        userMsg.isLocalRelayMessage = true
        upsertRoomMessage(roomId: roomId, message: userMsg)
        do {
            let messageId = try await bridge.sendRoomMessage(
                desktop: desktop,
                roomId: roomId,
                text: trimmed,
                clientMessageId: clientMsgId
            )
            if messageId != clientMsgId {
                removeLocalRelayRoomMessage(roomId: roomId, messageId: clientMsgId)
            }
        } catch {
            updateLocalRelayRoomMessage(roomId: roomId, messageId: clientMsgId) { msg in
                msg.delivery = "failed"
                msg.error = error.localizedDescription
            }
        }
    }

    public func stopRoom(roomId: String) {
        guard let desktop = pairedDesktop, connectionState.isBridgeConnected else { return }
        Task { await bridge.stopRoom(desktop: desktop, roomId: roomId) }
    }

    private func upsertRoomMessage(roomId: String, message: SyncedRoomMessage) {
        guard var currentRooms = snapshot.rooms,
              let roomIdx = currentRooms.firstIndex(where: { $0.id == roomId }) else { return }
        var room = currentRooms[roomIdx]
        if let idx = room.messages.firstIndex(where: { $0.id == message.id }) {
            room.messages[idx] = message
        } else {
            room.messages.append(message)
        }
        currentRooms[roomIdx] = room
        snapshot.rooms = currentRooms
    }

    private func removeLocalRelayRoomMessage(roomId: String, messageId: String) {
        guard var currentRooms = snapshot.rooms,
              let roomIdx = currentRooms.firstIndex(where: { $0.id == roomId }) else { return }
        var room = currentRooms[roomIdx]
        room.messages.removeAll { $0.id == messageId && $0.isLocalRelayMessage }
        currentRooms[roomIdx] = room
        snapshot.rooms = currentRooms
    }

    private func updateLocalRelayRoomMessage(
        roomId: String,
        messageId: String,
        mutate: (inout SyncedRoomMessage) -> Void
    ) {
        guard var currentRooms = snapshot.rooms,
              let roomIdx = currentRooms.firstIndex(where: { $0.id == roomId }) else { return }
        var room = currentRooms[roomIdx]
        guard let msgIdx = room.messages.firstIndex(where: { $0.id == messageId && $0.isLocalRelayMessage }) else { return }
        mutate(&room.messages[msgIdx])
        currentRooms[roomIdx] = room
        snapshot.rooms = currentRooms
    }

    public func decideApproval(item: PendingApprovalItem, decision: String) async {
        // Optimistically remove card
        if var list = snapshot.approvals[item.accountId] {
            list.removeAll { $0.id == item.approval.id }
            snapshot.approvals[item.accountId] = list
        }
        if let desktop = pairedDesktop, connectionState.isBridgeConnected {
            do {
                try await bridge.decideApproval(
                    desktop: desktop,
                    accountId: item.accountId,
                    platformId: item.platformId,
                    approvalId: item.approval.id,
                    decision: decision
                )
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    // MARK: - Live WebSocket Handling

    private func openLiveSocket(for desktop: PairedDesktopInfo) {
        reconnectTask?.cancel()
        Task {
            await bridge.connectWebSocket(
                desktop: desktop,
                onEvent: { [weak self] env in
                    Task { @MainActor in
                        self?.handleWsEnvelope(env)
                    }
                },
                onDisconnect: { [weak self] _ in
                    Task { @MainActor in
                        guard let self, let current = self.pairedDesktop else { return }
                        self.connectionState = .offline(hostName: current.hostName)
                        self.scheduleReconnect()
                    }
                }
            )
        }
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectAttempt = min(reconnectAttempt + 1, 4)
        let delaySec = min(24, 3 * (1 << max(0, reconnectAttempt - 1)))
        reconnectTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delaySec) * 1_000_000_000)
            guard !Task.isCancelled, pairedDesktop != nil else { return }
            await reconnectDesktop()
        }
    }

    private func handleWsEnvelope(_ env: MobileWsEnvelope) {
        switch env.type {
        case "snapshot":
            if let capabilities = env.capabilities {
                let nextCaps = Set(capabilities)
                if nextCaps != desktopCapabilities {
                    desktopCapabilities = nextCaps
                }
            }
            if let snap = env.snapshot {
                pendingDeltas.removeAll()
                applySnapshot(snap)
            }
        case "message_delta":
            if let botId = env.botId, let msgId = env.messageId {
                if typingByBotId[botId] != true {
                    typingByBotId[botId] = true
                }
                pendingDeltas[botId] = SyncedMessage(
                    id: msgId,
                    botId: botId,
                    accountId: env.accountId ?? "",
                    role: "bot",
                    text: env.text ?? "",
                    createdAt: Date().timeIntervalSince1970 * 1000,
                    tools: env.tools,
                    media: env.media
                )
                scheduleDeltaFlush()
            }
        case "message":
            if let botId = env.botId, let msg = env.message {
                pendingDeltas.removeValue(forKey: botId)
                if typingByBotId[botId] != false {
                    typingByBotId[botId] = false
                }
                appendOrUpdateMessage(botId: botId, message: msg)
                scheduleCacheSave()
                if !msg.isUser, let botName = snapshot.bots.first(where: { $0.id == botId })?.name {
                    postLocalNotification(title: botName, body: String(msg.text.prefix(120)))
                }
            }
        case "typing":
            if let botId = env.botId, let isTyping = env.isTyping {
                if typingByBotId[botId] != isTyping {
                    typingByBotId[botId] = isTyping
                }
            }
        case "status":
            if let accountId = env.accountId, let status = env.status, var acc = snapshot.accounts[accountId] {
                if acc.status != status || acc.statusDetail != env.detail {
                    acc.status = status
                    acc.statusDetail = env.detail
                    snapshot.accounts[accountId] = acc
                }
            }
        case "approvals":
            if let accountId = env.accountId, let pending = env.pending {
                if snapshot.approvals[accountId] != pending {
                    snapshot.approvals[accountId] = pending
                }
                if let first = pending.first {
                    let botName = snapshot.bots.first { $0.activeAccountId == accountId }?.name ?? "BotLoft"
                    postLocalNotification(title: String.localizedStringWithFormat(String(localized: "%@ Needs Security Approval"), botName), body: first.title)
                }
            }
        default:
            break
        }
    }

    private func scheduleDeltaFlush() {
        guard deltaFlushTask == nil else { return }
        deltaFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 33_000_000) // ~30Hz coalesced commits keep UIKit 120Hz scrolling fluid
            guard let self, !Task.isCancelled else { return }
            self.flushPendingDeltas()
        }
    }

    private func flushPendingDeltas() {
        deltaFlushTask = nil
        guard !pendingDeltas.isEmpty else { return }
        let batch = pendingDeltas
        pendingDeltas.removeAll(keepingCapacity: true)
        for (botId, message) in batch {
            appendOrUpdateMessage(botId: botId, message: message)
        }
    }

    // MARK: - Local Cache & Notifications

    private func applySnapshot(_ incoming: WorkspaceSnapshot) {
        let incomingHasDesktopHark = incoming.bots.contains { $0.platformId == .hark && !$0.isStandaloneWeb }
        let incomingHasDesktopGeminiWeb = incoming.bots.contains { $0.platformId == .geminiWeb && !$0.isStandaloneWeb }
        let localOnlyBots = snapshot.bots.filter { bot in
            if bot.id == Self.localDirectHarkBotId && incomingHasDesktopHark {
                return false
            }
            if bot.id == Self.localDirectGeminiWebBotId && incomingHasDesktopGeminiWeb {
                return false
            }
            return (bot.isStandaloneWeb || bot.id.hasPrefix("bot_ios_")) &&
                !incoming.bots.contains(where: { $0.id == bot.id })
        }
        var merged = incoming
        merged.carryLocalRelayMessages(from: snapshot)
        // Preserve active direct-mode messages when desktop snapshot arrives while user forced direct mode.
        if preferDirectHark {
            for bot in merged.bots where bot.platformId == .hark && !bot.isStandaloneWeb {
                if harkDirectWatchTasks[bot.id] != nil, let localMsgs = snapshot.messages[bot.id] {
                    merged.messages[bot.id] = localMsgs
                }
            }
        }
        if preferDirectGeminiWeb {
            for bot in merged.bots where bot.platformId == .geminiWeb && !bot.isStandaloneWeb {
                if geminiWebDirectTasks[bot.id] != nil, let localMsgs = snapshot.messages[bot.id] {
                    merged.messages[bot.id] = localMsgs
                }
            }
        }
        if !localOnlyBots.isEmpty {
            let fallbackGroupId = merged.groups.first?.id ?? SyncedGroup.standaloneDefault.id
            if merged.groups.isEmpty {
                merged.groups.append(.standaloneDefault)
            }
            for var bot in localOnlyBots {
                if !merged.groups.contains(where: { $0.id == bot.groupId }) {
                    bot.groupId = fallbackGroupId
                }
                merged.bots.append(bot)
                if let acc = snapshot.accounts[bot.activeAccountId] {
                    merged.accounts[bot.activeAccountId] = acc
                }
                if let msgs = snapshot.messages[bot.id] {
                    merged.messages[bot.id] = msgs
                }
            }
        }
        guard merged != snapshot else { return }
        self.snapshot = merged
        scheduleCacheSave()
    }

    private func appendOrUpdateMessage(botId: String, message: SyncedMessage) {
        var list = snapshot.messages[botId] ?? []
        if let idx = list.firstIndex(where: { $0.id == message.id }) {
            guard list[idx] != message else { return }
            list[idx] = message
        } else {
            list.append(message)
        }
        snapshot.messages[botId] = list
    }

    private func markMessageDelivery(botId: String, messageId: String, delivery: String, error: String?) {
        guard var list = snapshot.messages[botId],
              let idx = list.firstIndex(where: { $0.id == messageId }) else { return }
        list[idx].delivery = delivery
        list[idx].error = error
        snapshot.messages[botId] = list
    }

    /// Flushes any pending debounced workspace cache write immediately on a background utility task.
    public func flushCacheToDisk() {
        flushPendingDeltas()
        scheduleCacheSave(immediate: true)
    }

    private func saveCacheToDisk() {
        scheduleCacheSave(immediate: false)
    }

    private func scheduleCacheSave(immediate: Bool = false) {
        cacheSaveTask?.cancel()
        let url = Self.cacheUrl
        let writer = cacheWriter
        if immediate {
            cacheSaveTask = nil
            let payload = snapshot.withoutLocalRelayMessages
            Task.detached(priority: .utility) {
                await writer.write(payload, to: url)
            }
            return
        }
        cacheSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            let payload = self.snapshot.withoutLocalRelayMessages
            self.cacheSaveTask = nil
            Task.detached(priority: .utility) {
                await writer.write(payload, to: url)
            }
        }
    }

    private func loadCacheFromDisk() {
        guard let data = try? Data(contentsOf: Self.cacheUrl),
              let cached = try? JSONDecoder().decode(WorkspaceSnapshot.self, from: data) else { return }
        self.snapshot = cached
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func postLocalNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
