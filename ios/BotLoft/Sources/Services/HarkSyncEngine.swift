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

        // Search by Unicode scalar: Swift treats "\r\n" as one Character, so a Character search
        // for "\n" never matches CRLF line endings.
        while let nl = chunk.unicodeScalars[start...].firstIndex(of: "\n") {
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
            start = chunk.unicodeScalars.index(after: nl)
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
    /// (top-level or nested under `data`/`result`/`message`/`response`) rather than echoing
    /// the client's UUID.
    public static func parse(
        responseJSON: Any?,
        clientIdempotencyKey: String,
        clientResponseMessageId: String
    ) -> HarkSendAck {
        let root = responseJSON as? [String: Any]
        let nestedData = (root?["data"] as? [String: Any]) ?? (root?["result"] as? [String: Any])
        let messageObj = (root?["message"] as? [String: Any]) ?? (nestedData?["message"] as? [String: Any])
        let responseObj = (root?["response"] as? [String: Any]) ?? (nestedData?["response"] as? [String: Any])

        let userMessageId =
            firstNonEmptyString(root, keys: ["messageId", "message_id", "userMessageId", "user_message_id"]) ??
            firstNonEmptyString(nestedData, keys: ["messageId", "message_id", "userMessageId", "user_message_id"]) ??
            firstNonEmptyString(messageObj, keys: ["id", "messageId", "message_id"]) ??
            firstNonEmptyString(root, keys: ["id"]) ??
            firstNonEmptyString(nestedData, keys: ["id"])

        let serverResponseId =
            firstNonEmptyString(root, keys: [
                "responseMessageId", "response_message_id",
                "assistantMessageId", "assistant_message_id",
                "replyMessageId", "reply_message_id"
            ]) ??
            firstNonEmptyString(nestedData, keys: [
                "responseMessageId", "response_message_id",
                "assistantMessageId", "assistant_message_id",
                "replyMessageId", "reply_message_id"
            ]) ??
            firstNonEmptyString(responseObj, keys: ["id", "messageId", "message_id"])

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

/// An image or file listed on a Hark message (in its artifacts or attachments), before it
/// is downloaded. Field names and the rules for picking a link and a kind follow
/// ldjx7/multi-agent-account-manager protocol_hark.rs (Apache-2.0).
public struct HarkMediaItem: Equatable, Sendable {
    public let url: String?
    public let storageKey: String?
    public let previewUrl: String?
    public let mimeType: String?
    public let name: String?

    public init(
        url: String? = nil,
        storageKey: String? = nil,
        previewUrl: String? = nil,
        mimeType: String? = nil,
        name: String? = nil
    ) {
        self.url = url
        self.storageKey = storageKey
        self.previewUrl = previewUrl
        self.mimeType = mimeType
        self.name = name
    }

    public static func parseList(_ raw: Any?) -> [HarkMediaItem] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap(parse)
    }

    static func parse(_ raw: [String: Any]) -> HarkMediaItem? {
        let item = HarkMediaItem(
            url: firstNonEmptyString(raw, keys: ["downloadUrl", "url"]),
            storageKey: firstNonEmptyString(raw, keys: ["s3Key", "s3_key"]),
            previewUrl: firstNonEmptyString(raw, keys: ["previewUrl", "preview_url"]),
            mimeType: firstNonEmptyString(raw, keys: ["mediaType", "mimeType", "contentType", "mime_type"]),
            name: firstNonEmptyString(raw, keys: ["name", "filename", "path"])
        )
        if item.url == nil, item.storageKey == nil, item.previewUrl == nil { return nil }
        return item
    }

    /// The given name, else the last path component of the storage key.
    public var displayName: String? {
        if let name { return name }
        guard let last = storageKey?.split(separator: "/").last else { return nil }
        return String(last)
    }

    /// "image", "video" or "file", from the MIME type, else from the file extension.
    public var kind: String {
        let lowerMime = mimeType?.lowercased()
        if let lowerMime {
            if lowerMime.hasPrefix("image/") { return "image" }
            if lowerMime.hasPrefix("video/") { return "video" }
        }
        let hint = (displayName ?? url ?? "").lowercased()
        if [".png", ".jpg", ".jpeg", ".webp", ".gif"].contains(where: { hint.hasSuffix($0) }) { return "image" }
        if [".mp4", ".webm", ".mov"].contains(where: { hint.hasSuffix($0) }) { return "video" }
        // A stored file with neither a type nor a known document extension is a generated image.
        if storageKey != nil, lowerMime == nil {
            let documentExtensions = [
                ".pdf", ".txt", ".md", ".csv", ".json", ".zip", ".doc", ".docx", ".xls", ".xlsx",
                ".mp3", ".wav", ".ogg", ".m4a", ".aac", ".flac",
                ".ppt", ".pptx", ".rtf", ".epub", ".html", ".htm", ".xml", ".yaml", ".yml", ".log",
                ".ipa", ".apk", ".dmg", ".exe", ".tar", ".gz", ".tgz", ".7z", ".rar",
                ".swift", ".py", ".js", ".ts", ".sh", ".svg"
            ]
            if !documentExtensions.contains(where: { hint.hasSuffix($0) }) { return "image" }
        }
        return "file"
    }

    /// A name the file can be saved under: the last path component of the given name, the
    /// storage key or the link, without characters a file name cannot hold.
    public var fileName: String {
        let candidates: [String?] = [name, storageKey, url.flatMap { URL(string: $0)?.path }]
        for candidate in candidates {
            guard let candidate else { continue }
            let last = candidate
                .replacingOccurrences(of: "\\", with: "/")
                .split(separator: "/")
                .last
                .map(String.init) ?? ""
            let cleaned = HarkFileReference.sanitizedFileName(last)
            if !cleaned.isEmpty { return cleaned }
        }
        return "file"
    }

    /// File cards for everything in a reply that is not an image. Building them needs no
    /// network: the file itself is downloaded when its card is opened.
    public static func fileParts(from items: [HarkMediaItem], limit: Int = 12) -> [SyncedMediaPart] {
        var parts: [SyncedMediaPart] = []
        var seen = Set<String>()
        for item in items where item.kind != "image" {
            if parts.count >= limit { break }
            guard let reference = HarkFileReference(item: item),
                  seen.insert(reference.path).inserted else { continue }
            parts.append(SyncedMediaPart(
                kind: "file",
                path: reference.path,
                name: item.fileName,
                mimeType: item.mimeType
            ))
        }
        return parts
    }

    /// Identifies the file so one listed twice is shown once.
    public func dedupKey(link: String) -> String {
        storageKey.map { "s3:" + $0 } ?? "url:" + link
    }

    /// Absolute link to download from: the item's own link, else the presigned link for its
    /// storage key, else an absolute preview link. Relative links belong to app.hark.com.
    public func downloadLink(presigned: [String: String]) -> String? {
        func isAbsolute(_ link: String) -> Bool {
            link.hasPrefix("https://") || link.hasPrefix("http://") || link.hasPrefix("data:")
        }
        let raw: String
        if let url {
            raw = url
        } else if let storageKey, let signed = presigned[storageKey] {
            raw = signed
        } else if let previewUrl, isAbsolute(previewUrl) {
            raw = previewUrl
        } else {
            return nil
        }
        if isAbsolute(raw) { return raw }
        return HarkDirectAuth.origin + (raw.hasPrefix("/") ? raw : "/" + raw)
    }
}

/// Where a file from a Hark reply can be downloaded from. It is kept as the path of a file
/// part, so the file is fetched only when the user opens its card.
public struct HarkFileReference: Equatable, Sendable {
    public static let scheme = "hark-file"

    public let url: String?
    public let storageKey: String?

    public init?(url: String?, storageKey: String?) {
        guard url != nil || storageKey != nil else { return nil }
        self.url = url
        self.storageKey = storageKey
    }

    public init?(item: HarkMediaItem) {
        self.init(url: item.url, storageKey: item.storageKey)
    }

    /// Reads a reference back from the path of a file part.
    public init?(path: String) {
        guard Self.isReference(path), let components = URLComponents(string: path) else { return nil }
        let queryItems = components.queryItems ?? []
        func value(_ name: String) -> String? {
            guard let found = queryItems.first(where: { $0.name == name })?.value, !found.isEmpty else {
                return nil
            }
            return found
        }
        self.init(url: value("url"), storageKey: value("key"))
    }

    public var path: String {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "reply"
        var queryItems: [URLQueryItem] = []
        if let url { queryItems.append(URLQueryItem(name: "url", value: url)) }
        if let storageKey { queryItems.append(URLQueryItem(name: "key", value: storageKey)) }
        components.queryItems = queryItems
        return components.string ?? "\(Self.scheme)://reply"
    }

    public static func isReference(_ path: String) -> Bool {
        path.hasPrefix(scheme + "://")
    }

    /// The listing to resolve a download link from.
    public var mediaItem: HarkMediaItem {
        HarkMediaItem(url: url, storageKey: storageKey)
    }

    /// Drops what a file name cannot hold and keeps it to a sensible length.
    public static func sanitizedFileName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        var cleaned = raw.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        guard cleaned.count > 120 else { return cleaned }
        let fileExtension = (cleaned as NSString).pathExtension
        guard !fileExtension.isEmpty, fileExtension.count < 20 else { return String(cleaned.prefix(120)) }
        return String(cleaned.prefix(120 - fileExtension.count - 1)) + "." + fileExtension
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
    public var artifacts: [HarkMediaItem]
    public var attachments: [HarkMediaItem]

    /// Everything the message carries besides its text: generated files first, then attachments.
    public var mediaItems: [HarkMediaItem] { artifacts + attachments }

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
        toolCalls: [HarkToolCall] = [],
        artifacts: [HarkMediaItem] = [],
        attachments: [HarkMediaItem] = []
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
        self.artifacts = artifacts
        self.attachments = attachments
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
        if !artifacts.isEmpty || !attachments.isEmpty { return true }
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
               let msgMap = payload["messages"] as? [String: Any] {
                let log = payload["log"] as? [Any] ?? []
                for entry in log {
                    let id: String?
                    if let s = entry as? String {
                        id = nonEmptyString(s)
                    } else if let obj = entry as? [String: Any] {
                        id = nonEmptyString(obj["id"])
                    } else {
                        id = nil
                    }
                    guard let id, let rawMsg = msgMap[id] as? [String: Any] else { continue }
                    messages[id] = Self.normalizeSyncMessage(id: id, raw: rawMsg)
                    if !order.contains(id) {
                        order.append(id)
                    }
                }
                for (id, rawVal) in msgMap where messages[id] == nil {
                    guard let rawMsg = rawVal as? [String: Any] else { continue }
                    messages[id] = Self.normalizeSyncMessage(id: id, raw: rawMsg)
                    order.append(id)
                }
            } else {
                for msg in Self.extractMessages(from: payload) {
                    messages[msg.id] = msg
                    if !order.contains(msg.id) {
                        order.append(msg.id)
                    }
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
                    let entryKind = (patch["entry"] as? String ?? "message").lowercased()
                    guard entryKind != "window" && entryKind != "ask" else { continue }
                    guard let id = firstNonEmptyString(patch, keys: ["id", "messageId"]) else { continue }
                    let val = patch["value"] as? [String: Any] ?? [:]
                    messages[id] = Self.normalizeSyncMessage(id: id, raw: val)
                    if !order.contains(id) {
                        order.append(id)
                    }
                    changed = true

                case "message_update":
                    guard let id = firstNonEmptyString(patch, keys: ["id", "messageId"]) else { continue }
                    let fields = patch["fields"] as? [String: Any] ?? [:]
                    if var existing = messages[id] {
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
                        let nextStreaming: Bool?
                        if let isStreaming = fields["isStreaming"] as? Bool {
                            nextStreaming = isStreaming
                        } else if terminalJob != nil {
                            nextStreaming = false
                        } else {
                            nextStreaming = existing.isStreaming
                        }
                        existing.isStreaming = nextStreaming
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
                        if !patched.toolCalls.isEmpty {
                            existing.toolCalls = patched.toolCalls
                        }
                        if fields["artifacts"] is [Any] {
                            existing.artifacts = patched.artifacts
                        }
                        if fields["attachments"] is [Any] {
                            existing.attachments = patched.attachments
                        }
                        if nextStreaming == false {
                            existing.thought = nil
                            existing.narration = nil
                        }
                        messages[id] = existing
                        let hasContentOrStateField = fields.keys.contains { $0 != "narration" && $0 != "thought" }
                        if hasContentOrStateField {
                            changed = true
                        } else {
                            activityChanged = true
                        }
                    } else {
                        // Mirror desktop harkClient.ts: upsert if message_update arrives before entry_add.
                        messages[id] = Self.normalizeSyncMessage(id: id, raw: fields)
                        if !order.contains(id) {
                            order.append(id)
                        }
                        changed = true
                    }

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
        // A reply can be an image with no text at all.
        let hasContent = !msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !msg.mediaItems.isEmpty
        let allToolsSettled = !msg.toolCalls.isEmpty && msg.toolCalls.allSatisfy { tc in
            let lower = tc.status.lowercased()
            return !["running", "pending", "active", "started", "waiting_for_input", "awaiting_input"].contains(lower)
        }
        if hasContent || allToolsSettled {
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
            toolCalls: toolCalls,
            artifacts: HarkMediaItem.parseList(raw["artifacts"]),
            attachments: HarkMediaItem.parseList(raw["attachments"])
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
/// `responseMessageId` UUID, assigns a server-generated ID, or emits a mismatched/missing
/// `triggeredByMessageId`.
public struct HarkReplyMatcher: Sendable {
    public private(set) var targetId: String?
    public let userMessageId: String?
    public let idempotencyKey: String?
    public let serverAssignedResponseId: Bool
    public let afterMessageIds: Set<String>
    public let hasAfterBaseline: Bool

    public init(
        responseMessageId: String?,
        userMessageId: String?,
        afterMessageIds: Set<String>,
        hasAfterBaseline: Bool = true,
        idempotencyKey: String? = nil,
        serverAssignedResponseId: Bool = false
    ) {
        self.targetId = responseMessageId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? responseMessageId
            : nil
        self.userMessageId = userMessageId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? userMessageId
            : nil
        self.idempotencyKey = idempotencyKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? idempotencyKey
            : nil
        self.serverAssignedResponseId = serverAssignedResponseId
        self.afterMessageIds = Self.normalizeBaselineIds(afterMessageIds)
        self.hasAfterBaseline = hasAfterBaseline
    }

    /// Expands baseline IDs so desktop-prefixed `hark_<id>` entries also match raw Hark `<id>`.
    public static func normalizeBaselineIds(_ rawIds: Set<String>) -> Set<String> {
        var expanded = Set<String>()
        for raw in rawIds {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("ios_msg_") else { continue }
            expanded.insert(trimmed)
            if trimmed.hasPrefix("hark_") {
                let stripped = String(trimmed.dropFirst(5))
                if !stripped.isEmpty { expanded.insert(stripped) }
            }
        }
        return expanded
    }

    public mutating func resolveTargetId(in state: HarkConversationSyncState) -> String? {
        if let targetId,
           !afterMessageIds.contains(targetId),
           let existing = state.messages[targetId],
           existing.isAssistantRole {
            if serverAssignedResponseId || existing.hasPayloadOrActivity {
                return targetId
            }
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

        // Priority 2: Anchor on the sent user message in `state.order` (via `userMessageId` or `idempotencyKey`).
        let userIdx: Int? = {
            if let userMessageId, let idx = state.order.lastIndex(of: userMessageId) {
                return idx
            }
            if let idempotencyKey, let idx = state.order.lastIndex(of: idempotencyKey) {
                return idx
            }
            return nil
        }()

        if let userIdx {
            let nextIdx = state.order.index(after: userIdx)
            // Limit scan to messages after our user message and before any later user message.
            var turnCandidates: [String] = []
            for candidateId in state.order[nextIdx...] {
                if let msg = state.messages[candidateId], msg.role.lowercased() == "user" {
                    break
                }
                turnCandidates.append(candidateId)
            }

            // 2a: First assistant message after the user message whose triggeredByMessageId is absent or matches.
            if let matchedId = turnCandidates.first(where: { candidateId in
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

            // 2b: Fallback when `triggeredByMessageId` doesn't match (e.g. server used internal ID):
            // pick the first eligible assistant message right after our user message as long as
            // it wasn't triggered by an older baseline message.
            if let fallbackId = turnCandidates.first(where: { candidateId in
                guard let msg = assistantCandidate(candidateId) else { return false }
                if let triggered = msg.triggeredByMessageId,
                   !triggered.isEmpty,
                   triggered != userMessageId,
                   afterMessageIds.contains(triggered) {
                    return false
                }
                return true
            }) {
                targetId = fallbackId
                return fallbackId
            }
            return targetId
        }

        // Priority 3: User message hasn't appeared in `state.order` yet (or ID wasn't echoed).
        // Fall back to any brand-new assistant message not in `afterMessageIds` and not linked to an older turn.
        if targetId == nil || hasAfterBaseline {
            if let matchedId = state.order.reversed().first(where: { candidateId in
                guard let msg = assistantCandidate(candidateId) else { return false }
                if let triggered = msg.triggeredByMessageId, !triggered.isEmpty {
                    if let userMessageId, triggered == userMessageId { return true }
                    if afterMessageIds.contains(triggered) { return false }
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

// MARK: - Conversation ID & Hark Projects Parsing

public func harkConversationId(from payload: Any?, allowMain: Bool = true) -> String? {
    guard let root = payload as? [String: Any] else { return nil }
    let conv = root["conversation"] as? [String: Any]
    if !allowMain && (root["conversationId"] != nil || root["conversation_id"] != nil || conv != nil) {
        return firstNonEmptyString(root, keys: ["conversationId", "conversation_id"])
            ?? nonEmptyString(conv?["id"])
    }
    if let id = firstNonEmptyString(root, keys: ["conversationId", "conversation_id"]) {
        return id
    }
    if let id = nonEmptyString(conv?["id"]) {
        return id
    }
    if let id = nonEmptyString(root["id"]) {
        return id
    }
    if allowMain, let main = root["main"] as? [String: Any],
       let id = nonEmptyString(main["id"]) {
        return id
    }
    return nil
}

/// Parses `GET /api/conversations` response into `[SyncedHarkProject]`,
/// mirroring `harkProjects()` in `src/shared/harkProjects.ts`.
public func parseHarkProjects(from payload: Any?) throws -> [SyncedHarkProject] {
    let rows: [Any]
    if let arr = payload as? [Any] {
        rows = arr
    } else if let obj = payload as? [String: Any], let arr = obj["conversations"] as? [Any] {
        rows = arr
    } else {
        throw HarkDirectError.invalidResponse
    }

    return rows.compactMap { item in
        guard let row = item as? [String: Any],
              let id = nonEmptyString(row["id"]) else { return nil }
        let rawTitle = row["title"]
        let isMain = (rawTitle == nil) || (rawTitle is NSNull)
        let title = nonEmptyString(rawTitle) ?? "主会话"
        let archivedRaw = row["archivedAt"]
        let isArchived = (archivedRaw != nil) && !(archivedRaw is NSNull)
        return SyncedHarkProject(
            id: id,
            title: title,
            main: isMain,
            archived: isArchived
        )
    }
}

/// Builds the exact body required by `POST /api/conversations` (`autoTitle` + `timezone`),
/// mirroring `harkCreateProjectBody()` in `src/shared/harkProjects.ts`.
public func buildHarkCreateProjectBody(title: String?, timezone: String) -> [String: Any] {
    let trimmed = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return [
        "title": trimmed.isEmpty ? "新项目" : trimmed,
        "timezone": timezone,
        "autoTitle": trimmed.isEmpty
    ]
}

public struct HarkPendingProject: Equatable, Sendable {
    public let id: String
    public let title: String
    public let createdAt: TimeInterval

    public init(id: String, title: String, createdAt: TimeInterval = Date().timeIntervalSince1970) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
    }
}

public enum HarkProjectsMerge {
    public static let pendingTTLSeconds: TimeInterval = 120

    public static func merge(
        rows: [SyncedHarkProject],
        pending: [HarkPendingProject],
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [SyncedHarkProject] {
        let known = Set(rows.map(\.id))
        let extra = pending
            .filter { !known.contains($0.id) && (now - $0.createdAt) < pendingTTLSeconds }
            .map { SyncedHarkProject(id: $0.id, title: $0.title, main: false, archived: false) }
        guard !extra.isEmpty else { return rows }
        if let mainIndex = rows.firstIndex(where: \.isMain) {
            var out = Array(rows[...mainIndex])
            out.append(contentsOf: extra)
            out.append(contentsOf: rows[rows.index(after: mainIndex)...])
            return out
        }
        return extra + rows
    }

    public static func prune(
        rows: [SyncedHarkProject],
        pending: [HarkPendingProject],
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [HarkPendingProject] {
        let known = Set(rows.map(\.id))
        return pending.filter { !known.contains($0.id) && (now - $0.createdAt) < pendingTTLSeconds }
    }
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
