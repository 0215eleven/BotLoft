import Foundation

public enum PlatformId: String, Codable, CaseIterable, Identifiable, Sendable {
    case metaMuse = "meta-muse"
    case grok = "grok"
    case dot = "dot"
    case hark = "hark"
    case hermes = "hermes"
    case antigravity = "antigravity"
    case cue = "cue"
    case orca = "orca"
    case geminiWeb = "gemini-web"
    case geminiOAuth = "gemini-oauth"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .metaMuse: return "Meta Muse"
        case .grok: return "Grok Bot"
        case .dot: return "ChatGPT Dot"
        case .hark: return "Hark"
        case .hermes: return "Hermes"
        case .antigravity: return "Antigravity"
        case .cue: return "Cue (Manus)"
        case .orca: return "Orca"
        case .geminiWeb: return "Gemini Web"
        case .geminiOAuth: return String(localized: "GeminiOAuth.DisplayName", defaultValue: "Gemini OAuth")
        }
    }

    public var shortLabel: String {
        switch self {
        case .metaMuse: return "Muse"
        case .grok: return "Grok"
        case .dot: return "Dot"
        case .hark: return "Hark"
        case .hermes: return "Hermes"
        case .antigravity: return "Antigravity"
        case .cue: return "Cue"
        case .orca: return "Orca"
        case .geminiWeb: return "Gemini"
        case .geminiOAuth: return "Gemini"
        }
    }

    public var assetImageName: String {
        switch self {
        case .metaMuse: return "PlatformMuse"
        case .grok: return "PlatformGrok"
        case .dot: return "PlatformDot"
        case .hark: return "PlatformHark"
        case .hermes: return "PlatformHermes"
        case .antigravity: return "PlatformAntigravity"
        case .cue: return "PlatformCue"
        case .orca: return "PlatformOrca"
        case .geminiWeb: return "PlatformGeminiWeb"
        case .geminiOAuth: return "PlatformGeminiWeb"
        }
    }

    public var supportsQuickNewSession: Bool {
        self == .grok || self == .antigravity || self == .geminiWeb || self == .geminiOAuth || self == .dot
    }

    public var supportsCollabRooms: Bool {
        self != .orca
    }

    public var supportsNativeMobileDirect: Bool {
        self == .hark || self == .geminiWeb || self == .geminiOAuth || self == .dot || self == .metaMuse
    }

    public var defaultHomeUrl: String {
        switch self {
        case .antigravity: return "https://antigravity.google.com"
        case .metaMuse: return "https://muse.ai"
        case .grok: return "https://grok.com"
        case .dot: return "https://chatgpt.com/dots"
        case .hark: return "https://app.hark.com"
        case .cue: return "https://cue.im"
        case .orca: return "https://orca.dev/docs/bots"
        case .geminiWeb: return "https://gemini.google.com/app"
        case .geminiOAuth: return "https://gemini.google.com/app"
        case .hermes: return ""
        }
    }

    public var standaloneSubtitle: String {
        switch self {
        case .antigravity: return String(localized: "Google Cloud Agent")
        case .metaMuse: return String(localized: "Meta Personal Agent")
        case .grok: return "xAI Grok"
        case .dot: return "OpenAI Dot"
        case .hark: return String(localized: "Hark Personal Assistant")
        case .cue: return String(localized: "Manus Cue Personal Agent")
        case .hermes: return String(localized: "Legacy Agent")
        case .orca: return "Orca Desktop Agent"
        case .geminiWeb: return String(localized: "GeminiWeb.Direct.Subtitle", defaultValue: "Google Gemini Web")
        case .geminiOAuth: return String(localized: "GeminiOAuth.Subtitle", defaultValue: "Google OAuth Direct")
        }
    }

    public var standaloneTag: String {
        if self == .geminiOAuth {
            return String(localized: "GeminiOAuth.Tag", defaultValue: "OAuth Direct")
        }
        return String(localized: "Platform.Tag.WebShell", defaultValue: "Web Shell")
    }

    /// Gemini OAuth (Gemini CLI personal Google login) was retired by Google on 2026-06-18
    /// (UNSUPPORTED_CLIENT), so it is no longer offered.
    /// Platform picker order: Web-First with Hark prioritized first, followed by personal AI agents.
    public static let pickerOrder: [PlatformId] = [
        .hark, .metaMuse, .geminiWeb, .dot, .grok, .antigravity, .cue
    ]
}

