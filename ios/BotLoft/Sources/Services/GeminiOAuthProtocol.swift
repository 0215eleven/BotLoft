// Derived from OpenMinis/OpenMinis (https://github.com/OpenMinis/OpenMinis),
// licensed under the GNU General Public License, Version 3.0 (GPL-3.0).
// Original sources: src/ios/Providers/Gemini/GeminiWireFormat.swift,
// src/ios/Providers/Gemini/GeminiProvider.swift, and src/ios/Providers/Gemini/GeminiModelsAPI.swift.
// Adapted for BotLoft iOS.

import Foundation

public struct GeminiOAuthModelOption: Codable, Identifiable, Equatable, Sendable {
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

    /// Built-in fallback model list used when Google's standard `/v1beta/models` endpoint
    /// returns 403 for Cloud Code Assist OAuth scopes (matching OpenMinis `GeminiModelsAPI`).
    public static let defaultModels: [GeminiOAuthModelOption] = [
        GeminiOAuthModelOption(
            id: "gemini-2.5-pro",
            displayName: "Gemini 2.5 Pro",
            description: "High-capability reasoning & coding",
            isDefault: true
        ),
        GeminiOAuthModelOption(
            id: "gemini-2.5-flash",
            displayName: "Gemini 2.5 Flash",
            description: "Fast everyday responses"
        ),
        GeminiOAuthModelOption(
            id: "gemini-2.5-flash-lite",
            displayName: "Gemini 2.5 Flash-Lite",
            description: "Lightweight & fast"
        ),
        GeminiOAuthModelOption(
            id: "gemini-3-pro-preview",
            displayName: "Gemini 3 Pro Preview",
            description: "Next-gen preview model"
        ),
        GeminiOAuthModelOption(
            id: "gemini-3-flash-preview",
            displayName: "Gemini 3 Flash Preview",
            description: "Fast next-gen preview model"
        )
    ]

    public static let defaultModelId = "gemini-2.5-pro"
}

/// Wire-format helper enforcing Gemini's protobuf `oneof` invariant on `contents[].parts[]`
/// so empty text parts (`{"text": ""}`) are never sent and never trigger HTTP 400 INVALID_ARGUMENT.
public enum GeminiOAuthWireFormat {
    public static let nonEmptyPlaceholder = " "

    public static func nonEmptyText(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return nonEmptyPlaceholder }
        return text
    }

    public static func textPart(_ text: String?) -> [String: Any] {
        ["text": nonEmptyText(text)]
    }
}

public struct GeminiOAuthHistoryTurn: Equatable, Sendable {
    public let role: String // "user" | "model"
    public let text: String

    public init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

public enum GeminiOAuthStreamEvent: Equatable, Sendable {
    case textDelta(String)
    case thinkingDelta(String)
    case media(SyncedMediaPart)
    case finishReason(String)
    case modelVersion(String)
}

public struct GeminiOAuthStreamUpdate: Equatable, Sendable {
    public let text: String
    public let thought: String?
    public let media: [SyncedMediaPart]
    public let tools: [SyncedToolCall]
    public let finishReason: String?
    public let modelVersion: String?
    public let done: Bool

    public init(
        text: String,
        thought: String? = nil,
        media: [SyncedMediaPart] = [],
        tools: [SyncedToolCall] = [],
        finishReason: String? = nil,
        modelVersion: String? = nil,
        done: Bool
    ) {
        self.text = text
        self.thought = thought
        self.media = media
        self.tools = tools
        self.finishReason = finishReason
        self.modelVersion = modelVersion
        self.done = done
    }
}

/// Pure protocol, request builder, SSE parser, and error mapper for Gemini Cloud Code Assist OAuth.
public enum GeminiOAuthProtocol {
    public static let cloudCodeBaseURL = "https://cloudcode-pa.googleapis.com/v1internal"
    public static let modelsListURL = "https://generativelanguage.googleapis.com/v1beta/models"
    public static let cloudResourceManagerProjectsURL = "https://cloudresourcemanager.googleapis.com/v1/projects?filter=lifecycleState:ACTIVE"
    public static let cliUserAgent = "GeminiCLI/0.30.0 (darwin; arm64)"

