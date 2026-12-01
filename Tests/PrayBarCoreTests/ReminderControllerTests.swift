import AppKit
import UserNotifications
import SwiftUI
import XCTest
@testable import PrayBarCore
@testable import PrayBarAppSupport

private let utc = TimeZone(secondsFromGMT: 0)!
private let day = Date(timeIntervalSince1970: 1_795_996_800) // Local midnight in UTC.
private func hour(_ h: Int, _ m: Int = 0) -> Date { day.addingTimeInterval(Double(h * 3600 + m * 60)) }
private func fireDate(_ request: UNNotificationRequest) -> Date {
    let trigger = request.trigger as! UNCalendarNotificationTrigger
    return trigger.dateComponents.date!
}

// The service survives the client. Its clock delivers and dismisses due requests,
// applies accepted withdrawals later, and keeps refusing requests across launches.
@MainActor
private final class MovingCenter: PrayerNotificationCenter {
    enum Call: Equatable { case authorization, permission, read, add, remove }
    enum Removal: CaseIterable { case immediate, delayed, refused }
    var now = hour(17, 50).addingTimeInterval(-5)
    var secondsPerBoundary: TimeInterval = 0
    var access = UNAuthorizationStatus.authorized
    var refuse: Set<String> = []
    var removal = Removal.immediate
    var pending: [String: UNNotificationRequest] = [:]
    var fired: [UNNotificationRequest] = []
    var calls: [Call] = []
    var beforeRemoval: (([String]) -> Void)?
    var observe: (() -> Void)?
    var hold: Call?
    var onHold: (() -> Void)?
    private var suspended: CheckedContinuation<Void, Never>?
    var cut: Int?
    var kill: (() -> Void)?
    private(set) var boundaries = 0
    private var withdrawals: [(at: Date, ids: [String])] = []
    var holdDelivery = false

    func advance(_ seconds: TimeInterval) {
        let until = now.addingTimeInterval(seconds)
        while true {
            let nextDelivery = holdDelivery ? nil : pending.values.map(fireDate).min()
            let nextRemoval = withdrawals.first?.at
            guard let next = [nextDelivery, nextRemoval].compactMap({ $0 }).min(), next <= until else { break }
            now = max(now, next)
            if nextRemoval == next {
                for id in withdrawals.removeFirst().ids { pending[id] = nil }
            } else {
                for request in pending.values.filter({ fireDate($0) == next }) {
                    fired.append(request)
                    pending[request.identifier] = nil
                }
            }
        }
        now = until
        observe?()
    }

    private func boundary() -> Bool {
        boundaries += 1
        advance(secondsPerBoundary)
        if cut == boundaries {
            kill?()
            return false
        }
        return true
    }

    private func enter(_ call: Call) async -> Bool {
        calls.append(call)
        guard boundary() else { return false }
        if hold == call {
            hold = nil
            await withCheckedContinuation { continuation in
                suspended = continuation
                onHold?()
            }
        }
        return true
    }

    func release() { suspended?.resume(); suspended = nil }

    func pendingNotificationRequests() async -> [UNNotificationRequest] {
        guard await enter(.read) else { return [] }
        let snapshot = Array(pending.values)
        _ = boundary() // Delivery can beat the read reply.
        return snapshot
    }

    func authorization() async -> UNAuthorizationStatus {
        guard await enter(.authorization) else { return .denied }
        _ = boundary()
        return access
    }

    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
        guard await enter(.permission) else { throw CancellationError() }
        access = .authorized
        _ = boundary()
        return true
    }

    func add(_ request: UNNotificationRequest) async throws {
        guard await enter(.add) else { throw CancellationError() }
        if refuse.contains(request.content.title) || fireDate(request) <= now {
            _ = boundary()
            throw NSError(domain: "Fake notification service", code: 1)
        }
        pending[request.identifier] = request
        _ = boundary() // The service may accept an add whose reply never reaches the app.
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        calls.append(.remove)
        guard boundary() else { return }
        beforeRemoval?(identifiers)
        switch removal {
        case .immediate: for id in identifiers { pending[id] = nil }
        case .delayed: withdrawals.append((now.addingTimeInterval(30), identifiers))
        case .refused: break // The macOS removal API has no success/error result.
        }
        _ = boundary()
    }
}

private struct Board {
    let longitude: Double
    let offset: Int
    let lead: Int
    init(_ longitude: Double, offset: Int = 0, lead: Int = 10) {
        self.longitude = longitude
        self.offset = offset
        self.lead = lead
    }
    var inputs: ScheduleInputs {
        .init(point: .init(latitude: 10, longitude: longitude), timeZone: utc, method: .muslimWorldLeague, asr: .standard)
    }
    var options: NotificationPreferences { .init(atPrayer: true, beforePrayer: true, reminderMinutes: lead) }
    var snapshot: ScheduleSnapshot {
        let prayers = zip(PrayerName.allCases, [6, 12, 15, 17, 18]).map { name, h in
            PrayerEntry(name: name, time: hour(h, offset))
        }
        return .init(previous: nil, today: .init(day: day, prayers: prayers), tomorrow: nil, rollover: hour(24))
    }

