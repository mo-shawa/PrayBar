import AppKit
import SwiftUI
import CoreLocation
import UserNotifications
import BarKitTesting
import XCTest
@testable import PrayBarAppSupport
@testable import PrayBarCore

extension PanelReminderTests {
    private func openSession(options: NotificationPreferences = .init(), access: UNAuthorizationStatus = .authorized,
                             refuseStarts: Bool = false) async throws -> (AppController, PrayerPanel, NotificationController, MovingCenter, PreferenceStore) {
        let defaults = BarMemoryDefaults()
        let store = PreferenceStore(defaults: defaults)
        var prefs = manual(.init(latitude: 31.95, longitude: 35.93), zone: "Asia/Amman")
        prefs.notifications = options
        store.save(prefs)
        let center = MovingCenter()
        center.now = Date()
        center.access = access
        if refuseStarts { center.refuse = Set(PrayerName.allCases.map { "Time for \($0.rawValue)" }) }
        let controller = client(center)
        let timer = UpdateScheduler()
        let app = AppController(store: store, notifications: controller, locationRetry: timer).offscreen()
        addTeardownBlock { @MainActor in
            app.panel?.close()
            timer.cancel()
        }
        app.loadTimetable()
        await controller.work?.value
        app.togglePanel()
        return (app, try XCTUnwrap(app.panel), controller, center, store)
    }

    func testReviewSwitchSignalsNoWorkingRemindersWhenEveryAddFails() async throws {
        let (_, panel, controller, center, _) = try await openSession(refuseStarts: true)
        panel.view.notifications.performClick(nil)
        await controller.work?.value
        XCTAssertTrue(center.queued.isEmpty)
        XCTAssertTrue(controller.status.hasPrefix("Some reminders could not be scheduled"))
        XCTAssertTrue(panel.view.notifications.accessibilityLabel()?.contains("Reminder Error") == true)
        XCTAssertEqual(panel.view.notifications.accessibilityHelp(), controller.status)
        XCTAssertEqual(panel.view.notifications.accessibilityValue() as? Bool, true)
    }

    func testReviewPanelRestoresMostRecentSettingsSelection() async throws {
        let (app, panel, controller, center, store) = try await openSession(options: .init(beforePrayer: true, reminderMinutes: 31))
        var prefs = try XCTUnwrap(store.loadPreferences())
        XCTAssertTrue(panel.isOpen)
        panel.view.notifications.performClick(nil) // Remembers advance only.
        await controller.work?.value
        prefs.notifications = .init(atPrayer: true, reminderMinutes: 31)
        app.apply(prefs)
        await controller.work?.value
        XCTAssertTrue(center.queued.values.allSatisfy { $0.content.title.hasPrefix("Time for ") })
        XCTAssertFalse(center.queued.isEmpty)
        prefs.notifications = .init(reminderMinutes: 31)
        app.apply(prefs)
        await controller.work?.value
        XCTAssertTrue(center.queued.isEmpty)
        panel.view.notifications.performClick(nil)
        await controller.work?.value
        XCTAssertEqual(store.loadPreferences()?.notifications, .init(atPrayer: true, reminderMinutes: 31))
        XCTAssertTrue(center.queued.values.allSatisfy { $0.content.title.hasPrefix("Time for ") })
    }

    func testRapidOffOnFinishesPendingPermissionAndSchedulesCurrentSelection() async throws {
        let (_, panel, controller, center, _) = try await openSession(access: .notDetermined)
        center.hold = .permission
        let entered = expectation(description: "First permission request suspended")
        center.onHold = { entered.fulfill() }
        panel.view.notifications.performClick(nil)
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
        panel.view.notifications.performClick(nil)
        panel.view.notifications.performClick(nil)
        center.release()
        await controller.work?.value
        XCTAssertEqual(center.calls.filter { $0 == .permission }.count, 1)
        XCTAssertFalse(center.queued.isEmpty)
    }