public enum ConnectionStatus: String, Codable, Sendable {
    case online
    case busy
    case attention
    case offline
    case error

    public var isLive: Bool {
        self == .online || self == .busy || self == .attention
    }

    public var label: String {
        switch self {
        case .online: return String(localized: "Online")
        case .busy: return String(localized: "Running")
        case .attention: return String(localized: "Needs Approval")
        case .offline: return String(localized: "Offline")
        case .error: return String(localized: "Error")
        }
    }
}

public struct SyncedGroup: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let collapsed: Bool

    public init(id: String, name: String, collapsed: Bool = false) {
        self.id = id
        self.name = name
        self.collapsed = collapsed
    }

    static let standaloneDefault = SyncedGroup(id: "grp_standalone", name: "Personal Agents")

    func displayName(in bundle: Bundle = .main) -> String {
        // Older snapshots stored the default in the language active at creation.
        // User-named groups, including names received from a desktop, are data.
        guard id == Self.standaloneDefault.id,
              name == Self.standaloneDefault.name || name == "个人智能体" else { return name }
        return bundle.localizedString(forKey: Self.standaloneDefault.name, value: nil, table: nil)
    }
}

public struct SyncedAccount: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let platformId: PlatformId
    public var displayName: String
    public var handle: String
    public var status: ConnectionStatus
    public var statusDetail: String?

    public init(
        id: String,
        platformId: PlatformId,
        displayName: String,
        handle: String,
        status: ConnectionStatus,
        statusDetail: String? = nil
    ) {
        self.id = id
        self.platformId = platformId
        self.displayName = displayName
        self.handle = handle
        self.status = status
        self.statusDetail = statusDetail
    }
}

public struct SyncedBot: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let platformId: PlatformId
    public var name: String
    public var avatar: String?
    public var avatarShape: String?
    public var avatarColor: String?
    public var emoji: String?
    public var groupId: String
    public var pinned: Bool?
    public var activeAccountId: String
    public var activeSessionId: String?
    public var standaloneUrl: String?
    public var lastActivityAt: Double
    /// Hark only: the account's projects as listed by the desktop (nil until it has fetched them,
    /// or when the desktop predates project sync). `activeSessionId` is the selected project.
    public var harkProjects: [SyncedHarkProject]?

    public var isStandaloneWeb: Bool {
        guard let url = standaloneUrl?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !url.isEmpty
    }

    public init(
        id: String,
        platformId: PlatformId,
        name: String,
        avatar: String? = nil,
        avatarShape: String? = nil,
        avatarColor: String? = nil,
        emoji: String? = nil,
        groupId: String,
        pinned: Bool? = nil,
        activeAccountId: String,
        activeSessionId: String? = nil,
        standaloneUrl: String? = nil,
        lastActivityAt: Double = Date().timeIntervalSince1970 * 1000
    ) {
        self.id = id
        self.platformId = platformId
        self.name = name
        self.avatar = avatar
        self.avatarShape = avatarShape
        self.avatarColor = avatarColor
        self.emoji = emoji
        self.groupId = groupId
        self.pinned = pinned
        self.activeAccountId = activeAccountId
        self.activeSessionId = activeSessionId
        self.standaloneUrl = standaloneUrl
        self.lastActivityAt = lastActivityAt
    }
}

public struct SyncedHarkProject: Codable, Identifiable, Equatable, Sendable, Hashable {
    public let id: String
    public var title: String
    public var main: Bool?
    public var archived: Bool?

    public var isMain: Bool { main == true }
    public var isArchived: Bool { archived == true }