    // Independent oracle: at the starting hour the only remaining prayer is Isha.
    // Build public-format fixtures from the documented text and UTC fields, without
    // calling the shipping planner, identifier builder, formatter or matcher.
    func requests(legacy: Bool = false) -> [UNNotificationRequest] {
        [("reminder", lead, "Isha in \(lead) minutes"), ("prayer", 0, "Time for Isha")].map { kind, minutes, title in
            let start = hour(18, offset)
            let due = start.addingTimeInterval(Double(-60 * minutes))
            var id = "PrayBar.\(kind).Isha.\(Int(start.timeIntervalSince1970))"
            if !legacy {
                id += ".10.0,\(longitude).\(utc.identifier).\(Int(day.timeIntervalSince1970)).\(Int(due.timeIntervalSince1970))"
            }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = utc
            var components = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: due)
            components.calendar = cal
            components.timeZone = utc
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = String(format: "Isha begins at %02d:%02d (%@).", cal.component(.hour, from: start),
                                  cal.component(.minute, from: start), utc.identifier)
            content.sound = .default
            return .init(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
        }
    }
}

@MainActor
final class ReminderControllerTests: XCTestCase {
    private let home = Board(1)
    private let away = Board(2, offset: 4)

    private func client(_ center: MovingCenter) -> NotificationController {
        NotificationController(center: center, now: { center.now })
    }
    private func run(_ controller: NotificationController, _ board: Board?, enabled: Bool = true) async {
        controller.update(snapshot: board?.snapshot, inputs: board?.inputs,
                          preferences: enabled ? (board?.options ?? home.options) : .init())
        await controller.work?.value
    }
    private func seed(_ center: MovingCenter, _ requests: [UNNotificationRequest]) {
        for request in requests { center.pending[request.identifier] = request }
    }
    private func check(_ center: MovingCenter, _ expected: [UNNotificationRequest],
                       file: StaticString = #filePath, line: UInt = #line) {
        let future = expected.filter { fireDate($0) > center.now }
        XCTAssertEqual(Set(center.pending.keys), Set(future.map(\.identifier)), file: file, line: line)
        for item in future {
            guard let actual = center.pending[item.identifier] else { continue }
            XCTAssertEqual(actual.content.title, item.content.title, file: file, line: line)
            XCTAssertEqual(actual.content.body, item.content.body, file: file, line: line)
            XCTAssertEqual(fireDate(actual), fireDate(item), file: file, line: line)
        }
    }

    private enum Operation: CaseIterable { case first, samePlace, travel, editLead, upgrade, stop, mismatch }

    func testEveryCallBoundaryAndAcceptanceSubsetRecoversWithAMovingClock() async {
        var walks = 0
        for operation in Operation.allCases {
            for mask in 0..<4 {
                for removal in MovingCenter.Removal.allCases {
                    // First measure this trace. Then kill before and after every service operation.
                    let length = await walk(operation, mask: mask, removal: removal, cut: nil)
                    walks += 1
                    for cut in 1...length {
                        _ = await walk(operation, mask: mask, removal: removal, cut: cut)
                        walks += 1
                    }
                }
            }
        }
        print("Moving notification centre: \(walks) walks across \(Operation.allCases.count) operations")
    }

    private func walk(_ operation: Operation, mask: Int, removal: MovingCenter.Removal, cut: Int?) async -> Int {
        let center = MovingCenter()
        let legacy = operation == .upgrade
        if operation != .first { seed(center, home.requests(legacy: legacy)) }
        let board: Board?
        switch operation {
        case .stop, .mismatch: board = nil
        case .travel: board = away
        case .editLead: board = Board(1, lead: 5)
        default: board = home
        }
        let desired = board?.requests() ?? []
        for (i, request) in desired.enumerated() where mask & (1 << i) != 0 { center.refuse.insert(request.content.title) }
        center.removal = removal
        center.secondsPerBoundary = 1
        center.beforeRemoval = { ids in
            XCTAssertTrue(Set(ids).isDisjoint(with: desired.map(\.identifier)))
            for request in desired where fireDate(request) > center.now && !center.refuse.contains(request.content.title) {
                XCTAssertNotNil(center.pending[request.identifier], "Removed old work before adding \(request.content.title)")
            }
        }

        let first = client(center)
        center.cut = cut
        center.kill = { first.stop() }
        await run(first, board, enabled: operation != .stop)
        let length = center.boundaries
        center.cut = nil
        center.kill = nil
        center.advance(8) // Delivery and delayed withdrawals continue with no client.
        let restarted = client(center)
        await run(restarted, board, enabled: operation != .stop) // Same failures after process loss.
        for request in desired where fireDate(request) > center.now && !center.refuse.contains(request.content.title) {
            XCTAssertNotNil(center.pending[request.identifier])
        }

        center.advance(40) // The service's own clock processes accepted withdrawals.
        center.removal = .immediate
        center.refuse = []
        await run(restarted, board, enabled: operation != .stop)
        check(center, desired)
        if operation == .samePlace || legacy {
            let due = home.requests()[0]
            let fired = center.fired.filter { $0.content.title == due.content.title && fireDate($0) == fireDate(due) }
            XCTAssertFalse(fired.isEmpty, "A correct due home alert went missing")
            if !legacy { XCTAssertEqual(fired.count, 1) }
        }
        center.calls = []
        await run(restarted, board, enabled: operation != .stop)
        XCTAssertFalse(center.calls.contains(.add))
        XCTAssertFalse(center.calls.contains(.remove))
        check(center, desired)
        return length
    }

