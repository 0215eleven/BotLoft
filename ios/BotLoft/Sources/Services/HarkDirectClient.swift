import Foundation

public enum HarkDirectError: LocalizedError, Equatable {
    case notSignedIn
    case sessionExpired
    case missingConversation
    case streamUnavailable
    case httpError(status: Int, message: String)
    case timedOut
    case cancelled
    case invalidResponse

    public var isAuthFailure: Bool {
        switch self {
        case .notSignedIn, .sessionExpired:
            return true
        case .httpError(let status, _):
            return status == 401 || status == 403
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return String(localized: "Hark.Direct.NotSignedIn", defaultValue: "Sign in to Hark to chat directly from this iPhone.")
        case .sessionExpired:
            return String(localized: "Hark.Direct.SessionExpired", defaultValue: "Your Hark sign-in expired. Please sign in again.")
        case .missingConversation:
            return String(localized: "Hark.Direct.MissingConversation", defaultValue: "Could not resolve an active Hark project.")
        case .streamUnavailable:
            return String(localized: "Hark.Direct.StreamUnavailable", defaultValue: "Hark live stream unavailable.")
        case .httpError(let status, let message):
            return message.isEmpty ? "Hark API error (\(status))" : message
        case .timedOut:
            return String(localized: "Hark.Direct.TimedOut", defaultValue: "Timed out waiting for Hark to reply.")
        case .cancelled:
            return String(localized: "Hark.Direct.Cancelled", defaultValue: "Stopped waiting for reply.")
        case .invalidResponse:
            return String(localized: "Hark.Direct.InvalidResponse", defaultValue: "Received an invalid response from Hark.")
        }
    }
}

public struct HarkVerifiedAccount: Equatable, Sendable {
    public let handle: String?
    public let displayName: String?
    public let userId: String?
}

public struct HarkWatchResult: Equatable, Sendable {
    public let outcome: HarkReplyOutcome
    public let reply: HarkChatMessage?
    public let errorMessage: String?
}