    func testBlockedTravelAndPermissionRestorationOnActivationAndOpening() async throws {
        let defaults = BarMemoryDefaults()
        let store = PreferenceStore(defaults: defaults)
        var prefs = Preferences()
        prefs.notifications = .init(atPrayer: true)
        store.save(prefs)
        let zone = TimeZone.current
        store.save(LocationFix(point: .init(latitude: 31.95, longitude: 35.93), acquiredAt: Date(),
                               timeZoneIdentifier: zone.identifier == "Europe/London" ? "Asia/Amman" : "Europe/London"))
        let timer = UpdateScheduler()
        let controller = client(MovingCenter())
        let app = AppController(store: store, notifications: controller, locationRetry: timer).offscreen()
        defer { timer.cancel() }
        app.loadTimetable()
        var blocked = true
        app.location.accessIsBlocked = { blocked }
        let id = try XCTUnwrap(app.location.beginLookup(in: zone))
        app.location.receive(CLError(.denied), for: id)
        app.togglePanel()
        let panel = try XCTUnwrap(app.panel)
        defer { panel.close() }
        await controller.work?.value
        XCTAssertEqual(app.lastTitle, "Prayer · Location needed")
        XCTAssertEqual(panel.view.state?.name, "Location needed")
        XCTAssertEqual(panel.view.state?.place.action, .allow)
        XCTAssertTrue(panel.view.notifications.accessibilityLabel()?.contains("Reminders Paused") == true)
        XCTAssertEqual(panel.view.notifications.accessibilityValue() as? Bool, true)
        blocked = false
        app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
        XCTAssertEqual(panel.view.state?.place.action, .retry)
        XCTAssertEqual(panel.view.state?.name, "Waiting for location")
        XCTAssertNotNil(timer.scheduledDate)
        for isBlocked in [true, false] {
            panel.close()
            let attempt = try XCTUnwrap(app.location.beginLookup(in: zone))
            app.location.receive(CLError(.denied), for: attempt)
            blocked = isBlocked
            app.togglePanel()
            XCTAssertEqual(panel.view.state?.place.action, isBlocked ? .allow : .retry)
            XCTAssertEqual(app.lastTitle, "Prayer · " + (panel.view.state?.name ?? ""))
        }
    }
    func testTimetableDetailsShowsSavedTimesWithoutSavingOrDiscardingDraft() async throws {
        let (app, panel, _, _, store) = try await openSession()
        panel.close()
        app.perform(NSSelectorFromString("showSettings"))
        let window = try XCTUnwrap(app.settingsWindow)
        defer { window.close() }
        let view = try XCTUnwrap((window.contentView as? NSHostingView<SettingsView>)?.rootView)
        let saved = store.loadPreferences()
        view.form.value.locationLabel = "Unsaved draft"
        app.showDetails()
        XCTAssertTrue(view.details.isPresented)
        XCTAssertEqual(view.details.content.prayers.map(\.name), PrayerName.allCases)
        XCTAssertTrue(view.details.content.prayers.allSatisfy { $0.time != "—" })
        XCTAssertTrue(view.details.content.notes.contains { $0.contains("Asia/Amman") })
        XCTAssertFalse(view.details.content.canRefresh)
        XCTAssertNil(view.details.content.confirmation)
        view.details.isPresented = false
        XCTAssertTrue(app.settingsWindow === window)
        XCTAssertEqual(view.form.value.locationLabel, "Unsaved draft")
        XCTAssertEqual(store.loadPreferences(), saved)
    }

