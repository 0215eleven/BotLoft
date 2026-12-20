import Foundation

/// Immutable snapshot of credentials & model preferences needed to invoke any signed-in
/// on-device direct agent from a local multi-agent Collaboration Room.
public struct LocalRoomDirectContext: Sendable {
    public let geminiCredentials: GeminiWebDirectCredentials?
    public let geminiModel: GeminiWebModelOption?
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

    // MARK: - Staged Modes (Peer Review, Commander)
    //
    // Prompt wording and commander plan parsing adapted from ldjx7/multi-agent-account-manager
    // (src-tauri/src/group_orchestrator.rs and session_manager/group_execution.rs), Apache-2.0.

    public enum ReviewStage: Equatable, Sendable {
        case draft
        case review
        case final
    }

    /// What a member produced in an earlier stage of the same round.
    public struct StageOutput: Equatable, Sendable {
        public let author: String
        public let text: String

        public init(author: String, text: String) {
            self.author = author
            self.text = text
        }
    }

    public struct CommanderTask: Equatable, Sendable {
        public let botId: String
        public let name: String
        public let instruction: String

        public init(botId: String, name: String, instruction: String) {
            self.botId = botId
            self.name = name
            self.instruction = instruction
        }
    }

    public enum CommanderPlan: Equatable, Sendable {
        case dispatch(summary: String, tasks: [CommanderTask])
        case finalAnswer(String)
    }

    /// One worker's result handed back to the commander; text is nil when the worker failed.
    public struct CommanderResult: Equatable, Sendable {
        public let name: String
        public let text: String?
        public let error: String?

        public init(name: String, text: String?, error: String? = nil) {
            self.name = name
            self.text = text
            self.error = error
        }
    }

    public static let maxCommanderRounds = 3
    public static let maxCommanderTasksPerRound = 6
    static let stageQuoteLimit = 2800

    /// Commander rounds for a room: its turn limit, kept between 1 and 3.
    public static func commanderRounds(turnLimit: Int) -> Int {
        min(maxCommanderRounds, max(1, turnLimit))
    }

    /// The commander is the room's coordinator when it takes part in the round, otherwise the
    /// first member asked.
    public static func resolveCommander(
        coordinatorId: String?,
        targets: [SyncedRoomMember]
    ) -> SyncedRoomMember? {
        if let flagged = targets.first(where: \.isCoordinator) {
            return flagged
        }
        if let coordinatorId, let match = targets.first(where: { $0.botId == coordinatorId }) {
            return match
        }
        return targets.first
    }

    /// The first member drafts, the last one writes the final answer, the ones between review.
    public static func reviewStage(index: Int, count: Int) -> ReviewStage {
        if index <= 0 { return .draft }
        if index >= count - 1 { return .final }
        return .review
    }

    /// Instruction for one peer-review stage. With nothing completed yet the member drafts,
    /// whatever its position, so a failed first member does not stall the others.
    public static func buildReviewInstruction(
        stage: ReviewStage,
        completed: [StageOutput],
        isHark: Bool
    ) -> String {
        guard !completed.isEmpty else {
            return isHark
                ? "请针对上面的问题给出清晰完整的初始方案与关键依据，请直接在回复正文完整输出内容，不要省略。"
                : "请针对当前问题给出清晰完整的初始方案与关键依据。"
        }
        let body = completed.enumerated().map { index, item -> String in
            let label = isHark ? "草稿要点\(index + 1)" : "前稿（\(item.author)）"
            return "### \(label)\n\(clipped(item.text, limit: stageQuoteLimit))"
        }.joined(separator: "\n\n")

        let isFinal = stage == .final
        if isHark {
            return isFinal
                ? "请结合以下待完善方案与修改建议，为我整理输出最终可直接落地的完整结论，请直接在回复正文完整输出内容，不要省略：\n\(body)"
                : "以下是一份待完善的方案要点，请直接为我指出其中的漏洞、边界风险与遗漏并给出具体修改建议，请直接在回复正文完整输出内容，不要省略：\n\(body)"
        }
        return isFinal
            ? "请结合以下初稿与审阅意见，整合输出最终可直接落地的完整结论：\n\(body)"
            : "请检查以下初稿中的漏洞、边界风险与遗漏，并给出具体修正建议：\n\(body)"
    }

