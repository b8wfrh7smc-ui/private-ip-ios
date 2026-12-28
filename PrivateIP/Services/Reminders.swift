import PrivateIPCore
import UserNotifications

struct Reminders: Notifier {
    private var center: UNUserNotificationCenter { .current() }

    func renewal(_ entitlement: Entitlement?) async -> Bool {
        center.removePendingNotificationRequests(withIdentifiers: ["renewal"])
        guard let entitlement, entitlement.renews,
              let date = RenewalReminder.date(paymentOn: entitlement.expires, isTrial: entitlement.isTrial, now: .now) else { return true }
        let day = entitlement.expires.formatted(date: .long, time: .omitted)
        return await schedule("renewal", at: date, title: entitlement.isTrial ? "Your free days end soon" : "Your plan renews soon",
                              body: "Apple will charge you on \(day). You can cancel any time before.")
    }

    func pauseEnds(_ date: Date?) async {
        center.removePendingNotificationRequests(withIdentifiers: ["pause"])
        guard let date else { return }
        _ = await schedule("pause", at: date, title: "Your pause is over", body: "You’re not protected. Tap to turn the VPN back on.")
    }

    private func schedule(_ id: String, at date: Date, title: String, body: String) async -> Bool {
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        return true
    }
}