    func testDueMidnightStartAndAdvanceSurviveRolloverAndSlowDequeue() async throws {
        let center = MovingCenter()
        center.now = hour(24).addingTimeInterval(-5)
        func table(_ dayStart: Date) -> DaySchedule {
            let dates = [600, 12*3600, 16*3600, 18*3600, 24*3600].map { dayStart.addingTimeInterval(Double($0)) }
            return DaySchedule(day: dayStart, prayers: zip(PrayerName.allCases, dates).map(PrayerEntry.init))!
        }
        let today = table(day), tomorrow = table(hour(24)), later = table(hour(48))
        let controller = client(center)
        controller.update(snapshot: .init(previous: nil, today: today, tomorrow: tomorrow, rollover: hour(24)),
                          inputs: home.inputs, preferences: home.options)
        await controller.work?.value
        let due = center.pending.values.filter { fireDate($0) == hour(24) }.map(\.identifier)
        XCTAssertEqual(due.count, 2)
        center.holdDelivery = true
        center.advance(6)
        controller.update(snapshot: .init(previous: today, today: tomorrow, tomorrow: later, rollover: hour(48)),
                          inputs: home.inputs, preferences: home.options)
        await controller.work?.value
        XCTAssertTrue(Set(due).isSubset(of: center.pending.keys))
        center.holdDelivery = false
        center.advance(1)
        XCTAssertEqual(Set(center.fired.map(\.identifier)), Set(due))
    }

    func testDroppedFutureRefusedAddAndDismissedLeadAreIndependent() async {
        let center = MovingCenter()
        let controller = client(center)
        await run(controller, home)
        let advance = home.requests()[0]
        center.pending[advance.identifier] = nil // Dropped, with no evidence of delivery.
        center.advance(2)
        await run(controller, home)
        XCTAssertNotNil(center.pending[advance.identifier])
        center.advance(4)
        XCTAssertEqual(center.fired.map(\.identifier), [advance.identifier])
        let edited = Board(1, lead: 5)
        center.refuse = ["Isha in 5 minutes"]
        await run(controller, edited)
        XCTAssertTrue(controller.status.hasPrefix("Could not schedule notifications"))
        XCTAssertNotNil(center.pending[home.requests()[1].identifier])
        center.refuse = []
        await run(client(center), edited)
        check(center, edited.requests())
        center.advance(300)
        XCTAssertEqual(center.fired.map(\.content.title), ["Isha in 10 minutes", "Isha in 5 minutes"])
    }

    func testForeignAndWrongLeadLegacyRequestsAreReplaced() async {
        let center = MovingCenter()
        let legacy = home.requests(legacy: true)
        let content = legacy[1].content.mutableCopy() as! UNMutableNotificationContent
        content.body = "Isha begins at 21:00 (Asia/Amman)."
        seed(center, [legacy[0], .init(identifier: legacy[1].identifier, content: content, trigger: legacy[1].trigger)])
        let board = Board(1, lead: 5)
        await run(client(center), board)
        check(center, board.requests())
    }

    func testRelaunchAfterReturnWithEarlierWithdrawalStillInFlight() async {
        let center = MovingCenter()
        seed(center, home.requests())
        center.removal = .delayed
        await run(client(center), away)
        center.advance(2)
        // Old home IDs may still appear on a read while the service is unwell.
        await run(client(center), home)
        center.advance(35)
        center.removal = .immediate
        await run(client(center), home)
        check(center, home.requests())
    }

    func testClockRewindAndAsrEditUseTheCurrentFutureDeadline() async throws {
        let center = MovingCenter()
        let controller = client(center)
        await run(controller, home)
        center.advance(6)
        center.now = hour(17, 49)
        await run(client(center), home)
        check(center, home.requests())
        let ny = TimeZone(identifier: "America/New_York")!
        let standard = ScheduleInputs(point: .init(latitude: 40.7128, longitude: -74.006), timeZone: ny, method: .muslimWorldLeague, asr: .standard)
        let hanafi = ScheduleInputs(point: standard.point, timeZone: ny, method: standard.method, asr: .hanafi)
        let cache = ScheduleCache()
        center.now = ISO8601DateFormatter().date(from: "2026-11-30T19:09:59Z")!
        center.refuse = ["Time for Asr"]
        controller.update(snapshot: cache.snapshot(at: center.now, inputs: standard), inputs: standard, preferences: .init(atPrayer: true))
        await controller.work?.value
        center.advance(2)
        center.refuse = []
        controller.update(snapshot: cache.snapshot(at: center.now, inputs: hanafi), inputs: hanafi, preferences: .init(atPrayer: true))
        await controller.work?.value
        let asr = try XCTUnwrap(center.pending.values.filter { $0.content.title == "Time for Asr" }.map(fireDate).min())
        XCTAssertEqual(asr, ISO8601DateFormatter().date(from: "2026-11-30T19:49:00Z"))
    }

    func testSubmittedUTCTriggersAcrossBothDSTChanges() async {
        let zone = TimeZone(identifier: "America/Toronto")!
        let inputs = ScheduleInputs(point: .init(latitude: 43.65, longitude: -79.38), timeZone: zone, method: .muslimWorldLeague, asr: .standard)
        for iso in ["2026-03-08T05:00:00Z", "2026-11-01T04:00:00Z"] {
            let center = MovingCenter()
            center.now = ISO8601DateFormatter().date(from: iso)!
            let board = ScheduleCache().snapshot(at: center.now, inputs: inputs)
            let controller = client(center)
            controller.update(snapshot: board, inputs: inputs, preferences: home.options)
            await controller.work?.value
            let starts = [board.today!, board.tomorrow!].flatMap(\.prayers).map(\.time)
            XCTAssertEqual(Set(center.pending.values.map(fireDate)), Set(starts + starts.map { $0.addingTimeInterval(-600) }))
            for request in center.pending.values {
                let trigger = request.trigger as! UNCalendarNotificationTrigger
                XCTAssertFalse(trigger.repeats)
                XCTAssertEqual(trigger.dateComponents.timeZone, utc)
            }
        }
    }
}

