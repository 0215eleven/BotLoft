import Foundation

// MARK: - Muse Domain Models

public struct MuseDirectSession: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let pinned: Bool
    public let archived: Bool
    public let updatedAtMs: Double?
    public let createdAtMs: Double?
    public let preview: String?

    public init(
        id: String,
        title: String,
        pinned: Bool = false,
        archived: Bool = false,
        updatedAtMs: Double? = nil,
        createdAtMs: Double? = nil,
        preview: String? = nil
    ) {
        self.id = id
        self.title = title
        self.pinned = pinned
        self.archived = archived
        self.updatedAtMs = updatedAtMs
        self.createdAtMs = createdAtMs
        self.preview = preview
    }
}

public struct MuseDirectMediaPart: Equatable, Sendable {
    public let kind: String // "image" | "file"
    public let path: String
    public let name: String?
    public let mimeType: String?

    public init(kind: String, path: String, name: String? = nil, mimeType: String? = nil) {
        self.kind = kind
        self.path = path
        self.name = name
        self.mimeType = mimeType
    }

    public func toSyncedMediaPart() -> SyncedMediaPart {
        SyncedMediaPart(kind: kind, path: path, name: name, mimeType: mimeType)
    }
}

public struct MuseDirectStreamUpdate: Equatable, Sendable {
    public let messageId: String
    public let text: String
    public let done: Bool
    public let tools: [SyncedToolCall]
    public let media: [MuseDirectMediaPart]
    public let sessionId: String
    public let lastActivity: String
    public let isAllDoneAndIdle: Bool

    public init(
        messageId: String,
        text: String,
        done: Bool,
        tools: [SyncedToolCall] = [],
        media: [MuseDirectMediaPart] = [],
        sessionId: String = "",
        lastActivity: String = "",
        isAllDoneAndIdle: Bool = false
    ) {
        self.messageId = messageId
        self.text = text
        self.done = done
        self.tools = tools
        self.media = media
        self.sessionId = sessionId
        self.lastActivity = lastActivity
        self.isAllDoneAndIdle = isAllDoneAndIdle
    }
}

public enum MuseDirectChatAttachmentItem: Sendable {
    case inlineImage(mimeType: String, dataBase64: String, filename: String)
    case inlineFile(mimeType: String, dataBase64: String, filename: String)
    case fileRef(path: String, mimeType: String, filename: String)

    public func toJSONObject() -> [String: Any] {
        switch self {
        case .inlineImage(let mime, let b64, let filename):
            return [
                "type": "image",
                "mime_type": mime,
                "data_base64": b64,
                "filename": filename
            ]
        case .inlineFile(let mime, let b64, let filename):
            return [
                "type": "file",
                "mime_type": mime,
                "data_base64": b64,
                "filename": filename
            ]
        case .fileRef(let path, let mime, let filename):
            return [
                "type": "file_ref",
                "path": path,
                "mime_type": mime,
                "filename": filename
            ]
        }
    }
}

// MARK: - Stateful Single-Turn Stream Accumulator (pure & unit-testable)

public struct MuseDirectStreamAccumulator {
    public private(set) var sessionId: String
    public let nodeId: String
    public private(set) var ackUserMessageId: String = ""
    public private(set) var order: [String] = []
    public private(set) var doneIds: Set<String> = []
    public private(set) var lastActivity: String = ""

    private var texts: [String: String] = [:]
    private var finalTextIds: Set<String> = []
    private var toolsByMessage: [String: [SyncedToolCall]] = [:]
    private var mediaByMessage: [String: [MuseDirectMediaPart]] = [:]
    private var pendingMedia: [MuseDirectMediaPart] = []
    private var seenSequences: Set<String> = []
    private let ignoredAssistantIds: Set<String>

    public init(
        sessionId: String = "",
        nodeId: String,
        ignoredAssistantIds: Set<String> = []
    ) {
        self.sessionId = sessionId
        self.nodeId = nodeId
        self.ignoredAssistantIds = ignoredAssistantIds
    }

    public var combinedText: String {
        order.compactMap { id in
            let t = texts[id] ?? ""
            return t.isEmpty ? nil : t
        }.joined(separator: "\n\n")
    }

    public var combinedMedia: [MuseDirectMediaPart] {
        var out: [MuseDirectMediaPart] = []
        var seen: Set<String> = []
        for id in order {
            for part in mediaByMessage[id] ?? [] where !seen.contains(part.path) {
                seen.insert(part.path)
                out.append(part)
            }
        }
        return out
    }

    public var combinedTools: [SyncedToolCall] {
        var out: [SyncedToolCall] = []
        var idxById: [String: Int] = [:]
        for id in order {
            for tool in toolsByMessage[id] ?? [] {
                if let idx = idxById[tool.id] {
                    out[idx] = tool
                } else {
                    idxById[tool.id] = out.count
                    out.append(tool)
                }
            }
        }
        return out
    }

    public var isAllDoneAndIdle: Bool {
        guard !order.isEmpty else { return false }
        let allDone = order.allSatisfy { doneIds.contains($0) }
        guard allDone else { return false }
        return MuseDirectProtocol.isIdleActivity(lastActivity)
    }

    public var latestMessageId: String {
        order.last ?? ""
    }

    @discardableResult
    public mutating func applyAck(_ ack: [String: Any]) -> (sessionId: String, userMessageId: String) {
        let ids = MuseDirectProtocol.extractAckIds(ack)
        if sessionId.isEmpty && !ids.sessionId.isEmpty {
            sessionId = ids.sessionId
        }
        if !ids.userMessageId.isEmpty {
            ackUserMessageId = ids.userMessageId
        }
        return (sessionId, ackUserMessageId)
    }

