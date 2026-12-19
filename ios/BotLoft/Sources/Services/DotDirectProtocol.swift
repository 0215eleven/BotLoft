import Foundation

/// A Dot Orbit profile (`/backend-api/tbo`), each bound to a Calpico messaging room and root thread.
public struct DotDirectProfile: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let messagingRoomId: String
    public let activeRootThreadId: String
    public let status: String
    public let isPrimary: Bool
    public let isPaused: Bool

    public init(
        id: String,
        displayName: String,
        messagingRoomId: String,
        activeRootThreadId: String = "",
        status: String = "active",
        isPrimary: Bool = false,
        isPaused: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.messagingRoomId = messagingRoomId
        self.activeRootThreadId = activeRootThreadId
        self.status = status
        self.isPrimary = isPrimary
        self.isPaused = isPaused
    }
}

/// Selectable model option returned by Codex App-Server `model/list`.
public struct DotDirectModelOption: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let description: String?
    public let isDefault: Bool

    public init(id: String, displayName: String, description: String? = nil, isDefault: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.description = description
        self.isDefault = isDefault
    }
}

public struct DotDirectAttachment: Codable, Equatable, Sendable {
    public let attachmentId: String
    public let type: String
    public let fileId: String?
    public let name: String?
    public let mimeType: String?
    public let downloadUrl: String?

    public init(
        attachmentId: String,
        type: String = "file",
        fileId: String? = nil,
        name: String? = nil,
        mimeType: String? = nil,
        downloadUrl: String? = nil
    ) {
        self.attachmentId = attachmentId
        self.type = type
        self.fileId = fileId
        self.name = name
        self.mimeType = mimeType
        self.downloadUrl = downloadUrl
    }
}

public struct DotDirectRoomMessage: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let roomId: String
    public let role: String // "user" | "bot"
    public let text: String
    public let createdAtMs: Double
    public let turnTrigger: String?
    public let attachments: [DotDirectAttachment]

    public init(
        id: String,
        roomId: String,
        role: String,
        text: String,
        createdAtMs: Double,
        turnTrigger: String? = nil,
        attachments: [DotDirectAttachment] = []
    ) {
        self.id = id
        self.roomId = roomId
        self.role = role
        self.text = text
        self.createdAtMs = createdAtMs
        self.turnTrigger = turnTrigger
        self.attachments = attachments
    }
}

public enum DotCalpicoEvent: Equatable, Sendable {
    case message(DotDirectRoomMessage)
    case activity(code: String, text: String?, busy: Bool)
}

public struct DotNativeTurnUpdate: Equatable, Sendable {
    public let messageId: String
    public let threadId: String
    public let text: String
    public let thought: String?
    public let tools: [SyncedToolCall]
    public let done: Bool

    public init(
        messageId: String,
        threadId: String,
        text: String,
        thought: String? = nil,
        tools: [SyncedToolCall] = [],
        done: Bool
    ) {
        self.messageId = messageId
        self.threadId = threadId
        self.text = text
        self.thought = thought
        self.tools = tools
        self.done = done
    }
}

/// Pure protocol & normalizer layer for ChatGPT Dot,
/// mirrored from desktop `src/main/dot/dotNormalizers.ts` and `src/main/dot/dotClient.ts`.
public enum DotDirectProtocol {
    public static let apiBase = "https://chatgpt.com/backend-api"
    public static let appServerWSURL = URL(string: "wss://codex-cloud-backend.chatgpt.com/")!
    public static let defaultNativeModel = "gpt-6-astra"

    // MARK: - Profile & Model Normalization

    public static func parseProfiles(from raw: Any) -> [DotDirectProfile] {
        guard let dict = raw as? [String: Any],
              let items = dict["items"] as? [Any] else {
            return []
        }
        return items.compactMap { item -> DotDirectProfile? in
            guard let obj = item as? [String: Any] else { return nil }
            let profile = parseProfile(obj)
            guard !profile.id.isEmpty, profile.status != "deleting" else { return nil }
            return profile
        }
    }

