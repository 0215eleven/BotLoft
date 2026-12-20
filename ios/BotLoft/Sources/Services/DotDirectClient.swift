// Portions derived from ldjx7/multi-agent-account-manager (Copyright 2026 ldjx7),
// licensed under the Apache License, Version 2.0.
// Source: https://github.com/ldjx7/multi-agent-account-manager (src-tauri/src/protocol_dot.rs)

import Foundation

public enum DotDirectError: LocalizedError, Sendable {
    case unauthorized(String)
    case rateLimited
    case httpError(Int, String)
    case network(String)
    case cancelled
    case uploadFailed(String)
    case turnTimedOut
    /// The turn ended without any text; carries the status the server reported, if any.
    case emptyReply(String?)

    public var isAuthFailure: Bool {
        switch self {
        case .unauthorized: return true
        case .httpError(let code, _): return code == 401
        default: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let msg): return msg
        case .rateLimited:
            return String(localized: "Dot.Direct.RateLimited", defaultValue: "ChatGPT Dot rate limit reached (HTTP 429). Please try again shortly.")
        case .httpError(let code, let msg):
            return msg.isEmpty ? "Dot HTTP \(code)" : msg
        case .network(let msg): return msg
        case .cancelled:
            return String(localized: "Dot.Direct.Cancelled", defaultValue: "Generation cancelled.")
        case .uploadFailed(let msg): return msg
        case .turnTimedOut:
            return String(localized: "Dot.Direct.TurnTimedOut", defaultValue: "Dot is still working after 15 minutes, so BotLoft stopped waiting. The reply so far is kept and may be incomplete.")
        case .emptyReply(let status):
            guard let status, !status.isEmpty, status != "completed" else {
                return String(localized: "Dot.Direct.EmptyReply", defaultValue: "Dot finished this turn without a text reply. Please try again.")
            }
            return String.localizedStringWithFormat(
                String(localized: "Dot.Direct.EmptyReplyStatus", defaultValue: "Dot ended this turn without a text reply (status: %@). Please try again."),
                status
            )
        }
    }
}

