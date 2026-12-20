import UserNotifications
import XCTest
@testable import BotLoft

final class NotificationPermissionTests: XCTestCase {
    private actor CallCounter {
        private(set) var statusChecks = 0
        private(set) var requests = 0

        func recordStatusCheck() { statusChecks += 1 }
        func recordRequest() { requests += 1 }
    }

    private func makeRequester(status: UNAuthorizationStatus, counter: CallCounter) -> NotificationPermissionRequester {
        NotificationPermissionRequester(
            currentStatus: {
                await counter.recordStatusCheck()
                return status
            },
            requestAuthorization: {
                await counter.recordRequest()
                return true
            }
        )
    }

    func testAsksWhenTheUserHasNotAnsweredYet() async {
        let counter = CallCounter()
        let requester = makeRequester(status: .notDetermined, counter: counter)

        let asked = await requester.requestIfUndetermined()
        let requests = await counter.requests

        XCTAssertTrue(asked)
        XCTAssertEqual(requests, 1)
    }

    func testDoesNotAskAgainOnceTheUserHasAnswered() async {
        let answered: [UNAuthorizationStatus] = [.authorized, .denied, .provisional, .ephemeral]
        for status in answered {
            let counter = CallCounter()
            let requester = makeRequester(status: status, counter: counter)

            let asked = await requester.requestIfUndetermined()
            let requests = await counter.requests

            XCTAssertFalse(asked, "Asked again for status \(status.rawValue)")
            XCTAssertEqual(requests, 0, "Requested again for status \(status.rawValue)")
        }
    }

    @MainActor
    func testStoreAsksAtMostOncePerLaunch() async {
        let counter = CallCounter()
        let store = BotLoftStore()
        store.notificationPermission = makeRequester(status: .notDetermined, counter: counter)

        await store.requestNotificationPermissionAtLaunch()
        await store.requestNotificationPermissionAtLaunch()
        let statusChecks = await counter.statusChecks
        let requests = await counter.requests

        XCTAssertEqual(statusChecks, 1)
        XCTAssertEqual(requests, 1)
    }

    @MainActor
    func testStoreDoesNotAskWhenPermissionWasAlreadyDenied() async {
        let counter = CallCounter()
        let store = BotLoftStore()
        store.notificationPermission = makeRequester(status: .denied, counter: counter)

        await store.requestNotificationPermissionAtLaunch()
        let requests = await counter.requests

        XCTAssertEqual(requests, 0)
    }
}
