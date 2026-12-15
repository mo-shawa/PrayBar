import AppKit
import SwiftUI
import BarKitTesting
import XCTest
@testable import PrayBarAppSupport
@testable import PrayBarCore

final class PanelReviewTests: XCTestCase {
    @MainActor func testTimetableDetailsFitsWithinSettings() throws {
        let model = TimetableDetailsModel()
        model.content.prayers = zip(PrayerName.allCases, ["05:09", "12:27", "15:48", "18:21", "19:38"]).map {
            .init(name: $0, time: $1, isNext: $0 == .asr)
        }
        model.content.notes = ["Automatic: 31.9500, 35.9300", "Time zone: Asia/Amman (system)", "Location updated.",
                               "Last reading: 1 Oct, 15:06", "Muslim World League · Standard Asr"]
        model.content.canRefresh = true
        let sheet = TimetableDetailsSheet(model: model, refresh: {}, confirm: { _ in }, website: {})
        let host = NSHostingView(rootView: sheet)
        let size = host.fittingSize
        XCTAssertLessThan(size.width, 560)
        XCTAssertLessThan(size.height, 660)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            host.layoutSubtreeIfNeeded()
            if let path = ProcessInfo.processInfo.environment["PRAYBAR_RENDER_DIR"] {
                let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: image)
                let png = try XCTUnwrap(image.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("praybar-details-\(name).png"))
            }
        }
        model.content.notes.append(String(repeating: "A long diagnostic message. ", count: 60))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize, size)
        model.content.notes = ["Location updated."]
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.fittingSize, size)
        XCTAssertFalse(window.isVisible)
    }

    @MainActor func testTimetableFieldsHaveRoomForInkAndAppKitMargins() throws {
        let panel = openPanel(PanelFixture.normal.state())
        defer { panel.close() }
        for fixture in PanelFixture.allCases {
            var state = fixture.state()
            if state.stop == .sunrise { state.countdown = "Fajr ends in 11 hr 59 min" }
            panel.show(state)
            let views = try XCTUnwrap(panel.view.card.accessibilityChildren() as? [NSView])
            for row in views {
                let fields = (row as? NSTextField).map { [$0] } ?? row.subviews.compactMap { $0 as? NSTextField }
                for field in fields where !field.stringValue.isEmpty {
                    XCTAssertTrue(field.superview?.bounds.contains(field.frame) == true, "\(fixture) places \(field.stringValue) outside its row")
                    XCTAssertGreaterThanOrEqual(field.frame.width, field.intrinsicContentSize.width + 4,
                                                "\(fixture) clips \(field.stringValue)")
                }
            }
        }
    }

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

    @MainActor func testTimetableKeepsSixRowsAndOnlyOneCountdown() throws {
        let panel = openPanel(PanelFixture.normal.state())
        defer { panel.close() }
        let card = panel.view.card
        func values() throws -> [String] {
            let views = try XCTUnwrap(card.accessibilityChildren() as? [NSView])
            return try views.map { try XCTUnwrap($0.accessibilityValue() as? String) }
        }
        XCTAssertEqual(card.frame.height, 152)
        let rows = try XCTUnwrap(card.accessibilityChildren() as? [NSView])
        XCTAssertEqual(rows.map { $0.frame.minY }, [4, 28, 52, 76, 100, 124])
        XCTAssertEqual(try values().filter { $0.contains("next") }, ["Asr, 15:48, next, in 42 min"])
        var tick = PanelFixture.normal.state()
        tick.countdown = "in 41 min"
        panel.show(tick)
        XCTAssertEqual(try values()[3], "Asr, 15:48, next, in 41 min")
        panel.show(PanelFixture.sunrise.state())
        XCTAssertEqual(try values().filter { $0.contains("next") }, ["Sunrise, 06:24, next, Fajr ends in 30 min"])
        panel.show(PanelFixture.tomorrow.state())
        XCTAssertEqual(try values().first, "Fajr, 05:10, next, in 9 hr 10 min")
        XCTAssertEqual(try values()[1], "Sunrise, Fajr ends, 06:31")
        let updated = try XCTUnwrap(card.accessibilityChildren() as? [NSView])
        XCTAssertTrue(rows.elementsEqual(updated, by: { $0 === $1 }))
    }

    @MainActor func testMissingAndCrossMidnightTimesStayLegibleOnRecovery() throws {
        let panel = openPanel(PanelFixture.unavailable.state())
        defer { panel.close() }
        let card = panel.view.card
        let unavailableHeight = try XCTUnwrap(panel.bar.panel).frame.height
        XCTAssertEqual(card.accessibilityChildren()?.count, 1)
        panel.show(PanelFixture.nextUnavailable.state())
        XCTAssertEqual(card.accessibilityChildren()?.count, 7)
        XCTAssertGreaterThan(try XCTUnwrap(panel.bar.panel).frame.height, unavailableHeight)
        panel.show(PanelFixture.missingSunrise.state())
        let rows = try XCTUnwrap(card.accessibilityChildren() as? [NSView])
        XCTAssertEqual(rows.count, 6)
        XCTAssertEqual(rows[1].accessibilityValue() as? String, "Sunrise, Fajr ends, unavailable")
        let late = PanelFixture.previousEvening.state()
        panel.show(late)
        let date = try XCTUnwrap(late.otherDates[5])
        XCTAssertTrue(rows[5].toolTip?.contains("00:30, " + date) == true)
        panel.show(PanelFixture.unavailable.state())
        XCTAssertEqual(panel.bar.panel?.frame.height, unavailableHeight)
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
        let defaults = BarMemoryDefaults()
        defaults.set(try JSONEncoder().encode(NotificationPreferences(reminderMinutes: 31)), forKey: "lastEnabledNotifications.v1")
        var off = NotificationPreferences(reminderMinutes: 7)
        PreferenceStore(defaults: defaults).toggleNotifications(in: &off)
        XCTAssertEqual(off, NotificationPreferences(atPrayer: true, reminderMinutes: 7))
    }
}
