import Foundation
import XCTest
@testable import BotLoft

final class LocalRoomOrchestratorTests: XCTestCase {

    private let sampleMembers: [SyncedRoomMember] = [
        SyncedRoomMember(botId: "bot_ios_gemini_web_direct", name: "Gemini Web", platformId: "gemini-web"),
        SyncedRoomMember(botId: "bot_ios_dot_direct", name: "ChatGPT Dot", platformId: "dot"),
        SyncedRoomMember(botId: "bot_ios_muse_direct", name: "Meta Muse", platformId: "meta-muse"),
        SyncedRoomMember(botId: "bot_ios_hark_direct", name: "Hark", platformId: "hark")
    ]

    // MARK: - @Mention Parsing

    func testMentionParsingHandlesSpacesFullwidthAndShortLabels() {
        let text = "先请 @Gemini Web 给出方案，再让 ＠Dot 评审一下，最后 @Muse 总结"
        let matched = LocalRoomOrchestrator.parseMentionedMemberIds(in: text, members: sampleMembers)
        XCTAssertEqual(matched, [
            "bot_ios_gemini_web_direct",
            "bot_ios_dot_direct",
            "bot_ios_muse_direct"
        ])
    }

    func testMentionParsingDeduplicatesAndIgnoresEmails() {
        let text = "Send to test@dot.com and ask @Hark and @hark again!"
        let matched = LocalRoomOrchestrator.parseMentionedMemberIds(in: text, members: sampleMembers)
        XCTAssertEqual(matched, ["bot_ios_hark_direct"])
    }

    // MARK: - Speaker Routing & Auto Relay Turn Limit

    func testInitialSpeakerPlanForAutoAndManualModes() {
        // Explicit mentions in manual mode -> parallel fan-out of mentioned members only
        let manualMention = LocalRoomOrchestrator.initialSpeakerPlan(
            text: "@Gemini @Dot compare Swift and Rust",
            mode: "manual",
            members: sampleMembers
        )
        XCTAssertEqual(manualMention.targets.map(\.botId), ["bot_ios_gemini_web_direct", "bot_ios_dot_direct"])
        XCTAssertTrue(manualMention.runConcurrently)

        // No mentions in manual mode -> parallel fan-out of all members
        let manualAll = LocalRoomOrchestrator.initialSpeakerPlan(
            text: "Everyone brainstorm 3 ideas",
            mode: "manual",
            members: sampleMembers
        )
        XCTAssertEqual(manualAll.targets.count, 4)
        XCTAssertTrue(manualAll.runConcurrently)

        // No mentions in auto mode -> sequential collaboration relay
        let autoAll = LocalRoomOrchestrator.initialSpeakerPlan(
            text: "Design a mobile release checklist",
            mode: "auto",
            members: sampleMembers
        )
        XCTAssertEqual(autoAll.targets.count, 4)
        XCTAssertFalse(autoAll.runConcurrently)
    }

    func testAutoRelayExcludesSelfAndRespectsTurnLimit() {
        // Speaker mentions self + two teammates, but only 1 turn remains
        let relay = LocalRoomOrchestrator.nextRelayTargets(
            replyText: "I (@Gemini Web) think @Dot should check this, and @Hark too.",
            speakerBotId: "bot_ios_gemini_web_direct",
            members: sampleMembers,
            completedTurns: 5,
            turnLimit: 6
        )
        XCTAssertEqual(relay.map(\.botId), ["bot_ios_dot_direct"])

        // At limit -> no more relay turns
        let exhausted = LocalRoomOrchestrator.nextRelayTargets(
            replyText: "@Dot please continue",
            speakerBotId: "bot_ios_gemini_web_direct",
            members: sampleMembers,
            completedTurns: 6,
            turnLimit: 6
        )
        XCTAssertTrue(exhausted.isEmpty)
    }

    // MARK: - Context Prompt & Local Room Model

    func testBuildMemberPromptIncludesGoalRosterAndRecentHistory() {
        let room = SyncedRoom(
            id: LocalRoomOrchestrator.makeLocalRoomId(),
            title: "Launch War Room",
            mode: "auto",
            goal: "Ship iOS standalone release",
            turnLimit: 6,
            members: sampleMembers,
            messages: [
                SyncedRoomMessage(id: "u1", author: "User", text: "What are the top risks?", createdAt: 1000),
                SyncedRoomMessage(id: "b1", author: "Gemini Web", authorBotId: "bot_ios_gemini_web_direct", text: "Keychain migration and OAuth UA.", createdAt: 2000)
            ],
            updatedAtMs: 2000
        )

        XCTAssertTrue(room.isLocalRoom)

        let prompt = LocalRoomOrchestrator.buildMemberPrompt(
            room: room,
            member: sampleMembers[1],
            history: room.messages,
            triggerText: "What are the top risks?",
            isFollowUpRelay: false
        )
        XCTAssertTrue(prompt.contains("[Group Chat: Launch War Room]"))
        XCTAssertTrue(prompt.contains("Goal: Ship iOS standalone release"))
        XCTAssertTrue(prompt.contains("You are ChatGPT Dot"))
        XCTAssertTrue(prompt.contains("[Gemini Web]: Keychain migration and OAuth UA."))
        XCTAssertTrue(prompt.contains("What are the top risks?"))
    }

