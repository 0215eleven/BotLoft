import XCTest

final class DrawerShotUITests: XCTestCase {
    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = app.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] ?? "/tmp/botloft-shots"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    private func launch(progress: String?) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["BOTLOFT_TEST_FIXTURE_B64"] = "eyJ2ZXJzaW9uIjogMSwgInVwZGF0ZWRBdE1zIjogMTAwLCAiaG9zdE5hbWUiOiAiTWFjIiwgInNlbGVjdGVkQm90SWQiOiAiYm90X2EiLCAiZ3JvdXBzIjogW3siaWQiOiAiZ3JvdXAiLCAibmFtZSI6ICJXb3Jrc3BhY2UiLCAiY29sbGFwc2VkIjogZmFsc2V9XSwgImJvdHMiOiBbeyJpZCI6ICJib3RfYSIsICJwbGF0Zm9ybUlkIjogImdyb2siLCAibmFtZSI6ICJHcm9rIiwgImdyb3VwSWQiOiAiZ3JvdXAiLCAiYWN0aXZlQWNjb3VudElkIjogImFjY19hIiwgImxhc3RBY3Rpdml0eUF0IjogOTB9LCB7ImlkIjogImJvdF9iIiwgInBsYXRmb3JtSWQiOiAiaGFyayIsICJuYW1lIjogIkhhcmsiLCAiZ3JvdXBJZCI6ICJncm91cCIsICJhY3RpdmVBY2NvdW50SWQiOiAiYWNjX2IiLCAibGFzdEFjdGl2aXR5QXQiOiA4MH1dLCAiYWNjb3VudHMiOiB7ImFjY19hIjogeyJpZCI6ICJhY2NfYSIsICJwbGF0Zm9ybUlkIjogImdyb2siLCAiZGlzcGxheU5hbWUiOiAiR3JvayIsICJoYW5kbGUiOiAiZyIsICJzdGF0dXMiOiAib25saW5lIn0sICJhY2NfYiI6IHsiaWQiOiAiYWNjX2IiLCAicGxhdGZvcm1JZCI6ICJoYXJrIiwgImRpc3BsYXlOYW1lIjogIkhhcmsiLCAiaGFuZGxlIjogIm0iLCAic3RhdHVzIjogIm9ubGluZSJ9fSwgIm1lc3NhZ2VzIjoge30sICJhcHByb3ZhbHMiOiB7fX0="
        if let progress { app.launchEnvironment["BOTLOFT_TEST_DRAWER_PROGRESS"] = progress }
        app.launch()
        sleep(3)
        return app
    }

    func testHalfOpenDrawerShots() {
        for p in ["0.5", "0.3", "0.8"] {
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
