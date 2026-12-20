import Foundation

/// Live Gemini Web selectable model option returned by `otAQ7b` (`GetUserStatus`).
public struct GeminiWebModelOption: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let description: String?
    public let category: String?
    public let capacity: Int
    public let capacityField: Int
    public let modelNumber: Int

    public init(
        id: String,
        displayName: String,
        description: String? = nil,
        category: String? = nil,
        capacity: Int = 1,
        capacityField: Int = 12,
        modelNumber: Int = 1
    ) {
        self.id = id
        self.displayName = displayName
        self.description = description
        self.category = category
        self.capacity = capacity
        self.capacityField = capacityField
        self.modelNumber = modelNumber
    }
}

public struct GeminiWebConversationSummary: Codable, Identifiable, Equatable, Sendable {
    public var id: String { conversationId }
    public let conversationId: String
    public let title: String
    public let updatedAtMs: Double
    public let gemId: String?

    public init(conversationId: String, title: String, updatedAtMs: Double, gemId: String? = nil) {
        self.conversationId = conversationId
        self.title = title
        self.updatedAtMs = updatedAtMs
        self.gemId = gemId
    }
}

public struct GeminiWebTurnCursor: Codable, Equatable, Sendable {
    public let conversationId: String
    public let responseId: String
    public let candidateId: String

    public init(conversationId: String, responseId: String, candidateId: String) {
        self.conversationId = conversationId
        self.responseId = responseId
        self.candidateId = candidateId
    }
}

public struct GeminiWebUploadedAttachment: Equatable, Sendable {
    public let uploadedPath: String
    public let filename: String

    public init(uploadedPath: String, filename: String) {
        self.uploadedPath = uploadedPath
        self.filename = filename
    }
}

public struct GeminiWebCitation: Equatable, Sendable {
    public let title: String
    public let url: String

    public init(title: String, url: String) {
        self.title = title
        self.url = url
    }
}

public struct GeminiWebBootstrap: Sendable {
    public let signedIn: Bool
    public let atToken: String?
    public let buildLabel: String?
    public let sessionId: String?
    public let authUser: String?
    public let uploadPushId: String?
    public let uploadClientPctx: String?
    public let email: String?
    public let displayName: String?
    public let planDisplayName: String?
    public let conversations: [GeminiWebConversationSummary]
    public let initDataRaw: [String]
}

public struct GeminiWebTranscriptMessage: Equatable, Sendable {
    public let id: String
    public let role: String // "user" | "bot"
    public let text: String
    public let createdAt: Double
    public let thought: String?
    public let tools: [SyncedToolCall]
    public let media: [SyncedMediaPart]
    public let citations: [GeminiWebCitation]

    public init(
        id: String,
        role: String,
        text: String,
        createdAt: Double,
        thought: String? = nil,
        tools: [SyncedToolCall] = [],
        media: [SyncedMediaPart] = [],
        citations: [GeminiWebCitation] = []
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.thought = thought
        self.tools = tools
        self.media = media
        self.citations = citations
    }
}

public struct GeminiWebConversationTranscript: Equatable, Sendable {
    public let conversationId: String
    public let messages: [GeminiWebTranscriptMessage]
    public let lastTurn: GeminiWebTurnCursor?

    public init(conversationId: String, messages: [GeminiWebTranscriptMessage], lastTurn: GeminiWebTurnCursor?) {
        self.conversationId = conversationId
        self.messages = messages
        self.lastTurn = lastTurn
    }
}

public struct GeminiWebTurnSnapshot: Equatable, Sendable {
    public let conversationId: String
    public let responseId: String
    public let candidateId: String
    public let text: String
    public let thought: String?
    public let tools: [SyncedToolCall]
    public let media: [SyncedMediaPart]
    public let citations: [GeminiWebCitation]

    public var renderedTextWithCitations: String {
        GeminiWebDirectProtocol.appendCitations(to: text, citations: citations)
    }
}

public enum GeminiWebBatchexecuteEvent {
    case rpc(rpcId: String, payload: Any)
    case error(code: Int, rpcId: String?, message: String)
}

/// Pure protocol layer for Gemini Web (`https://gemini.google.com/`),
/// mirroring desktop `src/main/gemini-web/geminiWebProtocol.ts`.
public enum GeminiWebDirectProtocol {
    public static let origin = "https://gemini.google.com"
    public static let appPath = "/app"
    public static let batchexecutePath = "/_/BardChatUi/data/batchexecute"
    public static let streamGeneratePath = "/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate"
    public static let defaultUploadPushId = "feeds/mcudyrk2a4khkz"

    public enum RPCId {
        public static let getUserStatus = "otAQ7b"
        public static let listConversations = "MaZiqc"
        public static let getConversation = "hNvQHb"
        public static let renameConversation = "z6a0Od"
        public static let deleteConversation = "ST9vvd"
    }

    private static let allowedMediaHosts: [String] = [
        "googleusercontent.com",
        "ggpht.com",
        "gstatic.com",
        "storage.googleapis.com"
    ]

    /// Stock sentences Gemini sends when it could not produce a reply. They are not an
    /// answer, so a room must not hand them to the other members as one.
    static let stockFailureReplies: Set<String> = [
        "i'm having a hard time fulfilling your request. can i help you with something else instead?",
        "i encountered an error doing what you asked. could you try again?"
    ]

    /// True when the whole reply is one of Gemini's stock failure sentences.
    public static func isStockFailureReply(_ text: String) -> Bool {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .lowercased()
        return stockFailureReplies.contains(normalized)
    }

