import Foundation

public enum MuseDirectError: LocalizedError, Sendable {
    case unauthorized(String)
    case cvmRequired
    case vmUnavailable(String)
    case httpError(Int, String)
    case network(String)
    case cancelled
    case uploadFailed(String)

    public var isAuthFailure: Bool {
        switch self {
        case .unauthorized: return true
        case .httpError(let code, _): return code == 401 || code == 403
        default: return false
        }
    }

    static func controlPlaneAuthRejection(status: Int) -> MuseDirectError? {
        switch status {
        case 401:
            return .httpError(status, String(
                localized: "Muse.Direct.SessionExpiredHTTP",
                defaultValue: "Muse sign-in is no longer valid (HTTP 401). Sign in again."
            ))
        case 403:
            return .httpError(status, String(
                localized: "Muse.Direct.AccessDenied",
                defaultValue: "Muse rejected direct sign-in (HTTP 403). You can still try the official website."
            ))
        default:
            return nil
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unauthorized(let msg): return msg
        case .cvmRequired:
            return String(
                localized: "Muse.Direct.CvmRequired",
                defaultValue: "This Meta Muse VM requires confidential-VM verification. Please open Muse in the web view to complete verification."
            )
        case .vmUnavailable(let msg): return msg
        case .httpError(let code, let msg):
            return msg.isEmpty ? "Muse HTTP \(code)" : msg
        case .network(let msg): return msg
        case .cancelled:
            return String(localized: "Muse.Direct.Cancelled", defaultValue: "Generation cancelled.")
        case .uploadFailed(let msg): return msg
        }
    }
}

