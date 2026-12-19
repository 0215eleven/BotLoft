import Foundation

// MARK: - Incremental SSE Parser

public struct HarkSseFrame: Equatable, Sendable {
    public let event: String
    public let data: String

    public init(event: String, data: String) {
        self.event = event
        self.data = data
    }
}

public enum HarkSseParserError: Error, Equatable, LocalizedError {
    case frameTooLarge

    public var errorDescription: String? {
        switch self {
        case .frameTooLarge:
            return "SSE frame exceeded maximum allowed size"
        }
    }
}

/// Incremental Server-Sent Events parser mirrored from `src/main/sseParser.ts`.
///
/// Handles arbitrary UTF-8 chunk boundaries, CRLF and LF line endings,
/// multi-line `data:` blocks, `event:` headers, and ignores `: comment` keepalives
/// without emitting frames (so heartbeats never reset the SSE idle timeout).
public struct HarkSseParser: Sendable {
    public static let maxFrameLength = 16 * 1024 * 1024

    private var buffer = ""
    private var currentEvent = ""
    private var currentData: [String] = []
    private var frameLength = 0

    public init() {}

    public mutating func feed(_ chunk: String) throws -> [HarkSseFrame] {
        guard !chunk.isEmpty else { return [] }
        var output: [HarkSseFrame] = []
        var start = chunk.startIndex

        while let nl = chunk[start...].firstIndex(of: "\n") {
            let segment = chunk[start..<nl]
            try checkFrameLength(buffer.utf8.count + segment.utf8.count + 1)
            var line = buffer + segment
            buffer = ""
            if line.hasSuffix("\r") {
                line.removeLast()
            }
            if line.isEmpty {
                if let frame = takeFrame() {
                    output.append(frame)
                }
            } else if line.hasPrefix(":") {
                // SSE comment / keepalive: intentionally ignored so it never resets idle timeouts.
            } else if line.hasPrefix("event:") {
                currentEvent = line.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)
                frameLength += line.utf8.count + 1
            } else if line.hasPrefix("data:") {
                let rawValue = line.dropFirst(5)
                let trimmedLeading = rawValue.drop(while: { $0 == " " || $0 == "\t" })
                currentData.append(String(trimmedLeading))
                frameLength += line.utf8.count + 1
            }
            start = chunk.index(after: nl)
        }

        if start < chunk.endIndex {
            let tail = chunk[start...]
            try checkFrameLength(buffer.utf8.count + tail.utf8.count)
            buffer += tail
        }
        return output
    }

    public mutating func flush() throws -> [HarkSseFrame] {
        var output: [HarkSseFrame] = []
        if !buffer.isEmpty {
            output.append(contentsOf: try feed("\n"))
        }
        if let frame = takeFrame() {
            output.append(frame)
        }
        return output
    }

    private func checkFrameLength(_ extra: Int) throws {
        if frameLength + extra > Self.maxFrameLength {
            throw HarkSseParserError.frameTooLarge
        }
    }

    private mutating func takeFrame() -> HarkSseFrame? {
        defer {
            currentEvent = ""
            currentData = []
            frameLength = 0
        }
        guard !currentEvent.isEmpty || !currentData.isEmpty else { return nil }
        return HarkSseFrame(
            event: currentEvent.isEmpty ? "message" : currentEvent,
            data: currentData.joined(separator: "\n")
        )
    }
}

// MARK: - Send Ack Parsing (d5eaa50 server-assigned reply IDs)

public struct HarkSendAck: Equatable, Sendable {
    public let idempotencyKey: String
    public let responseMessageId: String
    public let userMessageId: String?
    public let serverAssignedResponseId: Bool

    public init(
        idempotencyKey: String,
        responseMessageId: String,
        userMessageId: String?,
        serverAssignedResponseId: Bool
    ) {
        self.idempotencyKey = idempotencyKey
        self.responseMessageId = responseMessageId
        self.userMessageId = userMessageId
        self.serverAssignedResponseId = serverAssignedResponseId
    }

    /// Parses the JSON dictionary returned by `POST /api/messages/send?cid=<cid>`.
    /// Server may assign its own `messageId` and `responseMessageId` / `assistantMessageId`
    /// rather than echoing the client's UUID.
    public static func parse(
        responseJSON: Any?,
        clientIdempotencyKey: String,
        clientResponseMessageId: String
    ) -> HarkSendAck {
        let rec = responseJSON as? [String: Any]
        let userMessageId = firstNonEmptyString(rec, keys: ["messageId", "message_id"])
        let serverResponseId = firstNonEmptyString(rec, keys: [
            "responseMessageId",
            "response_message_id",
            "assistantMessageId",
            "assistant_message_id"
        ])
        return HarkSendAck(
            idempotencyKey: clientIdempotencyKey,
            responseMessageId: serverResponseId ?? clientResponseMessageId,
            userMessageId: userMessageId,
            serverAssignedResponseId: serverResponseId != nil
        )
    }
}

