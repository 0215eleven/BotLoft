import Foundation
import UserNotifications

/// Asks for permission to show notifications (used when a Hark reply finishes).
/// The system calls are closures so tests can replace them.
struct NotificationPermissionRequester: Sendable {
    var currentStatus: @Sendable () async -> UNAuthorizationStatus
    var requestAuthorization: @Sendable () async -> Bool

    static let live = NotificationPermissionRequester(
        currentStatus: {
            await withCheckedContinuation { continuation in
                UNUserNotificationCenter.current().getNotificationSettings { settings in
                    continuation.resume(returning: settings.authorizationStatus)
                }
            }
        },
        requestAuthorization: {
            (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    )

    /// Shows the system prompt only when the user has not answered it yet.
    /// Returns true when the prompt was requested.
    @discardableResult
    func requestIfUndetermined() async -> Bool {
        guard await currentStatus() == .notDetermined else { return false }
        _ = await requestAuthorization()
        return true
    }
}