private final class FailingDefaults: UserDefaults {
    var refuseWrites = false
    override func set(_ value: Any?, forKey defaultName: String) {
        if !refuseWrites { super.set(value, forKey: defaultName) }
    }
}

extension ReminderControllerTests {
    private func manual(_ point: GeoPoint, zone: String) -> Preferences {
        var preferences = Preferences()
        preferences.locationMode = .manual
        preferences.manualPoint = point
        preferences.manualTimeZone = zone
        preferences.displayMode = .clock
        preferences.notifications = home.options
        return preferences
    }

    func testAcceptedReadingPublishesThroughFailedSaveSlowReadAndFailedRemoval() async throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = try XCTUnwrap(FailingDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        var prefs = Preferences()
        prefs.displayMode = .clock
        prefs.notifications = home.options
        store.save(prefs)
        let zone = TimeZone.current
        let oldZone = zone.identifier == "Europe/London" ? "Asia/Amman" : "Europe/London"
        let old = LocationFix(point: .init(latitude: 31.95, longitude: 35.93), acquiredAt: Date(), timeZoneIdentifier: oldZone)
        store.save(old)
        let center = MovingCenter()
        center.now = Date()
        center.removal = .refused
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        var future = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: center.now.addingTimeInterval(86_400))
        future.calendar = cal
        future.timeZone = utc
        seed(center, [.init(identifier: "old-city", content: UNMutableNotificationContent(),
                            trigger: UNCalendarNotificationTrigger(dateMatching: future, repeats: false))])
        center.hold = .read
        let entered = expectation(description: "Old-place withdrawal read is waiting")
        center.onHold = { entered.fulfill() }
        let controller = client(center)
        let timer = UpdateScheduler()
        let app = AppController(store: store, scheduler: timer, notificationController: controller)
        defer { timer.cancel() }
        app.loadTimetable()
        app.menuWillOpen(app.menu)
        let refresh = app.menu.items.first { $0.title == "Refresh Location" }
        XCTAssertEqual(app.lastTitle, "Prayer · Waiting for location")
        XCTAssertEqual(app.menu.items.filter { $0.title.hasSuffix("    —") }.count, 5)
        XCTAssertNil(app.snapshot)
        await fulfillment(of: [entered], timeout: 3)
        let first = try XCTUnwrap(app.location.begin(in: zone))
        XCTAssertEqual(app.lastTitle, "Prayer · Waiting for location")
        app.location.finish(id: first, failure: "Location lookup timed out.")
        let retry = try XCTUnwrap(timer.scheduledDate)
        XCTAssertEqual(retry.timeIntervalSinceNow, 60, accuracy: 3)
        app.menuWillOpen(app.menu)
        XCTAssertEqual(timer.scheduledDate, retry)
        let second = try XCTUnwrap(app.location.begin(in: zone))
        app.location.finish(id: second, failure: "Location permission denied.", permissionBlocked: true)
        XCTAssertEqual(app.lastTitle, "Prayer · Location needed")
        XCTAssertNil(timer.scheduledDate)
        XCTAssertTrue(app.menu.items.contains { $0.title == "PrayBar can't use your location." })

        defaults.refuseWrites = true
        let point = GeoPoint(latitude: 51.5074, longitude: -0.1278)
        let third = try XCTUnwrap(app.location.begin(in: zone))
        app.location.finish(id: third, fix: .init(point: point, acquiredAt: Date(), timeZoneIdentifier: zone.identifier))
        XCTAssertEqual(store.loadFix(), old, "The fake must actually refuse the save")
        let inputs = ScheduleInputs(point: point, timeZone: zone, method: prefs.method, asr: prefs.asr)
        let board = ScheduleCache().snapshot(at: Date(), inputs: inputs)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "HH:mm"
        let validate = {
            XCTAssertEqual(app.snapshot?.today, board.today)
            XCTAssertTrue(board.today?.prayers.allSatisfy { prayer in
                app.menu.items.contains { $0.title.hasPrefix(prayer.name.rawValue) && $0.title.hasSuffix(formatter.string(from: prayer.time)) }
            } == true)
            XCTAssertTrue(app.menu.items.contains { $0.title.contains("51.5074, -0.1278") })
            XCTAssertTrue(app.menu.items.contains { $0 === refresh })
            XCTAssertNotNil(timer.scheduledDate)
            XCTAssertFalse(app.lastTitle.hasPrefix("Prayer ·"))
        }
        validate() // The first queue read has still not returned.
        center.observe = validate
        center.release()
        await controller.work?.value
        XCTAssertTrue(center.pending.keys.contains { $0.contains("51.5074,-0.1278") })
        XCTAssertNotNil(center.pending["old-city"])
        center.observe = nil
        app.menuDidClose(app.menu)
    }

    func testPermissionDialogDoesNotOwnTheBoardOrResurrectAnOldPlan() async throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        let origin = manual(.init(latitude: 40.7128, longitude: -74.006), zone: "America/New_York")
        var destination = manual(.init(latitude: 51.5074, longitude: -0.1278), zone: "Europe/London")
        store.save(origin)
        let center = MovingCenter()
        center.now = Date()
        center.access = .notDetermined
        center.hold = .permission
        let entered = expectation(description: "Permission dialog is open")
        center.onHold = { entered.fulfill() }
        let controller = client(center)
        let timer = UpdateScheduler()
        let app = AppController(store: store, scheduler: timer, notificationController: controller)
        defer { timer.cancel() }
        app.loadTimetable()
        app.apply(origin)
        await fulfillment(of: [entered], timeout: 3)
        app.apply(destination)
        let expected = ScheduleCache().snapshot(at: Date(), inputs: destination.inputs(cache: nil, systemTimeZone: .current)!)
        XCTAssertEqual(app.snapshot?.today, expected.today)
        await controller.work?.value // Queue work finishes with the permission dialog still open.
        let prompt = controller.permissionPrompt
        destination.notifications = .init()
        app.apply(destination)
        center.release()
        await prompt?.value
        await controller.work?.value
        XCTAssertEqual(app.snapshot?.today, expected.today)
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertFalse(center.calls.contains(.add))
        XCTAssertEqual(controller.status, "Notifications off.")
    }

    func testSupersededAddCompletesBeforeTheNewPlanReadsTheQueue() async {
        let center = MovingCenter()
        let controller = client(center)
        center.hold = .add
        let held = expectation(description: "First city add in flight")
        center.onHold = { held.fulfill() }
        controller.update(snapshot: home.snapshot, inputs: home.inputs, preferences: home.options)
        await fulfillment(of: [held], timeout: 3)
        controller.update(snapshot: nil, inputs: nil, preferences: home.options)
        controller.update(snapshot: away.snapshot, inputs: away.inputs, preferences: away.options)
        center.release()
        await controller.work?.value
        check(center, away.requests())
    }
}