/// Native iOS direct client for Hark (`/api/auth/get-session`, `/api/messages/send`,
/// `/api/sync/conversation` SSE with `/api/sync/poll` fallback).
///
/// Uses an ephemeral URLSession with explicit Keychain `Cookie` headers and NEVER logs
/// cookies or session tokens.
public actor HarkDirectClient {
    public static let shared = HarkDirectClient()

    private let session: URLSession
    private let streamSession: URLSession

    public init() {
        let restConfig = URLSessionConfiguration.ephemeral
        restConfig.httpShouldSetCookies = false
        restConfig.httpCookieStorage = nil
        restConfig.urlCache = nil
        restConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        restConfig.timeoutIntervalForRequest = 30
        restConfig.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: restConfig)

        let sseConfig = URLSessionConfiguration.ephemeral
        sseConfig.httpShouldSetCookies = false
        sseConfig.httpCookieStorage = nil
        sseConfig.urlCache = nil
        sseConfig.requestCachePolicy = .reloadIgnoringLocalCacheData
        sseConfig.timeoutIntervalForRequest = 60
        sseConfig.timeoutIntervalForResource = 360
        self.streamSession = URLSession(configuration: sseConfig)
    }

    // MARK: - Public API

    /// Verifies that the Keychain cookies represent a valid signed-in Hark session.
    public func verifySession(credentials: HarkDirectCredentials) async throws -> HarkVerifiedAccount {
        let data = try await performRequest(
            path: "/auth/get-session",
            method: "GET",
            credentials: credentials
        )
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HarkDirectError.sessionExpired
        }
        let container: [String: Any]
        if json["user"] != nil || json["session"] != nil {
            container = json
        } else if let inner = json["data"] as? [String: Any],
                  inner["user"] != nil || inner["session"] != nil {
            container = inner
        } else {
            throw HarkDirectError.sessionExpired
        }

        guard let user = container["user"] as? [String: Any] else {
            throw HarkDirectError.sessionExpired
        }
        let email = (user["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (user["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let userId = (user["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return HarkVerifiedAccount(
            handle: (email?.isEmpty == false ? email : nil) ?? (name?.isEmpty == false ? name : nil),
            displayName: (name?.isEmpty == false ? name : nil) ?? (email?.isEmpty == false ? email : nil),
            userId: userId?.isEmpty == false ? userId : nil
        )
    }

    /// Resolves the user's main Hark conversation ID when no active project ID is cached.
    public func resolveMainConversationId(credentials: HarkDirectCredentials) async throws -> String {
        let data = try await performRequest(
            path: "/conversations/main",
            method: "GET",
            query: ["timezone": TimeZone.current.identifier],
            credentials: credentials
        )
        let json = try? JSONSerialization.jsonObject(with: data)
        guard let cid = harkConversationId(from: json) else {
            throw HarkDirectError.missingConversation
        }
        return cid
    }

    /// Lists all Hark projects (conversations) directly via `GET /api/conversations`.
    public func listProjects(credentials: HarkDirectCredentials) async throws -> [SyncedHarkProject] {
        let data = try await performRequest(
            path: "/conversations",
            method: "GET",
            credentials: credentials
        )
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) else {
            throw HarkDirectError.invalidResponse
        }
        return try parseHarkProjects(from: json)
    }

    /// Creates a new Hark project via `POST /api/conversations` with required `autoTitle` and `timezone`.
    public func createProject(
        credentials: HarkDirectCredentials,
        title: String?
    ) async throws -> String {
        let payload = buildHarkCreateProjectBody(title: title, timezone: TimeZone.current.identifier)
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await performRequest(
            path: "/conversations",
            method: "POST",
            body: body,
            credentials: credentials
        )
        let json = data.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: data))
        guard let cid = harkConversationId(from: json, allowMain: false) else {
            throw HarkDirectError.missingConversation
        }
        return cid
    }

    /// Fetches the current project's transcript via `/api/sync/poll?first=1`.
    public func fetchHistory(
        credentials: HarkDirectCredentials,
        conversationId: String
    ) async throws -> [HarkChatMessage] {
        let pollRes = try await pollConversation(
            credentials: credentials,
            conversationId: conversationId,
            managerId: UUID().uuidString.lowercased(),
            first: true,
            cursor: nil,
            floor: nil
        )
        let state = HarkConversationSyncState()
        for frame in pollRes.frames {
            state.applyFrame(frame)
        }
        return state.orderedMessages()
    }

    /// Sends a text message to the specified Hark project (`POST /api/messages/send?cid=<cid>`).
    public func sendMessage(
        credentials: HarkDirectCredentials,
        conversationId: String,
        text: String,
        attachments: [MobileOutboundAttachment] = []
    ) async throws -> HarkSendAck {
        let idempotencyKey = UUID().uuidString.lowercased()
        let responseMessageId = UUID().uuidString.lowercased()
        var payload: [String: Any] = [
            "timezone": TimeZone.current.identifier,
            "conversationId": conversationId,
            "message": text,
            "idempotencyKey": idempotencyKey,
            "responseMessageId": responseMessageId
        ]
        if !attachments.isEmpty {
            payload["attachments"] = try await uploadAttachments(
                attachments,
                conversationId: conversationId,
                credentials: credentials
            )
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        let data = try await performRequest(
            path: "/messages/send",
            method: "POST",
            query: ["cid": conversationId],
            body: body,
            credentials: credentials
        )
        let json = data.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: data))
        return HarkSendAck.parse(
            responseJSON: json,
            clientIdempotencyKey: idempotencyKey,
            clientResponseMessageId: responseMessageId
        )
    }

    /// Uploads attachments the way the Hark web app does: ask for a presigned upload, PUT the
    /// bytes straight to storage, then finalize. Returns the attachment objects for `/messages/send`.
    /// Flow adapted from ldjx7/multi-agent-account-manager `protocol_hark.rs` (Apache-2.0).
    private func uploadAttachments(
        _ attachments: [MobileOutboundAttachment],
        conversationId: String,
        credentials: HarkDirectCredentials
    ) async throws -> [[String: Any]] {
        var uploaded: [[String: Any]] = []
        for attachment in attachments {
            guard let bytes = Self.attachmentBytes(fromDataURL: attachment.dataUrl), !bytes.isEmpty else {
                throw HarkDirectError.httpError(status: 0, message: Self.uploadFailedMessage(for: attachment.name))
            }
            let trimmedMime = attachment.mimeType.trimmingCharacters(in: .whitespacesAndNewlines)
            let mime = trimmedMime.isEmpty ? "application/octet-stream" : trimmedMime

            let presignBody = try JSONSerialization.data(withJSONObject: [
                "filename": attachment.name,
                "content_type": mime,
                "size": bytes.count
            ] as [String: Any])
            let presignData = try await performRequest(
                path: "/files/upload/\(conversationId)/presign",
                method: "POST",
                body: presignBody,
                credentials: credentials
            )
            guard let presign = (try? JSONSerialization.jsonObject(with: presignData)) as? [String: Any],
                  let uploadURLString = Self.nonEmptyString(presign["upload_url"]),
                  let uploadURL = URL(string: uploadURLString),
                  let attachmentId = Self.nonEmptyString(presign["attachment_id"]),
                  let storageKey = Self.nonEmptyString(presign["s3_key"]) else {
                throw HarkDirectError.invalidResponse
            }
            let storagePath = (presign["path"] as? String) ?? ""
            let uploadContentType = Self.nonEmptyString(presign["content_type"]) ?? mime

            // The presigned URL carries its own authorization, so no Hark cookies are sent to storage.
            var uploadRequest = URLRequest(url: uploadURL)
            uploadRequest.httpMethod = "PUT"
            uploadRequest.setValue(uploadContentType, forHTTPHeaderField: "Content-Type")
            uploadRequest.timeoutInterval = 120
            let (_, uploadResponse) = try await URLSession.shared.upload(for: uploadRequest, from: bytes)
            let uploadStatus = (uploadResponse as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(uploadStatus) else {
                throw HarkDirectError.httpError(
                    status: uploadStatus,
                    message: Self.uploadFailedMessage(for: attachment.name)
                )
            }

            let finalizeBody = try JSONSerialization.data(withJSONObject: [
                "s3_key": storageKey,
                "path": storagePath
            ])
            let finalizeData = try await performRequest(
                path: "/files/\(conversationId)/\(attachmentId)/finalize",
                method: "POST",
                body: finalizeBody,
                credentials: credentials
            )
            let finalized = ((try? JSONSerialization.jsonObject(with: finalizeData)) as? [String: Any]) ?? [:]
            uploaded.append([
                "attachment_id": Self.nonEmptyString(finalized["attachment_id"]) ?? attachmentId,
                "name": Self.nonEmptyString(finalized["name"]) ?? attachment.name,
                "media_type": Self.nonEmptyString(finalized["media_type"]) ?? uploadContentType,
                "size": (finalized["size"] as? Int) ?? bytes.count,
                "path": (finalized["path"] as? String) ?? storagePath,
                "s3_key": Self.nonEmptyString(finalized["s3_key"]) ?? storageKey,
                "kind": "file"
            ])
        }
        return uploaded
    }

    /// Raw bytes of a `data:<mime>;base64,<payload>` URL.
    static func attachmentBytes(fromDataURL dataURL: String) -> Data? {
        guard dataURL.hasPrefix("data:"), let comma = dataURL.firstIndex(of: ",") else { return nil }
        let payload = String(dataURL[dataURL.index(after: comma)...])
        return Data(base64Encoded: payload, options: [.ignoreUnknownCharacters])
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    private static func uploadFailedMessage(for name: String) -> String {
        String.localizedStringWithFormat(
            String(localized: "Hark.Direct.UploadFailed", defaultValue: "Could not upload %@ to Hark."),
            name
        )
    }

    /// Streams `/api/sync/conversation` SSE for the reply matching `sendAck`, falling back to
    /// `/api/sync/poll` if SSE times out (15s without meaningful frames; heartbeats do NOT reset
    /// the idle timer) or fails with a non-auth error.
    public func watchReply(
        credentials: HarkDirectCredentials,
        conversationId: String,
        sendAck: HarkSendAck,
        afterMessageIds: Set<String>,
        sseIdleTimeoutSeconds: TimeInterval = 15,
        turnIdleTimeoutSeconds: TimeInterval = 90,
        maxDeadlineSeconds: TimeInterval = 300,
        onUpdate: @escaping @Sendable (HarkChatMessage, Bool) async -> Void
    ) async throws -> HarkWatchResult {
        var combinedAfterIds = afterMessageIds
        combinedAfterIds.insert(sendAck.idempotencyKey)
        if let uid = sendAck.userMessageId {
            combinedAfterIds.insert(uid)
        }

        let watchSession = HarkWatchSession(
            responseMessageId: sendAck.responseMessageId,
            userMessageId: sendAck.userMessageId,
            idempotencyKey: sendAck.idempotencyKey,
            serverAssignedResponseId: sendAck.serverAssignedResponseId,
            afterMessageIds: combinedAfterIds,
            turnIdleTimeoutSeconds: turnIdleTimeoutSeconds,
            maxDeadlineSeconds: maxDeadlineSeconds,
            onUpdate: onUpdate
        )

        // Phase 1: SSE live stream (`/api/sync/conversation`)
        do {
            try await readSseStream(
                credentials: credentials,
                conversationId: conversationId,
                managerId: UUID().uuidString.lowercased(),
                idleTimeoutSeconds: sseIdleTimeoutSeconds,
                watchSession: watchSession
            )
        } catch let err as HarkDirectError where err.isAuthFailure {
            throw err
        } catch is CancellationError {
            return HarkWatchResult(outcome: .cancelled, reply: nil, errorMessage: nil)
        } catch {
            // Non-auth SSE failure or 15s idle timeout: cleanly fall back to `/api/sync/poll`.
        }

        if let terminalResult = await watchSession.terminalResult {
            return terminalResult
        }
        if Task.isCancelled {
            return HarkWatchResult(outcome: .cancelled, reply: nil, errorMessage: nil)
        }

        // Phase 2: `/api/sync/poll` fallback loop
        await watchSession.enterPollMode()
        let pollManagerId = UUID().uuidString.lowercased()
        var cursor: String?
        var floor: String?
        var isFirst = true
        var consecutiveFailures = 0

        while !Task.isCancelled {
            let keepGoing = await watchSession.shouldContinue()
            if !keepGoing { break }
            var sleepSeconds: TimeInterval = 1.2
            do {
                let pollRes = try await pollConversation(
                    credentials: credentials,
                    conversationId: conversationId,
                    managerId: pollManagerId,
                    first: isFirst,
                    cursor: cursor,
                    floor: floor
                )
                consecutiveFailures = 0
                isFirst = false
                if let nextCursor = pollRes.cursor, !nextCursor.isEmpty { cursor = nextCursor }
                if let nextFloor = pollRes.floor, !nextFloor.isEmpty { floor = nextFloor }

                for frame in pollRes.frames {
                    let outcome = await watchSession.handleFrame(frame)
                    if outcome.finished || Task.isCancelled { break }
                }
            } catch let err as HarkDirectError where err.isAuthFailure {
                throw err
            } catch is CancellationError {
                return HarkWatchResult(outcome: .cancelled, reply: nil, errorMessage: nil)
            } catch {
                consecutiveFailures += 1
                let backoff = 1.2 * pow(2.0, Double(min(consecutiveFailures - 1, 4)))
                sleepSeconds = min(10.0, backoff)
            }

            if Task.isCancelled { break }
            let stillGoing = await watchSession.shouldContinue()
            if !stillGoing { break }
            try? await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
        }

        if let terminalResult = await watchSession.terminalResult {
            return terminalResult
        }
        if Task.isCancelled {
            return HarkWatchResult(outcome: .cancelled, reply: nil, errorMessage: nil)
        }
        return HarkWatchResult(outcome: .timedOut, reply: nil, errorMessage: HarkDirectError.timedOut.localizedDescription)
    }

    // MARK: - Private HTTP & SSE Transport

    private struct PollResponse {
        let frames: [String]
        let cursor: String?
        let floor: String?
    }

    private func pollConversation(
        credentials: HarkDirectCredentials,
        conversationId: String,
        managerId: String,
        first: Bool,
        cursor: String?,
        floor: String?
    ) async throws -> PollResponse {
        var query: [String: String] = [
            "conversationId": conversationId,
            "manager": managerId,
            "v": "2",
            "mode": "in_tab",
            "dial": "initial"
        ]
        if first { query["first"] = "1" }
        if let cursor, !cursor.isEmpty { query["cursor"] = cursor }
        if let floor, !floor.isEmpty { query["floor"] = floor }

        let data = try await performRequest(
            path: "/sync/poll",
            method: "GET",
            query: query,
            credentials: credentials
        )
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return PollResponse(frames: [], cursor: cursor, floor: floor)
        }
        let frames = json["frames"] as? [String] ?? []
        return PollResponse(
            frames: frames,
            cursor: json["cursor"] as? String,
            floor: json["floor"] as? String
        )
    }

    private func readSseStream(
        credentials: HarkDirectCredentials,
        conversationId: String,
        managerId: String,
        idleTimeoutSeconds: TimeInterval,
        watchSession: HarkWatchSession
    ) async throws {
        let request = try buildRequest(
            path: "/sync/conversation",
            method: "GET",
            query: [
                "conversationId": conversationId,
                "manager": managerId,
                "dial": "initial",
                "v": "2",
                "mode": "in_tab",
                "ids": "1",
                "beat": "5"
            ],
            body: nil,
            credentials: credentials,
            extraHeaders: [
                "Accept": "text/event-stream",
                "Cache-Control": "no-cache"
            ]
        )

        let streamBridge = HarkSseStreamBridge(session: streamSession)
        let chunks = streamBridge.start(request: request)
        let idleTracker = SseIdleTracker()

        // Watchdog cancels ONLY the SSE bridge when `idleTimeoutSeconds` passes without an
        // applied message frame (heartbeats do NOT touch `idleTracker`).
        let watchdog = Task {
            let stepNs: UInt64 = 500_000_000
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: stepNs)
                if Task.isCancelled { break }
                let elapsed = await idleTracker.elapsedSeconds()
                let timedOut = await watchSession.isTimedOut()
                if elapsed >= idleTimeoutSeconds || timedOut {
                    streamBridge.cancel()
                    break
                }
            }
        }
        defer {
            watchdog.cancel()
            streamBridge.cancel()
        }

        var parser = HarkSseParser()
        var utf8Remainder = Data()

        for try await chunk in chunks {
            if Task.isCancelled { throw CancellationError() }
            utf8Remainder.append(chunk)
            let (decoded, leftover) = Self.decodeValidUtf8Prefix(utf8Remainder)
            utf8Remainder = leftover
            guard !decoded.isEmpty else { continue }

            let frames = try parser.feed(decoded)
            for frame in frames where frame.event == "message" && !frame.data.isEmpty {
                let outcome = await watchSession.handleFrame(frame.data)
                if outcome.applied {
                    await idleTracker.markActivity()
                }
                if outcome.finished {
                    streamBridge.cancel()
                    return
                }
            }
        }
    }

    private func performRequest(
        path: String,
        method: String,
        query: [String: String] = [:],
        body: Data? = nil,
        credentials: HarkDirectCredentials
    ) async throws -> Data {
        let extra = body != nil ? ["Content-Type": "application/json"] : [:]
        let request = try buildRequest(
            path: path,
            method: method,
            query: query,
            body: body,
            credentials: credentials,
            extraHeaders: extra
        )

        let maxAttempts = method == "GET" ? 2 : 1
        var lastError: Error = HarkDirectError.invalidResponse

        for attempt in 0..<maxAttempts {
            if attempt > 0 {
                try await Task.sleep(nanoseconds: UInt64(350 * attempt) * 1_000_000)
            }
            if Task.isCancelled { throw CancellationError() }
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw HarkDirectError.invalidResponse
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    throw HarkDirectError.sessionExpired
                }
                if !(200...299).contains(http.statusCode) {
                    let msg = Self.extractErrorMessage(from: data, statusCode: http.statusCode)
                    let err = HarkDirectError.httpError(status: http.statusCode, message: msg)
                    if [429, 502, 503, 504].contains(http.statusCode) && attempt + 1 < maxAttempts {
                        lastError = err
                        continue
                    }
                    throw err
                }
                return data
            } catch let err as HarkDirectError {
                throw err
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if attempt + 1 >= maxAttempts {
                    throw error
                }
            }
        }
        throw lastError
    }

    private func buildRequest(
        path: String,
        method: String,
        query: [String: String],
        body: Data?,
        credentials: HarkDirectCredentials,
        extraHeaders: [String: String]
    ) throws -> URLRequest {
        let cookieHeader = credentials.cookieHeaderValue()
        guard !cookieHeader.isEmpty else {
            throw HarkDirectError.notSignedIn
        }
        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        guard var components = URLComponents(string: "\(HarkDirectAuth.apiBase)\(cleanPath)") else {
            throw HarkDirectError.invalidResponse
        }
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else {
            throw HarkDirectError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let localeId = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")
        request.setValue(HarkDirectAuth.origin, forHTTPHeaderField: "Origin")
        request.setValue("\(HarkDirectAuth.origin)/", forHTTPHeaderField: "Referer")
        request.setValue(localeId.isEmpty ? "en" : localeId, forHTTPHeaderField: "X-Hark-Locale")
        request.setValue(TimeZone.current.identifier, forHTTPHeaderField: "X-Hark-Timezone")
        request.setValue(HarkDirectAuth.clientVersion, forHTTPHeaderField: "X-Hark-Client-Version")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")

        for (k, v) in extraHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }
        return request
    }

    private static func extractErrorMessage(from data: Data, statusCode: Int) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let msg = json["message"] as? String, !msg.isEmpty { return msg }
            if let err = json["error"] as? String, !err.isEmpty { return err }
        }
        return "Hark API error (\(statusCode))"
    }

    /// Decodes the longest valid UTF-8 prefix so multi-byte characters split across TCP
    /// packets are preserved intact for the next chunk.
    private static func decodeValidUtf8Prefix(_ data: Data) -> (String, Data) {
        guard !data.isEmpty else { return ("", Data()) }
        if let full = String(data: data, encoding: .utf8) {
            return (full, Data())
        }
        // Up to 3 trailing bytes can be an incomplete UTF-8 sequence.
        let maxTrim = min(3, data.count)
        for trim in 1...maxTrim {
            let prefixEnd = data.count - trim
            let prefix = data.prefix(prefixEnd)
            if let str = String(data: prefix, encoding: .utf8) {
                return (str, data.suffix(trim))
            }
        }
        return (String(decoding: data, as: UTF8.self), Data())
    }
}

