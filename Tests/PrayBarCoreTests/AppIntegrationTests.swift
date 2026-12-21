import AppKit
import CoreLocation
import UserNotifications
import BarKitTesting
import XCTest
@testable import PrayBarCore
@testable import PrayBarAppSupport

@MainActor
private final class MemoryCenter: PrayerNotificationCenter {
    var requests: [String: UNNotificationRequest] = [:]
    var shown: [UNNotificationRequest] = []
    var status = UNAuthorizationStatus.authorized
    var prompts = 0
    var removed: [[String]] = []
    var added: [String] = []
    var failAdd: String?
    var onAdd: (() async -> Void)?
    var onPermission: (() async -> Void)?
    var didAdd: (() -> Void)?
    var onRead: (() async -> Void)?
    func pending() async -> [UNNotificationRequest] {
        if let onRead { self.onRead = nil; await onRead() }
        return Array(requests.values)
    }
    func delivered() async -> [UNNotificationRequest] { shown }
    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        shown.removeAll { identifiers.contains($0.identifier) }
    }
    func authorization() async -> UNAuthorizationStatus { status }
    func askPermission() async throws {
        prompts += 1
        if let onPermission { self.onPermission = nil; await onPermission() }
        status = .authorized
    }
    func remove(_ ids: [String]) {
        removed.append(ids)
        for id in ids { requests[id] = nil }
    }
    func add(_ request: UNNotificationRequest) async throws {
        if let onAdd { self.onAdd = nil; await onAdd() }
        if failAdd == request.identifier { throw CocoaError(.fileWriteUnknown) }
        added.append(request.identifier)
        requests[request.identifier] = request
        didAdd?()
    }
    func fire(at time: Date) {
        let due = requests.values.filter { ($0.trigger as? UNCalendarNotificationTrigger)?.dateComponents.date == time }
        for request in due { shown.append(request); requests[request.identifier] = nil }
    }
}

@MainActor
final class AppIntegrationTests: XCTestCase {
    private let start = ISO8601DateFormatter().date(from: "2026-11-30T00:00:00Z")!
    private let options = NotificationPreferences(atPrayer: true, beforePrayer: true)
    private let point = GeoPoint(latitude: 31.95, longitude: 35.93)

    /// In memory: a real suite would leave a plist in ~/Library/Preferences on every run.
    private func defaults() -> UserDefaults { BarMemoryDefaults() }

    private func input(_ point: GeoPoint, zone: String = "Asia/Amman", dhuhr: Int = 0) -> ScheduleInputs {
        var offsets = PrayerOffsets(); offsets.dhuhr = dhuhr
        return ScheduleInputs(point: point, timeZone: TimeZone(identifier: zone)!, method: .muslimWorldLeague, asr: .standard, offsets: offsets)
    }

    func testReconciliationAtBothKindsOfDeadlineLeavesDueRequestsInMacOS() async throws {
        for kind in [PrayerNotification.Kind.prayer, .reminder] {
            let center = MemoryCenter()
            let input = input(point)
            let snapshot = ScheduleCache().snapshot(at: start, inputs: input)
            let event = try XCTUnwrap(PrayerNotifications.plan(snapshot: snapshot, preferences: options, now: start).first { $0.kind == kind })
            var now = event.date.addingTimeInterval(-5)
            let settings = defaults()
            let notifications = NotificationController(center: center, defaults: settings, now: { now })
            await notifications.update(snapshot: snapshot, preferences: options, place: input.place, requestPermission: false).value
            let request = try XCTUnwrap(center.requests[event.identifier])
            let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
            XCTAssertEqual(trigger.dateComponents.date, event.date)
            XCTAssertEqual(trigger.dateComponents.timeZone?.secondsFromGMT(), 0)
            XCTAssertFalse(trigger.repeats)
            await notifications.update(snapshot: snapshot, preferences: options, place: input.place, requestPermission: false).value
            XCTAssertTrue(center.requests[event.identifier] === request)
            XCTAssertTrue(center.removed.isEmpty)
            now = event.date
            await notifications.update(snapshot: snapshot, preferences: options, place: input.place, requestPermission: false).value
            XCTAssertTrue(notifications.shouldPresent(request))
            XCTAssertTrue(center.requests[event.identifier] === request, "A request due at the rollover must reach the system deadline.")
            center.fire(at: now)
            now.addTimeInterval(5)
            await notifications.update(snapshot: snapshot, preferences: options, place: input.place, requestPermission: false).value
            XCTAssertNil(center.requests[event.identifier])
            XCTAssertEqual(center.shown.filter { $0.identifier == event.identifier }.count, 1)
        }
    }

