import AppKit
import XCTest
@testable import PrayBarAppSupport
@testable import PrayBarCore

final class PanelReviewTests: XCTestCase {
    func testDateLineHeaderAndLateIshaUseDisplayedCivilDates() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-29T18:00:00Z"))
        for (name, latitude, longitude) in [("Pacific/Apia", -13.8333, -171.75), ("Pacific/Kiritimati", 1.87, -157.43)] {
            let zone = try XCTUnwrap(TimeZone(identifier: name))
            let inputs = ScheduleInputs(point: .init(latitude: latitude, longitude: longitude), timeZone: zone,
                                        method: .muslimWorldLeague, asr: .standard)
            let snapshot = ScheduleCache().snapshot(at: now, inputs: inputs)
            let formatter = DateFormatter()
            formatter.timeZone = zone
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE d MMM"
            let next = try XCTUnwrap(snapshot.upcomingStop(at: now))
            let state = PanelState.make(snapshot: snapshot, next: next, now: now, zone: zone, place: PanelFixture.normal.state().place,
                                        notifications: .off, clock: { _ in "" }, date: formatter.string(from:))
            XCTAssertEqual(state.name, "Dhuhr")
            XCTAssertEqual(state.date, "Mon 30 Nov", name)
        }
        let late = PanelFixture.previousEvening.state()
        XCTAssertEqual(late.date, "Yesterday · Wed 30 Sep")
        XCTAssertEqual(late.times.last, "00:30⁺¹")
        XCTAssertEqual(late.clock, late.times.last)
    }

    func testProgressInterpolatesAcrossMissingSunriseAndFinishesAfterIsha() throws {
        let day = Date(timeIntervalSince1970: 0)
        let table = try XCTUnwrap(DaySchedule(day: day, prayers: PrayerName.allCases.enumerated().map { index, name in
            PrayerEntry(name: name, time: day.addingTimeInterval(Double(index + 1) * 3600))
        }))
        let next = UpcomingStop(stop: .prayer(.dhuhr), time: table.prayers[1].time, timetable: table)
        XCTAssertEqual(PanelState.progress(to: next, now: day.addingTimeInterval(5400)), 0.2, accuracy: 1e-9)
        XCTAssertEqual(PanelFixture.nextUnavailable.state().progress, 1)
        XCTAssertEqual(PanelFixture.unavailable.state().progress, 0)
    }

    @MainActor func testPanelDismissalReleasesObserversAndContent() async throws {
        _ = NSApplication.shared
        let panel = PanelController(button: nil)
        defer { panel.close() }
        let cases: [(NotificationCenter, Notification.Name, NSObject)] = [
            (.default, NSApplication.didResignActiveNotification, NSApp),
            (.default, NSWindow.didResignKeyNotification, panel.window),
            (.default, NSApplication.didChangeScreenParametersNotification, NSApp),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.shared)
        ]
        for (center, event, source) in cases {
            panel.open(PanelFixture.normal.state())
            XCTAssertFalse(panel.monitors.isEmpty)
            XCTAssertFalse(panel.observers.isEmpty)
            center.post(name: event, object: source)
            XCTAssertFalse(panel.isOpen)
            XCTAssertTrue(panel.monitors.isEmpty)
            XCTAssertTrue(panel.observers.isEmpty)
            let deadline = ContinuousClock.now + .seconds(2)
            while panel.window.contentView != nil && ContinuousClock.now < deadline {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertNil(panel.window.contentView)
            panel.close()
        }
    }

    @MainActor func testLongNameExposesFullTextAndReservesActionSlot() {
        let view = PanelView()
        let name = "San Pedro de Atacama, Antofagasta Region"
        let prefs: Preferences = {
            var prefs = Preferences()
            prefs.locationMode = .manual
            prefs.manualPoint = .init(latitude: -22.9, longitude: -68.2)
            prefs.locationLabel = name
            return prefs
        }()
        let place = PanelPlace.make(preferences: prefs, location: .init(cache: nil), blocked: false,
                                    zone: .current, mosque: .calculated, clock: { _ in "" })
        let state = PanelState.make(snapshot: nil, next: nil, now: Date(), zone: .current, place: place, notifications: .off,
                                    clock: { _ in "" }, date: { _ in "" })
        view.show(state)
        XCTAssertTrue(view.location.toolTip?.contains(name) == true)
        XCTAssertTrue(view.location.accessibilityLabel()?.contains(name) == true)
        XCTAssertLessThan(view.location.text.frame.maxX, view.location.hint.frame.minX)
        XCTAssertGreaterThan((name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width, view.location.text.bounds.width)
        for action in ["Edit", "Settings…", "Try Again", "Use Here"] {
            XCTAssertLessThan((action as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)]).width,
                              view.location.hint.bounds.width)
        }
        // The blocked saved-place label can overflow too, including when there is no failed-lookup message.
        let blocked = PanelFixture.denied.state()
        view.show(blocked)
        XCTAssertTrue(view.location.toolTip?.contains(blocked.place.title + blocked.place.detail) == true)
    }
}

extension PanelReviewTests {
    func testDisabledLegacySelectionDefaultsToStartAndKeepsCurrentLeadTime() throws {
        let name = "PrayBarTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(try JSONEncoder().encode(NotificationPreferences(reminderMinutes: 31)), forKey: "lastEnabledNotifications.v1")
        var off = NotificationPreferences(reminderMinutes: 7)
        PreferenceStore(defaults: defaults).toggleNotifications(in: &off)
        XCTAssertEqual(off, NotificationPreferences(atPrayer: true, reminderMinutes: 7))
    }
}

extension PanelReviewTests {
    @MainActor func testClosingPanelIgnoresKeyboardAndAccessibility() async throws {
        _ = NSApplication.shared
        let panel = PanelController(button: nil)
        panel.open(PanelFixture.normal.state())
        XCTAssertTrue(panel.isOpen)
        defer { panel.close() }
        var count = 0
        panel.view.notifications.invoke = { count += 1 }
        panel.window.makeFirstResponder(panel.view.notifications)
        panel.close()
        XCTAssertFalse(panel.isOpen)
        XCTAssertTrue(panel.monitors.isEmpty)
        XCTAssertTrue(panel.observers.isEmpty)
        guard panel.window.isVisible else { throw XCTSkip("Reduce Motion removed the fade") }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: panel.window.windowNumber, context: nil,
                                                   characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        panel.window.sendEvent(event)
        XCTAssertFalse(panel.view.notifications.accessibilityPerformPress())
        XCTAssertEqual(count, 0)
        let oldFade = try XCTUnwrap(panel.pendingDismissal)
        panel.open(PanelFixture.normal.state())
        panel.close()
        oldFade.perform()
        XCTAssertNotNil(panel.window.contentView, "An earlier completion cannot detach the second fade")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(panel.window.isVisible)
        XCTAssertNil(panel.window.contentView)
    }
}

extension PanelReviewTests {
    @MainActor func testForegroundNotificationUsesItsNamedApplication() throws {
        _ = NSApplication.shared
        let panel = PanelController(button: nil)
        panel.open(PanelFixture.normal.state())
        defer { panel.close() }
        let workspace = NSWorkspace.shared
        let foreign = try XCTUnwrap(workspace.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" })
        for app in [NSRunningApplication.current, foreign] {
            workspace.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: workspace,
                                              userInfo: [NSWorkspace.applicationUserInfoKey: app])
            XCTAssertEqual(panel.isOpen, app == .current)
        }
    }
}