extension ReminderControllerTests {
    func testSlowSupersededReadDoesNotStopNewPlaceScheduling() async {
        let center = MovingCenter()
        let controller = client(center)
        center.hold = .read
        let entered = expectation(description: "First read held by the service")
        center.onHold = { entered.fulfill() }
        controller.update(snapshot: home.snapshot, inputs: home.inputs, preferences: home.options)
        await fulfillment(of: [entered], timeout: 3)
        let added = expectation(description: "The new place schedules before the obsolete read replies")
        center.observe = {
            if center.pending.count == 2 { center.observe = nil; added.fulfill() }
        }
        controller.update(snapshot: away.snapshot, inputs: away.inputs, preferences: away.options)
        await fulfillment(of: [added], timeout: 1)
        center.release()
        await controller.work?.value
        check(center, away.requests())
    }

    func testTurningOffDuringPermissionCheckDoesNotStartADialog() async {
        let center = MovingCenter()
        let controller = client(center)
        center.access = .notDetermined
        center.hold = .authorization
        let entered = expectation(description: "Save is checking permission")
        center.onHold = { entered.fulfill() }
        controller.requestPermission { }
        await fulfillment(of: [entered], timeout: 3)
        let prompt = controller.permissionPrompt
        await run(controller, nil, enabled: false)
        center.release()
        await prompt?.value
        XCTAssertFalse(center.calls.contains(.permission))
    }
}

extension ReminderControllerTests {
    func testHealthyUpgradeLeavesOnlyPlaceTaggedFutureRequests() async {
        let center = MovingCenter()
        seed(center, home.requests(legacy: true))
        await run(client(center), home)
        check(center, home.requests())
    }
}

extension ReminderControllerTests {
    func testRefusedReplacementKeepsEquivalentAlarmUntilServiceRecovers() async {
        for existing in [home.requests(legacy: true), Board(1.0001).requests()] {
            let center = MovingCenter()
            seed(center, existing)
            center.refuse = ["Isha in 10 minutes", "Time for Isha"]
            await run(client(center), home)
            check(center, existing)
            center.advance(6)
            XCTAssertEqual(center.fired.map(\.identifier), [existing[0].identifier])
            center.refuse = []
            await run(client(center), home)
            check(center, home.requests())
        }
    }

    func testUpgradeWithDeadlineBetweenAddAndRemovalNeverDropsTheDueAlarm() async {
        let center = MovingCenter()
        center.now = hour(17, 50).addingTimeInterval(-6.5)
        seed(center, home.requests(legacy: true))
        center.secondsPerBoundary = 1
        await run(client(center), home)
        let due = center.fired.filter { $0.content.title == "Isha in 10 minutes" }
        XCTAssertFalse(due.isEmpty)
        print("Upgrade deadline during ID change: \(due.count) service deliveries")
        check(center, home.requests())
    }

    func testDeadlinePassingDuringARefusedAddStillReportsFailureAndSchedulesLaterPrayers() async {
        let center = MovingCenter()
        let controller = client(center)
        let entered = expectation(description: "Service is handling the destination advance")
        center.hold = .add
        center.onHold = { entered.fulfill() }
        controller.update(snapshot: away.snapshot, inputs: away.inputs, preferences: away.options)
        await fulfillment(of: [entered], timeout: 3)
        center.advance(5 * 60)
        center.release()
        await controller.work?.value
        XCTAssertTrue(controller.status.hasPrefix("Could not schedule notifications"))
        check(center, away.requests())
        XCTAssertTrue(center.fired.isEmpty)
    }

