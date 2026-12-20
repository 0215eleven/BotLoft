import Foundation
import Observation

// MARK: - Roundtable Models

public enum RoundtableEntryKind: String, Codable, Sendable {
    case question
    case answer
    case summary
    case feedback
}

public enum RoundtableEntryState: String, Codable, Sendable {
    case pending
    case streaming
    case done
    case failed
}

/// One post on the shared roundtable board: the user's question, a member's answer,
/// the summarizer's conclusion, or a member's feedback on that conclusion.
public struct RoundtableEntry: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: RoundtableEntryKind
    public let botId: String?
    public var authorName: String
    public let platformId: String?
    public var text: String
    public var state: RoundtableEntryState
    public var error: String?
    public let round: Int
    public let createdAt: Date

    public var platform: PlatformId? { platformId.flatMap(PlatformId.init(rawValue:)) }
    public var isActive: Bool { state == .pending || state == .streaming }

    public init(
        id: String = UUID().uuidString,
        kind: RoundtableEntryKind,
        botId: String?,
        authorName: String,
        platformId: String?,
        text: String = "",
        state: RoundtableEntryState = .pending,
        error: String? = nil,
        round: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.botId = botId
        self.authorName = authorName
        self.platformId = platformId
        self.text = text
        self.state = state
        self.error = error
        self.round = round
        self.createdAt = createdAt
    }
}

/// A roundtable: the user asks once, every member answers on a shared board, the summarizer
/// (Hark by default) concludes, and members give feedback on that conclusion.
public struct Roundtable: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String
    public var memberBotIds: [String]
    public var summarizerBotId: String?
    /// Per-member dedicated session/thread ids, so roundtables never write into single chats.
    public var sessions: [String: String]
    public var entries: [RoundtableEntry]
    /// Increments with every new question.
    public var round: Int
    public let createdAt: Date

    public init(
        id: String = "rt_\(UUID().uuidString.lowercased().prefix(12))",
        title: String = "",
        memberBotIds: [String],
        summarizerBotId: String?,
        sessions: [String: String] = [:],
        entries: [RoundtableEntry] = [],
        round: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.memberBotIds = memberBotIds
        self.summarizerBotId = summarizerBotId
        self.sessions = sessions
        self.entries = entries
        self.round = round
        self.createdAt = createdAt
    }
}

public enum RoundtableError: LocalizedError, Sendable {
    case timeout

    public var errorDescription: String? {
        switch self {
        case .timeout:
            return String(localized: "Roundtable.Error.Timeout", defaultValue: "Timed out waiting for a reply.")
        }
    }
}

// MARK: - Prompt Builder (pure, testable)

public enum RoundtablePrompts {
    public static let quoteLimit = 2000