    /// Processes a single parsed NDJSON object from either `chat.stream` or `chat.subscribe`.
    public mutating func applyLineObject(_ raw: [String: Any], scopedToSend: Bool = false) -> MuseDirectStreamUpdate? {
        guard let eventType = raw["type"] as? String, eventType == "event" else {
            return nil
        }
        let name = MuseDirectProtocol.str(raw["event"]) ?? MuseDirectProtocol.str(raw["event_name"]) ?? ""
        guard !name.isEmpty else { return nil }
        let seq = MuseDirectProtocol.intVal(raw["seq"]) ?? 0

        var payload = raw
        payload.removeValue(forKey: "type")
        payload.removeValue(forKey: "event")
        payload.removeValue(forKey: "event_name")
        payload.removeValue(forKey: "seq")
        payload.removeValue(forKey: "ts_ms")
        if let inner = raw["payload"] as? [String: Any] {
            for (k, v) in inner {
                payload[k] = v
            }
        }

        // Session matching
        let eventSession = MuseDirectProtocol.extractEventSessionId(payload)
        if !eventSession.isEmpty && !sessionId.isEmpty && eventSession != sessionId {
            return nil
        }
        if !scopedToSend && sessionId.isEmpty {
            let device = MuseDirectProtocol.extractEventDeviceId(payload)
            if !device.isEmpty && device != nodeId {
                return nil
            }
        }
        if sessionId.isEmpty && !eventSession.isEmpty {
            sessionId = eventSession
        }

        // Parent user message ID matching (prevents cross-turn leakage across consecutive sends)
        let parentId = MuseDirectProtocol.extractParentMessageId(payload)
        if !ackUserMessageId.isEmpty && !parentId.isEmpty && parentId != ackUserMessageId {
            return nil
        }

        // Deduplicate events delivered on both chat.stream and chat.subscribe
        if seq > 0 {
            let dedupKey = "\(eventSession):\(seq):\(name)"
            if seenSequences.contains(dedupKey) {
                return nil
            }
            seenSequences.insert(dedupKey)
        }

        if name == "message.user" {
            return nil
        }

        if name == "agent.status" {
            let activity = MuseDirectProtocol.parseAgentActivity(payload)
            lastActivity = activity.code
            if !order.isEmpty {
                return makeSnapshot(messageId: order.last ?? "", done: doneIds.contains(order.last ?? ""))
            }
            return nil
        }

        let rawMsgId = MuseDirectProtocol.extractAssistantMessageId(payload)
        if !rawMsgId.isEmpty && ignoredAssistantIds.contains(rawMsgId) {
            return nil
        }

        if MuseDirectProtocol.isToolEvent(name) {
            let targetId = !rawMsgId.isEmpty ? rawMsgId : (order.last ?? "muse_turn_pending")
            ensureBubble(targetId)
            if let tool = MuseDirectProtocol.parseToolCall(eventName: name, payload: payload, messageId: targetId) {
                upsertTool(targetId, tool)
            }
            _ = mergeMedia(targetId, MuseDirectProtocol.parseMediaParts(payload))
            return makeSnapshot(messageId: targetId, done: doneIds.contains(targetId))
        }

        switch name {
        case "delta.message_start":
            let id = rawMsgId.isEmpty ? "muse_msg_\(order.count + 1)" : rawMsgId
            ensureBubble(id)
            return makeSnapshot(messageId: id, done: false)

        case "delta.text_append":
            let id = rawMsgId.isEmpty ? (order.last ?? "muse_msg_1") : rawMsgId
            let chunk = MuseDirectProtocol.str(payload["text"]) ?? MuseDirectProtocol.str(payload["delta"]) ?? ""
            guard !chunk.isEmpty else { return nil }
            ensureBubble(id)
            if !finalTextIds.contains(id) {
                let prev = texts[id] ?? ""
                texts[id] = prev + chunk
            }
            return makeSnapshot(messageId: id, done: false)

        case "delta.placeholder":
            let id = rawMsgId.isEmpty ? (order.last ?? "muse_msg_1") : rawMsgId
            let label = MuseDirectProtocol.str(payload["text"])
                ?? MuseDirectProtocol.str(payload["display_text"])
                ?? MuseDirectProtocol.str(payload["placeholder"])
                ?? ""
            guard !label.isEmpty else { return nil }
            ensureBubble(id)
            upsertTool(
                id,
                SyncedToolCall(id: "thinking_\(id)", name: "Thinking", status: "running", summary: label)
            )
            return makeSnapshot(messageId: id, done: false)

        case "delta.presentation":
            let id = rawMsgId.isEmpty ? (order.last ?? "muse_msg_1") : rawMsgId
            ensureBubble(id)
            let txt = MuseDirectProtocol.extractAssistantText(payload)
            if !txt.isEmpty && !finalTextIds.contains(id) {
                texts[id] = MuseDirectProtocol.mergeMonotonic(prev: texts[id] ?? "", next: txt)
            }
            _ = mergeMedia(id, MuseDirectProtocol.parseMediaParts(payload))
            return makeSnapshot(messageId: id, done: doneIds.contains(id))

        case "delta.message_done", "message.assistant":
            let id = rawMsgId.isEmpty ? (order.last ?? "muse_msg_1") : rawMsgId
            ensureBubble(id)
            let status = (MuseDirectProtocol.str(payload["status"]) ?? "").lowercased()
            let finalText = MuseDirectProtocol.extractAssistantText(payload)
            if !finalText.isEmpty {
                texts[id] = finalText
                finalTextIds.insert(id)
            }
            _ = mergeMedia(id, MuseDirectProtocol.parseMediaParts(payload))

            let isTerminalStatus = status.isEmpty
                || status == "completed"
                || status == "complete"
                || status == "done"
                || status == "finished"
                || status == "failed"
                || status == "error"
                || status == "cancelled"
                || status == "interrupted"

            if isTerminalStatus {
                doneIds.insert(id)
                completeRunningTools(for: id)
            }
            return makeSnapshot(messageId: id, done: doneIds.contains(id))

        default:
            let mediaParts = MuseDirectProtocol.parseMediaParts(payload)
            if !mediaParts.isEmpty {
                let targetId = !rawMsgId.isEmpty ? rawMsgId : (order.last ?? "")
                if targetId.isEmpty {
                    appendPendingMedia(mediaParts)
                    return nil
                }
                ensureBubble(targetId)
                _ = mergeMedia(targetId, mediaParts)
                return makeSnapshot(messageId: targetId, done: doneIds.contains(targetId))
            }
            return nil
        }
    }