// MARK: - SSE Streaming URLSession Delegate

private actor HarkWatchSession {
    private let syncState = HarkConversationSyncState()
    private var matcher: HarkReplyMatcher
    private let startedAt = Date()
    private var lastTurnActivityAt = Date()
    private let turnIdleTimeoutSeconds: TimeInterval
    private let maxDeadlineSeconds: TimeInterval
    private let onUpdate: @Sendable (HarkChatMessage, Bool) async -> Void

    private var lastText = ""
    private var usingPoll = false
    private(set) var terminalResult: HarkWatchResult?

    init(
        responseMessageId: String?,
        userMessageId: String?,
        idempotencyKey: String?,
        serverAssignedResponseId: Bool,
        afterMessageIds: Set<String>,
        turnIdleTimeoutSeconds: TimeInterval,
        maxDeadlineSeconds: TimeInterval,
        onUpdate: @escaping @Sendable (HarkChatMessage, Bool) async -> Void
    ) {
        self.matcher = HarkReplyMatcher(
            responseMessageId: responseMessageId,
            userMessageId: userMessageId,
            afterMessageIds: afterMessageIds,
            hasAfterBaseline: true,
            idempotencyKey: idempotencyKey,
            serverAssignedResponseId: serverAssignedResponseId
        )
        self.turnIdleTimeoutSeconds = turnIdleTimeoutSeconds
        self.maxDeadlineSeconds = maxDeadlineSeconds
        self.onUpdate = onUpdate
    }

    func enterPollMode() {
        usingPoll = true
    }

    func isTimedOut() -> Bool {
        let now = Date()
        return now.timeIntervalSince(startedAt) >= maxDeadlineSeconds
            || now.timeIntervalSince(lastTurnActivityAt) >= turnIdleTimeoutSeconds
    }

    func shouldContinue() -> Bool {
        terminalResult == nil && !isTimedOut()
    }

    func handleFrame(_ rawFrame: String) async -> (applied: Bool, finished: Bool) {
        if Task.isCancelled || terminalResult != nil {
            return (applied: false, finished: true)
        }
        guard syncState.applyFrame(rawFrame) else {
            return (applied: false, finished: false)
        }

        let resolvedId = matcher.resolveTargetId(in: syncState)
        let candidate = resolvedId.flatMap { syncState.messages[$0] }

        if let candidate, candidate.hasPayloadOrActivity, candidate.isAssistantRole {
            lastTurnActivityAt = Date()
            if let outcome = HarkConversationSyncState.replyOutcome(for: candidate) {
                if outcome == .completed {
                    terminalResult = HarkWatchResult(outcome: .completed, reply: candidate, errorMessage: nil)
                    await onUpdate(candidate, true)
                } else {
                    terminalResult = HarkWatchResult(
                        outcome: outcome,
                        reply: nil,
                        errorMessage: candidate.error ?? candidate.jobStatus
                    )
                }
                return (applied: true, finished: true)
            }

            // A first poll snapshot can lag behind the last SSE patch: keep monotonic text.
            if usingPoll,
               candidate.content.count < lastText.count,
               lastText.hasPrefix(candidate.content) {
                var preserved = candidate
                preserved.content = lastText
                await onUpdate(preserved, false)
                return (applied: true, finished: false)
            }
            lastText = candidate.content
            await onUpdate(candidate, false)
        } else if (syncState.narration?.isEmpty == false) || (syncState.activeActivity?.isEmpty == false) {
            lastTurnActivityAt = Date()
            let thinkingMsg = HarkChatMessage(
                id: matcher.targetId ?? "hark_thinking",
                role: "assistant",
                content: "",
                isStreaming: true,
                narration: syncState.narration
            )
            await onUpdate(thinkingMsg, false)
        }
        return (applied: true, finished: terminalResult != nil)
    }
}

