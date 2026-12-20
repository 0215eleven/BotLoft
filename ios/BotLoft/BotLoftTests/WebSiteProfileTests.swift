import Foundation
import XCTest
@testable import BotLoft

final class WebSiteProfileTests: XCTestCase {

    // MARK: - Site Profiles & Hark Priority

    func testPickerOrderPrioritizesHarkFirst() {
        XCTAssertEqual(PlatformId.pickerOrder.first, .hark)
        XCTAssertTrue(PlatformId.pickerOrder.contains(.metaMuse))
        XCTAssertTrue(PlatformId.pickerOrder.contains(.geminiWeb))
        XCTAssertTrue(PlatformId.pickerOrder.contains(.dot))
        XCTAssertTrue(PlatformId.pickerOrder.contains(.grok))
    }

    func testOnlyPlatformsWithNativeDirectAskForAConnectionMethod() {
        let asksForConnection = PlatformId.pickerOrder.filter(\.supportsNativeMobileDirect)
        let webOnly = PlatformId.pickerOrder.filter { !$0.supportsNativeMobileDirect }
        XCTAssertEqual(asksForConnection, [.hark, .metaMuse, .geminiWeb, .dot])
        XCTAssertEqual(webOnly, [.grok, .antigravity, .cue])
    }

    func testHarkProfileBuildsValidNativeShellScriptWithPolishToggle() {
        let profile = WebSiteProfile.profile(for: .hark)
        XCTAssertEqual(profile.homeURL.host, "app.hark.com")
        XCTAssertEqual(profile.newChatURL.host, "app.hark.com")
        XCTAssertTrue(profile.customCSS.contains("overscroll-behavior: none"))

        let scriptOn = profile.buildNativeShellScript(sitePolishEnabled: true)
        XCTAssertTrue(scriptOn.contains("window.__botloftSetPolish = applyPolish;"))
        XCTAssertTrue(scriptOn.contains("applyPolish(true);"))
        XCTAssertTrue(scriptOn.contains("botloftPage"))

        let scriptOff = profile.buildNativeShellScript(sitePolishEnabled: false)
        XCTAssertTrue(scriptOff.contains("applyPolish(false);"))
    }

    func testVisitedURLPersistenceFiltersOAuthAndChallengePages() throws {
        let hark = WebSiteProfile.profile(for: .hark)
        XCTAssertTrue(hark.shouldPersistVisitedURL(try XCTUnwrap(URL(string: "https://app.hark.com/chat/123"))))
        XCTAssertFalse(hark.shouldPersistVisitedURL(try XCTUnwrap(URL(string: "https://accounts.google.com/o/oauth2/auth"))))
        XCTAssertFalse(hark.shouldPersistVisitedURL(try XCTUnwrap(URL(string: "https://challenges.cloudflare.com/turnstile"))))
        XCTAssertFalse(hark.shouldPersistVisitedURL(try XCTUnwrap(URL(string: "https://app.hark.com/api/auth/callback"))))
        XCTAssertFalse(hark.shouldPersistVisitedURL(try XCTUnwrap(URL(string: "about:blank"))))

        let muse = WebSiteProfile.profile(for: .metaMuse)
        XCTAssertTrue(muse.shouldPersistVisitedURL(try XCTUnwrap(URL(string: "https://muse.ai/c/abc"))))
        XCTAssertFalse(muse.shouldPersistVisitedURL(try XCTUnwrap(URL(string: "https://m.facebook.com/login"))))
    }

    // MARK: - Smart Prewarm & LRU Pool Eviction

    func testPrewarmCandidatesPrioritizeHarkAndExcludeActive() {
        let bots: [SyncedBot] = [
            makeWebBot(id: "bot_ios_grok_1", platform: .grok, pinned: false),
            makeWebBot(id: "bot_ios_gemini_1", platform: .geminiWeb, pinned: true),
            makeWebBot(id: "bot_ios_hark_1", platform: .hark, pinned: false),
            makeWebBot(id: "bot_ios_muse_1", platform: .metaMuse, pinned: false)
        ]

        // Active is Muse -> background prewarm should pick Hark first, then pinned Gemini (capped at 2)
        let picks = WebPoolPlanner.prewarmCandidates(
            bots: bots,
            activeBotId: "bot_ios_muse_1",
            lastOpenedBotId: "bot_ios_muse_1"
        )
        XCTAssertEqual(picks.map(\.id), ["bot_ios_hark_1", "bot_ios_gemini_1"])
    }

    func testLRUEvictionProtectsActiveBotAndEvictsOldest() {
        let order = ["bot_1", "bot_2", "bot_3", "bot_4", "bot_5"]
        // Cap 4, active is bot_5 -> evict oldest (bot_1)
        XCTAssertEqual(
            WebPoolPlanner.lruEvictionIds(accessOrder: order, activeBotId: "bot_5", maxActive: 4),
            ["bot_1"]
        )

        // Cap 4, active is somehow bot_1 -> skip bot_1 and evict bot_2
        XCTAssertEqual(
            WebPoolPlanner.lruEvictionIds(accessOrder: order, activeBotId: "bot_1", maxActive: 4),
            ["bot_2"]
        )

        // Under cap -> no evictions
        XCTAssertTrue(
            WebPoolPlanner.lruEvictionIds(accessOrder: ["bot_1", "bot_2"], activeBotId: "bot_2", maxActive: 4).isEmpty
        )
    }

    // MARK: - Helpers

    private func makeWebBot(id: String, platform: PlatformId, pinned: Bool) -> SyncedBot {
        SyncedBot(
            id: id,
            platformId: platform,
            name: platform.displayName,
            groupId: SyncedGroup.standaloneDefault.id,
            pinned: pinned,
            activeAccountId: "acc_\(id)",
            standaloneUrl: platform.defaultHomeUrl
        )
    }
}