    func testOffsetSavedAfterDismissedReminderDoesNotReplayEvenAfterRelaunch() async throws {
        var now = start
        let settings = defaults(), center = MemoryCenter()
        let original = input(point), shifted = input(point, dhuhr: 5)
        let oldPlan = ScheduleCache().snapshot(at: now, inputs: original)
        let oldEvent = try XCTUnwrap(PrayerNotifications.plan(snapshot: oldPlan, preferences: options, now: now).first { $0.prayer.name == .dhuhr && $0.kind == .reminder })
        let first = NotificationController(center: center, defaults: settings, now: { now })
        await first.update(snapshot: oldPlan, preferences: options, place: original.place, requestPermission: false).value
        center.fire(at: oldEvent.date)
        center.shown.removeAll() // Person cleared Notification Center and restarted PrayBar.
        now = oldEvent.date.addingTimeInterval(60)
        let second = NotificationController(center: center, defaults: settings, now: { now })
        let newPlan = ScheduleCache().snapshot(at: now, inputs: shifted)
        await second.update(snapshot: newPlan, preferences: options, place: shifted.place, requestPermission: false).value
        XCTAssertNil(center.requests[oldEvent.identifier])
        let newStart = try XCTUnwrap(PrayerNotifications.plan(snapshot: newPlan, preferences: options, now: now).first { $0.prayer.name == .dhuhr && $0.kind == .prayer })
        XCTAssertEqual((center.requests[newStart.identifier]?.trigger as? UNCalendarNotificationTrigger)?.dateComponents.date, newStart.date)
    }

    func testChangingLeadTimeWhileOldReminderFiresSchedulesTheNewTime() async throws {
        let config = input(point), center = MemoryCenter()
        let plan = ScheduleCache().snapshot(at: start, inputs: config)
        let first = try XCTUnwrap(PrayerNotifications.plan(snapshot: plan, preferences: options, now: start)
            .first { $0.kind == .reminder })
        var now = first.date.addingTimeInterval(-1)
        let controller = NotificationController(center: center, defaults: defaults(), now: { now })
        await controller.update(snapshot: plan, preferences: options, place: config.place, requestPermission: false).value
        let old = try XCTUnwrap(center.requests[first.identifier])
        center.onRead = {
            now = first.date
            center.fire(at: now)
            XCTAssertFalse(controller.shouldPresent(old))
        }
        let revised = NotificationPreferences(atPrayer: true, beforePrayer: true, reminderMinutes: 5)
        await controller.update(snapshot: plan, preferences: revised, place: config.place, requestPermission: false).value
        let replacement = try XCTUnwrap(center.requests[first.identifier])
        XCTAssertEqual((replacement.trigger as? UNCalendarNotificationTrigger)?.dateComponents.date,
                       first.date.addingTimeInterval(300))
        XCTAssertTrue(controller.shouldPresent(replacement))
    }

