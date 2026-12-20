import Foundation

/// Immutable snapshot of credentials & model preferences needed to invoke any signed-in
/// on-device direct agent from a local multi-agent Collaboration Room.
public struct LocalRoomDirectContext: Sendable {
    public let geminiCredentials: GeminiWebDirectCredentials?
    public let geminiModel: GeminiWebModelOption?
    public let geminiOAuthCredentials: GeminiOAuthCredentials?
    public let geminiOAuthModelId: String
    public let dotCredentials: DotDirectCredentials?
    public let dotModelId: String
    public let dotProfile: DotDirectProfile?
    /// Single-chat Dot messaging room IDs that Collaboration Rooms must NEVER write into.
    public let excludedDotRoomIds: Set<String>
    /// Single-chat native Dot thread IDs that Collaboration Rooms must NEVER reuse.
    public let excludedDotThreadIds: Set<String>
    public let museCredentials: MuseDirectCredentials?
    public let harkCredentials: HarkDirectCredentials?

    public init(
        geminiCredentials: GeminiWebDirectCredentials?,
        geminiModel: GeminiWebModelOption?,
        geminiOAuthCredentials: GeminiOAuthCredentials? = nil,
        geminiOAuthModelId: String = GeminiOAuthModelOption.defaultModelId,
        dotCredentials: DotDirectCredentials?,
        dotModelId: String,
        dotProfile: DotDirectProfile?,
        excludedDotRoomIds: Set<String> = [],
        excludedDotThreadIds: Set<String> = [],
        museCredentials: MuseDirectCredentials?,
        harkCredentials: HarkDirectCredentials?
    ) {
        self.geminiCredentials = geminiCredentials
        self.geminiModel = geminiModel
        self.geminiOAuthCredentials = geminiOAuthCredentials
        self.geminiOAuthModelId = geminiOAuthModelId
        self.dotCredentials = dotCredentials
        self.dotModelId = dotModelId
        self.dotProfile = dotProfile
        self.excludedDotRoomIds = excludedDotRoomIds
        self.excludedDotThreadIds = excludedDotThreadIds
        self.museCredentials = museCredentials
        self.harkCredentials = harkCredentials
    }
}

public struct LocalRoomMemberReply: Equatable, Sendable {
    public let text: String
    public let media: [SyncedMediaPart]
    public let updatedSessionId: String?

    public init(text: String, media: [SyncedMediaPart] = [], updatedSessionId: String? = nil) {
        self.text = text
        self.media = media
        self.updatedSessionId = updatedSessionId
    }
}

public enum LocalRoomError: LocalizedError, Sendable {
    case unsupportedPlatform(String)
    case notSignedIn(String)
    case emptyReply(String)
    case webMembersDisabled(String)
    case harkProjectUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform(let name):
            return String.localizedStringWithFormat(
                String(localized: "Room.Local.UnsupportedPlatform", defaultValue: "%@ does not support on-device direct chat yet."),
                name
            )
        case .notSignedIn(let name):
            return String.localizedStringWithFormat(
                String(localized: "Room.Local.NotSignedIn", defaultValue: "Sign in to %@ in Settings to use it in on-device rooms."),
                name
            )
        case .emptyReply(let name):
            return String.localizedStringWithFormat(
                String(localized: "Room.Local.EmptyReply", defaultValue: "%@ returned an empty reply."),
                name
            )
        case .webMembersDisabled(let name):
            return String.localizedStringWithFormat(
                String(localized: "Room.Local.WebMembersDisabled", defaultValue: "%@ is a web session. Turn on web members for rooms (experimental) in Settings to use it here."),
                name
            )
        case .harkProjectUnavailable(let name):
            return String.localizedStringWithFormat(
                String(localized: "Room.Local.HarkProjectUnavailable", defaultValue: "Could not create a separate Hark project for %@, so nothing was sent to your main Hark chat."),
                name
            )
        }
    }
}

