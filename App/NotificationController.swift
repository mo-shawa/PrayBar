import Foundation
import UserNotifications
import PrayBarCore

@MainActor
protocol PrayerNotificationCenter {
    func pendingNotificationRequests() async -> [UNNotificationRequest]
    func authorization() async -> UNAuthorizationStatus
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
}

extension UNUserNotificationCenter: PrayerNotificationCenter {
    func authorization() async -> UNAuthorizationStatus { await notificationSettings().authorizationStatus }
}

@MainActor
final class NotificationController: NSObject, UNUserNotificationCenterDelegate {
    private let center: PrayerNotificationCenter
    private let now: () -> Date
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    private var authorizationCheck: Task<Void, Never>?
    private var wantsPermission = false
    private(set) var permissionPrompt: Task<Void, Never>? {
        didSet { onPresentationChange?() }
    }
    var onPresentationChange: (() -> Void)?
    private(set) var authorizationStatus: UNAuthorizationStatus? {
        didSet { if oldValue != authorizationStatus { onPresentationChange?() } }
    }
    private var retryScheduling = false
    private var adding = false
    private(set) var work: Task<Void, Never>?
    var onStatusChange: ((String) -> Void)?
    private(set) var status = "Notifications off." {
        didSet { if status != oldValue { onStatusChange?(status); onPresentationChange?() } }
    }

    convenience override init() {
        let center = UNUserNotificationCenter.current()
        self.init(center: center)
        center.delegate = self
    }

    init(center: PrayerNotificationCenter, now: @escaping () -> Date = Date.init) {
        self.center = center
        self.now = now
    }

    func update(snapshot: ScheduleSnapshot?, inputs: ScheduleInputs?, preferences: NotificationPreferences) {
        authorizationCheck?.cancel()
        if !preferences.isEnabled { wantsPermission = false }
        let submitting = adding ? work : nil
        work?.cancel()
        work = Task {
            // Finish any add already sent for the previous place before reading the queue.
            await submitting?.value
            guard !Task.isCancelled else { return }
            await reconcile(snapshot: snapshot, inputs: inputs, preferences: preferences)
            if !Task.isCancelled { work = nil }
        }
    }

    private func reconcile(snapshot: ScheduleSnapshot?, inputs: ScheduleInputs?, preferences: NotificationPreferences) async {
        let access = preferences.isEnabled ? await center.authorization() : nil
        guard !Task.isCancelled else { return }
        authorizationStatus = access
        let authorized = access == .authorized || access == .provisional
        // Match pending alerts even at their deadline. Only add missing future alerts.
        let events = PrayerNotifications.plan(snapshot: authorized ? snapshot : nil, preferences: preferences, now: .distantPast)
        let requests = await center.pendingNotificationRequests()
        guard !Task.isCancelled else { return }
        var obsolete = Set(requests.map(\.identifier))
        var scheduled = false
        var failure: Error?
        if let inputs {
            formatter.timeZone = inputs.timeZone
            for event in events {
                guard !Task.isCancelled else { return }
                let id = event.requestIdentifier(at: inputs)
                if obsolete.remove(id) != nil { scheduled = true; continue }
                guard event.date > now() || !obsolete.isEmpty else { continue }
                let request = makeRequest(event, id: id, zone: inputs.timeZone)
                if event.date > now() {
                    adding = true
                    defer { adding = false }
                    do {
                        try await center.add(request)
                        scheduled = true
                        continue
                    } catch { failure = error }
                }
                // A public-version or slightly shifted location can already have
                // the right alarm. Keep that copy if its replacement missed the deadline
                // or was refused. A healthy pass tags every remaining future request.
                if let fallback = requests.first(where: {
                    obsolete.contains($0.identifier) && $0.trigger == request.trigger &&
                    $0.content.title == request.content.title && $0.content.body == request.content.body
                }) {
                    obsolete.remove(fallback.identifier)
                    scheduled = true
                }
            }
        }
        guard !Task.isCancelled else { return }
        if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: Array(obsolete)) }
        retryScheduling = failure != nil
        if let failure { status = "Could not schedule notifications: \(failure.localizedDescription)" }
        else if !preferences.isEnabled { status = "Notifications off." }
        else if !authorized { status = "Allow PrayBar in System Settings → Notifications." }
        else if snapshot?.today == nil { status = "Notifications need an available timetable." }
        else { status = scheduled ? "Notifications enabled." : "No upcoming prayer notifications." }
    }

    private func makeRequest(_ event: PrayerNotification, id: String, zone: TimeZone) -> UNNotificationRequest {
        let name = event.prayer.name.rawValue
        let unit = event.reminderMinutes == 1 ? "minute" : "minutes"
        let content = UNMutableNotificationContent()
        content.title = event.kind == .prayer ? "Time for \(name)" : "\(name) in \(event.reminderMinutes) \(unit)"
        content.body = "\(name) begins at \(formatter.string(from: event.prayer.time)) (\(zone.identifier))."
        content.sound = .default
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: event.date)
        components.calendar = calendar
        components.timeZone = calendar.timeZone
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }

    // Permission can take as long as the person needs. Other plans, including disabling
    // reminders, can reconcile while the dialog is open. Its answer uses the latest inputs.
    func requestPermission(onChange: @escaping () -> Void) {
        wantsPermission = true
        guard permissionPrompt == nil else { return }
        permissionPrompt = Task {
            defer { if !Task.isCancelled { permissionPrompt = nil } }
            guard await center.authorization() == .notDetermined, wantsPermission, !Task.isCancelled else { return }
            do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
            catch { if wantsPermission, !Task.isCancelled { status = "Could not schedule notifications: \(error.localizedDescription)" } }
            if wantsPermission, !Task.isCancelled { onChange() }
        }
    }

    func refreshAuthorization(onChange: @escaping () -> Void) {
        guard authorizationStatus != nil || retryScheduling else { return }
        authorizationCheck?.cancel()
        authorizationCheck = Task {
            let access = await center.authorization()
            guard !Task.isCancelled, retryScheduling || authorizationStatus != access else { return }
            onChange()
        }
    }

    func finishBeforeQuit(_ reply: @escaping () -> Void) -> Bool {
        guard work != nil else { return false }
        Task {
            // A new reading or zone change can supersede work during ordinary Quit.
            while let work { await work.value }
            reply()
        }
        return true
    }

    func stop() { work?.cancel(); authorizationCheck?.cancel(); permissionPrompt?.cancel() }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                           withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