// MARK: - Hark Message & Sync Reducer

public struct HarkToolCall: Equatable, Sendable {
    public let dispatchId: String
    public var name: String
    public var status: String
    public var summary: String?

    public init(dispatchId: String, name: String, status: String, summary: String? = nil) {
        self.dispatchId = dispatchId
        self.name = name
        self.status = status
        self.summary = summary
    }
}

public struct HarkChatMessage: Equatable, Sendable {
    public let id: String
    public var role: String
    public var content: String
    public var isStreaming: Bool?
    public var jobStatus: String?
    public var triggeredByMessageId: String?
    public var error: String?
    public var thought: String?
    public var narration: String?
    public var createdAtMs: Double?
    public var toolCalls: [HarkToolCall]

    public init(
        id: String,
        role: String,
        content: String,
        isStreaming: Bool? = nil,
        jobStatus: String? = nil,
        triggeredByMessageId: String? = nil,
        error: String? = nil,
        thought: String? = nil,
        narration: String? = nil,
        createdAtMs: Double? = nil,
        toolCalls: [HarkToolCall] = []
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.isStreaming = isStreaming
        self.jobStatus = jobStatus
        self.triggeredByMessageId = triggeredByMessageId
        self.error = error
        self.thought = thought
        self.narration = narration
        self.createdAtMs = createdAtMs
        self.toolCalls = toolCalls
    }

    public var isAssistantRole: Bool {
        let lower = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "assistant" || lower == "bot" || lower == "hark"
    }

    public var hasPayloadOrActivity: Bool {
        if let jobStatus, !jobStatus.isEmpty { return true }
        if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if isStreaming == true { return true }
        if let thought, !thought.isEmpty { return true }
        if let narration, !narration.isEmpty { return true }
        if !toolCalls.isEmpty { return true }
        if let error, !error.isEmpty { return true }
        return false
    }

    public func toSyncedMessage(botId: String, accountId: String) -> SyncedMessage {
        let mappedRole = role.lowercased() == "user" ? "user" : "bot"
        let mappedTools: [SyncedToolCall]? = toolCalls.isEmpty ? nil : toolCalls.map { tc in
            let normalizedStatus: String
            let lower = tc.status.lowercased()
            if ["running", "pending", "active", "started", "waiting_for_input", "awaiting_input"].contains(lower) {
                normalizedStatus = "running"
            } else if ["failed", "error", "errored", "cancelled", "canceled"].contains(lower) {
                normalizedStatus = "errored"
            } else {
                normalizedStatus = "completed"
            }
            return SyncedToolCall(
                id: tc.dispatchId,
                name: tc.name,
                toolType: "tool",
                status: normalizedStatus,
                summary: tc.summary
            )
        }
        return SyncedMessage(
            id: id,
            botId: botId,
            accountId: accountId,
            role: mappedRole,
            text: content,
            createdAt: createdAtMs ?? (Date().timeIntervalSince1970 * 1000),
            delivery: error != nil ? "failed" : "sent",
            error: error,
            tools: mappedTools
        )
    }
}

public enum HarkReplyOutcome: String, Equatable, Sendable {
    case completed
    case cancelled
    case failed
    case timedOut = "timed-out"
}

/// Real-time conversation state reducer mirrored from `HarkConversationSyncState`
/// in `src/main/hark/harkClient.ts`.
public final class HarkConversationSyncState {
    public private(set) var messages: [String: HarkChatMessage] = [:]
    public private(set) var order: [String] = []
    public private(set) var historyRevision: Int = 0
    public private(set) var activeActivity: String?
    public private(set) var narration: String?

    public init() {}

