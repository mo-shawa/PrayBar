import AppKit
import XCTest
@testable import PrayBarAppSupport
@testable import PrayBarCore

final class PanelReviewTests: XCTestCase {
    func testDateLineHeaderAndLateIshaUseDisplayedCivilDates() throws {
        for (fixture, noon) in [(PanelFixture.apia, "12:16"), (.kiritimati, "12:19")] {
            let state = fixture.state()
            XCTAssertEqual(state.name, "Dhuhr")
            XCTAssertEqual(state.date, "Mon 30 Nov")
            XCTAssertEqual(state.clock, noon)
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

    @MainActor func testLongNameExposesFullTextAndKeepsTheActionShowing() {
        let state = PanelFixture.veryLongManual.state()
        let name = state.place.title
        let panel = openPanel(state)
        defer { panel.close() }
        let row = panel.view.location
        XCTAssertTrue(row.toolTip?.contains(name) == true)
        XCTAssertTrue(row.accessibilityLabel()?.contains(name) == true)
        // The row's title is cut short, not the action it names.
        XCTAssertEqual(row.accessibilityValue() as? String, "Edit")
        // The blocked saved-place label can overflow too, including when there is no failed-lookup message.
        let blocked = PanelFixture.denied.state()
        panel.show(blocked)
        XCTAssertTrue(row.toolTip?.contains(blocked.place.title + blocked.place.detail) == true)
    }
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