    private mutating func ensureBubble(_ id: String) {
        if !order.contains(id) {
            order.append(id)
        }
        if !pendingMedia.isEmpty {
            let staged = pendingMedia
            pendingMedia.removeAll()
            _ = mergeMedia(id, staged)
        }
    }

    private mutating func appendPendingMedia(_ parts: [MuseDirectMediaPart]) {
        var seen = Set(pendingMedia.map(\.path))
        for p in parts where !seen.contains(p.path) {
            seen.insert(p.path)
            pendingMedia.append(p)
        }
    }

    private mutating func mergeMedia(_ id: String, _ parts: [MuseDirectMediaPart]) -> Bool {
        guard !parts.isEmpty else { return false }
        var existing = mediaByMessage[id] ?? []
        var seen = Set(existing.map(\.path))
        var added = false
        for p in parts where !seen.contains(p.path) {
            seen.insert(p.path)
            existing.append(p)
            added = true
        }
        if added {
            mediaByMessage[id] = existing
        }
        return added
    }

    private mutating func upsertTool(_ id: String, _ tool: SyncedToolCall) {
        var list = toolsByMessage[id] ?? []
        if let idx = list.firstIndex(where: { $0.id == tool.id || ($0.name == tool.name && tool.name != "tool_call") }) {
            let prev = list[idx]
            list[idx] = SyncedToolCall(
                id: prev.id,
                name: tool.name == "tool_call" ? prev.name : tool.name,
                status: tool.status,
                summary: tool.summary ?? prev.summary
            )
        } else {
            list.append(tool)
        }
        toolsByMessage[id] = list
    }

    private mutating func completeRunningTools(for id: String) {
        guard var list = toolsByMessage[id] else { return }
        var changed = false
        for i in list.indices where list[i].status == "running" {
            let old = list[i]
            list[i] = SyncedToolCall(id: old.id, name: old.name, status: "completed", summary: old.summary)
            changed = true
        }
        if changed {
            toolsByMessage[id] = list
        }
    }

    private func makeSnapshot(messageId: String, done: Bool) -> MuseDirectStreamUpdate {
        MuseDirectStreamUpdate(
            messageId: messageId,
            text: combinedText,
            done: done,
            tools: combinedTools,
            media: combinedMedia,
            sessionId: sessionId,
            lastActivity: lastActivity,
            isAllDoneAndIdle: isAllDoneAndIdle
        )
    }
}

// MARK: - Protocol Parsing & Helpers (mirrors src/main/muse-native/*)

public enum MuseDirectProtocol {
    public static let chatCapabilities: [String] = [
        "hotel_results",
        "chat_cancel",
        "delta_stream",
        "custom_reactions",
        "custom_reactions_facebook_thumbs_up_v1"
    ]

    public static let busyActivities: Set<String> = [
        "responding",
        "composing",
        "making_something",
        "working",
        "waiting_for_subagents",
        "compacting",
        "needs_approval"
    ]

    public static let fileRefThresholdBytes = 10 * 1024 * 1024
    public static let videoRefThresholdBytes = 60 * 1024 * 1024
    public static let fsWriteChunkBytes = 524_288 // 512 KiB

    public static func isBusyActivity(_ code: String) -> Bool {
        busyActivities.contains(code.lowercased())
    }

    public static func isIdleActivity(_ code: String) -> Bool {
        let lower = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty || lower == "online" || lower == "idle" {
            return true
        }
        if lower == "guided_onboarding" {
            return false
        }
        return !isBusyActivity(lower)
    }

    public static func parseAgentActivity(_ payload: [String: Any]) -> (code: String, busy: Bool) {
        let raw = str(payload["activity_code"])
            ?? str(payload["activity"])
            ?? str(payload["status"])
            ?? str((payload["agent"] as? [String: Any])?["activity_code"])
            ?? ""
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return (code, isBusyActivity(code))
    }

    // MARK: - Sessions