    func testNormalQuitDrainsTheLatestPlaceWhileAPreviousAddIsInFlight() async {
        let center = MovingCenter()
        let controller = client(center)
        let entered = expectation(description: "Old-place submission is in flight")
        center.hold = .add
        center.onHold = { entered.fulfill() }
        controller.update(snapshot: home.snapshot, inputs: home.inputs, preferences: home.options)
        await fulfillment(of: [entered], timeout: 3)
        let finished = expectation(description: "Quit can finish with the new queue")
        XCTAssertTrue(controller.finishBeforeQuit {
            self.check(center, self.away.requests())
            finished.fulfill()
        })
        controller.update(snapshot: away.snapshot, inputs: away.inputs, preferences: away.options)
        center.release()
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertFalse(controller.finishBeforeQuit { XCTFail("No work remains") })
    }
}

extension ReminderControllerTests {
    func testOfflinePublicUpgradePublishesImmediatelyAndPreservesHomeOnDeniedLookup() async throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        var prefs = Preferences()
        prefs.notifications = home.options
        store.save(prefs)
        defaults.set(Data(#"{"point":{"latitude":40.7128,"longitude":-74.006},"acquiredAt":817000000}"#.utf8), forKey: "location.v1")
        let center = MovingCenter()
        center.now = Date()
        let controller = client(center)
        let timer = UpdateScheduler()
        let app = AppController(store: store, scheduler: timer, notificationController: controller)
        defer { timer.cancel() }
        app.loadTimetable()
        let accepted = try XCTUnwrap(store.loadFix())
        XCTAssertEqual(accepted.timeZoneIdentifier, TimeZone.current.identifier)
        let inputs = try XCTUnwrap(prefs.inputs(cache: accepted, systemTimeZone: .current))
        let expected = ScheduleCache().snapshot(at: Date(), inputs: inputs)
        XCTAssertEqual(app.snapshot?.today, expected.today)
        XCTAssertFalse(app.lastTitle.hasPrefix("Prayer ·"))
        let lookup = try XCTUnwrap(app.location.begin(in: .current))
        app.location.finish(id: lookup, failure: "Location permission denied.", permissionBlocked: true)
        await controller.work?.value
        XCTAssertEqual(app.snapshot?.today, expected.today)
        let actualStarts = Set(center.pending.values.filter { $0.content.title.hasPrefix("Time for ") }.map(fireDate))
        let futureStarts = [expected.previous, expected.today, expected.tomorrow].compactMap { $0 }.flatMap(\.prayers)
            .map(\.time).filter { $0 > center.now }
        XCTAssertEqual(actualStarts, Set(futureStarts))
    }
}

extension ReminderControllerTests {
    private func openSession(options: NotificationPreferences = .init(), access: UNAuthorizationStatus = .authorized,
                             refuseStarts: Bool = false) async throws -> (AppController, PanelController, NotificationController, MovingCenter, PreferenceStore) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PrayBarTests." + UUID().uuidString))
        let store = PreferenceStore(defaults: defaults)
        var prefs = manual(.init(latitude: 31.95, longitude: 35.93), zone: "Asia/Amman")
        prefs.notifications = options
        store.save(prefs)
        let center = MovingCenter()
        center.now = Date()
        center.access = access
        if refuseStarts { center.refuse = Set(PrayerName.allCases.map { "Time for \($0.rawValue)" }) }
        let controller = client(center)
        let app = AppController(store: store, notificationController: controller)
        app.loadTimetable()
        await controller.work?.value
        app.togglePanel()
        return (app, try XCTUnwrap(app.panel), controller, center, store)
    }

    func testReviewSwitchSignalsNoWorkingRemindersWhenEveryAddFails() async throws {
        let (app, panel, controller, center, _) = try await openSession(refuseStarts: true)
        defer { panel.close(); withExtendedLifetime(app) {} }
        panel.view.notifications.performClick(nil)
        await controller.work?.value
        XCTAssertTrue(center.pending.isEmpty)
        XCTAssertTrue(controller.status.hasPrefix("Could not schedule notifications:"))
        XCTAssertTrue(panel.view.notifications.accessibilityLabel()?.contains("Reminder error") == true)
        XCTAssertEqual(panel.view.notifications.accessibilityHelp(), controller.status)
        XCTAssertEqual(panel.view.notifications.accessibilityValue() as? Int, 1)
    }

    func testReviewPanelRestoresMostRecentSettingsSelection() async throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        var prefs = manual(.init(latitude: 31.95, longitude: 35.93), zone: "Asia/Amman")
        prefs.notifications = .init(beforePrayer: true, reminderMinutes: 31)
        store.save(prefs)
        let center = MovingCenter()
        center.now = Date()
        let controller = client(center)
        let timer = UpdateScheduler()
        let app = AppController(store: store, scheduler: timer, notificationController: controller)
        defer { timer.cancel() }
        app.loadTimetable()
        app.togglePanel()
        let panel = try XCTUnwrap(app.panel)
        defer { panel.close() }
        XCTAssertTrue(panel.isOpen)
        panel.view.notifications.performClick(nil) // Remembers advance only.
        await controller.work?.value
        prefs.notifications = .init(atPrayer: true, reminderMinutes: 31)
        app.apply(prefs)
        await controller.work?.value
        XCTAssertTrue(center.pending.values.allSatisfy { $0.content.title.hasPrefix("Time for ") })
        XCTAssertFalse(center.pending.isEmpty)
        prefs.notifications = .init(reminderMinutes: 31)
        app.apply(prefs)
        await controller.work?.value
        XCTAssertTrue(center.pending.isEmpty)
        panel.view.notifications.performClick(nil)
        await controller.work?.value
        XCTAssertEqual(store.loadPreferences()?.notifications, .init(atPrayer: true, reminderMinutes: 31))
        XCTAssertTrue(center.pending.values.allSatisfy { $0.content.title.hasPrefix("Time for ") })
    }

}