    public static func parseProfile(_ raw: [String: Any]) -> DotDirectProfile {
        let preview = raw["messaging_room_preview"] as? [String: Any] ?? [:]
        let rawName = nonEmptyString(raw["display_name"])
            ?? nonEmptyString(raw["displayName"])
            ?? nonEmptyString(preview["name"])
            ?? "Dot"
        return DotDirectProfile(
            id: stringValue(raw["id"]),
            displayName: rawName,
            messagingRoomId: stringValue(raw["messaging_room_id"] ?? raw["messagingRoomId"]),
            activeRootThreadId: stringValue(raw["active_root_thread_id"] ?? raw["activeRootThreadId"]),
            status: nonEmptyString(raw["status"]) ?? "active",
            isPrimary: boolValue(raw["is_primary"]),
            isPaused: boolValue(raw["is_paused"])
        )
    }

    /// Parses Codex App-Server `model/list` JSON-RPC result into selectable model options.
    public static func parseModels(from raw: Any) -> [DotDirectModelOption] {
        let list: [Any] = {
            if let arr = raw as? [Any] { return arr }
            if let dict = raw as? [String: Any] {
                if let data = dict["data"] as? [Any] { return data }
                if let models = dict["models"] as? [Any] { return models }
                if let items = dict["items"] as? [Any] { return items }
            }
            return []
        }()

        var seen = Set<String>()
        var out: [DotDirectModelOption] = []
        for item in list {
            guard let obj = item as? [String: Any] else { continue }
            let id = nonEmptyString(obj["id"])
                ?? nonEmptyString(obj["model"])
                ?? nonEmptyString(obj["slug"])
                ?? ""
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            let displayName = nonEmptyString(obj["displayName"])
                ?? nonEmptyString(obj["display_name"])
                ?? nonEmptyString(obj["title"])
                ?? nonEmptyString(obj["name"])
                ?? id
            let description = nonEmptyString(obj["description"])
            let isDefault = boolValue(obj["isDefault"] ?? obj["is_default"])
            out.append(DotDirectModelOption(
                id: id,
                displayName: displayName,
                description: description,
                isDefault: isDefault
            ))
        }
        return out
    }

    // MARK: - Room Message & SSE Event Normalization

    public static func parseRoomHistory(from raw: Any, roomId: String) -> (messages: [DotDirectRoomMessage], hasMore: Bool) {
        guard let body = raw as? [String: Any] else { return ([], false) }
        let list = (body["items"] as? [Any]) ?? (body["data"] as? [Any]) ?? []
        var messages: [DotDirectRoomMessage] = []
        for item in list {
            guard let entry = item as? [String: Any] else { continue }
            guard entry["id"] != nil || entry["message_id"] != nil else { continue }
            let msg = parseRoomMessage(entry, fallbackRoomId: roomId)
            if !msg.id.isEmpty && msg.roomId == roomId {
                messages.append(msg)
            }
        }
        messages.sort { $0.createdAtMs < $1.createdAtMs }
        return (messages, boolValue(body["has_more"]))
    }

