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