/// Pure routing, prompt construction, and direct-client invocation helpers for on-device
/// multi-agent Collaboration Rooms (no desktop bridge required).
public enum LocalRoomOrchestrator {
    public static let localRoomPrefix = "room_ios_"
    public static let sessionMapDefaultsKey = "botloft.localRoomSessions.v1"

    public static func makeLocalRoomId() -> String {
        "\(localRoomPrefix)\(UUID().uuidString.lowercased().prefix(12))"
    }

    // MARK: - @Mention Parsing & Speaker Routing

    /// Parses `@MemberName` (ASCII `@` or fullwidth `＠`) references in order of appearance.
    /// Matches full member names (including spaces like `@Gemini Web` or `@ChatGPT Dot`) first,
    /// then falls back to platform short labels (`@Gemini`, `@Dot`, `@Muse`, `@Hark`).
    public static func parseMentionedMemberIds(
        in text: String,
        members: [SyncedRoomMember]
    ) -> [String] {
        guard !text.isEmpty, !members.isEmpty else { return [] }
        let normalized = text.replacingOccurrences(of: "＠", with: "@")
        let lowerText = normalized.lowercased()

        // Build candidate (aliasLower, botId) pairs sorted longest-first so "Gemini Web" matches before "Gemini".
        var aliases: [(alias: String, botId: String)] = []
        for m in members {
            let cleanName = m.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanName.isEmpty {
                aliases.append((cleanName.lowercased(), m.botId))
            }
            if let platform = m.platform {
                let short = platform.shortLabel.lowercased()
                if short != cleanName.lowercased() {
                    aliases.append((short, m.botId))
                }
                let display = platform.displayName.lowercased()
                if display != cleanName.lowercased() && display != short {
                    aliases.append((display, m.botId))
                }
            }
        }
        aliases.sort { $0.alias.count > $1.alias.count }

        var matched: [(pos: String.Index, botId: String)] = []
        var searchStart = lowerText.startIndex
        while searchStart < lowerText.endIndex,
              let atIdx = lowerText[searchStart...].firstIndex(of: "@") {
            let validBoundary: Bool
            if atIdx == lowerText.startIndex {
                validBoundary = true
            } else {
                let prev = lowerText[lowerText.index(before: atIdx)]
                validBoundary = prev.isWhitespace || prev.isNewline || prev.isPunctuation
            }
            let afterAt = lowerText.index(after: atIdx)
            if validBoundary && afterAt < lowerText.endIndex {
                let remainder = lowerText[afterAt...]
                for candidate in aliases {
                    guard remainder.hasPrefix(candidate.alias) else { continue }
                    let endIdx = lowerText.index(afterAt, offsetBy: candidate.alias.count)
                    let validEnd: Bool
                    if endIdx == lowerText.endIndex {
                        validEnd = true
                    } else {
                        let nextCh = lowerText[endIdx]
                        validEnd = nextCh.isWhitespace || nextCh.isNewline || nextCh.isPunctuation || nextCh == ":" || nextCh == "："
                    }
                    if validEnd {
                        matched.append((atIdx, candidate.botId))
                        break
                    }
                }
            }
            searchStart = afterAt
        }

        var ordered: [String] = []
        var seen = Set<String>()
        for item in matched.sorted(by: { $0.pos < $1.pos }) {
            if seen.insert(item.botId).inserted {
                ordered.append(item.botId)
            }
        }
        return ordered
    }

    /// Short default room name: the first two members' short labels plus a count of the rest
    /// (for example "Dot · Gemini +2"), so the header does not repeat every full member name.
    public static func defaultRoomTitle(members: [SyncedRoomMember]) -> String {
        let labels = members.map { $0.platform?.shortLabel ?? $0.name }
        guard labels.count > 2 else { return labels.joined(separator: " · ") }
        return labels.prefix(2).joined(separator: " · ") + " +\(labels.count - 2)"
    }

    public static let everyoneAliases = ["all", "everyone", "所有人", "全体", "全员"]