    func testMentionsEveryoneAndDefaultRoomTitle() {
        XCTAssertTrue(LocalRoomOrchestrator.mentionsEveryone(in: "@all what do you think?"))
        XCTAssertTrue(LocalRoomOrchestrator.mentionsEveryone(in: "Thoughts, ＠Everyone?"))
        XCTAssertTrue(LocalRoomOrchestrator.mentionsEveryone(in: "@所有人你们怎么看"))
        XCTAssertFalse(LocalRoomOrchestrator.mentionsEveryone(in: "@allison please review"))
        XCTAssertFalse(LocalRoomOrchestrator.mentionsEveryone(in: "mail me at team@all.example"))

        let members = [
            SyncedRoomMember(botId: "a", name: "ChatGPT Dot", platformId: PlatformId.dot.rawValue),
            SyncedRoomMember(botId: "b", name: "Gemini Web", platformId: PlatformId.geminiWeb.rawValue),
            SyncedRoomMember(botId: "c", name: "Meta Muse", platformId: PlatformId.metaMuse.rawValue),
            SyncedRoomMember(botId: "d", name: "Hark", platformId: PlatformId.hark.rawValue)
        ]
        XCTAssertEqual(LocalRoomOrchestrator.defaultRoomTitle(members: members), "Dot · Gemini +2")
        XCTAssertEqual(LocalRoomOrchestrator.defaultRoomTitle(members: Array(members.prefix(2))), "Dot · Gemini")

        let plan = LocalRoomOrchestrator.initialSpeakerPlan(text: "@all and @Hark go", mode: "manual", members: members)
        XCTAssertEqual(plan.targets.map(\.botId), ["a", "b", "c", "d"])
        XCTAssertTrue(plan.runConcurrently)
    }

    func testHarkPromptCarriesOnlyUserWordsAndPlainQuotes() {
        let hark = SyncedRoomMember(botId: "bot_ios_hark_direct", name: "Hark", platformId: PlatformId.hark.rawValue)
        let gemini = SyncedRoomMember(
            botId: "bot_ios_gemini_web_direct",
            name: "Gemini Web",
            platformId: PlatformId.geminiWeb.rawValue
        )
        let userMessage = SyncedRoomMessage(id: "u1", author: "User", text: "What are the top risks?", createdAt: 1000)
        let geminiReply = SyncedRoomMessage(
            id: "b1",
            author: "Gemini Web",
            authorBotId: gemini.botId,
            text: "Keychain migration.",
            createdAt: 2000
        )
        let room = SyncedRoom(
            id: LocalRoomOrchestrator.makeLocalRoomId(),
            title: "Launch War Room",
            mode: "auto",
            goal: "Ship iOS standalone release",
            turnLimit: 6,
            members: [hark, gemini],
            messages: [userMessage, geminiReply],
            updatedAtMs: 2000
        )

        let firstSpeaker = LocalRoomOrchestrator.buildMemberPrompt(
            room: room,
            member: hark,
            history: [userMessage],
            triggerText: "What are the top risks?",
            isFollowUpRelay: false
        )
        XCTAssertEqual(firstSpeaker, "What are the top risks?")

        let afterGemini = LocalRoomOrchestrator.buildMemberPrompt(
            room: room,
            member: hark,
            history: room.messages,
            triggerText: "What are the top risks?",
            isFollowUpRelay: false
        )
        XCTAssertTrue(afterGemini.contains("Gemini Web"))
        XCTAssertTrue(afterGemini.contains("Keychain migration."))
        XCTAssertTrue(afterGemini.hasSuffix("What are the top risks?"))
        for wrapper in ["You are", "Other agents", "[Group Chat", "Goal:", "Respond to"] {
            XCTAssertFalse(afterGemini.contains(wrapper), "Hark prompt must not contain \(wrapper)")
        }
    }

    // MARK: - Staged Modes (Peer Review, Commander)

    func testRoomReplyModeKeepsStoredValuesAndFallsBackToRelay() {
        XCTAssertEqual(RoomReplyMode.allCases.map(\.rawValue), ["manual", "review", "auto", "commander"])
        XCTAssertEqual(RoomReplyMode(roomMode: "manual"), .manual)
        XCTAssertEqual(RoomReplyMode(roomMode: "commander"), .commander)
        XCTAssertEqual(RoomReplyMode(roomMode: "something-new"), .auto)
    }