    public init(id: String, title: String, main: Bool? = nil, archived: Bool? = nil) {
        self.id = id
        self.title = title
        self.main = main
        self.archived = archived
    }
}

public struct SyncedToolCall: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public var toolType: String?
    public var status: String
    public var summary: String?

    public init(id: String, name: String, toolType: String? = nil, status: String, summary: String? = nil) {
        self.id = id
        self.name = name
        self.toolType = toolType
        self.status = status
        self.summary = summary
    }
}

public struct SyncedMediaPart: Codable, Equatable, Sendable {
    public let kind: String
    public let path: String
    public var name: String?
    public var mimeType: String?

    public init(kind: String, path: String, name: String? = nil, mimeType: String? = nil) {
        self.kind = kind
        self.path = path
        self.name = name
        self.mimeType = mimeType
    }
}

public struct MobileOutboundAttachment: Codable, Equatable, Sendable {
    public let name: String
    public let mimeType: String
    public let dataUrl: String
    public var size: Int?

    public init(name: String, mimeType: String, dataUrl: String, size: Int? = nil) {
        self.name = name
        self.mimeType = mimeType
        self.dataUrl = dataUrl
        self.size = size
    }
}

public struct SyncedMessage: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let botId: String
    public let accountId: String
    public let role: String // "user" | "bot"
    public var text: String
    public var createdAt: Double
    public var delivery: String?
    public var error: String?
    public var tools: [SyncedToolCall]?
    public var media: [SyncedMediaPart]?
    var isLocalRelayMessage = false

    private enum CodingKeys: String, CodingKey {
        case id, botId, accountId, role, text, createdAt, delivery, error, tools, media
    }

    public var isUser: Bool { role == "user" }

    public init(
        id: String,
        botId: String,
        accountId: String,
        role: String,
        text: String,
        createdAt: Double,
        delivery: String? = nil,
        error: String? = nil,
        tools: [SyncedToolCall]? = nil,
        media: [SyncedMediaPart]? = nil
    ) {
        self.id = id
        self.botId = botId
        self.accountId = accountId
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.delivery = delivery
        self.error = error
        self.tools = tools
        self.media = media
    }
}

public struct SyncedApproval: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var status: String
    public var title: String
    public var detail: String?
    public var approvalType: String?
    public var host: String?
    public var decisionOptions: [String]?
    public var reason: String?

    public init(
        id: String,
        status: String = "pending",
        title: String,
        detail: String? = nil,
        approvalType: String? = nil,
        host: String? = nil,
        decisionOptions: [String]? = nil,
        reason: String? = nil
    ) {
        self.id = id
        self.status = status
        self.title = title
        self.detail = detail
        self.approvalType = approvalType
        self.host = host
        self.decisionOptions = decisionOptions
        self.reason = reason
    }
}

public struct SyncedRoomMember: Codable, Identifiable, Equatable, Sendable {
    public let botId: String
    public let name: String
    /// Raw platform wire ID kept as String so unknown platforms never break snapshot decoding.
    public let platformId: String?
    public let role: String
    public var state: String
    public var detail: String?

    public var id: String { botId }
    public var platform: PlatformId? { platformId.flatMap(PlatformId.init(rawValue:)) }
    public var isCoordinator: Bool { role == "coordinator" }

    public init(
        botId: String,
        name: String,
        platformId: String? = nil,
        role: String = "member",
        state: String = "idle",
        detail: String? = nil
    ) {
        self.botId = botId
        self.name = name
        self.platformId = platformId
        self.role = role
        self.state = state
        self.detail = detail
    }
}