    /// First instruction to the commander: split the goal into one task per worker.
    public static func buildCommanderInstruction(
        round: Int,
        maxRounds: Int,
        goal: String,
        workers: [SyncedRoomMember],
        commander: SyncedRoomMember
    ) -> String {
        let goalTrim = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workers.isEmpty else { return goalTrim }
        let names = workers.map(\.name)
        let roster = names.map { "- @\($0)" }.joined(separator: "\n")

        if commander.platform == .hark {
            let examples = names.prefix(2)
                .map { "@\($0): 给\($0)的具体分工内容与产出要求" }
                .joined(separator: "\n")
            return "请帮我先把下面这个需求拆解成可并行推进的分工任务，分别交给我身边的同事去完成：\n\n需求：\(goalTrim)\n\n可协助的同事：\n\(roster)\n\n请按以下要求整理分工：\n1. 这一步只需要你拆解任务并分配给他们，不要代替他们直接把全部成品写出来。\n2. 请直接用以下格式逐行写出每个人的具体任务与产出要求：\n\(examples)\n3. 仅当我只是打招呼（例如「你好」）而没有任何实际需求时，才直接简短回复。"
        }

        let examples = names.prefix(2)
            .map { "@\($0): 给 \($0) 的具体分工内容与产出要求" }
            .joined(separator: "\n")
        let instruction = "请担任本次协作的任务统筹（第 \(round)/\(maxRounds) 轮），根据下方目标为团队成员拆解并分配并行子任务。\n\n用户目标：\n\(goalTrim)\n\n可分配的协作者：\n\(roster)\n\n执行规则：\n1. 这一步请重点做好拆解与分工，不要代替协作者直接把最终成品全部写完。\n2. 请按下面格式为每位被分配任务的协作者单独写一行指令（请原样保留 @ 后的完整成员名）：\n\(examples)\n3. 仅当用户只是纯打招呼（例如「你好」）而没有任何实质任务时，才直接简短回复。"
        guard commander.platform == .dot else { return instruction }
        return instruction + "\n\n请在末尾附上完整的 " + codeFence + "dispatch 代码块，正文为 JSON。JSON 必须包含 tasks 数组，数组元素包含 member 和 task。member 保留上述完整成员名，task 写出具体任务。直接答复时，把完整答复放在代码块前，tasks 留空。"
    }

    /// Instruction for a worker carrying out one task the commander assigned.
    public static func buildWorkerInstruction(goal: String, subtask: String, isHark: Bool) -> String {
        let goalClip = clipped(goal, limit: 1200)
        let taskClip = clipped(subtask, limit: 3000)
        return isHark
            ? "整体需求：\n\(goalClip)\n\n请你重点完成下面这一部分任务：\n\(taskClip)\n\n请直接输出完整、清晰的结果。"
            : "整体目标：\n\(goalClip)\n\n你负责的专项子任务：\n\(taskClip)\n\n请专注完成你的子任务并给出清晰、完整的结果。"
    }