    public static let clientMetadata: [String: String] = [
        "ideType": "GEMINI_CLI",
        "platform": "DARWIN_ARM64",
        "pluginType": "GEMINI"
    ]

    public static func streamGenerateURL() -> URL {
        URL(string: "\(cloudCodeBaseURL):streamGenerateContent?alt=sse")!
    }

    public static func loadCodeAssistURL() -> URL {
        URL(string: "\(cloudCodeBaseURL):loadCodeAssist")!
    }

    public static func onboardUserURL() -> URL {
        URL(string: "\(cloudCodeBaseURL):onboardUser")!
    }

    public static func operationURL(name: String) -> URL? {
        let trimmed = name.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !trimmed.isEmpty else { return nil }
        return URL(string: "\(cloudCodeBaseURL)/\(trimmed)")
    }

    public static func buildCloudCodeHeaders(accessToken: String, modelId: String) -> [String: String] {
        var headers: [String: String] = [
            "Content-Type": "application/json",
            "Accept": "text/event-stream",
            "Authorization": "Bearer \(accessToken)",
            "User-Agent": "GeminiCLI/0.30.0/\(modelId) (darwin; arm64)"
        ]
        if let metaData = try? JSONSerialization.data(withJSONObject: clientMetadata, options: [.sortedKeys]),
           let metaStr = String(data: metaData, encoding: .utf8) {
            headers["Client-Metadata"] = metaStr
        }
        return headers
    }

    public static func buildSetupHeaders(accessToken: String) -> [String: String] {
        [
            "Content-Type": "application/json",
            "Accept": "application/json",
            "Authorization": "Bearer \(accessToken)",
            "User-Agent": cliUserAgent
        ]
    }

    public static func generatePromptId() -> String {
        let hex = String(UInt64.random(in: 0...UInt64.max), radix: 16)
        return String(hex.prefix(13))
    }

    /// Builds a Cloud Code Assist `streamGenerateContent` request envelope with multi-turn context
    /// and GeminiWireFormat empty-part protection.
    public static func buildCloudCodeStreamBody(
        modelId: String,
        projectId: String,
        sessionId: String,
        history: [GeminiOAuthHistoryTurn],
        prompt: String,
        attachments: [MobileOutboundAttachment] = [],
        promptId: String? = nil
    ) -> [String: Any] {
        var contents: [[String: Any]] = []
        for turn in history {
            let trimmed = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let role = turn.role == "user" ? "user" : "model"
            contents.append([
                "role": role,
                "parts": [GeminiOAuthWireFormat.textPart(trimmed)]
            ])
        }

        var currentParts: [[String: Any]] = []
        for att in attachments {
            if let (mime, b64) = parseDataURL(att.dataUrl, fallbackMime: att.mimeType) {
                currentParts.append([
                    "inlineData": [
                        "mimeType": mime,
                        "data": b64
                    ]
                ])
            }
        }
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanPrompt.isEmpty || currentParts.isEmpty {
            currentParts.append(GeminiOAuthWireFormat.textPart(cleanPrompt))
        }
        contents.append([
            "role": "user",
            "parts": currentParts
        ])

        let innerRequest: [String: Any] = [
            "contents": contents,
            "session_id": sessionId
        ]

        return [
            "model": modelId,
            "project": projectId,
            "user_prompt_id": promptId ?? generatePromptId(),
            "request": innerRequest
        ]
    }

    /// Parses one SSE line (`data: {...}`) from Cloud Code Assist `streamGenerateContent?alt=sse`.
    public static func parseSSELine(_ line: String) -> [GeminiOAuthStreamEvent] {
        let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedLine.hasPrefix("data:") else { return [] }
        let payload = String(trimmedLine.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload != "[DONE]",
              let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return []
        }
        return parseStreamChunk(json)
    }