    func testFailedReplacementRetriesAfterOldReminderWasSuppressed() async throws {
        let config = input(point), settings = defaults(), center = MemoryCenter()
        let plan = ScheduleCache().snapshot(at: start, inputs: config)
        let first = try XCTUnwrap(PrayerNotifications.plan(snapshot: plan, preferences: options, now: start)
            .first { $0.kind == .reminder })
        var now = first.date.addingTimeInterval(-25)
        var retry: (@MainActor () -> Void)?
        let scheduler = UpdateScheduler { date, _, action in
            retry = action
            return Timer(fire: date, interval: 0, repeats: false) { _ in }
        }
        let controller = NotificationController(center: center, defaults: settings, retry: scheduler, now: { now })
        await controller.update(snapshot: plan, preferences: options, place: config.place, requestPermission: false).value
        let revised = NotificationPreferences(atPrayer: true, beforePrayer: true, reminderMinutes: 5)
        center.failAdd = first.identifier
        await controller.update(snapshot: plan, preferences: revised, place: config.place, requestPermission: false).value
        XCTAssertEqual(scheduler.scheduledDate, now.addingTimeInterval(60))

        now = first.date
        let old = try XCTUnwrap(center.requests.removeValue(forKey: first.identifier))
        center.shown = [old] // macOS also records a foreground delivery we suppress.
        XCTAssertFalse(controller.shouldPresent(old))
        XCTAssertTrue(center.shown.isEmpty)
        center.failAdd = nil
        center.added.removeAll()
        now.addTimeInterval(35)
        try XCTUnwrap(retry)()
        await controller.work?.value
        XCTAssertEqual(center.added, [first.identifier])
        let replacement = try XCTUnwrap(center.requests[first.identifier])
        XCTAssertEqual((replacement.trigger as? UNCalendarNotificationTrigger)?.dateComponents.date,
                       first.date.addingTimeInterval(300))
        let restarted = NotificationController(center: center, defaults: settings, now: { now })
        await restarted.update(snapshot: plan, preferences: revised, place: config.place, requestPermission: false).value
        XCTAssertEqual(center.added, [first.identifier])
        XCTAssertTrue(restarted.shouldPresent(replacement))
    }

    func testNewPlaceRemovesOnlyOldPlaceBeforeFirstAdditionAndFailedAddKeepsOtherPrayers() async throws {
        let now = start, center = MemoryCenter(), settings = defaults()
        let first = input(point), second = input(.init(latitude: 51.5, longitude: -0.12), zone: "Europe/London")
        var retryCallback: (@MainActor () -> Void)?
        let retry = UpdateScheduler { date, _, action in
            retryCallback = action
            return Timer(fire: date, interval: 0, repeats: false) { _ in }
        }
        let notifications = NotificationController(center: center, defaults: settings, retry: retry, now: { now })
        await notifications.update(snapshot: ScheduleCache().snapshot(at: now, inputs: first), preferences: options, place: first.place, requestPermission: false).value
        let oldRequest = try XCTUnwrap(center.requests.values.first)
        XCTAssertTrue(notifications.shouldPresent(oldRequest))
        let plan = ScheduleCache().snapshot(at: now, inputs: second)
        let desired = PrayerNotifications.plan(snapshot: plan, preferences: options, now: now)
        let failed = try XCTUnwrap(desired.first)
        center.failAdd = failed.identifier
        center.didAdd = { XCTAssertTrue(center.requests.values.allSatisfy { $0.content.userInfo["zone"] as? String == "Europe/London" }) }
        await notifications.update(snapshot: plan, preferences: options, place: second.place, requestPermission: false).value
        XCTAssertFalse(notifications.shouldPresent(oldRequest))
        XCTAssertEqual(Set(center.requests.keys), Set(desired.dropFirst().map(\.identifier)))
        XCTAssertTrue(notifications.status.contains("retry"))
        center.failAdd = nil
        center.added.removeAll()
        try XCTUnwrap(retryCallback)()
        await notifications.work?.value
        XCTAssertEqual(center.added, [failed.identifier])
    }

    func testRelaunchRepairsEverySubsetOfMissingUpcomingRequestsWithoutReplayingElapsedOnes() async throws {
        let config = input(point)
        for mask in 0..<8 {
            let settings = defaults(), center = MemoryCenter()
            var now = start
            let snapshot = ScheduleCache().snapshot(at: now, inputs: config)
            let events = PrayerNotifications.plan(snapshot: snapshot, preferences: options, now: now)
            let first = try XCTUnwrap(events.first)
            let initial = NotificationController(center: center, defaults: settings, now: { now })
            await initial.update(snapshot: snapshot, preferences: options, place: config.place, requestPermission: false).value
            now = first.date
            center.fire(at: now)
            center.shown.removeAll()
            let upcoming = events.filter { $0.date > now }
            for (index, event) in upcoming.prefix(3).enumerated() where mask & (1 << index) != 0 {
                center.requests[event.identifier] = nil
            }
            let restarted = NotificationController(center: center, defaults: settings, now: { now })
            await restarted.update(snapshot: snapshot, preferences: options, place: config.place, requestPermission: false).value
            XCTAssertEqual(Set(center.requests.keys), Set(upcoming.map(\.identifier)), "Missing subset \(mask)")
            XCTAssertNil(center.requests[first.identifier])
        }
    }