extension ReminderControllerTests {
    func testUnansweredPromptSurvivesRapidOffOnAndReportsPending() async throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        var prefs = manual(.init(latitude: 31.95, longitude: 35.93), zone: "Asia/Amman")
        prefs.notifications = .init()
        store.save(prefs)
        let center = MovingCenter()
        center.access = .notDetermined
        center.hold = .permission
        let entered = expectation(description: "First permission request suspended")
        center.onHold = { entered.fulfill() }
        let controller = client(center)
        let app = AppController(store: store, notificationController: controller)
        app.loadTimetable()
        app.togglePanel()
        let panel = try XCTUnwrap(app.panel)
        defer { panel.close() }
        panel.view.notifications.performClick(nil)
        await fulfillment(of: [entered], timeout: 3)
        await controller.work?.value
        XCTAssertTrue(panel.view.notifications.accessibilityLabel()?.contains("Awaiting permission") == true)
        let first = controller.permissionPrompt
        panel.view.notifications.performClick(nil)
        panel.view.notifications.performClick(nil)
        await controller.work?.value
        center.release()
        await first?.value
        await controller.permissionPrompt?.value
        await controller.work?.value
        XCTAssertEqual(center.calls.filter { $0 == .permission }.count, 1)
    }

    func testBlockedTravelAndPermissionRestorationOnActivationAndOpening() async throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        var prefs = Preferences()
        prefs.notifications = .init(atPrayer: true)
        store.save(prefs)
        let zone = TimeZone.current
        store.save(LocationFix(point: .init(latitude: 31.95, longitude: 35.93), acquiredAt: Date(),
                               timeZoneIdentifier: zone.identifier == "Europe/London" ? "Asia/Amman" : "Europe/London"))
        let timer = UpdateScheduler()
        let controller = client(MovingCenter())
        let app = AppController(store: store, scheduler: timer, notificationController: controller)
        defer { timer.cancel() }
        app.loadTimetable()
        var blocked = true
        app.location.accessIsBlocked = { blocked }
        let id = try XCTUnwrap(app.location.begin(in: zone))
        app.location.finish(id: id, failure: "Location permission denied.", permissionBlocked: true)
        app.togglePanel()
        let panel = try XCTUnwrap(app.panel)
        defer { panel.close() }
        await controller.work?.value
        XCTAssertEqual(app.lastTitle, "Prayer · Location needed")
        XCTAssertEqual(panel.view.state?.name, "Location needed")
        XCTAssertEqual(panel.view.state?.place.action, .allow)
        XCTAssertTrue(panel.view.notifications.accessibilityLabel()?.contains("Reminders paused") == true)
        XCTAssertEqual(panel.view.notifications.accessibilityValue() as? Int, 1)
        blocked = false
        app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        XCTAssertEqual(panel.view.state?.place.action, .retry)
        XCTAssertEqual(panel.view.state?.name, "Waiting for location")
        XCTAssertNotNil(timer.scheduledDate)
        for isBlocked in [true, false] {
            panel.close()
            blocked = isBlocked
            app.togglePanel()
            XCTAssertEqual(panel.view.state?.place.action, isBlocked ? .allow : .retry)
            XCTAssertEqual(app.lastTitle, "Prayer · " + (panel.view.state?.name ?? ""))
        }
    }
}

extension ReminderControllerTests {
    func testOpenSettingsShowsWhatSaveCommitsAfterPanelEdits() async throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        var prefs = manual(.init(latitude: 31.95, longitude: 35.93), zone: "Asia/Amman")
        prefs.notifications = .init()
        store.save(prefs)
        let controller = client(MovingCenter())
        let app = AppController(store: store, notificationController: controller)
        app.loadTimetable()
        app.perform(NSSelectorFromString("showSettings"))
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == "PrayBar Settings" && $0.isVisible })
        defer { window.close(); app.panel?.close() }
        let view = try XCTUnwrap((window.contentView as? NSHostingView<SettingsView>)?.rootView)
        let selection = view.form.notificationSelection
        XCTAssertFalse(selection.wrappedValue.isEnabled)
        app.togglePanel()
        let panel = try XCTUnwrap(app.panel)
        panel.view.notifications.performClick(nil)
        XCTAssertTrue(selection.wrappedValue.atPrayer, "Untouched form follows the panel")
        panel.view.notifications.performClick(nil)
        XCTAssertFalse(selection.wrappedValue.isEnabled, "An untouched form follows changes in either direction")
        panel.view.notifications.performClick(nil)
        selection.atPrayer.wrappedValue = false
        selection.atPrayer.wrappedValue = true
        selection.atPrayer.wrappedValue = false
        // The displayed choice is back at its initial value, but the user explicitly edited it.
        panel.view.notifications.performClick(nil)
        panel.view.notifications.performClick(nil)
        XCTAssertFalse(selection.wrappedValue.isEnabled)
        XCTAssertTrue(store.loadPreferences()?.notifications.isEnabled == true)
        XCTAssertNil(view.save(view.form.value, false))
        XCTAssertEqual(store.loadPreferences()?.notifications, selection.wrappedValue)
    }
}

