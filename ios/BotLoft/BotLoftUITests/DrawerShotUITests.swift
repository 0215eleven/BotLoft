import XCTest

final class DrawerShotUITests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = app.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] ?? "/tmp/botloft-shots"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    private func launch(progress: String?, openBot: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["BOTLOFT_TEST_FIXTURE_B64"] = "eyJ2ZXJzaW9uIjogMSwgInVwZGF0ZWRBdE1zIjogMTAwLCAiaG9zdE5hbWUiOiAiTWFjIiwgInNlbGVjdGVkQm90SWQiOiAiYm90X3ciLCAiZ3JvdXBzIjogW3siaWQiOiAiZ3JvdXAiLCAibmFtZSI6ICJXb3Jrc3BhY2UiLCAiY29sbGFwc2VkIjogZmFsc2V9XSwgImJvdHMiOiBbeyJpZCI6ICJib3RfYSIsICJwbGF0Zm9ybUlkIjogImdyb2siLCAibmFtZSI6ICJHcm9rIiwgImdyb3VwSWQiOiAiZ3JvdXAiLCAiYWN0aXZlQWNjb3VudElkIjogImFjY19hIiwgImxhc3RBY3Rpdml0eUF0IjogOTB9LCB7ImlkIjogImJvdF9iIiwgInBsYXRmb3JtSWQiOiAiaGFyayIsICJuYW1lIjogIkhhcmsiLCAiZ3JvdXBJZCI6ICJncm91cCIsICJhY3RpdmVBY2NvdW50SWQiOiAiYWNjX2IiLCAibGFzdEFjdGl2aXR5QXQiOiA4MH0sIHsiaWQiOiAiYm90X3ciLCAicGxhdGZvcm1JZCI6ICJoYXJrIiwgIm5hbWUiOiAiSGFyayBXZWIiLCAiZ3JvdXBJZCI6ICJncm91cCIsICJhY3RpdmVBY2NvdW50SWQiOiAiYWNjX3ciLCAibGFzdEFjdGl2aXR5QXQiOiA5NSwgInN0YW5kYWxvbmVVcmwiOiAiaHR0cHM6Ly9hcHAuaGFyay5jb20ifV0sICJhY2NvdW50cyI6IHsiYWNjX2EiOiB7ImlkIjogImFjY19hIiwgInBsYXRmb3JtSWQiOiAiZ3JvayIsICJkaXNwbGF5TmFtZSI6ICJHcm9rIiwgImhhbmRsZSI6ICJnIiwgInN0YXR1cyI6ICJvbmxpbmUifSwgImFjY19iIjogeyJpZCI6ICJhY2NfYiIsICJwbGF0Zm9ybUlkIjogImhhcmsiLCAiZGlzcGxheU5hbWUiOiAiSGFyayIsICJoYW5kbGUiOiAibSIsICJzdGF0dXMiOiAib25saW5lIn19LCAibWVzc2FnZXMiOiB7fSwgImFwcHJvdmFscyI6IHt9fQ=="
        if let progress { app.launchEnvironment["BOTLOFT_TEST_DRAWER_PROGRESS"] = progress }
        if let openBot { app.launchEnvironment["BOTLOFT_TEST_OPEN_BOT"] = openBot }
        app.launch()
        sleep(3)
        return app
    }

    func testWebBotShots() {
        let app = launch(progress: nil, openBot: "bot_w")
        sleep(10)
        shot(app, "web-closed")
        app.terminate()
        let app2 = launch(progress: "0.5", openBot: "bot_w")
        sleep(8)
        shot(app2, "web-half")
        app2.terminate()
    }

    func testHalfOpenDrawerShots() {
        for p in ["0.5"] {
            let app = launch(progress: p)
            shot(app, "half-\(p)")
            app.terminate()
        }
        let app = launch(progress: nil)
        shot(app, "closed")
        let open = app.buttons["Open List"].firstMatch
        if open.waitForExistence(timeout: 8) { open.tap() }
        sleep(2)
        shot(app, "open")
    }
}