    func testPermissionIntentSurvivesSuspendedPlanReplacementAndClearsOnDisable() async {
        for disable in [false, true] {
            let center = MemoryCenter(), now = start, settings = defaults()
            center.status = .notDetermined
            let notifications = NotificationController(center: center, defaults: settings, now: { now })
            let config = input(point), snapshot = ScheduleCache().snapshot(at: now, inputs: config)
            var unblock: CheckedContinuation<Void, Never>?
            await withCheckedContinuation { (entered: CheckedContinuation<Void, Never>) in
                center.onRead = {
                    await withCheckedContinuation { gate in unblock = gate; entered.resume() }
                }
                notifications.update(snapshot: snapshot, preferences: options, place: config.place, requestPermission: true)
            }
            if disable { notifications.update(snapshot: nil, preferences: .init(), place: nil, requestPermission: false) }
            let replacement = notifications.update(snapshot: snapshot, preferences: options, place: config.place, requestPermission: false)
            unblock?.resume()
            await replacement.value
            XCTAssertEqual(center.prompts, disable ? 0 : 1)
            XCTAssertEqual(center.requests.isEmpty, disable)
        }
    }

    func testTravelAndQuitBypassSupersededReadButDrainSubmittedAdds() async throws {
        for holdAdd in [false, true] {
            let center = MemoryCenter(), now = start
            let controller = NotificationController(center: center, defaults: defaults(), now: { now })
            let home = input(point), away = input(.init(latitude: 51.5, longitude: -0.12), zone: "Europe/London")
            var resume: CheckedContinuation<Void, Never>?
            let entered = expectation(description: "Old city's request suspended")
            let suspend: () async -> Void = {
                await withCheckedContinuation { resume = $0; entered.fulfill() }
            }
            if holdAdd { center.onAdd = suspend } else { center.onRead = suspend }
            let old = controller.update(snapshot: ScheduleCache().snapshot(at: now, inputs: home), preferences: options, place: home.place, requestPermission: false)
            await fulfillment(of: [entered], timeout: 2)
            let quit = expectation(description: "Quit drains the newest city")
            XCTAssertTrue(controller.finishBeforeQuit { quit.fulfill() })
            controller.update(snapshot: nil, preferences: options, place: nil, requestPermission: false)
            let latest = controller.update(snapshot: ScheduleCache().snapshot(at: now, inputs: away), preferences: options, place: away.place, requestPermission: false)
            if holdAdd {
                await Task.yield()
                XCTAssertTrue(center.requests.isEmpty)
                resume?.resume()
            }
            await fulfillment(of: [quit], timeout: 2)
            if !holdAdd { resume?.resume() }
            await latest.value
            await old.value
            XCTAssertFalse(center.requests.isEmpty)
            XCTAssertTrue(center.requests.values.allSatisfy { $0.content.userInfo["zone"] as? String == "Europe/London" })
        }
    }

    func testDisablingWhilePermissionDialogIsOpenImmediatelyWithdrawsOldReminders() async throws {
        let now = start, center = MemoryCenter()
        let controller = NotificationController(center: center, defaults: defaults(), now: { now })
        let config = input(point), board = ScheduleCache().snapshot(at: now, inputs: config)
        await controller.update(snapshot: board, preferences: options, place: config.place, requestPermission: false).value
        XCTAssertFalse(center.requests.isEmpty)
        center.status = .notDetermined
        var resume: CheckedContinuation<Void, Never>?
        let entered = expectation(description: "macOS is waiting for permission")
        center.onPermission = { await withCheckedContinuation { resume = $0; entered.fulfill() } }
        let old = controller.update(snapshot: board, preferences: options, place: config.place, requestPermission: true)
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertFalse(controller.finishBeforeQuit { XCTFail("Quit should not wait on a system permission prompt") })
        let disabled = controller.update(snapshot: nil, preferences: .init(), place: nil, requestPermission: false)
        let disabledBeforeAnswer = expectation(description: "Off finishes while the permission sheet remains open")
        Task { await disabled.value; disabledBeforeAnswer.fulfill() }
        await fulfillment(of: [disabledBeforeAnswer], timeout: 2)
        XCTAssertTrue(center.requests.isEmpty)
        resume?.resume()
        await old.value
        XCTAssertTrue(center.requests.isEmpty)
        XCTAssertEqual(controller.status, "Notifications off.")
    }