    public static func normalizeConversationId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed.hasPrefix("c_") ? trimmed : "c_\(trimmed)"
    }

    /// Path prefix that selects a signed-in Google account other than the first one, such as
    /// "/u/1". Empty for the first account.
    public static func accountPathPrefix(authUser: String?) -> String {
        guard let parsed = GeminiWebDirectAuth.parseAuthUser(authUser),
              let index = Int(parsed), index > 0 else { return "" }
        return "/u/\(index)"
    }

    public static func appURL(conversationId: String? = nil, authUser: String? = nil, gemId: String? = nil) -> URL {
        let userPrefix = accountPathPrefix(authUser: authUser)
        let path: String
        if let gemId, !gemId.isEmpty {
            path = "\(userPrefix)/gem/\(gemId)"
        } else if let conversationId, !conversationId.isEmpty {
            let id = conversationId.hasPrefix("c_") ? String(conversationId.dropFirst(2)) : conversationId
            path = "\(userPrefix)/app/\(id)"
        } else {
            path = "\(userPrefix)/app"
        }
        return URL(string: origin + path)!
    }

    public static func buildBatchexecuteURL(
        rpcId: String,
        bootstrap: GeminiWebBootstrap,
        authUser: String? = nil,
        sourcePath: String = "/app",
        requestId: Int
    ) -> URL {
        let accountPrefix = accountPathPrefix(authUser: authUser ?? bootstrap.authUser)
        var comps = URLComponents(string: origin + accountPrefix + batchexecutePath)!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "rpcids", value: rpcId),
            URLQueryItem(name: "source-path", value: sourcePath)
        ]
        if let bl = bootstrap.buildLabel, !bl.isEmpty {
            items.append(URLQueryItem(name: "bl", value: bl))
        }
        if let sid = bootstrap.sessionId, !sid.isEmpty {
            items.append(URLQueryItem(name: "f.sid", value: sid))
        }
        items.append(URLQueryItem(name: "hl", value: "en"))
        items.append(URLQueryItem(name: "_reqid", value: String(max(100_000, requestId))))
        items.append(URLQueryItem(name: "rt", value: "c"))
        if let u = GeminiWebDirectAuth.parseAuthUser(authUser ?? bootstrap.authUser) {
            items.append(URLQueryItem(name: "authuser", value: u))
        }
        comps.queryItems = items
        return comps.url!
    }

    public static func buildStreamGenerateURL(
        bootstrap: GeminiWebBootstrap,
        authUser: String? = nil,
        requestId: Int
    ) -> URL {
        let accountPrefix = accountPathPrefix(authUser: authUser ?? bootstrap.authUser)
        var comps = URLComponents(string: origin + accountPrefix + streamGeneratePath)!
        var items: [URLQueryItem] = []
        if let bl = bootstrap.buildLabel, !bl.isEmpty {
            items.append(URLQueryItem(name: "bl", value: bl))
        }
        if let sid = bootstrap.sessionId, !sid.isEmpty {
            items.append(URLQueryItem(name: "f.sid", value: sid))
        }
        items.append(URLQueryItem(name: "hl", value: "en"))
        items.append(URLQueryItem(name: "_reqid", value: String(max(100_000, requestId))))
        items.append(URLQueryItem(name: "rt", value: "c"))
        if let u = GeminiWebDirectAuth.parseAuthUser(authUser ?? bootstrap.authUser) {
            items.append(URLQueryItem(name: "authuser", value: u))
        }
        comps.queryItems = items
        return comps.url!
    }

    public static func buildBatchexecuteBody(rpcId: String, payload: Any, atToken: String?) -> String {
        let payloadJSON = jsonString(payload) ?? "null"
        let innerRow: [Any] = [rpcId, payloadJSON, NSNull(), "generic"]
        let freq: [Any] = [[innerRow]]
        return buildFormBody(fReq: freq, atToken: atToken)
    }

    public static func buildFormBody(fReq: Any, atToken: String?) -> String {
        let fReqJSON = jsonString(fReq) ?? "[]"
        var parts = ["f.req=\(formEncode(fReqJSON))"]
        if let atToken, !atToken.isEmpty {
            parts.append("at=\(formEncode(atToken))")
        }
        return parts.joined(separator: "&") + "&"
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)?
            .replacingOccurrences(of: "%20", with: "+") ?? value
    }

    public static func jsonString(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: []) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    // MARK: - Model Discovery & Model Selection Headers (`otAQ7b`)

    public static func computeCapacity(tierFlags: [Int], capabilityFlags: [Int]) -> (capacity: Int, capacityField: Int) {
        if tierFlags.contains(21) { return (1, 13) }
        if tierFlags.contains(22) { return (2, 13) }
        if capabilityFlags.contains(115) { return (4, 12) }
        if tierFlags.contains(16) || capabilityFlags.contains(106) { return (3, 12) }
        if tierFlags.contains(8) || capabilityFlags.contains(19) { return (2, 12) }
        return (1, 12)
    }

    public static func buildUserStatusHeaders() -> [String: String] {
        [
            "x-goog-ext-525001261-jspb": "[1,null,null,null,null,null,null,null,[4,5,6,8]]",
            "x-goog-ext-73010989-jspb": "[0]"
        ]
    }

    /// Encodes a selected `GeminiWebModelOption` into BardChatUi's `StreamGenerate` headers.
    public static func buildModelHeaders(_ model: GeminiWebModelOption?) -> [String: String] {
        guard let model else { return [:] }
        let id = model.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return [:] }
        let escapedId = jsonEscapedString(id)
        let jspb: String
        if model.capacityField == 13 {
            jspb = "[1,null,null,null,\(escapedId),null,null,0,[4,5,6,8],null,null,null,\(model.capacity),null,null,\(model.modelNumber)]"
        } else {
            jspb = "[1,null,null,null,\(escapedId),null,null,0,[4,5,6,8],null,null,\(model.capacity),null,null,\(model.modelNumber)]"
        }
        return [
            "x-goog-ext-525001261-jspb": jspb,
            "x-goog-ext-73010989-jspb": "[0]",
            "x-goog-ext-73010990-jspb": "[0,0,0]"
        ]
    }

    private static func jsonEscapedString(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
           let str = String(data: data, encoding: .utf8),
           str.count >= 2 {
            return String(str.dropFirst().dropLast())
        }
        return "\"\(value)\""
    }

    public static func parseModels(from raw: Any) -> [GeminiWebModelOption] {
        guard let status = raw as? [Any], status.count > 15,
              let rawModels = status[15] as? [Any] else {
            return []
        }
        let tierFlags = intArray(status.count > 16 ? status[16] : nil)
        let capabilityFlags = intArray(status.count > 17 ? status[17] : nil)
        let (capacity, capacityField) = computeCapacity(tierFlags: tierFlags, capabilityFlags: capabilityFlags)

        var seen = Set<String>()
        var out: [GeminiWebModelOption] = []
        for item in rawModels {
            guard let arr = item as? [Any] else { continue }
            guard let id = nonEmptyString(arr.first), seen.insert(id).inserted else { continue }
            let category = nonEmptyString(element(arr, 1)) ?? nonEmptyString(element(arr, 10))
            let displayName = nonEmptyString(element(arr, 11))
                ?? nonEmptyString(element(arr, 19))
                ?? category
                ?? id
            let description = nonEmptyString(element(arr, 12)) ?? nonEmptyString(element(arr, 2))
            let modelNumber = intValue(element(arr, 17)) ?? intValue(element(arr, 9)) ?? 1
            out.append(
                GeminiWebModelOption(
                    id: id,
                    displayName: displayName,
                    description: description,
                    category: category,
                    capacity: capacity,
                    capacityField: capacityField,
                    modelNumber: modelNumber
                )
            )
        }
        return out
    }

    // MARK: - Payload Builders

    public static func buildStreamGeneratePayload(
        text: String,
        conversationId: String? = nil,
        responseId: String? = nil,
        candidateId: String? = nil,
        gemId: String? = nil,
        attachments: [GeminiWebUploadedAttachment] = []
    ) -> [Any] {
        let attachmentTuple: Any = attachments.isEmpty
            ? NSNull()
            : attachments.map { item -> [Any] in
                let fileRef: [Any] = [item.uploadedPath, 1]
                return [fileRef, item.filename]
            }
        let promptTuple: [Any] = [text, 0, NSNull(), attachmentTuple, NSNull(), NSNull(), 0]
        let localeTuple: [Any] = ["en"]
        let cursorTuple: [Any] = [
            conversationId ?? "",
            responseId ?? "",
            candidateId ?? "",
            NSNull(), NSNull(), NSNull(), NSNull(), NSNull(), NSNull(),
            ""
        ]
        var inner: [Any] = Array(repeating: NSNull(), count: gemId != nil && !(gemId?.isEmpty ?? true) ? 20 : 8)
        inner[0] = promptTuple
        inner[1] = localeTuple
        inner[2] = cursorTuple
        inner[6] = [1]
        inner[7] = 1
        if let gemId, !gemId.isEmpty {
            inner[19] = gemId
        }
        let encodedInner = jsonString(inner) ?? "[]"
        return [NSNull(), encodedInner]
    }

    public static func buildListConversationsPayload(pageSize: Int = 30, pageToken: String? = nil) -> [Any] {
        let clamped = max(1, min(100, pageSize))
        let tokenValue: Any = pageToken.map { $0 as Any } ?? NSNull()
        return [clamped, NSNull(), tokenValue]
    }

    public static func buildGetConversationPayload(conversationId: String, turnLimit: Int = 30) -> [Any] {
        [conversationId, turnLimit, NSNull(), 1, [1], [4], NSNull(), 1]
    }

    public static func buildDeleteConversationPayload(conversationId: String) -> [Any] {
        [conversationId]
    }

    // MARK: - HTML Bootstrap Extraction

    public static func isSignInHTML(_ html: String, finalURL: URL? = nil) -> Bool {
        if let finalURL {
            let s = finalURL.absoluteString.lowercased()
            if s.contains("accounts.google.com/v3/signin")
                || s.contains("accounts.google.com/signin")
                || s.contains("accounts.google.com/servicelogin")
                || s.contains("accounts.google.com/accountchooser") {
                return true
            }
        }
        // Strip <script> blocks before checking sign-in text.
        let stripped = html.replacingOccurrences(
            of: #"<script\b[^>]*>[\s\S]*?</script\s*>"#,
            with: " ",
            options: [.regularExpression, .caseInsensitive]
        )
        let lower = stripped.lowercased()
        return lower.contains("accounts.google.com/servicelogin")
            || lower.contains("sign in to continue to gemini")
            || stripped.contains("登录以继续使用 Gemini")
    }

    public static func extractBootstrap(html: String, sourceURL: URL = GeminiWebDirectAuth.appURL) -> GeminiWebBootstrap {
        let wizSource = extractWizBlock(html) ?? html
        let atToken = matchJSONStringField(wizSource, field: "SNlM0e")
        let buildLabel = matchJSONStringField(wizSource, field: "cfb2h")
        let sessionId = matchJSONStringField(wizSource, field: "FdrFJe")
            ?? matchJSONStringField(wizSource, field: "qNYULb")
            ?? matchJSONStringField(wizSource, field: "S06Grb")
        let uploadPushId = matchJSONStringField(wizSource, field: "qKIAYe")
        let uploadClientPctx = matchJSONStringField(wizSource, field: "Ylro7b")

        let emailCandidates = ["opf0pb", "oPEP7c", "SDkWtc"].compactMap { matchJSONStringField(wizSource, field: $0) }
        let email = emailCandidates.first(where: { isValidEmail($0) }) ?? extractEmailFromHTML(html)
        let displayName = email?.split(separator: "@").first.map(String.init)
        let planDisplayName: String? = {
            if html.range(of: "Google AI Ultra", options: .caseInsensitive) != nil { return "Google AI Ultra" }
            if html.range(of: "Google AI Pro", options: .caseInsensitive) != nil
                || html.range(of: "Gemini Advanced", options: .caseInsensitive) != nil {
                return "Google AI Pro"
            }
            return nil
        }()

        let initDataParsed = extractInitDataValues(html)
        let conversations = parseConversations(from: initDataParsed)
        let initDataRaw = initDataParsed.compactMap { jsonString($0) }
        let signIn = isSignInHTML(html, finalURL: sourceURL)

        return GeminiWebBootstrap(
            signedIn: !signIn && (atToken != nil && !(atToken?.isEmpty ?? true)),
            atToken: atToken,
            buildLabel: buildLabel,
            sessionId: sessionId,
            authUser: GeminiWebDirectAuth.authUserFromURL(sourceURL),
            uploadPushId: uploadPushId,
            uploadClientPctx: uploadClientPctx,
            email: email,
            displayName: displayName,
            planDisplayName: planDisplayName,
            conversations: conversations,
            initDataRaw: initDataRaw
        )
    }

    private static func extractWizBlock(_ html: String) -> String? {
        guard let marker = html.range(of: "WIZ_global_data") else { return nil }
        guard let braceStart = html[marker.upperBound...].firstIndex(of: "{") else { return nil }
        let sliceEnd = html.index(braceStart, offsetBy: min(131_072, html.distance(from: braceStart, to: html.endIndex)))
        return String(html[braceStart..<sliceEnd])
    }

    public static func matchJSONStringField(_ source: String, field: String) -> String? {
        let pattern = "\"\(NSRegularExpression.escapedPattern(for: field))\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = source as NSString
        guard let match = regex.firstMatch(in: source, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        let raw = ns.substring(with: match.range(at: 1))
        let quoted = "\"\(raw)\""
        if let data = quoted.data(using: .utf8),
           let decoded = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String {
            let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return raw.isEmpty ? nil : raw
    }

    private static func isValidEmail(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
    }

    private static func extractEmailFromHTML(_ html: String) -> String? {
        let pattern = #"(?:data-email\s*=\s*["']|aria-label\s*=\s*["'][^"']*?)\b([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    /// Extracts JSON `data: [...]` arrays from `AF_initDataCallback({...})` script calls.
    public static func extractInitDataValues(_ html: String, limit: Int = 24) -> [Any] {
        var results: [Any] = []
        var searchStart = html.startIndex
        while results.count < limit,
              let range = html.range(of: "AF_initDataCallback", range: searchStart..<html.endIndex) {
            searchStart = range.upperBound
            let windowEnd = html.index(range.upperBound, offsetBy: min(400, html.distance(from: range.upperBound, to: html.endIndex)))
            guard let dataKey = html.range(of: "data:", range: range.upperBound..<windowEnd) else { continue }
            var idx = dataKey.upperBound
            while idx < html.endIndex, html[idx].isWhitespace { idx = html.index(after: idx) }
            guard idx < html.endIndex, html[idx] == "[" else { continue }
            if let (jsonSlice, endIdx) = extractBalancedJSONArray(in: html, from: idx),
               let data = jsonSlice.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data, options: []) {
                results.append(obj)
                searchStart = endIdx
            }
        }
        return results
    }

    private static func extractBalancedJSONArray(in source: String, from start: String.Index) -> (String, String.Index)? {
        var depth = 0
        var inString = false
        var escaped = false
        var i = start
        var steps = 0
        let maxSteps = 2_000_000
        while i < source.endIndex && steps < maxSteps {
            let ch = source[i]
            steps += 1
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == "[" {
                    depth += 1
                } else if ch == "]" {
                    depth -= 1
                    if depth == 0 {
                        let next = source.index(after: i)
                        return (String(source[start..<next]), next)
                    }
                }
            }
            i = source.index(after: i)
        }
        return nil
    }

    // MARK: - Media, Thought, Tool & Citation Extraction

    public static func isAllowedMediaURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else {
            return false
        }
        return allowedMediaHosts.contains { domain in
            host == domain || host.hasSuffix(".\(domain)")
        }
    }

    private static func inferMime(url: String, name: String?) -> String {
        let target = (name ?? url).lowercased()
        if target.contains(".png") || target.contains("=png") || target.contains("-png") { return "image/png" }
        if target.contains(".webp") || target.contains("=webp") || target.contains("-webp") { return "image/webp" }
        if target.contains(".gif") { return "image/gif" }
        if target.contains(".pdf") { return "application/pdf" }
        if target.hasSuffix(".txt") || target.hasSuffix(".md") || target.hasSuffix(".csv") || target.hasSuffix(".json") {
            return "text/plain"
        }
        return "image/jpeg"
    }

    fileprivate static func collectMedia(from node: Any?, into media: inout [String: SyncedMediaPart], depth: Int = 0) {
        guard depth <= 12, let arr = node as? [Any] else { return }
        if let first = arr.first as? String, isAllowedMediaURL(first) {
            let looksLikeTuple = arr.count == 1 || arr.dropFirst().prefix(3).contains { item in
                item is NSNumber || item is NSNull || (item as? String).map(isAllowedMediaURL) == true || item is [Any]
            }
            if looksLikeTuple {
                let label = arr.dropFirst().compactMap { $0 as? String }.first { s in
                    s.range(of: #"^[\w .-]{1,120}\.(?:png|jpe?g|webp|gif|pdf)$"#, options: [.regularExpression, .caseInsensitive]) != nil
                }
                let mime = inferMime(url: first, name: label)
                if media[first] == nil {
                    let fallbackName = URL(string: first)?.lastPathComponent.nilIfEmpty ?? "image"
                    media[first] = SyncedMediaPart(
                        kind: mime.hasPrefix("image/") ? "image" : "file",
                        path: first,
                        name: label ?? fallbackName,
                        mimeType: mime
                    )
                }
                return
            }
        }
        if arr.count >= 2, let name = arr[1] as? String,
           name.range(of: #"\.[A-Za-z0-9]{1,8}$"#, options: .regularExpression) != nil {
            let url = arr.compactMap { $0 as? String }.first(where: isAllowedMediaURL)
            let explicitMime = arr.compactMap { $0 as? String }.first { s in
                s.range(of: #"^[\w.+-]+/[\w.+-]+$"#, options: .regularExpression) != nil
            }
            if url != nil || explicitMime != nil {
                let path = url ?? "geminiweb-file://\(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name)"
                if media[path] == nil {
                    let mime = explicitMime ?? inferMime(url: path, name: name)
                    media[path] = SyncedMediaPart(
                        kind: mime.hasPrefix("image/") ? "image" : "file",
                        path: path,
                        name: name,
                        mimeType: mime
                    )
                }
            }
        }
        for item in arr {
            collectMedia(from: item, into: &media, depth: depth + 1)
        }
    }

    fileprivate static func collectThought(from candidate: [Any]) -> String? {
        var thoughts: [String] = []
        for idx in [37, 38, 44] {
            guard let slot = element(candidate, idx) else { continue }
            let text = nonEmptyString(slot) ?? nonEmptyString((slot as? [Any])?.first)
            if let text, text.count > 1 {
                thoughts.append(text)
            }
        }
        return thoughts.isEmpty ? nil : thoughts.joined(separator: "\n\n")
    }

    fileprivate static func collectTools(from candidate: [Any], candidateId: String, done: Bool) -> [SyncedToolCall] {
        var tools: [SyncedToolCall] = []
        if let thought = collectThought(from: candidate) {
            tools.append(
                SyncedToolCall(
                    id: "geminiweb_thought_\(candidateId)",
                    name: "Thinking",
                    status: done ? "completed" : "running",
                    summary: thought
                )
            )
        }
        var seenQueries = Set<String>()
        func walk(_ node: Any?, depth: Int) {
            guard depth <= 8, let arr = node as? [Any] else { return }
            if arr.count >= 2, let label = arr[0] as? String, label.count >= 2, label.count <= 160 {
                let hasSearchLink = arr.contains { item in
                    guard let s = item as? String else { return false }
                    return s.range(of: #"^https?://(?:www\.)?google\.com/search"#, options: [.regularExpression, .caseInsensitive]) != nil
                }
                let isToolTag = label.range(
                    of: #"^(?:Google Search|Searching|Search|Code execution|Python|Workspace|Gmail|Drive|Maps|YouTube)$"#,
                    options: [.regularExpression, .caseInsensitive]
                ) != nil
                if (hasSearchLink || isToolTag), seenQueries.insert(label).inserted {
                    tools.append(
                        SyncedToolCall(
                            id: "geminiweb_tool_\(candidateId)_\(tools.count)",
                            name: isToolTag ? label : "Google Search",
                            status: done ? "completed" : "running",
                            summary: isToolTag ? nil : label
                        )
                    )
                    if tools.count >= 16 { return }
                }
            }
            for item in arr { walk(item, depth: depth + 1) }
        }
        for idx in [7, 8, 9, 12, 22, 23, 34] {
            if let slot = element(candidate, idx) {
                walk(slot, depth: 0)
            }
        }
        return tools
    }

    /// Extracts web search grounding citations (external HTTP(S) URLs + titles) from candidate metadata.
    fileprivate static func collectCitations(from candidate: [Any]) -> [GeminiWebCitation] {
        var seenURLs = Set<String>()
        var citations: [GeminiWebCitation] = []
        func walk(_ node: Any?, depth: Int) {
            guard depth <= 9, citations.count < 8, let arr = node as? [Any] else { return }
            let urls = arr.compactMap { $0 as? String }.filter { isExternalCitationURL($0) }
            if let url = urls.first, seenURLs.insert(url).inserted {
                let title = arr.compactMap { $0 as? String }.first { s in
                    s != url && !s.hasPrefix("http") && s.count >= 2 && s.count <= 140
                        && !s.hasPrefix("c_") && !s.hasPrefix("r_") && !s.hasPrefix("rc_")
                } ?? URL(string: url)?.host ?? url
                citations.append(GeminiWebCitation(title: title, url: url))
                return
            }
            for item in arr { walk(item, depth: depth + 1) }
        }
        // Grounding / web citations typically appear under candidate[12] (including [12][43]) and [14]/[22].
        for idx in [12, 14, 22, 23] {
            if let slot = element(candidate, idx) {
                walk(slot, depth: 0)
            }
        }
        return citations
    }

    private static func isExternalCitationURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        if isAllowedMediaURL(raw) { return false }
        if host == "gemini.google.com" || host == "accounts.google.com" || host.hasSuffix(".google.com") && url.path.hasPrefix("/search") {
            return false
        }
        return true
    }

    public static func appendCitations(to text: String, citations: [GeminiWebCitation]) -> String {
        guard !citations.isEmpty else { return text }
        let missing = citations.filter { !text.contains($0.url) }
        guard !missing.isEmpty else { return text }
        let links = missing.map { citation in
            let safeTitle = citation.title
                .replacingOccurrences(of: "[", with: "(")
                .replacingOccurrences(of: "]", with: ")")
            return "- [\(safeTitle)](\(citation.url))"
        }.joined(separator: "\n")
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return links
        }
        return "\(text)\n\n\(links)"
    }

    // MARK: - Conversation List & Transcript Parsing

    private static func isConversationId(_ value: Any?) -> Bool {
        guard let s = value as? String else { return false }
        guard !s.hasPrefix("r_"), !s.hasPrefix("rc_") else { return false }
        return s.range(of: #"^(?:c_[\w-]+|[\w-]{16,})$"#, options: .regularExpression) != nil
    }

    public static func parseConversations(from raw: Any) -> [GeminiWebConversationSummary] {
        var byId: [String: GeminiWebConversationSummary] = [:]
        var nodesVisited = 0

        func visit(_ node: Any?, depth: Int) {
            guard depth <= 10, nodesVisited <= 20_000, let arr = node as? [Any] else { return }
            nodesVisited += 1
            if let idIdx = arr.prefix(3).firstIndex(where: { isConversationId($0) }),
               let convId = arr[idIdx] as? String {
                let title = arr.prefix(4).enumerated().compactMap { idx, val -> String? in
                    guard idx != idIdx, let s = val as? String else { return nil }
                    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty,
                          !trimmed.hasPrefix("c_"), !trimmed.hasPrefix("r_"), !trimmed.hasPrefix("rc_"),
                          !trimmed.hasPrefix("gem_") else { return nil }
                    return trimmed
                }.first ?? "Untitled conversation"
                let timestamps = arr.map(parseTimestampMs).filter { $0 > 0 }
                let updatedAt = timestamps.max() ?? 0
                let gemId = arr.compactMap { $0 as? String }.first { $0.hasPrefix("gem_") }
                let entry = GeminiWebConversationSummary(
                    conversationId: convId,
                    title: title,
                    updatedAtMs: updatedAt,
                    gemId: gemId
                )
                if let prev = byId[convId] {
                    if prev.title == "Untitled conversation" && entry.title != "Untitled conversation" {
                        byId[convId] = entry
                    }
                } else {
                    byId[convId] = entry
                }
                return
            }
            for child in arr { visit(child, depth: depth + 1) }
        }
        visit(raw, depth: 0)
        return byId.values.sorted { $0.updatedAtMs > $1.updatedAtMs }
    }

    public static func parseConversation(from raw: Any, conversationId: String) -> GeminiWebConversationTranscript {
        var messages: [GeminiWebTranscriptMessage] = []
        var lastTurn: GeminiWebTurnCursor?
        var turnSeq = 0
        var nodesVisited = 0

        struct PendingUser {
            let id: String
            let text: String
            let createdAt: Double
            let media: [SyncedMediaPart]
        }
        struct PendingAssistant {
            let responseId: String
            let candidateId: String
            let text: String
            let createdAt: Double
            let thought: String?
            let media: [String: SyncedMediaPart]
            let raw: [Any]
        }

        var pendingUser: PendingUser?
        var pendingAssistant: PendingAssistant?
        var currentUserId = ""
        var currentUserCreatedAt: Double = 0

        func flushAssistant() {
            guard let pa = pendingAssistant else { return }
            let candId = pa.candidateId.isEmpty ? "turn_\(turnSeq)" : pa.candidateId
            let text = pa.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let tools = collectTools(from: pa.raw, candidateId: candId, done: true)
            let citations = collectCitations(from: pa.raw)
            let media = Array(pa.media.values)
            if !text.isEmpty || !tools.isEmpty || !media.isEmpty {
                let ts = pa.createdAt > 0 ? pa.createdAt : (currentUserCreatedAt > 0 ? currentUserCreatedAt + 1 : Date().timeIntervalSince1970 * 1000)
                messages.append(
                    GeminiWebTranscriptMessage(
                        id: candId,
                        role: "bot",
                        text: text,
                        createdAt: ts,
                        thought: pa.thought,
                        tools: tools,
                        media: media,
                        citations: citations
                    )
                )
            }
            let respId = pa.responseId.isEmpty ? currentUserId : pa.responseId
            if !respId.isEmpty {
                lastTurn = GeminiWebTurnCursor(conversationId: conversationId, responseId: respId, candidateId: candId)
            }
            pendingAssistant = nil
        }

        func flushUser() {
            guard let pu = pendingUser else { return }
            turnSeq += 1
            let id = pu.id.isEmpty ? "user_\(turnSeq)" : pu.id
            currentUserId = pu.id
            currentUserCreatedAt = pu.createdAt
            let ts = pu.createdAt > 0 ? pu.createdAt : Date().timeIntervalSince1970 * 1000
            messages.append(
                GeminiWebTranscriptMessage(
                    id: id,
                    role: "user",
                    text: pu.text,
                    createdAt: ts,
                    media: pu.media
                )
            )
            if !pu.id.isEmpty {
                lastTurn = GeminiWebTurnCursor(conversationId: conversationId, responseId: pu.id, candidateId: "")
            }
            pendingUser = nil
        }

        // First handle typed hNvQHb turn rows: [[convId, respId], null, [[promptText, ...]], [[[candId, [reply], ...]]], [sec, nanos]]
        func tryParseTypedTurns(_ node: Any?) -> Bool {
            guard let arr = node as? [Any] else { return false }
            let candidateList = (arr.first as? [Any]) ?? arr
            var parsedTurns: [(respId: String, userText: String, userMedia: [SyncedMediaPart], cand: ExtractedCandidate?, ts: Double)] = []
            for rowAny in candidateList {
                guard let row = rowAny as? [Any], row.count >= 3,
                      let ids = row[0] as? [Any], ids.count >= 2,
                      let respId = ids[1] as? String, respId.hasPrefix("r_") else {
                    continue
                }
                let userContainer = element(row, 2) as? [Any]
                let userPromptArr = userContainer?.first as? [Any]
                let userText = (userPromptArr?.first as? String) ?? ""
                var userMediaMap: [String: SyncedMediaPart] = [:]
                collectMedia(from: userContainer, into: &userMediaMap)
                let candContainer = element(row, 3) as? [Any]
                let candList = candContainer?.first as? [Any]
                let firstCand = candList?.compactMap { extractCandidate(from: $0) }.first
                let ts = parseTimestampMs(element(row, 4))
                parsedTurns.append((respId, userText, Array(userMediaMap.values), firstCand, ts))
            }
            guard !parsedTurns.isEmpty else { return false }
            // hNvQHb returns newest-first; reverse to chronological order.
            let chronological: [(respId: String, userText: String, userMedia: [SyncedMediaPart], cand: ExtractedCandidate?, ts: Double)] = {
                if parsedTurns.count >= 2, parsedTurns.first!.ts > 0, parsedTurns.last!.ts > 0,
                   parsedTurns.first!.ts > parsedTurns.last!.ts {
                    return Array(parsedTurns.reversed())
                }
                // Even without timestamps, hNvQHb sends newest first when sort flag == 1.
                if parsedTurns.count >= 2, parsedTurns.first!.ts == 0 {
                    return Array(parsedTurns.reversed())
                }
                return parsedTurns
            }()

            for turn in chronological {
                let baseTs = turn.ts > 0 ? turn.ts : Date().timeIntervalSince1970 * 1000
                if !turn.userText.isEmpty || !turn.userMedia.isEmpty {
                    messages.append(
                        GeminiWebTranscriptMessage(
                            id: turn.respId,
                            role: "user",
                            text: turn.userText,
                            createdAt: baseTs,
                            media: turn.userMedia
                        )
                    )
                }
                if let cand = turn.cand {
                    var mediaMap: [String: SyncedMediaPart] = [:]
                    collectMedia(from: cand.raw, into: &mediaMap)
                    let tools = collectTools(from: cand.raw, candidateId: cand.candidateId, done: true)
                    let citations = collectCitations(from: cand.raw)
                    messages.append(
                        GeminiWebTranscriptMessage(
                            id: cand.candidateId,
                            role: "bot",
                            text: cand.text.trimmingCharacters(in: .whitespacesAndNewlines),
                            createdAt: cand.createdAt > 0 ? cand.createdAt : baseTs + 1,
                            thought: collectThought(from: cand.raw),
                            tools: tools,
                            media: Array(mediaMap.values),
                            citations: citations
                        )
                    )
                    lastTurn = GeminiWebTurnCursor(
                        conversationId: conversationId,
                        responseId: turn.respId,
                        candidateId: cand.candidateId
                    )
                } else {
                    lastTurn = GeminiWebTurnCursor(
                        conversationId: conversationId,
                        responseId: turn.respId,
                        candidateId: ""
                    )
                }
            }
            return true
        }

        if tryParseTypedTurns(raw) {
            return GeminiWebConversationTranscript(conversationId: conversationId, messages: messages, lastTurn: lastTurn)
        }

        // Generic tree walk for AF_initDataCallback / mixed transcripts
        func visit(_ node: Any?, depth: Int) {
            guard depth <= 12, nodesVisited <= 20_000, let arr = node as? [Any] else { return }
            nodesVisited += 1
            if let user = extractUserPrompt(from: arr) {
                flushAssistant()
                flushUser()
                var userMediaMap: [String: SyncedMediaPart] = [:]
                collectMedia(from: user.raw, into: &userMediaMap)
                pendingUser = PendingUser(id: user.id, text: user.text, createdAt: user.createdAt, media: Array(userMediaMap.values))
                flushUser()
                return
            }
            if let cand = extractCandidate(from: arr) {
                if pendingAssistant == nil {
                    var mediaMap: [String: SyncedMediaPart] = [:]
                    collectMedia(from: cand.raw, into: &mediaMap)
                    pendingAssistant = PendingAssistant(
                        responseId: cand.responseId,
                        candidateId: cand.candidateId,
                        text: cand.text,
                        createdAt: cand.createdAt,
                        thought: collectThought(from: cand.raw),
                        media: mediaMap,
                        raw: cand.raw
                    )
                }
                return
            }
            for child in arr { visit(child, depth: depth + 1) }
        }

        visit(raw, depth: 0)
        flushUser()
        flushAssistant()
        return GeminiWebConversationTranscript(conversationId: conversationId, messages: messages, lastTurn: lastTurn)
    }

    /// Reconciles remote transcript messages with local optimistic/streaming messages,
    /// ensuring no replies are lost on pull-to-refresh or consecutive sends.
    public static func toSyncedMessages(
        transcript: GeminiWebConversationTranscript,
        botId: String,
        accountId: String
    ) -> [SyncedMessage] {
        transcript.messages.map { item in
            let renderedText = item.role == "bot"
                ? appendCitations(to: item.text, citations: item.citations)
                : item.text
            return SyncedMessage(
                id: item.id,
                botId: botId,
                accountId: accountId,
                role: item.role,
                text: renderedText,
                createdAt: item.createdAt,
                delivery: item.role == "user" ? "sent" : nil,
                tools: item.tools.isEmpty ? nil : item.tools,
                media: item.media.isEmpty ? nil : item.media
            )
        }
    }

    // MARK: - Candidate & User Prompt Extraction Helpers

    fileprivate struct ExtractedCandidate {
        let conversationId: String
        let responseId: String
        let candidateId: String
        let createdAt: Double
        let text: String
        let raw: [Any]
    }

    fileprivate static func isTurnMetaTuple(_ value: Any?) -> Bool {
        guard let arr = value as? [Any], arr.count >= 2 else { return false }
        let a = arr[0] as? String
        let b = arr[1] as? String
        let c = arr.count > 2 ? arr[2] as? String : nil
        let validA = a == "" || (a?.hasPrefix("c_") == true)
        let validB = b == "" || (b?.hasPrefix("r_") == true)
        let validC = c == nil || c == "" || (c?.hasPrefix("rc_") == true)
        return validA && validB && validC
    }

    fileprivate static func extractCandidate(from node: Any?) -> ExtractedCandidate? {
        guard let tuple = node as? [Any], tuple.count >= 2 else { return nil }
        let rawMeta: [Any]? = {
            if isTurnMetaTuple(tuple[0]) { return tuple[0] as? [Any] }
            if let wrapped = tuple[0] as? [Any], wrapped.count == 1, isTurnMetaTuple(wrapped[0]) {
                return wrapped[0] as? [Any]
            }
            return nil
        }()
        if let meta = rawMeta {
            let parts = tuple[1] as? [Any]
            let text = (parts?.first as? String) ?? ""
            let ts = meta.dropFirst(3).map(parseTimestampMs).first(where: { $0 > 0 }) ?? 0
            return ExtractedCandidate(
                conversationId: (meta[0] as? String) ?? "",
                responseId: (meta[1] as? String) ?? "",
                candidateId: (meta.count > 2 ? meta[2] as? String : nil) ?? "",
                createdAt: ts,
                text: text,
                raw: tuple
            )
        }
        if let first = tuple[0] as? String, first.hasPrefix("rc_"),
           let parts = tuple[1] as? [Any], let text = parts.first as? String {
            let ts = tuple.dropFirst(2).map(parseTimestampMs).first(where: { $0 > 0 }) ?? 0
            return ExtractedCandidate(
                conversationId: "",
                responseId: "",
                candidateId: first,
                createdAt: ts,
                text: text,
                raw: tuple
            )
        }
        return nil
    }

    private static func extractUserPrompt(from arr: [Any]) -> (id: String, text: String, createdAt: Double, raw: [Any])? {
        guard !arr.isEmpty else { return nil }
        if isTurnMetaTuple(arr[0]) { return nil }
        if let first = arr[0] as? String, first.hasPrefix("rc_") { return nil }

        let reqIdx = arr.prefix(4).firstIndex { item in
            guard let s = item as? String else { return false }
            return s.hasPrefix("r_") && !s.hasPrefix("rc_")
        }
        let partsIdx: Int? = {
            if reqIdx == 0, let parts = element(arr, 1) as? [Any], parts.first is String {
                return 1
            }
            return arr.prefix(2).firstIndex { item in
                guard let parts = item as? [Any], let first = parts.first as? String else { return false }
                guard !first.hasPrefix("r_"), !first.hasPrefix("rc_"), !first.hasPrefix("c_") else { return false }
                return !isTurnMetaTuple(parts)
            }
        }()
        guard let partsIdx, let parts = arr[partsIdx] as? [Any], let text = parts.first as? String else { return nil }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let id = reqIdx.flatMap { arr[$0] as? String } ?? ""
        let createdAt = arr.map(parseTimestampMs).first(where: { $0 > 0 }) ?? 0
        guard !id.isEmpty || createdAt > 0 else { return nil }
        return (id, text, createdAt, arr)
    }

    // MARK: - Primitive JSON Helpers

    fileprivate static func element(_ arr: [Any], _ index: Int) -> Any? {
        guard index >= 0, index < arr.count else { return nil }
        return arr[index]
    }

    fileprivate static func nonEmptyString(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }

    private static func intArray(_ value: Any?) -> [Int] {
        guard let arr = value as? [Any] else { return [] }
        return arr.compactMap(intValue)
    }

    fileprivate static func parseTimestampMs(_ raw: Any?) -> Double {
        if let arr = raw as? [Any], let secNum = (arr.first as? NSNumber)?.doubleValue, secNum > 0 {
            let sub = (arr.count > 1 ? (arr[1] as? NSNumber)?.doubleValue : nil) ?? 0
            let fracMs = abs(sub) >= 1_000_000 ? floor(sub / 1_000_000) : floor(sub / 1_000)
            return floor(secNum * 1000 + fracMs)
        }
        if let num = raw as? NSNumber {
            let v = num.doubleValue
            if v > 0 { return v > 1e12 ? floor(v) : floor(v * 1000) }
        }
        if let s = raw as? String, s.allSatisfy(\.isNumber), let v = Double(s), v > 0 {
            return v > 1e12 ? floor(v) : floor(v * 1000)
        }
        return 0
    }
}

// MARK: - Incremental Batchexecute Framing Parser

public final class GeminiWebBatchexecuteParser {
    private var buffer = ""
    private var strippedXSSI = false
    private var sawFrame = false
    private let maxFrameChars: Int

    public init(maxFrameChars: Int = 8 * 1024 * 1024) {
        self.maxFrameChars = maxFrameChars
    }

    public var hasFrames: Bool { sawFrame }

    public func push(_ chunk: String) throws -> [GeminiWebBatchexecuteEvent] {
        if !chunk.isEmpty { buffer += chunk }
        var events: [GeminiWebBatchexecuteEvent] = []

        if !strippedXSSI {
            let trimmed = buffer.drop(while: \.isWhitespace)
            let xssi = ")]}'"
            if trimmed.count < xssi.count && xssi.hasPrefix(trimmed) {
                return events
            }
            if trimmed.hasPrefix(xssi) {
                let after = trimmed.dropFirst(xssi.count).drop(while: { $0 == "\r" || $0 == "\n" || $0 == "\r\n" })
                buffer = String(after)
            } else {
                buffer = String(trimmed)
            }
            strippedXSSI = true
        }

        while true {
            buffer = String(buffer.drop(while: \.isWhitespace))
            if buffer.isEmpty { break }

            // Swift treats "\r\n" as one Character, so it has to be matched explicitly.
            guard let newlineIdx = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }) else {
                if buffer.count <= 64 && buffer.allSatisfy({ $0.isNumber || $0 == " " || $0 == "\t" }) {
                    break
                }
                throw GeminiWebProtocolError.invalidFrame("Invalid Gemini Web batchexecute frame header")
            }

            let headerLine = String(buffer[..<newlineIdx]).trimmingCharacters(in: .whitespaces)
            guard !headerLine.isEmpty, headerLine.count <= 9, let frameLen = Int(headerLine) else {
                throw GeminiWebProtocolError.invalidFrame("Invalid Gemini Web batchexecute frame header")
            }
            guard frameLen <= maxFrameChars else {
                throw GeminiWebProtocolError.invalidFrame("Gemini Web batchexecute frame exceeds size limit")
            }

            let bodyStart = buffer.index(after: newlineIdx)
            let isCRLF = buffer[newlineIdx] == "\r\n"

            let remainingCount = buffer.distance(from: bodyStart, to: buffer.endIndex)
            let adjustedLen = max(0, frameLen - (isCRLF ? 2 : 1))
            if remainingCount < adjustedLen {
                break
            }

            let candidateEnd = buffer.index(bodyStart, offsetBy: adjustedLen)
            let endIdx: String.Index
            if candidateEnd > bodyStart,
               buffer[buffer.index(before: candidateEnd)] == "\n" || buffer[buffer.index(before: candidateEnd)] == "\r\n" {
                endIdx = candidateEnd
            } else if remainingCount >= frameLen {
                endIdx = buffer.index(bodyStart, offsetBy: frameLen)
            } else if let lineEnd = buffer[bodyStart...].firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
                endIdx = buffer.index(after: lineEnd)
            } else {
                break
            }

            let rawFrame = String(buffer[bodyStart..<endIdx])
            buffer = String(buffer[endIdx...])
            sawFrame = true
            try decodeFrame(rawFrame, into: &events)
        }
        return events
    }

    public func finish() throws -> [GeminiWebBatchexecuteEvent] {
        let trailing = buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : try push("\n")
        if !buffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw GeminiWebProtocolError.invalidFrame("Truncated Gemini Web batchexecute response")
        }
        return trailing
    }

    private func decodeFrame(_ rawFrame: String, into events: inout [GeminiWebBatchexecuteEvent]) throws {
        let parsed: Any
        if let data = rawFrame.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data, options: []) {
            parsed = obj
        } else if let lineEnd = rawFrame.firstIndex(of: "\n") {
            let recovered = String(rawFrame[..<lineEnd])
            buffer = String(rawFrame[rawFrame.index(after: lineEnd)...]) + buffer
            guard let data = recovered.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data, options: []) else {
                throw GeminiWebProtocolError.invalidFrame("Invalid JSON in Gemini Web batchexecute frame")
            }
            parsed = obj
        } else {
            throw GeminiWebProtocolError.invalidFrame("Invalid JSON in Gemini Web batchexecute frame")
        }

        guard let rows = parsed as? [Any] else { return }
        for row in rows {
            guard let envelope = row as? [Any], let tag = envelope.first as? String else { continue }
            if tag == "wrb.fr" {
                let rpcId = (envelope.count > 1 ? envelope[1] as? String : nil) ?? ""
                let inner = envelope.count > 2 ? envelope[2] : nil
                if let innerStr = inner as? String {
                    guard let innerData = innerStr.data(using: .utf8),
                          let innerObj = try? JSONSerialization.jsonObject(with: innerData, options: [.fragmentsAllowed]) else {
                        throw GeminiWebProtocolError.invalidFrame("Invalid inner JSON in Gemini Web batchexecute response")
                    }
                    events.append(.rpc(rpcId: rpcId, payload: innerObj))
                } else if inner == nil || inner is NSNull {
                    let rawStatus = envelope.count > 5 ? envelope[5] : nil
                    let code: Int = {
                        if let arr = rawStatus as? [Any], let n = arr.first as? NSNumber { return n.intValue }
                        if let n = rawStatus as? NSNumber { return n.intValue }
                        return 0
                    }()
                    let suffix = code != 0 ? " (RPC \(code))" : ""
                    events.append(.error(code: code, rpcId: rpcId, message: "Gemini Web \(rpcId.isEmpty ? "StreamGenerate" : rpcId) returned no payload\(suffix)"))
                }
            }
            // `["e", <n>, null, null, <bytes>]` is Google's end-of-response
            // trailer (frame count / byte length), not an error. Real RPC
            // failures arrive as `wrb.fr` rows with a null payload above.
        }
    }
}