    /// Hands the workers' results back to the commander, who either writes the final answer
    /// or, while rounds remain, assigns follow-up tasks.
    public static func buildCommanderSynthesisInstruction(
        round: Int,
        maxRounds: Int,
        goal: String,
        results: [CommanderResult],
        isHark: Bool
    ) -> String {
        let goalClip = clipped(goal, limit: 1000)
        let joined = results.map { result -> String in
            let header = isHark ? "### \(result.name) 提交的内容" : "### @\(result.name) 产出"
            if let text = result.text {
                return "\(header)\n\(clipped(text, limit: stageQuoteLimit))"
            }
            let reason = result.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return "\(header)\n[执行失败\(reason.isEmpty ? "" : ": " + reason)]"
        }.joined(separator: "\n\n")
        let example = results.first?.name ?? "成员名"
        let hasRoundsLeft = round < maxRounds

        if isHark {
            let hint = hasRoundsLeft
                ? "如果以上内容已经足以回应需求，请直接为我整合成最终完整的成品答案（此时不要再写 @\(example): 这样的分配行）；只有当某位同事执行失败或仍缺关键信息时，才用「@\(example): 补充任务」的格式单独追补一句。"
                : "请直接综合以上各位同事提交的内容，为我整理输出最终完整的成品答案（不要再写 @\(example): 这样的分配行）。"
            return "原始需求：\n\(goalClip)\n\n各位同事提交的内容如下：\n\(joined)\n\n\(hint)"
        }
        let hint = hasRoundsLeft
            ? "当前为第 \(round)/\(maxRounds) 轮结果验收：若结果已齐备，请直接整合输出最终完整答案（不要再写 @\(example): 这样的分配行）；仅当某位协作者执行失败或仍缺关键信息时，才用「@\(example): 补充任务」的格式继续追派。"
            : "已达本轮协作上限（第 \(round)/\(maxRounds) 轮），请直接综合以上成员产出，向用户给出最终完整结论（不要再写 @\(example): 这样的分配行）。"
        return "用户目标：\n\(goalClip)\n\n各协作者回传结果：\n\(joined)\n\n\(hint)"
    }

    /// Reads the commander's reply: tasks for workers (a dispatch code block with JSON, or
    /// one "@Name: task" line per worker), or a final answer when no task is assigned.
    public static func parseCommanderPlan(reply: String, workers: [SyncedRoomMember]) -> CommanderPlan {
        let trimmed = reply
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !workers.isEmpty else { return .finalAnswer(trimmed) }

        var tasks: [CommanderTask] = []
        var seen = Set<String>()

        if let block = extractDispatchBlock(trimmed) {
            for item in block.items {
                let instruction = item.task.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !instruction.isEmpty,
                      tasks.count < maxCommanderTasksPerRound,
                      let worker = matchCommanderWorker(item.member, workers: workers),
                      seen.insert(worker.botId).inserted else { continue }
                tasks.append(CommanderTask(botId: worker.botId, name: worker.name, instruction: instruction))
            }
            if !tasks.isEmpty {
                let summary = block.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return .dispatch(summary: summary.isEmpty ? block.lead : summary, tasks: tasks)
            }
            if block.items.isEmpty, !block.lead.isEmpty {
                return .finalAnswer(block.lead)
            }
        }

        var summaryLines: [String] = []
        var directiveOpen = false
        var inCodeFence = false
        for rawLine in trimmed.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(codeFence) {
                inCodeFence.toggle()
                directiveOpen = false
                summaryLines.append(line)
                continue
            }
            if inCodeFence {
                summaryLines.append(rawLine)
                continue
            }
            if line.isEmpty {
                directiveOpen = false
                continue
            }
            if let directive = parseDirectiveLine(line, workers: workers) {
                directiveOpen = false
                if tasks.count < maxCommanderTasksPerRound, seen.insert(directive.worker.botId).inserted {
                    tasks.append(
                        CommanderTask(
                            botId: directive.worker.botId,
                            name: directive.worker.name,
                            instruction: directive.body
                        )
                    )
                    directiveOpen = true
                }
                continue
            }
            if directiveOpen, let last = tasks.last {
                let extended = last.instruction.isEmpty ? line : last.instruction + "\n" + line
                tasks[tasks.count - 1] = CommanderTask(botId: last.botId, name: last.name, instruction: extended)
                continue
            }
            summaryLines.append(line)
        }