    public static func parseRoomMessage(_ raw: [String: Any], fallbackRoomId: String) -> DotDirectRoomMessage {
        let id = stringValue(raw["id"] ?? raw["message_id"])
        let roomId = nonEmptyString(raw["room_id"]) ?? fallbackRoomId
        let sender = raw["sender"] as? [String: Any] ?? [:]
        let author = raw["author"] as? [String: Any] ?? [:]
        let senderType = (nonEmptyString(sender["type"])
            ?? nonEmptyString(sender["kind"])
            ?? nonEmptyString(author["role"])
            ?? nonEmptyString(raw["sender_type"])
            ?? nonEmptyString(raw["role"])
            ?? "").lowercased()
        let senderId = stringValue(sender["id"] ?? sender["user_id"] ?? raw["account_user_id"] ?? "")
        let isBot = senderType == "bot"
            || senderType == "assistant"
            || senderType == "agent"
            || senderType == "dot"
            || senderType == "aeon"
            || senderId.hasPrefix("bot_")
            || senderId.hasPrefix("tbo_")
            || senderId.hasPrefix("aeon_")

        let contentObj = raw["content"] as? [String: Any]
        let text: String = {
            if let t = contentObj?["text"] as? String { return t }
            if let parts = contentObj?["parts"] as? [Any] {
                return parts.compactMap { $0 as? String }.joined(separator: "\n")
            }
            if let t = raw["text"] as? String { return t }
            if let t = raw["content"] as? String { return t }
            return ""
        }()

        let rawAttachments: [Any] = (contentObj?["attachments"] as? [Any])
            ?? (raw["attachments"] as? [Any])
            ?? []
        var attachments: [DotDirectAttachment] = []
        var seenKeys = Set<String>()
        for attAny in rawAttachments {
            guard let ao = attAny as? [String: Any] else { continue }
            let fileObj = ao["file"] as? [String: Any] ?? [:]
            let name = nonEmptyString(fileObj["name"])
                ?? nonEmptyString(ao["name"])
                ?? nonEmptyString(ao["file_name"])
            let rawMime = nonEmptyString(fileObj["mime_type"])
                ?? nonEmptyString(ao["mime_type"])
                ?? nonEmptyString(ao["content_type"])
            let fileId = nonEmptyString(ao["file_id"]) ?? nonEmptyString(fileObj["id"])
            let downloadUrl = nonEmptyString(fileObj["download_url"])
                ?? nonEmptyString(fileObj["url"])
                ?? nonEmptyString(ao["download_url"])
                ?? nonEmptyString(ao["url"])
            let attachmentId = stringValue(ao["attachment_id"] ?? fileObj["id"] ?? fileId ?? "")
            let dedupKey = fileId ?? (attachmentId.isEmpty ? nil : attachmentId) ?? downloadUrl ?? name ?? ""
            guard !dedupKey.isEmpty, seenKeys.insert(dedupKey).inserted else { continue }
            attachments.append(DotDirectAttachment(
                attachmentId: attachmentId.isEmpty ? dedupKey : attachmentId,
                type: nonEmptyString(ao["type"]) ?? "file",
                fileId: fileId,
                name: name,
                mimeType: inferMimeType(name: name, rawMime: rawMime),
                downloadUrl: downloadUrl
            ))
        }

        let meta = (raw["message_metadata"] as? [String: Any]) ?? (raw["metadata"] as? [String: Any]) ?? [:]
        let turnTrigger = nonEmptyString(meta["turn_trigger"])
        let createdAtMs = parseTimestampMs(raw["created_at"] ?? raw["created_at_ms"])

        return DotDirectRoomMessage(
            id: id,
            roomId: roomId,
            role: isBot ? "bot" : "user",
            text: text,
            createdAtMs: createdAtMs > 0 ? createdAtMs : Date().timeIntervalSince1970 * 1000,
            turnTrigger: turnTrigger,
            attachments: attachments
        )
    }