public enum GeminiWebProtocolError: LocalizedError, Sendable {
    case invalidFrame(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFrame(let msg): return msg
        }
    }
}

// MARK: - StreamGenerate Accumulator

public final class GeminiWebStreamAccumulator {
    private struct CandidateAccum {
        var conversationId: String
        var responseId: String
        var candidateId: String
        var text: String
        var thought: String?
        var media: [String: SyncedMediaPart]
        var latestRaw: [Any]
    }

    private var candidates: [String: CandidateAccum] = [:]
    private var primaryId: String?
    private var fallbackConversationId = ""
    private var fallbackResponseId = ""
    public private(set) var frameCount = 0

    public init() {}

    public func push(_ payload: Any) -> GeminiWebTurnSnapshot? {
        var found = false

        func visit(_ node: Any?, depth: Int) {
            guard depth <= 8 else { return }
            if let cand = GeminiWebDirectProtocol.extractCandidate(from: node) {
                found = true
                if !cand.conversationId.isEmpty { fallbackConversationId = cand.conversationId }
                if !cand.responseId.isEmpty { fallbackResponseId = cand.responseId }
                let key = cand.candidateId.isEmpty ? "anon_\(primaryId ?? "0")" : cand.candidateId
                let existing = candidates[key]
                let mergedText = Self.mergeStreamText(previous: existing?.text ?? "", incoming: cand.text)
                var media = existing?.media ?? [:]
                GeminiWebDirectProtocol.collectMedia(from: cand.raw, into: &media)
                let thought = GeminiWebDirectProtocol.collectThought(from: cand.raw) ?? existing?.thought
                candidates[key] = CandidateAccum(
                    conversationId: cand.conversationId.isEmpty ? (existing?.conversationId ?? fallbackConversationId) : cand.conversationId,
                    responseId: cand.responseId.isEmpty ? (existing?.responseId ?? fallbackResponseId) : cand.responseId,
                    candidateId: key,
                    text: mergedText,
                    thought: thought,
                    media: media,
                    latestRaw: cand.raw
                )
                if primaryId == nil { primaryId = key }
                return
            }
            guard let arr = node as? [Any] else { return }
            if let c = arr.first as? String, c.hasPrefix("c_") { fallbackConversationId = c }
            if arr.count > 1, let r = arr[1] as? String, r.hasPrefix("r_") { fallbackResponseId = r }
            for child in arr { visit(child, depth: depth + 1) }
        }

        visit(payload, depth: 0)
        guard found || !candidates.isEmpty else { return nil }
        frameCount += 1
        return snapshot(done: false)
    }

