import AppKit
import XCTest
import BarKit
import BarKitTesting
@testable import PrayBarAppSupport
@testable import PrayBarCore

/// PrayBar's panel against the family's rules, its keyboard, and review renders. Every panel is BarKit's
/// real controller on a simulated display: nothing goes on screen and no action reaches the system.
final class PanelFamilyTests: XCTestCase {
    @MainActor private func page(_ state: PanelState) -> PrayerPage {
        let page = PrayerPage(actions: PanelActions())
        page.show(state, animated: false)
        return page
    }

    /// A state with `notifications` swapped in, so both extra rows can show at once.
    private func state(_ fixture: PanelFixture, notifications: PanelNotifications) -> PanelState {
        let s = fixture.state()
        return PanelState(heading: s.heading, date: s.date, name: s.name, countdown: s.countdown, clock: s.clock, stop: s.stop,
                          times: s.times, otherDates: s.otherDates, progress: s.progress, place: s.place, notifications: notifications)
    }

    @MainActor func testEveryStatePassesTheFamilyChecks() {
        for fixture in PanelFixture.allCases {
            let value = fixture.state()
            XCTAssertEqual(BarFamilyChecks.run { self.page(value).column }, [], fixture.rawValue)
            XCTAssertEqual(BarFamilyChecks.keyboardUnreachable(in: page(value).column), [], fixture.rawValue)
        }
    }

    @MainActor func testEachRowHasOneActionAndExtraRowsShowOnlyWhenNeeded() {
        let normal = page(PanelFixture.normal.state())
        XCTAssertTrue(normal.retry.isHidden)
        XCTAssertTrue(normal.notificationSettings.isHidden)
        XCTAssertEqual(normal.location.accessibilityValue() as? String, "Refresh")
        let blocked = page(state(.deniedNoLocation, notifications: .denied))
        XCTAssertFalse(blocked.retry.isHidden)
        XCTAssertFalse(blocked.notificationSettings.isHidden)
        XCTAssertEqual(blocked.location.accessibilityValue() as? String, "Settings…")
        XCTAssertEqual(blocked.notifications.text, "Notifications Blocked")
        XCTAssertEqual(page(PanelFixture.travelLookup.state()).location.isEnabled, false, "Nothing to do while locating")
        XCTAssertEqual(page(PanelFixture.mosquePaused.state()).location.accessibilityValue() as? String, "Use Here")
        XCTAssertEqual(page(PanelFixture.matched.state()).header.titleField.stringValue, "Mosque Times")
    }

    @MainActor func testKeyboardReachesEveryActionInReadingOrder() throws {
        var actions: [String] = []
        let panel = openPanel(state(.deniedNoLocation, notifications: .denied)) { actions.append($0) }
        defer { panel.close() }
        let window = try XCTUnwrap(panel.bar.panel)
        let page = panel.view
        func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                       windowNumber: window.windowNumber, context: nil, characters: text,
                                                       charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            if flags.contains(.command) { XCTAssertTrue(window.performKeyEquivalent(with: event)) } else { window.sendEvent(event) }
        }
        let order: [BarRow] = [page.location, page.retry, page.notifications, page.notificationSettings, page.settings, page.quit]
        func focused() -> BarRow? { order.first { $0.showsBarFocus } }
        try key(48, "\t")
        XCTAssertTrue(focused() === page.location)
        for row in order.dropFirst() {
            try key(125, "")
            XCTAssertTrue(focused() === row)
        }
        try key(125, "")
        XCTAssertTrue(focused() === page.location, "Down from the last row wraps to the first")
        try key(48, "\t", .shift)
        XCTAssertTrue(focused() === page.quit)
        for (code, text) in [(UInt16(126), ""), (126, ""), (126, "")] { try key(code, text) }
        XCTAssertTrue(focused() === page.notifications)
        try key(49, " ")
        try key(125, "")
        try key(36, "\r")
        try key(126, "")
        try key(126, "")
        try key(36, "\r")
        try key(126, "")
        try key(49, " ")
        try key(43, ",", .command)
        try key(12, "q", .command)
        XCTAssertEqual(actions, ["toggle", "notification settings", "retry", "location", "settings", "quit"])
        try key(53, "\u{1b}")
        XCTAssertFalse(panel.isOpen)
        XCTAssertEqual(panel.bar.lastCloseReason, .escape)
    }

    @MainActor func testAStateChangeWhileOpenAddsTheRowAndGrowsThePanel() throws {
        let panel = openPanel(PanelFixture.normal.state())
        defer { panel.close() }
        let before = try XCTUnwrap(panel.bar.panel?.frame)
        panel.show(PanelFixture.notificationsDenied.state())
        let after = try XCTUnwrap(panel.bar.panel?.frame)
        XCTAssertFalse(panel.view.notificationSettings.isHidden)
        XCTAssertEqual(after.height - before.height, BarMetrics.rowHeight)
        XCTAssertEqual(after.maxY, before.maxY, "The top stays under the menu bar")
        panel.show(PanelFixture.normal.state())
        XCTAssertEqual(panel.bar.panel?.frame, before)
    }

    @MainActor func testClosingReleasesThePage() {
        let panel = openPanel(PanelFixture.normal.state())
        XCTAssertNotNil(panel.state)
        panel.close()
        XCTAssertNil(panel.page)
        XCTAssertNil(panel.bar.panel)
    }

    /// Writes light and dark PNGs of every state the panel can be in, for review beside the family's.
    /// Run with PRAYBAR_RENDER_DIR set to a folder; skipped otherwise.
    @MainActor func testReviewRenders() throws {
        guard let path = ProcessInfo.processInfo.environment["PRAYBAR_RENDER_DIR"] else {
            throw XCTSkip("Set PRAYBAR_RENDER_DIR to a folder to write the review renders")
        }
        let states: [(String, PanelState)] = [
            ("main", PanelFixture.normal.state()),
            ("sunrise", PanelFixture.sunrise.state()),
            ("tomorrow", PanelFixture.tomorrow.state()),
            ("late-isha", PanelFixture.previousEvening.state()),
            ("mosque", PanelFixture.matched.state()),
            ("mosque-paused", PanelFixture.mosquePaused.state()),
            ("manual-long", PanelFixture.veryLongManual.state()),
            ("location-failed", PanelFixture.lookupFailed.state()),
            ("location-blocked", PanelFixture.denied.state()),
            ("locating", PanelFixture.travelLookup.state()),
            ("no-location", state(.deniedNoLocation, notifications: .denied)),
            ("notifications-on", PanelFixture.notificationsOn.state()),
            ("notifications-blocked", PanelFixture.notificationsDenied.state()),
            ("reminder-error", PanelFixture.reminderError.state()),
            ("check-settings", PanelFixture.invalid.state())
        ]
        let folder = URL(fileURLWithPath: path)
        for (name, value) in states {
            if case .failure(let failure) = BarSnapshot.write(page(value).column, name: "praybar-\(name)", to: folder) {
                XCTFail("\(name): \(failure)")
            }
        }
    }
}