    public static func parseSessions(from raw: Any) -> [MuseDirectSession] {
        var root: Any = raw
        if let dict = raw as? [String: Any], dict["ok"] as? Bool == true, let inner = dict["result"] {
            root = inner
        }
        let items: [Any]
        if let arr = root as? [Any] {
            items = arr
        } else if let dict = root as? [String: Any] {
            items = (dict["sessions"] as? [Any])
                ?? (dict["items"] as? [Any])
                ?? (dict["results"] as? [Any])
                ?? []
        } else {
            items = []
        }

        var out: [MuseDirectSession] = []
        for item in items {
            guard let s = item as? [String: Any] else { continue }
            guard let id = str(s["id"]) ?? str(s["session_id"]) ?? str(s["sessionId"]), !id.isEmpty else {
                continue
            }
            let title = str(s["title"]) ?? str(s["name"]) ?? str(s["display_title"]) ?? str(s["displayTitle"]) ?? "Untitled session"
            let pinned = (s["pinned"] as? Bool == true)
                || (s["is_pinned"] as? Bool == true)
                || (s["isPinned"] as? Bool == true)
                || (str(s["pin_state"])?.lowercased() == "pinned")
                || (str(s["pinState"])?.lowercased() == "pinned")
            let archived = (s["archived"] as? Bool == true)
                || (s["is_archived"] as? Bool == true)
                || (s["isArchived"] as? Bool == true)
                || (str(s["status"])?.lowercased() == "archived")
                || (str(s["state"])?.lowercased() == "archived")
            let preview = str(s["preview"]) ?? str(s["snippet"]) ?? str(s["last_message_preview"]) ?? str(s["subtitle"])
            let updatedAtMs = parseTimestampMsValue(s["updated_at_ms"] ?? s["updatedAtMs"] ?? s["updated_at"] ?? s["updatedAt"])
            let createdAtMs = parseTimestampMsValue(s["created_at_ms"] ?? s["createdAtMs"] ?? s["created_at"] ?? s["createdAt"])
            out.append(
                MuseDirectSession(
                    id: id,
                    title: title,
                    pinned: pinned,
                    archived: archived,
                    updatedAtMs: updatedAtMs,
                    createdAtMs: createdAtMs,
                    preview: preview
                )
            )
        }

        func rank(_ s: MuseDirectSession) -> Int {
            if s.pinned && !s.archived { return 0 }
            if !s.archived { return 1 }
            return 2
        }

        out.sort { a, b in
            let ra = rank(a)
            let rb = rank(b)
            if ra != rb { return ra < rb }
            return (a.updatedAtMs ?? 0) > (b.updatedAtMs ?? 0)
        }
        return out
    }