    func testOpenSettingsShowsWhatSaveCommitsAfterPanelEdits() async throws {
        let (app, panel, _, _, store) = try await openSession()
        panel.close()
        app.perform(NSSelectorFromString("showSettings"))
        let window = try XCTUnwrap(app.settingsWindow)
        XCTAssertFalse(window.isVisible)
        defer { window.close(); app.panel?.close() }
        let view = try XCTUnwrap((window.contentView as? NSHostingView<SettingsView>)?.rootView)
        let selection = view.form.notificationSelection
        XCTAssertFalse(selection.wrappedValue.isEnabled)
        app.togglePanel()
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
    func testBeginningQuitDismissesPanelWhileQueueReadIsOutstanding() async throws {
        let defaults = BarMemoryDefaults()
        let store = PreferenceStore(defaults: defaults)
        store.save(manual(.init(latitude: 31.95, longitude: 35.93), zone: "Asia/Amman"))
        let center = MovingCenter()
        center.hold = .read
        let entered = expectation(description: "Queue read is still in flight at Quit")
        center.onHold = { entered.fulfill() }
        let controller = client(center)
        let app = AppController(store: store, notifications: controller).offscreen()
        app.loadTimetable()
        app.togglePanel()
        let panel = try XCTUnwrap(app.panel)
        defer { panel.close() }
        await fulfillment(of: [entered], timeout: 3)
        XCTAssertTrue(panel.isOpen)
        XCTAssertEqual(app.applicationShouldTerminate(NSApp), .terminateLater)
        XCTAssertFalse(panel.isOpen)
        XCTAssertNil(panel.bar.panel, "The window is released on close")
        center.release()
        await controller.work?.value
    }
    func testOnSwitchAlwaysDisablesUndeterminedOrDeniedPermission() async throws {
        for access in [UNAuthorizationStatus.notDetermined, .denied] {
            let (_, panel, service, center, store) = try await openSession(options: .init(atPrayer: true), access: access)
            XCTAssertEqual(panel.view.notifications.accessibilityValue() as? Bool, true)
            XCTAssertEqual(panel.view.notificationSettings.isHidden, access != .denied)
            if access == .denied {
                var opened = false
                panel.view.notificationSettings.onPress = { opened = true }
                XCTAssertTrue(panel.view.notificationSettings.accessibilityPerformPress())
                XCTAssertTrue(opened)
                XCTAssertTrue(try XCTUnwrap(store.loadPreferences()).notifications.isEnabled)
            }
            panel.view.notifications.performClick(nil)
            await service.work?.value
            XCTAssertFalse(try XCTUnwrap(store.loadPreferences()).notifications.isEnabled)
            XCTAssertFalse(center.calls.contains(.permission))
            XCTAssertTrue(center.queued.isEmpty)
            panel.close()
        }
    }

    func testUndeterminedSettingsCaptionUsesSaveInstructions() async throws {
        let (app, _, _, _, _) = try await openSession(options: .init(atPrayer: true), access: .notDetermined)
        app.perform(NSSelectorFromString("showSettings"))
        let window = try XCTUnwrap(app.settingsWindow)
        defer { window.close() }
        let view = try XCTUnwrap((window.contentView as? NSHostingView<SettingsView>)?.rootView)
        XCTAssertEqual(view.form.notificationStatus, "Choose Save in Settings to allow notifications.")
    }

    func testReplacingPlanShowsChoiceWithoutObsoleteSuccessOrFailure() async throws {
        for failed in [false, true] {
            let (app, panel, service, center, store) = try await openSession(options: .init(atPrayer: failed, beforePrayer: !failed), refuseStarts: failed)
            defer { panel.close() }
            XCTAssertEqual(panel.view.state?.notifications.title, failed ? "Reminder Error" : "Notifications")
            let entered = expectation(description: "Replacement queue read held")
            center.hold = .read
            center.onHold = { entered.fulfill() }
            var draft = try XCTUnwrap(store.loadPreferences())
            draft.notifications = .init(atPrayer: !failed, beforePrayer: failed)
            app.apply(draft)
            await fulfillment(of: [entered], timeout: 3)
            XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
            XCTAssertNotEqual(panel.view.notifications.toolTip, "Prayer notifications are enabled.")
            XCTAssertFalse(center.queued.values.contains { failed ? $0.content.title.contains(" in ") : $0.content.title.hasPrefix("Time for ") })
            center.release()
            await service.work?.value
            XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
            XCTAssertFalse(center.queued.isEmpty)
        }
    }

    func testGrantKeepsPlainLabelBeforeAndAfterSettling() async throws {
        let (_, panel, service, center, _) = try await openSession(access: .notDetermined)
        let dialog = expectation(description: "Waiting for answer")
        center.hold = .permission
        center.onHold = { dialog.fulfill() }
        panel.view.notifications.performClick(nil)
        await fulfillment(of: [dialog], timeout: 3)
        XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
        let read = expectation(description: "Reading new grant")
        center.hold = .authorization
        center.onHold = { read.fulfill() }
        center.release()
        await fulfillment(of: [read], timeout: 3)
        XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
        center.release()
        await service.work?.value
        XCTAssertEqual(panel.view.state?.notifications.title, "Notifications")
    }

    func testHomeActivationsAndPanelOpenNeverReadLocationPermission() throws {
        let defaults = BarMemoryDefaults()
        let store = PreferenceStore(defaults: defaults)
        store.save(Preferences())
        store.save(LocationFix(point: .init(latitude: 31.95, longitude: 35.93), acquiredAt: Date(), timeZoneIdentifier: TimeZone.current.identifier))
        let app = AppController(store: store, notifications: client(MovingCenter())).offscreen()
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

extension PanelReminderTests {
    func testExternalNotificationGrantRecoversOnNonactivatingPanelOpen() async throws {
        let (app, panel, controller, center, _) = try await openSession(options: .init(atPrayer: true), access: .denied)
        XCTAssertTrue(panel.bar.panel?.styleMask.contains(.nonactivatingPanel) == true)
        XCTAssertEqual(panel.view.state?.notifications, .denied)
        XCTAssertTrue(center.queued.isEmpty)
        panel.view.notificationSettings.onPress = { panel.close() }
        XCTAssertTrue(panel.view.notificationSettings.accessibilityPerformPress())
        center.access = .authorized
        let read = expectation(description: "The normal reconciliation reads the queue after the external grant")
        center.hold = .read
        center.onHold = { read.fulfill() }
        app.togglePanel()
        await fulfillment(of: [read], timeout: 2)
        center.release()
        await controller.work?.value
        XCTAssertEqual(panel.view.state?.notifications, .on)
        XCTAssertFalse(center.queued.isEmpty)
        XCTAssertTrue(center.queued.values.allSatisfy { $0.content.title.hasPrefix("Time for ") })
        XCTAssertFalse(center.calls.contains(.permission))
    }

    func testOpeningWithoutBlockedNotificationsSkipsAuthorizationCheck() async throws {
        for (options, access) in [(NotificationPreferences(), UNAuthorizationStatus.denied),
                                  (.init(atPrayer: true), .authorized), (.init(atPrayer: true), .notDetermined)] {
            let (app, panel, _, center, _) = try await openSession(options: options, access: access)
            panel.close()
            let calls = center.calls
            app.togglePanel()
            await Task.yield()
            XCTAssertEqual(center.calls, calls)
            panel.close()
        }
    }

    func testBlockedLocationOffersDirectRefreshAfterExternalGrant() async throws {
        for hasSavedPlace in [false, true] {
            let defaults = BarMemoryDefaults()
            let store = PreferenceStore(defaults: defaults)
            var prefs = Preferences()
            prefs.notifications = .init(atPrayer: true)
            store.save(prefs)
            let fix = LocationFix(point: .init(latitude: 31.95, longitude: 35.93), acquiredAt: Date(), timeZoneIdentifier: TimeZone.current.identifier)
            if hasSavedPlace { store.save(fix) }
            let center = MovingCenter()
            center.now = Date()
            let controller = client(center)
            let timer = UpdateScheduler()
            let app = AppController(store: store, notifications: controller, locationRetry: timer).offscreen()
            defer { timer.cancel(); app.panel?.close() }
            // As loadTimetable, but Location Services read as off, so no lookup reaches Core Location.
            app.useLocation(LocationProvider(cache: store.loadFix(), servicesEnabled: { false }))
            app.location.observeZone(.current)
            app.update()
            let id = try XCTUnwrap(app.location.beginLookup(in: .current))
            app.location.receive(CLError(.denied), for: id)
            app.togglePanel()
            let panel = try XCTUnwrap(app.panel)
            panel.view.location.onPress = { panel.close() }
            XCTAssertTrue(panel.view.location.accessibilityPerformPress())
            var permissionReads = 0
            app.location.accessIsBlocked = { permissionReads += 1; return false }
            app.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification))
            app.togglePanel()
            await controller.work?.value
            XCTAssertEqual(permissionReads, 0)
            XCTAssertNil(app.location.state.activeID)
            XCTAssertEqual(panel.view.state?.times.allSatisfy { $0 == "—" }, !hasSavedPlace)
            XCTAssertEqual(center.queued.isEmpty, !hasSavedPlace)

            let retry = panel.view.retry
            XCTAssertFalse(retry.isHidden)
            XCTAssertEqual(retry.accessibilityLabel(), "Try Again to refresh location")
            XCTAssertTrue(panel.view.location.accessibilityLabel()?.contains("Settings") == true)
            // Try Again starts a lookup; Location Services read as off here, so it ends at once.
            XCTAssertTrue(retry.accessibilityPerformPress())
            XCTAssertEqual(app.location.state.failure, "Location Services are disabled.")
            // Then a controlled reading instead of asking Core Location.
            let attempt = try XCTUnwrap(app.location.beginLookup(in: .current))
            app.location.receive([CLLocation(latitude: fix.point.latitude, longitude: fix.point.longitude)], for: attempt, now: Date())
            await controller.work?.value
            XCTAssertNotNil(app.snapshot?.today)
            XCTAssertFalse(center.queued.isEmpty)
            XCTAssertTrue(panel.view.retry.isHidden)
        }
    }
}

@MainActor private final class MovingCenter: PrayerNotificationCenter {
    enum Call: Equatable { case authorization, permission, read, add, remove }
    var now = Date()
    var access = UNAuthorizationStatus.authorized
    var refuse: Set<String> = []
    var queued: [String: UNNotificationRequest] = [:]
    var calls: [Call] = []
    var hold: Call?
    var onHold: (() -> Void)?
    private var suspended: CheckedContinuation<Void, Never>?