public struct SyncedRoomMessage: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let author: String
    public let authorBotId: String?
    public var text: String
    public let createdAt: Double?
    public let notice: Bool?
    public let final: Bool?
    public let handoffBotIds: [String]?
    public let media: [SyncedMediaPart]?
    public var delivery: String?
    public var error: String?
    var isLocalRelayMessage = false

    private enum CodingKeys: String, CodingKey {
        case id, author, authorBotId, text, createdAt, notice, final, handoffBotIds, media, delivery, error
    }

    public var isUser: Bool {
        authorBotId == nil && (author == "User" || author.hasPrefix("Slack "))
    }

    public init(
        id: String,
        author: String,
        authorBotId: String? = nil,
        text: String,
        createdAt: Double? = nil,
        notice: Bool? = nil,
        final: Bool? = nil,
        handoffBotIds: [String]? = nil,
        media: [SyncedMediaPart]? = nil,
        delivery: String? = nil,
        error: String? = nil
    ) {
        self.id = id
        self.author = author
        self.authorBotId = authorBotId
        self.text = text
        self.createdAt = createdAt
        self.notice = notice
        self.final = final
        self.handoffBotIds = handoffBotIds
        self.media = media
        self.delivery = delivery
        self.error = error
    }
}

public struct SyncedRoomTask: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let assigneeBotId: String
    public let assigneeName: String
    public let prompt: String
    public let assignedBy: String
    public let state: String
    public let updatedAt: Double?

    public init(
        id: String,
        assigneeBotId: String,
        assigneeName: String,
        prompt: String,
        assignedBy: String,
        state: String,
        updatedAt: Double? = nil
    ) {
        self.id = id
        self.assigneeBotId = assigneeBotId
        self.assigneeName = assigneeName
        self.prompt = prompt
        self.assignedBy = assignedBy
        self.state = state
        self.updatedAt = updatedAt
    }
}

public struct SyncedRoomTaskCounts: Codable, Equatable, Sendable {
    public let open: Int
    public let working: Int
    public let done: Int
    public let failed: Int
    public let total: Int

    public init(open: Int = 0, working: Int = 0, done: Int = 0, failed: Int = 0, total: Int = 0) {
        self.open = open
        self.working = working
        self.done = done
        self.failed = failed
        self.total = total
    }
}

public struct SyncedRoom: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var pinned: Bool?
    public var mode: String
    public let coordinatorId: String?
    public var goal: String
    public var isFinal: Bool
    public var running: Bool
    public var speaker: String?
    public var turn: Int?
    public var turnLimit: Int
    public var error: String?
    public let taskCounts: SyncedRoomTaskCounts
    public var members: [SyncedRoomMember]
    public let tasks: [SyncedRoomTask]
    public var messages: [SyncedRoomMessage]
    public var liveReply: SyncedRoomMessage?
    public var updatedAtMs: Double

    /// True when this collaboration room is orchestrated locally on this iPhone (no desktop bridge).
    public var isLocalRoom: Bool {
        id.hasPrefix("room_ios_")
    }

    public init(
        id: String,
        title: String,
        pinned: Bool? = nil,
        mode: String = "auto",
        coordinatorId: String? = nil,
        goal: String = "",
        isFinal: Bool = false,
        running: Bool = false,
        speaker: String? = nil,
        turn: Int? = nil,
        turnLimit: Int = 6,
        error: String? = nil,
        taskCounts: SyncedRoomTaskCounts = SyncedRoomTaskCounts(),
        members: [SyncedRoomMember] = [],
        tasks: [SyncedRoomTask] = [],
        messages: [SyncedRoomMessage] = [],
        liveReply: SyncedRoomMessage? = nil,
        updatedAtMs: Double = 0
    ) {
        self.id = id
        self.title = title
        self.pinned = pinned
        self.mode = mode
        self.coordinatorId = coordinatorId
        self.goal = goal
        self.isFinal = isFinal
        self.running = running
        self.speaker = speaker
        self.turn = turn
        self.turnLimit = turnLimit
        self.error = error
        self.taskCounts = taskCounts
        self.members = members
        self.tasks = tasks
        self.messages = messages
        self.liveReply = liveReply
        self.updatedAtMs = updatedAtMs
    }

    public var displayText: String {
        goal.isEmpty ? title : goal
    }
}

