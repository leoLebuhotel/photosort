// The daily reminder (optional): a Mac notification, every day at the chosen time,
// to sort a little now and then rather than all at once. Nothing goes over the Internet.
import UserNotifications

enum Reminder {
    private static let identifier = "photosort.reminder"
    private static let identifiers = [identifier, Upgrade.oldReminder]

    /// Schedules the reminder; asks the Mac for permission first. Returns false if it is denied.
    static func schedule(hour: Int) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        let extras = UNMutableNotificationContent()
        extras.title = "Photo Sort"
        extras.body = String(localized: "A few minutes to sort your photos?")
        let trigger = UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: hour, minute: 0), repeats: true)
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: extras, trigger: trigger))
            return true
        } catch {
            return false
        }
    }

    static func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}
