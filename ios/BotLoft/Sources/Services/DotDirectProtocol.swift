// Portions derived from ldjx7/multi-agent-account-manager (Copyright 2026 ldjx7),
// licensed under the Apache License, Version 2.0.
// Source: https://github.com/ldjx7/multi-agent-account-manager (src-tauri/src/protocol_dot.rs)

import Foundation

/// A Dot Orbit profile (`/backend-api/tbo`), each bound to a Calpico messaging room and root thread.
public struct DotDirectProfile: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let messagingRoomId: String
    public let activeRootThreadId: String
    public let aeonKind: String?
    public let status: String
    public let isPrimary: Bool
    public let isPaused: Bool
    public let avatarUrl: String?

    public init(
        id: String,
        displayName: String,
        messagingRoomId: String,
        activeRootThreadId: String = "",
        aeonKind: String? = nil,
        status: String = "active",
        isPrimary: Bool = false,
        isPaused: Bool = false,
        avatarUrl: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.messagingRoomId = messagingRoomId
        self.activeRootThreadId = activeRootThreadId
        self.aeonKind = aeonKind
        self.status = status
        self.isPrimary = isPrimary
        self.isPaused = isPaused
        self.avatarUrl = avatarUrl
    }
}

/// Rate-limit window returned by `GET /backend-api/wham/usage`.
public struct DotQuotaWindow: Codable, Equatable, Sendable {
    public let usedPercent: Int
    public let windowSeconds: Int?
    public let resetAfterSeconds: Int?
    public let resetAt: Int?
    public let label: String
    public let shortLabel: String
    public let resetText: String?

    public init(
        usedPercent: Int,
        windowSeconds: Int? = nil,
        resetAfterSeconds: Int? = nil,
        resetAt: Int? = nil,
        label: String,
        shortLabel: String,
        resetText: String? = nil
    ) {
        self.usedPercent = usedPercent
        self.windowSeconds = windowSeconds
        self.resetAfterSeconds = resetAfterSeconds
        self.resetAt = resetAt
        self.label = label
        self.shortLabel = shortLabel
        self.resetText = resetText
    }
}

/// Parsed ChatGPT Dot quota snapshot from `GET /backend-api/wham/usage`.
public struct DotQuotaSnapshot: Codable, Equatable, Sendable {
    public let planType: String?
    public let planPretty: String?
    public let primaryWindow: DotQuotaWindow?
    public let secondaryWindow: DotQuotaWindow?
    public let bucketBlocked: Bool
    public let creditsUnlimited: Bool
    public let hasCredits: Bool
    public let creditsBalance: String?
    public let summary: String?
    public let remainingPercent: Int?
    public let fetchedAt: Double

    public init(
        planType: String? = nil,
        planPretty: String? = nil,
        primaryWindow: DotQuotaWindow? = nil,
        secondaryWindow: DotQuotaWindow? = nil,
        bucketBlocked: Bool = false,
        creditsUnlimited: Bool = false,
        hasCredits: Bool = false,
        creditsBalance: String? = nil,
        summary: String? = nil,
        remainingPercent: Int? = nil,
        fetchedAt: Double = Date().timeIntervalSince1970
    ) {
        self.planType = planType
        self.planPretty = planPretty
        self.primaryWindow = primaryWindow
        self.secondaryWindow = secondaryWindow
        self.bucketBlocked = bucketBlocked
        self.creditsUnlimited = creditsUnlimited
        self.hasCredits = hasCredits
        self.creditsBalance = creditsBalance
        self.summary = summary
        self.remainingPercent = remainingPercent
        self.fetchedAt = fetchedAt
    }