    public static func parseStreamChunk(_ json: [String: Any]) -> [GeminiOAuthStreamEvent] {
        let effective = (json["response"] as? [String: Any]) ?? json
        var events: [GeminiOAuthStreamEvent] = []

        if let mv = nonEmptyString(effective["modelVersion"]) {
            events.append(.modelVersion(mv))
        }

        if let candidates = effective["candidates"] as? [[String: Any]],
           let first = candidates.first {
            if let content = first["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]] {
                for part in parts {
                    if let text = part["text"] as? String, !text.isEmpty {
                        let isThought = (part["thought"] as? Bool) == true
                        events.append(isThought ? .thinkingDelta(text) : .textDelta(text))
                    }
                    if let inlineData = part["inlineData"] as? [String: Any],
                       let mime = nonEmptyString(inlineData["mimeType"]),
                       let b64 = nonEmptyString(inlineData["data"]) {
                        let kind = mime.lowercased().hasPrefix("image/") ? "image" : "file"
                        let ext = mime.split(separator: "/").last.map(String.init) ?? "bin"
                        events.append(.media(SyncedMediaPart(
                            kind: kind,
                            path: "data:\(mime);base64,\(b64)",
                            name: "gemini-output.\(ext)",
                            mimeType: mime
                        )))
                    }
                }
            }
            if let finish = nonEmptyString(first["finishReason"]) {
                events.append(.finishReason(finish))
            }
        }

        return events
    }

    /// Extracts a GCP / Cloud Code Assist project ID from `loadCodeAssist`, `onboardUser`,
    /// operation responses, or Cloud Resource Manager project lists.
    public static func extractProjectId(from raw: Any) -> String? {
        guard let json = raw as? [String: Any] else { return nil }
        if let str = nonEmptyString(json["cloudaicompanionProject"]) {
            return str
        }
        if let dict = json["cloudaicompanionProject"] as? [String: Any],
           let id = nonEmptyString(dict["id"]) {
            return id
        }
        if let response = json["response"] as? [String: Any] {
            if let id = extractProjectId(from: response) {
                return id
            }
        }
        if let project = nonEmptyString(json["project"]) {
            return project.split(separator: "/").last.map(String.init) ?? project
        }
        if let projectId = nonEmptyString(json["projectId"]) {
            return projectId
        }
        if let projects = json["projects"] as? [[String: Any]],
           let first = projects.first,
           let id = nonEmptyString(first["projectId"]) {
            return id
        }
        return nil
    }

    public static func parseModelsList(from raw: Any) -> [GeminiOAuthModelOption] {
        guard let json = raw as? [String: Any],
              let models = json["models"] as? [[String: Any]] else {
            return []
        }
        var seen = Set<String>()
        var out: [GeminiOAuthModelOption] = []
        for item in models {
            guard let fullName = nonEmptyString(item["name"]) else { continue }
            let id = fullName.replacingOccurrences(of: "models/", with: "")
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            if let methods = item["supportedGenerationMethods"] as? [String],
               !methods.contains("generateContent") {
                continue
            }
            let displayName = nonEmptyString(item["displayName"]) ?? id
            let description = nonEmptyString(item["description"])
            out.append(GeminiOAuthModelOption(
                id: id,
                displayName: displayName,
                description: description,
                isDefault: id == GeminiOAuthModelOption.defaultModelId
            ))
        }
        return out
    }

    /// Maps HTTP status codes and Cloud Code Assist / Google quota payloads to clear user-facing errors.
    public static func humanFriendlyError(
        statusCode: Int,
        body: String,
        retryAfterHeader: String? = nil
    ) -> String {
        let lower = body.lowercased()
        if statusCode == 429 || lower.contains("resource_exhausted") || lower.contains("quota") || lower.contains("rate limit") {
            let retryHint = extractRetryDelayHint(body: body, retryAfterHeader: retryAfterHeader)
            if let retryHint {
                return String(
                    format: String(
                        localized: "GeminiOAuth.Error.QuotaWithRetry",
                        defaultValue: "Gemini OAuth quota or rate limit reached (HTTP 429). Try again in %@ or switch to Flash / another model."
                    ),
                    retryHint
                )
            }
            return String(
                localized: "GeminiOAuth.Error.QuotaReached",
                defaultValue: "Gemini OAuth quota or rate limit reached (HTTP 429). Please wait a moment or switch to Gemini 2.5 Flash."
            )
        }
        if statusCode == 401 {
            return String(
                localized: "GeminiOAuth.Error.SessionExpired",
                defaultValue: "Google OAuth authorization expired. Please sign in again."
            )
        }
        if statusCode == 403 {
            if lower.contains("suspended") || lower.contains("disabled") || lower.contains("ineligible") {
                return String(
                    localized: "GeminiOAuth.Error.AccessRestricted",
                    defaultValue: "Google denied Cloud Code Assist access (HTTP 403). Your account may be restricted or not eligible."
                )
            }
            return String(
                localized: "GeminiOAuth.Error.Forbidden",
                defaultValue: "Google OAuth request forbidden (HTTP 403). Please re-authorize or check Cloud Code Assist access."
            )
        }
        if let apiMessage = extractGoogleErrorMessage(from: body), !apiMessage.isEmpty {
            return "Gemini OAuth (HTTP \(statusCode)): \(apiMessage)"
        }
        return "Gemini OAuth HTTP \(statusCode)"
    }