        tasks.removeAll { $0.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !tasks.isEmpty {
            return .dispatch(summary: summaryLines.joined(separator: "\n"), tasks: tasks)
        }
        return .finalAnswer(trimmed)
    }

    /// Prompt for one stage of a staged round. Hark gets the user's words and the instruction
    /// as plain text; other members also get the room context.
    public static func buildStagedPrompt(
        room: SyncedRoom,
        member: SyncedRoomMember,
        history: [SyncedRoomMessage],
        question: String?,
        instruction: String
    ) -> String {
        let userWords = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if member.platform == .hark {
            return userWords.isEmpty ? instruction : userWords + "\n\n" + instruction
        }

        let teammates = room.members
            .filter { $0.botId != member.botId }
            .map(\.name)
            .joined(separator: ", ")
        var lines: [String] = ["[Group Chat: \(room.title)]"]
        if !room.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("Goal: \(room.goal)")
        }
        lines.append("You are \(member.name). Other agents in this room: \(teammates.isEmpty ? "none" : teammates).")

        let recent = history
            .filter { $0.notice != true && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(8)
        if !recent.isEmpty {
            lines.append("")
            lines.append("Recent conversation:")
            for message in recent {
                let speaker = message.isUser ? "User" : message.author
                lines.append("[\(speaker)]: \(clipped(message.text, limit: 600))")
            }
        }

        lines.append("")
        if !userWords.isEmpty {
            lines.append("User's message: \(userWords)")
            lines.append("")
        }
        lines.append(instruction)
        return lines.joined(separator: "\n")
    }

    private static let codeFence = String(repeating: "\u{60}", count: 3)