    func testReviewStagesAndInstructions() {
        XCTAssertEqual(LocalRoomOrchestrator.reviewStage(index: 0, count: 3), .draft)
        XCTAssertEqual(LocalRoomOrchestrator.reviewStage(index: 1, count: 3), .review)
        XCTAssertEqual(LocalRoomOrchestrator.reviewStage(index: 2, count: 3), .final)
        XCTAssertEqual(LocalRoomOrchestrator.reviewStage(index: 1, count: 2), .final)

        // Nothing completed yet (for example the first member failed): the next one drafts.
        XCTAssertEqual(
            LocalRoomOrchestrator.buildReviewInstruction(stage: .final, completed: [], isHark: false),
            "请针对当前问题给出清晰完整的初始方案与关键依据。"
        )

        let draft = [LocalRoomOrchestrator.StageOutput(author: "Gemini Web", text: "初稿A")]
        let review = LocalRoomOrchestrator.buildReviewInstruction(stage: .review, completed: draft, isHark: false)
        XCTAssertTrue(review.hasPrefix("请检查以下初稿"))
        XCTAssertTrue(review.contains("前稿（Gemini Web）"))
        XCTAssertTrue(review.contains("初稿A"))

        let harkFinal = LocalRoomOrchestrator.buildReviewInstruction(stage: .final, completed: draft, isHark: true)
        XCTAssertTrue(harkFinal.hasPrefix("请结合以下待完善方案"))
        XCTAssertTrue(harkFinal.contains("草稿要点1"))
        XCTAssertFalse(harkFinal.contains("Gemini Web"))
    }

    func testStagedPromptGivesHarkOnlyPlainWords() {
        let room = SyncedRoom(
            id: LocalRoomOrchestrator.makeLocalRoomId(),
            title: "Launch War Room",
            mode: "review",
            goal: "Ship iOS standalone release",
            members: sampleMembers,
            messages: [],
            updatedAtMs: 1
        )
        let harkPrompt = LocalRoomOrchestrator.buildStagedPrompt(
            room: room,
            member: sampleMembers[3],
            history: [],
            question: "  发布前要检查什么？ ",
            instruction: "请给出初始方案。"
        )
        XCTAssertEqual(harkPrompt, "发布前要检查什么？\n\n请给出初始方案。")

        let dotPrompt = LocalRoomOrchestrator.buildStagedPrompt(
            room: room,
            member: sampleMembers[1],
            history: [],
            question: "发布前要检查什么？",
            instruction: "请给出初始方案。"
        )
        XCTAssertTrue(dotPrompt.contains("You are ChatGPT Dot"))
        XCTAssertTrue(dotPrompt.contains("User's message: 发布前要检查什么？"))
        XCTAssertTrue(dotPrompt.hasSuffix("请给出初始方案。"))
    }

    func testCommanderSetupAndInstructions() {
        XCTAssertEqual(LocalRoomOrchestrator.commanderRounds(turnLimit: 0), 1)
        XCTAssertEqual(LocalRoomOrchestrator.commanderRounds(turnLimit: 2), 2)
        XCTAssertEqual(LocalRoomOrchestrator.commanderRounds(turnLimit: 8), 3)

        let lead = SyncedRoomMember(botId: "bot_ios_dot_direct", name: "ChatGPT Dot", platformId: "dot", role: "coordinator")
        let withLead = [sampleMembers[0], lead, sampleMembers[2]]
        XCTAssertEqual(LocalRoomOrchestrator.resolveCommander(coordinatorId: nil, targets: withLead)?.botId, "bot_ios_dot_direct")
        XCTAssertEqual(
            LocalRoomOrchestrator.resolveCommander(coordinatorId: "bot_ios_muse_direct", targets: sampleMembers)?.botId,
            "bot_ios_muse_direct"
        )
        XCTAssertEqual(
            LocalRoomOrchestrator.resolveCommander(coordinatorId: nil, targets: sampleMembers)?.botId,
            "bot_ios_gemini_web_direct"
        )

        let workers = Array(sampleMembers.prefix(3))
        let harkPlan = LocalRoomOrchestrator.buildCommanderInstruction(
            round: 1,
            maxRounds: 2,
            goal: "做一份 Rust 学习计划",
            workers: workers,
            commander: sampleMembers[3]
        )
        XCTAssertTrue(harkPlan.contains("需求：做一份 Rust 学习计划"))
        XCTAssertTrue(harkPlan.contains("- @Gemini Web"))
        XCTAssertFalse(harkPlan.contains("任务统筹"))
        XCTAssertFalse(harkPlan.contains("You are"))

        let dotPlan = LocalRoomOrchestrator.buildCommanderInstruction(
            round: 1,
            maxRounds: 2,
            goal: "设计后端",
            workers: [sampleMembers[0], sampleMembers[2]],
            commander: sampleMembers[1]
        )
        XCTAssertTrue(dotPlan.contains("第 1/2 轮"))
        XCTAssertTrue(dotPlan.contains("dispatch"))

        let results = [
            LocalRoomOrchestrator.CommanderResult(name: "Gemini Web", text: "接口清单"),
            LocalRoomOrchestrator.CommanderResult(name: "Meta Muse", text: nil, error: "quota")
        ]
        let lastRound = LocalRoomOrchestrator.buildCommanderSynthesisInstruction(
            round: 2,
            maxRounds: 2,
            goal: "设计后端",
            results: results,
            isHark: false
        )
        XCTAssertTrue(lastRound.contains("### @Gemini Web 产出\n接口清单"))
        XCTAssertTrue(lastRound.contains("[执行失败: quota]"))
        XCTAssertTrue(lastRound.contains("已达本轮协作上限"))
    }