public struct WorkspaceSnapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var updatedAtMs: Double
    public var hostName: String
    public var selectedBotId: String?
    public var groups: [SyncedGroup]
    public var bots: [SyncedBot]
    public var accounts: [String: SyncedAccount]
    public var messages: [String: [SyncedMessage]]
    public var approvals: [String: [SyncedApproval]]
    public var rooms: [SyncedRoom]?

    enum CodingKeys: String, CodingKey {
        case version, updatedAtMs, hostName, selectedBotId, groups, bots, accounts, messages, approvals, rooms
    }

    public static let empty = WorkspaceSnapshot(
        version: 1,
        updatedAtMs: 0,
        hostName: "",
        selectedBotId: nil,
        groups: [],
        bots: [],
        accounts: [:],
        messages: [:],
        approvals: [:],
        rooms: []
    )

    public var collaborationRooms: [SyncedRoom] { rooms ?? [] }

    mutating func carryLocalRelayMessages(from current: WorkspaceSnapshot) {
        for bot in bots {
            guard let previous = current.bots.first(where: { $0.id == bot.id }),
                  previous.activeAccountId == bot.activeAccountId,
                  previous.activeSessionId == bot.activeSessionId else { continue }
            let receivedIds = Set(messages[bot.id, default: []].map(\.id))
            let pending = current.messages[bot.id, default: []].filter {
                $0.isLocalRelayMessage && !receivedIds.contains($0.id)
            }
            if !pending.isEmpty { messages[bot.id, default: []].append(contentsOf: pending) }
        }
        guard let currentRooms = current.rooms, var nextRooms = rooms else { return }
        let currentById = Dictionary(uniqueKeysWithValues: currentRooms.map { ($0.id, $0) })
        for idx in nextRooms.indices {
            guard let previous = currentById[nextRooms[idx].id] else { continue }
            let receivedIds = Set(nextRooms[idx].messages.map(\.id))
            let pending = previous.messages.filter { $0.isLocalRelayMessage && !receivedIds.contains($0.id) }
            if !pending.isEmpty { nextRooms[idx].messages.append(contentsOf: pending) }
        }
        rooms = nextRooms
    }

    var withoutLocalRelayMessages: WorkspaceSnapshot {
        var result = self
        result.messages = messages.mapValues { $0.filter { !$0.isLocalRelayMessage } }
        result.rooms = rooms?.map { room in
            var copy = room
            copy.messages = room.messages.filter { !$0.isLocalRelayMessage }
            return copy
        }
        return result
    }
}

extension WorkspaceSnapshot {
    /// Tolerant decoding: an entry this build cannot read (unknown platform, changed field)
    /// is skipped on its own instead of discarding the whole workspace cache.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decode(Int.self, forKey: .version)) ?? 1
        updatedAtMs = (try? container.decode(Double.self, forKey: .updatedAtMs)) ?? 0
        hostName = (try? container.decode(String.self, forKey: .hostName)) ?? ""
        selectedBotId = try? container.decodeIfPresent(String.self, forKey: .selectedBotId)
        groups = (try? container.decode(LossyArray<SyncedGroup>.self, forKey: .groups))?.elements ?? []
        bots = (try? container.decode(LossyArray<SyncedBot>.self, forKey: .bots))?.elements ?? []
        accounts = (try? container.decode(LossyDictionary<SyncedAccount>.self, forKey: .accounts))?.values ?? [:]
        messages = (try? container.decode(LossyDictionary<LossyArray<SyncedMessage>>.self, forKey: .messages))?
            .values.mapValues(\.elements) ?? [:]
        approvals = (try? container.decode(LossyDictionary<LossyArray<SyncedApproval>>.self, forKey: .approvals))?
            .values.mapValues(\.elements) ?? [:]
        rooms = (try? container.decodeIfPresent(LossyArray<SyncedRoom>.self, forKey: .rooms))?.elements
    }
}

struct LossyArray<Element: Decodable>: Decodable {
    let elements: [Element]

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [Element] = []
        while !container.isAtEnd {
            let index = container.currentIndex
            if let element = try? container.decode(Element.self) {
                decoded.append(element)
            } else {
                _ = try? container.decode(SkippedElement.self)
            }
            if container.currentIndex == index { break }
        }
        elements = decoded
    }

    private struct SkippedElement: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