    /// True when the text addresses every member with `@all` (or `@everyone`, `@所有人`, `@全体`, `@全员`).
    public static func mentionsEveryone(in text: String) -> Bool {
        let normalized = text.replacingOccurrences(of: "＠", with: "@").lowercased()
        var searchStart = normalized.startIndex
        while searchStart < normalized.endIndex,
              let atIdx = normalized[searchStart...].firstIndex(of: "@") {
            let afterAt = normalized.index(after: atIdx)
            let validStart: Bool
            if atIdx == normalized.startIndex {
                validStart = true
            } else {
                let prev = normalized[normalized.index(before: atIdx)]
                validStart = prev.isWhitespace || prev.isNewline || prev.isPunctuation
            }
            if validStart {
                let remainder = normalized[afterAt...]
                for alias in everyoneAliases where remainder.hasPrefix(alias) {
                    // Chinese aliases need no trailing separator ("@所有人你们怎么看").
                    if alias.unicodeScalars.contains(where: { $0.value > 0x2E80 }) { return true }
                    let endIdx = normalized.index(afterAt, offsetBy: alias.count)
                    if endIdx == normalized.endIndex { return true }
                    let next = normalized[endIdx]
                    if next.isWhitespace || next.isNewline || next.isPunctuation { return true }
                }
            }
            searchStart = afterAt
        }
        return false
    }

    /// Resolves which members should respond to a user message and whether they run concurrently.
    /// - Explicit `@mentions`: only the mentioned members respond.
    /// - No `@mentions` in `manual` mode: all members respond concurrently.
    /// - No `@mentions` in `auto` mode: all members respond sequentially (seeing each other's replies),
    ///   with `@mention` handoff relays up to `turnLimit`.
    public static func initialSpeakerPlan(
        text: String,
        mode: String,
        members: [SyncedRoomMember]
    ) -> (targets: [SyncedRoomMember], runConcurrently: Bool) {
        if mentionsEveryone(in: text) {
            return (members, mode == "manual" && members.count > 1)
        }
        let mentionedIds = parseMentionedMemberIds(in: text, members: members)
        if !mentionedIds.isEmpty {
            let targets = mentionedIds.compactMap { id in members.first(where: { $0.botId == id }) }
            return (targets, mode == "manual" && targets.count > 1)
        }
        if mode == "manual" {
            return (members, members.count > 1)
        }
        return (members, false)
    }

    /// In `auto` relay mode, inspects an assistant's reply for `@teammate` handoffs.
    /// Excludes self and caps the returned queue to stay strictly within `turnLimit`.
    public static func nextRelayTargets(
        replyText: String,
        speakerBotId: String,
        members: [SyncedRoomMember],
        completedTurns: Int,
        turnLimit: Int
    ) -> [SyncedRoomMember] {
        let remaining = max(0, turnLimit - completedTurns)
        guard remaining > 0 else { return [] }
        let ids = parseMentionedMemberIds(in: replyText, members: members)
            .filter { $0 != speakerBotId }
        let resolved = ids.compactMap { id in members.first(where: { $0.botId == id }) }
        return Array(resolved.prefix(remaining))
    }

    // MARK: - Context Prompt Builder

    public static func buildMemberPrompt(
        room: SyncedRoom,
        member: SyncedRoomMember,
        history: [SyncedRoomMessage],
        triggerText: String,
        isFollowUpRelay: Bool
    ) -> String {
        if member.platform == .hark {
            return buildHarkPrompt(
                member: member,
                history: history,
                triggerText: triggerText,
                isFollowUpRelay: isFollowUpRelay
            )
        }

        let teammates = room.members
            .filter { $0.botId != member.botId }
            .map(\.name)
            .joined(separator: ", ")

        var lines: [String] = []
        lines.append("[Group Chat: \(room.title)]")
        if !room.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Goal: \(room.goal)")
        }
        lines.append("You are \(member.name). Other agents in this room: \(teammates.isEmpty ? "none" : teammates).")
        if room.mode == "auto" {
            lines.append("Reply concisely as \(member.name). Only @mention another agent if you genuinely need them to follow up; otherwise conclude directly.")
        } else {
            lines.append("Reply concisely and helpfully as \(member.name).")
        }