    func testCommanderPlanParsesDirectiveLines() {
        let workers = Array(sampleMembers.prefix(3))
        let reply = "我来分工：\r\n1. @Gemini Web: 调研竞品\r\n   补充：列出三家\r\n- **@Dot**：写发布文案\r\n\r\n@Nobody: 忽略"
        let expected = LocalRoomOrchestrator.CommanderPlan.dispatch(
            summary: "我来分工：\n@Nobody: 忽略",
            tasks: [
                LocalRoomOrchestrator.CommanderTask(
                    botId: "bot_ios_gemini_web_direct",
                    name: "Gemini Web",
                    instruction: "调研竞品\n补充：列出三家"
                ),
                LocalRoomOrchestrator.CommanderTask(
                    botId: "bot_ios_dot_direct",
                    name: "ChatGPT Dot",
                    instruction: "写发布文案"
                )
            ]
        )
        XCTAssertEqual(LocalRoomOrchestrator.parseCommanderPlan(reply: reply, workers: workers), expected)

        XCTAssertEqual(
            LocalRoomOrchestrator.parseCommanderPlan(reply: "  你好，有什么可以帮你？ ", workers: workers),
            .finalAnswer("你好，有什么可以帮你？")
        )
    }

    func testCommanderPlanParsesDispatchBlock() {
        let workers = Array(sampleMembers.prefix(3))
        let fence = String(repeating: "\u{60}", count: 3)
        let json = #"{"summary":"两路并行","tasks":[{"member":"@Meta Muse","task":"画配图"},{"target":"Gemini","instruction":"查资料"},{"member":"Meta Muse","task":"重复"}]}"#
        let reply = "分工如下\n" + fence + "dispatch\n" + json + "\n" + fence
        let expected = LocalRoomOrchestrator.CommanderPlan.dispatch(
            summary: "两路并行",
            tasks: [
                LocalRoomOrchestrator.CommanderTask(botId: "bot_ios_muse_direct", name: "Meta Muse", instruction: "画配图"),
                LocalRoomOrchestrator.CommanderTask(botId: "bot_ios_gemini_web_direct", name: "Gemini Web", instruction: "查资料")
            ]
        )
        XCTAssertEqual(LocalRoomOrchestrator.parseCommanderPlan(reply: reply, workers: workers), expected)

        let direct = "这是完整答复\n" + fence + "dispatch\n" + #"{"tasks":[]}"# + "\n" + fence
        XCTAssertEqual(
            LocalRoomOrchestrator.parseCommanderPlan(reply: direct, workers: workers),
            .finalAnswer("这是完整答复")
        )
    }

    func testNoAnswerErrorNamesTheMember() {
        let message = LocalRoomError.noAnswer("Gemini Web").errorDescription ?? ""
        XCTAssertTrue(message.contains("Gemini Web"))
        XCTAssertNotEqual(message, LocalRoomError.emptyReply("Gemini Web").errorDescription)
    }

    func testLocalRoomCodableRoundTrip() throws {
        var room = SyncedRoom(
            id: "room_ios_abc123",
            title: "Mobile Team",
            mode: "manual",
            goal: "Test persistence",
            members: Array(sampleMembers.prefix(2)),
            messages: [
                SyncedRoomMessage(id: "m1", author: "User", text: "Hi", createdAt: 100)
            ],
            updatedAtMs: 100
        )
        room.running = false
        room.members[0].state = "done"

        let data = try JSONEncoder().encode(room)
        let decoded = try JSONDecoder().decode(SyncedRoom.self, from: data)
        XCTAssertEqual(decoded, room)
        XCTAssertTrue(decoded.isLocalRoom)
        XCTAssertEqual(decoded.members[0].state, "done")
    }
}