    public static func extractStartedSessionId(from raw: Any) -> String? {
        guard let root = raw as? [String: Any] else { return nil }
        var candidates: [[String: Any]] = [root]
        for key in ["result", "data", "session", "thread"] {
            if let inner = root[key] as? [String: Any] {
                candidates.append(inner)
                for nestedKey in ["session", "thread"] {
                    if let deeper = inner[nestedKey] as? [String: Any] {
                        candidates.append(deeper)
                    }
                }
            }
        }
        for c in candidates {
            for field in ["session_id", "sessionId", "id", "thread_id", "threadId"] {
                if let val = str(c[field])?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                    return val
                }
            }
        }
        return nil
    }

    public static func parseIdentityName(from raw: Any) -> String? {
        func visit(_ val: Any, depth: Int) -> String? {
            guard depth <= 4, let o = val as? [String: Any] else { return nil }
            for key in ["agent_name", "agentName", "persona_name", "personaName", "display_name", "displayName", "name", "nickname"] {
                if let s = str(o[key])?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                    return s
                }
            }
            for nested in ["identity", "profile", "agent", "self", "status", "result", "data"] {
                if let child = o[nested], let found = visit(child, depth: depth + 1) {
                    return found
                }
            }
            return nil
        }
        return visit(raw, depth: 0)
    }

    // MARK: - Ack & Event Field Extractors

    public static func extractAckIds(_ ack: [String: Any]) -> (sessionId: String, userMessageId: String) {
        let result = ack["result"] as? [String: Any]
        let sessionId = str(ack["session_id"]) ?? str(result?["session_id"]) ?? ""
        let userMessageId = str(ack["message_id"])
            ?? str(result?["message_id"])
            ?? str(ack["user_message_id"])
            ?? str(result?["user_message_id"])
            ?? ""
        return (sessionId, userMessageId)
    }

    public static func extractEventSessionId(_ payload: [String: Any]) -> String {
        let containers: [[String: Any]] = [
            payload,
            payload["chat_context"] as? [String: Any] ?? [:],
            payload["message"] as? [String: Any] ?? [:]
        ]
        for c in containers {
            for key in ["session_id", "sessionId", "thread_id", "threadId"] {
                if let v = str(c[key]), !v.isEmpty { return v }
            }
        }
        return ""
    }

    public static func extractEventDeviceId(_ payload: [String: Any]) -> String {
        let ctx = payload["chat_context"] as? [String: Any]
        return str(ctx?["device_id"]) ?? ""
    }

    public static func extractParentMessageId(_ payload: [String: Any]) -> String {
        str(payload["user_message_id"])
            ?? str(payload["reply_to_message_id"])
            ?? str(payload["parent_message_id"])
            ?? ""
    }

    public static func extractAssistantMessageId(_ payload: [String: Any]) -> String {
        let msg = payload["message"] as? [String: Any]
        return str(payload["message_id"])
            ?? str(payload["messageId"])
            ?? str(payload["assistant_message_id"])
            ?? str(msg?["id"])
            ?? str(msg?["message_id"])
            ?? str(payload["id"])
            ?? ""
    }

    public static func isToolEvent(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.contains("tool") || lower.contains("command") || lower.contains("subagent") {
            return true
        }
        return lower.hasPrefix("delta.tool") || lower.hasPrefix("tool.")
    }

    public static func parseToolCall(
        eventName: String,
        payload: [String: Any],
        messageId: String
    ) -> SyncedToolCall? {
        let lower = eventName.lowercased()
        let started = lower.hasSuffix("start") || lower.hasSuffix("started") || lower.hasSuffix("tool_use")
        let toolObj = (payload["tool"] as? [String: Any])
            ?? (payload["tool_call"] as? [String: Any])
            ?? [:]
        let fnObj = (payload["function"] as? [String: Any])
            ?? (toolObj["function"] as? [String: Any])
            ?? [:]

        let name = str(payload["tool_name"])
            ?? str(payload["toolName"])
            ?? str(toolObj["name"])
            ?? str(toolObj["tool_name"])
            ?? str(fnObj["name"])
            ?? str(payload["name"])
            ?? "tool_call"

        let id = str(payload["tool_call_id"])
            ?? str(payload["toolCallId"])
            ?? str(toolObj["id"])
            ?? (messageId.isEmpty ? name : "\(messageId)_\(name)")

        var status = started ? "running" : "completed"
        if !started {
            let res = payload["result"] as? [String: Any]
            if res?["success"] as? Bool == false
                || payload["is_error"] as? Bool == true
                || toolObj["is_error"] as? Bool == true {
                status = "errored"
            }
        }
        let summary = str(payload["display_text"]) ?? str(payload["summary"])
        return SyncedToolCall(id: id, name: name, status: status, summary: summary)
    }

    // MARK: - Text & Media Extraction

    public static func stripWidgetMarkers(_ text: String) -> String {
        guard text.contains("[[hatch_widget:") else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let regex = try? NSRegularExpression(pattern: #"\[\[hatch_widget:[^\]]+\]\]"#, options: []) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func transcriptText(_ payload: [String: Any]) -> String {
        guard let transcript = payload["transcript"] as? [String: Any],
              let msgs = transcript["messages"] as? [Any] else {
            return ""
        }
        var parts: [String] = []
        for item in msgs {
            guard let mm = item as? [String: Any] else { continue }
            if let role = str(mm["role"]), !role.isEmpty, role != "assistant" { continue }
            if let contentArr = mm["content"] as? [Any] {
                for block in contentArr {
                    guard let cc = block as? [String: Any] else { continue }
                    let typ = (str(cc["type"]) ?? "").lowercased()
                    if (typ.isEmpty || typ == "text" || typ == "markdown"), let t = str(cc["text"]), !t.isEmpty {
                        parts.append(t)
                    } else if let md = str(cc["markdown"]), !md.isEmpty {
                        parts.append(md)
                    }
                }
            } else if let contentStr = str(mm["content"]), !contentStr.isEmpty {
                parts.append(contentStr)
            }
        }
        return stripWidgetMarkers(parts.joined(separator: "\n\n"))
    }

    public static func extractAssistantText(_ payload: [String: Any]) -> String {
        let fromTranscript = transcriptText(payload)
        if !fromTranscript.isEmpty { return fromTranscript }

        let message = payload["message"] as? [String: Any]
        let contentAny = payload["content"] ?? message?["content"]
        var blockText = ""
        if let arr = contentAny as? [Any] {
            let chunks: [String] = arr.compactMap { part in
                guard let block = part as? [String: Any] else { return nil }
                let typ = (str(block["type"]) ?? str(block["kind"]) ?? "").lowercased()
                guard typ.isEmpty || typ == "text" || typ == "markdown" else { return nil }
                return str(block["text"]) ?? str(block["markdown"])
            }
            blockText = chunks.filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        let candidates: [String?] = [
            str(payload["display_text"]),
            str(payload["markdown"]),
            str(contentAny),
            str(payload["text"]),
            blockText.isEmpty ? nil : blockText,
            str(message?["text"])
        ]
        for c in candidates {
            if let s = c {
                let cleaned = stripWidgetMarkers(s)
                if !cleaned.isEmpty { return cleaned }
            }
        }
        return ""
    }

    public static func extractUserText(_ payload: [String: Any], outer: [String: Any] = [:]) -> String {
        if let items = (payload["items"] as? [Any]) ?? (outer["items"] as? [Any]) {
            let texts = items.compactMap { raw -> String? in
                guard let obj = raw as? [String: Any] else { return nil }
                let typ = (str(obj["type"]) ?? "").lowercased()
                if typ == "text" || typ.isEmpty {
                    return str(obj["text"])
                }
                return nil
            }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !texts.isEmpty {
                return texts.joined(separator: "\n")
            }
        }
        let msg = payload["message"] as? [String: Any]
        let candidates: [String?] = [
            str(payload["text"]),
            str(payload["display_text"]),
            str(payload["content"]),
            str(msg?["text"]),
            str(msg?["content"]),
            str(outer["text"])
        ]
        for c in candidates {
            if let s = c?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
        }
        return ""
    }

    public static func mergeMonotonic(prev: String, next: String) -> String {
        if next.isEmpty { return prev }
        if prev.isEmpty { return next }
        if next.count <= prev.count { return prev }
        return next
    }

    public static func parseMediaParts(_ payload: [String: Any]) -> [MuseDirectMediaPart] {
        var out: [MuseDirectMediaPart] = []
        var seen: Set<String> = []

        func isImagePath(_ path: String, mime: String?, explicitType: String?) -> Bool {
            if let explicitType, explicitType.lowercased().contains("image") || explicitType.lowercased().contains("photo") {
                return true
            }
            if let mime, mime.lowercased().hasPrefix("image/") {
                return true
            }
            if path.lowercased().hasPrefix("data:image/") {
                return true
            }
            let lower = path.lowercased().split(separator: "?").first.map(String.init) ?? path.lowercased()
            return [".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg", ".avif", ".bmp"].contains { lower.hasSuffix($0) }
        }

        func normalizeMediaPath(_ raw: String) -> String {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { return "" }
            if s.lowercased().hasPrefix("data:") || s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://") {
                return s
            }
            return normalizeFsPath(s) ?? s
        }

        func push(kind: String, rawPath: String, name: String?, mime: String?) {
            let p = normalizeMediaPath(rawPath)
            guard !p.isEmpty, !seen.contains(p) else { return }
            seen.insert(p)
            let effKind = (kind == "image" || isImagePath(p, mime: mime, explicitType: nil)) ? "image" : "file"
            let resolvedName = name ?? (p.lowercased().hasPrefix("data:") ? "image.png" : (p.split(separator: "/").last.map(String.init) ?? p))
            out.append(MuseDirectMediaPart(kind: effKind, path: p, name: resolvedName, mimeType: mime))
        }

        func inspect(_ raw: Any, depth: Int) {
            guard depth <= 4 else { return }
            if let arr = raw as? [Any] {
                for item in arr { inspect(item, depth: depth + 1) }
                return
            }
            guard let c = raw as? [String: Any] else { return }
            let typ = (str(c["type"]) ?? str(c["kind"]) ?? str(c["widget_kind"]) ?? "").lowercased()
            if ["shopping_results", "shopping_results_v2", "shopping_cart", "marketplace_map", "hotel_results", "image_options"].contains(typ) {
                return
            }

            let mime = str(c["mime_type"]) ?? str(c["mimeType"]) ?? str(c["media_type"])
            let name = str(c["filename"]) ?? str(c["name"]) ?? str(c["title"])
            let directPath = str(c["path"])
                ?? str(c["file_path"])
                ?? str(c["filePath"])
                ?? str(c["image_url"])
                ?? str(c["imageUrl"])
                ?? str(c["url"])
                ?? str(c["uri"])
                ?? str(c["src"])
                ?? ""

            let inlineB64 = str(c["data_base64"]) ?? str(c["dataBase64"]) ?? str(c["b64_json"]) ?? ""
            let inlineUri: String = {
                if inlineB64.lowercased().hasPrefix("data:image/") { return inlineB64 }
                if inlineB64.count >= 64 {
                    let clean = inlineB64.replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
                    let effMime = mime ?? (clean.hasPrefix("/9j/") ? "image/jpeg" : clean.hasPrefix("UklGR") ? "image/webp" : "image/png")
                    return "data:\(effMime);base64,\(clean)"
                }
                return ""
            }()

            let resolvedPath = !directPath.isEmpty ? directPath : inlineUri
            if ["image", "image_url", "generated_image", "photo", "media"].contains(typ) {
                let nestedUrl = (c["image_url"] as? [String: Any]).flatMap { str($0["url"]) } ?? ""
                let p = !resolvedPath.isEmpty ? resolvedPath : nestedUrl
                if !p.isEmpty { push(kind: "image", rawPath: p, name: name, mime: mime) }
            } else if ["file", "file_ref", "attachment", "artifact", "audio", "video"].contains(typ) {
                let p = !resolvedPath.isEmpty ? resolvedPath : (str(c["filename"]) ?? "")
                if !p.isEmpty {
                    let kind = isImagePath(p, mime: mime, explicitType: typ) ? "image" : "file"
                    push(kind: kind, rawPath: p, name: name, mime: mime)
                }
            } else if !resolvedPath.isEmpty && (isImagePath(resolvedPath, mime: mime, explicitType: typ) || str(c["file_type"]) == "image") {
                push(kind: "image", rawPath: resolvedPath, name: name, mime: mime)
            }

            for containerKey in [
                "content", "items", "images", "generated_images", "attachments",
                "files", "media", "artifacts", "resources", "image", "file",
                "file_ref", "fileRef", "source", "data", "presentation",
                "presentations", "result", "output", "outputs", "metadata"
            ] {
                if let child = c[containerKey] {
                    inspect(child, depth: depth + 1)
                }
            }

            for listKey in ["file_paths", "filePaths", "image_paths", "imagePaths"] {
                if let fps = c[listKey] as? [Any] {
                    let ft = str(c["file_type"]) ?? str(c["fileType"])
                    for fp in fps {
                        if let s = fp as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let kind = (ft == "image" || isImagePath(s, mime: nil, explicitType: nil)) ? "image" : "file"
                            push(kind: kind, rawPath: s, name: nil, mime: nil)
                        }
                    }
                }
            }
        }

        inspect(payload, depth: 0)

        if let transcript = payload["transcript"] as? [String: Any],
           let msgs = transcript["messages"] as? [Any] {
            for msg in msgs {
                guard let mm = msg as? [String: Any], str(mm["role"]) != "user" else { continue }
                inspect(mm, depth: 1)
            }
        }

        return out
    }

    // MARK: - History Transcript Parsing

    public static func parseHistoryTranscript(
        from raw: Any,
        botId: String,
        accountId: String
    ) -> [SyncedMessage] {
        let root = (raw as? [String: Any]) ?? [:]
        let resultAny = root["result"]
        let r = (resultAny as? [String: Any]) ?? root
        let fallbackList: Any = (resultAny as? [Any]) ?? raw
        let listAny: Any = r["chat_events"]
            ?? r["events"]
            ?? r["messages"]
            ?? r["items"]
            ?? fallbackList
        guard let rawList = listAny as? [Any], !rawList.isEmpty else { return [] }

        struct IndexedEvent {
            let e: [String: Any]
            let at: Double
            let seq: Int
            let idx: Int
        }

        var indexed: [IndexedEvent] = rawList.enumerated().map { idx, item in
            let e = (item as? [String: Any]) ?? [:]
            let p = (e["payload"] as? [String: Any]) ?? [:]
            return IndexedEvent(
                e: e,
                at: parseEventTimestampMs(e: e, p: p),
                seq: intVal(e["seq"]) ?? 0,
                idx: idx
            )
        }

        if let firstKnown = indexed.first(where: { $0.at > 0 }),
           let lastKnown = indexed.last(where: { $0.at > 0 }),
           firstKnown.at > lastKnown.at {
            indexed = Array(indexed.reversed())
        } else if indexed.contains(where: { $0.at > 0 }) {
            indexed.sort { a, b in
                if a.at > 0 && b.at > 0 && a.at != b.at { return a.at < b.at }
                if a.seq > 0 && b.seq > 0 && a.seq != b.seq { return a.seq < b.seq }
                return a.idx < b.idx
            }
        }

        struct Row {
            var id: String
            var role: String
            var text: String
            var createdAt: Double
            var hasRealTs: Bool
            var seq: Int
            var media: [MuseDirectMediaPart]
        }

        var byId: [String: Row] = [:]
        var pendingToolMedia: [MuseDirectMediaPart] = []
        var lastBotId: String?
        let baseFallbackTs = Date().timeIntervalSince1970 * 1000 - Double(indexed.count + 60) * 1000
        var lastKnownTs: Double = 0

        for (i, entry) in indexed.enumerated() {
            let idx = i + 1
            let e = entry.e
            let p = (e["payload"] as? [String: Any]) ?? [:]
            let name = str(e["event_name"]) ?? str(e["event"]) ?? str(e["type"]) ?? ""
            let roleRaw = (str(e["role"]) ?? str(p["role"]) ?? "").lowercased()
            let isUser = name.lowercased().contains("message.user") || roleRaw == "user"

            var merged = e
            for (k, v) in p { merged[k] = v }

            let msgObj = merged["message"] as? [String: Any]
            let isAssistant = !isToolEvent(name) && (
                name.lowercased().contains("assistant")
                || name.lowercased().contains("message_done")
                || name.lowercased().contains("presentation")
                || (merged["role"] as? String)?.lowercased() == "assistant"
                || (msgObj?["role"] as? String)?.lowercased() == "assistant"
            )

            if !isUser && !isAssistant {
                let extraMedia = parseMediaParts(merged)
                if !extraMedia.isEmpty {
                    let refId = extractAssistantMessageId(merged)
                    if !refId.isEmpty, var existing = byId["muse_native_\(refId)"], existing.role == "bot" {
                        existing.media = mergeMediaDedup(existing.media, extraMedia)
                        byId[existing.id] = existing
                    } else {
                        pendingToolMedia = mergeMediaDedup(pendingToolMedia, extraMedia)
                    }
                }
                continue
            }

            let rawId = {
                let mid = extractAssistantMessageId(merged)
                if !mid.isEmpty { return mid }
                if let eid = str(e["id"]), !eid.isEmpty { return eid }
                return "hist_\(idx)"
            }()
            let id = isUser ? "muse_user_\(rawId)" : "muse_native_\(rawId)"
            let hasRealTs = entry.at > 0
            if hasRealTs { lastKnownTs = entry.at }
            let at = hasRealTs ? entry.at : (lastKnownTs > 0 ? lastKnownTs + Double(idx) : baseFallbackTs + Double(idx))
            let seq = entry.seq > 0 ? entry.seq : idx

            if isUser {
                if !pendingToolMedia.isEmpty, let lastBotId, var prevBot = byId[lastBotId] {
                    prevBot.media = mergeMediaDedup(prevBot.media, pendingToolMedia)
                    byId[lastBotId] = prevBot
                }
                pendingToolMedia.removeAll()
                let text = extractUserText(p, outer: e)
                if text.isEmpty { continue }
                if var prev = byId[id] {
                    prev.text = mergeMonotonic(prev: prev.text, next: text)
                    if !prev.hasRealTs && hasRealTs {
                        prev.createdAt = at
                        prev.hasRealTs = true
                    }
                    byId[id] = prev
                } else {
                    byId[id] = Row(id: id, role: "user", text: text, createdAt: at, hasRealTs: hasRealTs, seq: seq, media: [])
                }
            } else {
                let text = extractAssistantText(merged)
                let ownMedia = parseMediaParts(merged)
                let combinedMedia = mergeMediaDedup(pendingToolMedia, ownMedia)
                pendingToolMedia.removeAll()
                if text.isEmpty && combinedMedia.isEmpty { continue }
                if var prev = byId[id] {
                    prev.text = mergeMonotonic(prev: prev.text, next: text)
                    prev.media = mergeMediaDedup(prev.media, combinedMedia)
                    if !prev.hasRealTs && hasRealTs {
                        prev.createdAt = at
                        prev.hasRealTs = true
                    }
                    byId[id] = prev
                } else {
                    byId[id] = Row(id: id, role: "bot", text: text, createdAt: at, hasRealTs: hasRealTs, seq: seq, media: combinedMedia)
                }
                lastBotId = id
            }
        }

        if !pendingToolMedia.isEmpty, let lastBotId, var prevBot = byId[lastBotId] {
            prevBot.media = mergeMediaDedup(prevBot.media, pendingToolMedia)
            byId[lastBotId] = prevBot
        }

        let sorted = byId.values.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.seq < b.seq
        }

        return sorted.map { row in
            let mediaParts = row.media.map { $0.toSyncedMediaPart() }
            return SyncedMessage(
                id: row.id,
                botId: botId,
                accountId: accountId,
                role: row.role,
                text: row.text,
                createdAt: row.createdAt,
                media: mediaParts.isEmpty ? nil : mediaParts
            )
        }
    }

    // MARK: - Filesystem & Attachment Helpers

    public static func needsFileRef(mimeType: String, byteCount: Int) -> Bool {
        let lower = mimeType.lowercased()
        if lower.hasPrefix("image/") { return false }
        if lower.hasPrefix("video/") { return byteCount >= videoRefThresholdBytes }
        return byteCount >= fileRefThresholdBytes
    }

    public static func buildWorkspaceUploadPath(filename: String, counter: Int = 0) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let safe = String(filename.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        let base: String
        let ext: String
        if let dotIdx = safe.lastIndex(of: "."), dotIdx > safe.startIndex {
            base = String(safe[..<dotIdx])
            ext = String(safe[dotIdx...])
        } else {
            base = safe.isEmpty ? "file" : safe
            ext = ""
        }
        let rand = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(4)).lowercased()
        return "workspace/user/files/\(base)_\(counter)_\(rand)\(ext)"
    }

    public static func normalizeFsPath(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        var wasFsRaw = false
        if let range = lower.range(of: "/fs/raw/") {
            let offset = lower.distance(from: lower.startIndex, to: range.upperBound)
            s = String(s.dropFirst(offset))
            wasFsRaw = true
        } else if lower.hasPrefix("fs/raw/") {
            s = String(s.dropFirst("fs/raw/".count))
            wasFsRaw = true
        }
        if wasFsRaw {
            if let qIdx = s.firstIndex(where: { $0 == "?" || $0 == "#" }) {
                s = String(s[..<qIdx])
            }
            if let decoded = s.removingPercentEncoding {
                s = decoded
            }
        }
        while s.hasPrefix("/") { s.removeFirst() }
        if s.lowercased().hasPrefix("file://") {
            s = String(s.dropFirst("file://".count))
            while s.hasPrefix("/") { s.removeFirst() }
        }
        if let wsRange = s.range(of: "workspace/", options: .caseInsensitive) {
            s = String(s[wsRange.lowerBound...])
        }
        guard !s.isEmpty else { return nil }
        for seg in s.split(separator: "/", omittingEmptySubsequences: false) {
            if seg.isEmpty || seg == "." || seg == ".." || seg.contains("\\") || seg.contains("\0") {
                return nil
            }
        }
        return s
    }

    public static func buildChatStreamItems(text: String, attachments: [MuseDirectChatAttachmentItem]) -> [[String: Any]] {
        var items: [[String: Any]] = []
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            items.append(["type": "text", "text": trimmed])
        }
        for att in attachments {
            items.append(att.toJSONObject())
        }
        if items.isEmpty {
            items.append(["type": "text", "text": text])
        }
        return items
    }

    public static func inferMimeType(name: String, rawMime: String?, bytes: Data? = nil) -> String {
        if let rawMime, !rawMime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, rawMime != "application/octet-stream" {
            return rawMime.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? rawMime
        }
        if let bytes, bytes.count >= 4 {
            let b = [UInt8](bytes.prefix(12))
            if b.count >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 { return "image/png" }
            if b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF { return "image/jpeg" }
            if b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38 { return "image/gif" }
            if b.count >= 12 && b[0] == 0x52 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x46
                && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42 && b[11] == 0x50 {
                return "image/webp"
            }
        }
        let lower = name.lowercased()
        if lower.hasSuffix(".png") { return "image/png" }
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") { return "image/jpeg" }
        if lower.hasSuffix(".gif") { return "image/gif" }
        if lower.hasSuffix(".webp") { return "image/webp" }
        if lower.hasSuffix(".pdf") { return "application/pdf" }
        if lower.hasSuffix(".txt") || lower.hasSuffix(".md") { return "text/plain" }
        if lower.hasSuffix(".json") { return "application/json" }
        if lower.hasSuffix(".csv") { return "text/csv" }
        return "application/octet-stream"
    }

    public static func decodeDataURLBytes(_ dataUrl: String) -> Data? {
        guard let comma = dataUrl.firstIndex(of: ",") else {
            return Data(base64Encoded: dataUrl)
        }
        let b64 = String(dataUrl[dataUrl.index(after: comma)...])
        return Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
    }

    // MARK: - Primitive JSON Helpers

    static func str(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        return nil
    }

    static func intVal(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    static func parseTimestampMsValue(_ value: Any?) -> Double? {
        if let d = value as? Double, d.isFinite, d > 0 {
            return d < 1e12 ? (d * 1000.0).rounded() : d.rounded()
        }
        if let n = value as? NSNumber {
            let d = n.doubleValue
            if d.isFinite && d > 0 {
                return d < 1e12 ? (d * 1000.0).rounded() : d.rounded()
            }
        }
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let d = Double(trimmed), d.isFinite, d > 0 {
                return d < 1e12 ? (d * 1000.0).rounded() : d.rounded()
            }
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fmt.date(from: trimmed) {
                return date.timeIntervalSince1970 * 1000
            }
            fmt.formatOptions = [.withInternetDateTime]
            if let date = fmt.date(from: trimmed) {
                return date.timeIntervalSince1970 * 1000
            }
        }
        return nil
    }

    private static func parseEventTimestampMs(e: [String: Any], p: [String: Any]) -> Double {
        let candidates: [Any?] = [
            e["occurred_at_ms"], e["created_at_ms"], e["ts_ms"], e["timestamp_ms"], e["sent_at_ms"],
            p["occurred_at_ms"], p["created_at_ms"], p["ts_ms"], p["timestamp_ms"],
            e["occurred_at"], e["created_at"], e["timestamp"],
            p["occurred_at"], p["created_at"], p["timestamp"]
        ]
        for c in candidates {
            if let ms = parseTimestampMsValue(c) { return ms }
        }
        return 0
    }

    private static func mergeMediaDedup(_ a: [MuseDirectMediaPart], _ b: [MuseDirectMediaPart]) -> [MuseDirectMediaPart] {
        var out = a
        var seen = Set(a.map(\.path))
        for p in b where !seen.contains(p.path) {
            seen.insert(p.path)
            out.append(p)
        }
        return out
    }
}