    func testLegacyPendingRequestSurvivesUpgradeAndIsAdoptedInPlace() async throws {
        let now = start, center = MemoryCenter(), settings = defaults()
        let config = input(point), snapshot = ScheduleCache().snapshot(at: now, inputs: config)
        let event = try XCTUnwrap(PrayerNotifications.plan(snapshot: snapshot, preferences: options, now: now).first)
        let old = UNNotificationRequest(identifier: event.legacyIdentifier, content: UNMutableNotificationContent(),
                                        trigger: UNCalendarNotificationTrigger(dateMatching: event.utcComponents, repeats: false))
        center.requests[old.identifier] = old
        let notifications = NotificationController(center: center, defaults: settings, now: { now })
        await notifications.update(snapshot: nil, preferences: options, place: nil, preserveLegacy: true, requestPermission: false).value
        XCTAssertTrue(center.requests[old.identifier] === old)
        await notifications.update(snapshot: snapshot, preferences: options, place: config.place, requestPermission: false).value
        XCTAssertTrue(center.removed.isEmpty)
        XCTAssertEqual(center.requests[old.identifier]?.content.userInfo["slot"] as? String, event.identifier)
        XCTAssertNil(center.requests[event.identifier])
    }

    func testOpenDetailsAndQueueFollowLookupFailureSleepClockCorrectionAndRecovery() async throws {
        let now = Date(), settings = defaults(), store = PreferenceStore(defaults: settings), center = MemoryCenter()
        var prefs = Preferences(); prefs.notifications = options
        store.save(prefs)
        let zone = TimeZone.current
        let home = LocationFix(point: point, acquiredAt: now, timeZoneIdentifier: zone.identifier)
        let provider = LocationProvider(cache: home)
        let notifications = NotificationController(center: center, defaults: settings, now: { now })
        let app = AppController(store: store, notifications: notifications).offscreen()
        app.useLocation(provider)
        app.showDetails()
        await notifications.work?.value
        app.togglePanel()
        let panel = try XCTUnwrap(app.panel)
        defer { panel.close() }
        let original = Set(center.requests.keys)
        XCTAssertFalse(original.isEmpty)
        let details = app.details
        let id = try XCTUnwrap(provider.beginLookup(in: zone))
        XCTAssertNotEqual(details.content.prayers.first?.time, "—")
        app.displayDidSleep()
        provider.receive(CLError(.locationUnknown), for: id)
        XCTAssertEqual(provider.state.activeID, id)
        provider.receive(CLError(.network), for: id)
        XCTAssertEqual(provider.state.retryDelay, 30)
        app.update(now: now.addingTimeInterval(-120), refreshNotifications: true)
        await notifications.work?.value
        XCTAssertEqual(Set(center.requests.keys), original)
        XCTAssertTrue(center.removed.isEmpty)
        XCTAssertTrue(details.content.notes.contains { $0.contains("last confirmed location") })
        let next = try XCTUnwrap(provider.beginLookup(in: zone))
        let distant = CLLocation(coordinate: .init(latitude: 51.5, longitude: -0.12), altitude: 0, horizontalAccuracy: 100,
                                  verticalAccuracy: -1, timestamp: now)
        provider.receive([distant], for: next, now: now)
        await notifications.work?.value
        XCTAssertTrue(center.requests.isEmpty)
        XCTAssertEqual(details.content.prayers.first?.time, "—")
        XCTAssertNotNil(details.content.confirmation)
        XCTAssertTrue(details.content.notes.contains { $0.contains("Confirm the time zone") })
        XCTAssertFalse(details.content.notes.contains { $0 == "Location updated." })
        XCTAssertTrue(app.details === details && details.isPresented)
        XCTAssertTrue(panel.isOpen)
        XCTAssertEqual(panel.view.state?.place.action, .confirmZone)
        XCTAssertEqual(panel.view.state?.times, Array(repeating: "—", count: 6))
        XCTAssertTrue(panel.view.location.accessibilityPerformPress())
        await notifications.work?.value
        XCTAssertFalse(center.requests.isEmpty)
        XCTAssertTrue(center.requests.values.allSatisfy { $0.content.userInfo["lat"] as? Double == 51.5 })
        XCTAssertNotEqual(details.content.prayers.first?.time, "—")
        XCTAssertNil(details.content.confirmation)
        XCTAssertFalse(panel.view.state?.times.contains("—") ?? true)
        details.isPresented = false
        XCTAssertTrue(details.content.notes.isEmpty)
    }
    func testAwakeRetriesContinueWithDisplayAsleepAndStopAfterSuccessfulReading() async throws {
        let settings = defaults(), store = PreferenceStore(defaults: settings)
        store.save(Preferences())
        var callbacks: [@MainActor () -> Void] = []
        let scheduler = UpdateScheduler { date, _, action in
            callbacks.append(action)
            return Timer(fire: date, interval: 0, repeats: false) { _ in }
        }
        let oldZone = TimeZone.current.identifier == "Asia/Amman" ? "Europe/London" : "Asia/Amman"
        let cache = LocationFix(point: point, acquiredAt: Date(), timeZoneIdentifier: oldZone)
        var attempts = 0
        let provider = LocationProvider(cache: cache, servicesEnabled: { attempts += 1; return false })
        let app = AppController(store: store, locationRetry: scheduler).offscreen()
        app.useLocation(provider)
        provider.observeZone(.current)
        app.displayDidSleep()
        provider.refresh()
        XCTAssertEqual(attempts, 1)
        for expected in 2...4 {
            XCTAssertTrue(scheduler.hasActiveTimer)
            try XCTUnwrap(callbacks.last)()
            XCTAssertEqual(attempts, expected)
            XCTAssertNil(Preferences().inputs(cache: provider.state.cache, systemTimeZone: .current))
        }
        let id = try XCTUnwrap(provider.beginLookup(in: .current))
        let now = Date()
        provider.receive([CLLocation(coordinate: .init(latitude: 51.5, longitude: -0.12), altitude: 0, horizontalAccuracy: 100, verticalAccuracy: -1, timestamp: now)], for: id, now: now)
        XCTAssertNotNil(Preferences().inputs(cache: provider.state.cache, systemTimeZone: .current))
        XCTAssertFalse(scheduler.hasActiveTimer)
    }

