import XCTest

final class DrawerSheetUITests: XCTestCase {
    override func setUp() { continueAfterFailure = true }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
        let data = app.screenshot().pngRepresentation
        let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] ?? "/tmp/botloft-shots"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    private func openDrawer(_ app: XCUIApplication) {
        let open = app.buttons["Open List"].firstMatch
        if open.waitForExistence(timeout: 8) { open.tap() } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        }
        sleep(2)
    }

    func testSettingsAndApprovalsFromDrawer() {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["BOTLOFT_TEST_FIXTURE_B64"] = "eyJ2ZXJzaW9uIjogMSwgInVwZGF0ZWRBdE1zIjogMTAwLCAiaG9zdE5hbWUiOiAiTWFjIiwgInNlbGVjdGVkQm90SWQiOiAiYm90X2EiLCAiZ3JvdXBzIjogW3siaWQiOiAiZ3JvdXAiLCAibmFtZSI6ICJXb3Jrc3BhY2UiLCAiY29sbGFwc2VkIjogZmFsc2V9XSwgImJvdHMiOiBbeyJpZCI6ICJib3RfYSIsICJwbGF0Zm9ybUlkIjogImdyb2siLCAibmFtZSI6ICJHcm9rIiwgImdyb3VwSWQiOiAiZ3JvdXAiLCAiYWN0aXZlQWNjb3VudElkIjogImFjY19hIiwgImxhc3RBY3Rpdml0eUF0IjogOTB9LCB7ImlkIjogImJvdF9iIiwgInBsYXRmb3JtSWQiOiAiaGFyayIsICJuYW1lIjogIkhhcmsiLCAiZ3JvdXBJZCI6ICJncm91cCIsICJhY3RpdmVBY2NvdW50SWQiOiAiYWNjX2IiLCAibGFzdEFjdGl2aXR5QXQiOiA4MH1dLCAiYWNjb3VudHMiOiB7ImFjY19hIjogeyJpZCI6ICJhY2NfYSIsICJwbGF0Zm9ybUlkIjogImdyb2siLCAiZGlzcGxheU5hbWUiOiAiR3JvayIsICJoYW5kbGUiOiAiZyIsICJzdGF0dXMiOiAib25saW5lIn0sICJhY2NfYiI6IHsiaWQiOiAiYWNjX2IiLCAicGxhdGZvcm1JZCI6ICJoYXJrIiwgImRpc3BsYXlOYW1lIjogIkhhcmsiLCAiaGFuZGxlIjogIm0iLCAic3RhdHVzIjogIm9ubGluZSJ9fSwgIm1lc3NhZ2VzIjoge30sICJhcHByb3ZhbHMiOiB7fX0="
        try? FileManager.default.createDirectory(atPath: "/tmp/botloft-shots", withIntermediateDirectories: true)
        app.launch()
        sleep(3)
        shot(app, "01-launch")
        openDrawer(app)
        shot(app, "02-drawer")
        print("HIERARCHY-DRAWER-BEGIN\n\(app.debugDescription)\nHIERARCHY-DRAWER-END")

        for (i, label) in ["Settings", "Approvals", "Settings", "Approvals", "Add Agent"].enumerated() {
            let b = app.buttons[label].firstMatch
            print("BUTTON \(label) exists=\(b.exists) hittable=\(b.exists && b.isHittable) frame=\(b.exists ? b.frame : .zero)")
            if b.exists { b.tap() }
            sleep(2)
            shot(app, "1\(i)-after-tap-\(label)")
            let opened = label == "Settings" ? app.staticTexts["SELF-HOSTED"].exists : (label == "Approvals" ? app.staticTexts["No Pending Approvals"].exists : app.otherElements.count > 0 && app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "Standalone")).count > 0)
            print("RESULT \(label) attempt \(i) opened=\(opened)")
            if opened {
                app.swipeDown(velocity: .fast)
                sleep(2)
                if !app.buttons[label].firstMatch.exists || !app.buttons[label].firstMatch.isHittable { openDrawer(app) }
            } else {
                print("HIERARCHY-FAIL-BEGIN\n\(app.debugDescription)\nHIERARCHY-FAIL-END")
            }
        }
    }
}