    /// Applies one JSON frame from `/api/sync/conversation` SSE or `/api/sync/poll`.
    /// Returns `true` only when the frame is a valid `snapshot` or state-changing `patches` frame.
    @discardableResult
    public func applyFrame(_ rawFrame: String) -> Bool {
        guard let data = rawFrame.data(using: .utf8),
              let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = parsed["type"] as? String else {
            return false
        }

        if type == "snapshot" {
            let payload = parsed["data"] as? [String: Any] ?? [:]
            messages.removeAll(keepingCapacity: true)
            order.removeAll(keepingCapacity: true)
            activeActivity = payload["activeActivity"] as? String
            narration = payload["narration"] as? String

            if (parsed["shape"] as? String) == "records",
               let msgMap = payload["messages"] as? [String: [String: Any]] {
                let log = payload["log"] as? [[String: Any]] ?? []
                for entry in log {
                    guard let id = nonEmptyString(entry["id"]) else { continue }
                    if let rawMsg = msgMap[id] {
                        messages[id] = Self.normalizeSyncMessage(id: id, raw: rawMsg)
                        order.append(id)
                    }
                }
                for (id, rawMsg) in msgMap where messages[id] == nil {
                    messages[id] = Self.normalizeSyncMessage(id: id, raw: rawMsg)
                    order.append(id)
                }
            } else {
                for msg in Self.extractMessages(from: payload) {
                    messages[msg.id] = msg
                    order.append(msg.id)
                }
            }
            historyRevision += 1
            return true
        }

        if type == "patches" {
            let patches = parsed["data"] as? [[String: Any]] ?? []
            var changed = false
            var activityChanged = false

            for patch in patches {
                let op = patch["op"] as? String ?? ""
                switch op {
                case "entry_add", "message_add":
                    let entryKind = patch["entry"] as? String ?? "message"
                    guard entryKind == "message" else { continue }
                    guard let id = firstNonEmptyString(patch, keys: ["id", "messageId"]) else { continue }
                    let val = patch["value"] as? [String: Any] ?? [:]
                    messages[id] = Self.normalizeSyncMessage(id: id, raw: val)
                    if !order.contains(id) {
                        order.append(id)
                    }
                    changed = true

                case "message_update":
                    guard let id = firstNonEmptyString(patch, keys: ["id", "messageId"]),
                          var existing = messages[id] else { continue }
                    let fields = patch["fields"] as? [String: Any] ?? [:]
                    let patched = Self.normalizeSyncMessage(id: id, raw: fields)

                    let nextContent: String? = {
                        if let c = fields["content"] as? String, !c.isEmpty { return c }
                        if let t = fields["text"] as? String, !t.isEmpty { return t }
                        if fields["presentation"] != nil, !patched.content.isEmpty { return patched.content }
                        return nil
                    }()

                    if let nextContent, !nextContent.isEmpty || existing.content.isEmpty {
                        existing.content = nextContent
                    }
                    let terminalJob = Self.jobOutcome(for: fields["jobStatus"] as? String)
                    if let isStreaming = fields["isStreaming"] as? Bool {
                        existing.isStreaming = isStreaming
                    } else if terminalJob != nil {
                        existing.isStreaming = false
                    }
                    if let jobStatus = fields["jobStatus"] as? String {
                        existing.jobStatus = jobStatus
                    }
                    if let triggered = patched.triggeredByMessageId {
                        existing.triggeredByMessageId = triggered
                    }
                    if let err = fields["error"] as? String {
                        existing.error = err
                        if existing.content.isEmpty && !err.isEmpty {
                            existing.content = "⚠️ \(err)"
                        }
                    }
                    if let thought = fields["thought"] as? String {
                        existing.thought = thought
                    }
                    if let narration = fields["narration"] as? String {
                        existing.narration = narration
                    }
                    messages[id] = existing
                    changed = true

                case "tool_add":
                    guard let id = firstNonEmptyString(patch, keys: ["id", "messageId"]),
                          var existing = messages[id],
                          let val = patch["value"] as? [String: Any] else { continue }
                    let dispatchId = firstNonEmptyString(val, keys: ["dispatchId", "dispatch_id"]) ?? "tc_\(existing.toolCalls.count)"
                    let name = firstNonEmptyString(val, keys: ["toolName", "tool_name", "type"]) ?? "tool"
                    let status = nonEmptyString(val["status"]) ?? "running"
                    let input = val["input"] as? [String: Any] ?? [:]
                    let summary = firstNonEmptyString(input, keys: ["command", "url", "query", "path"])
                    if !existing.toolCalls.contains(where: { $0.dispatchId == dispatchId }) {
                        existing.toolCalls.append(HarkToolCall(dispatchId: dispatchId, name: name, status: status, summary: summary))
                        messages[id] = existing
                        changed = true
                    }

                case "tool_update":
                    guard let id = firstNonEmptyString(patch, keys: ["id", "messageId"]),
                          let dispatchId = nonEmptyString(patch["dispatchId"]),
                          var existing = messages[id] else { continue }
                    let fields = patch["fields"] as? [String: Any] ?? [:]
                    if let idx = existing.toolCalls.firstIndex(where: { $0.dispatchId == dispatchId }) {
                        if let status = nonEmptyString(fields["status"]) {
                            existing.toolCalls[idx].status = status
                        }
                        messages[id] = existing
                        changed = true
                    }

                case "narration_update":
                    narration = patch["value"] as? String
                    activityChanged = true

                case "active_activity_set":
                    if let str = patch["value"] as? String {
                        activeActivity = str
                    } else if let obj = patch["value"] as? [String: Any] {
                        activeActivity = firstNonEmptyString(obj, keys: ["label", "type"])
                    } else {
                        activeActivity = nil
                    }
                    activityChanged = true

                default:
                    break
                }
            }

            if changed { historyRevision += 1 }
            return changed || activityChanged
        }

        return false
    }