        let recent = history
            .filter { $0.notice != true && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(14)

        if !recent.isEmpty {
            lines.append("")
            lines.append("Recent conversation:")
            for msg in recent {
                let speaker = msg.isUser ? "User" : msg.author
                let clean = msg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let snippet = clean.count > 1200 ? String(clean.prefix(1200)) + "…" : clean
                lines.append("[\(speaker)]: \(snippet)")
            }
        }

        lines.append("")
        if isFollowUpRelay {
            lines.append("You were just mentioned in the group chat. Respond to the latest point above.")
        } else {
            lines.append("Respond to the user's latest message: \(triggerText)")
        }
        return lines.joined(separator: "\n")
    }

    /// Hark only ever receives the user's own words. Replies other members posted since Hark
    /// last spoke are quoted in plain language; no role, room or instruction wrapper is added.
    public static func buildHarkPrompt(
        member: SyncedRoomMember,
        history: [SyncedRoomMessage],
        triggerText: String,
        isFollowUpRelay: Bool
    ) -> String {
        let visible = history.filter {
            $0.notice != true && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let lastOwnIndex = visible.lastIndex { $0.authorBotId == member.botId }
        let lastUserIndex = visible.lastIndex { $0.isUser }
        let unseen = lastOwnIndex.map { Array(visible[($0 + 1)...]) } ?? visible

        let quotes = unseen
            .filter { !$0.isUser && $0.authorBotId != member.botId }
            .suffix(6)
            .map { message -> String in
                let clean = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let snippet = clean.count > 1200 ? String(clean.prefix(1200)) + "…" : clean
                return String.localizedStringWithFormat(
                    String(localized: "Room.Hark.Quote", defaultValue: "%@ said: %@"),
                    message.author,
                    snippet
                )
            }

        let userWords = triggerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quotes.isEmpty else { return userWords }
        let quoted = quotes.joined(separator: "\n\n")

        guard isFollowUpRelay else {
            return quoted + "\n\n" + userWords
        }
        let askOpinion = String(localized: "Room.Hark.AskOpinion", defaultValue: "What do you think?")
        let hasSeenUserWords: Bool = {
            guard let lastOwnIndex, let lastUserIndex else { return false }
            return lastOwnIndex > lastUserIndex
        }()
        if hasSeenUserWords || userWords.isEmpty {
            return quoted + "\n\n" + askOpinion
        }
        return userWords + "\n\n" + quoted + "\n\n" + askOpinion
    }

    // MARK: - On-Device Direct Client Invocation

    public static func invokeDirectMember(
        member: SyncedRoomMember,
        prompt: String,
        existingSessionId: String?,
        context: LocalRoomDirectContext,
        allowHarkMainConversation: Bool = true,
        onPartialText: @escaping @Sendable (String) async -> Void
    ) async throws -> LocalRoomMemberReply {
        guard let platform = member.platform else {
            throw LocalRoomError.unsupportedPlatform(member.name)
        }

        switch platform {
        case .geminiWeb:
            guard let creds = context.geminiCredentials, creds.hasSigningCookie else {
                throw LocalRoomError.notSignedIn(member.name)
            }
            let snap = try await GeminiWebDirectClient.shared.streamMessage(
                credentials: creds,
                text: prompt,
                conversationId: existingSessionId,
                explicitCursor: nil,
                model: context.geminiModel,
                attachments: []
            ) { partial in
                await onPartialText(partial.renderedTextWithCitations)
            }
            let media: [SyncedMediaPart]
            if snap.media.isEmpty {
                media = []
            } else {
                media = await GeminiWebDirectClient.shared.resolveMediaParts(
                    credentials: creds,
                    parts: snap.media
                )
            }
            let text = snap.renderedTextWithCitations.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || !media.isEmpty else {
                throw LocalRoomError.emptyReply(member.name)
            }
            let nextSid = snap.conversationId.isEmpty
                ? existingSessionId
                : GeminiWebDirectProtocol.normalizeConversationId(snap.conversationId)
            return LocalRoomMemberReply(text: text, media: media, updatedSessionId: nextSid)

        case .geminiOAuth:
            guard let creds = context.geminiOAuthCredentials, creds.isUsableOrRefreshable() else {
                throw LocalRoomError.notSignedIn(member.name)
            }
            let sessionId = (existingSessionId?.isEmpty == false)
                ? existingSessionId!
                : "room_\(UUID().uuidString.lowercased())"
            let finalUpdate = try await GeminiOAuthClient.shared.streamChat(
                credentials: creds,
                modelId: context.geminiOAuthModelId,
                sessionId: sessionId,
                history: [],
                prompt: prompt,
                attachments: []
            ) { partial in
                if !partial.text.isEmpty {
                    await onPartialText(partial.text)
                }
            }
            let text = finalUpdate.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || !finalUpdate.media.isEmpty else {
                throw LocalRoomError.emptyReply(member.name)
            }
            return LocalRoomMemberReply(
                text: text,
                media: finalUpdate.media,
                updatedSessionId: sessionId
            )

        case .dot:
            guard let creds = context.dotCredentials, creds.isUsableOrRefreshable() else {
                throw LocalRoomError.notSignedIn(member.name)
            }
            if !context.dotModelId.isEmpty {
                let safeThreadId: String? = {
                    guard let sid = existingSessionId, !sid.isEmpty, !context.excludedDotThreadIds.contains(sid) else {
                        return nil
                    }
                    return sid
                }()
                let update = try await DotDirectClient.shared.streamNativeTurn(
                    credentials: creds,
                    text: prompt,
                    threadId: safeThreadId,
                    model: context.dotModelId,
                    effort: "medium"
                ) { partial in
                    await onPartialText(partial.text)
                }
                let text = update.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    throw LocalRoomError.emptyReply(member.name)
                }
                return LocalRoomMemberReply(
                    text: text,
                    media: [],
                    updatedSessionId: update.threadId.isEmpty ? safeThreadId : update.threadId
                )
            }

            // Dot Room (Calpico) mode: ALWAYS use an isolated dedicated room/profile for Rooms,
            // never writing into single-chat's active or primary Dot messaging room.
            let profiles = (try? await DotDirectClient.shared.listProfiles(credentials: creds)) ?? []
            var excludedRooms = context.excludedDotRoomIds
            if let primaryRoom = DotDirectProtocol.selectDotProfile(from: profiles)?.messagingRoomId, !primaryRoom.isEmpty {
                excludedRooms.insert(primaryRoom)
            }
            if let passedProfileRoom = context.dotProfile?.messagingRoomId, !passedProfileRoom.isEmpty {
                excludedRooms.insert(passedProfileRoom)
            }

            let profile: DotDirectProfile
            if let dedicated = DotDirectProtocol.selectDedicatedRoomProfile(
                from: profiles,
                existingRoomId: existingSessionId,
                excludedSingleChatRoomIds: excludedRooms
            ) {
                profile = dedicated
            } else {
                profile = try await DotDirectClient.shared.createProfile(
                    credentials: creds,
                    displayName: "BotLoft Room",
                    hasExisting: !profiles.isEmpty
                )
            }
            let replies = try await DotDirectClient.shared.sendAndWatchRoomReply(
                credentials: creds,
                dotId: profile.id,
                roomId: profile.messagingRoomId,
                text: prompt,
                attachments: [],
                onReply: { partials in
                    let joined = partials.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
                    if !joined.isEmpty {
                        await onPartialText(joined)
                    }
                },
                onActivity: { _ in }
            )
            let combinedText = replies.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
            let rawMedia = replies.flatMap { msg in
                DotDirectProtocol.toSyncedMessages(roomMessages: [msg], botId: member.botId, accountId: "local")
                    .compactMap(\.media)
                    .flatMap { $0 }
            }
            let resolvedMedia: [SyncedMediaPart]
            if rawMedia.isEmpty {
                resolvedMedia = []
            } else {
                resolvedMedia = await DotDirectClient.shared.resolveMediaParts(credentials: creds, parts: rawMedia)
            }
            guard !combinedText.isEmpty || !resolvedMedia.isEmpty else {
                throw LocalRoomError.emptyReply(member.name)
            }
            return LocalRoomMemberReply(
                text: combinedText,
                media: resolvedMedia,
                updatedSessionId: profile.messagingRoomId
            )

        case .metaMuse:
            guard let creds = context.museCredentials, creds.hasHatchSession else {
                throw LocalRoomError.notSignedIn(member.name)
            }
            let finalUpdate = try await MuseDirectClient.shared.streamChat(
                credentials: creds,
                text: prompt,
                sessionId: existingSessionId,
                attachments: [],
                knownAssistantIds: [],
                onAck: { _ in },
                onUpdate: { partial in
                    if !partial.text.isEmpty {
                        await onPartialText(partial.text)
                    }
                }
            )
            let resolvedMedia: [SyncedMediaPart]
            if finalUpdate.media.isEmpty {
                resolvedMedia = []
            } else {
                resolvedMedia = await MuseDirectClient.shared.resolveMediaParts(
                    credentials: creds,
                    parts: finalUpdate.media
                )
            }
            let text = finalUpdate.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || !resolvedMedia.isEmpty else {
                throw LocalRoomError.emptyReply(member.name)
            }
            return LocalRoomMemberReply(
                text: text,
                media: resolvedMedia,
                updatedSessionId: finalUpdate.sessionId.isEmpty ? existingSessionId : finalUpdate.sessionId
            )

        case .hark:
            guard let creds = context.harkCredentials, creds.hasSessionCookie else {
                throw LocalRoomError.notSignedIn(member.name)
            }
            let conversationId: String
            if let existing = existingSessionId, !existing.isEmpty {
                conversationId = existing
            } else if allowHarkMainConversation {
                conversationId = try await HarkDirectClient.shared.resolveMainConversationId(credentials: creds)
            } else {
                throw LocalRoomError.harkProjectUnavailable(member.name)
            }
            return try await invokeHarkMember(
                credentials: creds,
                conversationId: conversationId,
                prompt: prompt,
                name: member.name,
                onPartial: onPartialText
            )

        default:
            throw LocalRoomError.unsupportedPlatform(member.name)
        }
    }