extension ReminderControllerTests {
    func testBeginningQuitDismissesPanelWhileQueueReadIsOutstanding() async throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = PreferenceStore(defaults: defaults)
        store.save(manual(.init(latitude: 31.95, longitude: 35.93), zone: "Asia/Amman"))
        let center = MovingCenter()
        center.hold = .read
        let entered = expectation(description: "Queue read is still in flight at Quit")
        center.onHold = { entered.fulfill() }
        let controller = client(center)
        let app = AppController(store: store, notificationController: controller)
        app.loadTimetable()
        app.togglePanel()
        let panel = try XCTUnwrap(app.panel)
        defer { panel.close() }
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertTrue(panel.isOpen)
        XCTAssertEqual(app.applicationShouldTerminate(NSApp), .terminateLater)
        XCTAssertFalse(panel.isOpen)
        XCTAssertTrue(panel.monitors.isEmpty)
        XCTAssertTrue(panel.observers.isEmpty)
        center.release()
        await controller.work?.value
    }
}

extension ReminderControllerTests {
    func testReenableSupersedesStalledPreflightWithoutPanel() async throws {
        let center = MovingCenter()
        center.access = .notDetermined
        let controller = client(center)
        let enabled = NotificationPreferences(atPrayer: true)
        let disabled = NotificationPreferences()
        let firstStarted = expectation(description: "Original permission authorization read suspended")
        center.hold = .authorization
        center.onHold = { firstStarted.fulfill() }
        controller.requestPermission {}
        let first = controller.permissionPrompt
        await fulfillment(of: [firstStarted], timeout: 3)
        controller.update(snapshot: nil, inputs: nil, preferences: disabled)
        await controller.work?.value

        controller.update(snapshot: nil, inputs: nil, preferences: enabled)
        controller.requestPermission {}
        if controller.permissionPrompt != first { await controller.permissionPrompt?.value }
        await controller.work?.value
        XCTAssertEqual(center.calls.filter { $0 == .permission }.count, 1, "The new enable must be able to reach the system independently")
        center.release()
        await first?.value
        await controller.permissionPrompt?.value
        XCTAssertEqual(center.calls.filter { $0 == .permission }.count, 1)
    }
}

extension ReminderControllerTests {
    func testOnSwitchAlwaysDisablesUndeterminedPermission() async throws {
        let (app, panel, service, center, store) = try await openSession(options: .init(atPrayer: true), access: .notDetermined)
        defer { panel.close(); withExtendedLifetime(app) {} }
        XCTAssertEqual(panel.view.notifications.accessibilityValue() as? Int, 1)
        XCTAssertFalse(panel.view.state!.notifications.detail.contains("Activate"))
        panel.view.notifications.performClick(nil)
        await service.permissionPrompt?.value
        await service.work?.value
        XCTAssertFalse(try XCTUnwrap(store.loadPreferences()).notifications.isEnabled)
        XCTAssertFalse(center.calls.contains(.permission))
        XCTAssertTrue(center.pending.isEmpty)
    }

    func testReplacingPlanShowsChoiceWithoutObsoleteSuccessOrFailure() async throws {
        for failed in [false, true] {
            let (app, panel, service, center, store) = try await openSession(options: .init(atPrayer: true), refuseStarts: failed)
            defer { panel.close() }
            XCTAssertEqual(panel.view.state?.notifications.title, failed ? "Reminder error" : "Notifications")
            let entered = expectation(description: "Replacement queue read held")
            center.hold = .read
            center.onHold = { entered.fulfill() }
            var draft = try XCTUnwrap(store.loadPreferences())
            draft.notifications = .init(beforePrayer: true)
            app.apply(draft)
            await fulfillment(of: [entered], timeout: 3)
            XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
            XCTAssertNotEqual(panel.view.notifications.toolTip, "Prayer notifications are enabled.")
            XCTAssertFalse(center.pending.values.contains { $0.content.title.contains(" in ") })
            center.release()
            await service.work?.value
            XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
            XCTAssertFalse(center.pending.isEmpty)
        }
    }

    func testGrantKeepsPlainLabelBeforeAndAfterSettling() async throws {
        let (app, panel, service, center, _) = try await openSession(access: .notDetermined)
        defer { panel.close(); withExtendedLifetime(app) {} }
        let dialog = expectation(description: "Waiting for answer")
        center.hold = .permission
        center.onHold = { dialog.fulfill() }
        panel.view.notifications.performClick(nil)
        await fulfillment(of: [dialog], timeout: 3)
        await service.work?.value
        XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
        let read = expectation(description: "Reading new grant")
        center.hold = .authorization
        center.onHold = { read.fulfill() }
        center.release()
        await service.permissionPrompt?.value
        await fulfillment(of: [read], timeout: 3)
        XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
        center.release()
        await service.work?.value
        XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
    }

    func testHomeActivationsAndPanelOpenNeverReadLocationPermission() throws {
        let store = PreferenceStore(defaults: try XCTUnwrap(UserDefaults(suiteName: "PrayBarTests." + UUID().uuidString)))
        store.save(Preferences())
        store.save(LocationFix(point: .init(latitude: 31.95, longitude: 35.93), acquiredAt: Date(), timeZoneIdentifier: TimeZone.current.identifier))
        let app = AppController(store: store, notificationController: client(MovingCenter()))
        app.loadTimetable()
        var reads = 0
        app.location.accessIsBlocked = { reads += 1; return false }
        for _ in 0..<10 { app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification)) }
        app.togglePanel()
        defer { app.panel?.close() }
        XCTAssertEqual(reads, 0)
        XCTAssertNil(app.location.state.activeID)
    }
}