    public func orderedMessages() -> [HarkChatMessage] {
        order.compactMap { messages[$0] }
    }

    public static func jobOutcome(for status: String?) -> HarkReplyOutcome? {
        guard let lower = status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !lower.isEmpty else { return nil }
        switch lower {
        case "completed", "complete", "succeeded", "done", "finished":
            return .completed
        case "cancelled", "canceled", "interrupted":
            return .cancelled
        case "failed", "error", "errored", "cost_capped":
            return .failed
        default:
            return nil
        }
    }

    public static func replyOutcome(for msg: HarkChatMessage) -> HarkReplyOutcome? {
        if let jobStatus = msg.jobStatus, !jobStatus.isEmpty {
            return jobOutcome(for: jobStatus)
        }
        if msg.isStreaming == true {
            return nil
        }
        if let err = msg.error, !err.isEmpty {
            return .failed
        }
        let hasText = !msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let allToolsSettled = !msg.toolCalls.isEmpty && msg.toolCalls.allSatisfy { tc in
            let lower = tc.status.lowercased()
            return !["running", "pending", "active", "started", "waiting_for_input", "awaiting_input"].contains(lower)
        }
        if hasText || allToolsSettled {
            return .completed
        }
        return nil
    }

    public static func extractMessages(from payload: [String: Any]) -> [HarkChatMessage] {
        let rawList: [[String: Any]]
        if let arr = payload["messages"] as? [[String: Any]] {
            rawList = arr
        } else if let arr = payload["items"] as? [[String: Any]] {
            rawList = arr
        } else if let conv = payload["conversation"] as? [String: Any],
                  let arr = conv["messages"] as? [[String: Any]] {
            rawList = arr
        } else {
            rawList = []
        }

        return rawList.enumerated().map { index, raw in
            let id = firstNonEmptyString(raw, keys: ["id", "messageId", "message_id"]) ?? "\(index)"
            return normalizeSyncMessage(id: id, raw: raw)
        }
    }

    public static func normalizeSyncMessage(id: String, raw: [String: Any]) -> HarkChatMessage {
        let rawContent = firstNonEmptyString(raw, keys: ["content", "text", "message"]) ?? ""
        let presText = formatPresentationText(raw["presentation"])
        let content = rawContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (presText ?? rawContent)
            : rawContent

        let toolCallsRaw = raw["toolCalls"] as? [[String: Any]] ?? []
        let toolCalls: [HarkToolCall] = toolCallsRaw.enumerated().map { idx, tc in
            let dispatchId = firstNonEmptyString(tc, keys: ["dispatchId", "dispatch_id"]) ?? "tc_\(idx)"
            let name = firstNonEmptyString(tc, keys: ["toolName", "tool_name", "type"]) ?? "tool"
            let status = nonEmptyString(tc["status"]) ?? "completed"
            let input = tc["input"] as? [String: Any] ?? [:]
            let summary = firstNonEmptyString(input, keys: ["command", "url", "query", "path"])
            return HarkToolCall(dispatchId: dispatchId, name: name, status: status, summary: summary)
        }

        let jobStatus = nonEmptyString(raw["jobStatus"])
        let triggeredBy = firstNonEmptyString(raw, keys: ["triggeredByMessageId", "triggered_by_message_id"])
        let errorText = nonEmptyString(raw["error"])
        let role = firstNonEmptyString(raw, keys: ["role", "author"]) ?? "assistant"

        return HarkChatMessage(
            id: id,
            role: role,
            content: content.isEmpty ? (errorText.map { "⚠️ \($0)" } ?? "") : content,
            isStreaming: raw["isStreaming"] as? Bool,
            jobStatus: jobStatus,
            triggeredByMessageId: triggeredBy,
            error: errorText,
            thought: raw["thought"] as? String,
            narration: raw["narration"] as? String,
            createdAtMs: parseTimestampMs(raw["timestamp"] ?? raw["createdAt"] ?? raw["created_at"] ?? raw["createdAtMs"]),
            toolCalls: toolCalls
        )
    }

