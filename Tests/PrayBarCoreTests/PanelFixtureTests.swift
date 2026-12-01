import AppKit
import XCTest
@testable import PrayBarAppSupport
@testable import PrayBarCore

enum PanelFixture: String, CaseIterable {
    case normal, sunrise, tomorrow, waiting, lookupFailed, denied, deniedAfterTravel, manual, notificationsOn, notificationsDenied
    case previousEvening, nextUnavailable
    case matched, mosquePaused, longManual, longSaved, locating, noLocation, unavailable, invalid, refreshing

    func state() -> PanelState {
        let zone = TimeZone(identifier: "Asia/Amman")!
        let day = ISO8601DateFormatter().date(from: "2026-10-01T00:00:00+03:00")!
        var prefs = Preferences()
        let tomorrow = day.addingTimeInterval(86400)
        let fixZone = self == .waiting || self == .deniedAfterTravel ? "Europe/London" : zone.identifier
        let fix = LocationFix(point: .init(latitude: 31.95, longitude: 35.93), acquiredAt: day.addingTimeInterval(13 * 3600 + 120),
                              timeZoneIdentifier: fixZone)
        var location = LocationRequestState(cache: [.noLocation, .locating].contains(self) ? nil : fix)
        var mosque = MosqueTimetable.calculated
        var blocked = false
        var notifications = PanelNotifications.off
        var nowMinutes = 906
        var placeZone = zone
        switch self {
        case .sunrise: nowMinutes = 354
        case .tomorrow, .nextUnavailable: nowMinutes = 1200
        case .previousEvening: nowMinutes = 5
        case .matched: mosque = .matched
        case .mosquePaused: mosque = .paused(home: "Amman"); placeZone = TimeZone(identifier: "Europe/London")!
        case .lookupFailed, .longSaved:
            if self == .longSaved { placeZone = TimeZone(identifier: "America/Argentina/ComodRivadavia")! }
            location = LocationRequestState(cache: .init(point: fix.point, acquiredAt: fix.acquiredAt, timeZoneIdentifier: placeZone.identifier))
            let id = location.begin()!
            _ = location.finish(id: id, fix: nil, failure: "Location lookup failed.")
        case .denied, .deniedAfterTravel:
            let id = location.begin()!
            _ = location.finish(id: id, fix: nil, failure: "Location permission denied.")
            blocked = true
        case .manual, .longManual:
            prefs.locationMode = .manual
            prefs.manualPoint = fix.point
            prefs.manualTimeZone = zone.identifier
            prefs.locationLabel = self == .manual ? "Thiruvananthapuram" : "San Pedro de Atacama"
        case .notificationsOn: notifications = .on
        case .notificationsDenied: notifications = .denied
        case .invalid: prefs.locationMode = .manual
        case .locating, .refreshing: _ = location.begin()
        default: break
        }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = zone
        clock.dateFormat = "HH:mm"
        let date = DateFormatter()
        date.locale = clock.locale
        date.timeZone = zone
        date.dateFormat = "EEE d MMM"
        func schedule(_ day: Date, minutes: [Int]) -> DaySchedule {
            let times = minutes.map { day.addingTimeInterval(TimeInterval($0 * 60)) }
            return DaySchedule(day: day, prayers: zip(PrayerName.allCases, [0, 2, 3, 4, 5]).map {
                PrayerEntry(name: $0, time: times[$1])
            }, sunrise: times[1])!
        }
        let now = day.addingTimeInterval(TimeInterval(nowMinutes * 60))
        let hasTimes = ![.waiting, .deniedAfterTravel, .noLocation, .locating, .unavailable, .invalid].contains(self)
        let minutes = self == .matched ? [309, 384, 746, 949, 1108, 1183] : [309, self == .sunrise ? 384 : 390, 747, 948, 1101, 1178]
        let previous = self == .previousEvening ? schedule(day.addingTimeInterval(-86400), minutes: [309, 390, 747, 948, 1380, 1470]) : nil
        let snapshot = ScheduleSnapshot(previous: previous, today: hasTimes ? schedule(day, minutes: minutes) : nil,
                                        tomorrow: hasTimes && self != .nextUnavailable ? schedule(tomorrow, minutes: [310, 391, 747, 947, 1100, 1176]) : nil, rollover: tomorrow)
        let place = PanelPlace.make(preferences: prefs, location: location, blocked: blocked, zone: placeZone,
                                    mosque: mosque, clock: clock.string(from:))
        return PanelState.make(snapshot: snapshot, next: snapshot.upcomingStop(at: now), now: now, place: place,
                               notifications: notifications, mosque: mosque, waiting: location.needsConfirmation(in: placeZone) && self != .mosquePaused,
                               clock: clock.string(from:), date: date.string(from:))
    }
}