    private static func clipped(_ text: String, limit: Int) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count > limit ? String(clean.prefix(limit)) + "…" : clean
    }

    private static func commanderAliases(of worker: SyncedRoomMember) -> [String] {
        guard let platform = worker.platform else { return [] }
        return [platform.shortLabel.lowercased(), platform.displayName.lowercased()].filter { !$0.isEmpty }
    }

    /// Resolves the name written after "@" in a commander reply to one worker: the member's
    /// own name first, then a platform name or a prefix when exactly one worker fits.
    static func matchCommanderWorker(_ rawName: String, workers: [SyncedRoomMember]) -> SyncedRoomMember? {
        let decoration = CharacterSet(charactersIn: "*_\u{60}@＠").union(.whitespacesAndNewlines)
        let clean = rawName.trimmingCharacters(in: decoration).lowercased()
        guard !clean.isEmpty else { return nil }

        var candidates = [clean]
        let parenPairs: [(open: String, close: String)] = [("（", "）"), ("(", ")")]
        for pair in parenPairs where clean.hasSuffix(pair.close) {
            if let range = clean.range(of: pair.open, options: .backwards) {
                let base = clean[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                if !base.isEmpty { candidates.append(base) }
            }
        }

        for candidate in candidates {
            if let exact = workers.first(where: {
                $0.name.trimmingCharacters(in: .whitespaces).lowercased() == candidate
            }) {
                return exact
            }
        }
        for candidate in candidates {
            let byPlatform = workers.filter { commanderAliases(of: $0).contains(candidate) }
            if byPlatform.count == 1 { return byPlatform[0] }
        }
        if let base = candidates.last, base.count >= 2 {
            let byPrefix = workers.filter { worker in
                worker.name.lowercased().hasPrefix(base)
                    || commanderAliases(of: worker).contains(where: { $0.hasPrefix(base) })
            }
            if byPrefix.count == 1 { return byPrefix[0] }
        }
        return nil
    }

    private static func stripListPrefix(_ line: String) -> Substring {
        var rest = Substring(line).drop(while: { $0 == " " || $0 == "\t" })
        while true {
            let before = rest
            for marker in ["- ", "* ", "• "] where rest.hasPrefix(marker) {
                rest = rest.dropFirst(marker.count).drop(while: { $0 == " " })
            }
            let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
            if !digits.isEmpty, digits.count <= 2 {
                let afterDigits = rest.dropFirst(digits.count)
                if let separator = afterDigits.first,
                   separator == "." || separator == ")" || separator == "、",
                   afterDigits.count > 1 {
                    rest = afterDigits.dropFirst().drop(while: { $0 == " " })
                }
            }
            if rest == before { break }
        }
        return rest
    }

    private static func parseDirectiveLine(
        _ line: String,
        workers: [SyncedRoomMember]
    ) -> (worker: SyncedRoomMember, body: String)? {
        let emphasis: Set<Character> = ["*", "_", "\u{60}"]
        let content = stripListPrefix(line)
            .drop(while: { emphasis.contains($0) })
            .drop(while: { $0 == " " })
        guard content.hasPrefix("@") || content.hasPrefix("＠"),
              let colon = content.firstIndex(where: { $0 == ":" || $0 == "：" }) else { return nil }

        let name = String(content[..<colon])
        let sentenceMarks: Set<Character> = ["。", "！", "？", "，", ","]
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty,
              name.count <= 96,
              !name.contains(where: { sentenceMarks.contains($0) }),
              let worker = matchCommanderWorker(name, workers: workers) else { return nil }

        let body = content[content.index(after: colon)...]
            .drop(while: { emphasis.contains($0) })
        return (worker, String(body).trimmingCharacters(in: .whitespaces))
    }

    private static func extractDispatchBlock(
        _ reply: String
    ) -> (lead: String, summary: String?, items: [(member: String, task: String)])? {
        var blocks: [(start: String.Index, language: String, body: String)] = []
        var cursor = reply.startIndex
        while cursor < reply.endIndex,
              let open = reply.range(of: codeFence, range: cursor..<reply.endIndex),
              let lineEnd = reply[open.upperBound...].firstIndex(of: "\n") {
            let language = reply[open.upperBound..<lineEnd]
                .trimmingCharacters(in: .whitespaces)
                .lowercased()
            let bodyStart = reply.index(after: lineEnd)
            guard let close = reply.range(of: codeFence, range: bodyStart..<reply.endIndex) else { break }
            let body = reply[bodyStart..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            blocks.append((open.lowerBound, language, body))
            cursor = close.upperBound
        }

        for wanted in ["dispatch", "json", ""] {
            for block in blocks.reversed() where block.language == wanted {
                guard let data = block.body.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data),
                      let object = parsed as? [String: Any],
                      let rawItems = object["tasks"] as? [[String: Any]] else { continue }
                let items = rawItems.map { item -> (member: String, task: String) in
                    let member = (item["member"] ?? item["target"] ?? item["name"]) as? String ?? ""
                    let task = (item["task"] ?? item["instruction"] ?? item["prompt"]) as? String ?? ""
                    return (member, task)
                }
                let lead = reply[..<block.start].trimmingCharacters(in: .whitespacesAndNewlines)
                return (lead, object["summary"] as? String, items)
            }
        }
        return nil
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
        var mediaItems = result.reply?.mediaItems ?? []
        if text.isEmpty, mediaItems.isEmpty {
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
                        && (!msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || !msg.mediaItems.isEmpty)
                }) {
                    text = found.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    mediaItems = found.mediaItems
                    if !text.isEmpty {
                        await onPartial(text)
                    }
                    break
                }
            }
        }
        let media = mediaItems.isEmpty
            ? []
            : await client.resolveMediaItems(credentials: credentials, items: mediaItems)
        guard !text.isEmpty || !media.isEmpty else {
            if let err = result.errorMessage, !err.isEmpty {
                throw NSError(domain: "LocalRoom", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(name): \(err)"])
            }
            throw LocalRoomError.emptyReply(name)
        }
        return LocalRoomMemberReply(text: text, media: media, updatedSessionId: conversationId)
    }
}