    /// Sends one prompt into a Hark conversation and waits for the reply. If the live watch ends
    /// without text (common on a brand-new project), keeps polling that conversation's history
    /// for the new assistant message.
    public static func invokeHarkMember(
        credentials: HarkDirectCredentials,
        conversationId: String,
        prompt: String,
        name: String,
        onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> LocalRoomMemberReply {
        let client = HarkDirectClient.shared
        let before = (try? await client.fetchHistory(credentials: credentials, conversationId: conversationId)) ?? []
        let beforeIds = Set(before.map(\.id))
        let ack = try await client.sendMessage(credentials: credentials, conversationId: conversationId, text: prompt)
        let result = try await client.watchReply(
            credentials: credentials,
            conversationId: conversationId,
            sendAck: ack,
            afterMessageIds: beforeIds
        ) { partialMsg, _ in
            if !partialMsg.content.isEmpty {
                await onPartial(partialMsg.content)
            }
        }
        var text = (result.reply?.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            for _ in 0..<40 {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                let history = (try? await client.fetchHistory(credentials: credentials, conversationId: conversationId)) ?? []
                if let found = history.last(where: { msg in
                    !beforeIds.contains(msg.id)
                        && msg.id != ack.idempotencyKey
                        && msg.id != ack.userMessageId
                        && msg.role != "user"
                        && msg.isStreaming != true
                        && !msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }) {
                    text = found.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    await onPartial(text)
                    break
                }
            }
        }
        guard !text.isEmpty else {
            if let err = result.errorMessage, !err.isEmpty {
                throw NSError(domain: "LocalRoom", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(name): \(err)"])
            }
            throw LocalRoomError.emptyReply(name)
        }
        return LocalRoomMemberReply(text: text, media: [], updatedSessionId: conversationId)
    }
}