    static func clip(_ text: String, _ limit: Int = quoteLimit) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count > limit ? String(clean.prefix(limit)) + "…" : clean
    }

    /// First-round prompt: the user's words as-is, plus the previous conclusion when this is a follow-up.
    public static func answerPrompt(question: String, previousSummary: String?) -> String {
        guard let prev = previousSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !prev.isEmpty else {
            return question
        }
        return """
        之前讨论得出的结论：
        \(clip(prev))

        新的问题：
        \(question)
        """
    }

    public static func summaryPrompt(
        question: String,
        answers: [(name: String, text: String)],
        previousSummary: String?,
        feedback: [(name: String, text: String)]
    ) -> String {
        var lines: [String] = []
        if let prev = previousSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !prev.isEmpty, !feedback.isEmpty {
            lines.append("请根据大家对上一版结论的反馈，修订并给出最终结论。先写结论，再列出采纳了哪些意见、仍存在的分歧和风险点。")
            lines.append("")
            lines.append("问题：\(question)")
            lines.append("")
            lines.append("上一版结论：")
            lines.append(clip(prev))
            lines.append("")
            lines.append("各方反馈：")
            for item in feedback {
                lines.append("【\(item.name)】")
                lines.append(clip(item.text))
                lines.append("")
            }
        } else {
            lines.append("下面是几位助手对同一个问题的回答。请综合它们给出一个结论：先写结论，再列出共识点、分歧点和需要注意的风险。")
            lines.append("")
            lines.append("问题：\(question)")
            lines.append("")
            for item in answers {
                lines.append("【\(item.name) 的回答】")
                lines.append(clip(item.text))
                lines.append("")
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func feedbackPrompt(
        question: String,
        summary: String,
        answers: [(name: String, text: String)]
    ) -> String {
        var lines: [String] = []
        lines.append("下面是针对一个问题汇总出的结论。请评估它：有没有错误、遗漏或风险点？如果完全同意，第一行只写「同意」；否则第一行写「有异议」，再简要说明。")
        lines.append("")
        lines.append("问题：\(question)")
        lines.append("")
        lines.append("结论：")
        lines.append(clip(summary))
        if !answers.isEmpty {
            lines.append("")
            lines.append("供参考的各方原始回答：")
            for item in answers {
                lines.append("【\(item.name)】")
                lines.append(clip(item.text, 800))
                lines.append("")
            }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when a feedback reply opens with plain agreement ("同意" / "agree") and no objection.
    public static func isAgreement(_ text: String) -> Bool {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).first?
            .trimmingCharacters(in: .whitespaces)
            .lowercased() ?? ""
        if first.contains("异议") || first.contains("不同意") || first.contains("disagree") { return false }
        return first.hasPrefix("同意") || first.hasPrefix("agree") || first.hasPrefix("**同意")
    }
}

// MARK: - Roundtable Store

/// Applies roundtable disk writes in revision order so a slow older write never replaces newer data.
private actor RoundtableDiskWriter {
    private var lastAppliedRevision: UInt64 = 0

    func write(_ tables: [Roundtable], to url: URL, revision: UInt64) {
        guard revision > lastAppliedRevision else { return }
        lastAppliedRevision = revision
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        if let data = try? JSONEncoder().encode(tables) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func remove(at url: URL, revision: UInt64) {
        guard revision > lastAppliedRevision else { return }
        lastAppliedRevision = revision
        try? FileManager.default.removeItem(at: url)
    }
}

@Observable
@MainActor
public final class RoundtableStore {
    public private(set) var tables: [Roundtable] = []
    public var currentId: String?

    private let diskWriter = RoundtableDiskWriter()
    @ObservationIgnored private var persistRevision: UInt64 = 0
    @ObservationIgnored private var runningTasks: [String: [Task<Void, Never>]] = [:]

    private nonisolated static let maxTables = 20
    private nonisolated static let replyTimeout: Double = 300

    public init() {
        let loaded = Self.loadFromDisk()
        self.tables = loaded
        self.currentId = loaded.first?.id
    }

    public var current: Roundtable? {
        guard let id = currentId else { return nil }
        return tables.first { $0.id == id }
    }

    public var isBusy: Bool {
        current?.entries.contains(where: \.isActive) ?? false
    }

    /// Native direct bots that are signed in and can take part, Hark first.
    public func eligibleMembers(in store: BotLoftStore) -> [SyncedBot] {
        store.visibleBots
            .filter { store.isNativeDirectReady(for: $0) }
            .sorted { lhs, rhs in
                let l = lhs.platformId == .hark ? 1 : 0
                let r = rhs.platformId == .hark ? 1 : 0
                if l != r { return l > r }
                return store.displayName(for: lhs).localizedCaseInsensitiveCompare(store.displayName(for: rhs)) == .orderedAscending
            }
    }

    @discardableResult
    public func startNew(in store: BotLoftStore) -> Roundtable {
        let members = eligibleMembers(in: store)
        let summarizer = members.first { $0.platformId == .hark } ?? members.first
        let table = Roundtable(memberBotIds: members.map(\.id), summarizerBotId: summarizer?.id)
        tables.insert(table, at: 0)
        if tables.count > Self.maxTables { tables.removeLast(tables.count - Self.maxTables) }
        currentId = table.id
        persist()
        return table
    }

    public func select(_ id: String) {
        currentId = id
    }

    public func delete(_ id: String) {
        tables.removeAll { $0.id == id }
        if currentId == id { currentId = tables.first?.id }
        persist()
    }

    public func toggleMember(_ botId: String) {
        mutateCurrent { table in
            if let idx = table.memberBotIds.firstIndex(of: botId) {
                table.memberBotIds.remove(at: idx)
            } else {
                table.memberBotIds.append(botId)
            }
        }
    }

    public func setSummarizer(_ botId: String) {
        mutateCurrent { $0.summarizerBotId = botId }
    }

    // MARK: Ask

    public func ask(_ rawText: String, store: BotLoftStore) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if current == nil { startNew(in: store) }
        guard var table = current else { return }

        let previousSummary = table.entries.last { $0.kind == .summary && $0.state == .done }?.text
        table.round += 1
        if table.title.isEmpty { table.title = String(text.prefix(30)) }
        let round = table.round
        table.entries.append(RoundtableEntry(
            kind: .question, botId: nil,
            authorName: String(localized: "Roundtable.You", defaultValue: "You"),
            platformId: nil, text: text, state: .done, round: round
        ))
        let members = memberBots(of: table, in: store)
        var jobs: [(String, SyncedBot)] = []
        for bot in members {
            let entry = RoundtableEntry(
                kind: .answer, botId: bot.id, authorName: store.displayName(for: bot),
                platformId: bot.platformId.rawValue, round: round
            )
            table.entries.append(entry)
            jobs.append((entry.id, bot))
        }
        replace(table)
        persist()

        let prompt = RoundtablePrompts.answerPrompt(question: text, previousSummary: previousSummary)
        let tableId = table.id
        runningTasks[tableId] = []
        for (entryId, bot) in jobs {
            launch(tableId: tableId) { [weak self] in
                await self?.run(tableId: tableId, entryId: entryId, bot: bot, prompt: prompt, store: store)
            }
        }
    }

    private func launch(tableId: String, _ operation: @escaping @MainActor () async -> Void) {
        let task = Task { await operation() }
        runningTasks[tableId, default: []].append(task)
    }

    /// Stops everything still running in the current roundtable and marks those entries as stopped.
    public func stopCurrent() {
        guard let tableId = currentId else { return }
        for task in runningTasks.removeValue(forKey: tableId) ?? [] {
            task.cancel()
        }
        let stopped = String(localized: "Roundtable.Error.Stopped", defaultValue: "Stopped")
        mutateTable(tableId) { table in
            for index in table.entries.indices where table.entries[index].isActive {
                table.entries[index].state = .failed
                table.entries[index].error = stopped
            }
        }
        persist()
    }

    // MARK: Summarize (+ automatic feedback round)

    public var canSummarize: Bool {
        guard let table = current, !isBusy, table.round > 0, table.summarizerBotId != nil else { return false }
        return table.entries.contains { $0.round == table.round && $0.kind == .answer && $0.state == .done }
    }

    public func summarize(store: BotLoftStore) {
        guard canSummarize, var table = current, let summarizerId = table.summarizerBotId,
              let summarizer = store.snapshot.bots.first(where: { $0.id == summarizerId }) else { return }
        let round = table.round
        let roundEntries = table.entries.filter { $0.round == round }
        let question = roundEntries.first { $0.kind == .question }?.text ?? ""
        let answers = roundEntries
            .filter { $0.kind == .answer && $0.state == .done }
            .map { (name: $0.authorName, text: $0.text) }
        let lastSummaryIndex = roundEntries.lastIndex { $0.kind == .summary && $0.state == .done }
        let previousSummary = lastSummaryIndex.map { roundEntries[$0].text }
        let feedback: [(name: String, text: String)] = {
            guard let idx = lastSummaryIndex else { return [] }
            return roundEntries[(idx + 1)...]
                .filter { $0.kind == .feedback && $0.state == .done }
                .map { (name: $0.authorName, text: $0.text) }
        }()

        let entry = RoundtableEntry(
            kind: .summary, botId: summarizer.id, authorName: store.displayName(for: summarizer),
            platformId: summarizer.platformId.rawValue, round: round
        )
        table.entries.append(entry)
        replace(table)
        persist()

        let prompt = RoundtablePrompts.summaryPrompt(
            question: question, answers: answers, previousSummary: previousSummary, feedback: feedback
        )
        let tableId = table.id
        runningTasks[tableId] = []
        launch(tableId: tableId) { [weak self] in
            guard let self else { return }
            await self.run(tableId: tableId, entryId: entry.id, bot: summarizer, prompt: prompt, store: store)
            guard !Task.isCancelled else { return }
            self.startFeedback(tableId: tableId, summaryEntryId: entry.id, question: question, answers: answers, store: store)
        }
    }

    private func startFeedback(
        tableId: String,
        summaryEntryId: String,
        question: String,
        answers: [(name: String, text: String)],
        store: BotLoftStore
    ) {
        guard var table = tables.first(where: { $0.id == tableId }),
              let summary = table.entries.first(where: { $0.id == summaryEntryId }),
              summary.state == .done else { return }
        let reviewers = memberBots(of: table, in: store).filter { $0.id != table.summarizerBotId }
        guard !reviewers.isEmpty else { return }
        var jobs: [(String, SyncedBot, String)] = []
        for bot in reviewers {
            let name = store.displayName(for: bot)
            let entry = RoundtableEntry(
                kind: .feedback, botId: bot.id, authorName: name,
                platformId: bot.platformId.rawValue, round: summary.round
            )
            table.entries.append(entry)
            let others = answers.filter { $0.name != name }
            let prompt = RoundtablePrompts.feedbackPrompt(question: question, summary: summary.text, answers: others)
            jobs.append((entry.id, bot, prompt))
        }
        replace(table)
        persist()
        for (entryId, bot, prompt) in jobs {
            launch(tableId: tableId) { [weak self] in
                await self?.run(tableId: tableId, entryId: entryId, bot: bot, prompt: prompt, store: store)
            }
        }
    }

    public func retry(entryId: String, store: BotLoftStore) {
        guard let table = current,
              let entry = table.entries.first(where: { $0.id == entryId }),
              entry.state == .failed,
              let botId = entry.botId,
              let bot = store.snapshot.bots.first(where: { $0.id == botId }) else { return }
        let roundEntries = table.entries.filter { $0.round == entry.round }
        let question = roundEntries.first { $0.kind == .question }?.text ?? ""
        let prompt: String
        switch entry.kind {
        case .answer:
            let prev = table.entries.last { $0.kind == .summary && $0.state == .done && $0.round < entry.round }?.text
            prompt = RoundtablePrompts.answerPrompt(question: question, previousSummary: prev)
        case .feedback:
            let summary = roundEntries.last { $0.kind == .summary && $0.state == .done && $0.createdAt < entry.createdAt }?.text ?? ""
            let answers = roundEntries.filter { $0.kind == .answer && $0.state == .done && $0.botId != botId }
                .map { (name: $0.authorName, text: $0.text) }
            prompt = RoundtablePrompts.feedbackPrompt(question: question, summary: summary, answers: answers)
        default:
            return
        }
        updateEntry(tableId: table.id, entryId: entryId) { $0.state = .pending; $0.error = nil; $0.text = "" }
        let tableId = table.id
        launch(tableId: tableId) { [weak self] in
            await self?.run(tableId: tableId, entryId: entryId, bot: bot, prompt: prompt, store: store)
        }
    }

    // MARK: Execution

    private func run(tableId: String, entryId: String, bot: SyncedBot, prompt: String, store: BotLoftStore) async {
        let base = store.makeLocalRoomDirectContext()
        // Dot "Room" mode needs an extra Dot profile, which many accounts can't create
        // ("Additional dots are not enabled"). Roundtables always use a native Dot thread instead.
        let context = LocalRoomDirectContext(
            geminiCredentials: base.geminiCredentials,
            geminiModel: base.geminiModel,
            geminiOAuthCredentials: base.geminiOAuthCredentials,
            geminiOAuthModelId: base.geminiOAuthModelId,
            dotCredentials: base.dotCredentials,
            dotModelId: base.dotModelId.isEmpty ? DotDirectProtocol.defaultNativeModel : base.dotModelId,
            dotProfile: nil,
            excludedDotRoomIds: base.excludedDotRoomIds,
            excludedDotThreadIds: base.excludedDotThreadIds,
            museCredentials: base.museCredentials,
            harkCredentials: base.harkCredentials
        )
        var sessionId = tables.first(where: { $0.id == tableId })?.sessions[bot.id]

        // Hark: give every roundtable its own Hark project so it never writes into the main chat.
        if bot.platformId == .hark, sessionId == nil, let creds = context.harkCredentials {
            let title = tables.first(where: { $0.id == tableId })?.title ?? ""
            let name = String(localized: "Roundtable.Title", defaultValue: "Roundtable") + " · " + String(title.prefix(20))
            if let created = try? await HarkDirectClient.shared.createProject(credentials: creds, title: name) {
                sessionId = created
                mutateTable(tableId) { $0.sessions[bot.id] = created }
            }
        }

        let member = SyncedRoomMember(
            botId: bot.id,
            name: store.displayName(for: bot),
            platformId: bot.platformId.rawValue
        )
        updateEntry(tableId: tableId, entryId: entryId) { $0.state = .streaming }
        let existing = sessionId
        do {
            let isHark = bot.platformId == .hark
            let reply = try await Self.withTimeout(Self.replyTimeout) { () async throws -> LocalRoomMemberReply in
                if isHark, let creds = context.harkCredentials, let cid = existing, !cid.isEmpty {
                    return try await LocalRoomOrchestrator.invokeHarkMember(
                        credentials: creds, conversationId: cid, prompt: prompt, name: member.name
                    ) { [weak self] partial in
                        await self?.applyPartial(tableId: tableId, entryId: entryId, text: partial)
                    }
                }
                return try await LocalRoomOrchestrator.invokeDirectMember(
                    member: member,
                    prompt: prompt,
                    existingSessionId: existing,
                    context: context
                ) { [weak self] partial in
                    await self?.applyPartial(tableId: tableId, entryId: entryId, text: partial)
                }
            }
            // Stopped while waiting: keep the "Stopped" state set by stopCurrent().
            guard !Task.isCancelled else { return }
            updateEntry(tableId: tableId, entryId: entryId) {
                $0.text = reply.text
                $0.state = .done
                $0.error = nil
            }
            if let sid = reply.updatedSessionId, !sid.isEmpty {
                mutateTable(tableId) { $0.sessions[bot.id] = sid }
            }
        } catch {
            guard !Task.isCancelled else { return }
            updateEntry(tableId: tableId, entryId: entryId) {
                $0.state = .failed
                $0.error = error.localizedDescription
            }
        }
        persist()
    }

    private func applyPartial(tableId: String, entryId: String, text: String) {
        updateEntry(tableId: tableId, entryId: entryId) { entry in
            guard entry.state == .streaming || entry.state == .pending else { return }
            entry.text = text
            entry.state = .streaming
        }
    }

    private nonisolated static func withTimeout<T: Sendable>(
        _ seconds: Double,
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw RoundtableError.timeout
            }
            guard let result = try await group.next() else { throw RoundtableError.timeout }
            group.cancelAll()
            return result
        }
    }

    // MARK: Helpers

    private func memberBots(of table: Roundtable, in store: BotLoftStore) -> [SyncedBot] {
        let ready = Set(eligibleMembers(in: store).map(\.id))
        return table.memberBotIds.compactMap { id in
            guard ready.contains(id) else { return nil }
            return store.snapshot.bots.first { $0.id == id }
        }
    }

    private func replace(_ table: Roundtable) {
        if let idx = tables.firstIndex(where: { $0.id == table.id }) {
            tables[idx] = table
        }
    }

    private func mutateCurrent(_ mutate: (inout Roundtable) -> Void) {
        guard let id = currentId else { return }
        mutateTable(id, mutate)
        persist()
    }

    private func mutateTable(_ id: String, _ mutate: (inout Roundtable) -> Void) {
        guard let idx = tables.firstIndex(where: { $0.id == id }) else { return }
        mutate(&tables[idx])
    }

    private func updateEntry(tableId: String, entryId: String, _ mutate: (inout RoundtableEntry) -> Void) {
        mutateTable(tableId) { table in
            guard let idx = table.entries.firstIndex(where: { $0.id == entryId }) else { return }
            mutate(&table.entries[idx])
        }
    }

    // MARK: Persistence

    private nonisolated static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("roundtables.json")
    }

    private nonisolated static func loadFromDisk() -> [Roundtable] {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
              var decoded = try? JSONDecoder().decode([Roundtable].self, from: data) else { return [] }
        // Anything still running when the app quit can no longer finish.
        for t in decoded.indices {
            for e in decoded[t].entries.indices where decoded[t].entries[e].isActive {
                decoded[t].entries[e].state = .failed
                decoded[t].entries[e].error = String(localized: "Roundtable.Error.Interrupted", defaultValue: "Interrupted")
            }
        }
        return decoded
    }

    private func persist() {
        guard let url = Self.fileURL else { return }
        persistRevision &+= 1
        let revision = persistRevision
        let snapshot = tables
        let writer = diskWriter
        Task.detached(priority: .utility) {
            await writer.write(snapshot, to: url, revision: revision)
        }
    }

    /// Drops every roundtable and its on-disk file (used by "Clear All Data").
    public func wipeAll() {
        tables = []
        currentId = nil
        guard let url = Self.fileURL else { return }
        persistRevision &+= 1
        let revision = persistRevision
        let writer = diskWriter
        Task.detached(priority: .utility) {
            await writer.remove(at: url, revision: revision)
        }
    }
}