    private static func extractGoogleErrorMessage(from body: String) -> String? {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return nil
        }
        if let errObj = json["error"] as? [String: Any],
           let msg = nonEmptyString(errObj["message"]) {
            return String(msg.prefix(180))
        }
        return nil
    }

    private static func extractRetryDelayHint(body: String, retryAfterHeader: String?) -> String? {
        if let header = retryAfterHeader?.trimmingCharacters(in: .whitespacesAndNewlines),
           let secs = Int(header), secs > 0 {
            return formatSeconds(secs)
        }
        if let range = body.range(of: #""retryDelay"\s*:\s*"(\d+)(?:\.\d+)?s""#, options: .regularExpression) {
            let snippet = String(body[range])
            let digits = snippet.filter(\.isNumber)
            if let secs = Int(digits), secs > 0 {
                return formatSeconds(secs)
            }
        }
        return nil
    }

    private static func formatSeconds(_ secs: Int) -> String {
        if secs >= 60 {
            let mins = (secs + 59) / 60
            return "\(mins)m"
        }
        return "\(secs)s"
    }

    private static func parseDataURL(_ dataURL: String, fallbackMime: String?) -> (String, String)? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let header = String(dataURL[..<comma])
        let b64 = String(dataURL[dataURL.index(after: comma)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !b64.isEmpty else { return nil }
        let mime: String = {
            if header.hasPrefix("data:") {
                let afterData = header.dropFirst(5)
                if let semi = afterData.firstIndex(of: ";") {
                    let parsed = String(afterData[..<semi]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !parsed.isEmpty { return parsed }
                }
            }
            return fallbackMime ?? "application/octet-stream"
        }()
        return (mime, b64)
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let s = raw as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - SSE Stream Accumulator

public final class GeminiOAuthStreamAccumulator {
    public private(set) var text: String = ""
    public private(set) var thought: String = ""
    public private(set) var media: [SyncedMediaPart] = []
    public private(set) var finishReason: String?
    public private(set) var modelVersion: String?
    private let toolId: String

    public init(toolId: String = "gemini_oauth_thinking") {
        self.toolId = toolId
    }

    @discardableResult
    public func ingest(_ events: [GeminiOAuthStreamEvent]) -> Bool {
        guard !events.isEmpty else { return false }
        var changed = false
        for event in events {
            switch event {
            case .textDelta(let delta):
                text += delta
                changed = true
            case .thinkingDelta(let delta):
                thought += delta
                changed = true
            case .media(let part):
                media.append(part)
                changed = true
            case .finishReason(let reason):
                finishReason = reason
                changed = true
            case .modelVersion(let version):
                modelVersion = version
            }
        }
        return changed
    }

    public func makeSnapshot(done: Bool) -> GeminiOAuthStreamUpdate {
        let trimmedThought = thought.trimmingCharacters(in: .whitespacesAndNewlines)
        let tools: [SyncedToolCall] = {
            guard !trimmedThought.isEmpty else { return [] }
            let status = (done || !text.isEmpty) ? "completed" : "running"
            return [
                SyncedToolCall(
                    id: toolId,
                    name: "Thinking",
                    status: status,
                    summary: trimmedThought
                )
            ]
        }()
        return GeminiOAuthStreamUpdate(
            text: text,
            thought: trimmedThought.isEmpty ? nil : trimmedThought,
            media: media,
            tools: tools,
            finishReason: finishReason,
            modelVersion: modelVersion,
            done: done
        )
    }
}