    public var isRateLimited: Bool {
        if bucketBlocked && !creditsUnlimited && !hasCredits {
            return true
        }
        if let rem = remainingPercent, rem <= 0 {
            return true
        }
        return false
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

/// Snapshot of a Dot Calpico room's member roles and pre-send message baseline (`GET /backend-api/messaging/rooms/{roomId}`).
public struct DotRoomInfo: Equatable, Sendable {
    public let dotMemberUserIds: Set<String>
    public let baselineMessageIds: Set<String>

    public init(dotMemberUserIds: Set<String> = [], baselineMessageIds: Set<String> = []) {
        self.dotMemberUserIds = dotMemberUserIds
        self.baselineMessageIds = baselineMessageIds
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
    public let generationStatus: String?
    public let requestId: String?
    public let isDeleted: Bool

    public init(
        id: String,
        roomId: String,
        role: String,
        text: String,
        createdAtMs: Double,
        turnTrigger: String? = nil,
        attachments: [DotDirectAttachment] = [],
        generationStatus: String? = nil,
        requestId: String? = nil,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.roomId = roomId
        self.role = role
        self.text = text
        self.createdAtMs = createdAtMs
        self.turnTrigger = turnTrigger
        self.attachments = attachments
        self.generationStatus = generationStatus
        self.requestId = requestId
        self.isDeleted = isDeleted
    }

    public var isGenerationInProgress: Bool {
        guard let st = generationStatus?.lowercased() else { return false }
        return st == "in_progress"
            || st == "queued"
            || st == "pending"
            || st == "running"
            || st == "streaming"
    }

    public var isGenerationCompleted: Bool {
        generationStatus?.lowercased() == "completed"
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
    public static let whamUsageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    public static let appServerWSURL = URL(string: "wss://codex-cloud-backend.chatgpt.com/")!
    public static let defaultNativeModel = "gpt-6-astra"

    // MARK: - Backend API Headers (Codex Desktop Compatibility)

    public static func buildBackendAPIHeaders(credentials: DotDirectCredentials) -> [String: String] {
        var headers: [String: String] = [
            "User-Agent": DotDirectAuth.desktopUserAgent,
            "originator": DotDirectAuth.desktopOriginator,
            "x-openai-web-frontend": "codex_webview",
            "x-openai-codex-window-type": "electron",
            "oai-language": "en",
            "oai-did": credentials.deviceId,
            "Accept": "application/json",
            "Authorization": "Bearer \(credentials.accessToken)"
        ]
        if let accId = credentials.chatgptAccountId, !accId.isEmpty {
            headers["chatgpt-account-id"] = accId
        }
        let cookieHeader = credentials.cookieHeaderValue(forHost: "chatgpt.com")
        if !cookieHeader.isEmpty {
            headers["Cookie"] = cookieHeader
        }
        return headers
    }

    // MARK: - Profile & Model Normalization

    public static func parseProfiles(from raw: Any) -> [DotDirectProfile] {
        if let dict = raw as? [String: Any], let items = dict["items"] as? [Any] {
            return items.compactMap { item -> DotDirectProfile? in
                guard let obj = item as? [String: Any] else { return nil }
                let profile = parseProfile(obj)
                guard !profile.id.isEmpty, profile.status != "deleting", profile.status != "disabled" else { return nil }
                return profile
            }
        }
        if let arr = raw as? [Any] {
            return arr.compactMap { item -> DotDirectProfile? in
                guard let obj = item as? [String: Any] else { return nil }
                let profile = parseProfile(obj)
                guard !profile.id.isEmpty, profile.status != "deleting", profile.status != "disabled" else { return nil }
                return profile
            }
        }
        if let dict = raw as? [String: Any] {
            let profile = parseProfile(dict)
            if !profile.id.isEmpty && profile.status != "deleting" && profile.status != "disabled" {
                return [profile]
            }
        }
        return []
    }

    public static func parseProfile(_ raw: [String: Any]) -> DotDirectProfile {
        let obj = (raw["profile"] as? [String: Any]) ?? raw
        let preview = obj["messaging_room_preview"] as? [String: Any] ?? [:]
        let rawName = nonEmptyString(obj["display_name"])
            ?? nonEmptyString(obj["displayName"])
            ?? nonEmptyString(preview["name"])
            ?? "Dot"
        let roomId = nonEmptyString(obj["messaging_room_id"])
            ?? nonEmptyString(obj["messagingRoomId"])
            ?? nonEmptyString(preview["id"])
            ?? ""
        return DotDirectProfile(
            id: stringValue(obj["id"]),
            displayName: rawName,
            messagingRoomId: roomId,
            activeRootThreadId: stringValue(obj["active_root_thread_id"] ?? obj["activeRootThreadId"]),
            aeonKind: nonEmptyString(obj["aeon_kind"]),
            status: nonEmptyString(obj["status"]) ?? "active",
            isPrimary: boolValue(obj["is_primary"]),
            isPaused: boolValue(obj["is_paused"]),
            avatarUrl: nonEmptyString(obj["avatar_url"])
        )
    }

    /// Selects the most appropriate Dot Orbit profile: matching bound identifier -> primary -> active -> first usable.
    public static func selectDotProfile(
        from profiles: [DotDirectProfile],
        boundIdentifier: String? = nil
    ) -> DotDirectProfile? {
        let usable = profiles.filter { $0.status != "deleting" && $0.status != "disabled" }
        let pool = usable.isEmpty ? profiles : usable
        guard !pool.isEmpty else { return nil }

        if let bound = boundIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !bound.isEmpty {
            if let matched = pool.first(where: {
                $0.id == bound || $0.messagingRoomId == bound || $0.activeRootThreadId == bound
            }) {
                return matched
            }
        }
        if let primary = pool.first(where: \.isPrimary) {
            return primary
        }
        if let active = pool.first(where: { $0.status == "active" }) {
            return active
        }
        return pool.first
    }

    /// Selects a dedicated Dot Orbit profile for a multi-agent Collaboration Room,
    /// guaranteeing it NEVER reuses any Dot messaging room currently bound to single-chat.
    /// Returns `nil` when no dedicated room exists yet so the caller creates an isolated profile/room.
    public static func selectDedicatedRoomProfile(
        from profiles: [DotDirectProfile],
        existingRoomId: String?,
        excludedSingleChatRoomIds: Set<String>
    ) -> DotDirectProfile? {
        guard let existing = existingRoomId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !existing.isEmpty,
              !excludedSingleChatRoomIds.contains(existing) else {
            return nil
        }
        return profiles.first { profile in
            profile.status != "deleting"
                && profile.status != "disabled"
                && !profile.messagingRoomId.isEmpty
                && !excludedSingleChatRoomIds.contains(profile.messagingRoomId)
                && (profile.messagingRoomId == existing || profile.id == existing)
        }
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

    // MARK: - Room Info, Author Classification & SSE Event Normalization

    /// Parses `GET /backend-api/messaging/rooms/{roomId}` to collect Dot member `account_user_id`s
    /// (entries with non-empty `aeon_id`) and pre-send `latest_messages` baseline IDs.
    public static func parseRoomInfo(from raw: Any) -> DotRoomInfo {
        guard let dict = raw as? [String: Any] else { return DotRoomInfo() }
        var dotUserIds = Set<String>()
        if let members = dict["members"] as? [Any] {
            for memberAny in members {
                guard let m = memberAny as? [String: Any] else { continue }
                if nonEmptyString(m["aeon_id"]) != nil,
                   let uid = nonEmptyString(m["account_user_id"]) {
                    dotUserIds.insert(uid)
                }
            }
        }
        var baselineIds = Set<String>()
        if let latest = dict["latest_messages"] as? [Any] {
            for msgAny in latest {
                guard let msg = msgAny as? [String: Any] else { continue }
                if let id = nonEmptyString(msg["id"] ?? msg["message_id"]) {
                    baselineIds.insert(id)
                }
            }
        }
        return DotRoomInfo(dotMemberUserIds: dotUserIds, baselineMessageIds: baselineIds)
    }

    /// Classifies whether a raw Calpico room message item was authored by Dot (assistant/bot).
    /// Matches `ldjx7/multi-agent-account-manager` `protocol_dot.rs`:
    /// non-empty `sender_aeon_id`, `account_user_id` in Dot member set, assistant/bot role,
    /// or presence of `generation` / `raw_messages`.
    public static func isDotRoomBot(_ raw: [String: Any], dotMemberUserIds: Set<String> = []) -> Bool {
        if nonEmptyString(raw["sender_aeon_id"]) != nil {
            return true
        }
        let sender = raw["sender"] as? [String: Any] ?? [:]
        let author = raw["author"] as? [String: Any] ?? [:]
        let accountUserId = nonEmptyString(raw["account_user_id"])
            ?? nonEmptyString(sender["user_id"])
            ?? nonEmptyString(sender["id"])
        if let uid = accountUserId, dotMemberUserIds.contains(uid) {
            return true
        }
        let senderType = (nonEmptyString(raw["role"])
            ?? nonEmptyString(sender["type"])
            ?? nonEmptyString(sender["kind"])
            ?? nonEmptyString(author["role"])
            ?? nonEmptyString(raw["sender_type"])
            ?? "").lowercased()
        if senderType == "assistant"
            || senderType == "bot"
            || senderType == "agent"
            || senderType == "dot"
            || senderType == "aeon" {
            return true
        }
        if let sid = accountUserId,
           sid.hasPrefix("bot_") || sid.hasPrefix("tbo_") || sid.hasPrefix("aeon_") {
            return true
        }
        if let gen = raw["generation"], !(gen is NSNull) {
            return true
        }
        if raw["raw_messages"] is [Any] {
            return true
        }
        return false
    }

    /// Classifies whether a raw Calpico room message item was authored by the human user.
    /// Derived from `ldjx7/multi-agent-account-manager` `is_dot_room_user`:
    /// returns `true` ONLY when not a Dot author AND either `role == "user"`, or `role` is empty
    /// with no `generation`/`raw_messages` and a known `account_user_id` outside `dotMemberUserIds`.
    /// When uncertain (e.g. empty `dotMemberUserIds` and empty `role`), returns `false` so Dot
    /// replies are never misclassified as user messages on the right side.
    public static func isDotRoomUser(_ raw: [String: Any], dotMemberUserIds: Set<String> = []) -> Bool {
        if isDotRoomBot(raw, dotMemberUserIds: dotMemberUserIds) {
            return false
        }
        let sender = raw["sender"] as? [String: Any] ?? [:]
        let author = raw["author"] as? [String: Any] ?? [:]
        let role = (nonEmptyString(raw["role"])
            ?? nonEmptyString(sender["type"])
            ?? nonEmptyString(sender["kind"])
            ?? nonEmptyString(author["role"])
            ?? nonEmptyString(raw["sender_type"])
            ?? "").lowercased()
        if role == "user" {
            return true
        }
        if role.isEmpty {
            let hasGeneration = raw["generation"] != nil && !(raw["generation"] is NSNull)
            let hasRawMessages = raw["raw_messages"] is [Any]
            guard !dotMemberUserIds.isEmpty, !hasGeneration, !hasRawMessages else {
                return false
            }
            if let uid = nonEmptyString(raw["account_user_id"]) ?? nonEmptyString(sender["user_id"]) ?? nonEmptyString(sender["id"]) {
                return !dotMemberUserIds.contains(uid)
            }
        }
        return false
    }

    public static func parseRoomHistory(
        from raw: Any,
        roomId: String,
        dotMemberUserIds: Set<String> = []
    ) -> (messages: [DotDirectRoomMessage], hasMore: Bool) {
        guard let body = raw as? [String: Any] else { return ([], false) }
        let list = (body["items"] as? [Any]) ?? (body["data"] as? [Any]) ?? []
        var messages: [DotDirectRoomMessage] = []
        for item in list {
            guard let entry = item as? [String: Any] else { continue }
            guard entry["id"] != nil || entry["message_id"] != nil else { continue }
            let msg = parseRoomMessage(entry, fallbackRoomId: roomId, dotMemberUserIds: dotMemberUserIds)
            if !msg.id.isEmpty && msg.roomId == roomId && !msg.isDeleted {
                messages.append(msg)
            }
        }
        messages.sort { $0.createdAtMs < $1.createdAtMs }
        return (messages, boolValue(body["has_more"]))
    }

    public static func parseRoomMessage(
        _ raw: [String: Any],
        fallbackRoomId: String,
        dotMemberUserIds: Set<String> = []
    ) -> DotDirectRoomMessage {
        let id = stringValue(raw["id"] ?? raw["message_id"])
        let roomId = nonEmptyString(raw["room_id"]) ?? fallbackRoomId
        let isUser = isDotRoomUser(raw, dotMemberUserIds: dotMemberUserIds)

        let rawMessagesText = extractRawMessagesText(from: raw)
        let contentObj = raw["content"] as? [String: Any]
        let text: String = {
            if !rawMessagesText.isEmpty { return rawMessagesText }
            if let t = contentObj?["text"] as? String { return t }
            if let parts = contentObj?["parts"] as? [Any] {
                let segs = parts.compactMap { part -> String? in
                    if let s = part as? String { return s }
                    if let dict = part as? [String: Any] { return nonEmptyString(dict["text"]) }
                    return nil
                }
                if !segs.isEmpty { return segs.joined(separator: "\n") }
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
            let assetPointer = nonEmptyString(ao["asset_pointer"]) ?? nonEmptyString(fileObj["asset_pointer"])
            let fileId = nonEmptyString(ao["file_id"])
                ?? nonEmptyString(fileObj["id"])
                ?? nonEmptyString(ao["id"])
                ?? assetPointer.flatMap { extractFileId(from: $0) }
            let downloadUrl = nonEmptyString(fileObj["download_url"])
                ?? nonEmptyString(fileObj["url"])
                ?? nonEmptyString(ao["download_url"])
                ?? nonEmptyString(ao["url"])
                ?? assetPointer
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
        let generationObj = raw["generation"] as? [String: Any]
        let generationStatus = nonEmptyString(generationObj?["status"])
        let requestId = nonEmptyString(raw["request_id"])
        let isDeleted: Bool = {
            guard let del = raw["deleted_at"], !(del is NSNull) else { return false }
            if let s = del as? String {
                return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return true
        }()

        return DotDirectRoomMessage(
            id: id,
            roomId: roomId,
            role: isUser ? "user" : "bot",
            text: text,
            createdAtMs: createdAtMs > 0 ? createdAtMs : Date().timeIntervalSince1970 * 1000,
            turnTrigger: turnTrigger,
            attachments: attachments,
            generationStatus: generationStatus,
            requestId: requestId,
            isDeleted: isDeleted
        )
    }

    private static func extractRawMessagesText(from raw: [String: Any]) -> String {
        guard let rawMsgs = raw["raw_messages"] as? [Any], !rawMsgs.isEmpty else { return "" }
        var segments: [String] = []
        for entryAny in rawMsgs {
            guard let entry = entryAny as? [String: Any] else { continue }
            if let metadata = entry["metadata"] as? [String: Any],
               boolValue(metadata["is_hidden"]) || boolValue(metadata["hidden"]) {
                continue
            }
            if nonEmptyString(entry["channel"]) == "analysis" {
                continue
            }
            let author = entry["author"] as? [String: Any]
            guard nonEmptyString(author?["role"])?.lowercased() == "assistant" else {
                continue
            }
            guard let content = entry["content"] as? [String: Any] else { continue }
            if let ctype = nonEmptyString(content["content_type"]),
               ctype != "text" && ctype != "multimodal_text" {
                continue
            }
            var pieces: [String] = []
            if let parts = content["parts"] as? [Any] {
                for part in parts {
                    if let s = nonEmptyString(part) {
                        pieces.append(s)
                    } else if let dict = part as? [String: Any], let s = nonEmptyString(dict["text"]) {
                        pieces.append(s)
                    }
                }
            }
            if pieces.isEmpty, let s = nonEmptyString(content["text"]) {
                pieces.append(s)
            }
            let joined = pieces.joined(separator: "\n")
            if !joined.isEmpty {
                segments.append(joined)
            }
        }
        return segments.joined(separator: "\n\n")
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

    public static func normalizeCalpicoEvent(
        _ ev: [String: Any],
        roomId: String,
        dotMemberUserIds: Set<String> = []
    ) -> DotCalpicoEvent? {
        let evType = stringValue(ev["type"])
        let payload = (ev["payload"] as? [String: Any]) ?? ev
        let evRoomId = nonEmptyString(payload["room_id"]) ?? nonEmptyString(ev["room_id"]) ?? roomId
        guard evRoomId == roomId else { return nil }

        if evType == "calpico-message-add" || evType == "calpico-message-update" {
            guard let rawMsg = payload["message"] as? [String: Any] else { return nil }
            let message = parseRoomMessage(rawMsg, fallbackRoomId: evRoomId, dotMemberUserIds: dotMemberUserIds)
            guard !message.id.isEmpty,
                  !message.isDeleted,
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

    /// Filters new Dot replies arriving after a user send using pre-send message ID baseline and
    /// chronological ordering (without fragile client-vs-server clock skew cutoffs).
    public static func matchNewRoomReplies(
        messages: [DotDirectRoomMessage],
        beforeIds: Set<String>,
        sentId: String,
        sentCreatedAtMs: Double = 0,
        sentRequestId: String? = nil
    ) -> [DotDirectRoomMessage] {
        guard !messages.isEmpty else { return [] }
        let ordered: [DotDirectRoomMessage] = {
            if messages.count >= 2,
               let first = messages.first, let last = messages.last,
               first.createdAtMs > 0, last.createdAtMs > 0,
               first.createdAtMs > last.createdAtMs {
                return Array(messages.reversed())
            }
            return messages
        }()

        let hasSentId = !sentId.isEmpty && ordered.contains(where: { $0.id == sentId })
        var afterSent = !hasSentId
        var seen = Set<String>()
        var out: [DotDirectRoomMessage] = []

        for msg in ordered {
            if hasSentId && !afterSent {
                if msg.id == sentId {
                    afterSent = true
                }
                continue
            }
            if msg.isDeleted { continue }
            if !sentId.isEmpty && msg.id == sentId { continue }
            if !hasSentId && beforeIds.contains(msg.id) { continue }
            if let reqId = sentRequestId, !reqId.isEmpty, msg.requestId == reqId { continue }
            if msg.role == "user" {
                if hasSentId {
                    // Stop if a subsequent human turn started after our sent message.
                    break
                }
                continue
            }
            guard msg.role == "bot" else { continue }
            guard !msg.text.isEmpty || !msg.attachments.isEmpty else { continue }
            guard seen.insert(msg.id).inserted else { continue }
            out.append(msg)
        }
        return out
    }

    public static func toSyncedMessages(
        roomMessages: [DotDirectRoomMessage],
        botId: String,
        accountId: String
    ) -> [SyncedMessage] {
        roomMessages.compactMap { m in
            var media = attachmentsToMediaParts(m.attachments)
            let markdownMedia = extractMarkdownMediaParts(from: m.text)
            if !markdownMedia.isEmpty {
                var seenPaths = Set(media.map(\.path))
                for part in markdownMedia where seenPaths.insert(part.path).inserted {
                    media.append(part)
                }
            }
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

    /// Extracts file IDs from OpenAI asset pointers (`file-service://`, `sediment://`, `dotfile://`),
    /// `/files/download/{id}`, `/files/{id}/download`, and `estuary/content?id=...` URLs.
    public static func extractFileId(from mediaRef: String) -> String? {
        let trimmed = mediaRef.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["file-service://", "sediment://", "dotfile://"] {
            if trimmed.hasPrefix(prefix) {
                let rest = String(trimmed.dropFirst(prefix.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                let id = rest.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return id.isEmpty ? nil : id
            }
        }
        guard let comps = URLComponents(string: trimmed) else { return nil }
        let path = comps.path
        if path.contains("estuary/content"),
           let idVal = comps.queryItems?.first(where: { $0.name == "id" })?.value?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !idVal.isEmpty {
            return idVal
        }
        for prefix in ["/backend-api/files/download/", "/files/download/"] {
            if path.hasPrefix(prefix) {
                let id = String(path.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                if !id.isEmpty { return id }
            }
        }
        for prefix in ["/backend-api/files/", "/files/"] {
            if path.hasPrefix(prefix) {
                let rest = String(path.dropFirst(prefix.count))
                if rest.hasSuffix("/download") {
                    let id = String(rest.dropLast("/download".count)).trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                    if !id.isEmpty { return id }
                }
            }
        }
        return nil
    }

    /// Extracts a signed/download URL from ChatGPT `/files/.../download` JSON responses.
    public static func extractDownloadURL(from raw: Any) -> String? {
        func check(_ dict: [String: Any]?) -> String? {
            guard let dict else { return nil }
            for key in ["download_url", "downloadUrl", "signed_url", "signedUrl", "content_url", "contentUrl", "url"] {
                if let val = nonEmptyString(dict[key]) {
                    return val
                }
            }
            return nil
        }
        guard let root = raw as? [String: Any] else { return nil }
        return check(root)
            ?? check(root["data"] as? [String: Any])
            ?? check(root["file"] as? [String: Any])
    }

    /// Extracts inline Markdown image references (`![alt](url)`) including OpenAI asset pointers.
    public static func extractMarkdownMediaParts(from text: String) -> [SyncedMediaPart] {
        guard text.contains("![") else { return [] }
        var out: [SyncedMediaPart] = []
        var seen = Set<String>()
        var cursor = text[text.startIndex...]
        while let bangRange = cursor.range(of: "![") {
            let afterBang = cursor[bangRange.upperBound...]
            guard let closeBracket = afterBang.range(of: "](") else {
                cursor = afterBang
                continue
            }
            let alt = String(afterBang[..<closeBracket.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let afterParen = afterBang[closeBracket.upperBound...]
            guard let closeParen = afterParen.firstIndex(of: ")") else { break }
            let rawTarget = String(afterParen[..<closeParen])
                .split(whereSeparator: \.isWhitespace)
                .first
                .map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if (rawTarget.hasPrefix("https://")
                || rawTarget.hasPrefix("http://")
                || rawTarget.hasPrefix("file-service://")
                || rawTarget.hasPrefix("sediment://")),
               seen.insert(rawTarget).inserted {
                let name = alt.isEmpty ? "dot-image.png" : alt
                out.append(SyncedMediaPart(
                    kind: "image",
                    path: rawTarget,
                    name: name,
                    mimeType: inferMimeType(name: rawTarget, rawMime: "image/png")
                ))
            }
            cursor = afterParen[afterParen.index(after: closeParen)...]
        }
        return out
    }

    // MARK: - Codex App-Server JSON-RPC Helpers (Never Mutate Official Thread Settings)

    /// Builds `thread/resume` parameters without overriding `approvalPolicy` or `serviceTier`
    /// so official ChatGPT App Dot threads remain completely unaffected.
    public static func buildThreadResumeParams(
        threadId: String,
        model: String
    ) -> [String: Any] {
        [
            "threadId": threadId,
            "model": model
        ]
    }

    /// Builds `thread/start` parameters without overriding `approvalPolicy` or `serviceTier`.
    public static func buildThreadStartParams(model: String) -> [String: Any] {
        [
            "model": model
        ]
    }

    /// Builds `turn/start` parameters without overriding `serviceTier` or `approvalPolicy`.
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
            "effort": effort
        ]
    }

    /// Builds `turn/interrupt` parameters to stop only the current turn without pausing Dot's runtime.
    public static func buildTurnInterruptParams(threadId: String, turnId: String) -> [String: Any] {
        [
            "threadId": threadId,
            "turnId": turnId
        ]
    }

    // MARK: - Quota Sync (`GET /backend-api/wham/usage`)

    public static func formatPlanPretty(_ planType: String?) -> String? {
        guard let raw = planType?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw.lowercased() {
        case "pro": return "Pro"
        case "plus": return "Plus"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        case "edu": return "Edu"
        case "go": return "Go"
        case "free": return "Free"
        default: return raw.prefix(1).uppercased() + raw.dropFirst()
        }
    }

    public static func formatQuotaWindowLabels(windowSeconds: Int?, isSecondary: Bool) -> (label: String, short: String) {
        if let secs = windowSeconds {
            if secs <= 21_600 { return ("5h", "5h") }
            if secs <= 90_000 { return ("Daily", "1d") }
            if secs <= 691_200 { return ("Weekly", "7d") }
            return ("Monthly", "30d")
        }
        return isSecondary ? ("Weekly", "7d") : ("5h", "5h")
    }

    public static func formatResetCountdown(
        resetAfterSeconds: Int?,
        resetAt: Int?,
        now: Date = Date()
    ) -> String? {
        let remainingSecs: Int
        if let after = resetAfterSeconds, after > 0 {
            remainingSecs = after
        } else if let at = resetAt {
            let diff = at - Int(now.timeIntervalSince1970)
            if diff <= 0 {
                return String(localized: "Dot.Quota.ResetSoon", defaultValue: "Resets soon")
            }
            remainingSecs = diff
        } else {
            return nil
        }

        let totalMins = (remainingSecs + 59) / 60
        let days = totalMins / (60 * 24)
        let hours = (totalMins % (60 * 24)) / 60
        let mins = totalMins % 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(max(1, totalMins))m"
    }

    /// Parses `GET https://chatgpt.com/backend-api/wham/usage` response into a structured `DotQuotaSnapshot`.
    /// Prefers the dedicated Dot/Aeon/Orbit bucket inside `additional_rate_limits`, falling back to top-level `rate_limit`.
    public static func parseWhamUsage(
        from raw: Any,
        fallbackPlanType: String? = nil,
        now: Date = Date()
    ) -> DotQuotaSnapshot? {
        guard let root = raw as? [String: Any] else { return nil }
        let planRaw = nonEmptyString(root["plan_type"])
            ?? nonEmptyString(fallbackPlanType)
        let planPretty = formatPlanPretty(planRaw)

        let extraDotBucket: [String: Any]? = (root["additional_rate_limits"] as? [Any])?
            .compactMap { $0 as? [String: Any] }
            .first(where: { entry in
                let keys = ["limit_name", "metered_feature"]
                return keys.contains { key in
                    guard let val = nonEmptyString(entry[key])?.lowercased() else { return false }
                    return val.contains("aeon") || val.contains("dot") || val.contains("orbit")
                }
            })

        let rateLimit = (extraDotBucket?["rate_limit"] as? [String: Any])
            ?? (root["rate_limit"] as? [String: Any])

        let bucketBlocked: Bool = {
            guard let rl = rateLimit else { return false }
            if let reached = rl["limit_reached"] as? Bool, reached { return true }
            if let allowed = rl["allowed"] as? Bool, !allowed { return true }
            return false
        }()

        func parseWindow(_ rawWin: Any?, isSecondary: Bool) -> DotQuotaWindow? {
            guard let win = rawWin as? [String: Any],
                  let usedRaw = (win["used_percent"] as? NSNumber)?.doubleValue,
                  usedRaw.isFinite else {
                return nil
            }
            let used = Int(min(100.0, max(0.0, usedRaw)).rounded())
            let windowSecs = (win["limit_window_seconds"] as? NSNumber)?.intValue
            let resetAfter = (win["reset_after_seconds"] as? NSNumber)?.intValue
            let resetAt = (win["reset_at"] as? NSNumber)?.intValue
            let labels = formatQuotaWindowLabels(windowSeconds: windowSecs, isSecondary: isSecondary)
            let resetText = formatResetCountdown(resetAfterSeconds: resetAfter, resetAt: resetAt, now: now)
            return DotQuotaWindow(
                usedPercent: used,
                windowSeconds: windowSecs,
                resetAfterSeconds: resetAfter,
                resetAt: resetAt,
                label: labels.label,
                shortLabel: labels.short,
                resetText: resetText
            )
        }

        var primary = parseWindow(rateLimit?["primary_window"], isSecondary: false)
        var secondary = parseWindow(rateLimit?["secondary_window"], isSecondary: true)

        if bucketBlocked,
           (primary?.usedPercent ?? 0) < 100,
           (secondary?.usedPercent ?? 0) < 100 {
            if let p = primary {
                primary = DotQuotaWindow(
                    usedPercent: 100,
                    windowSeconds: p.windowSeconds,
                    resetAfterSeconds: p.resetAfterSeconds,
                    resetAt: p.resetAt,
                    label: p.label,
                    shortLabel: p.shortLabel,
                    resetText: p.resetText
                )
            } else if let s = secondary {
                secondary = DotQuotaWindow(
                    usedPercent: 100,
                    windowSeconds: s.windowSeconds,
                    resetAfterSeconds: s.resetAfterSeconds,
                    resetAt: s.resetAt,
                    label: s.label,
                    shortLabel: s.shortLabel,
                    resetText: s.resetText
                )
            }
        }

        let creditsObj = root["credits"] as? [String: Any]
        let unlimited = (creditsObj?["unlimited"] as? Bool) == true
        let hasCredits = (creditsObj?["has_credits"] as? Bool) == true
        let creditsBalance: String? = {
            guard let rawBal = creditsObj?["balance"] else { return nil }
            if let str = rawBal as? String {
                let clean = str.trimmingCharacters(in: .whitespacesAndNewlines)
                return clean.isEmpty ? nil : clean
            }
            if let num = rawBal as? NSNumber {
                return String(format: "%.2f", num.doubleValue)
            }
            return nil
        }()

        var summaryParts: [String] = []
        if let planPretty {
            summaryParts.append(planPretty)
        }
        let maxUsed = max(primary?.usedPercent ?? 0, secondary?.usedPercent ?? 0)
        if primary != nil || secondary != nil {
            if maxUsed >= 100 {
                summaryParts.append("100%")
            } else {
                if let p = primary {
                    summaryParts.append("\(p.shortLabel) \(p.usedPercent)%")
                }
                if let s = secondary {
                    summaryParts.append("\(s.shortLabel) \(s.usedPercent)%")
                }
            }
        } else if unlimited {
            summaryParts.append("Unlimited")
        } else if let bal = creditsBalance, hasCredits || (bal != "0" && bal != "0.00") {
            summaryParts.append("Credits \(bal)")
        }

        guard !summaryParts.isEmpty || primary != nil || secondary != nil || planRaw != nil else {
            return nil
        }

        let remainingPercent: Int? = {
            if primary != nil || secondary != nil {
                if (maxUsed >= 100 || bucketBlocked) && !unlimited && !hasCredits {
                    return 0
                }
                return max(0, 100 - maxUsed)
            }
            return nil
        }()

        return DotQuotaSnapshot(
            planType: planRaw,
            planPretty: planPretty,
            primaryWindow: primary,
            secondaryWindow: secondary,
            bucketBlocked: bucketBlocked,
            creditsUnlimited: unlimited,
            hasCredits: hasCredits,
            creditsBalance: creditsBalance,
            summary: summaryParts.isEmpty ? nil : summaryParts.joined(separator: " · "),
            remainingPercent: remainingPercent,
            fetchedAt: now.timeIntervalSince1970
        )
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

    /// Text Dot wrote after the last user message of a thread/read response; several messages
    /// are joined by a blank line. Empty when the thread has no such reply.
    public static func latestNativeReplyText(from raw: Any) -> String {
        let messages = parseNativeThreadMessages(from: raw, botId: "", accountId: "")
        let start = messages.lastIndex(where: { $0.isUser }).map { $0 + 1 } ?? 0
        return messages[start...]
            .filter { !$0.isUser }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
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
    /// Status the server reported when the turn ended ("completed", "interrupted", ...).
    public private(set) var completionStatus: String?
    private var pinnedTurnId: String?

    public init(threadId: String, initialMessageId: String = "dot_native_\(UUID().uuidString.prefix(12))") {
        self.threadId = threadId
        self.messageId = initialMessageId
    }

    /// Ties the accumulator to the turn that turn/start created. Anything collected so far for
    /// another turn of the same thread is dropped, and that turn's later events are ignored.
    public func pinTurn(_ turnId: String) {
        guard !turnId.isEmpty, pinnedTurnId != turnId else { return }
        pinnedTurnId = turnId
        guard remoteTurnId != turnId else { return }
        remoteTurnId = turnId
        text = ""
        thought = ""
        toolsOrder = []
        toolsById = [:]
        isCompleted = false
        completionStatus = nil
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
            let errObj = (turnObj?["error"] as? [String: Any]) ?? (params["error"] as? [String: Any])
            let errorMessage = (errObj?["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if status == "failed" {
                return .failed(errorMessage.isEmpty ? "Dot turn failed" : errorMessage)
            }
            // A turn can end without text and still carry the reason; show that reason.
            if !errorMessage.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .failed(errorMessage)
            }
            completionStatus = status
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
