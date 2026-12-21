import Foundation
import UserNotifications
import PrayBarCore

// The tests exercise this same reconciliation loop against an in-memory notification center.
@MainActor
protocol PrayerNotificationCenter {
    func pending() async -> [UNNotificationRequest]
    func delivered() async -> [UNNotificationRequest]
    func authorization() async -> UNAuthorizationStatus
    func askPermission() async throws
    func add(_ request: UNNotificationRequest) async throws
    func remove(_ identifiers: [String])
    func removeDeliveredNotifications(withIdentifiers identifiers: [String])
}
extension UNUserNotificationCenter: PrayerNotificationCenter {
    func pending() async -> [UNNotificationRequest] { await pendingNotificationRequests() }
    func delivered() async -> [UNNotificationRequest] { await deliveredNotifications().map(\.request) }
    func authorization() async -> UNAuthorizationStatus { await notificationSettings().authorizationStatus }
    func askPermission() async throws { _ = try await requestAuthorization(options: [.alert, .sound]) }
    func remove(_ identifiers: [String]) { removePendingNotificationRequests(withIdentifiers: identifiers) }
}

@MainActor
final class NotificationController: NSObject, UNUserNotificationCenterDelegate {
    private let center: PrayerNotificationCenter
    private let defaults: UserDefaults
    private let now: () -> Date
    private let retry: UpdateScheduler
    private var foregroundDates: [String: Date] = [:]
    private var legacySlots: [String: String] = [:]
    private var foregroundPlace: PrayerPlace?
    private var keepLegacy = false
    private var options = NotificationPreferences()
    private(set) var work: Task<Void, Never>?
    private var submitting: Task<Void, Never>?
    private var permissionPrompt: Task<Void, Error>?
    private var waitingForPermission = false
    private var quitReply: (() -> Void)?
    private var permissionRequested = false
    private(set) var authorizationStatus: UNAuthorizationStatus?
    private let ledgerKey = "reminderDeadlines.v1"
    // Retain elapsed deadlines across relaunch, even after a banner was dismissed.
    private var deadlines: [String: Date] {
        didSet {
            if deadlines != oldValue { defaults.set(deadlines, forKey: ledgerKey) }
        }
    }
    var statusChanged: (() -> Void)?
    private(set) var status = "Checking notifications…" {
        didSet { if oldValue != status { statusChanged?() } }
    }

    convenience override init() {
        let center = UNUserNotificationCenter.current()
        self.init(center: center, defaults: .standard, now: Date.init)
        center.delegate = self
    }

    init(center: PrayerNotificationCenter, defaults: UserDefaults, retry: UpdateScheduler = UpdateScheduler(), now: @escaping () -> Date) {
        self.retry = retry
        self.center = center
        self.defaults = defaults
        self.now = now
        deadlines = defaults.dictionary(forKey: ledgerKey) as? [String: Date] ?? [:]
        super.init()
    }

