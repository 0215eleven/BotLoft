import Foundation
import XCTest
@testable import BotLoft

final class WebRoomDOMBridgeTests: XCTestCase {

    // MARK: - Site DOM Adapters

    func testAdaptersCoverAllWebFirstPlatformsWithNonEmptySelectors() {
        let platforms: [PlatformId] = [.hark, .metaMuse, .geminiWeb, .dot, .grok, .antigravity, .cue]
        for platform in platforms {
            let adapter = WebRoomDOMAdapter.adapter(for: platform)
            XCTAssertEqual(adapter.platformId, platform)
            XCTAssertFalse(adapter.inputSelectors.isEmpty, "Missing input selectors for \(platform.rawValue)")
            XCTAssertFalse(adapter.sendButtonSelectors.isEmpty, "Missing send selectors for \(platform.rawValue)")
            XCTAssertFalse(adapter.assistantSelectors.isEmpty, "Missing assistant selectors for \(platform.rawValue)")
            XCTAssertFalse(adapter.streamingSelectors.isEmpty, "Missing streaming selectors for \(platform.rawValue)")
            XCTAssertFalse(adapter.stopButtonSelectors.isEmpty, "Missing stop selectors for \(platform.rawValue)")
        }
    }

    func testDOMScriptsEscapePromptSafely() {
        let adapter = WebRoomDOMAdapter.adapter(for: .hark)
        let trickyPrompt = "你好 @Hark!\n请用 \"JSON\" 回答: `a'b\\c`"

        let snap = WebRoomDOMScripts.snapshotScript(adapter: adapter)
        XCTAssertTrue(snap.contains("needsSignIn"))

        let submit = WebRoomDOMScripts.submitScript(adapter: adapter, prompt: trickyPrompt)
        XCTAssertTrue(submit.contains("HTMLTextAreaElement.prototype"))
        XCTAssertTrue(submit.contains("execCommand"))
        XCTAssertTrue(submit.contains("\\n"))

        let poll = WebRoomDOMScripts.pollReplyScript(adapter: adapter, beforeCount: 2, beforeLastText: "prev \"reply\"")
        XCTAssertTrue(poll.contains("count > 2"))
        XCTAssertTrue(poll.contains("hasNewReply"))

        let stop = WebRoomDOMScripts.stopGenerationScript(adapter: adapter)
        XCTAssertTrue(stop.contains("btn.click()"))
    }

    // MARK: - Streaming Reply Stabilizer

    func testStabilizerStreamsUpdatesAndSettlesAfterQuietTicks() {
        var stabilizer = WebRoomReplyStabilizer(requiredStableTicks: 3)
        let prompt = "Summarize Swift 6 concurrency in one sentence."

        // Echoed user prompt should be ignored
        XCTAssertEqual(
            stabilizer.observe(text: prompt, sentPrompt: prompt, isStreaming: false, hasNewReply: true),
            .waiting
        )

        // First partial chunk arrives while streaming
        XCTAssertEqual(
            stabilizer.observe(text: "Swift 6 enforces", sentPrompt: prompt, isStreaming: true, hasNewReply: true),
            .streaming("Swift 6 enforces")
        )

        // Growing text emits streaming update
        XCTAssertEqual(
            stabilizer.observe(text: "Swift 6 enforces data-race safety.", sentPrompt: prompt, isStreaming: true, hasNewReply: true),
            .streaming("Swift 6 enforces data-race safety.")
        )

        // Same text while isStreaming == true must NOT settle yet
        XCTAssertEqual(
            stabilizer.observe(text: "Swift 6 enforces data-race safety.", sentPrompt: prompt, isStreaming: true, hasNewReply: true),
            .waiting
        )
        XCTAssertEqual(stabilizer.stableTicks, 0)

        // Once isStreaming == false, 3 stable ticks trigger settlement
        XCTAssertEqual(
            stabilizer.observe(text: "Swift 6 enforces data-race safety.", sentPrompt: prompt, isStreaming: false, hasNewReply: true),
            .waiting
        )
        XCTAssertEqual(
            stabilizer.observe(text: "Swift 6 enforces data-race safety.", sentPrompt: prompt, isStreaming: false, hasNewReply: true),
            .waiting
        )
        XCTAssertEqual(
            stabilizer.observe(text: "Swift 6 enforces data-race safety.", sentPrompt: prompt, isStreaming: false, hasNewReply: true),
            .settled("Swift 6 enforces data-race safety.")
        )
    }

    func testCleanAssistantTextStripsPromptPrefix() {
        let prompt = "[Group Chat: Team]\nRespond to the user's latest message: Hello"
        let raw = "\(prompt)\n\nHere is my concise answer."
        XCTAssertEqual(
            WebRoomReplyStabilizer.cleanAssistantText(raw, sentPrompt: prompt),
            "Here is my concise answer."
        )
    }
}
