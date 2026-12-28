import PrivateIPCore
import UserNotifications

enum Reminders {
    private static let id = "renewal"

    /// Sets the reminder before the next payment, or removes it. False if the user has notifications off.
    static func update(_ entitlement: Entitlement?) async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard let entitlement, entitlement.renews,
              let date = RenewalReminder.date(paymentOn: entitlement.expires, isTrial: entitlement.isTrial, now: .now) else { return true }
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }

        let day = entitlement.expires.formatted(date: .long, time: .omitted)
        let content = UNMutableNotificationContent()
        content.title = entitlement.isTrial ? "Your free days end soon" : "Your plan renews soon"
        content.body = "Apple will charge you on \(day). You can cancel any time before."
        content.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        return true
    }
}
