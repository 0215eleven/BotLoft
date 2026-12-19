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
        app.launch()
        sleep(3)
        shot(app, "01-launch")
        openDrawer(app)
        shot(app, "02-drawer")
        print("HIERARCHY-DRAWER-BEGIN\n\(app.debugDescription)\nHIERARCHY-DRAWER-END")

        for (i, label) in ["Settings", "Approvals", "Settings", "Approvals"].enumerated() {
            let b = app.buttons[label].firstMatch
            print("BUTTON \(label) exists=\(b.exists) hittable=\(b.exists && b.isHittable) frame=\(b.exists ? b.frame : .zero)")
            if b.exists { b.tap() }
            sleep(2)
            shot(app, "1\(i)-after-tap-\(label)")
            let opened = label == "Settings" ? app.staticTexts["SELF-HOSTED"].exists : app.staticTexts["No Pending Approvals"].exists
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