/// Direct iOS network client for ChatGPT Dot (`chatgpt.com/backend-api` + Codex App-Server WS).
///
/// Uses an ephemeral `URLSession` with Bearer token & cookies attached strictly from Keychain
/// `DotDirectCredentials`. Never prints or logs tokens or cookie values.
public actor DotDirectClient {
    public static let shared = DotDirectClient()

    /// How long one native turn is watched before giving up with `DotDirectError.turnTimedOut`.
    private static let nativeTurnWatchLimitSeconds: TimeInterval = 900

    private struct ActiveNativeTurn {
        let ws: URLSessionWebSocketTask
        let threadId: String
        var turnId: String?
    }

    private let session: URLSession
    private var modelsCache: (accountKey: String, models: [DotDirectModelOption], fetchedAt: Date)?
    private var mediaDataURLCache: [String: SyncedMediaPart] = [:]
    private var roomDotMemberIdsByRoomId: [String: Set<String>] = [:]
    private var refreshedCredentialsHandler: (@Sendable (DotDirectCredentials) async -> Void)?
    private var activeNativeTurns: [String: ActiveNativeTurn] = [:]
    private let modelsTTL: TimeInterval = 10 * 60
    private let maxMediaBytes = 15 * 1024 * 1024

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: config)
    }

    public func setRefreshedCredentialsHandler(_ handler: (@Sendable (DotDirectCredentials) async -> Void)?) {
        refreshedCredentialsHandler = handler
    }

    public func clearCaches() {
        modelsCache = nil
        mediaDataURLCache.removeAll()
        roomDotMemberIdsByRoomId.removeAll()
        activeNativeTurns.removeAll()
    }

    /// Ensures the OAuth access token is valid, automatically refreshing via `refresh_token`
    /// and persisting updated tokens via `refreshedCredentialsHandler` when needed.
    public func ensureFreshCredentials(
        _ credentials: DotDirectCredentials,
        forceRefresh: Bool = false
    ) async throws -> DotDirectCredentials {
        if !forceRefresh && !credentials.isAccessTokenExpired(skewSeconds: 120) {
            return credentials
        }
        guard credentials.canRefreshOAuth, let refreshToken = credentials.refreshToken else {
            if credentials.isAccessTokenExpired(skewSeconds: 0) {
                throw DotDirectError.unauthorized(
                    String(localized: "Dot.Direct.SessionExpired", defaultValue: "Your ChatGPT Dot sign-in expired. Please sign in again.")
                )
            }
            return credentials
        }
        do {
            let refreshed = try await DotOAuthSession.refreshOAuthToken(
                refreshToken: refreshToken,
                existing: credentials,
                session: session
            )
            if let handler = refreshedCredentialsHandler {
                await handler(refreshed)
            }
            return refreshed
        } catch let oauthErr as DotOAuthError {
            throw DotDirectError.unauthorized(oauthErr.localizedDescription)
        } catch {
            throw DotDirectError.unauthorized(error.localizedDescription)
        }
    }

    // MARK: - Quota Sync (`GET /backend-api/wham/usage`)

    public func fetchQuota(credentials: DotDirectCredentials) async throws -> DotQuotaSnapshot {
        let activeCreds = try await ensureFreshCredentials(credentials)
        let (data, status) = try await fetchWhamUsageRaw(credentials: activeCreds)
        if status == 401 && activeCreds.canRefreshOAuth {
            let refreshed = try await ensureFreshCredentials(activeCreds, forceRefresh: true)
            let (retryData, retryStatus) = try await fetchWhamUsageRaw(credentials: refreshed)
            return try parseQuotaResponse(data: retryData, status: retryStatus, planType: refreshed.planType)
        }
        return try parseQuotaResponse(data: data, status: status, planType: activeCreds.planType)
    }

    private func fetchWhamUsageRaw(credentials: DotDirectCredentials) async throws -> (Data, Int) {
        var req = makeAPIRequest(url: DotDirectProtocol.whamUsageURL, method: "GET", credentials: credentials)
        req.setValue("codex", forHTTPHeaderField: "oai-app-brand")
        req.setValue("1", forHTTPHeaderField: "x-openai-codex-pricing-chooser")
        let (data, resp) = try await performData(req)
        guard let http = resp as? HTTPURLResponse else {
            throw DotDirectError.network("Invalid HTTP response from ChatGPT quota endpoint")
        }
        return (data, http.statusCode)
    }

    private func parseQuotaResponse(data: Data, status: Int, planType: String?) throws -> DotQuotaSnapshot {
        if status == 401 {
            throw DotDirectError.unauthorized(
                String(localized: "Dot.Direct.SessionExpired", defaultValue: "Your ChatGPT Dot sign-in expired. Please sign in again.")
            )
        }
        if status == 429 {
            throw DotDirectError.rateLimited
        }
        if (200...299).contains(status),
           let json = try? JSONSerialization.jsonObject(with: data, options: []),
           let parsed = DotDirectProtocol.parseWhamUsage(from: json, fallbackPlanType: planType) {
            return parsed
        }
        let pretty = DotDirectProtocol.formatPlanPretty(planType)
        return DotQuotaSnapshot(
            planType: planType,
            planPretty: pretty,
            summary: pretty
        )
    }

    // MARK: - Session Bootstrap from WKWebView Cookies

    public func fetchSessionFromCookies(_ cookies: [DotDirectCookie]) async throws -> DotDirectCredentials {
        let tempCreds = DotDirectCredentials(accessToken: "", cookies: cookies)
        let cookieHeader = tempCreds.cookieHeaderValue(forHost: "chatgpt.com")
        guard !cookieHeader.isEmpty else {
            throw DotDirectError.unauthorized(
                String(localized: "Dot.Direct.MissingCookies", defaultValue: "Sign in to chatgpt.com/dots first.")
            )
        }
        var req = URLRequest(url: DotDirectAuth.sessionURL)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(DotDirectAuth.safariUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        req.setValue("\(DotDirectAuth.origin)/dots", forHTTPHeaderField: "Referer")

        let (data, resp) = try await performData(req)
        guard let http = resp as? HTTPURLResponse else {
            throw DotDirectError.network("Invalid HTTP response from ChatGPT session endpoint")
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw DotDirectError.unauthorized("ChatGPT session rejected (HTTP \(http.statusCode))")
        }
        guard (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
              let accessToken = obj["accessToken"] as? String,
              !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DotDirectError.unauthorized(
                String(localized: "Dot.Direct.SessionIncomplete", defaultValue: "Sign-in is not complete yet. Finish signing in on chatgpt.com/dots first.")
            )
        }

        let jwt = DotDirectAuth.decodeChatGptJWT(accessToken)
        let userObj = obj["user"] as? [String: Any] ?? [:]
        let accObj = obj["account"] as? [String: Any] ?? [:]

        let email = (userObj["email"] as? String) ?? jwt.email
        let displayName = (userObj["name"] as? String) ?? jwt.displayName ?? email?.split(separator: "@").first.map(String.init)
        let chatgptAccountId = (accObj["id"] as? String) ?? jwt.chatgptAccountId
        let planType = (accObj["planType"] as? String) ?? jwt.planType

        return DotDirectCredentials(
            accessToken: accessToken,
            cookies: cookies,
            deviceId: UUID().uuidString.lowercased(),
            chatgptAccountId: chatgptAccountId,
            chatgptUserId: jwt.chatgptUserId,
            email: email,
            displayName: displayName,
            planType: planType,
            expiresAtMs: jwt.expiresAtMs,
            savedAt: Date().timeIntervalSince1970
        )
    }

    // MARK: - Dot Orbit Profiles (`/backend-api/tbo`)

    public func listProfiles(credentials: DotDirectCredentials) async throws -> [DotDirectProfile] {
        do {
            let raw = try await callAPI(
                credentials: credentials,
                method: "GET",
                path: "/tbo",
                query: ["limit": "25"]
            )
            return DotDirectProtocol.parseProfiles(from: raw)
        } catch let err as DotDirectError {
            if case .httpError(let code, _) = err, code == 404 || code == 403 {
                throw DotDirectError.httpError(
                    code,
                    String(localized: "Dot.Direct.NotEnabled", defaultValue: "Dot is not enabled on this ChatGPT plan (/backend-api/tbo \(code)).")
                )
            }
            throw err
        }
    }

    public func createProfile(
        credentials: DotDirectCredentials,
        displayName: String = "Dot",
        hasExisting: Bool = true
    ) async throws -> DotDirectProfile {
        let body: [String: Any] = [
            "display_name": displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Dot" : displayName,
            "create_thread": true,
            "create_additional": hasExisting,
            "should_initialize": true
        ]
        let raw = try await callAPI(credentials: credentials, method: "POST", path: "/tbo", jsonBody: body)
        guard let dict = raw as? [String: Any] else {
            throw DotDirectError.httpError(502, "Unexpected create Dot response")
        }
        return DotDirectProtocol.parseProfile(dict)
    }

    /// Fetches room metadata (`GET /backend-api/messaging/rooms/{roomId}`) to collect Dot member
    /// `account_user_id`s and pre-send `latest_messages` baseline IDs.
    public func fetchRoomInfo(
        credentials: DotDirectCredentials,
        roomId: String
    ) async throws -> DotRoomInfo {
        let encodedRoom = encodePathSegment(roomId)
        let raw = try await callAPI(
            credentials: credentials,
            method: "GET",
            path: "/messaging/rooms/\(encodedRoom)"
        )
        let info = DotDirectProtocol.parseRoomInfo(from: raw)
        if !info.dotMemberUserIds.isEmpty {
            roomDotMemberIdsByRoomId[roomId] = info.dotMemberUserIds
        }
        return info
    }

    public func listRoomMessages(
        credentials: DotDirectCredentials,
        roomId: String,
        limit: Int = 32,
        after: String? = nil,
        dotMemberUserIds: Set<String>? = nil
    ) async throws -> [DotDirectRoomMessage] {
        let resolvedDotIds: Set<String>
        if let provided = dotMemberUserIds {
            resolvedDotIds = provided
        } else if let cached = roomDotMemberIdsByRoomId[roomId], !cached.isEmpty {
            resolvedDotIds = cached
        } else if let info = try? await fetchRoomInfo(credentials: credentials, roomId: roomId) {
            resolvedDotIds = info.dotMemberUserIds
        } else {
            resolvedDotIds = []
        }

        let clamped = max(1, min(32, limit))
        var query: [String: String] = ["limit": String(clamped)]
        if let after, !after.isEmpty {
            query["after"] = after
        }
        let encodedRoom = encodePathSegment(roomId)
        let raw = try await callAPI(
            credentials: credentials,
            method: "GET",
            path: "/messaging/rooms/\(encodedRoom)/messages",
            query: query
        )
        return DotDirectProtocol.parseRoomHistory(
            from: raw,
            roomId: roomId,
            dotMemberUserIds: resolvedDotIds
        ).messages
    }

    /// Interrupts only the currently active turn without pausing or restarting the Dot Orbit runtime.
    /// Never calls `/tbo/{id}/runtime/pause` or `/runtime/resume`, preserving official ChatGPT App state.
    public func interruptActiveTurn(forKey key: String) async {
        guard let active = activeNativeTurns.removeValue(forKey: key) else {
            return
        }
        if let turnId = active.turnId, !turnId.isEmpty {
            let params = DotDirectProtocol.buildTurnInterruptParams(
                threadId: active.threadId,
                turnId: turnId
            )
            try? await sendRPC(ws: active.ws, id: 999, method: "turn/interrupt", params: params)
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        active.ws.cancel(with: .normalClosure, reason: nil)
    }

    // MARK: - Room Attachments Upload

    private func uploadRoomAttachment(
        credentials: DotDirectCredentials,
        roomId: String,
        attachment: MobileOutboundAttachment
    ) async throws -> [String: Any] {
        guard let rawBytes = Self.decodeDataURLBytes(attachment.dataUrl), !rawBytes.isEmpty else {
            throw DotDirectError.uploadFailed("Empty or unreadable attachment data for \(attachment.name)")
        }
        let name = attachment.name.isEmpty ? "attachment" : attachment.name
        let mime = DotDirectProtocol.inferMimeType(name: name, rawMime: attachment.mimeType)

        if mime.hasPrefix("image/") {
            let boundary = "BotLoftDot-\(UUID().uuidString)"
            var body = Data()
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(name.replacingOccurrences(of: "\"", with: "_"))\"\r\n".utf8))
            body.append(Data("Content-Type: \(mime)\r\n\r\n".utf8))
            body.append(rawBytes)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))

            let encodedRoom = encodePathSegment(roomId)
            let url = URL(string: "\(DotDirectProtocol.apiBase)/messaging/rooms/\(encodedRoom)/files")!
            var req = makeAPIRequest(url: url, method: "POST", credentials: credentials)
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body

            let (data, resp) = try await performData(req)
            guard let http = resp as? HTTPURLResponse else {
                throw DotDirectError.uploadFailed("Invalid image upload response")
            }
            if http.statusCode == 401 {
                throw DotDirectError.unauthorized("Dot upload unauthorized (HTTP 401)")
            }
            guard (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
                  let fileId = obj["id"] as? String, !fileId.isEmpty else {
                throw DotDirectError.uploadFailed("Dot image upload failed (HTTP \(http.statusCode))")
            }
            return ["type": "file", "file_id": fileId]
        }

        // Non-image file: 3-step /backend-api/files -> PUT upload_url -> /files/{id}/uploaded
        let tzOffsetMin = -(TimeZone.current.secondsFromGMT() / 60)
        let initBody: [String: Any] = [
            "file_name": name,
            "file_size": rawBytes.count,
            "use_case": "my_files",
            "timezone_offset_min": tzOffsetMin
        ]
        let initRaw = try await callAPI(credentials: credentials, method: "POST", path: "/files", jsonBody: initBody)
        guard let initObj = initRaw as? [String: Any],
              let fileId = initObj["file_id"] as? String, !fileId.isEmpty,
              let uploadURLStr = initObj["upload_url"] as? String,
              let uploadURL = URL(string: uploadURLStr) else {
            throw DotDirectError.uploadFailed("Dot file upload init missing upload_url")
        }

        var putReq = URLRequest(url: uploadURL)
        putReq.httpMethod = "PUT"
        putReq.setValue(mime, forHTTPHeaderField: "Content-Type")
        let host = (uploadURL.host ?? "").lowercased()
        if host.hasSuffix(".blob.core.windows.net") || host == "files.oaiusercontent.com" || host.hasSuffix(".oaiusercontent.com") {
            putReq.setValue("BlockBlob", forHTTPHeaderField: "x-ms-blob-type")
        }
        putReq.httpBody = rawBytes
        let (_, putResp) = try await performData(putReq)
        guard let putHTTP = putResp as? HTTPURLResponse, (200...299).contains(putHTTP.statusCode) else {
            let code = (putResp as? HTTPURLResponse)?.statusCode ?? 0
            throw DotDirectError.uploadFailed("Dot file upload PUT failed (HTTP \(code))")
        }

        let encodedFid = encodePathSegment(fileId)
        let emptyObj: [String: Any] = [:]
        _ = try? await callAPI(credentials: credentials, method: "POST", path: "/files/\(encodedFid)/uploaded", jsonBody: emptyObj)
        let fileMeta: [String: Any] = [
            "id": fileId,
            "name": name,
            "mime_type": mime,
            "size": rawBytes.count
        ]
        return [
            "attachment_id": UUID().uuidString.lowercased(),
            "type": "file",
            "file_id": fileId,
            "file": fileMeta
        ]
    }

    // MARK: - Room Send + SSE/Poll Watch (Calpico Mode)

    public func sendAndWatchRoomReply(
        credentials: DotDirectCredentials,
        dotId: String,
        roomId: String,
        text: String,
        attachments: [MobileOutboundAttachment] = [],
        onReply: @escaping @Sendable ([DotDirectRoomMessage]) async -> Void,
        onActivity: @escaping @Sendable (String?) async -> Void
    ) async throws -> [DotDirectRoomMessage] {
        let activeCreds = try await ensureFreshCredentials(credentials)
        let roomInfo = (try? await fetchRoomInfo(credentials: activeCreds, roomId: roomId))
            ?? DotRoomInfo(dotMemberUserIds: roomDotMemberIdsByRoomId[roomId] ?? [])
        let dotMemberUserIds = roomInfo.dotMemberUserIds

        let before = (try? await listRoomMessages(
            credentials: activeCreds,
            roomId: roomId,
            limit: 32,
            dotMemberUserIds: dotMemberUserIds
        )) ?? []
        var beforeIds = roomInfo.baselineMessageIds.union(before.map(\.id))

        var uploaded: [[String: Any]] = []
        for att in attachments {
            try Task.checkCancellation()
            let item = try await uploadRoomAttachment(credentials: activeCreds, roomId: roomId, attachment: att)
            uploaded.append(item)
        }

        let requestId = UUID().uuidString.lowercased()
        let tzOffsetMin = -(TimeZone.current.secondsFromGMT() / 60)
        let contentObj: [String: Any] = [
            "text": text,
            "attachments": uploaded
        ]
        let body: [String: Any] = [
            "content": contentObj,
            "request_id": requestId,
            "idempotency_token": requestId,
            "timezone_offset_min": tzOffsetMin
        ]
        let encodedRoom = encodePathSegment(roomId)
        let rawSent = try await callAPI(
            credentials: activeCreds,
            method: "POST",
            path: "/messaging/rooms/\(encodedRoom)/messages",
            jsonBody: body
        )
        let sentObj = rawSent as? [String: Any] ?? [:]
        let sentMsg = DotDirectProtocol.parseRoomMessage(
            sentObj,
            fallbackRoomId: roomId,
            dotMemberUserIds: dotMemberUserIds
        )
        let sentId: String = {
            if !sentMsg.id.isEmpty { return sentMsg.id }
            for nestedKey in ["message", "item", "data"] {
                if let nested = sentObj[nestedKey] as? [String: Any],
                   let nid = nested["id"] as? String, !nid.isEmpty {
                    return nid
                }
            }
            return ""
        }()
        if !sentId.isEmpty {
            beforeIds.insert(sentId)
        }
        let sentCreatedAtMs = sentMsg.createdAtMs > 0 ? sentMsg.createdAtMs : (Date().timeIntervalSince1970 * 1000)

        await onActivity("Thinking…")

        // Kick off room live SSE stream in parallel to nudge backend push and capture live events.
        let sseSession = self.session
        let sseURL = URL(string: "\(DotDirectProtocol.apiBase)/messaging/rooms/\(encodedRoom)/live")!
        var sseReq = makeAPIRequest(url: sseURL, method: "POST", credentials: activeCreds)
        sseReq.setValue("text/event-stream", forHTTPHeaderField: "Accept")

        let sseBox = DotSSEEventBox()
        let sseTask = Task {
            do {
                let (bytes, resp) = try await sseSession.bytes(for: sseReq)
                guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return }
                for try await line in bytes.lines {
                    if Task.isCancelled { break }
                    if let evObj = DotDirectProtocol.parseSSELine(line),
                       let ev = DotDirectProtocol.normalizeCalpicoEvent(
                           evObj,
                           roomId: roomId,
                           dotMemberUserIds: dotMemberUserIds
                       ) {
                        await sseBox.push(ev)
                    }
                }
            } catch {
                // Polling below acts as reliable fallback.
            }
        }
        defer { sseTask.cancel() }

        var repliesById: [String: DotDirectRoomMessage] = [:]
        var repliesOrder: [String] = []
        var lastReplyAt = Date.distantPast
        var lastBusy = true
        var settledPolls = 0
        var emptyIdlePolls = 0
        let startedAt = Date()
        let timeoutSec: TimeInterval = 300

        func ingestBatch(_ batch: [DotDirectRoomMessage]) -> Bool {
            let matched = DotDirectProtocol.matchNewRoomReplies(
                messages: batch,
                beforeIds: beforeIds,
                sentId: sentId,
                sentCreatedAtMs: sentCreatedAtMs,
                sentRequestId: requestId
            )
            var changedAny = false
            for valid in matched {
                let changed = repliesById[valid.id] != valid
                if repliesById[valid.id] == nil {
                    repliesOrder.append(valid.id)
                }
                repliesById[valid.id] = valid
                if changed {
                    lastReplyAt = Date()
                    changedAny = true
                }
            }
            return changedAny
        }

        while Date().timeIntervalSince(startedAt) < timeoutSec {
            try Task.checkCancellation()

            // Drain any SSE events first.
            let sseEvents = await sseBox.drain()
            var didChange = false
            for ev in sseEvents {
                switch ev {
                case .message(let msg):
                    if ingestBatch([msg]) { didChange = true }
                case .activity(_, let label, let busy):
                    lastBusy = busy
                    await onActivity(busy ? (label ?? "Thinking…") : nil)
                }
            }

            // Poll room history to guarantee no missed replies.
            var polled: [DotDirectRoomMessage] = []
            if let listed = try? await listRoomMessages(
                credentials: activeCreds,
                roomId: roomId,
                limit: 32,
                after: sentId.isEmpty ? nil : sentId,
                dotMemberUserIds: dotMemberUserIds
            ) {
                polled = listed
            }
            // If `after=sentId` came back empty, also try an unfiltered recent page using baseline IDs.
            if polled.isEmpty && !sentId.isEmpty {
                if let recent = try? await listRoomMessages(
                    credentials: activeCreds,
                    roomId: roomId,
                    limit: 32,
                    after: nil,
                    dotMemberUserIds: dotMemberUserIds
                ) {
                    polled = recent
                }
            }
            if !polled.isEmpty, ingestBatch(polled) {
                didChange = true
            }

            let ordered = repliesOrder.compactMap { repliesById[$0] }
            if didChange && !ordered.isEmpty {
                settledPolls = 0
                await onReply(ordered)
            }

            if let latest = ordered.last {
                emptyIdlePolls = 0
                let anyInProgress = ordered.contains(where: \.isGenerationInProgress)
                if !anyInProgress {
                    settledPolls += 1
                    let quietSec = Date().timeIntervalSince(lastReplyAt)
                    let isAck = DotDirectProtocol.isAckMessage(latest)
                    if latest.isGenerationCompleted {
                        if !isAck && (!lastBusy || settledPolls >= 2) {
                            await onActivity(nil)
                            return ordered
                        }
                        if isAck && ((!lastBusy && quietSec >= 8.0) || quietSec >= 14.0) {
                            await onActivity(nil)
                            return ordered
                        }
                    } else {
                        if !isAck && ((!lastBusy && quietSec >= 2.0) || quietSec >= 4.5) {
                            await onActivity(nil)
                            return ordered
                        }
                        if isAck && !lastBusy && quietSec >= 12.0 {
                            await onActivity(nil)
                            return ordered
                        }
                    }
                } else {
                    settledPolls = 0
                }
            } else if !lastBusy && Date().timeIntervalSince(startedAt) >= 4.0 {
                emptyIdlePolls += 1
                if emptyIdlePolls >= 3 {
                    await onActivity(nil)
                    return []
                }
            }

            try await Task.sleep(nanoseconds: 1_200_000_000)
        }

        // 5-minute fallback timeout reached: perform one final history reconcile before ending Thinking.
        if let finalListed = try? await listRoomMessages(
            credentials: activeCreds,
            roomId: roomId,
            limit: 32,
            after: nil,
            dotMemberUserIds: dotMemberUserIds
        ), ingestBatch(finalListed) {
            let reconciled = repliesOrder.compactMap { repliesById[$0] }
            if !reconciled.isEmpty {
                await onReply(reconciled)
            }
        }

        await onActivity(nil)
        return repliesOrder.compactMap { repliesById[$0] }
    }

    // MARK: - Authenticated Media Download (for Generated Images / Files)

    public func resolveMediaParts(
        credentials: DotDirectCredentials,
        parts: [SyncedMediaPart]
    ) async -> [SyncedMediaPart] {
        guard !parts.isEmpty else { return [] }
        var resolved: [SyncedMediaPart] = []
        for part in parts {
            if part.path.hasPrefix("data:") {
                resolved.append(part)
                continue
            }
            if let cached = mediaDataURLCache[part.path] {
                resolved.append(cached)
                continue
            }
            if part.kind == "image",
               let downloaded = await downloadImageAsDataURL(credentials: credentials, part: part) {
                if mediaDataURLCache.count > 64 { mediaDataURLCache.removeAll() }
                mediaDataURLCache[part.path] = downloaded
                resolved.append(downloaded)
            } else {
                resolved.append(part)
            }
        }
        return resolved
    }

    private func downloadImageAsDataURL(
        credentials: DotDirectCredentials,
        part: SyncedMediaPart
    ) async -> SyncedMediaPart? {
        let activeCreds = (try? await ensureFreshCredentials(credentials)) ?? credentials
        var targetURLString = part.path
        if let fileId = DotDirectProtocol.extractFileId(from: targetURLString) {
            if let resolved = await resolveAssetPointerDownloadURL(credentials: activeCreds, fileId: fileId) {
                targetURLString = resolved
            } else if targetURLString.hasPrefix("dotfile://")
                        || targetURLString.hasPrefix("file-service://")
                        || targetURLString.hasPrefix("sediment://") {
                return nil
            }
        }

        guard let url = URL(string: targetURLString),
              let scheme = url.scheme?.lowercased(), scheme == "https" else {
            return nil
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        let host = (url.host ?? "").lowercased()
        let isOpenAIHost = host == "chatgpt.com"
            || host.hasSuffix(".chatgpt.com")
            || host == "openai.com"
            || host.hasSuffix(".openai.com")
        if isOpenAIHost {
            for (k, v) in DotDirectProtocol.buildBackendAPIHeaders(credentials: activeCreds) {
                if k.lowercased() == "accept" { continue }
                req.setValue(v, forHTTPHeaderField: k)
            }
            req.setValue("image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        } else {
            req.setValue(DotDirectAuth.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        }

        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            guard !data.isEmpty, data.count <= maxMediaBytes else { return nil }
            let headerMime = http.value(forHTTPHeaderField: "Content-Type")?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let mime = (headerMime?.contains("/") == true ? headerMime : nil) ?? part.mimeType ?? "image/png"
            guard mime.hasPrefix("image/") else { return nil }
            let dataUrl = "data:\(mime);base64,\(data.base64EncodedString())"
            return SyncedMediaPart(
                kind: "image",
                path: dataUrl,
                name: part.name ?? "dot-image.png",
                mimeType: mime
            )
        } catch {
            return nil
        }
    }

    private func resolveAssetPointerDownloadURL(
        credentials: DotDirectCredentials,
        fileId: String
    ) async -> String? {
        let encoded = encodePathSegment(fileId)
        let candidatePaths: [(String, [String: String]?)] = [
            ("/files/download/\(encoded)", ["inline": "false"]),
            ("/files/download/\(encoded)", nil),
            ("/files/\(encoded)/download", nil)
        ]
        for (path, query) in candidatePaths {
            if let raw = try? await callAPI(credentials: credentials, method: "GET", path: path, query: query),
               let dl = DotDirectProtocol.extractDownloadURL(from: raw) {
                return dl
            }
        }
        return nil
    }

    // MARK: - Codex App-Server WebSocket (`model/list`, `turn/start`, `thread/read`)

    public func listModels(
        credentials: DotDirectCredentials,
        forceRefresh: Bool = false
    ) async throws -> [DotDirectModelOption] {
        let accountKey = credentials.chatgptAccountId ?? credentials.email ?? "default"
        if !forceRefresh,
           let cached = modelsCache,
           cached.accountKey == accountKey,
           Date().timeIntervalSince(cached.fetchedAt) < modelsTTL {
            return cached.models
        }

        let params: [String: Any] = [
            "includeHidden": true,
            "cursor": NSNull(),
            "limit": 100
        ]
        let result = try await performAppServerUnaryRPC(
            credentials: credentials,
            method: "model/list",
            params: params
        )
        let models = result.map { DotDirectProtocol.parseModels(from: $0) } ?? []
        modelsCache = (accountKey, models, Date())
        return models
    }

    public func readNativeThread(
        credentials: DotDirectCredentials,
        threadId: String,
        botId: String,
        accountId: String
    ) async throws -> [SyncedMessage] {
        guard !threadId.isEmpty else { return [] }
        let result = try await performAppServerUnaryRPC(
            credentials: credentials,
            method: "thread/read",
            params: ["threadId": threadId]
        )
        guard let result else { return [] }
        return DotDirectProtocol.parseNativeThreadMessages(from: result, botId: botId, accountId: accountId)
    }

    public func streamNativeTurn(
        credentials: DotDirectCredentials,
        text: String,
        threadId requestedThreadId: String?,
        model: String,
        effort: String = "medium",
        turnKey: String? = nil,
        onUpdate: @escaping @Sendable (DotNativeTurnUpdate) async -> Void
    ) async throws -> DotNativeTurnUpdate {
        let activeCreds = try await ensureFreshCredentials(credentials)
        let prepared = try await openNativeThread(
            credentials: activeCreds,
            requestedThreadId: requestedThreadId,
            model: model
        )
        let ws = prepared.ws
        let activeThreadId = prepared.threadId
        var nextId = prepared.nextId
        let trackingKey = turnKey ?? UUID().uuidString
        defer {
            activeNativeTurns.removeValue(forKey: trackingKey)
            ws.cancel(with: .normalClosure, reason: nil)
        }

        activeNativeTurns[trackingKey] = ActiveNativeTurn(ws: ws, threadId: activeThreadId, turnId: nil)

        let turnStartId = nextId
        nextId += 1
        let turnParams = DotDirectProtocol.buildTurnStartParams(
            threadId: activeThreadId,
            text: text,
            model: model,
            effort: effort
        )
        try await sendRPC(ws: ws, id: turnStartId, method: "turn/start", params: turnParams)

        let accumulator = DotNativeStreamAccumulator(threadId: activeThreadId)
        let startedAt = Date()

        func sendUncancelledInterruptIfPossible() async {
            guard let remoteTurn = accumulator.remoteTurnId, !remoteTurn.isEmpty else { return }
            let params = DotDirectProtocol.buildTurnInterruptParams(threadId: activeThreadId, turnId: remoteTurn)
            let payload: [String: Any] = [
                "jsonrpc": "2.0",
                "id": 999,
                "method": "turn/interrupt",
                "params": params
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
                  let jsonText = String(data: data, encoding: .utf8) else {
                return
            }
            let sendTask = Task.detached {
                try? await ws.send(.string(jsonText))
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            _ = await sendTask.value
        }

        while Date().timeIntervalSince(startedAt) < Self.nativeTurnWatchLimitSeconds {
            if Task.isCancelled {
                await sendUncancelledInterruptIfPossible()
                throw DotDirectError.cancelled
            }

            let frame: [String: Any]
            do {
                frame = try await receiveJSONFrame(ws: ws)
            } catch is CancellationError {
                await sendUncancelledInterruptIfPossible()
                throw DotDirectError.cancelled
            } catch let err as DotDirectError {
                if case .cancelled = err {
                    await sendUncancelledInterruptIfPossible()
                }
                throw err
            } catch {
                if !accumulator.text.isEmpty {
                    return accumulator.makeSnapshot(done: true)
                }
                throw DotDirectError.network(error.localizedDescription)
            }

            if let respId = frame["id"] as? Int, respId == turnStartId {
                if let errObj = frame["error"] as? [String: Any] {
                    let msg = (errObj["message"] as? String) ?? "Dot turn/start failed"
                    throw DotDirectError.httpError(400, msg)
                }
                if let resObj = frame["result"] as? [String: Any],
                   let turnObj = resObj["turn"] as? [String: Any],
                   let tid = turnObj["id"] as? String, !tid.isEmpty {
                    activeNativeTurns[trackingKey]?.turnId = tid
                    // Follow this turn only, not one that was already running in the thread.
                    accumulator.pinTurn(tid)
                }
                continue
            }

            guard let method = frame["method"] as? String else { continue }
            let params = frame["params"] as? [String: Any] ?? [:]
            let outcome = accumulator.push(method: method, params: params)
            if let remoteTurn = accumulator.remoteTurnId, !remoteTurn.isEmpty {
                activeNativeTurns[trackingKey]?.turnId = remoteTurn
            }
            switch outcome {
            case .ignored:
                continue
            case .failed(let msg):
                throw DotDirectError.httpError(400, msg)
            case .update(let snap):
                if snap.done, snap.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    // The turn ended without streaming any text. Dot may still have written its
                    // reply to the thread, so read it back before reporting an empty turn.
                    let recovered = await readLatestNativeReplyText(credentials: activeCreds, threadId: activeThreadId)
                    guard !recovered.isEmpty else {
                        throw DotDirectError.emptyReply(accumulator.completionStatus)
                    }
                    let filled = DotNativeTurnUpdate(
                        messageId: snap.messageId,
                        threadId: snap.threadId,
                        text: recovered,
                        thought: snap.thought,
                        tools: snap.tools,
                        done: true
                    )
                    await onUpdate(filled)
                    return filled
                }
                await onUpdate(snap)
                if snap.done {
                    return snap
                }
            }
        }

        throw DotDirectError.turnTimedOut
    }

    /// Opens the App-Server socket and starts or resumes the thread. Nothing has been asked of
    /// Dot at this point, so a dropped connection is retried once on a fresh socket.
    private func openNativeThread(
        credentials: DotDirectCredentials,
        requestedThreadId: String?,
        model: String
    ) async throws -> (ws: URLSessionWebSocketTask, threadId: String, nextId: Int) {
        var attempt = 0
        while true {
            let ws = openAppServerWebSocket(credentials: credentials)
            do {
                let ready = try await prepareNativeThread(ws: ws, requestedThreadId: requestedThreadId, model: model)
                return (ws, ready.threadId, ready.nextId)
            } catch {
                ws.cancel(with: .normalClosure, reason: nil)
                guard attempt == 0, Self.isRetryableConnectionError(error) else { throw error }
                attempt += 1
                try await Task.sleep(nanoseconds: 700_000_000)
            }
        }
    }

    /// True for a connection that dropped or could not be made, as opposed to an answer from
    /// the server or a cancellation.
    static func isRetryableConnectionError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let dotError = error as? DotDirectError {
            if case .network = dotError { return true }
            return false
        }
        if let urlError = error as? URLError { return urlError.code != .cancelled }
        return (error as NSError).domain == NSPOSIXErrorDomain
    }

    /// The reply Dot wrote for the latest user message of a thread, read back from the server.
    private func readLatestNativeReplyText(credentials: DotDirectCredentials, threadId: String) async -> String {
        guard !threadId.isEmpty,
              let result = try? await performAppServerUnaryRPC(
                  credentials: credentials,
                  method: "thread/read",
                  params: ["threadId": threadId, "includeTurns": true]
              ) else { return "" }
        return DotDirectProtocol.latestNativeReplyText(from: result)
    }

    private func prepareNativeThread(
        ws: URLSessionWebSocketTask,
        requestedThreadId: String?,
        model: String
    ) async throws -> (threadId: String, nextId: Int) {
        var nextId = 1
        let initId = nextId
        nextId += 1
        let clientInfo: [String: Any] = ["name": "chatgpt-web", "title": "ChatGPT Dot", "version": "1.0.0"]
        let caps: [String: Any] = ["experimentalApi": true]
        try await sendRPC(ws: ws, id: initId, method: "initialize", params: ["clientInfo": clientInfo, "capabilities": caps])
        _ = try await waitForRPCResponse(ws: ws, expectedId: initId)
        try await sendNotification(ws: ws, method: "initialized")

        var activeThreadId = ""
        if let requested = requestedThreadId?.trimmingCharacters(in: .whitespacesAndNewlines), !requested.isEmpty {
            let resumeId = nextId
            nextId += 1
            let resumeParams = DotDirectProtocol.buildThreadResumeParams(threadId: requested, model: model)
            try await sendRPC(ws: ws, id: resumeId, method: "thread/resume", params: resumeParams)
            if let res = try? await waitForRPCResponse(ws: ws, expectedId: resumeId),
               let dict = res as? [String: Any],
               let thread = dict["thread"] as? [String: Any],
               let tid = thread["id"] as? String, !tid.isEmpty {
                activeThreadId = tid
            } else {
                activeThreadId = requested
            }
        }
        if activeThreadId.isEmpty {
            let startId = nextId
            nextId += 1
            let startParams = DotDirectProtocol.buildThreadStartParams(model: model)
            try await sendRPC(ws: ws, id: startId, method: "thread/start", params: startParams)
            let res = try await waitForRPCResponse(ws: ws, expectedId: startId)
            if let dict = res as? [String: Any],
               let thread = dict["thread"] as? [String: Any],
               let tid = thread["id"] as? String, !tid.isEmpty {
                activeThreadId = tid
            } else {
                activeThreadId = UUID().uuidString.lowercased()
            }
        }

        return (activeThreadId, nextId)
    }

    private func performAppServerUnaryRPC(
        credentials: DotDirectCredentials,
        method: String,
        params: [String: Any]
    ) async throws -> Any? {
        let activeCreds = try await ensureFreshCredentials(credentials)
        let ws = openAppServerWebSocket(credentials: activeCreds)
        defer { ws.cancel(with: .normalClosure, reason: nil) }

        let clientInfo: [String: Any] = ["name": "chatgpt-web", "title": "ChatGPT Dot", "version": "1.0.0"]
        let caps: [String: Any] = ["experimentalApi": true]
        try await sendRPC(ws: ws, id: 1, method: "initialize", params: ["clientInfo": clientInfo, "capabilities": caps])
        _ = try await waitForRPCResponse(ws: ws, expectedId: 1)
        try await sendNotification(ws: ws, method: "initialized")

        try await sendRPC(ws: ws, id: 2, method: method, params: params)
        return try await waitForRPCResponse(ws: ws, expectedId: 2)
    }

    private func openAppServerWebSocket(credentials: DotDirectCredentials) -> URLSessionWebSocketTask {
        var req = URLRequest(url: DotDirectProtocol.appServerWSURL)
        req.setValue(DotDirectAuth.origin, forHTTPHeaderField: "Origin")
        req.setValue(DotDirectAuth.safariUserAgent, forHTTPHeaderField: "User-Agent")
        let protocols = DotDirectProtocol.appServerSubprotocols(accessToken: credentials.accessToken)
        req.setValue(protocols.joined(separator: ", "), forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let ws = session.webSocketTask(with: req)
        ws.resume()
        return ws
    }

    private func sendRPC(ws: URLSessionWebSocketTask, id: Int, method: String, params: [String: Any]) async throws {
        let payload: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let text = String(data: data, encoding: .utf8) else {
            throw DotDirectError.network("Failed to encode Dot JSON-RPC request")
        }
        try await ws.send(.string(text))
    }

    private func sendNotification(ws: URLSessionWebSocketTask, method: String) async throws {
        let payload: [String: Any] = ["jsonrpc": "2.0", "method": method]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        try await ws.send(.string(text))
    }

    private func waitForRPCResponse(ws: URLSessionWebSocketTask, expectedId: Int) async throws -> Any? {
        for _ in 0..<64 {
            try Task.checkCancellation()
            let frame = try await receiveJSONFrame(ws: ws)
            if let id = frame["id"] as? Int, id == expectedId {
                if let errObj = frame["error"] as? [String: Any] {
                    let code = (errObj["code"] as? Int) ?? 400
                    let msg = (errObj["message"] as? String) ?? "Dot JSON-RPC error"
                    if code == 401 || msg.lowercased().contains("unauthorized") {
                        throw DotDirectError.unauthorized(msg)
                    }
                    throw DotDirectError.httpError(code, msg)
                }
                return frame["result"]
            }
        }
        throw DotDirectError.network("Dot App-Server RPC response timeout")
    }

    private func receiveJSONFrame(ws: URLSessionWebSocketTask) async throws -> [String: Any] {
        let message: URLSessionWebSocketTask.Message
        do {
            message = try await ws.receive()
        } catch is CancellationError {
            throw DotDirectError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw DotDirectError.cancelled
        } catch {
            if let http = ws.response as? HTTPURLResponse, http.statusCode == 401 || http.statusCode == 403 {
                throw DotDirectError.unauthorized("Dot App-Server WebSocket unauthorized (HTTP \(http.statusCode))")
            }
            throw DotDirectError.network(error.localizedDescription)
        }
        let data: Data
        switch message {
        case .string(let s): data = Data(s.utf8)
        case .data(let d): data = d
        @unknown default: return [:]
        }
        return (try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]) ?? [:]
    }

    // MARK: - Internal REST Helpers

    private func callAPI(
        credentials: DotDirectCredentials,
        method: String,
        path: String,
        query: [String: String]? = nil,
        jsonBody: [String: Any]? = nil,
        allowRefreshRetry: Bool = true
    ) async throws -> Any {
        let activeCreds = try await ensureFreshCredentials(credentials)
        let relPath = path.hasPrefix("/") ? path : "/\(path)"
        var comps = URLComponents(string: "\(DotDirectProtocol.apiBase)\(relPath)")!
        if let query, !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var req = makeAPIRequest(url: comps.url!, method: method, credentials: activeCreds)
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody, options: [])
        }
        let (data, resp) = try await performData(req)
        guard let http = resp as? HTTPURLResponse else {
            throw DotDirectError.network("Invalid HTTP response from ChatGPT Dot API")
        }
        if http.statusCode == 401 {
            if allowRefreshRetry && activeCreds.canRefreshOAuth {
                let refreshed = try await ensureFreshCredentials(activeCreds, forceRefresh: true)
                return try await callAPI(
                    credentials: refreshed,
                    method: method,
                    path: path,
                    query: query,
                    jsonBody: jsonBody,
                    allowRefreshRetry: false
                )
            }
            throw DotDirectError.unauthorized(
                String(localized: "Dot.Direct.SessionExpired", defaultValue: "Your ChatGPT Dot sign-in expired. Please sign in again.")
            )
        }
        if http.statusCode == 429 {
            throw DotDirectError.rateLimited
        }
        let parsed: Any = (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
            ?? (String(data: data, encoding: .utf8) ?? "")
        guard (200...299).contains(http.statusCode) else {
            let detail: String = {
                if let obj = parsed as? [String: Any], let d = obj["detail"] {
                    return "\(d)"
                }
                if let s = parsed as? String, !s.isEmpty {
                    return String(s.prefix(180))
                }
                return "HTTP \(http.statusCode)"
            }()
            throw DotDirectError.httpError(http.statusCode, detail)
        }
        return parsed
    }

    private func makeAPIRequest(url: URL, method: String, credentials: DotDirectCredentials) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        for (header, value) in DotDirectProtocol.buildBackendAPIHeaders(credentials: credentials) {
            req.setValue(value, forHTTPHeaderField: header)
        }
        return req
    }

    private func performData(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: request)
        } catch is CancellationError {
            throw DotDirectError.cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            throw DotDirectError.cancelled
        } catch {
            throw DotDirectError.network(error.localizedDescription)
        }
    }

    private func encodePathSegment(_ raw: String) -> String {
        raw.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? raw
    }

    private static func decodeDataURLBytes(_ dataURL: String) -> Data? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let b64 = String(dataURL[dataURL.index(after: comma)...])
        return Data(base64Encoded: b64, options: [.ignoreUnknownCharacters])
    }
}

private actor DotSSEEventBox {
    private var buffer: [DotCalpicoEvent] = []

    func push(_ event: DotCalpicoEvent) {
        buffer.append(event)
    }

    func drain() -> [DotCalpicoEvent] {
        guard !buffer.isEmpty else { return [] }
        let out = buffer
        buffer.removeAll(keepingCapacity: true)
        return out
    }
}
