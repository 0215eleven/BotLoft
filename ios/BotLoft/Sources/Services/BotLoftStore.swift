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

    // MARK: - Direct Gemini OAuth State (Google OAuth PKCE · Cloud Code Assist)
    public var geminiOAuthCredentials: GeminiOAuthCredentials?
    public var geminiOAuthAuthExpired = false
    public var geminiOAuthStatusError: String?
    public var geminiOAuthModels: [GeminiOAuthModelOption] = GeminiOAuthModelOption.defaultModels
    public var geminiOAuthModelsLoading = false
    public var selectedGeminiOAuthModelId: String {
        didSet {
            UserDefaults.standard.set(selectedGeminiOAuthModelId, forKey: GeminiOAuthSession.selectedModelIdDefaultsKey)
        }
    }

    // MARK: - Direct ChatGPT Dot State (Mobile Direct Mode)
    public var dotDirectCredentials: DotDirectCredentials?
    public var preferDirectDot: Bool {
        didSet {
            UserDefaults.standard.set(preferDirectDot, forKey: DotDirectAuth.preferDirectDefaultsKey)
        }
    }
    public var dotDirectAuthExpired = false
    public var dotDirectStatusError: String?
    public var dotDirectHistoryLoadingBotId: String?
    public var dotProfiles: [DotDirectProfile] = []
    public var dotProfilesLoading = false
    public var dotModels: [DotDirectModelOption] = []
    public var dotModelsLoading = false
    public var dotQuota: DotQuotaSnapshot?
    public var dotQuotaLoading = false
    public var dotQuotaError: String?
    /// Empty string = Dot Room mode (Calpico); non-empty = Codex App-Server native model id (e.g. `gpt-6-astra`).
    public var selectedDotModelId: String {
        didSet {
            UserDefaults.standard.set(selectedDotModelId, forKey: DotDirectAuth.selectedModelIdDefaultsKey)
        }
    }
    /// Active native threadId per bot when using Codex App-Server model mode.
    public var dotNativeThreadByBotId: [String: String] = [:]

    // MARK: - Direct Meta Muse State (Mobile Direct Mode)
    public var museDirectCredentials: MuseDirectCredentials?
    public var preferDirectMuse: Bool {
        didSet {
            UserDefaults.standard.set(preferDirectMuse, forKey: MuseDirectAuth.preferDirectDefaultsKey)
        }
    }
    public var museDirectAuthExpired = false
    public var museDirectStatusError: String?
    public var museDirectHistoryLoadingBotId: String?
    public var museSessions: [MuseDirectSession] = []
    public var museSessionsLoading = false

    // MARK: - Rooms: Web Session Members (experimental, off by default)
    public static let webRoomMembersDefaultsKey = "botloft.rooms.webMembersExperimental"
    /// When off, on-device rooms use native direct members only; web sessions stay single-chat.
    public var webRoomMembersEnabled: Bool {
        didSet {
            UserDefaults.standard.set(webRoomMembersEnabled, forKey: Self.webRoomMembersDefaultsKey)
        }
    }

    // MARK: - Locally Hidden Bots (Desktop-synced & Native Direct only)
    public static let hiddenBotIdsDefaultsKey = "botloft.hiddenBotIds"
    public private(set) var hiddenBotIds: Set<String> = []

    // MARK: - Roundtable (shared board across native direct agents)
    public let roundtables: RoundtableStore

    // MARK: - Local Bot Renames (display-only, this device)
    public private(set) var customBotNames: [String: String] = BotNameOverrides.load()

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
    private var geminiOAuthTasks: [String: Task<Void, Never>] = [:]
    private var geminiOAuthGeneration: [String: UInt64] = [:]
    private var dotDirectTasks: [String: Task<Void, Never>] = [:]
    private var dotDirectGeneration: [String: UInt64] = [:]
    private var dotDirectActiveDotIdByBotId: [String: String] = [:]
    private var museDirectTasks: [String: Task<Void, Never>] = [:]
    private var museDirectGeneration: [String: UInt64] = [:]
    private var localRoomTasks: [String: Task<Void, Never>] = [:]
    private var localRoomGeneration: [String: UInt64] = [:]
    private var localRoomSessionMap: [String: [String: String]] = [:]
    private var pendingRoomMessagePartials: [String: [String: SyncedRoomMessage]] = [:]
    private var pendingRoomLiveReplies: [String: SyncedRoomMessage] = [:]
    private var roomPartialFlushTask: Task<Void, Never>?
    private var localRoomMemberTasks: [String: Task<LocalRoomMemberReply, Error>] = [:]
    private var localRoomMemberReplyIds: [String: String] = [:]
    private var stoppedRoomMemberKeys: Set<String> = []

    private static var cacheUrl: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BotArk", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("workspace-cache.json")
    }

    public init() {
        self.roundtables = RoundtableStore()
        self.pairedDesktop = KeychainStore.loadPairedDesktop()
        self.harkDirectCredentials = KeychainStore.loadHarkDirectCredentials()
        self.preferDirectHark = UserDefaults.standard.bool(forKey: HarkDirectAuth.preferDirectDefaultsKey)
        self.geminiWebDirectCredentials = KeychainStore.loadGeminiWebDirectCredentials()
        self.preferDirectGeminiWeb = UserDefaults.standard.bool(forKey: GeminiWebDirectAuth.preferDirectDefaultsKey)
        self.selectedGeminiWebModelId = UserDefaults.standard.string(forKey: GeminiWebDirectAuth.selectedModelIdDefaultsKey) ?? ""
        self.geminiOAuthCredentials = KeychainStore.loadGeminiOAuthCredentials()
        let savedOAuthModel = UserDefaults.standard.string(forKey: GeminiOAuthSession.selectedModelIdDefaultsKey) ?? ""
        self.selectedGeminiOAuthModelId = savedOAuthModel.isEmpty ? GeminiOAuthModelOption.defaultModelId : savedOAuthModel
        self.dotDirectCredentials = KeychainStore.loadDotDirectCredentials()
        self.preferDirectDot = UserDefaults.standard.bool(forKey: DotDirectAuth.preferDirectDefaultsKey)
        self.selectedDotModelId = UserDefaults.standard.string(forKey: DotDirectAuth.selectedModelIdDefaultsKey) ?? ""
        self.museDirectCredentials = KeychainStore.loadMuseDirectCredentials()
        self.preferDirectMuse = UserDefaults.standard.bool(forKey: MuseDirectAuth.preferDirectDefaultsKey)
        self.webRoomMembersEnabled = UserDefaults.standard.bool(forKey: Self.webRoomMembersDefaultsKey)
        let savedHidden = UserDefaults.standard.stringArray(forKey: Self.hiddenBotIdsDefaultsKey) ?? []
        self.hiddenBotIds = Set(savedHidden)
        if let rawData = UserDefaults.standard.data(forKey: LocalRoomOrchestrator.sessionMapDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: rawData) {
            self.localRoomSessionMap = decoded
        }
        loadCacheFromDisk()
        retireGeminiOAuth()
        let oauthRefreshHandler: @Sendable (GeminiOAuthCredentials) async -> Void = { [weak self] refreshed in
            await MainActor.run {
                guard let self else { return }
                self.geminiOAuthCredentials = refreshed
                self.geminiOAuthAuthExpired = false
                KeychainStore.saveGeminiOAuthCredentials(refreshed)
            }
        }
        Task {
            await GeminiOAuthClient.shared.setRefreshedCredentialsHandler(oauthRefreshHandler)
        }
        Task { [weak self] in
            await DotDirectClient.shared.setRefreshedCredentialsHandler { [weak self] refreshed in
                await MainActor.run {
                    guard let self else { return }
                    self.dotDirectCredentials = refreshed
                    self.dotDirectAuthExpired = false
                    KeychainStore.saveDotDirectCredentials(refreshed)
                }
            }
        }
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

    /// Name shown in the UI for a bot: the user's local rename, or the bot's own name.
    public func displayName(for bot: SyncedBot) -> String {
        customBotNames[bot.id] ?? bot.name
    }

    /// Locally renames a bot on this device. An empty name restores the default.
    /// Display-only: credentials, sessions and desktop state are untouched.
    public func renameBot(botId: String, to rawName: String) {
        if let name = BotNameOverrides.normalized(rawName) {
            customBotNames[botId] = name
        } else {
            customBotNames.removeValue(forKey: botId)
        }
        BotNameOverrides.save(customBotNames)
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

    public var isDotDirectSignedIn: Bool {
        guard let creds = dotDirectCredentials else { return false }
        return !dotDirectAuthExpired && creds.isUsableOrRefreshable()
    }

    public func isDotDirectActive(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .dot, !bot.isStandaloneWeb else { return false }
        return preferDirectDot || !connectionState.isBridgeConnected
    }

    public var selectedDotModel: DotDirectModelOption? {
        guard !selectedDotModelId.isEmpty else { return nil }
        return dotModels.first { $0.id == selectedDotModelId }
    }

    public var isMuseDirectSignedIn: Bool {
        guard let creds = museDirectCredentials, creds.hasHatchSession else { return false }
        return !museDirectAuthExpired
    }

    public func isMuseDirectActive(for bot: SyncedBot) -> Bool {
        guard bot.platformId == .metaMuse, !bot.isStandaloneWeb else { return false }
        return preferDirectMuse || !connectionState.isBridgeConnected
    }

    public var isGeminiOAuthSignedIn: Bool {
        guard let creds = geminiOAuthCredentials else { return false }
        return !geminiOAuthAuthExpired && creds.isUsableOrRefreshable()
    }

    public func isGeminiOAuthActive(for bot: SyncedBot) -> Bool {
        bot.platformId == .geminiOAuth && !bot.isStandaloneWeb
    }

    public var selectedGeminiOAuthModel: GeminiOAuthModelOption {
        if let matched = geminiOAuthModels.first(where: { $0.id == selectedGeminiOAuthModelId }) {
            return matched
        }
        return geminiOAuthModels.first(where: \.isDefault)
            ?? geminiOAuthModels.first
            ?? GeminiOAuthModelOption.defaultModels[0]
    }

    public func isNativeDirectSignedIn(for platform: PlatformId) -> Bool {
        switch platform {
        case .hark: return isHarkDirectSignedIn
        case .geminiWeb: return isGeminiWebDirectSignedIn
        case .geminiOAuth: return isGeminiOAuthSignedIn
        case .dot: return isDotDirectSignedIn
        case .metaMuse: return isMuseDirectSignedIn
        default: return false
        }
    }

    public func isNativeDirectReady(for bot: SyncedBot) -> Bool {
        !bot.isStandaloneWeb && isNativeDirectSignedIn(for: bot.platformId)
    }

    public var signedInDirectCount: Int {
        var count = 0
        if isGeminiWebDirectSignedIn { count += 1 }
        if isGeminiOAuthSignedIn { count += 1 }
        if isDotDirectSignedIn { count += 1 }
        if isMuseDirectSignedIn { count += 1 }
        if isHarkDirectSignedIn { count += 1 }
        return count
    }

    /// Returns `true` when at least one standalone Web Shell bot exists for `platform`.
    public func hasStandaloneWebBot(for platform: PlatformId) -> Bool {
        snapshot.bots.contains { $0.platformId == platform && $0.isStandaloneWeb && !hiddenBotIds.contains($0.id) }
    }

    /// Returns an existing standalone Web Shell bot for `platform`, or creates one immediately
    /// so tapping any platform opens its native web shell in a single tap.
    @discardableResult
    public func ensureStandaloneWebBot(for platform: PlatformId) -> SyncedBot {
        if let existing = snapshot.bots.first(where: { $0.platformId == platform && $0.isStandaloneWeb }) {
            if hiddenBotIds.contains(existing.id) {
                unhideBot(botId: existing.id)
            }
            return existing
        }
        return addStandaloneWebBot(platformId: platform, name: platform.displayName)
    }

    /// Returns the existing native direct bot for `platform`, creating it if the user is already
    /// signed in on this device. Returns `nil` when the user has not signed in yet.
    public func ensureLocalNativeBot(for platform: PlatformId) -> SyncedBot? {
        guard isNativeDirectSignedIn(for: platform) else { return nil }
        switch platform {
        case .geminiWeb:
            if let creds = geminiWebDirectCredentials { ensureNativeGeminiWebBotIfNeeded(credentials: creds) }
        case .geminiOAuth:
            if let creds = geminiOAuthCredentials { ensureNativeGeminiOAuthBotIfNeeded(credentials: creds) }
        case .dot:
            if let creds = dotDirectCredentials { ensureNativeDotBotIfNeeded(credentials: creds) }
        case .metaMuse:
            if let creds = museDirectCredentials { ensureNativeMuseBotIfNeeded(credentials: creds) }
        case .hark:
            if let creds = harkDirectCredentials { ensureNativeHarkBotIfNeeded(credentials: creds) }
        default:
            return nil
        }
        return snapshot.bots.first { $0.platformId == platform && !$0.isStandaloneWeb }
    }

    public func status(for bot: SyncedBot) -> ConnectionStatus {
        if bot.isStandaloneWeb { return .online }
        if isHarkDirectActive(for: bot) {
            return isHarkDirectSignedIn ? .online : .offline
        }
        if isGeminiWebDirectActive(for: bot) {
            return isGeminiWebDirectSignedIn ? .online : .offline
        }
        if isGeminiOAuthActive(for: bot) {
            return isGeminiOAuthSignedIn ? .online : .offline
        }
        if isDotDirectActive(for: bot) {
            return isDotDirectSignedIn ? .online : .offline
        }
        if isMuseDirectActive(for: bot) {
            return isMuseDirectSignedIn ? .online : .offline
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
        snapshot.bots.contains(where: \.isStandaloneWeb) || isHarkDirectSignedIn || isGeminiWebDirectSignedIn || isGeminiOAuthSignedIn || isDotDirectSignedIn || isMuseDirectSignedIn
    }

    public func canSend(to bot: SyncedBot) -> Bool {
        if bot.isStandaloneWeb { return true }
        if isHarkDirectActive(for: bot) { return isHarkDirectSignedIn }
        if isGeminiWebDirectActive(for: bot) { return isGeminiWebDirectSignedIn }
        if isGeminiOAuthActive(for: bot) { return isGeminiOAuthSignedIn }
        if isDotDirectActive(for: bot) { return isDotDirectSignedIn }
        if isMuseDirectActive(for: bot) { return isMuseDirectSignedIn }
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
        if isGeminiOAuthActive(for: bot) {
            if isGeminiOAuthSignedIn {
                return String(localized: "GeminiOAuth.TransportSummary", defaultValue: "Direct from this iPhone · Gemini OAuth")
            }
            if geminiOAuthAuthExpired {
                return String(localized: "GeminiOAuth.Error.SessionExpired", defaultValue: "Google OAuth authorization expired. Please sign in again.")
            }
            return String(localized: "GeminiOAuth.NotSignedIn", defaultValue: "Authorize Google on this iPhone to chat directly via Cloud Code Assist without cookies or a computer.")
        }
        if isDotDirectActive(for: bot) {
            if isDotDirectSignedIn {
                return String(localized: "Dot.Direct.TransportSummary", defaultValue: "Direct from this iPhone · ChatGPT Dot")
            }
            if dotDirectAuthExpired {
                return String(localized: "Dot.Direct.SessionExpired", defaultValue: "Your ChatGPT Dot sign-in expired. Please sign in again.")
            }
            return String(localized: "Dot.Direct.NotSignedIn", defaultValue: "Sign in to ChatGPT Dot to chat directly from this iPhone.")
        }
        if isMuseDirectActive(for: bot) {
            if isMuseDirectSignedIn {
                return String(localized: "Muse.Direct.TransportSummary", defaultValue: "Direct from this iPhone · Meta Muse")
            }
            if museDirectAuthExpired {
                return String(localized: "Muse.Direct.SessionExpired", defaultValue: "Your Meta Muse sign-in expired. Please sign in again.")
            }
            return String(localized: "Muse.Direct.NotSignedIn", defaultValue: "Sign in to Meta Muse to chat directly from this iPhone.")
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
        let standaloneWebBotIds = snapshot.bots.filter(\.isStandaloneWeb).map(\.id)
        unpairDesktop()
        signOutHarkDirect()
        signOutGeminiWebDirect()
        signOutGeminiOAuth()
        signOutDotDirect()
        signOutMuseDirect()
        for (_, task) in localRoomTasks { task.cancel() }
        localRoomTasks.removeAll()
        localRoomGeneration.removeAll()
        localRoomSessionMap.removeAll()
        UserDefaults.standard.removeObject(forKey: LocalRoomOrchestrator.sessionMapDefaultsKey)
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
        customBotNames = [:]
        BotNameOverrides.save([:])
        dotNativeThreadByBotId = [:]
        roundtables.wipeAll()
        let url = Self.cacheUrl
        let unreadableUrl = Self.unreadableCacheUrl
        let writer = cacheWriter
        Task.detached(priority: .utility) {
            await writer.remove(at: url)
            await writer.remove(at: unreadableUrl)
        }
        Task {
            await WebBotSessionPool.shared.purgeAllWebData(botIds: standaloneWebBotIds)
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
            case .geminiOAuth: !isGeminiOAuthSignedIn
            case .dot: !isDotDirectSignedIn
            case .metaMuse: !isMuseDirectSignedIn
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
            case .geminiOAuth:
                acc.handle = geminiOAuthCredentials?.email ?? "accounts.google.com"
                acc.status = isGeminiOAuthSignedIn ? .online : .offline
            case .dot:
                acc.handle = dotDirectCredentials?.email ?? "chatgpt.com/dots"
                acc.status = isDotDirectSignedIn ? .online : .offline
            case .metaMuse:
                acc.handle = museDirectCredentials?.displayName ?? "muse.ai"
                acc.status = isMuseDirectSignedIn ? .online : .offline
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
        case .geminiOAuth: !isGeminiOAuthSignedIn
        case .dot: !isDotDirectSignedIn
        case .metaMuse: !isMuseDirectSignedIn
        default: false
        }
        return (converted, needsLogin)
    }

    /// Converts a native/direct bot back into an isolated Web Session bot.
    /// The bot identity and message history are preserved so switching is reversible.
    @discardableResult
    public func convertNativeDirectToWebSession(botId: String) -> SyncedBot? {
        guard let idx = snapshot.bots.firstIndex(where: { $0.id == botId }) else { return nil }
        let existing = snapshot.bots[idx]
        guard !existing.isStandaloneWeb, existing.platformId.supportsNativeMobileDirect else { return nil }

        let webUrl = existing.platformId.defaultHomeUrl
        snapshot.bots[idx].standaloneUrl = webUrl.hasPrefix("http://") || webUrl.hasPrefix("https://")
            ? webUrl
            : "https://\(webUrl)"
        if var acc = snapshot.accounts[existing.activeAccountId] {
            acc.handle = URL(string: snapshot.bots[idx].standaloneUrl ?? "")?.host ?? webUrl
            acc.status = .online
            snapshot.accounts[existing.activeAccountId] = acc
        }
        unhideBot(botId: botId)
        saveCacheToDisk()
        return snapshot.bots[idx]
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
        if isGeminiOAuthActive(for: bot) {
            await sendDirectGeminiOAuthMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        if isDotDirectActive(for: bot) {
            await sendDirectDotMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
            return
        }
        if isMuseDirectActive(for: bot) {
            await sendDirectMuseMessage(to: bot, text: trimmed, attachments: attachments, optimisticUserMsg: userMsg)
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

    @discardableResult
    private func bumpGeminiOAuthGeneration(for botId: String) -> UInt64 {
        let next = (geminiOAuthGeneration[botId] ?? 0) &+ 1
        geminiOAuthGeneration[botId] = next
        return next
    }

    @discardableResult
    private func bumpDotDirectGeneration(for botId: String) -> UInt64 {
        let next = (dotDirectGeneration[botId] ?? 0) &+ 1
        dotDirectGeneration[botId] = next
        return next
    }

    @discardableResult
    private func bumpMuseDirectGeneration(for botId: String) -> UInt64 {
        let next = (museDirectGeneration[botId] ?? 0) &+ 1
        museDirectGeneration[botId] = next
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
        bumpGeminiOAuthGeneration(for: bot.id)
        if let goTask = geminiOAuthTasks.removeValue(forKey: bot.id) {
            goTask.cancel()
        }
        bumpDotDirectGeneration(for: bot.id)
        if let dotTask = dotDirectTasks.removeValue(forKey: bot.id) {
            dotTask.cancel()
            let botIdToInterrupt = bot.id
            Task { await DotDirectClient.shared.interruptActiveTurn(forKey: botIdToInterrupt) }
        }
        bumpMuseDirectGeneration(for: bot.id)
        if let museTask = museDirectTasks.removeValue(forKey: bot.id) {
            museTask.cancel()
            if let creds = museDirectCredentials,
               let sid = bot.activeSessionId, !sid.isEmpty {
                Task { await MuseDirectClient.shared.cancelChat(credentials: creds, sessionId: sid) }
            }
        }
        pendingDeltas.removeValue(forKey: bot.id)
        typingByBotId[bot.id] = false
        if !isHarkDirectActive(for: bot) && !isGeminiWebDirectActive(for: bot) && !isGeminiOAuthActive(for: bot) && !isDotDirectActive(for: bot) && !isMuseDirectActive(for: bot),
           let desktop = pairedDesktop, connectionState.isBridgeConnected {
            Task { await bridge.stopGeneration(desktop: desktop, botId: bot.id) }
        }
    }

    public func startNewSession(for bot: SyncedBot) {
        if isGeminiWebDirectActive(for: bot) {
            startNewGeminiWebConversation(for: bot)
            return
        }
        if isGeminiOAuthActive(for: bot) {
            startNewGeminiOAuthConversation(for: bot)
            return
        }
        if isDotDirectActive(for: bot) {
            Task { await startNewDotConversation(for: bot) }
            return
        }
        if isMuseDirectActive(for: bot) {
            Task { await startNewMuseSession(for: bot) }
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

    // MARK: - Direct Gemini OAuth (Google OAuth PKCE · Cloud Code Assist)

    public static let localDirectGeminiOAuthBotId = "bot_ios_gemini_oauth_direct"

    public func openOrEnsureNativeGeminiOAuthBot() -> SyncedBot? {
        guard isGeminiOAuthSignedIn, let creds = geminiOAuthCredentials else { return nil }
        ensureNativeGeminiOAuthBotIfNeeded(credentials: creds)
        return snapshot.bots.first { $0.platformId == .geminiOAuth && !$0.isStandaloneWeb }
    }

    public func completeGeminiOAuthLogin(_ credentials: GeminiOAuthCredentials) {
        geminiOAuthCredentials = credentials
        geminiOAuthAuthExpired = false
        geminiOAuthStatusError = nil
        KeychainStore.saveGeminiOAuthCredentials(credentials)
        ensureNativeGeminiOAuthBotIfNeeded(credentials: credentials)
        Task {
            await refreshGeminiOAuthModels(force: true)
        }
    }

    public func signOutGeminiOAuth() {
        for (_, task) in geminiOAuthTasks {
            task.cancel()
        }
        let allBotIds = Set(snapshot.bots.map(\.id)).union(geminiOAuthGeneration.keys)
        for botId in allBotIds {
            bumpGeminiOAuthGeneration(for: botId)
        }
        geminiOAuthTasks.removeAll()
        geminiOAuthCredentials = nil
        geminiOAuthAuthExpired = false
        geminiOAuthStatusError = nil
        geminiOAuthModels = GeminiOAuthModelOption.defaultModels
        KeychainStore.clearGeminiOAuthCredentials()
        Task { await GeminiOAuthClient.shared.clearCaches() }
        for bot in snapshot.bots where bot.platformId == .geminiOAuth && !bot.isStandaloneWeb {
            typingByBotId[bot.id] = false
        }
    }

    /// Google shut down Gemini CLI personal sign-in on 2026-06-18; drop any saved
    /// Gemini OAuth credentials and its sidebar bot so the dead entry never shows.
    private func retireGeminiOAuth() {
        if geminiOAuthCredentials != nil {
            geminiOAuthCredentials = nil
            KeychainStore.clearGeminiOAuthCredentials()
        }
        let before = snapshot.bots.count
        snapshot.bots.removeAll { $0.platformId == .geminiOAuth }
        if snapshot.bots.count != before { saveCacheToDisk() }
    }

    private func ensureNativeGeminiOAuthBotIfNeeded(credentials: GeminiOAuthCredentials) {
        if let existingIdx = snapshot.bots.firstIndex(where: { $0.platformId == .geminiOAuth && !$0.isStandaloneWeb }) {
            let accId = snapshot.bots[existingIdx].activeAccountId
            if var acc = snapshot.accounts[accId] {
                acc.handle = credentials.email ?? acc.handle
                acc.status = .online
                snapshot.accounts[accId] = acc
            }
            if snapshot.bots[existingIdx].activeSessionId == nil || snapshot.bots[existingIdx].activeSessionId?.isEmpty == true {
                snapshot.bots[existingIdx].activeSessionId = "go_\(UUID().uuidString.lowercased())"
            }
            unhideBot(botId: snapshot.bots[existingIdx].id)
            saveCacheToDisk()
            return
        }
        let accountId = "acc_ios_gemini_oauth_direct"
        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }
        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: .geminiOAuth,
            displayName: PlatformId.geminiOAuth.displayName,
            handle: credentials.email ?? "accounts.google.com",
            status: .online
        )
        let bot = SyncedBot(
            id: Self.localDirectGeminiOAuthBotId,
            platformId: .geminiOAuth,
            name: PlatformId.geminiOAuth.displayName,
            groupId: groupId,
            activeAccountId: accountId,
            activeSessionId: "go_\(UUID().uuidString.lowercased())"
        )
        snapshot.bots.insert(bot, at: 0)
        if snapshot.messages[bot.id] == nil {
            snapshot.messages[bot.id] = []
        }
        saveCacheToDisk()
    }

    public func refreshGeminiOAuthModels(force: Bool = false) async {
        guard let credentials = geminiOAuthCredentials, isGeminiOAuthSignedIn else { return }
        if geminiOAuthModelsLoading && !force { return }
        geminiOAuthModelsLoading = true
        defer { geminiOAuthModelsLoading = false }
        let fetched = await GeminiOAuthClient.shared.listModels(credentials: credentials, forceRefresh: force)
        if !fetched.isEmpty {
            geminiOAuthModels = fetched
            if !fetched.contains(where: { $0.id == selectedGeminiOAuthModelId }) {
                selectedGeminiOAuthModelId = fetched.first(where: \.isDefault)?.id ?? fetched[0].id
            }
        }
    }

    public func selectGeminiOAuthModel(id: String) {
        selectedGeminiOAuthModelId = id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? GeminiOAuthModelOption.defaultModelId
            : id
    }

    public func startNewGeminiOAuthConversation(for bot: SyncedBot) {
        guard isGeminiOAuthActive(for: bot) else { return }
        bumpGeminiOAuthGeneration(for: bot.id)
        geminiOAuthTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        geminiOAuthStatusError = nil
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = "go_\(UUID().uuidString.lowercased())"
        }
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
    }

    private func sendDirectGeminiOAuthMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment],
        optimisticUserMsg: SyncedMessage
    ) async {
        appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)

        guard let credentials = geminiOAuthCredentials, isGeminiOAuthSignedIn else {
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: String(localized: "GeminiOAuth.NotSignedIn", defaultValue: "Authorize Google on this iPhone to chat directly via Cloud Code Assist without cookies or a computer.")
            )
            return
        }

        let generation = bumpGeminiOAuthGeneration(for: bot.id)
        geminiOAuthTasks.removeValue(forKey: bot.id)?.cancel()

        // Capture prior multi-turn context (excluding the newly appended user message & empty placeholders).
        let priorMessages = (snapshot.messages[bot.id] ?? []).filter { $0.id != optimisticUserMsg.id }
        let historyTurns: [GeminiOAuthHistoryTurn] = priorMessages.suffix(24).compactMap { msg in
            let clean = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return nil }
            let role = msg.role == "user" ? "user" : "model"
            return GeminiOAuthHistoryTurn(role: role, text: clean)
        }

        var sentUserMsg = optimisticUserMsg
        sentUserMsg.delivery = "accepted"
        appendOrUpdateMessage(botId: bot.id, message: sentUserMsg)

        let replyId = "go_reply_\(UUID().uuidString.prefix(12))"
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
        geminiOAuthStatusError = nil

        let botId = bot.id
        let accountId = bot.activeAccountId
        let modelId = selectedGeminiOAuthModel.id
        let sessionId: String = {
            if let existing = snapshot.bots.first(where: { $0.id == botId })?.activeSessionId, !existing.isEmpty {
                return existing
            }
            let created = "go_\(UUID().uuidString.lowercased())"
            if let idx = snapshot.bots.firstIndex(where: { $0.id == botId }) {
                snapshot.bots[idx].activeSessionId = created
            }
            return created
        }()

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let finalUpdate = try await GeminiOAuthClient.shared.streamChat(
                    credentials: credentials,
                    modelId: modelId,
                    sessionId: sessionId,
                    history: historyTurns,
                    prompt: text,
                    attachments: attachments
                ) { [weak self] partial in
                    await MainActor.run {
                        guard let self, (self.geminiOAuthGeneration[botId] ?? 0) == generation else { return }
                        let msg = SyncedMessage(
                            id: replyId,
                            botId: botId,
                            accountId: accountId,
                            role: "bot",
                            text: partial.text,
                            createdAt: placeholderReply.createdAt,
                            tools: partial.tools.isEmpty ? nil : partial.tools,
                            media: partial.media.isEmpty ? nil : partial.media
                        )
                        self.appendOrUpdateMessage(botId: botId, message: msg)
                    }
                }

                guard (self.geminiOAuthGeneration[botId] ?? 0) == generation else { return }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                let finalMsg = SyncedMessage(
                    id: replyId,
                    botId: botId,
                    accountId: accountId,
                    role: "bot",
                    text: finalUpdate.text,
                    createdAt: placeholderReply.createdAt,
                    tools: finalUpdate.tools.isEmpty ? nil : finalUpdate.tools,
                    media: finalUpdate.media.isEmpty ? nil : finalUpdate.media
                )
                self.appendOrUpdateMessage(botId: botId, message: finalMsg)
                if let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                    self.snapshot.bots[idx].lastActivityAt = Date().timeIntervalSince1970 * 1000
                }
                self.typingByBotId[botId] = false
                self.geminiOAuthTasks.removeValue(forKey: botId)
                self.scheduleCacheSave()
            } catch let err as GeminiOAuthClientError where err.isAuthFailure {
                guard (self.geminiOAuthGeneration[botId] ?? 0) == generation else { return }
                self.geminiOAuthAuthExpired = true
                self.geminiOAuthStatusError = err.localizedDescription
                self.typingByBotId[botId] = false
                self.geminiOAuthTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
            } catch is CancellationError {
                self.typingByBotId[botId] = false
                self.geminiOAuthTasks.removeValue(forKey: botId)
            } catch let err as GeminiOAuthClientError {
                guard (self.geminiOAuthGeneration[botId] ?? 0) == generation else { return }
                self.typingByBotId[botId] = false
                self.geminiOAuthTasks.removeValue(forKey: botId)
                if case .cancelled = err {
                    return
                }
                self.geminiOAuthStatusError = err.localizedDescription
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
            } catch {
                guard (self.geminiOAuthGeneration[botId] ?? 0) == generation else { return }
                self.geminiOAuthStatusError = error.localizedDescription
                self.typingByBotId[botId] = false
                self.geminiOAuthTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: error.localizedDescription)
            }
        }
        geminiOAuthTasks[botId] = task
    }

    // MARK: - Direct ChatGPT Dot (Mobile Direct Native Chat)

    public static let localDirectDotBotId = "bot_ios_dot_direct"

    public func completeDotDirectLogin(_ credentials: DotDirectCredentials) {
        dotDirectCredentials = credentials
        dotDirectAuthExpired = false
        dotDirectStatusError = nil
        dotQuotaError = nil
        KeychainStore.saveDotDirectCredentials(credentials)
        ensureNativeDotBotIfNeeded(credentials: credentials)
        Task {
            await refreshDotProfiles()
            await refreshDotModels(force: true)
            await refreshDotQuota(force: true)
        }
    }

    public func signOutDotDirect() {
        for (_, task) in dotDirectTasks {
            task.cancel()
        }
        let allBotIds = Set(snapshot.bots.map(\.id)).union(dotDirectGeneration.keys)
        for botId in allBotIds {
            bumpDotDirectGeneration(for: botId)
        }
        dotDirectTasks.removeAll()
        dotDirectActiveDotIdByBotId.removeAll()
        dotNativeThreadByBotId.removeAll()
        dotDirectCredentials = nil
        dotDirectAuthExpired = false
        dotDirectStatusError = nil
        dotProfiles = []
        dotModels = []
        dotQuota = nil
        dotQuotaError = nil
        KeychainStore.clearDotDirectCredentials()
        Task { await DotDirectClient.shared.clearCaches() }
        for bot in snapshot.bots where bot.platformId == .dot && !bot.isStandaloneWeb {
            typingByBotId[bot.id] = false
        }
    }

    private func ensureNativeDotBotIfNeeded(credentials: DotDirectCredentials) {
        if let existingIdx = snapshot.bots.firstIndex(where: { $0.platformId == .dot && !$0.isStandaloneWeb }) {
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
        let accountId = "acc_ios_dot_direct"
        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }
        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: .dot,
            displayName: credentials.displayName ?? "ChatGPT Dot",
            handle: credentials.email ?? "chatgpt.com/dots",
            status: .online
        )
        let bot = SyncedBot(
            id: Self.localDirectDotBotId,
            platformId: .dot,
            name: "ChatGPT Dot",
            groupId: groupId,
            activeAccountId: accountId
        )
        snapshot.bots.insert(bot, at: 0)
        if snapshot.messages[bot.id] == nil {
            snapshot.messages[bot.id] = []
        }
        saveCacheToDisk()
    }

    public func refreshDotModels(force: Bool = false) async {
        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else { return }
        if dotModelsLoading && !force { return }
        dotModelsLoading = true
        defer { dotModelsLoading = false }
        do {
            let fetched = try await DotDirectClient.shared.listModels(credentials: credentials, forceRefresh: force)
            dotModels = fetched
            if !selectedDotModelId.isEmpty && !fetched.isEmpty && !fetched.contains(where: { $0.id == selectedDotModelId }) {
                selectedDotModelId = ""
            }
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            // Keep cached models on transient WS errors.
        }
    }

    public func selectDotModel(id: String) {
        selectedDotModelId = id
    }

    public func refreshDotQuota(force: Bool = false) async {
        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else { return }
        if dotQuotaLoading && !force { return }
        if !force, let existing = dotQuota, (Date().timeIntervalSince1970 - existing.fetchedAt) < 120 {
            return
        }
        dotQuotaLoading = true
        defer { dotQuotaLoading = false }
        do {
            let fetched = try await DotDirectClient.shared.fetchQuota(credentials: credentials)
            dotQuota = fetched
            dotQuotaError = nil
            if let plan = fetched.planType, !plan.isEmpty,
               var current = dotDirectCredentials, current.planType != plan {
                current.planType = plan
                dotDirectCredentials = current
                KeychainStore.saveDotDirectCredentials(current)
            }
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotQuotaError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            dotQuotaError = error.localizedDescription
        }
    }

    public func refreshDotProfiles() async {
        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else { return }
        dotProfilesLoading = true
        defer { dotProfilesLoading = false }
        do {
            let list = try await DotDirectClient.shared.listProfiles(credentials: credentials)
            dotProfiles = list
            dotDirectStatusError = nil
            if let primary = DotDirectProtocol.selectDotProfile(from: list) {
                for idx in snapshot.bots.indices where snapshot.bots[idx].platformId == .dot && !snapshot.bots[idx].isStandaloneWeb {
                    if snapshot.bots[idx].activeSessionId == nil || snapshot.bots[idx].activeSessionId?.isEmpty == true {
                        snapshot.bots[idx].activeSessionId = primary.messagingRoomId
                    }
                    if dotDirectActiveDotIdByBotId[snapshot.bots[idx].id] == nil {
                        dotDirectActiveDotIdByBotId[snapshot.bots[idx].id] = primary.id
                    }
                }
            }
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            dotDirectStatusError = error.localizedDescription
        }
    }

    public func switchDotProfile(for bot: SyncedBot, profile: DotDirectProfile) {
        guard isDotDirectActive(for: bot) else { return }
        bumpDotDirectGeneration(for: bot.id)
        dotDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        dotDirectActiveDotIdByBotId[bot.id] = profile.id
        dotNativeThreadByBotId[bot.id] = profile.activeRootThreadId.isEmpty ? nil : profile.activeRootThreadId
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = profile.messagingRoomId
        }
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
        let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
        Task {
            await refreshDotDirectHistory(for: updatedBot, force: true)
        }
    }

    public func startNewDotConversation(for bot: SyncedBot) async {
        guard isDotDirectActive(for: bot) else { return }
        bumpDotDirectGeneration(for: bot.id)
        dotDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false

        if !selectedDotModelId.isEmpty {
            dotNativeThreadByBotId.removeValue(forKey: bot.id)
            snapshot.messages[bot.id] = []
            scheduleCacheSave()
            return
        }

        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else { return }
        do {
            let created = try await DotDirectClient.shared.createProfile(
                credentials: credentials,
                displayName: "Dot",
                hasExisting: !dotProfiles.isEmpty
            )
            dotProfiles.insert(created, at: 0)
            dotDirectActiveDotIdByBotId[bot.id] = created.id
            if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                snapshot.bots[idx].activeSessionId = created.messagingRoomId
            }
            snapshot.messages[bot.id] = []
            dotDirectStatusError = nil
            scheduleCacheSave()
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotDirectStatusError = err.localizedDescription
        } catch {
            dotDirectStatusError = error.localizedDescription
        }
    }

    public func refreshDotDirectHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isDotDirectActive(for: bot),
              let credentials = dotDirectCredentials,
              isDotDirectSignedIn else { return }
        if !force && dotDirectTasks[bot.id] != nil { return }

        let gen = dotDirectGeneration[bot.id] ?? 0
        dotDirectHistoryLoadingBotId = bot.id
        defer {
            if dotDirectHistoryLoadingBotId == bot.id {
                dotDirectHistoryLoadingBotId = nil
            }
        }

        do {
            if !selectedDotModelId.isEmpty,
               let threadId = dotNativeThreadByBotId[bot.id], !threadId.isEmpty {
                let nativeMsgs = try await DotDirectClient.shared.readNativeThread(
                    credentials: credentials,
                    threadId: threadId,
                    botId: bot.id,
                    accountId: bot.activeAccountId
                )
                guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
                if !nativeMsgs.isEmpty {
                    snapshot.messages[bot.id] = nativeMsgs
                    scheduleCacheSave()
                }
                dotDirectStatusError = nil
                return
            }

            var roomId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId ?? ""
            if roomId.isEmpty {
                let profiles = try await DotDirectClient.shared.listProfiles(credentials: credentials)
                guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
                dotProfiles = profiles
                if let primary = DotDirectProtocol.selectDotProfile(from: profiles) {
                    roomId = primary.messagingRoomId
                    dotDirectActiveDotIdByBotId[bot.id] = primary.id
                    if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                        snapshot.bots[idx].activeSessionId = roomId
                    }
                }
            }
            guard !roomId.isEmpty else { return }

            let roomMessages = try await DotDirectClient.shared.listRoomMessages(
                credentials: credentials,
                roomId: roomId,
                limit: 32
            )
            guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
            var mapped = DotDirectProtocol.toSyncedMessages(
                roomMessages: roomMessages,
                botId: bot.id,
                accountId: bot.activeAccountId
            )
            for idx in mapped.indices {
                if let media = mapped[idx].media, !media.isEmpty {
                    let resolved = await DotDirectClient.shared.resolveMediaParts(
                        credentials: credentials,
                        parts: media
                    )
                    mapped[idx].media = resolved
                }
            }
            guard (dotDirectGeneration[bot.id] ?? 0) == gen else { return }
            if !mapped.isEmpty {
                snapshot.messages[bot.id] = mapped
                if let lastTs = mapped.last?.createdAt,
                   let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                    snapshot.bots[idx].lastActivityAt = max(snapshot.bots[idx].lastActivityAt, lastTs)
                }
                scheduleCacheSave()
            }
            dotDirectStatusError = nil
        } catch let err as DotDirectError where err.isAuthFailure {
            dotDirectAuthExpired = true
            dotDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            dotDirectStatusError = error.localizedDescription
        }
    }

    private func sendDirectDotMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment],
        optimisticUserMsg: SyncedMessage
    ) async {
        guard let credentials = dotDirectCredentials, isDotDirectSignedIn else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: String(localized: "Dot.Direct.NotSignedIn", defaultValue: "Sign in to ChatGPT Dot to chat directly from this iPhone.")
            )
            return
        }

        let generation = bumpDotDirectGeneration(for: bot.id)
        dotDirectTasks.removeValue(forKey: bot.id)?.cancel()

        var sentUserMsg = optimisticUserMsg
        sentUserMsg.delivery = "accepted"
        appendOrUpdateMessage(botId: bot.id, message: sentUserMsg)

        let replyId = "dot_reply_\(UUID().uuidString.prefix(12))"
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
        dotDirectStatusError = nil

        let chosenModelId = selectedDotModelId
        let botId = bot.id
        let accountId = bot.activeAccountId

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                if !chosenModelId.isEmpty {
                    // Codex App-Server WS Native Model streaming mode
                    let existingThread = self.dotNativeThreadByBotId[botId]
                    let finalUpdate = try await DotDirectClient.shared.streamNativeTurn(
                        credentials: credentials,
                        text: text,
                        threadId: existingThread,
                        model: chosenModelId,
                        effort: "medium",
                        turnKey: botId
                    ) { [weak self] partial in
                        await MainActor.run {
                            guard let self, (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                            let msg = SyncedMessage(
                                id: replyId,
                                botId: botId,
                                accountId: accountId,
                                role: "bot",
                                text: partial.text,
                                createdAt: placeholderReply.createdAt,
                                tools: partial.tools.isEmpty ? nil : partial.tools
                            )
                            self.appendOrUpdateMessage(botId: botId, message: msg)
                        }
                    }

                    guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                    self.dotNativeThreadByBotId[botId] = finalUpdate.threadId
                    self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                    let finalMsg = SyncedMessage(
                        id: finalUpdate.messageId.isEmpty ? replyId : finalUpdate.messageId,
                        botId: botId,
                        accountId: accountId,
                        role: "bot",
                        text: finalUpdate.text,
                        createdAt: Date().timeIntervalSince1970 * 1000,
                        tools: finalUpdate.tools.isEmpty ? nil : finalUpdate.tools
                    )
                    if finalMsg.id != replyId {
                        self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                    }
                    self.appendOrUpdateMessage(botId: botId, message: finalMsg)
                    if let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                        self.snapshot.bots[idx].lastActivityAt = Date().timeIntervalSince1970 * 1000
                    }
                    self.typingByBotId[botId] = false
                    self.dotDirectTasks.removeValue(forKey: botId)
                    self.scheduleCacheSave()
                    return
                }

                // Calpico Dot Room mode (Orbit profile + SSE + poll reconcile)
                var targetRoomId = self.snapshot.bots.first(where: { $0.id == botId })?.activeSessionId ?? ""
                var targetDotId = self.dotDirectActiveDotIdByBotId[botId] ?? ""
                if targetRoomId.isEmpty || targetDotId.isEmpty {
                    let profiles = try await DotDirectClient.shared.listProfiles(credentials: credentials)
                    guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                    self.dotProfiles = profiles
                    let chosen: DotDirectProfile
                    if let matched = DotDirectProtocol.selectDotProfile(
                        from: profiles,
                        boundIdentifier: targetRoomId.isEmpty ? nil : targetRoomId
                    ) {
                        chosen = matched
                    } else {
                        chosen = try await DotDirectClient.shared.createProfile(
                            credentials: credentials,
                            displayName: "Dot",
                            hasExisting: false
                        )
                        self.dotProfiles = [chosen]
                    }
                    targetRoomId = chosen.messagingRoomId
                    targetDotId = chosen.id
                    self.dotDirectActiveDotIdByBotId[botId] = chosen.id
                    if let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                        self.snapshot.bots[idx].activeSessionId = chosen.messagingRoomId
                    }
                }

                let finalReplies = try await DotDirectClient.shared.sendAndWatchRoomReply(
                    credentials: credentials,
                    dotId: targetDotId,
                    roomId: targetRoomId,
                    text: text,
                    attachments: attachments,
                    onReply: { [weak self] replies in
                        await MainActor.run {
                            guard let self, (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                            self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                            let mapped = DotDirectProtocol.toSyncedMessages(
                                roomMessages: replies,
                                botId: botId,
                                accountId: accountId
                            )
                            for m in mapped {
                                let cleanId = DotDirectProtocol.cleanMessageId(m.id)
                                self.snapshot.messages[botId]?.removeAll {
                                    $0.id == "dot_u_\(cleanId)" && m.role == "bot"
                                }
                                self.appendOrUpdateMessage(botId: botId, message: m)
                            }
                        }
                    },
                    onActivity: { [weak self] label in
                        await MainActor.run {
                            guard let self, (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                            if let label, !label.isEmpty,
                               let idx = self.snapshot.messages[botId]?.firstIndex(where: { $0.id == replyId }) {
                                self.snapshot.messages[botId]?[idx].tools = [
                                    SyncedToolCall(id: "\(replyId)_thinking", name: "Thinking", status: "running", summary: label)
                                ]
                            }
                        }
                    }
                )

                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                var mappedFinal = DotDirectProtocol.toSyncedMessages(
                    roomMessages: finalReplies,
                    botId: botId,
                    accountId: accountId
                )
                for idx in mappedFinal.indices {
                    if let media = mappedFinal[idx].media, !media.isEmpty {
                        mappedFinal[idx].media = await DotDirectClient.shared.resolveMediaParts(
                            credentials: credentials,
                            parts: media
                        )
                    }
                }
                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                for m in mappedFinal {
                    let cleanId = DotDirectProtocol.cleanMessageId(m.id)
                    self.snapshot.messages[botId]?.removeAll {
                        $0.id == "dot_u_\(cleanId)" && m.role == "bot"
                    }
                    self.appendOrUpdateMessage(botId: botId, message: m)
                }
                if let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                    self.snapshot.bots[idx].lastActivityAt = Date().timeIntervalSince1970 * 1000
                }
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
                self.scheduleCacheSave()
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshDotDirectHistory(for: currentBot, force: true)
                }
            } catch let err as DotDirectError where err.isAuthFailure {
                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                self.dotDirectAuthExpired = true
                self.dotDirectStatusError = err.localizedDescription
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
            } catch is CancellationError {
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
            } catch let err as DotDirectError {
                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
                if case .cancelled = err {
                    return
                }
                self.dotDirectStatusError = err.localizedDescription
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                if case .turnTimedOut = err {
                    self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                    self.scheduleCacheSave()
                    return
                }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshDotDirectHistory(for: currentBot, force: true)
                }
            } catch {
                guard (self.dotDirectGeneration[botId] ?? 0) == generation else { return }
                self.dotDirectStatusError = error.localizedDescription
                self.typingByBotId[botId] = false
                self.dotDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: error.localizedDescription)
            }
        }
        dotDirectTasks[botId] = task
    }

    // MARK: - Direct Meta Muse (Mobile Direct Native Chat)

    public static let localDirectMuseBotId = "bot_ios_muse_direct"

    public func completeMuseDirectLogin(_ credentials: MuseDirectCredentials) {
        museDirectCredentials = credentials
        museDirectAuthExpired = false
        museDirectStatusError = nil
        KeychainStore.saveMuseDirectCredentials(credentials)
        ensureNativeMuseBotIfNeeded(credentials: credentials)
        Task {
            await refreshMuseSessions()
        }
    }

    public func signOutMuseDirect() {
        for (_, task) in museDirectTasks {
            task.cancel()
        }
        let allBotIds = Set(snapshot.bots.map(\.id)).union(museDirectGeneration.keys)
        for botId in allBotIds {
            bumpMuseDirectGeneration(for: botId)
        }
        museDirectTasks.removeAll()
        museDirectCredentials = nil
        museDirectAuthExpired = false
        museDirectStatusError = nil
        museSessions = []
        KeychainStore.clearMuseDirectCredentials()
        Task { await MuseDirectClient.shared.clearCaches() }
        for bot in snapshot.bots where bot.platformId == .metaMuse && !bot.isStandaloneWeb {
            typingByBotId[bot.id] = false
        }
    }

    private func ensureNativeMuseBotIfNeeded(credentials: MuseDirectCredentials) {
        if let existingIdx = snapshot.bots.firstIndex(where: { $0.platformId == .metaMuse && !$0.isStandaloneWeb }) {
            let accId = snapshot.bots[existingIdx].activeAccountId
            if var acc = snapshot.accounts[accId] {
                acc.displayName = credentials.displayName ?? acc.displayName
                acc.handle = "muse.ai"
                acc.status = .online
                snapshot.accounts[accId] = acc
            }
            unhideBot(botId: snapshot.bots[existingIdx].id)
            saveCacheToDisk()
            return
        }
        let accountId = "acc_ios_muse_direct"
        let groupId: String
        if let firstGroup = snapshot.groups.first {
            groupId = firstGroup.id
        } else {
            groupId = SyncedGroup.standaloneDefault.id
            snapshot.groups.append(.standaloneDefault)
        }
        let name = credentials.displayName ?? "Meta Muse"
        snapshot.accounts[accountId] = SyncedAccount(
            id: accountId,
            platformId: .metaMuse,
            displayName: name,
            handle: "muse.ai",
            status: .online
        )
        let bot = SyncedBot(
            id: Self.localDirectMuseBotId,
            platformId: .metaMuse,
            name: name,
            groupId: groupId,
            activeAccountId: accountId
        )
        snapshot.bots.insert(bot, at: 0)
        if snapshot.messages[bot.id] == nil {
            snapshot.messages[bot.id] = []
        }
        saveCacheToDisk()
    }

    public func refreshMuseSessions() async {
        guard let credentials = museDirectCredentials, isMuseDirectSignedIn else { return }
        museSessionsLoading = true
        defer { museSessionsLoading = false }
        do {
            let list = try await MuseDirectClient.shared.listSessions(credentials: credentials)
            museSessions = list
            museDirectStatusError = nil
            if let primary = list.first(where: { !$0.archived }) ?? list.first {
                for idx in snapshot.bots.indices where snapshot.bots[idx].platformId == .metaMuse && !snapshot.bots[idx].isStandaloneWeb {
                    if snapshot.bots[idx].activeSessionId == nil || snapshot.bots[idx].activeSessionId?.isEmpty == true {
                        snapshot.bots[idx].activeSessionId = primary.id
                    }
                }
            }
        } catch let err as MuseDirectError where err.isAuthFailure {
            museDirectAuthExpired = true
            museDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            museDirectStatusError = error.localizedDescription
        }
    }

    public func switchMuseSession(for bot: SyncedBot, sessionId: String) {
        guard isMuseDirectActive(for: bot) else { return }
        bumpMuseDirectGeneration(for: bot.id)
        museDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
            snapshot.bots[idx].activeSessionId = sessionId
        }
        snapshot.messages[bot.id] = []
        scheduleCacheSave()
        let updatedBot = snapshot.bots.first(where: { $0.id == bot.id }) ?? bot
        Task {
            await refreshMuseDirectHistory(for: updatedBot, force: true)
        }
    }

    public func startNewMuseSession(for bot: SyncedBot) async {
        guard isMuseDirectActive(for: bot) else { return }
        bumpMuseDirectGeneration(for: bot.id)
        museDirectTasks.removeValue(forKey: bot.id)?.cancel()
        typingByBotId[bot.id] = false
        guard let credentials = museDirectCredentials, isMuseDirectSignedIn else { return }
        do {
            let newSessionId = try await MuseDirectClient.shared.startSession(credentials: credentials)
            if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                snapshot.bots[idx].activeSessionId = newSessionId.isEmpty ? nil : newSessionId
            }
            snapshot.messages[bot.id] = []
            museDirectStatusError = nil
            scheduleCacheSave()
            await refreshMuseSessions()
        } catch let err as MuseDirectError where err.isAuthFailure {
            museDirectAuthExpired = true
            museDirectStatusError = err.localizedDescription
        } catch {
            museDirectStatusError = error.localizedDescription
        }
    }

    public func refreshMuseDirectHistory(for bot: SyncedBot, force: Bool = false) async {
        guard isMuseDirectActive(for: bot),
              let credentials = museDirectCredentials,
              isMuseDirectSignedIn else { return }
        if !force && museDirectTasks[bot.id] != nil { return }

        let gen = museDirectGeneration[bot.id] ?? 0
        museDirectHistoryLoadingBotId = bot.id
        defer {
            if museDirectHistoryLoadingBotId == bot.id {
                museDirectHistoryLoadingBotId = nil
            }
        }

        do {
            var sessionId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId ?? ""
            if sessionId.isEmpty {
                let sessions = try await MuseDirectClient.shared.listSessions(credentials: credentials)
                guard (museDirectGeneration[bot.id] ?? 0) == gen else { return }
                museSessions = sessions
                if let primary = sessions.first(where: { !$0.archived }) ?? sessions.first {
                    sessionId = primary.id
                    if let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                        snapshot.bots[idx].activeSessionId = sessionId
                    }
                }
            }
            guard !sessionId.isEmpty else { return }

            let mapped = try await MuseDirectClient.shared.fetchHistory(
                credentials: credentials,
                sessionId: sessionId,
                limit: 50,
                botId: bot.id,
                accountId: bot.activeAccountId
            )
            guard (museDirectGeneration[bot.id] ?? 0) == gen else { return }
            if !mapped.isEmpty {
                snapshot.messages[bot.id] = mapped
                if let lastTs = mapped.last?.createdAt,
                   let idx = snapshot.bots.firstIndex(where: { $0.id == bot.id }) {
                    snapshot.bots[idx].lastActivityAt = max(snapshot.bots[idx].lastActivityAt, lastTs)
                }
                scheduleCacheSave()
            }
            museDirectStatusError = nil
        } catch let err as MuseDirectError where err.isAuthFailure {
            museDirectAuthExpired = true
            museDirectStatusError = err.localizedDescription
        } catch is CancellationError {
            return
        } catch {
            museDirectStatusError = error.localizedDescription
        }
    }

    private func sendDirectMuseMessage(
        to bot: SyncedBot,
        text: String,
        attachments: [MobileOutboundAttachment],
        optimisticUserMsg: SyncedMessage
    ) async {
        guard let credentials = museDirectCredentials, isMuseDirectSignedIn else {
            appendOrUpdateMessage(botId: bot.id, message: optimisticUserMsg)
            markMessageDelivery(
                botId: bot.id,
                messageId: optimisticUserMsg.id,
                delivery: "failed",
                error: String(localized: "Muse.Direct.NotSignedIn", defaultValue: "Sign in to Meta Muse to chat directly from this iPhone.")
            )
            return
        }

        let generation = bumpMuseDirectGeneration(for: bot.id)
        museDirectTasks.removeValue(forKey: bot.id)?.cancel()

        let existingBotIds: Set<String> = Set(
            (snapshot.messages[bot.id] ?? [])
                .filter { $0.role == "bot" }
                .map { msg -> String in
                    if msg.id.hasPrefix("muse_native_") {
                        return String(msg.id.dropFirst("muse_native_".count))
                    }
                    return msg.id
                }
        )

        var sentUserMsg = optimisticUserMsg
        sentUserMsg.delivery = "accepted"
        appendOrUpdateMessage(botId: bot.id, message: sentUserMsg)

        let replyId = "muse_reply_\(UUID().uuidString.prefix(12))"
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
        museDirectStatusError = nil

        let activeSessionId = snapshot.bots.first(where: { $0.id == bot.id })?.activeSessionId ?? bot.activeSessionId
        let botId = bot.id
        let accountId = bot.activeAccountId

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let finalUpdate = try await MuseDirectClient.shared.streamChat(
                    credentials: credentials,
                    text: text,
                    sessionId: activeSessionId,
                    attachments: attachments,
                    knownAssistantIds: existingBotIds,
                    onAck: { [weak self] ackedSessionId in
                        await MainActor.run {
                            guard let self, (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                            if !ackedSessionId.isEmpty,
                               let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                                self.snapshot.bots[idx].activeSessionId = ackedSessionId
                            }
                        }
                    },
                    onUpdate: { [weak self] partial in
                        await MainActor.run {
                            guard let self, (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                            let partialMedia = partial.media.map { $0.toSyncedMediaPart() }
                            let msg = SyncedMessage(
                                id: replyId,
                                botId: botId,
                                accountId: accountId,
                                role: "bot",
                                text: partial.text,
                                createdAt: placeholderReply.createdAt,
                                tools: partial.tools.isEmpty ? nil : partial.tools,
                                media: partialMedia.isEmpty ? nil : partialMedia
                            )
                            self.appendOrUpdateMessage(botId: botId, message: msg)
                        }
                    }
                )

                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                let resolvedMedia: [SyncedMediaPart]
                if finalUpdate.media.isEmpty {
                    resolvedMedia = []
                } else {
                    resolvedMedia = await MuseDirectClient.shared.resolveMediaParts(
                        credentials: credentials,
                        parts: finalUpdate.media
                    )
                }
                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }

                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "sent", error: nil)
                let finalMsgId = finalUpdate.messageId.isEmpty ? replyId : "muse_native_\(finalUpdate.messageId)"
                if finalMsgId != replyId {
                    self.snapshot.messages[botId]?.removeAll { $0.id == replyId }
                }
                let finalMsg = SyncedMessage(
                    id: finalMsgId,
                    botId: botId,
                    accountId: accountId,
                    role: "bot",
                    text: finalUpdate.text,
                    createdAt: Date().timeIntervalSince1970 * 1000,
                    tools: finalUpdate.tools.isEmpty ? nil : finalUpdate.tools,
                    media: resolvedMedia.isEmpty ? nil : resolvedMedia
                )
                self.appendOrUpdateMessage(botId: botId, message: finalMsg)
                if !finalUpdate.sessionId.isEmpty,
                   let idx = self.snapshot.bots.firstIndex(where: { $0.id == botId }) {
                    self.snapshot.bots[idx].activeSessionId = finalUpdate.sessionId
                    self.snapshot.bots[idx].lastActivityAt = Date().timeIntervalSince1970 * 1000
                }
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
                self.scheduleCacheSave()
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshMuseDirectHistory(for: currentBot, force: true)
                    await self.refreshMuseSessions()
                }
            } catch let err as MuseDirectError where err.isAuthFailure {
                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                self.museDirectAuthExpired = true
                self.museDirectStatusError = err.localizedDescription
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
            } catch is CancellationError {
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
            } catch let err as MuseDirectError {
                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
                if case .cancelled = err {
                    return
                }
                self.museDirectStatusError = err.localizedDescription
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: err.localizedDescription)
                if let currentBot = self.snapshot.bots.first(where: { $0.id == botId }) {
                    await self.refreshMuseDirectHistory(for: currentBot, force: true)
                }
            } catch {
                guard (self.museDirectGeneration[botId] ?? 0) == generation else { return }
                self.museDirectStatusError = error.localizedDescription
                self.typingByBotId[botId] = false
                self.museDirectTasks.removeValue(forKey: botId)
                self.snapshot.messages[botId]?.removeAll { $0.id == replyId && $0.text.isEmpty }
                self.markMessageDelivery(botId: botId, messageId: optimisticUserMsg.id, delivery: "failed", error: error.localizedDescription)
            }
        }
        museDirectTasks[botId] = task
    }

    public var canSendToRooms: Bool {
        hasStandaloneBots || signedInDirectCount > 0 || connectionState.isBridgeConnected
    }

    public func isLocalRoomMemberReady(botId: String, platform: PlatformId?) -> Bool {
        if snapshot.bots.contains(where: { $0.id == botId && $0.isStandaloneWeb }) {
            return webRoomMembersEnabled && snapshot.bots.contains(where: {
                $0.id == botId && $0.platformId.supportsCollabRooms
            })
        }
        if let platform, isNativeDirectSignedIn(for: platform) {
            return true
        }
        return false
    }

    public func canSendToRoom(_ room: SyncedRoom) -> Bool {
        if room.isLocalRoom {
            return room.members.contains { member in
                isLocalRoomMemberReady(botId: member.botId, platform: member.platform)
            }
        }
        if connectionState.isBridgeConnected {
            return true
        }
        return room.members.contains { member in
            isLocalRoomMemberReady(botId: member.botId, platform: member.platform)
        }
    }

    /// Users can always create on-device rooms with standalone Web Shell or native direct agents.
    public var canCreateRooms: Bool {
        true
    }

    /// Agents eligible for Collaboration Rooms:
    /// 1. Visible standalone Web Shell bots (Hark & pinned first) driven via `WebRoomDOMBridge`,
    ///    only while the experimental `webRoomMembersEnabled` switch is on
    /// 2. Signed-in on-device native direct bots
    /// 3. Connected desktop bots when a desktop bridge is active
    public var eligibleRoomBots: [SyncedBot] {
        var result: [SyncedBot] = []
        var seen = Set<String>()
        let webBots = snapshot.bots
            .filter { $0.isStandaloneWeb && $0.platformId.supportsCollabRooms && !hiddenBotIds.contains($0.id) }
            .sorted { lhs, rhs in
                let lHark = lhs.platformId == .hark ? 2 : (lhs.pinned == true ? 1 : 0)
                let rHark = rhs.platformId == .hark ? 2 : (rhs.pinned == true ? 1 : 0)
                if lHark != rHark { return lHark > rHark }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        for bot in webBots where webRoomMembersEnabled {
            if seen.insert(bot.id).inserted {
                result.append(bot)
            }
        }
        for bot in snapshot.bots where !bot.isStandaloneWeb && isNativeDirectReady(for: bot) {
            if seen.insert(bot.id).inserted {
                result.append(bot)
            }
        }
        if connectionState.isBridgeConnected {
            for bot in snapshot.bots where
                bot.platformId.supportsCollabRooms &&
                !bot.isStandaloneWeb &&
                !bot.id.hasPrefix("bot_ios_") &&
                status(for: bot).isLive {
                if seen.insert(bot.id).inserted {
                    result.append(bot)
                }
            }
        }
        return result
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

        let selectedBots = memberIds.compactMap { id in snapshot.bots.first(where: { $0.id == id }) }
        let allLocalReady = selectedBots.count == memberIds.count && selectedBots.allSatisfy { bot in
            (bot.isStandaloneWeb && bot.platformId.supportsCollabRooms) || isNativeDirectReady(for: bot)
        }
        let useDesktopBridge = !allLocalReady
            && connectionState.isBridgeConnected
            && desktopCapabilities.contains(DesktopBridgeClient.roomCreateCapability)
            && pairedDesktop != nil

        if !useDesktopBridge {
            guard allLocalReady else {
                throw DesktopBridgeError.serverError(
                    String(
                        localized: "Room.Local.NeedTwoWebOrDirectAgents",
                        defaultValue: "Add at least two AI agents (e.g. Hark, Muse, Gemini, Dot, or Grok) to create a local collaboration room."
                    )
                )
            }
            let members = selectedBots.map { bot in
                SyncedRoomMember(
                    botId: bot.id,
                    name: BotDisplayName.dedupe(bot.name),
                    platformId: bot.platformId.rawValue,
                    role: "member",
                    state: "idle",
                    detail: nil
                )
            }
            let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = trimmedTitle.isEmpty
                ? LocalRoomOrchestrator.defaultRoomTitle(members: members)
                : trimmedTitle
            let roomId = LocalRoomOrchestrator.makeLocalRoomId()
            let now = Date().timeIntervalSince1970 * 1000
            let room = SyncedRoom(
                id: roomId,
                title: resolvedTitle,
                pinned: false,
                mode: mode.rawValue,
                coordinatorId: nil,
                goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
                isFinal: false,
                running: false,
                speaker: nil,
                turn: nil,
                turnLimit: turnLimit,
                error: nil,
                taskCounts: SyncedRoomTaskCounts(),
                members: members,
                tasks: [],
                messages: [],
                liveReply: nil,
                updatedAtMs: now
            )
            var rooms = snapshot.rooms ?? []
            rooms.insert(room, at: 0)
            snapshot.rooms = rooms
            saveCacheToDisk()
            return roomId
        }

        guard let desktop = pairedDesktop else {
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

    public func deleteLocalRoom(roomId: String) {
        stopRoom(roomId: roomId)
        snapshot.rooms?.removeAll { $0.id == roomId }
        localRoomSessionMap.removeValue(forKey: roomId)
        persistLocalRoomSessionMap()
        saveCacheToDisk()
    }

    public static let maxRoomTitleLength = 60

    /// Renames an on-device room. Empty or unchanged names are ignored.
    public func renameLocalRoom(roomId: String, to rawTitle: String) {
        guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }), room.isLocalRoom else { return }
        let title = String(rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxRoomTitleLength))
        guard !title.isEmpty, title != room.title else { return }
        mutateRoom(roomId: roomId) { $0.title = title }
        saveCacheToDisk()
    }

    /// Agents that can still be added to this on-device room.
    public func addableRoomBots(roomId: String) -> [SyncedBot] {
        guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }),
              room.isLocalRoom,
              room.members.count < CreateRoomRequest.maxMembers else { return [] }
        let memberIds = Set(room.members.map(\.botId))
        return eligibleRoomBots.filter { bot in
            !memberIds.contains(bot.id) && (bot.isStandaloneWeb || isNativeDirectReady(for: bot))
        }
    }

    public func addLocalRoomMember(roomId: String, botId: String) {
        guard let bot = addableRoomBots(roomId: roomId).first(where: { $0.id == botId }) else { return }
        mutateRoom(roomId: roomId) { room in
            room.members.append(
                SyncedRoomMember(
                    botId: bot.id,
                    name: BotDisplayName.dedupe(bot.name),
                    platformId: bot.platformId.rawValue,
                    role: "member",
                    state: "idle",
                    detail: nil
                )
            )
            room.updatedAtMs = Date().timeIntervalSince1970 * 1000
        }
        saveCacheToDisk()
    }

    /// Removes a member from an idle on-device room, keeping at least the minimum member count.
    public func removeLocalRoomMember(roomId: String, botId: String) {
        guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }),
              room.isLocalRoom,
              !room.running,
              room.members.count > CreateRoomRequest.minMembers,
              room.members.contains(where: { $0.botId == botId }) else { return }
        mutateRoom(roomId: roomId) { room in
            room.members.removeAll { $0.botId == botId }
            room.updatedAtMs = Date().timeIntervalSince1970 * 1000
        }
        localRoomSessionMap[roomId]?.removeValue(forKey: botId)
        persistLocalRoomSessionMap()
        saveCacheToDisk()
    }

    /// Asks one member again with the latest user message after its reply failed.
    public func retryRoomMember(roomId: String, botId: String) {
        guard let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }),
              room.isLocalRoom,
              !room.running,
              let member = room.members.first(where: { $0.botId == botId }),
              let lastUserText = room.messages.last(where: { $0.isUser })?.text else { return }
        Task { await sendLocalRoomMessage(roomId: roomId, text: lastUserText, retryMember: member) }
    }

    /// Stops one member's reply without ending the round for the others. The text received
    /// so far is kept. Relies on the member's client honouring task cancellation.
    public func stopRoomMember(roomId: String, botId: String) {
        let key = Self.roomMemberKey(roomId: roomId, botId: botId)
        guard let task = localRoomMemberTasks[key] else { return }
        stoppedRoomMemberKeys.insert(key)
        task.cancel()
        if let replyId = localRoomMemberReplyIds[key] {
            finishStoppedRoomMember(roomId: roomId, botId: botId, replyId: replyId)
        }
    }

    private static func roomMemberKey(roomId: String, botId: String) -> String {
        roomId + "|" + botId
    }

    private func isRoomMemberStopped(roomId: String, botId: String) -> Bool {
        stoppedRoomMemberKeys.contains(Self.roomMemberKey(roomId: roomId, botId: botId))
    }

    /// True once for a member that was stopped individually; its late result must be ignored.
    private func consumeRoomMemberStop(roomId: String, botId: String) -> Bool {
        stoppedRoomMemberKeys.remove(Self.roomMemberKey(roomId: roomId, botId: botId)) != nil
    }

    private func finishStoppedRoomMember(roomId: String, botId: String, replyId: String) {
        flushRoomPartials()
        mutateRoom(roomId: roomId) { room in
            if let live = room.liveReply, live.id == replyId {
                room.liveReply = nil
                if !live.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    var kept = live
                    kept.delivery = "sent"
                    room.messages.append(kept)
                }
            }
            if let idx = room.messages.firstIndex(where: { $0.id == replyId }) {
                if room.messages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    room.messages.remove(at: idx)
                } else {
                    room.messages[idx].delivery = "sent"
                }
            }
            if let memberIdx = room.members.firstIndex(where: { $0.botId == botId }) {
                room.members[memberIdx].state = "idle"
                room.members[memberIdx].detail = nil
            }
        }
        scheduleCacheSave()
    }

    /// Runs one member's turn as its own task so it can be stopped on its own.
    private func runRoomMemberTurn(
        roomId: String,
        botId: String,
        replyId: String,
        _ operation: @escaping @Sendable () async throws -> LocalRoomMemberReply
    ) async throws -> LocalRoomMemberReply {
        let key = Self.roomMemberKey(roomId: roomId, botId: botId)
        stoppedRoomMemberKeys.remove(key)
        let task = Task { try await operation() }
        localRoomMemberTasks[key] = task
        localRoomMemberReplyIds[key] = replyId
        defer {
            localRoomMemberTasks.removeValue(forKey: key)
            localRoomMemberReplyIds.removeValue(forKey: key)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func clearLocalRoomMessages(roomId: String) {
        stopRoom(roomId: roomId)
        mutateRoom(roomId: roomId) { room in
            room.messages = []
            room.liveReply = nil
            room.error = nil
            room.turn = nil
            room.updatedAtMs = Date().timeIntervalSince1970 * 1000
        }
        localRoomSessionMap.removeValue(forKey: roomId)
        persistLocalRoomSessionMap()
        saveCacheToDisk()
    }

    public func sendRoomMessage(roomId: String, text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        guard let targetRoom = snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { return }
        let shouldRunLocally = targetRoom.isLocalRoom || !connectionState.isBridgeConnected
        if shouldRunLocally {
            await sendLocalRoomMessage(roomId: roomId, text: trimmed)
            return
        }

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
        bumpLocalRoomGeneration(for: roomId)
        discardPendingRoomPartials(roomId: roomId)
        if let task = localRoomTasks.removeValue(forKey: roomId) {
            task.cancel()
        }
        mutateRoom(roomId: roomId) { room in
            room.running = false
            room.speaker = nil
            room.liveReply = nil
            room.messages.removeAll {
                $0.delivery == "sending" && $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            for idx in room.messages.indices where room.messages[idx].delivery == "sending" {
                room.messages[idx].delivery = "sent"
            }
            for idx in room.members.indices {
                if room.members[idx].state == "working" || room.members[idx].state == "waiting" {
                    room.members[idx].state = "idle"
                    room.members[idx].detail = nil
                }
            }
        }
        scheduleCacheSave()
        if let room = snapshot.collaborationRooms.first(where: { $0.id == roomId }),
           !room.isLocalRoom,
           let desktop = pairedDesktop,
           connectionState.isBridgeConnected {
            Task { await bridge.stopRoom(desktop: desktop, roomId: roomId) }
        }
    }

    @discardableResult
    private func bumpLocalRoomGeneration(for roomId: String) -> UInt64 {
        let next = (localRoomGeneration[roomId] ?? 0) &+ 1
        localRoomGeneration[roomId] = next
        return next
    }

    private func persistLocalRoomSessionMap() {
        if let data = try? JSONEncoder().encode(localRoomSessionMap) {
            UserDefaults.standard.set(data, forKey: LocalRoomOrchestrator.sessionMapDefaultsKey)
        }
    }

    /// Credentials & model preferences snapshot for invoking native direct agents outside single chats.
    public func makeLocalRoomDirectContext() -> LocalRoomDirectContext {
        buildLocalRoomDirectContext()
    }

    private func buildLocalRoomDirectContext() -> LocalRoomDirectContext {
        var singleChatDotRoomIds = Set<String>()
        for bot in snapshot.bots where bot.platformId == .dot && !bot.isStandaloneWeb {
            if let sid = bot.activeSessionId, !sid.isEmpty {
                singleChatDotRoomIds.insert(sid)
            }
        }
        if let primaryRoomId = DotDirectProtocol.selectDotProfile(from: dotProfiles)?.messagingRoomId,
           !primaryRoomId.isEmpty {
            singleChatDotRoomIds.insert(primaryRoomId)
        }
        let singleChatDotThreadIds = Set(dotNativeThreadByBotId.values.filter { !$0.isEmpty })
        return LocalRoomDirectContext(
            geminiCredentials: geminiWebDirectCredentials,
            geminiModel: selectedGeminiWebModel,
            geminiOAuthCredentials: geminiOAuthCredentials,
            geminiOAuthModelId: selectedGeminiOAuthModel.id,
            dotCredentials: dotDirectCredentials,
            // Group use always runs on a native Dot thread, so it never creates an extra Dot
            // profile in the account or writes into the single-chat Dot room.
            dotModelId: selectedDotModelId.isEmpty ? DotDirectProtocol.defaultNativeModel : selectedDotModelId,
            dotProfile: nil,
            excludedDotRoomIds: singleChatDotRoomIds,
            excludedDotThreadIds: singleChatDotThreadIds,
            museCredentials: museDirectCredentials,
            harkCredentials: harkDirectCredentials
        )
    }

    private func mutateRoom(roomId: String, _ mutate: (inout SyncedRoom) -> Void) {
        guard var currentRooms = snapshot.rooms,
              let idx = currentRooms.firstIndex(where: { $0.id == roomId }) else { return }
        var room = currentRooms[idx]
        mutate(&room)
        currentRooms[idx] = room
        snapshot.rooms = currentRooms
    }

    private func setRoomMemberState(roomId: String, botId: String, state: String, detail: String? = nil) {
        mutateRoom(roomId: roomId) { room in
            if let mIdx = room.members.firstIndex(where: { $0.botId == botId }) {
                room.members[mIdx].state = state
                room.members[mIdx].detail = detail
            }
        }
    }

    private func sendLocalRoomMessage(
        roomId: String,
        text: String,
        retryMember: SyncedRoomMember? = nil
    ) async {
        guard let initialRoom = snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { return }
        let generation = bumpLocalRoomGeneration(for: roomId)
        localRoomTasks.removeValue(forKey: roomId)?.cancel()

        let now = Date().timeIntervalSince1970 * 1000
        let userMsg = SyncedRoomMessage(
            id: "ios_room_user_\(UUID().uuidString.lowercased().prefix(12))",
            author: "User",
            text: text,
            createdAt: now,
            delivery: "sent"
        )
        mutateRoom(roomId: roomId) { room in
            if let retryMember {
                room.messages.removeAll { $0.authorBotId == retryMember.botId && $0.delivery == "failed" }
            } else {
                room.messages.append(userMsg)
            }
            room.error = nil
            room.running = true
            room.turn = 0
            room.liveReply = nil
            room.updatedAtMs = now
            for idx in room.members.indices {
                room.members[idx].state = "idle"
                room.members[idx].detail = nil
            }
        }
        scheduleCacheSave()

        let plan: (targets: [SyncedRoomMember], runConcurrently: Bool)
        if let retryMember {
            plan = (targets: [retryMember], runConcurrently: false)
        } else {
            plan = LocalRoomOrchestrator.initialSpeakerPlan(
                text: text,
                mode: initialRoom.mode,
                members: initialRoom.members
            )
        }
        guard !plan.targets.isEmpty else {
            mutateRoom(roomId: roomId) { room in
                room.running = false
            }
            return
        }

        let context = buildLocalRoomDirectContext()
        let webMembersEnabled = webRoomMembersEnabled
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor [weak self] in
                    guard let self, (self.localRoomGeneration[roomId] ?? 0) == generation else { return }
                    self.discardPendingRoomPartials(roomId: roomId)
                    self.mutateRoom(roomId: roomId) { room in
                        room.running = false
                        room.speaker = nil
                        room.liveReply = nil
                        for idx in room.members.indices {
                            if room.members[idx].state == "working" || room.members[idx].state == "waiting" {
                                room.members[idx].state = "idle"
                            }
                        }
                    }
                    self.localRoomTasks.removeValue(forKey: roomId)
                    self.scheduleCacheSave()
                }
            }

            if plan.runConcurrently {
                // Manual / parallel fan-out: invoke all target members simultaneously.
                guard let roomSnap = self.snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { return }
                let baseHistory = roomSnap.messages
                await self.ensureHarkRoomProjects(roomId: roomId, roomTitle: roomSnap.title, members: plan.targets)
                let speakerNames = plan.targets.map(\.name).joined(separator: ", ")
                self.mutateRoom(roomId: roomId) { room in
                    room.speaker = speakerNames
                    room.turn = 1
                    for target in plan.targets {
                        if let mIdx = room.members.firstIndex(where: { $0.botId == target.botId }) {
                            room.members[mIdx].state = "working"
                        }
                    }
                }

                struct ParallelRoomWorkItem: Sendable {
                    let member: SyncedRoomMember
                    let webBot: SyncedBot?
                    let existingSid: String?
                    let prompt: String
                    let replyId: String
                    let startTs: Double
                }
                var workItems: [ParallelRoomWorkItem] = []
                for member in plan.targets {
                    let webBot = self.snapshot.bots.first { $0.id == member.botId && $0.isStandaloneWeb }
                    let existingSid = self.localRoomSessionId(roomId: roomId, member: member)
                    let prompt = LocalRoomOrchestrator.buildMemberPrompt(
                        room: roomSnap,
                        member: member,
                        history: baseHistory,
                        triggerText: text,
                        isFollowUpRelay: false
                    )
                    let replyId = "ios_room_bot_\(UUID().uuidString.lowercased().prefix(12))"
                    let startTs = Date().timeIntervalSince1970 * 1000
                    let placeholder = SyncedRoomMessage(
                        id: replyId,
                        author: member.name,
                        authorBotId: member.botId,
                        text: "",
                        createdAt: startTs,
                        delivery: "sending"
                    )
                    self.upsertRoomMessage(roomId: roomId, message: placeholder)
                    workItems.append(
                        ParallelRoomWorkItem(
                            member: member,
                            webBot: webBot,
                            existingSid: existingSid,
                            prompt: prompt,
                            replyId: replyId,
                            startTs: startTs
                        )
                    )
                }

                await withTaskGroup(of: Void.self) { group in
                    for item in workItems {
                        let member = item.member
                        let webBot = item.webBot
                        let existingSid = item.existingSid
                        let prompt = item.prompt
                        let replyId = item.replyId
                        let startTs = item.startTs

                        group.addTask { [weak self] in
                            guard let self else { return }
                            do {
                                let reply = try await self.runRoomMemberTurn(
                                    roomId: roomId,
                                    botId: member.botId,
                                    replyId: replyId
                                ) {
                                    try await Self.invokeLocalRoomMember(
                                        member: member,
                                        webBot: webBot,
                                        prompt: prompt,
                                        existingSessionId: existingSid,
                                        context: context,
                                        webMembersEnabled: webMembersEnabled
                                    ) { partial in
                                        await MainActor.run {
                                            guard (self.localRoomGeneration[roomId] ?? 0) == generation,
                                                  !self.isRoomMemberStopped(roomId: roomId, botId: member.botId) else { return }
                                            let live = SyncedRoomMessage(
                                                id: replyId,
                                                author: member.name,
                                                authorBotId: member.botId,
                                                text: partial,
                                                createdAt: startTs,
                                                delivery: "sending"
                                            )
                                            self.enqueueRoomPartial(roomId: roomId, message: live)
                                        }
                                    }
                                }
                                await MainActor.run {
                                    guard (self.localRoomGeneration[roomId] ?? 0) == generation else { return }
                                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { return }
                                    if let sid = reply.updatedSessionId, !sid.isEmpty {
                                        var map = self.localRoomSessionMap[roomId] ?? [:]
                                        map[member.botId] = sid
                                        self.localRoomSessionMap[roomId] = map
                                        self.persistLocalRoomSessionMap()
                                    }
                                    let finalMsg = SyncedRoomMessage(
                                        id: replyId,
                                        author: member.name,
                                        authorBotId: member.botId,
                                        text: reply.text,
                                        createdAt: Date().timeIntervalSince1970 * 1000,
                                        media: reply.media.isEmpty ? nil : reply.media,
                                        delivery: "sent"
                                    )
                                    self.upsertRoomMessage(roomId: roomId, message: finalMsg)
                                    self.setRoomMemberState(roomId: roomId, botId: member.botId, state: "done")
                                    self.mutateRoom(roomId: roomId) { $0.updatedAtMs = Date().timeIntervalSince1970 * 1000 }
                                    self.scheduleCacheSave()
                                }
                            } catch is CancellationError {
                                await MainActor.run {
                                    _ = self.consumeRoomMemberStop(roomId: roomId, botId: member.botId)
                                    self.setRoomMemberState(roomId: roomId, botId: member.botId, state: "idle")
                                }
                            } catch {
                                await MainActor.run {
                                    guard (self.localRoomGeneration[roomId] ?? 0) == generation else { return }
                                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { return }
                                    let errMsg = SyncedRoomMessage(
                                        id: replyId,
                                        author: member.name,
                                        authorBotId: member.botId,
                                        text: "",
                                        createdAt: startTs,
                                        delivery: "failed",
                                        error: error.localizedDescription
                                    )
                                    self.upsertRoomMessage(roomId: roomId, message: errMsg)
                                    self.setRoomMemberState(roomId: roomId, botId: member.botId, state: "failed", detail: error.localizedDescription)
                                }
                            }
                        }
                    }
                }
                return
            }

            // Sequential / Auto Collaboration Relay mode: each member sees prior replies and can @mention teammates.
            var queue: [(member: SyncedRoomMember, isRelay: Bool)] = plan.targets.map { ($0, false) }
            for item in queue {
                self.setRoomMemberState(roomId: roomId, botId: item.member.botId, state: "waiting")
            }

            var completedTurns = 0
            let turnLimit = max(1, initialRoom.turnLimit)

            while !queue.isEmpty && completedTurns < turnLimit {
                if Task.isCancelled { break }
                guard (self.localRoomGeneration[roomId] ?? 0) == generation else { break }

                let nextItem = queue.removeFirst()
                let member = nextItem.member
                completedTurns += 1

                guard let currentRoom = self.snapshot.collaborationRooms.first(where: { $0.id == roomId }) else { break }
                let replyId = "ios_room_bot_\(UUID().uuidString.lowercased().prefix(12))"
                let startTs = Date().timeIntervalSince1970 * 1000

                self.mutateRoom(roomId: roomId) { room in
                    room.speaker = member.name
                    room.turn = completedTurns
                    room.liveReply = SyncedRoomMessage(
                        id: replyId,
                        author: member.name,
                        authorBotId: member.botId,
                        text: "",
                        createdAt: startTs
                    )
                    if let mIdx = room.members.firstIndex(where: { $0.botId == member.botId }) {
                        room.members[mIdx].state = "working"
                        room.members[mIdx].detail = nil
                    }
                }

                let webBot = self.snapshot.bots.first { $0.id == member.botId && $0.isStandaloneWeb }
                await self.ensureHarkRoomProjects(roomId: roomId, roomTitle: currentRoom.title, members: [member])
                let existingSid = self.localRoomSessionId(roomId: roomId, member: member)
                let prompt = LocalRoomOrchestrator.buildMemberPrompt(
                    room: currentRoom,
                    member: member,
                    history: currentRoom.messages,
                    triggerText: text,
                    isFollowUpRelay: nextItem.isRelay
                )

                do {
                    let reply = try await self.runRoomMemberTurn(
                        roomId: roomId,
                        botId: member.botId,
                        replyId: replyId
                    ) {
                        try await Self.invokeLocalRoomMember(
                            member: member,
                            webBot: webBot,
                            prompt: prompt,
                            existingSessionId: existingSid,
                            context: context,
                            webMembersEnabled: webMembersEnabled
                        ) { partial in
                            await MainActor.run {
                                guard (self.localRoomGeneration[roomId] ?? 0) == generation,
                                      !self.isRoomMemberStopped(roomId: roomId, botId: member.botId) else { return }
                                self.enqueueRoomPartial(
                                    roomId: roomId,
                                    message: SyncedRoomMessage(
                                        id: replyId,
                                        author: member.name,
                                        authorBotId: member.botId,
                                        text: partial,
                                        createdAt: startTs
                                    ),
                                    asLiveReply: true
                                )
                            }
                        }
                    }

                    guard (self.localRoomGeneration[roomId] ?? 0) == generation else { break }
                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { continue }
                    if let sid = reply.updatedSessionId, !sid.isEmpty {
                        var map = self.localRoomSessionMap[roomId] ?? [:]
                        map[member.botId] = sid
                        self.localRoomSessionMap[roomId] = map
                        self.persistLocalRoomSessionMap()
                    }

                    let relayTargets = currentRoom.mode == "auto"
                        ? LocalRoomOrchestrator.nextRelayTargets(
                            replyText: reply.text,
                            speakerBotId: member.botId,
                            members: currentRoom.members,
                            completedTurns: completedTurns,
                            turnLimit: turnLimit
                        )
                        : []

                    let finalMsg = SyncedRoomMessage(
                        id: replyId,
                        author: member.name,
                        authorBotId: member.botId,
                        text: reply.text,
                        createdAt: Date().timeIntervalSince1970 * 1000,
                        handoffBotIds: relayTargets.isEmpty ? nil : relayTargets.map(\.botId),
                        media: reply.media.isEmpty ? nil : reply.media,
                        delivery: "sent"
                    )
                    self.pendingRoomLiveReplies.removeValue(forKey: roomId)
                    self.mutateRoom(roomId: roomId) { room in
                        room.liveReply = nil
                        room.messages.append(finalMsg)
                        room.updatedAtMs = Date().timeIntervalSince1970 * 1000
                        if let mIdx = room.members.firstIndex(where: { $0.botId == member.botId }) {
                            room.members[mIdx].state = "done"
                        }
                    }
                    self.scheduleCacheSave()

                    for target in relayTargets {
                        if !queue.contains(where: { $0.member.botId == target.botId }) {
                            queue.append((target, true))
                            self.setRoomMemberState(roomId: roomId, botId: target.botId, state: "waiting")
                        }
                    }
                } catch is CancellationError {
                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { continue }
                    break
                } catch {
                    guard (self.localRoomGeneration[roomId] ?? 0) == generation else { break }
                    if self.consumeRoomMemberStop(roomId: roomId, botId: member.botId) { continue }
                    let errMsg = SyncedRoomMessage(
                        id: replyId,
                        author: member.name,
                        authorBotId: member.botId,
                        text: "",
                        createdAt: startTs,
                        delivery: "failed",
                        error: error.localizedDescription
                    )
                    self.pendingRoomLiveReplies.removeValue(forKey: roomId)
                    self.mutateRoom(roomId: roomId) { room in
                        room.liveReply = nil
                        room.messages.append(errMsg)
                        if let mIdx = room.members.firstIndex(where: { $0.botId == member.botId }) {
                            room.members[mIdx].state = "failed"
                            room.members[mIdx].detail = error.localizedDescription
                        }
                    }
                }
            }
        }
        localRoomTasks[roomId] = task
    }

    private nonisolated static func invokeLocalRoomMember(
        member: SyncedRoomMember,
        webBot: SyncedBot?,
        prompt: String,
        existingSessionId: String?,
        context: LocalRoomDirectContext,
        webMembersEnabled: Bool,
        onPartialText: @escaping @Sendable (String) async -> Void
    ) async throws -> LocalRoomMemberReply {
        if let webBot, webBot.isStandaloneWeb {
            guard webMembersEnabled else {
                throw LocalRoomError.webMembersDisabled(member.name)
            }
            return try await WebRoomDOMBridge.shared.sendAndStream(
                bot: webBot,
                prompt: prompt,
                timeoutSeconds: Self.webRoomReplyTimeoutSeconds,
                onPartialText: onPartialText
            )
        }
        return try await LocalRoomOrchestrator.invokeDirectMember(
            member: member,
            prompt: prompt,
            existingSessionId: existingSessionId,
            context: context,
            allowHarkMainConversation: false,
            onPartialText: onPartialText
        )
    }

    /// Web session members can take minutes to finish (Hark especially), so rooms wait 5 minutes.
    private nonisolated static let webRoomReplyTimeoutSeconds: TimeInterval = 300

    /// Session a member last used in this room. Rooms created before group use moved to native
    /// Dot threads may still hold a Dot messaging room id, which is not a valid thread id.
    private func localRoomSessionId(roomId: String, member: SyncedRoomMember) -> String? {
        guard let sessionId = localRoomSessionMap[roomId]?[member.botId], !sessionId.isEmpty else { return nil }
        if member.platform == .dot, dotProfiles.contains(where: { $0.messagingRoomId == sessionId }) {
            return nil
        }
        return sessionId
    }

    /// Gives each native Hark member its own Hark project per room, so room turns never land
    /// in the user's main Hark conversation.
    private func ensureHarkRoomProjects(roomId: String, roomTitle: String, members: [SyncedRoomMember]) async {
        guard let credentials = harkDirectCredentials, isHarkDirectSignedIn else { return }
        for member in members where member.platform == .hark {
            if snapshot.bots.contains(where: { $0.id == member.botId && $0.isStandaloneWeb }) { continue }
            if let existing = localRoomSessionMap[roomId]?[member.botId], !existing.isEmpty { continue }
            let prefix = String(localized: "Room.Hark.ProjectPrefix", defaultValue: "Room")
            let title = prefix + " · " + String(roomTitle.prefix(20))
            guard let projectId = try? await HarkDirectClient.shared.createProject(
                credentials: credentials,
                title: title
            ), !projectId.isEmpty else { continue }
            var map = localRoomSessionMap[roomId] ?? [:]
            map[member.botId] = projectId
            localRoomSessionMap[roomId] = map
            persistLocalRoomSessionMap()
        }
    }

    /// Queues a streamed partial for a room and commits all queued partials together at ~30Hz,
    /// so several members streaming at once cause one snapshot write instead of one per chunk.
    private func enqueueRoomPartial(roomId: String, message: SyncedRoomMessage, asLiveReply: Bool = false) {
        if asLiveReply {
            pendingRoomLiveReplies[roomId] = message
        } else {
            pendingRoomMessagePartials[roomId, default: [:]][message.id] = message
        }
        guard roomPartialFlushTask == nil else { return }
        roomPartialFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 33_000_000)
            guard let self, !Task.isCancelled else { return }
            self.flushRoomPartials()
        }
    }

    private func flushRoomPartials() {
        roomPartialFlushTask = nil
        let messagePartials = pendingRoomMessagePartials
        let liveReplies = pendingRoomLiveReplies
        pendingRoomMessagePartials.removeAll(keepingCapacity: true)
        pendingRoomLiveReplies.removeAll(keepingCapacity: true)
        guard !messagePartials.isEmpty || !liveReplies.isEmpty, var rooms = snapshot.rooms else { return }
        var changed = false
        for roomIdx in rooms.indices {
            let roomId = rooms[roomIdx].id
            if let live = liveReplies[roomId] {
                rooms[roomIdx].liveReply = live
                changed = true
            }
            guard let partials = messagePartials[roomId] else { continue }
            for partial in partials.values {
                if let idx = rooms[roomIdx].messages.firstIndex(where: { $0.id == partial.id }) {
                    rooms[roomIdx].messages[idx] = partial
                } else {
                    rooms[roomIdx].messages.append(partial)
                }
                changed = true
            }
        }
        if changed { snapshot.rooms = rooms }
    }

    private func discardPendingRoomPartials(roomId: String) {
        pendingRoomMessagePartials.removeValue(forKey: roomId)
        pendingRoomLiveReplies.removeValue(forKey: roomId)
    }

    private func upsertRoomMessage(roomId: String, message: SyncedRoomMessage) {
        pendingRoomMessagePartials[roomId]?.removeValue(forKey: message.id)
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
        let incomingHasDesktopDot = incoming.bots.contains { $0.platformId == .dot && !$0.isStandaloneWeb }
        let incomingHasDesktopMuse = incoming.bots.contains { $0.platformId == .metaMuse && !$0.isStandaloneWeb }
        let localOnlyBots = snapshot.bots.filter { bot in
            if bot.id == Self.localDirectHarkBotId && incomingHasDesktopHark {
                return false
            }
            if bot.id == Self.localDirectGeminiWebBotId && incomingHasDesktopGeminiWeb {
                return false
            }
            if bot.id == Self.localDirectDotBotId && incomingHasDesktopDot {
                return false
            }
            if bot.id == Self.localDirectMuseBotId && incomingHasDesktopMuse {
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
        if preferDirectDot {
            for bot in merged.bots where bot.platformId == .dot && !bot.isStandaloneWeb {
                if dotDirectTasks[bot.id] != nil, let localMsgs = snapshot.messages[bot.id] {
                    merged.messages[bot.id] = localMsgs
                }
            }
        }
        if preferDirectMuse {
            for bot in merged.bots where bot.platformId == .metaMuse && !bot.isStandaloneWeb {
                if museDirectTasks[bot.id] != nil, let localMsgs = snapshot.messages[bot.id] {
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
        // Preserve on-device local collaboration rooms (`room_ios_*`) across incoming desktop snapshots.
        let localRooms = snapshot.collaborationRooms.filter(\.isLocalRoom)
        if !localRooms.isEmpty {
            var rooms = merged.rooms ?? []
            for local in localRooms where !rooms.contains(where: { $0.id == local.id }) {
                rooms.append(local)
            }
            merged.rooms = rooms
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

    private static var unreadableCacheUrl: URL {
        cacheUrl.deletingLastPathComponent().appendingPathComponent("workspace-cache.unreadable.json")
    }

    private func loadCacheFromDisk() {
        let url = Self.cacheUrl
        guard let data = try? Data(contentsOf: url) else { return }
        if let cached = try? JSONDecoder().decode(WorkspaceSnapshot.self, from: data) {
            self.snapshot = cached
            return
        }
        // Keep the unreadable cache next to the live file so the next save cannot destroy it.
        let backupUrl = Self.unreadableCacheUrl
        try? FileManager.default.removeItem(at: backupUrl)
        try? FileManager.default.copyItem(at: url, to: backupUrl)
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


/// Persistence for local bot renames (UserDefaults, keyed by bot id).
public enum BotNameOverrides {
    public static let defaultsKey = "botloft.customBotNames"
    public static let maxLength = 40

    public static func load(_ defaults: UserDefaults = .standard) -> [String: String] {
        (defaults.dictionary(forKey: defaultsKey) as? [String: String]) ?? [:]
    }

    public static func save(_ names: [String: String], _ defaults: UserDefaults = .standard) {
        if names.isEmpty {
            defaults.removeObject(forKey: defaultsKey)
        } else {
            defaults.set(names, forKey: defaultsKey)
        }
    }

    /// Trims whitespace and caps the length; returns nil for an empty name (meaning "use default").
    public static func normalized(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxLength))
    }

    /// Display name for contexts without store access (UIKit cells, accessibility labels).
    public static func displayName(for bot: SyncedBot) -> String {
        load()[bot.id] ?? bot.name
    }
}