    private func enter(_ call: Call) async {
        calls.append(call)
        guard hold == call else { return }
        hold = nil
        await withCheckedContinuation { continuation in
            suspended = continuation
            onHold?()
        }
    }

    func release() { suspended?.resume(); suspended = nil }

    func pending() async -> [UNNotificationRequest] {
        await enter(.read)
        return Array(queued.values)
    }
    func delivered() async -> [UNNotificationRequest] { [] }
    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {}
    func authorization() async -> UNAuthorizationStatus {
        await enter(.authorization)
        return access
    }
    func askPermission() async throws {
        await enter(.permission)
        access = .authorized
    }
    func add(_ request: UNNotificationRequest) async throws {
        await enter(.add)
        if refuse.contains(request.content.title) { throw CocoaError(.fileWriteUnknown) }
        queued[request.identifier] = request
    }
    func remove(_ identifiers: [String]) {
        calls.append(.remove)
        for id in identifiers { queued[id] = nil }
    }
}

@MainActor final class PanelReminderTests: XCTestCase {
    fileprivate func client(_ center: MovingCenter) -> NotificationController {
        let defaults = BarMemoryDefaults()
        return NotificationController(center: center, defaults: defaults, now: { center.now })
    }

    func manual(_ point: GeoPoint, zone: String) -> Preferences {
        var preferences = Preferences()
        preferences.locationMode = .manual
        preferences.manualPoint = point
        preferences.manualTimeZone = zone
        return preferences
    }
}