    func testOpenDetailsRollOverToNextCivilDayWithoutReplacingTheModel() throws {
        let settings = defaults(), store = PreferenceStore(defaults: settings)
        var prefs = Preferences()
        prefs.locationMode = .manual; prefs.manualTimeZone = "Pacific/Apia"; prefs.manualPoint = .init(latitude: -13.8333, longitude: -171.75)
        store.save(prefs)
        let config = try XCTUnwrap(prefs.inputs(cache: nil, systemTimeZone: .current))
        let before = ISO8601DateFormatter().date(from: "2026-11-30T10:59:59Z")!
        let app = AppController(store: store).offscreen()
        app.useLocation(LocationProvider(cache: nil))
        app.showDetails()
        let details = app.details
        var labels: [String] = []
        for now in [before, before.addingTimeInterval(1)] {
            app.update(now: now)
            let prayer = try XCTUnwrap(ScheduleCache().snapshot(at: now, inputs: config).today?.prayers.first { $0.name == .dhuhr })
            let time = config.calendar.dateComponents([.hour, .minute], from: prayer.time)
            let label = String(format: "%02d:%02d", time.hour!, time.minute!)
            labels.append(label)
            XCTAssertTrue(details.content.prayers.contains { $0.name == .dhuhr && $0.time == label })
            XCTAssertTrue(app.details === details && details.isPresented)
        }
        XCTAssertEqual(labels, ["12:16", "12:17"])
        details.isPresented = false
        XCTAssertTrue(details.content.notes.isEmpty)
    }