    public static func parseSSELine(_ line: String) -> [String: Any]? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload != "[DONE]",
              let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return nil
        }
        return obj
    }

    public static func normalizeCalpicoEvent(_ ev: [String: Any], roomId: String) -> DotCalpicoEvent? {
        let evType = stringValue(ev["type"])
        let payload = (ev["payload"] as? [String: Any]) ?? ev
        let evRoomId = nonEmptyString(payload["room_id"]) ?? nonEmptyString(ev["room_id"]) ?? roomId
        guard evRoomId == roomId else { return nil }

        if evType == "calpico-message-add" || evType == "calpico-message-update" {
            guard let rawMsg = payload["message"] as? [String: Any] else { return nil }
            let message = parseRoomMessage(rawMsg, fallbackRoomId: evRoomId)
            guard !message.id.isEmpty,
                  message.roomId == roomId,
                  message.role == "bot",
                  (!message.text.isEmpty || !message.attachments.isEmpty) else {
                return nil
            }
            return .message(message)
        }
        if evType == "calpico-is-responding-heartbeat" {
            let busy = boolValue(payload["typing"])
            return .activity(
                code: busy ? "thinking" : "idle",
                text: busy ? "Dot is responding…" : nil,
                busy: busy
            )
        }
        if evType == "calpico-room-live" || evType == "calpico-room-live-state" {
            let threads = payload["threads"] as? [Any] ?? []
            let first = threads.first as? [String: Any]
            let activity = first?["activity_status"] as? [String: Any]
            let statusType = stringValue(activity?["status_type"]).lowercased()
            let turnStatus = stringValue(first?["turn_status"])
            let busy = turnStatus == "in_progress" || (!statusType.isEmpty && statusType != "ready")
            let label = nonEmptyString(activity?["status_label"]) ?? nonEmptyString(first?["summary"]) ?? "Thinking…"
            return .activity(
                code: busy ? (statusType.isEmpty ? "thinking" : statusType) : "idle",
                text: busy ? label : nil,
                busy: busy
            )
        }
        return nil
    }

    public static func isAckMessage(_ msg: DotDirectRoomMessage) -> Bool {
        if msg.attachments.contains(where: { $0.type == "file" || $0.downloadUrl != nil || $0.fileId != nil }) {
            return false
        }
        if msg.turnTrigger == "aeon_transplant" { return true }
        if msg.text.count < 260 {
            let pattern = #"做好后|发给你|稍等|正在|马上|开始|我现在就|我会创建|先帮你|我去|为你生成|我先|请稍候|继续处理|I'll|I will|working on|one moment|let me"#
            if msg.text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        }
        return false
    }

    /// Filters new bot replies arriving after a user send (used for both SSE and poll reconcile).
    public static func matchNewRoomReplies(
        messages: [DotDirectRoomMessage],
        beforeIds: Set<String>,
        sentId: String,
        sentCreatedAtMs: Double
    ) -> [DotDirectRoomMessage] {
        messages.filter { msg in
            guard msg.role == "bot" else { return false }
            guard !msg.text.isEmpty || !msg.attachments.isEmpty else { return false }
            if beforeIds.contains(msg.id) || msg.id == sentId { return false }
            if msg.createdAtMs < sentCreatedAtMs - 5_000 { return false }
            return true
        }
    }

    public static func toSyncedMessages(
        roomMessages: [DotDirectRoomMessage],
        botId: String,
        accountId: String
    ) -> [SyncedMessage] {
        roomMessages.compactMap { m in
            let media = attachmentsToMediaParts(m.attachments)
            guard !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !media.isEmpty else {
                return nil
            }
            let cleanId = cleanMessageId(m.id)
            return SyncedMessage(
                id: m.role == "user" ? "dot_u_\(cleanId)" : "dot_\(cleanId)",
                botId: botId,
                accountId: accountId,
                role: m.role,
                text: m.text,
                createdAt: m.createdAtMs,
                delivery: m.role == "user" ? "sent" : nil,
                media: media.isEmpty ? nil : media
            )
        }
    }

    public static func attachmentsToMediaParts(_ attachments: [DotDirectAttachment]) -> [SyncedMediaPart] {
        var out: [SyncedMediaPart] = []
        for att in attachments {
            if att.type == "widget" { continue }
            guard att.downloadUrl != nil || att.fileId != nil || att.name != nil else { continue }
            let name = att.name ?? att.fileId ?? att.attachmentId
            let mime = inferMimeType(name: name, rawMime: att.mimeType)
            let isImage = mime.hasPrefix("image/")
                || name.range(of: #"\.(?:png|jpe?g|gif|webp|svg)$"#, options: [.regularExpression, .caseInsensitive]) != nil
            let path: String = {
                if let url = att.downloadUrl, !url.isEmpty { return url }
                if let fid = att.fileId, !fid.isEmpty { return "dotfile://\(fid)" }
                return "dotfile://\(att.attachmentId)"
            }()
            out.append(SyncedMediaPart(
                kind: isImage ? "image" : "file",
                path: path,
                name: name,
                mimeType: mime
            ))
        }
        return out
    }

    // MARK: - Codex App-Server JSON-RPC Helpers

    public static func buildTurnStartParams(
        threadId: String,
        text: String,
        model: String,
        effort: String = "medium"
    ) -> [String: Any] {
        let inputItem: [String: Any] = ["type": "text", "text": text]
        return [
            "threadId": threadId,
            "input": [inputItem],
            "model": model,
            "effort": effort,
            "serviceTier": "fast"
        ]
    }

    public static func appServerSubprotocols(accessToken: String) -> [String] {
        ["codex-app-server", "codex-client.browser", "openai-bearer.\(accessToken)"]
    }

    /// Parses messages from Codex App-Server `thread/read` response for pull-to-refresh reconcile.
    public static func parseNativeThreadMessages(
        from raw: Any,
        botId: String,
        accountId: String
    ) -> [SyncedMessage] {
        guard let root = raw as? [String: Any] else { return [] }
        let thread = (root["thread"] as? [String: Any]) ?? root
        let turns = (thread["turns"] as? [Any]) ?? []
        var out: [SyncedMessage] = []
        var seq: Double = 0
        let nowMs = Date().timeIntervalSince1970 * 1000
        for turnAny in turns {
            guard let turn = turnAny as? [String: Any],
                  let items = turn["items"] as? [Any] else { continue }
            for itemAny in items {
                guard let item = itemAny as? [String: Any] else { continue }
                let itemType = stringValue(item["type"])
                let itemId = nonEmptyString(item["id"]) ?? "turn_\(Int(seq))"
                seq += 1
                let ts = parseTimestampMs(item["createdAt"] ?? item["created_at"])
                let createdAt = ts > 0 ? ts : (nowMs - 10_000 + seq)

                if itemType == "userMessage" {
                    let content = item["content"] as? [Any] ?? []
                    let text = content.compactMap { ($0 as? [String: Any])?["text"] as? String }.joined(separator: "\n")
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        out.append(SyncedMessage(
                            id: "dot_u_\(itemId)",
                            botId: botId,
                            accountId: accountId,
                            role: "user",
                            text: text,
                            createdAt: createdAt,
                            delivery: "sent"
                        ))
                    }
                } else if itemType == "agentMessage" {
                    let text = (item["text"] as? String) ?? ""
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        out.append(SyncedMessage(
                            id: "dot_\(itemId)",
                            botId: botId,
                            accountId: accountId,
                            role: "bot",
                            text: text,
                            createdAt: createdAt
                        ))
                    }
                }
            }
        }
        return out
    }

    // MARK: - Primitive Helpers

    public static func cleanMessageId(_ id: String) -> String {
        var result = id
        while result.hasPrefix("dot_u_") || result.hasPrefix("dot_") {
            if result.hasPrefix("dot_u_") {
                result = String(result.dropFirst(6))
            } else if result.hasPrefix("dot_") {
                result = String(result.dropFirst(4))
            }
        }
        return result.isEmpty ? id : result
    }

    public static func inferMimeType(name: String?, rawMime: String?) -> String {
        if let rawMime, !rawMime.isEmpty, rawMime != "application/octet-stream" {
            return rawMime
        }
        let lower = (name ?? "").lowercased()
        if lower.hasSuffix(".png") { return "image/png" }
        if lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") { return "image/jpeg" }
        if lower.hasSuffix(".webp") { return "image/webp" }
        if lower.hasSuffix(".gif") { return "image/gif" }
        if lower.hasSuffix(".svg") { return "image/svg+xml" }
        if lower.hasSuffix(".pdf") { return "application/pdf" }
        if lower.hasSuffix(".txt") || lower.hasSuffix(".md") { return "text/plain" }
        if lower.hasSuffix(".json") { return "application/json" }
        return rawMime ?? "application/octet-stream"
    }

    private static func stringValue(_ raw: Any?) -> String {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return ""
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let s = raw as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func boolValue(_ raw: Any?) -> Bool {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        return false
    }

    private static func parseTimestampMs(_ raw: Any?) -> Double {
        if let n = raw as? NSNumber {
            let v = n.doubleValue
            if v > 0 { return v > 1e12 ? floor(v) : floor(v * 1000) }
        }
        if let s = raw as? String, !s.isEmpty {
            let isoFrac = ISO8601DateFormatter()
            isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = isoFrac.date(from: s) {
                return date.timeIntervalSince1970 * 1000
            }
            let iso = ISO8601DateFormatter()
            if let date = iso.date(from: s) {
                return date.timeIntervalSince1970 * 1000
            }
            if let num = Double(s), num > 0 {
                return num > 1e12 ? floor(num) : floor(num * 1000)
            }
        }
        return 0
    }
}