final class PanelFixtureTests: XCTestCase {
    func testEveryFixtureHasSixSlotsAndAnActionForItsState() {
        for fixture in PanelFixture.allCases {
            let value = fixture.state()
            XCTAssertEqual(value.times.count, 6, fixture.rawValue)
            XCTAssertEqual(value.heading, fixture == .matched ? "Mosque times" : "Prayer times")
            switch fixture {
            case .previousEvening: XCTAssertEqual(value.date, "Yesterday · Wed 30 Sep"); XCTAssertEqual(value.name, "Isha")
            case .nextUnavailable: XCTAssertEqual(value.name, "Next unavailable"); XCTAssertFalse(value.times.contains("—"))
            case .normal: XCTAssertEqual(value.countdown, "in 42 min")
            case .sunrise: XCTAssertEqual(value.countdown, "in 30 min · Fajr ends")
            case .tomorrow: XCTAssertEqual(value.date, "Tomorrow · Fri 2 Oct"); XCTAssertEqual(value.name, "Fajr")
            case .waiting, .deniedAfterTravel:
                XCTAssertEqual(value.name, "Waiting for location"); XCTAssertEqual(value.times, Array(repeating: "—", count: 6))
            case .lookupFailed: XCTAssertEqual(value.place.title + value.place.detail, "Saved Amman · 13:02")
            case .denied: XCTAssertEqual(value.place.action, .allow); XCTAssertNotNil(value.stop)
            case .manual, .longManual: XCTAssertEqual(value.place.action, .edit); XCTAssertEqual(value.place.detail, " · manual")
            case .notificationsOn: XCTAssertEqual(value.notifications, .on)
            case .notificationsDenied: XCTAssertEqual(value.notifications, .denied)
            case .matched: XCTAssertEqual(value.heading, "Mosque times")
            case .mosquePaused: XCTAssertEqual(value.place.action, .useHere); XCTAssertEqual(value.place.title, "London")
            case .longSaved: XCTAssertEqual(value.place.action, .retry)
            case .locating: XCTAssertEqual(value.name, "Locating…")
            case .noLocation: XCTAssertEqual(value.name, "Location needed")
            case .unavailable: XCTAssertEqual(value.name, "Times unavailable")
            case .invalid: XCTAssertEqual(value.place.title, "Check settings")
            case .refreshing: XCTAssertEqual(value.place.action, .waiting); XCTAssertNotNil(value.stop)
            }
        }
    }

    @MainActor func testAnchorsAtNotchedAndExternalDisplayEdges() {
        for visible in [NSRect(x: 0, y: 0, width: 1512, height: 944), NSRect(x: -2560, y: 200, width: 2560, height: 1415)] {
            for x in [visible.minX, visible.midX, visible.maxX] {
                let frame = PanelController.frame(center: x, visible: visible)
                XCTAssertEqual(frame.size, NSSize(width: 304, height: 312))
                XCTAssertEqual(frame.maxY, visible.maxY - 1)
                XCTAssertGreaterThanOrEqual(frame.minX, visible.minX + 8)
                XCTAssertLessThanOrEqual(frame.maxX, visible.maxX - 8)
                if x == visible.midX { XCTAssertEqual(frame.midX, x) }
            }
        }
    }

    func testMasterToggleRestoresTheSameRemindersAfterRelaunch() {
        let name = "PrayBarTests.\(UUID())"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        for (start, advance) in [(true, true), (true, false), (false, true)] {
            var options = NotificationPreferences(atPrayer: start, beforePrayer: advance, reminderMinutes: 31)
            PreferenceStore(defaults: defaults).toggleNotifications(in: &options)
            XCTAssertFalse(options.isEnabled)
            PreferenceStore(defaults: defaults).toggleNotifications(in: &options)
            XCTAssertEqual(options, .init(atPrayer: start, beforePrayer: advance, reminderMinutes: 31))
        }
    }
}