    public func snapshot(done: Bool) -> GeminiWebTurnSnapshot? {
        let primary = primaryId.flatMap { candidates[$0] } ?? candidates.values.first
        guard primary != nil || !fallbackConversationId.isEmpty else { return nil }
        let candidateId = primary?.candidateId ?? "rc_pending"
        let conversationId = (primary?.conversationId.isEmpty == false ? primary?.conversationId : nil) ?? fallbackConversationId
        let responseId = (primary?.responseId.isEmpty == false ? primary?.responseId : nil) ?? fallbackResponseId
        let raw = primary?.latestRaw ?? []
        let tools = primary != nil ? GeminiWebDirectProtocol.collectTools(from: raw, candidateId: candidateId, done: done) : []
        let citations = primary != nil ? GeminiWebDirectProtocol.collectCitations(from: raw) : []
        return GeminiWebTurnSnapshot(
            conversationId: conversationId,
            responseId: responseId,
            candidateId: candidateId,
            text: primary?.text ?? "",
            thought: primary?.thought,
            tools: tools,
            media: primary.map { Array($0.media.values) } ?? [],
            citations: citations
        )
    }

    private static func mergeStreamText(previous: String, incoming: String) -> String {
        if incoming.isEmpty || incoming == previous { return previous }
        if previous.isEmpty { return incoming }
        if incoming.hasPrefix(previous) || previous.hasPrefix(incoming) {
            return incoming.count >= previous.count ? incoming : previous
        }
        return previous + incoming
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