struct LossyDictionary<Value: Decodable>: Decodable {
    let values: [String: Value]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicKey.self)
        var decoded: [String: Value] = [:]
        for key in container.allKeys {
            if let value = try? container.decode(Value.self, forKey: key) {
                decoded[key.stringValue] = value
            }
        }
        values = decoded
    }

    private struct DynamicKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue: Int) {
            return nil
        }
    }
}

public enum RoomReplyMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto
    case manual

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .auto: return String(localized: "Auto Handoff")
        case .manual: return String(localized: "Manual @")
        }
    }
}

public struct CreateRoomRequest: Encodable, Equatable, Sendable {
    public static let minMembers = 2
    public static let maxMembers = 6
    public static let minTurnLimit = 1
    public static let maxTurnLimit = 24
    public static let defaultTurnLimit = 8
    public static let titleMaxChars = 120
    public static let goalMaxChars = 8_000

    public let title: String?
    public let goal: String?
    public let memberIds: [String]
    public let mode: String
    public let turnLimit: Int
    public let clientRequestId: String

    public init(
        title: String? = nil,
        goal: String? = nil,
        memberIds: [String],
        mode: RoomReplyMode = .auto,
        turnLimit: Int = CreateRoomRequest.defaultTurnLimit,
        clientRequestId: String
    ) {
        let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGoal = goal?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmedTitle?.isEmpty == false ? trimmedTitle : nil
        self.goal = trimmedGoal?.isEmpty == false ? trimmedGoal : nil
        self.memberIds = memberIds
        self.mode = mode.rawValue
        self.turnLimit = turnLimit
        self.clientRequestId = clientRequestId
    }
}

public struct RoomCreateRequestTracker: Sendable {
    private struct FormSignature: Hashable, Sendable {
        let title: String
        let goal: String
        let memberIds: [String]
        let mode: RoomReplyMode
        let turnLimit: Int
    }

    private var idsBySignature: [FormSignature: String] = [:]

    public init() {}

    public static func makeClientRequestId() -> String {
        "ios_roomcreate_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
    }

    public mutating func clientRequestId(
        title: String,
        goal: String,
        memberIds: [String],
        mode: RoomReplyMode,
        turnLimit: Int
    ) -> String {
        let signature = FormSignature(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
            memberIds: memberIds,
            mode: mode,
            turnLimit: turnLimit
        )
        if let existing = idsBySignature[signature] {
            return existing
        }
        let nextId = Self.makeClientRequestId()
        idsBySignature[signature] = nextId
        return nextId
    }
}

public struct CreateRoomApiResponse: Decodable, Sendable {
    public let ok: Bool
    public let roomId: String?
    public let room: SyncedRoom?
    public let code: String?
    public let message: String?
}

public struct PairedDesktopInfo: Codable, Equatable, Sendable {
    public var deviceId: String
    public var deviceToken: String
    public var hostName: String
    public var activeHost: String
    public var candidateHosts: [String]
    public var port: Int
    public var fingerprint: String
    public var pairedAtMs: Double
    public var serverCapabilities: [String]?
    public var relayUrl: String?

    public init(
        deviceId: String,
        deviceToken: String,
        hostName: String,
        activeHost: String,
        candidateHosts: [String],
        port: Int,
        fingerprint: String,
        pairedAtMs: Double,
        serverCapabilities: [String]? = nil,
        relayUrl: String? = nil
    ) {
        self.deviceId = deviceId
        self.deviceToken = deviceToken
        self.hostName = hostName
        self.activeHost = activeHost
        self.candidateHosts = candidateHosts
        self.port = port
        self.fingerprint = fingerprint
        self.pairedAtMs = pairedAtMs
        self.serverCapabilities = serverCapabilities
        self.relayUrl = PairingPayload.normalizeRelayUrl(relayUrl)
    }

