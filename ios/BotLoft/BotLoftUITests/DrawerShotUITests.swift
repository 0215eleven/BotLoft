import XCTest

final class DrawerShotUITests: XCTestCase {
    private let fixtureJSON = #"""
{"version": 1, "updatedAtMs": 100, "hostName": "Mac", "selectedBotId": "bot_w", "groups": [{"id": "group", "name": "Workspace", "collapsed": false}], "bots": [{"id": "bot_a", "platformId": "grok", "name": "Grok", "groupId": "group", "activeAccountId": "acc_a", "lastActivityAt": 90}, {"id": "bot_b", "platformId": "hark", "name": "Hark", "groupId": "group", "activeAccountId": "acc_b", "lastActivityAt": 80}, {"id": "bot_w", "platformId": "hark", "name": "Hark Web", "groupId": "group", "activeAccountId": "acc_w", "lastActivityAt": 95, "standaloneUrl": "https://app.hark.com"}, {"id": "bot_c0", "platformId": "hark", "name": "Cover NoEnv", "groupId": "group", "activeAccountId": "acc_w", "lastActivityAt": 96, "standaloneUrl": "data:text/html;charset=utf-8,%3C%21doctype%20html%3E%3Cmeta%20name%3Dviewport%20content%3D%22width%3Ddevice-width%2Cinitial-scale%3D1%2Cviewport-fit%3Dcover%22%3E%3Cstyle%3Ebody%7Bmargin%3A0%3Bbackground%3A%231c1c1e%3Bcolor%3A%23fff%3Bfont%3A17px%20-apple-system%7Dheader%7Bheight%3A64px%3Bdisplay%3Aflex%3Balign-items%3Acenter%3Bgap%3A12px%3Bpadding%3A0%2016px%3Bbackground%3A%23c46a00%7D%3C/style%3E%3Cheader%3E%3Cspan%20style%3D%22font-size%3A28px%22%3E%26%239776%3B%3C/span%3E%3Cb%3ECOVER%2C%20NO%20ENV%20HEADER%3C/b%3E%3C/header%3E%3Cp%20style%3D%22padding%3A16px%22%3EPage%20declares%20viewport-fit%3Dcover%20but%20never%20uses%20env%28%29.%20Header%20must%20sit%20below%20the%20status%20bar.%3C/p%3E"}, {"id": "bot_c1", "platformId": "hark", "name": "Cover Env", "groupId": "group", "activeAccountId": "acc_w", "lastActivityAt": 97, "standaloneUrl": "data:text/html;charset=utf-8,%3C%21doctype%20html%3E%3Cmeta%20name%3Dviewport%20content%3D%22width%3Ddevice-width%2Cinitial-scale%3D1%2Cviewport-fit%3Dcover%22%3E%3Cstyle%3Ebody%7Bmargin%3A0%3Bbackground%3A%230b3d2e%3Bcolor%3A%23fff%3Bfont%3A17px%20-apple-system%7Dheader%7Bpadding-top%3Aenv%28safe-area-inset-top%29%3Bbackground%3A%23127a55%7Dheader%20div%7Bheight%3A56px%3Bdisplay%3Aflex%3Balign-items%3Acenter%3Bpadding%3A0%2016px%7D%3C/style%3E%3Cheader%3E%3Cdiv%3E%3Cb%3ECOVER%20%2B%20ENV%20HEADER%3C/b%3E%3C/div%3E%3C/header%3E%3Cp%20style%3D%22padding%3A16px%22%3EUses%20env%28safe-area-inset-top%29%3A%20green%20fills%20behind%20the%20clock%2C%20text%20below%20it.%3C/p%3E"}], "accounts": {"acc_a": {"id": "acc_a", "platformId": "grok", "displayName": "Grok", "handle": "g", "status": "online"}, "acc_b": {"id": "acc_b", "platformId": "hark", "displayName": "Hark", "handle": "m", "status": "online"}}, "messages": {}, "approvals": {}}
"""#

    private func shot(_ app: XCUIApplication, _ name: String) {
        let s = app.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] ?? "/tmp/botloft-shots"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? s.pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    private func launch(selected: String, progress: String? = nil) -> XCUIApplication {
        var obj = try! JSONSerialization.jsonObject(with: Data(fixtureJSON.utf8)) as! [String: Any]
        obj["selectedBotId"] = selected
        let data = try! JSONSerialization.data(withJSONObject: obj)
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["BOTLOFT_TEST_FIXTURE_B64"] = data.base64EncodedString()
        if let progress { app.launchEnvironment["BOTLOFT_TEST_DRAWER_PROGRESS"] = progress }
        app.launch()
        sleep(3)
        return app
    }

    private func openRow(_ app: XCUIApplication, _ title: String) {
        let open = app.buttons["Open List"].firstMatch
        if open.waitForExistence(timeout: 8) { open.tap() }
        sleep(2)
        let row = app.staticTexts[title].firstMatch
        if row.waitForExistence(timeout: 5) { row.tap() }
    }

    func testSafeAreaShots() {
        let app = launch(selected: "bot_a")
        sleep(2)
        shot(app, "1-native-chat")
        let open = app.buttons["Open List"].firstMatch
        if open.waitForExistence(timeout: 8) { open.tap() }
        sleep(2)
        shot(app, "2-drawer-open")
        let row = app.staticTexts["Cover NoEnv"].firstMatch
        if row.waitForExistence(timeout: 5) { row.tap() }
        sleep(6)
        shot(app, "3-web-cover-noenv")
        openRow(app, "Cover Env")
        sleep(6)
        shot(app, "4-web-cover-env")
        openRow(app, "Hark Web")
        sleep(10)
        shot(app, "5-web-hark")
    }
}