    @discardableResult
    func update(snapshot: ScheduleSnapshot?, preferences: NotificationPreferences, place: PrayerPlace?,
                preserveLegacy: Bool = false, requestPermission: Bool) -> Task<Void, Never> {
        let window = PrayerNotifications.plan(snapshot: snapshot, preferences: preferences, now: .distantPast)
        let instant = now()
        let events = window.filter { $0.date > instant }
        // Publish the whole new window at once. A due foreground notification can
        // arrive while macOS is applying the changes to its pending requests.
        foregroundDates = Dictionary(uniqueKeysWithValues: window.map { ($0.identifier, $0.date) })
        legacySlots = Dictionary(uniqueKeysWithValues: window.map { ($0.legacyIdentifier, $0.identifier) })
        foregroundPlace = place
        keepLegacy = preserveLegacy
        options = preferences
        permissionRequested = preferences.isEnabled && (permissionRequested || requestPermission)
        retry.cancel()
        status = preferences.isEnabled ? "Updating reminders…" : "Notifications off."
        waitingForPermission = false
        let previousSubmission = submitting
        work?.cancel()
        work = Task { [weak self] in
            // An add already inside macOS must finish before the following reconciliation.
            await previousSubmission?.value
            guard let self, !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled {
                    self.work = nil
                    self.finishQuitIfRequested()
                }
            }
            do {
                try await self.reconcile(events: events, place: place, options: preferences, preserveLegacy: preserveLegacy)
            } catch {
                guard !Task.isCancelled else { return }
                self.status = "Some reminders could not be scheduled. PrayBar will retry in a minute."
                self.retry.schedule(at: self.now().addingTimeInterval(60)) { [weak self] in
                    self?.update(snapshot: snapshot, preferences: preferences, place: place, preserveLegacy: preserveLegacy, requestPermission: false)
                }
            }
        }
        return work!
    }

    private func reconcile(events: [PrayerNotification], place: PrayerPlace?, options: NotificationPreferences,
                           preserveLegacy: Bool) async throws {
        let pending = await center.pending()
        try Task.checkCancellation()
        let instant = now()
        var ledger = deadlines.filter { $0.value > instant.addingTimeInterval(-4 * 86_400) }
        let wanted = Set(events.map(\.identifier))
        var existing: [String: UNNotificationRequest] = [:]
        var obsolete: [String] = []
        for request in pending {
            let key = slot(of: request)
            let owner = Self.place(of: request)
            let samePlace = place.map { here in owner.map { $0.contains(here) } ?? true } ?? false
            let kindEnabled = key.hasPrefix("PrayBar.prayer.") ? options.atPrayer : options.beforePrayer
            let due = Self.date(of: request)
            let dueHere = due.map { $0 <= instant && foregroundDates[key] == $0 } == true
            if samePlace && kindEnabled && (wanted.contains(key) || dueHere) {
                // A v1 request and a current request can describe the same prayer.
                // Keep the stable identifier if both are pending, including at the deadline.
                if let other = existing[key] {
                    let replace = request.identifier == key
                    obsolete.append(replace ? other.identifier : request.identifier)
                    if replace { existing[key] = request }
                } else { existing[key] = request }
            } else if !(preserveLegacy && owner == nil && kindEnabled) {
                obsolete.append(request.identifier)
                if let deadline = ledger[key], deadline > instant { ledger[key] = nil }
            }
        }
        if !obsolete.isEmpty { center.remove(obsolete) }
        deadlines = ledger
        guard options.isEnabled else { authorizationStatus = nil; status = "Notifications off."; return }

        var authorization = await center.authorization()
        try Task.checkCancellation()
        if authorization == .notDetermined, permissionRequested {
            // macOS owns the open permission dialog. New timetables can withdraw old
            // requests immediately, and share its eventual result when still enabled.
            if permissionPrompt == nil {
                permissionPrompt = Task { [center] in
                    defer { permissionPrompt = nil }
                    try await center.askPermission()
                }
            }
            waitingForPermission = true
            finishQuitIfRequested()
            defer { if !Task.isCancelled { waitingForPermission = false } }
            try await permissionPrompt?.value
            try Task.checkCancellation()
            authorization = await center.authorization()
            try Task.checkCancellation()
        }
        permissionRequested = false
        authorizationStatus = authorization
        guard authorization == .authorized || authorization == .provisional else {
            status = authorization == .notDetermined ? "Choose Save in Settings to allow notifications." : "Allow PrayBar in System Settings → Notifications."
            return
        }
        guard let place, let zone = TimeZone(identifier: place.zone) else {
            status = preserveLegacy ? "Keeping previously scheduled reminders while checking your location." : "Reminders are waiting for your location. Check the location details above."
            return
        }

        let delivered = await center.delivered()
        try Task.checkCancellation()
        let deliveredIDs = Set(delivered.map { $0.content.userInfo["slot"] as? String ?? $0.identifier })
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = zone
        clock.dateFormat = "HH:mm"
        var failed: Error?
        for event in events {
            try Task.checkCancellation()
            let currentTime = now()
            // A foreground delivery can change the ledger during any of the awaits above.
            guard event.date > currentTime, !(deadlines[event.identifier].map { $0 <= currentTime } ?? false),
                  !deliveredIDs.contains(event.identifier), !deliveredIDs.contains(event.legacyIdentifier) else { continue }
            let old = existing[event.identifier]
            let request = Self.request(for: event, place: place, formatter: clock, identifier: old?.identifier ?? event.identifier)
            if old.map({ Self.equivalent($0, request) }) != true {
                // Hold only submitted writes. A superseded read or permission
                // prompt cannot mutate the system queue after its cancellation check.
                submitting = work
                defer { submitting = nil }
                do { try await center.add(request) }
                catch { failed = error; continue }
            }
            if deadlines[event.identifier] != event.date { deadlines[event.identifier] = event.date }
        }
        try Task.checkCancellation()
        if let failed { throw failed }
        status = events.isEmpty ? "No upcoming reminders in this timetable. Check the calculation in Settings." : "Notifications enabled."
    }

    private static func request(for event: PrayerNotification, place: PrayerPlace, formatter: DateFormatter, identifier: String) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        let name = event.prayer.name.rawValue
        let unit = event.reminderMinutes == 1 ? "minute" : "minutes"
        content.title = event.kind == .prayer ? "Time for \(name)" : "\(name) in \(event.reminderMinutes) \(unit)"
        content.body = "\(name) begins at \(formatter.string(from: event.prayer.time)) (\(place.zone))."
        content.sound = .default
        content.userInfo = ["slot": event.identifier, "lat": place.point.latitude, "lon": place.point.longitude, "zone": place.zone]
        let trigger = UNCalendarNotificationTrigger(dateMatching: event.utcComponents, repeats: false)
        return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    }

    nonisolated private static func date(of request: UNNotificationRequest) -> Date? {
        (request.trigger as? UNCalendarNotificationTrigger)?.dateComponents.date
    }

    private static func equivalent(_ lhs: UNNotificationRequest, _ rhs: UNNotificationRequest) -> Bool {
        lhs.content.userInfo["slot"] as? String == rhs.content.userInfo["slot"] as? String &&
            date(of: lhs) == date(of: rhs) && lhs.content.title == rhs.content.title && lhs.content.body == rhs.content.body
    }

    nonisolated private static func place(of request: UNNotificationRequest) -> PrayerPlace? {
        let data = request.content.userInfo
        guard let lat = data["lat"] as? Double, let lon = data["lon"] as? Double, let zone = data["zone"] as? String else { return nil }
        return PrayerPlace(point: GeoPoint(latitude: lat, longitude: lon), zone: zone)
    }

    func refreshAuthorization(onChange: @escaping () -> Void) {
        guard let authorizationStatus else { return }
        Task { if await center.authorization() != authorizationStatus { onChange() } }
    }

    func finishBeforeQuit(_ reply: @escaping () -> Void) -> Bool {
        guard work != nil, !waitingForPermission else { return false }
        quitReply = reply
        return true
    }

    private func finishQuitIfRequested() {
        let reply = quitReply
        quitReply = nil
        reply?()
    }

    func stop() { work?.cancel(); retry.cancel() }

    private func slot(of request: UNNotificationRequest) -> String {
        request.content.userInfo["slot"] as? String ?? legacySlots[request.identifier] ?? request.identifier
    }

    private struct Delivery: Sendable {
        let identifier: String
        let slot: String?
        let owner: PrayerPlace?
        let date: Date?
        init(_ request: UNNotificationRequest) {
            identifier = request.identifier
            slot = request.content.userInfo["slot"] as? String
            owner = NotificationController.place(of: request)
            date = NotificationController.date(of: request)
        }
    }

    func shouldPresent(_ request: UNNotificationRequest) -> Bool { shouldPresent(Delivery(request)) }

    private func shouldPresent(_ delivery: Delivery) -> Bool {
        let key = delivery.slot ?? legacySlots[delivery.identifier] ?? delivery.identifier
        guard let place = foregroundPlace else {
            let kindEnabled = key.hasPrefix("PrayBar.prayer.") ? options.atPrayer : options.beforePrayer
            return keepLegacy && delivery.owner == nil && kindEnabled
        }
        if let owner = delivery.owner, !owner.contains(place) { return false }
        guard let date = foregroundDates[key] else { return false }
        if delivery.date == date { return true }
        // A failed replacement can leave the old request in macOS. If we suppress
        // it on arrival, its deadline must not block the later reminder on retry.
        // Keep the duplicate protection for alerts the person may have seen.
        if let old = delivery.date, deadlines[key] == old {
            let instant = now()
            if old <= instant && instant < date {
                // macOS can list the suppressed request as delivered even when
                // willPresent returns no presentation options.
                center.removeDeliveredNotifications(withIdentifiers: [delivery.identifier])
                deadlines[key] = nil
            }
        }
        return false
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let delivery = Delivery(notification.request)
        return await shouldPresent(delivery) ? [.banner, .list, .sound] : []
    }
}