/// Direct iOS client for Meta Muse: HTTPS control plane (`muse.ai/api/...`) +
/// persistent `Noise_XX_25519_AESGCM_SHA256` WebSocket (`wss://hatch.metaaivm.com/v1/noise`)
/// with HTTP-over-Noise protobuf RPCs and NDJSON chat subscriptions.
/// Never prints or logs cookies, auth tokens, or notary tokens.
public actor MuseDirectClient {
    public static let shared = MuseDirectClient()

    private struct GatewayCreds: Sendable {
        let vmId: String
        let vmName: String
        let gatewayUrl: String
        let authToken: String
        let notaryToken: String?
    }

    private struct UnaryRawResponse: Sendable {
        let status: Int
        let headers: [(String, String)]
        let body: Data
    }

    private final class PendingUnaryStream {
        var status: Int?
        var headers: [(String, String)] = []
        var body = Data()
        let continuation: CheckedContinuation<UnaryRawResponse, Error>
        var finished = false

        init(continuation: CheckedContinuation<UnaryRawResponse, Error>) {
            self.continuation = continuation
        }

        func finish(_ result: Result<UnaryRawResponse, Error>) {
            guard !finished else { return }
            finished = true
            switch result {
            case .success(let val): continuation.resume(returning: val)
            case .failure(let err): continuation.resume(throwing: err)
            }
        }
    }

    private final class ActiveSubscriptionStream {
        var status: Int?
        var lineBuffer = ""
        let onLine: @Sendable (Data) -> Void
        let onFinish: @Sendable (Error?) -> Void
        var finished = false

        init(onLine: @escaping @Sendable (Data) -> Void, onFinish: @escaping @Sendable (Error?) -> Void) {
            self.onLine = onLine
            self.onFinish = onFinish
        }

        func finish(_ error: Error?) {
            guard !finished else { return }
            finished = true
            onFinish(error)
        }
    }

    private let session: URLSession
    private let nodeId = "ios-\(UUID().uuidString.lowercased())"
    private var cachedLease: (vmId: String, vmName: String, gatewayUrl: String)?
    private var wakeRetry = 0

    // Persistent Noise WS state
    private var wsTask: URLSessionWebSocketTask?
    private var transport: MuseNoiseTransport?
    private var receiveTask: Task<Void, Never>?
    private var activeCredsAccountKey: String = ""
    private var pendingUnaries: [Int64: PendingUnaryStream] = [:]
    private var activeSubscriptions: [Int64: ActiveSubscriptionStream] = [:]

    // Shared `chat.subscribe` channel for receiving streaming assistant events
    private var chatSubscribeStreamId: Int64?
    private var chatSubscribeReady = false
    private var eventListeners: [UUID: @Sendable (Data) -> Void] = [:]

    // Cached downloaded workspace images (`path` -> `SyncedMediaPart` with inline `data:` URI)
    private var mediaDataURLCache: [String: SyncedMediaPart] = [:]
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

    public func clearCaches() {
        disconnectGateway(error: MuseDirectError.cancelled)
        cachedLease = nil
        wakeRetry = 0
        mediaDataURLCache.removeAll()
    }

    // MARK: - Control Plane (`https://muse.ai`)

    public func verifyAuth(cookies: [MuseDirectCookie]) async throws -> MuseDirectCredentials {
        let temp = MuseDirectCredentials(cookies: cookies)
        let data = try await postControlPlane(credentials: temp, path: "/api/auth/check", body: [:])
        guard let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
              obj["ok"] as? Bool == true else {
            throw MuseDirectError.unauthorized(
                String(localized: "Muse.Direct.SessionIncomplete", defaultValue: "Sign-in is not complete yet. Finish signing in on muse.ai first.")
            )
        }
        let viewerId = (obj["viewer_id"] as? String) ?? (obj["viewer_id"] as? NSNumber)?.stringValue
        var creds = MuseDirectCredentials(
            cookies: cookies,
            viewerId: viewerId?.isEmpty == true ? nil : viewerId,
            displayName: nil,
            savedAt: Date().timeIntervalSince1970
        )
        // Best-effort: fetch agent persona name once signed in.
        if let name = try? await fetchIdentityName(credentials: creds), !name.isEmpty {
            creds = MuseDirectCredentials(
                cookies: cookies,
                viewerId: creds.viewerId,
                displayName: name,
                savedAt: creds.savedAt
            )
        }
        return creds
    }

    private func postControlPlane(
        credentials: MuseDirectCredentials,
        path: String,
        body: [String: Any]
    ) async throws -> Data {
        let cookieHeader = credentials.cookieHeaderValue(forHost: "muse.ai")
        guard !cookieHeader.isEmpty else {
            throw MuseDirectError.unauthorized(
                String(localized: "Muse.Direct.MissingCookies", defaultValue: "Sign in to muse.ai first.")
            )
        }
        guard let url = URL(string: "\(MuseDirectAuth.origin)\(path)") else {
            throw MuseDirectError.network("Invalid Muse control plane URL")
        }

        var lastError: Error = MuseDirectError.network("Muse control plane request failed")
        for attempt in 0..<3 {
            if attempt > 0 {
                try await Task.sleep(nanoseconds: UInt64(300 * attempt) * 1_000_000)
            }
            try Task.checkCancellation()

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("en-US,en;q=0.9,zh-CN;q=0.8", forHTTPHeaderField: "Accept-Language")
            req.setValue(MuseDirectAuth.origin, forHTTPHeaderField: "Origin")
            req.setValue("\(MuseDirectAuth.origin)/", forHTTPHeaderField: "Referer")
            req.setValue(MuseDirectAuth.safariUserAgent, forHTTPHeaderField: "User-Agent")
            // muse.ai's bot/CSRF gate 403s cross-origin-looking POSTs;
            // desktop controlPlane.ts sends these Sec-Fetch headers and passes.
            req.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
            req.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
            req.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])

            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    throw MuseDirectError.network("Invalid HTTP response from muse.ai")
                }
                if let rejection = MuseDirectError.controlPlaneAuthRejection(status: http.statusCode) {
                    // Keep the server detail: a bare 403 hides whether this is
                    // an auth rejection or a bot-challenge page.
                    let detail = String(data: data, encoding: .utf8) ?? ""
                    let snippet = String(detail.prefix(160))
                    if snippet.isEmpty { throw rejection }
                    throw MuseDirectError.httpError(http.statusCode, "\(path): HTTP \(http.statusCode) \(snippet)")
                }
                if (http.statusCode == 429 || http.statusCode == 502 || http.statusCode == 503 || http.statusCode == 504) && attempt < 2 {
                    lastError = MuseDirectError.httpError(http.statusCode, "\(path): HTTP \(http.statusCode)")
                    continue
                }
                guard (200...299).contains(http.statusCode) else {
                    let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
                    let detail = (obj?["error"] as? String).map { String($0.prefix(140)) } ?? ""
                    throw MuseDirectError.httpError(http.statusCode, detail.isEmpty ? "\(path): HTTP \(http.statusCode)" : detail)
                }
                return data
            } catch let err as MuseDirectError {
                throw err
            } catch is CancellationError {
                throw MuseDirectError.cancelled
            } catch {
                lastError = MuseDirectError.network(error.localizedDescription)
                if attempt >= 2 { throw lastError }
            }
        }
        throw lastError
    }

    private func fetchGatewayCreds(credentials: MuseDirectCredentials, forceRefresh: Bool = false) async throws -> GatewayCreds {
        // 1. Best-effort wake
        var wakeBody: [String: Any] = ["retry_count": wakeRetry]
        wakeRetry += 1
        if let vmId = cachedLease?.vmId {
            wakeBody["vm_id"] = vmId
        }
        _ = try? await postControlPlane(credentials: credentials, path: "/api/hatch/vm/wake", body: wakeBody)

        // 2. Lease VM
        let lease: (vmId: String, vmName: String, gatewayUrl: String)
        if let existing = cachedLease, !forceRefresh {
            lease = existing
        } else {
            lease = try await leaseVM(credentials: credentials)
            cachedLease = lease
        }

        // 3. Mint gateway token
        var tokenBody: [String: Any] = [
            "vmAddress": lease.gatewayUrl,
            "vmName": lease.vmName
        ]
        if forceRefresh {
            tokenBody["force_refresh"] = true
        }
        let tokenData = try await postControlPlane(credentials: credentials, path: "/api/hatch/token", body: tokenBody)
        guard let tokenObj = try? JSONSerialization.jsonObject(with: tokenData, options: []) as? [String: Any],
              let authToken = tokenObj["token"] as? String, !authToken.isEmpty else {
            throw MuseDirectError.httpError(502, "hatch/token: missing auth token")
        }

        // 4. Optional notary token (skip delegation.* CVM tokens)
        var notaryToken = tokenObj["notary_token"] as? String
        if notaryToken == nil || notaryToken?.isEmpty == true {
            if let notaryData = try? await postControlPlane(
                credentials: credentials,
                path: "/api/hatch/noise-notary-token",
                body: ["vmName": lease.vmName]
            ),
               let nObj = try? JSONSerialization.jsonObject(with: notaryData, options: []) as? [String: Any] {
                let candidate = (nObj["notaryToken"] as? String) ?? (nObj["notary_token"] as? String)
                if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                    notaryToken = trimmed
                }
            }
        }
        if let nt = notaryToken, nt.hasPrefix("delegation.") {
            notaryToken = nil
        }

        return GatewayCreds(
            vmId: lease.vmId,
            vmName: lease.vmName,
            gatewayUrl: lease.gatewayUrl,
            authToken: authToken,
            notaryToken: notaryToken
        )
    }

    private func leaseVM(credentials: MuseDirectCredentials) async throws -> (vmId: String, vmName: String, gatewayUrl: String) {
        var lastError: Error = MuseDirectError.vmUnavailable("Failed to lease Muse VM")
        for vmType in ["standard", "hatch_vm"] {
            do {
                let data = try await postControlPlane(credentials: credentials, path: "/api/hatch/lease-vm", body: ["vmType": vmType])
                guard let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                    continue
                }
                let status = (obj["status"] as? String) ?? ""
                let gatewayUrl = (obj["gatewayUrl"] as? String) ?? ""
                let vmName = (obj["vmName"] as? String) ?? ""
                let explicitVmId = (obj["vmId"] as? String) ?? ""
                let vmId = !explicitVmId.isEmpty ? explicitVmId : (Self.vmIdFromGateway(gatewayUrl) ?? vmName)
                if status == "assigned", !gatewayUrl.isEmpty, !vmId.isEmpty {
                    return (vmId, vmName.isEmpty ? vmId : vmName, gatewayUrl)
                }
                lastError = MuseDirectError.vmUnavailable("Muse VM unavailable (status: \(status.isEmpty ? "unknown" : status))")
            } catch let err as MuseDirectError where err.isAuthFailure {
                throw err
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func vmIdFromGateway(_ url: String) -> String? {
        guard let comps = URLComponents(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = comps.host?.lowercased(),
              host.hasSuffix(".metaaivm.com") else {
            return nil
        }
        let prefix = String(host.dropLast(".metaaivm.com".count))
        return prefix.count >= 8 ? prefix : nil
    }

    // MARK: - Persistent Noise_XX WebSocket Gateway

    private func ensureConnected(credentials: MuseDirectCredentials, forceRefresh: Bool = false) async throws {
        do {
            try await ensureConnectedOnce(credentials: credentials, forceRefresh: forceRefresh)
        } catch {
            if forceRefresh { throw error }
            // Stale lease/auth_token also surfaces as handshake rejection;
            // retry once with freshly fetched gateway credentials.
            try await ensureConnectedOnce(credentials: credentials, forceRefresh: true)
        }
    }

    private func ensureConnectedOnce(credentials: MuseDirectCredentials, forceRefresh: Bool = false) async throws {
        let accountKey = credentials.viewerId ?? String(credentials.savedAt)
        if !forceRefresh,
           accountKey == activeCredsAccountKey,
           let ws = wsTask,
           ws.state == .running,
           let tr = transport,
           !tr.isDead {
            return
        }

        disconnectGateway(error: MuseDirectError.network("Reconnecting Muse gateway"))

        let creds = try await fetchGatewayCreds(credentials: credentials, forceRefresh: forceRefresh)
        guard var comps = URLComponents(string: MuseDirectAuth.noiseGatewayURL) else {
            throw MuseDirectError.network("Invalid Muse Noise gateway URL")
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "vm_id", value: creds.vmId),
            URLQueryItem(name: "auth_token", value: creds.authToken),
            URLQueryItem(name: "app_id", value: "hatch-web"),
            URLQueryItem(name: "request_id", value: UUID().uuidString.lowercased())
        ]
        if let notary = creds.notaryToken, !notary.isEmpty {
            items.append(URLQueryItem(name: "notary_token", value: notary))
        }
        comps.queryItems = items
        guard let wsURL = comps.url else {
            throw MuseDirectError.network("Failed to construct Muse Noise URL")
        }

        var req = URLRequest(url: wsURL)
        req.setValue(MuseDirectAuth.origin, forHTTPHeaderField: "Origin")
        // Gateway upgrade rejects Safari UA without client hints (URLError
        // -1011 "bad response"); desktop sends Chrome UA + Sec-Ch-Ua.
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/142.0.0.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue("\"Chromium\";v=\"142\", \"Google Chrome\";v=\"142\", \"Not-A.Brand\";v=\"99\"", forHTTPHeaderField: "Sec-Ch-Ua")
        req.setValue("?1", forHTTPHeaderField: "Sec-Ch-Ua-Mobile")
        req.setValue("\"iOS\"", forHTTPHeaderField: "Sec-Ch-Ua-Platform")

        let ws = session.webSocketTask(with: req)
        ws.maximumMessageSize = 16 * 1024 * 1024
        ws.resume()

        do {
            // Perform Noise_XX 3-message handshake
            let initiator = MuseNoiseXXInitiator()
            let msg1 = try initiator.writeMessage1(payload: MuseNoiseXXInitiator.defaultMessage1Payload())
            try await ws.send(.data(msg1))

            let msg2Raw = try await receiveBinaryWithTimeout(ws: ws, timeoutSeconds: 12)
            let payload2 = try initiator.readMessage2(msg2Raw)
            if museIsOwnerRvChallenge(payload2) {
                ws.cancel(with: .normalClosure, reason: nil)
                throw MuseDirectError.cvmRequired
            }

            let msg3 = try initiator.writeMessage3(payload: Data())
            try await ws.send(.data(msg3))

            let (sendCipher, recvCipher) = try initiator.split()
            self.wsTask = ws
            self.transport = MuseNoiseTransport(send: sendCipher, recv: recvCipher)
            self.activeCredsAccountKey = accountKey
            self.chatSubscribeStreamId = nil
            self.chatSubscribeReady = false

            startReceiveLoop(for: ws)
        } catch let err as MuseDirectError {
            ws.cancel(with: .goingAway, reason: nil)
            throw err
        } catch {
            ws.cancel(with: .goingAway, reason: nil)
            throw MuseDirectError.network("Muse Noise handshake failed: \(error.localizedDescription)")
        }
    }

    private func receiveBinaryWithTimeout(ws: URLSessionWebSocketTask, timeoutSeconds: Double) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                let message = try await ws.receive()
                switch message {
                case .data(let d): return d
                case .string(let s): return Data(s.utf8)
                @unknown default:
                    throw MuseDirectError.network("Unsupported WebSocket frame during handshake")
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                throw MuseDirectError.network("Muse Noise handshake timed out")
            }
            guard let first = try await group.next() else {
                throw MuseDirectError.network("Muse Noise handshake interrupted")
            }
            group.cancelAll()
            return first
        }
    }

    private func startReceiveLoop(for ws: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let msg = try await ws.receive()
                    let payload: Data
                    switch msg {
                    case .data(let d): payload = d
                    case .string(let s): payload = Data(s.utf8)
                    @unknown default: continue
                    }
                    guard let self else { return }
                    await self.handleInboundBinary(payload, from: ws)
                } catch {
                    guard let self else { return }
                    await self.handleSocketError(error, from: ws)
                    return
                }
            }
        }
    }

    private func handleInboundBinary(_ data: Data, from ws: URLSessionWebSocketTask) {
        guard ws === self.wsTask, let transport else { return }
        do {
            guard let frame = try transport.decrypt(data) else { return }
            routeInboundFrame(frame)
        } catch {
            disconnectGateway(error: MuseDirectError.network("Muse Noise decrypt error: \(error.localizedDescription)"))
        }
    }

    private func handleSocketError(_ error: Error, from ws: URLSessionWebSocketTask) {
        guard ws === self.wsTask else { return }
        disconnectGateway(error: MuseDirectError.network("Muse gateway closed: \(error.localizedDescription)"))
    }

    private func disconnectGateway(error: Error) {
        receiveTask?.cancel()
        receiveTask = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        transport = nil
        chatSubscribeStreamId = nil
        chatSubscribeReady = false

        let unaries = pendingUnaries
        pendingUnaries.removeAll()
        for (_, u) in unaries {
            u.finish(.failure(error))
        }

        let subs = activeSubscriptions
        activeSubscriptions.removeAll()
        for (_, s) in subs {
            s.finish(error)
        }
    }

    private func routeInboundFrame(_ frame: MuseNoiseInboundFrame) {
        switch frame {
        case .response(let streamId, let status, let headers, let body, let endBody):
            if let u = pendingUnaries[streamId] {
                u.status = status
                u.headers = headers
                if !body.isEmpty { u.body.append(body) }
                if endBody {
                    pendingUnaries.removeValue(forKey: streamId)
                    u.finish(.success(UnaryRawResponse(status: status, headers: u.headers, body: u.body)))
                }
                return
            }
            if let sub = activeSubscriptions[streamId] {
                sub.status = status
                if status < 200 || status >= 300 {
                    activeSubscriptions.removeValue(forKey: streamId)
                    if chatSubscribeStreamId == streamId {
                        chatSubscribeStreamId = nil
                        chatSubscribeReady = false
                    }
                    let detail = String(data: body, encoding: .utf8) ?? ""
                    let err: MuseDirectError = (status == 401 || status == 403)
                        ? .unauthorized("Muse gateway unauthorized (HTTP \(status))")
                        : .httpError(status, String(detail.prefix(160)))
                    sub.finish(err)
                    if status == 401 {
                        disconnectGateway(error: err)
                    }
                    return
                }
                if !body.isEmpty { feedSubscriptionBytes(sub, data: body) }
                if endBody {
                    activeSubscriptions.removeValue(forKey: streamId)
                    if chatSubscribeStreamId == streamId {
                        chatSubscribeStreamId = nil
                        chatSubscribeReady = false
                    }
                    flushSubscriptionBuffer(sub)
                    sub.finish(nil)
                }
            }

        case .bodyChunk(let streamId, let chunk, let endBody):
            if let u = pendingUnaries[streamId] {
                if !chunk.isEmpty { u.body.append(chunk) }
                if endBody {
                    pendingUnaries.removeValue(forKey: streamId)
                    u.finish(.success(UnaryRawResponse(status: u.status ?? 200, headers: u.headers, body: u.body)))
                }
                return
            }
            if let sub = activeSubscriptions[streamId] {
                if !chunk.isEmpty { feedSubscriptionBytes(sub, data: chunk) }
                if endBody {
                    activeSubscriptions.removeValue(forKey: streamId)
                    if chatSubscribeStreamId == streamId {
                        chatSubscribeStreamId = nil
                        chatSubscribeReady = false
                    }
                    flushSubscriptionBuffer(sub)
                    sub.finish(nil)
                }
            }

        case .reset(let streamId, let code, let reason):
            let err = MuseDirectError.network("Muse stream reset (\(code)): \(reason)")
            if let u = pendingUnaries.removeValue(forKey: streamId) {
                u.finish(.failure(err))
            }
            if let sub = activeSubscriptions.removeValue(forKey: streamId) {
                if chatSubscribeStreamId == streamId {
                    chatSubscribeStreamId = nil
                    chatSubscribeReady = false
                }
                sub.finish(err)
            }
        }
    }

    private func feedSubscriptionBytes(_ sub: ActiveSubscriptionStream, data: Data) {
        guard let chunkStr = String(data: data, encoding: .utf8), !chunkStr.isEmpty else { return }
        sub.lineBuffer += chunkStr
        while let newlineIdx = sub.lineBuffer.firstIndex(of: "\n") {
            let line = String(sub.lineBuffer[..<newlineIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            sub.lineBuffer = String(sub.lineBuffer[sub.lineBuffer.index(after: newlineIdx)...])
            if !line.isEmpty {
                sub.onLine(Data(line.utf8))
            }
        }
    }

    private func flushSubscriptionBuffer(_ sub: ActiveSubscriptionStream) {
        let tail = sub.lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        sub.lineBuffer = ""
        if !tail.isEmpty {
            sub.onLine(Data(tail.utf8))
        }
    }

    // MARK: - Low-Level Noise HTTP Requests

    private func sendUnaryRaw(
        credentials: MuseDirectCredentials,
        verb: String,
        path: String,
        body: Data = Data(),
        headers: [(String, String)] = [],
        timeoutSeconds: Double = 30
    ) async throws -> UnaryRawResponse {
        try await ensureConnected(credentials: credentials)
        guard let transport, let ws = wsTask else {
            throw MuseDirectError.network("Muse Noise gateway not connected")
        }

        var reqHeaders = headers
        if !body.isEmpty && !reqHeaders.contains(where: { $0.0.lowercased() == "content-type" }) {
            reqHeaders.append(("content-type", "application/json"))
        }

        let (streamId, frames) = try transport.encryptRequest(
            MuseNoiseHttpRequest(service: .daemon, verb: verb, path: path, headers: reqHeaders, body: body)
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let pending = PendingUnaryStream(continuation: cont)
                self.pendingUnaries[streamId] = pending

                Task { [weak self] in
                    for frame in frames {
                        do {
                            try await ws.send(.data(frame))
                        } catch {
                            await self?.failUnary(streamId: streamId, error: MuseDirectError.network(error.localizedDescription))
                            return
                        }
                    }
                }

                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                    await self?.timeoutUnary(streamId: streamId, path: path)
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelStream(streamId: streamId, reason: "cancelled")
            }
        }
    }

    private func failUnary(streamId: Int64, error: Error) {
        if let u = pendingUnaries.removeValue(forKey: streamId) {
            u.finish(.failure(error))
        }
    }

    private func timeoutUnary(streamId: Int64, path: String) {
        if let u = pendingUnaries.removeValue(forKey: streamId) {
            u.finish(.failure(MuseDirectError.network("Muse RPC timed out: \(path)")))
            sendReset(streamId: streamId, reason: "timeout")
        }
    }

    private func cancelStream(streamId: Int64, reason: String) {
        if let u = pendingUnaries.removeValue(forKey: streamId) {
            u.finish(.failure(MuseDirectError.cancelled))
        }
        if let sub = activeSubscriptions.removeValue(forKey: streamId) {
            sub.finish(MuseDirectError.cancelled)
        }
        sendReset(streamId: streamId, reason: reason)
    }

    private func sendReset(streamId: Int64, reason: String) {
        guard let transport, let ws = wsTask, ws.state == .running else { return }
        guard let frames = try? transport.encryptReset(service: .daemon, streamId: streamId, reason: reason) else { return }
        Task {
            for f in frames {
                try? await ws.send(.data(f))
            }
        }
    }

    private func openSubscription(
        credentials: MuseDirectCredentials,
        path: String,
        body: [String: Any],
        onLine: @escaping @Sendable (Data) -> Void,
        onFinish: @escaping @Sendable (Error?) -> Void
    ) async throws -> Int64 {
        try await ensureConnected(credentials: credentials)
        guard let transport, let ws = wsTask else {
            throw MuseDirectError.network("Muse Noise gateway not connected")
        }
        let bodyData = try JSONSerialization.data(withJSONObject: body, options: [])
        let (streamId, frames) = try transport.encryptRequest(
            MuseNoiseHttpRequest(
                service: .daemon,
                verb: "POST",
                path: path,
                headers: [("content-type", "application/json")],
                body: bodyData
            )
        )
        activeSubscriptions[streamId] = ActiveSubscriptionStream(onLine: onLine, onFinish: onFinish)
        for f in frames {
            try await ws.send(.data(f))
        }
        return streamId
    }

    private func ensureChatSubscribe(credentials: MuseDirectCredentials) async throws {
        try await ensureConnected(credentials: credentials)
        if chatSubscribeReady, let sid = chatSubscribeStreamId, activeSubscriptions[sid] != nil {
            return
        }

        let streamId = try await openSubscription(
            credentials: credentials,
            path: "/chat/subscribe",
            body: ["capabilities": MuseDirectProtocol.chatCapabilities],
            onLine: { [weak self] lineData in
                Task { [weak self] in
                    await self?.broadcastChatSubscribeLine(lineData)
                }
            },
            onFinish: { [weak self] _ in
                Task { [weak self] in
                    await self?.markChatSubscribeEnded()
                }
            }
        )
        self.chatSubscribeStreamId = streamId
        self.chatSubscribeReady = true
    }

    private func broadcastChatSubscribeLine(_ lineData: Data) {
        for (_, listener) in eventListeners {
            listener(lineData)
        }
    }

    private func markChatSubscribeEnded() {
        chatSubscribeStreamId = nil
        chatSubscribeReady = false
    }

    // MARK: - High-Level Muse RPCs

    public func fetchIdentityName(credentials: MuseDirectCredentials) async throws -> String? {
        for path in ["/identity", "/onboarding/identity"] {
            if let res = try? await sendUnaryRaw(credentials: credentials, verb: "GET", path: path, timeoutSeconds: 12),
               (200...299).contains(res.status),
               let obj = try? JSONSerialization.jsonObject(with: res.body, options: []),
               let name = MuseDirectProtocol.parseIdentityName(from: obj), !name.isEmpty {
                return name
            }
        }
        return nil
    }

    public func listSessions(credentials: MuseDirectCredentials) async throws -> [MuseDirectSession] {
        let res = try await sendUnaryRaw(credentials: credentials, verb: "GET", path: "/api/session/list", timeoutSeconds: 20)
        if res.status == 401 || res.status == 403 {
            throw MuseDirectError.unauthorized("Muse session unauthorized (HTTP \(res.status))")
        }
        guard (200...299).contains(res.status) else {
            let detail = String(data: res.body, encoding: .utf8) ?? ""
            throw MuseDirectError.httpError(res.status, String(detail.prefix(160)))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: res.body, options: []) else {
            return []
        }
        return MuseDirectProtocol.parseSessions(from: obj)
    }

    public func startSession(credentials: MuseDirectCredentials) async throws -> String {
        let attempts: [(path: String, body: [String: Any])] = [
            ("/api/session/start", [:]),
            ("/api/session/start", ["method": "/api/session/start", "params": [String: Any]()]),
            ("/session/start", [:])
        ]
        var lastError: Error = MuseDirectError.httpError(500, "Failed to start new Muse session")
        for attempt in attempts {
            let bodyData = try JSONSerialization.data(withJSONObject: attempt.body, options: [])
            let res = try await sendUnaryRaw(
                credentials: credentials,
                verb: "POST",
                path: attempt.path,
                body: bodyData,
                timeoutSeconds: 20
            )
            if res.status == 401 || res.status == 403 {
                throw MuseDirectError.unauthorized("Muse session unauthorized (HTTP \(res.status))")
            }
            if (200...299).contains(res.status) {
                if let obj = try? JSONSerialization.jsonObject(with: res.body, options: []),
                   let sid = MuseDirectProtocol.extractStartedSessionId(from: obj) {
                    return sid
                }
                return ""
            }
            let detail = String(data: res.body, encoding: .utf8) ?? ""
            lastError = MuseDirectError.httpError(res.status, String(detail.prefix(160)))
            if res.status != 400 && res.status != 404 {
                throw lastError
            }
        }
        throw lastError
    }

    public func fetchHistory(
        credentials: MuseDirectCredentials,
        sessionId: String,
        limit: Int = 50,
        botId: String,
        accountId: String
    ) async throws -> [SyncedMessage] {
        var path = "/chat/history?limit=\(max(1, min(100, limit)))"
        if !sessionId.isEmpty,
           let encoded = sessionId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            path += "&session_id=\(encoded)"
        }
        let res = try await sendUnaryRaw(credentials: credentials, verb: "GET", path: path, timeoutSeconds: 20)
        if res.status == 401 || res.status == 403 {
            throw MuseDirectError.unauthorized("Muse history unauthorized (HTTP \(res.status))")
        }
        guard (200...299).contains(res.status) else {
            let detail = String(data: res.body, encoding: .utf8) ?? ""
            throw MuseDirectError.httpError(res.status, String(detail.prefix(160)))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: res.body, options: []) else {
            return []
        }
        let messages = MuseDirectProtocol.parseHistoryTranscript(from: obj, botId: botId, accountId: accountId)
        var resolved: [SyncedMessage] = []
        resolved.reserveCapacity(messages.count)
        for var msg in messages {
            if let media = msg.media, !media.isEmpty {
                let parts = media.map { MuseDirectMediaPart(kind: $0.kind, path: $0.path, name: $0.name, mimeType: $0.mimeType) }
                let loaded = await resolveMediaParts(credentials: credentials, parts: parts)
                msg.media = loaded.isEmpty ? media : loaded
            }
            resolved.append(msg)
        }
        return resolved
    }

    public func cancelChat(credentials: MuseDirectCredentials, sessionId: String) async {
        guard !sessionId.isEmpty else { return }
        guard let body = try? JSONSerialization.data(withJSONObject: ["session_id": sessionId], options: []) else { return }
        _ = try? await sendUnaryRaw(credentials: credentials, verb: "POST", path: "/chat/cancel", body: body, timeoutSeconds: 8)
    }

    // MARK: - Workspace File Upload & Media Download (`fs.write` / `fs.raw`)

    public func uploadWorkspaceFile(
        credentials: MuseDirectCredentials,
        filename: String,
        bytes: Data
    ) async throws -> String {
        let dest = MuseDirectProtocol.buildWorkspaceUploadPath(filename: filename)
        let chunkSize = MuseDirectProtocol.fsWriteChunkBytes
        let totalChunks = max(1, (bytes.count + chunkSize - 1) / chunkSize)

        if bytes.isEmpty {
            let body: [String: Any] = [
                "path": dest,
                "data_base64": "",
                "overwrite": true,
                "append": false,
                "create_parent": true
            ]
            let data = try JSONSerialization.data(withJSONObject: body, options: [])
            let res = try await sendUnaryRaw(credentials: credentials, verb: "POST", path: "/fs/write", body: data, timeoutSeconds: 60)
            guard (200...299).contains(res.status) else {
                throw MuseDirectError.uploadFailed("Muse fs.write failed (HTTP \(res.status))")
            }
            return dest
        }

        let byteArr = [UInt8](bytes)
        for i in 0..<totalChunks {
            try Task.checkCancellation()
            let start = i * chunkSize
            let end = min(start + chunkSize, byteArr.count)
            let slice = Data(byteArr[start..<end])
            let body: [String: Any] = [
                "path": dest,
                "data_base64": slice.base64EncodedString(),
                "overwrite": i == 0,
                "append": i > 0,
                "create_parent": i == 0
            ]
            let data = try JSONSerialization.data(withJSONObject: body, options: [])
            let res = try await sendUnaryRaw(credentials: credentials, verb: "POST", path: "/fs/write", body: data, timeoutSeconds: 60)
            guard (200...299).contains(res.status) else {
                throw MuseDirectError.uploadFailed("Muse fs.write chunk \(i + 1)/\(totalChunks) failed (HTTP \(res.status))")
            }
        }
        return dest
    }

    public func resolveMediaParts(
        credentials: MuseDirectCredentials,
        parts: [MuseDirectMediaPart]
    ) async -> [SyncedMediaPart] {
        var out: [SyncedMediaPart] = []
        for part in parts {
            let lower = part.path.lowercased()
            if lower.hasPrefix("data:") || lower.hasPrefix("http://") || lower.hasPrefix("https://") {
                out.append(part.toSyncedMediaPart())
                continue
            }
            if let cached = mediaDataURLCache[part.path] {
                out.append(cached)
                continue
            }
            guard part.kind == "image", let normPath = MuseDirectProtocol.normalizeFsPath(part.path) else {
                out.append(part.toSyncedMediaPart())
                continue
            }

            let encodedPath = normPath
                .split(separator: "/")
                .map { seg in String(seg).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(seg) }
                .joined(separator: "/")

            var fetched: UnaryRawResponse?
            if let res = try? await sendUnaryRaw(credentials: credentials, verb: "GET", path: "/fs/raw/\(encodedPath)", timeoutSeconds: 20),
               (200...299).contains(res.status), !res.body.isEmpty {
                fetched = res
            } else if !normPath.hasPrefix("workspace/"),
                      let res = try? await sendUnaryRaw(credentials: credentials, verb: "GET", path: "/fs/raw/workspace/\(encodedPath)", timeoutSeconds: 20),
                      (200...299).contains(res.status), !res.body.isEmpty {
                fetched = res
            }

            if let fetched, fetched.body.count <= maxMediaBytes {
                let headerMime = fetched.headers.first { $0.0.lowercased() == "content-type" }?.1
                let mime = MuseDirectProtocol.inferMimeType(
                    name: part.name ?? normPath,
                    rawMime: part.mimeType ?? headerMime,
                    bytes: fetched.body
                )
                if mime.hasPrefix("image/") {
                    let dataUrl = "data:\(mime);base64,\(fetched.body.base64EncodedString())"
                    let synced = SyncedMediaPart(kind: "image", path: dataUrl, name: part.name, mimeType: mime)
                    mediaDataURLCache[part.path] = synced
                    out.append(synced)
                    continue
                }
            }
            out.append(part.toSyncedMediaPart())
        }
        return out
    }

    // MARK: - Streaming Chat (`chat.subscribe` + `chat.stream`)

    private enum StreamFeedItem: Sendable {
        case line(data: Data, scoped: Bool)
        case sendStreamEnded(Error?)
    }

    public func streamChat(
        credentials: MuseDirectCredentials,
        text: String,
        sessionId: String?,
        attachments: [MobileOutboundAttachment],
        knownAssistantIds: Set<String> = [],
        onAck: @escaping @Sendable (String) async -> Void,
        onUpdate: @escaping @Sendable (MuseDirectStreamUpdate) async -> Void
    ) async throws -> MuseDirectStreamUpdate {
        try await ensureConnected(credentials: credentials)
        try await ensureChatSubscribe(credentials: credentials)

        // Prepare attachment items (inline or chunked fs.write -> file_ref)
        var chatItems: [MuseDirectChatAttachmentItem] = []
        for att in attachments {
            try Task.checkCancellation()
            guard let rawBytes = MuseDirectProtocol.decodeDataURLBytes(att.dataUrl), !rawBytes.isEmpty else {
                throw MuseDirectError.uploadFailed("Empty or unreadable attachment data for \(att.name)")
            }
            let name = att.name.isEmpty ? "attachment" : att.name
            let mime = MuseDirectProtocol.inferMimeType(name: name, rawMime: att.mimeType, bytes: rawBytes)
            if mime.hasPrefix("image/") {
                chatItems.append(.inlineImage(mimeType: mime, dataBase64: rawBytes.base64EncodedString(), filename: name))
            } else if MuseDirectProtocol.needsFileRef(mimeType: mime, byteCount: rawBytes.count) {
                let remotePath = try await uploadWorkspaceFile(credentials: credentials, filename: name, bytes: rawBytes)
                chatItems.append(.fileRef(path: remotePath, mimeType: mime, filename: name))
            } else {
                chatItems.append(.inlineFile(mimeType: mime, dataBase64: rawBytes.base64EncodedString(), filename: name))
            }
        }

        let listenerId = UUID()
        let (feedStream, yieldCont) = AsyncStream.makeStream(of: StreamFeedItem.self)

        eventListeners[listenerId] = { data in
            yieldCont.yield(.line(data: data, scoped: false))
        }
        defer {
            eventListeners.removeValue(forKey: listenerId)
            yieldCont.finish()
        }

        var params: [String: Any] = [
            "items": MuseDirectProtocol.buildChatStreamItems(text: text, attachments: chatItems),
            "node_id": nodeId,
            "capabilities": MuseDirectProtocol.chatCapabilities
        ]
        if let sessionId, !sessionId.isEmpty {
            params["session_id"] = sessionId
        }

        let sendStreamId = try await openSubscription(
            credentials: credentials,
            path: "/chat/stream",
            body: params,
            onLine: { data in
                yieldCont.yield(.line(data: data, scoped: true))
            },
            onFinish: { err in
                yieldCont.yield(.sendStreamEnded(err))
            }
        )
        defer {
            cancelStream(streamId: sendStreamId, reason: "turn_complete")
        }

        var acc = MuseDirectStreamAccumulator(
            sessionId: sessionId ?? "",
            nodeId: nodeId,
            ignoredAssistantIds: knownAssistantIds
        )
        var ackReceived = false
        var settleTask: Task<Void, Never>?
        defer { settleTask?.cancel() }

        let hardTimeoutTask = Task {
            try? await Task.sleep(nanoseconds: 240_000_000_000)
            yieldCont.finish()
        }
        defer { hardTimeoutTask.cancel() }

        func armSettle(delaySeconds: Double) {
            settleTask?.cancel()
            settleTask = Task {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                if !Task.isCancelled {
                    yieldCont.finish()
                }
            }
        }

        try await withTaskCancellationHandler {
            for await item in feedStream {
                if Task.isCancelled {
                    throw MuseDirectError.cancelled
                }

                switch item {
                case .sendStreamEnded(let err):
                    if let err, !ackReceived {
                        throw err
                    }
                case .line(let data, let scoped):
                    guard let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                        continue
                    }
                    let isEvent = (obj["type"] as? String) == "event"
                    if scoped && !isEvent && !ackReceived {
                        ackReceived = true
                        if obj["ok"] as? Bool == false {
                            let msg = (obj["error"] as? String) ?? "Muse rejected chat message"
                            throw MuseDirectError.httpError(400, msg)
                        }
                        let ackIds = acc.applyAck(obj)
                        if !ackIds.sessionId.isEmpty {
                            await onAck(ackIds.sessionId)
                        }
                        continue
                    }

                    if let update = acc.applyLineObject(obj, scopedToSend: scoped) {
                        await onUpdate(update)
                        if update.isAllDoneAndIdle {
                            armSettle(delaySeconds: 1.5)
                        } else if MuseDirectProtocol.isBusyActivity(update.lastActivity) {
                            settleTask?.cancel()
                            settleTask = nil
                        }
                    }
                }
            }
        } onCancel: {
            yieldCont.finish()
        }

        if Task.isCancelled {
            if !acc.sessionId.isEmpty {
                await cancelChat(credentials: credentials, sessionId: acc.sessionId)
            }
            throw MuseDirectError.cancelled
        }

        return MuseDirectStreamUpdate(
            messageId: acc.latestMessageId,
            text: acc.combinedText,
            done: true,
            tools: acc.combinedTools,
            media: acc.combinedMedia,
            sessionId: acc.sessionId,
            lastActivity: acc.lastActivity,
            isAllDoneAndIdle: true
        )
    }
}