// MARK: - Codex App-Server Native Turn Accumulator

/// Stateful accumulator for Codex App-Server WebSocket JSON-RPC turn notifications.
public final class DotNativeStreamAccumulator {
    public let threadId: String
    public private(set) var remoteTurnId: String?
    public private(set) var messageId: String
    public private(set) var text: String = ""
    public private(set) var thought: String = ""
    private var toolsOrder: [String] = []
    private var toolsById: [String: SyncedToolCall] = [:]
    public private(set) var isCompleted = false

    public init(threadId: String, initialMessageId: String = "dot_native_\(UUID().uuidString.prefix(12))") {
        self.threadId = threadId
        self.messageId = initialMessageId
    }

    public enum EventOutcome {
        case ignored
        case update(DotNativeTurnUpdate)
        case failed(String)
    }

    public func push(method: String, params: [String: Any]) -> EventOutcome {
        if let evThread = params["threadId"] as? String, evThread != threadId {
            return .ignored
        }
        let turnObj = params["turn"] as? [String: Any]
        let evTurnId = (params["turnId"] as? String) ?? (turnObj?["id"] as? String)
        if let remoteTurnId, let evTurnId, evTurnId != remoteTurnId {
            return .ignored
        }

        if method == "error" {
            let willRetry = (params["willRetry"] as? Bool) ?? false
            if !willRetry {
                let errObj = params["error"] as? [String: Any]
                let msg = (errObj?["message"] as? String) ?? (params["message"] as? String) ?? "Dot native turn failed"
                return .failed(msg)
            }
            return .ignored
        }

        if method == "turn/started" {
            if let tid = turnObj?["id"] as? String, !tid.isEmpty {
                remoteTurnId = tid
            }
            return .update(makeSnapshot(done: false))
        }

        if method == "item/started" {
            guard let item = params["item"] as? [String: Any] else { return .ignored }
            let itemType = (item["type"] as? String) ?? ""
            let itemId = (item["id"] as? String) ?? UUID().uuidString
            if itemType == "agentMessage" {
                messageId = "dot_\(itemId)"
                return .update(makeSnapshot(done: false))
            } else if itemType == "reasoning" {
                upsertThinkingTool(status: "running")
                return .update(makeSnapshot(done: false))
            } else if itemType != "userMessage" {
                let toolName = (item["tool"] as? String) ?? (item["command"] as? String) ?? itemType
                let summary = item["command"] as? String
                upsertTool(SyncedToolCall(id: itemId, name: toolName, status: "running", summary: summary))
                return .update(makeSnapshot(done: false))
            }
            return .ignored
        }

        if method == "item/reasoning/delta" || method == "item/reasoning/summaryTextDelta" {
            if let delta = params["delta"] as? String, !delta.isEmpty {
                thought += delta
                upsertThinkingTool(status: "running")
                return .update(makeSnapshot(done: false))
            }
            return .ignored
        }

        if method == "item/agentMessage/delta" {
            if let delta = params["delta"] as? String, !delta.isEmpty {
                text += delta
                return .update(makeSnapshot(done: false))
            }
            return .ignored
        }

        if method == "item/completed" {
            guard let item = params["item"] as? [String: Any] else { return .ignored }
            let itemType = (item["type"] as? String) ?? ""
            let itemId = (item["id"] as? String) ?? ""
            if itemType == "agentMessage" {
                if let finalText = item["text"] as? String, finalText.count >= text.count {
                    text = finalText
                }
                return .update(makeSnapshot(done: false))
            } else if itemType == "reasoning" {
                if let summary = item["summary"] as? [String], !summary.isEmpty, thought.isEmpty {
                    thought = summary.joined(separator: "\n")
                }
                upsertThinkingTool(status: "completed")
                return .update(makeSnapshot(done: false))
            } else if !itemId.isEmpty, var prev = toolsById[itemId] {
                prev.status = "completed"
                toolsById[itemId] = prev
                return .update(makeSnapshot(done: false))
            }
            return .ignored
        }

        if method == "turn/completed" {
            let status = (turnObj?["status"] as? String) ?? (params["status"] as? String) ?? ""
            if status == "failed" {
                let errObj = (turnObj?["error"] as? [String: Any]) ?? (params["error"] as? [String: Any])
                let msg = (errObj?["message"] as? String) ?? "Dot turn failed"
                return .failed(msg)
            }
            if !thought.isEmpty {
                upsertThinkingTool(status: "completed")
            }
            for id in toolsOrder {
                if var t = toolsById[id], t.status == "running" {
                    t.status = "completed"
                    toolsById[id] = t
                }
            }
            isCompleted = true
            return .update(makeSnapshot(done: true))
        }

        return .ignored
    }

    private func upsertThinkingTool(status: String) {
        let tid = "\(messageId)_thinking"
        let trimmedThought = thought.trimmingCharacters(in: .whitespacesAndNewlines)
        upsertTool(SyncedToolCall(
            id: tid,
            name: "Thinking",
            status: status,
            summary: trimmedThought.isEmpty ? nil : trimmedThought
        ))
    }

    private func upsertTool(_ tool: SyncedToolCall) {
        if toolsById[tool.id] == nil {
            toolsOrder.append(tool.id)
        }
        toolsById[tool.id] = tool
    }

    public func makeSnapshot(done: Bool) -> DotNativeTurnUpdate {
        let orderedTools = toolsOrder.compactMap { toolsById[$0] }
        let trimmedThought = thought.trimmingCharacters(in: .whitespacesAndNewlines)
        return DotNativeTurnUpdate(
            messageId: messageId,
            threadId: threadId,
            text: text,
            thought: trimmedThought.isEmpty ? nil : trimmedThought,
            tools: orderedTools,
            done: done
        )
    }
}