    func testRealSubmittedTriggersAcrossBothTorontoClockChanges() async throws {
        let config = input(.init(latitude: 43.65, longitude: -79.38), zone: "America/Toronto")
        for start in ["2026-03-08T05:00:00Z", "2026-11-01T04:00:00Z"] {
            let now = ISO8601DateFormatter().date(from: start)!, center = MemoryCenter()
            let controller = NotificationController(center: center, defaults: defaults(), now: { now })
            let snapshot = ScheduleCache().snapshot(at: now, inputs: config)
            await controller.update(snapshot: snapshot, preferences: options, place: config.place, requestPermission: false).value
            let plan = PrayerNotifications.plan(snapshot: snapshot, preferences: options, now: now)
            XCTAssertEqual(plan.count, 20)
            for event in plan {
                let trigger = try XCTUnwrap(center.requests[event.identifier]?.trigger as? UNCalendarNotificationTrigger)
                XCTAssertFalse(trigger.repeats)
                XCTAssertEqual(trigger.dateComponents.timeZone?.secondsFromGMT(), 0)
                XCTAssertEqual(trigger.dateComponents.date, event.date)
            }
        }
    }
    func testSwitchingFromManualCannotMatchPhiladelphiaAgainstCachedNewYork() throws {
        let zone = TimeZone(identifier: "America/New_York")!
        let now = start.addingTimeInterval(18 * 3600)
        let cached = LocationFix(point: .init(latitude: 40.7128, longitude: -74.006), acquiredAt: now, timeZoneIdentifier: zone.identifier)
        var draft = Preferences()
        let manualSession = SettingsTimetableContext(automaticWasActive: false)
        manualSession.fix = cached
        XCTAssertNil(manualSession.baseline(for: draft, at: now, systemZone: zone))
        let afterSavingAutomatic = SettingsTimetableContext(automaticWasActive: true)
        XCTAssertNil(afterSavingAutomatic.baseline(for: draft, at: now, systemZone: zone))
        afterSavingAutomatic.fix = LocationFix(point: .init(latitude: 39.9526, longitude: -75.1652), acquiredAt: now, timeZoneIdentifier: zone.identifier)
        let basis = try XCTUnwrap(afterSavingAutomatic.baseline(for: draft, at: now, systemZone: zone))
        var edits = MosqueEdits()
        edits.set(.clock("11:50"), for: .dhuhr, using: basis)
        XCTAssertNil(edits.save(into: &draft, using: basis, now: now))
        XCTAssertTrue(draft.mosques.isEmpty, "Philadelphia already calculates 11:50.")
        XCTAssertNil(afterSavingAutomatic.baseline(for: draft, at: now.addingTimeInterval(901), systemZone: zone))
        XCTAssertNil(MosqueEdits().save(into: &draft, using: nil, now: now))
    }
    func testPrunesDuplicateLegacyAndCurrentSlotsWithoutRemovingTheCorrectRequest() async throws {
        let now = start, center = MemoryCenter()
        let controller = NotificationController(center: center, defaults: defaults(), now: { now })
        let config = input(point), snapshot = ScheduleCache().snapshot(at: now, inputs: config)
        let event = try XCTUnwrap(PrayerNotifications.plan(snapshot: snapshot, preferences: options, now: now).first)
        await controller.update(snapshot: snapshot, preferences: options, place: config.place, requestPermission: false).value
        let correct = try XCTUnwrap(center.requests[event.identifier])
        center.requests[event.legacyIdentifier] = UNNotificationRequest(identifier: event.legacyIdentifier, content: UNMutableNotificationContent(), trigger: correct.trigger)
        await controller.update(snapshot: snapshot, preferences: options, place: config.place, requestPermission: false).value
        XCTAssertTrue(center.requests[event.identifier] === correct)
        XCTAssertNil(center.requests[event.legacyIdentifier])
        XCTAssertEqual(center.removed, [[event.legacyIdentifier]])
    }

    func testSaveStartingAStaleLocationCheckStillRequestsNotificationPermission() async {
        let now = Date(), center = MemoryCenter(), settings = defaults()
        center.status = .notDetermined
        let store = PreferenceStore(defaults: settings)
        var prefs = Preferences(); prefs.notifications = options
        store.save(prefs)
        let controller = NotificationController(center: center, defaults: settings, now: { now })
        let app = AppController(store: store, notifications: controller).offscreen()
        let old = LocationFix(point: point, acquiredAt: now.addingTimeInterval(-90000), timeZoneIdentifier: TimeZone.current.identifier)
        app.useLocation(LocationProvider(cache: old, servicesEnabled: { false }))
        app.update(now: now, refreshNotifications: true, requestNotificationPermission: true)
        await controller.work?.value
        XCTAssertEqual(center.prompts, 1)
        XCTAssertFalse(center.requests.isEmpty)
    }
}