    public var isRelayActive: Bool {
        let lower = activeHost.lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://")
    }

    public var activeEndpointLabel: String {
        if isRelayActive {
            return URL(string: activeHost)?.host ?? activeHost
        }
        return "\(activeHost):\(port)"
    }
}

public struct PairingPayload: Equatable, Sendable {
    static func supportsScheme(_ scheme: String?) -> Bool {
        guard let scheme = scheme?.lowercased() else { return false }
        return scheme == "botloft" || scheme == "botark"
    }

    /// Normalizes a self-hosted relay base URL.
    /// Requires `https://` for remote hosts; `http://` is permitted only for loopback testing.
    /// Rejects embedded credentials, query strings, and fragments; strips trailing slashes.
    public static func normalizeRelayUrl(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty else {
            return nil
        }
        if components.user != nil || components.password != nil {
            return nil
        }
        if components.query != nil || components.fragment != nil {
            return nil
        }
        let isLoopback = host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
        if scheme != "https" && !(scheme == "http" && isLoopback) {
            return nil
        }
        components.scheme = scheme
        let cleanPath = components.path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        components.path = cleanPath
        guard let result = components.string, !result.isEmpty else { return nil }
        return result.hasSuffix("/") ? String(result.dropLast()) : result
    }

    public let version: Int
    public let hosts: [String]
    public let port: Int
    public let token: String
    public let key: String
    public let name: String
    public let fp: String
    public let relayUrl: String?

    public static func parse(_ raw: String) -> PairingPayload? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              supportsScheme(components.scheme),
              components.host?.lowercased() == "pair" else {
            return nil
        }
        var map: [String: String] = [:]
        for item in components.queryItems ?? [] {
            if let value = item.value {
                map[item.name] = value
            }
        }
        let hosts = (map["hosts"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let relayUrl = normalizeRelayUrl(map["relay"])
        guard (!hosts.isEmpty || relayUrl != nil),
              let token = map["token"], !token.isEmpty,
              let key = map["key"], !key.isEmpty else {
            return nil
        }
        let port: Int
        if let rawPort = map["port"], !rawPort.isEmpty {
            guard let parsedPort = Int(rawPort), parsedPort > 0, parsedPort <= 65535 else {
                return nil
            }
            port = parsedPort
        } else if relayUrl != nil {
            port = 19472
        } else {
            return nil
        }
        let version = Int(map["v"] ?? "1") ?? 1
        let name = (map["name"]?.isEmpty == false ? map["name"]! : "BotLoft Desktop")
        let fp = map["fp"] ?? ""
        return PairingPayload(
            version: version,
            hosts: hosts,
            port: port,
            token: token,
            key: key,
            name: name,
            fp: fp,
            relayUrl: relayUrl
        )
    }
}

public struct PairApiResponse: Codable, Sendable {
    public let ok: Bool
    public let message: String?
    public let deviceId: String?
    public let deviceToken: String?
    public let hostName: String?
    public let fp: String?
    public let snapshot: WorkspaceSnapshot?
    public let capabilities: [String]?
}

public struct OfflineSyncOuterBundle: Codable, Sendable {
    public let format: String
    public let cipher: String
    public let hostName: String?
    public let fingerprint: String?
    public let exportedAtMs: Double?
    public let payload: String
}

public struct OfflineSyncInnerPayload: Codable, Sendable {
    public let version: Int
    public let exportedAtMs: Double
    public let hostName: String
    public let snapshot: WorkspaceSnapshot
}

public struct MobileWsEnvelope: Codable, Sendable {
    public let type: String
    public let snapshot: WorkspaceSnapshot?
    public let botId: String?
    public let accountId: String?
    public let messageId: String?
    public let text: String?
    public let tools: [SyncedToolCall]?
    public let media: [SyncedMediaPart]?
    public let message: SyncedMessage?
    public let isTyping: Bool?
    public let status: ConnectionStatus?
    public let detail: String?
    public let pending: [SyncedApproval]?
    public let capabilities: [String]?
}