    private static func formatPresentationText(_ raw: Any?) -> String? {
        guard let pres = raw as? [String: Any] else { return nil }
        var parts: [String] = []
        if let title = nonEmptyString(pres["title"]) { parts.append("**\(title)**") }
        if let summary = nonEmptyString(pres["summary"]) { parts.append(summary) }
        if let body = nonEmptyString(pres["body"]) { parts.append(body) }
        if let markdown = nonEmptyString(pres["markdown"]) { parts.append(markdown) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    private static func parseTimestampMs(_ value: Any?) -> Double? {
        if let num = value as? Double {
            return num > 1_000_000_000_000 ? num : num * 1000
        }
        if let num = value as? Int {
            let d = Double(num)
            return d > 1_000_000_000_000 ? d : d * 1000
        }
        if let str = value as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = iso.date(from: str) {
                return date.timeIntervalSince1970 * 1000
            }
            let isoPlain = ISO8601DateFormatter()
            if let date = isoPlain.date(from: str) {
                return date.timeIntervalSince1970 * 1000
            }
        }
        return nil
    }
}

// MARK: - Server-Assigned Reply ID Matcher (d5eaa50)

/// Resolves the active assistant message ID even when Hark ignores the client's
/// `responseMessageId` UUID and assigns a server-generated ID.
public struct HarkReplyMatcher: Sendable {
    public private(set) var targetId: String?
    public let userMessageId: String?
    public let afterMessageIds: Set<String>
    public let hasAfterBaseline: Bool

    public init(
        responseMessageId: String?,
        userMessageId: String?,
        afterMessageIds: Set<String>,
        hasAfterBaseline: Bool = true
    ) {
        self.targetId = responseMessageId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? responseMessageId
            : nil
        self.userMessageId = userMessageId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? userMessageId
            : nil
        self.afterMessageIds = afterMessageIds
        self.hasAfterBaseline = hasAfterBaseline
    }

    public mutating func resolveTargetId(in state: HarkConversationSyncState) -> String? {
        if let targetId, state.messages[targetId] != nil {
            return targetId
        }

        func assistantCandidate(_ id: String) -> HarkChatMessage? {
            guard !afterMessageIds.contains(id),
                  let msg = state.messages[id],
                  msg.hasPayloadOrActivity,
                  msg.isAssistantRole else {
                return nil
            }
            return msg
        }

        // Priority 1: Match assistant message explicitly linked via `triggeredByMessageId`.
        if let userMessageId {
            if let triggeredId = state.order.reversed().first(where: { id in
                guard let msg = assistantCandidate(id) else { return false }
                return msg.triggeredByMessageId == userMessageId
            }) {
                targetId = triggeredId
                return triggeredId
            }
        }

        // Priority 2: Fallback to the newest assistant message after `userMessageId` (or after baseline).
        if targetId == nil || hasAfterBaseline {
            let searchSlice: ArraySlice<String>
            if let userMessageId, let userIdx = state.order.lastIndex(of: userMessageId) {
                let nextIdx = state.order.index(after: userIdx)
                searchSlice = state.order[nextIdx...]
            } else {
                searchSlice = state.order[...]
            }

            if let matchedId = searchSlice.reversed().first(where: { candidateId in
                guard let msg = assistantCandidate(candidateId) else { return false }
                if let userMessageId,
                   let triggered = msg.triggeredByMessageId,
                   !triggered.isEmpty,
                   triggered != userMessageId {
                    return false
                }
                return true
            }) {
                targetId = matchedId
                return matchedId
            }
        }

        return targetId
    }
}

// MARK: - Conversation ID Extraction

public func harkConversationId(from payload: Any?) -> String? {
    guard let root = payload as? [String: Any] else { return nil }
    if let id = firstNonEmptyString(root, keys: ["conversationId", "conversation_id"]) {
        return id
    }
    if let conv = root["conversation"] as? [String: Any],
       let id = nonEmptyString(conv["id"]) {
        return id
    }
    if let id = nonEmptyString(root["id"]) {
        return id
    }
    if let main = root["main"] as? [String: Any],
       let id = nonEmptyString(main["id"]) {
        return id
    }
    return nil
}

// MARK: - Private JSON String Helpers

private func nonEmptyString(_ raw: Any?) -> String? {
    guard let str = raw as? String else { return nil }
    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private func firstNonEmptyString(_ dict: [String: Any]?, keys: [String]) -> String? {
    guard let dict else { return nil }
    for key in keys {
        if let value = nonEmptyString(dict[key]) {
            return value
        }
    }
    return nil
}