private actor SseIdleTracker {
    private var lastActivity = Date()

    func markActivity() {
        lastActivity = Date()
    }

    func elapsedSeconds() -> TimeInterval {
        Date().timeIntervalSince(lastActivity)
    }
}

private final class HarkSseStreamBridge: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var streamSession: URLSession?
    private var dataTask: URLSessionDataTask?
    private var continuation: AsyncThrowingStream<Data, Error>.Continuation?
    private var cancelled = false

    init(session: URLSession) {
        self.streamSession = nil
        super.init()
        let config = session.configuration.copy() as? URLSessionConfiguration ?? .ephemeral
        self.streamSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func start(request: URLRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            self.lock.lock()
            self.continuation = continuation
            let task = self.streamSession?.dataTask(with: request)
            self.dataTask = task
            self.lock.unlock()

            continuation.onTermination = { [weak self] _ in
                self?.cancel()
            }
            task?.resume()
        }
    }

    func cancel() {
        lock.lock()
        let wasCancelled = cancelled
        cancelled = true
        let task = dataTask
        let cont = continuation
        let ses = streamSession
        dataTask = nil
        continuation = nil
        streamSession = nil
        lock.unlock()

        if !wasCancelled {
            task?.cancel()
            cont?.finish()
            ses?.invalidateAndCancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            finishWithError(HarkDirectError.streamUnavailable)
            completionHandler(.cancel)
            return
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            finishWithError(HarkDirectError.sessionExpired)
            completionHandler(.cancel)
            return
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if !(200...299).contains(http.statusCode) || !contentType.contains("text/event-stream") {
            finishWithError(HarkDirectError.streamUnavailable)
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let cont = continuation
        lock.unlock()
        cont?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let wasCancelled = cancelled
        let cont = continuation
        let ses = streamSession
        continuation = nil
        dataTask = nil
        streamSession = nil
        lock.unlock()

        if !wasCancelled {
            if let error {
                cont?.finish(throwing: error)
            } else {
                cont?.finish()
            }
        }
        ses?.finishTasksAndInvalidate()
    }

    private func finishWithError(_ error: Error) {
        lock.lock()
        cancelled = true
        let cont = continuation
        let ses = streamSession
        continuation = nil
        dataTask = nil
        streamSession = nil
        lock.unlock()

        cont?.finish(throwing: error)
        ses?.invalidateAndCancel()
    }
}
