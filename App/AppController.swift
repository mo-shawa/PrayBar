import AppKit
import SwiftUI
import ServiceManagement
import PrayBarCore

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let store: PreferenceStore
    private var preferences: Preferences?
    private(set) var location: LocationProvider!
    private let cache = ScheduleCache()
    private let scheduler: UpdateScheduler
    private var statusItem: NSStatusItem!
    private(set) var panel: PanelController?
    // The full timetable and location diagnostics are available from Settings.
    lazy var menu: NSMenu = {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        return menu
    }()
    private var menuIsOpen = false
    private var informationRows = 0
    private var refreshItem: NSMenuItem?
    private weak var notificationStatusRow: NSMenuItem?
    private var settingsWindow: NSWindow?
    private weak var settingsForm: SettingsDraft?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var systemSleeping = false
    private var displaysSleeping = false
    private var locationRefreshPending = false
    private var travelFailures = 0
    private var paused: Bool { systemSleeping || displaysSleeping }
    private var waitingForTravelLocation: Bool {
        preferences?.locationMode == .automatic && location.state.needsConfirmation(in: .current)
    }
    private(set) var snapshot: ScheduleSnapshot?
    private var activeInputs: ScheduleInputs?
    private(set) var lastTitle = ""
    private var currentStop: UpcomingStop?
    private var notificationController: NotificationController? {
        didSet { observeReminderPresentation() }
    }
    private var notificationConfiguration: NotificationConfiguration?
    private struct NotificationConfiguration: Equatable {
        let inputs: ScheduleInputs?
        let rollover: Date?
        let preferences: NotificationPreferences
    }
    private let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    private lazy var panelDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "EEE d MMM"
        return formatter
    }()
    private let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short; formatter.timeStyle = .short
        return formatter
    }()

    init(store: PreferenceStore = PreferenceStore(), scheduler: UpdateScheduler = UpdateScheduler(),
         notificationController: NotificationController? = nil) {
        self.store = store
        self.scheduler = scheduler
        self.notificationController = notificationController
    }

    func loadTimetable() {
        preferences = store.startupPreferences()
        NSTimeZone.resetSystemTimeZone()
        let fix = store.startupFix(in: .current)
        location = LocationProvider(cache: fix)
        location.onChange = { [weak self] acquired in
            guard let self else { return }
            if acquired, let fix = self.location.state.cache {
                self.travelFailures = 0
                self.store.save(fix)
            } else if self.waitingForTravelLocation, self.location.state.activeID == nil {
                self.travelFailures = min(4, self.travelFailures + 1)
            }
            self.update()
        }
        update()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        loadTimetable()
        installObservers()
        if let preferences, preferences.validationError == nil {
            refreshAutomaticLocation()
        } else {
            showSettings()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard location != nil else { return }
        if preferences?.locationMode == .automatic { location.recheckPermission() }
        update()
        // Rebuild the pending plan only if permission actually changed.
        notificationController?.refreshAuthorization { [weak self] in
            self?.update(refreshNotifications: true)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private func installObservers() {
        observe(.NSSystemClockDidChange, center: .default) { [weak self] in self?.update(refreshNotifications: true) }
        observe(.NSSystemTimeZoneDidChange, center: .default) { [weak self] in
            guard let self else { return }
            NSTimeZone.resetSystemTimeZone()
            if let zone = self.location.requestZone, zone != TimeZone.current.identifier { self.location.cancel() }
            self.travelFailures = 0
            self.update(refreshNotifications: true)
            if self.paused && (self.systemSleeping || !self.waitingForTravelLocation) {
                self.locationRefreshPending = true
            } else {
                self.refreshAutomaticLocation()
            }
        }
        observe(NSLocale.currentLocaleDidChangeNotification, center: .default) { [weak self] in
            self?.stampFormatter.locale = .current
            self?.update()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.willSleepNotification, center: workspace) { [weak self] in
            self?.systemSleeping = true
            self?.scheduler.cancel()
            self?.location.cancel()
        }
        observe(NSWorkspace.screensDidSleepNotification, center: workspace) { [weak self] in
            guard let self else { return }
            self.displaysSleeping = true
            if !self.waitingForTravelLocation {
                self.scheduler.cancel()
                self.location.cancel()
            }
        }
        observe(NSWorkspace.didWakeNotification, center: workspace) { [weak self] in
            self?.systemSleeping = false; self?.resume()
        }
        observe(NSWorkspace.screensDidWakeNotification, center: workspace) { [weak self] in
            self?.displaysSleeping = false; self?.resume()
        }
    }
    private func observe(_ name: Notification.Name, center: NotificationCenter, action: @escaping () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in action() }
        observers.append((center, token))
    }
    private func resume() {
        NSTimeZone.resetSystemTimeZone()
        guard LocationRequestState.resumesOnWake(systemSleeping: systemSleeping, displaysSleeping: displaysSleeping,
                                                 waitingForTravel: waitingForTravelLocation) else { return }
        travelFailures = 0
        update(refreshNotifications: true)
        if location.state.needsRefreshOnWake(at: Date(), deferred: locationRefreshPending, in: .current) {
            locationRefreshPending = false
            refreshAutomaticLocation()
        }
    }

    private func refreshAutomaticLocation(userInitiated: Bool = false) {
        guard preferences?.locationMode == .automatic, preferences?.validationError == nil, !systemSleeping,
              userInitiated || !waitingForTravelLocation || !location.permissionBlocked else { return }
        if userInitiated { travelFailures = 0 }
        location.refresh(in: .current)
    }

    private func update(now: Date = Date(), refreshNotifications: Bool = false, requestNotificationPermission: Bool = false) {
        let priorInputs = activeInputs
        let priorRollover = snapshot?.rollover
        let retryAt = activeInputs == nil ? scheduler.scheduledDate : nil
        scheduler.cancel()
        currentStop = nil
        let zone = TimeZone.current
        activeInputs = preferences?.inputs(cache: location.state.cache, systemTimeZone: zone)
        snapshot = activeInputs.map { cache.snapshot(at: now, inputs: $0) }
        defer {
            if menuIsOpen && (waitingForTravelLocation || activeInputs != priorInputs || priorRollover != snapshot?.rollover) {
                populateMenu(now: now)
            }
            refreshReminderPresentation(now: now)
            updateNotifications(force: refreshNotifications, requestPermission: requestNotificationPermission)
        }

        guard let preferences, preferences.validationError == nil else { setTitle("Prayer · Check settings"); return }
        guard let inputs = activeInputs, let snapshot else {
            let title = PanelState.locationTitle(waiting: waitingForTravelLocation, blocked: location.permissionBlocked,
                                                locating: location.state.activeID != nil)
            setTitle("Prayer · " + title)
            if waitingForTravelLocation,
               location.state.shouldRetryTravel(in: zone, systemSleeping: systemSleeping, permissionBlocked: location.permissionBlocked) {
                let date = retryAt ?? now.addingTimeInterval(LocationRequestState.retryDelay(afterFailures: travelFailures))
                scheduler.schedule(at: date, tolerance: 3) { [weak self] in self?.refreshAutomaticLocation() }
            }
            return
        }
        if priorInputs?.timeZone.identifier != inputs.timeZone.identifier {
            timeFormatter.timeZone = inputs.timeZone
            stampFormatter.timeZone = inputs.timeZone
        }
        if let next = snapshot.upcomingStop(at: now) {
            currentStop = next
            let detail = preferences.displayMode == .clock ? timeFormatter.string(from: next.time) : Indicator.countdown(to: next.time, now: now)
            setTitle("\(next.stop.title) · \(detail)")
            offerSettingsAfterFirstFix()
        } else { setTitle("Prayer · Unavailable") }
        scheduleDisplay(now: now, snapshot: snapshot)
    }

    private func scheduleDisplay(now: Date, snapshot: ScheduleSnapshot) {
        guard !paused, let preferences else { return }
        let mode: DisplayMode = panel?.isOpen == true ? .countdown : preferences.displayMode
        let date = Indicator.nextUpdate(now: now, nextStop: currentStop?.time, rollover: snapshot.rollover, mode: mode)
        let boundary = currentStop?.time
        let tolerance: TimeInterval = date == boundary || date == snapshot.rollover ? 0.5 : 3
        scheduler.schedule(at: date, tolerance: tolerance) { [weak self] in self?.displayTick() }
    }

    private func displayTick(now: Date = Date()) {
        // The ordinary minute tick needs only a Date subtraction, changed title,
        // and one timer. Inputs, formatters, location and notification IPC stay idle.
        guard let snapshot, let day = snapshot.today?.day, let next = currentStop,
              now >= day, now < snapshot.rollover, now < next.time,
              let preferences else { update(now: now); return }
        if preferences.displayMode == .countdown {
            setTitle("\(next.stop.title) · \(Indicator.countdown(to: next.time, now: now))")
        }
        if let panel, panel.isOpen, var value = panel.view.state {
            value.countdown = PanelState.countdown(to: next, now: now)
            value.progress = PanelState.progress(to: next, now: now)
            panel.view.show(value)
        }
        scheduleDisplay(now: now, snapshot: snapshot)
    }

    private func updateNotifications(force: Bool = false, requestPermission: Bool = false) {
        let options = preferences?.notifications ?? NotificationPreferences()
        // A cold launch also reconciles an empty plan: the last process may have
        // quit just after saving "off". Ordinary display ticks never read the queue.
        guard force || options.isEnabled || notificationConfiguration?.preferences.isEnabled != false else { return }
        let configuration = NotificationConfiguration(inputs: activeInputs, rollover: snapshot?.rollover, preferences: options)
        guard force || requestPermission || notificationConfiguration != configuration else { return }
        notificationConfiguration = configuration
        if notificationController == nil { notificationController = NotificationController() }
        notificationController?.onStatusChange = { [weak self] status in
            self?.notificationStatusRow?.title = status
        }
        notificationController?.update(snapshot: snapshot, inputs: activeInputs, preferences: options)
        if requestPermission {
            notificationController?.requestPermission { [weak self] in self?.update(refreshNotifications: true) }
        }
    }

    private func offerSettingsAfterFirstFix() {
        guard !paused, store.shouldOfferSettings else { return }
        store.didOfferSettings()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settingsWindow == nil, let preferences = self.preferences else { return }
            let alert = NSAlert()
            alert.messageText = "Prayer times are ready"
            alert.informativeText = "Using automatic location, \(preferences.method.label), and \(preferences.asr == .hanafi ? "Hanafi" : "Standard") Asr. You can change these choices in Settings at any time."
            let launchAtLogin = NSButton(checkboxWithTitle: "Launch at login (recommended)", target: nil, action: nil)
            launchAtLogin.state = [.enabled, .requiresApproval].contains(SMAppService.mainApp.status) ? .on : .off
            launchAtLogin.toolTip = "Keep prayer times and reminders available whenever you log in to your Mac."
            launchAtLogin.sizeToFit()
            alert.accessoryView = launchAtLogin
            alert.addButton(withTitle: "Use defaults")
            alert.addButton(withTitle: "View all settings…")
            NSApplication.shared.activate(ignoringOtherApps: true)
            let response = alert.runModal()
            if let error = self.setLaunchAtLogin(launchAtLogin.state == .on) {
                let failure = NSAlert()
                failure.messageText = "Launch at login could not be changed"
                failure.informativeText = error
                failure.addButton(withTitle: "View all settings…")
                failure.runModal()
                self.showSettings()
                return
            }
            if response == .alertSecondButtonReturn { self.showSettings() }
            if launchAtLogin.state == .on, SMAppService.mainApp.status == .requiresApproval {
                let approval = NSAlert()
                approval.messageText = "Allow PrayBar to launch at login"
                approval.informativeText = "macOS needs your approval in Login Items. Prayer times will keep working while PrayBar is open."
                approval.addButton(withTitle: "Open Login Items…")
                approval.addButton(withTitle: "Later")
                if approval.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
            }
        }
    }
    private func setTitle(_ title: String) {
        guard title != lastTitle else { return }
        lastTitle = title
        statusItem?.button?.title = title
        statusItem?.button?.setAccessibilityLabel("PrayBar, \(title)")
    }

    @objc func togglePanel() {
        if let panel, panel.isOpen { panel.close(); return }
        if preferences?.locationMode == .automatic { location.recheckPermission() }
        if panel == nil {
            let controller = PanelController(button: statusItem?.button)
            controller.view.location.invoke = { [weak self] in self?.performLocationAction() }
            controller.view.notifications.invoke = { [weak self] in self?.toggleNotifications() }
            controller.view.settings.invoke = { [weak self] in self?.showSettings() }
            controller.view.quit.invoke = { [weak self] in self?.quit() }
            controller.didClose = { [weak self] in
                guard let self else { return }
                self.observeReminderPresentation()
                if self.preferences?.displayMode == .clock, let snapshot = self.snapshot {
                    self.scheduleDisplay(now: Date(), snapshot: snapshot)
                }
            }
            panel = controller
        }
        let now = Date()
        update(now: now)
        panel?.open(panelState(now: now))
        observeReminderPresentation()
        if preferences?.displayMode == .clock, let snapshot { scheduleDisplay(now: now, snapshot: snapshot) }
    }

    // The release candidate can create the notification controller on first enable.
    private func observeReminderPresentation() {
        guard panel?.isOpen == true || settingsForm != nil else {
            notificationController?.onPresentationChange = nil
            return
        }
        notificationController?.onPresentationChange = { [weak self] in self?.refreshReminderPresentation() }
    }

    private func refreshReminderPresentation(now: Date = Date()) {
        if let form = settingsForm, let options = preferences?.notifications {
            form.follow(options, status: reminderStatus.detail)
        }
        refreshPanel(now: now)
    }

    private func refreshPanel(now: Date) {
        guard let panel, panel.isOpen else { return }
        panel.view.show(panelState(now: now))
    }

    private func panelState(now: Date) -> PanelState {
        let prefs = preferences ?? Preferences()
        let zone = activeInputs?.timeZone ?? .current
        panelDate.timeZone = zone
        let place = PanelPlace.make(preferences: prefs, location: location.state, blocked: location.permissionBlocked,
                                    zone: .current, mosque: .calculated, clock: timeFormatter.string(from:))
        return PanelState.make(snapshot: snapshot, next: currentStop, now: now, zone: zone, place: place,
                               notifications: reminderStatus,
                               waiting: waitingForTravelLocation, clock: timeFormatter.string(from:), date: panelDate.string(from:))
    }

    private var reminderStatus: PanelNotifications {
        guard preferences?.notifications.isEnabled == true else { return .off }
        let controller = notificationController
        if controller?.authorizationStatus == .denied { return .denied }
        if controller?.authorizationStatus == .notDetermined, controller?.permissionPrompt != nil { return .awaitingPermission }
        if waitingForTravelLocation { return .paused }
        if let status = controller?.status, status.hasPrefix("Could not schedule notifications:") { return .failed(status) }
        if controller?.authorizationStatus == .notDetermined { return .permissionNeeded }
        guard snapshot?.today != nil else { return .noTimetable }
        switch controller?.status {
        case "Notifications enabled.": return .on
        case "No upcoming prayer notifications.": return .noUpcoming
        default: return .checking
        }
    }

    private func performLocationAction() {
        switch panel?.view.state?.place.action {
        case .retry, .refresh: refreshLocation()
        case .edit: showSettings()
        case .allow:
            panel?.close()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
        case .useHere, .waiting, nil: break
        }
    }

    private func toggleNotifications() {
        guard var draft = preferences else { return }
        if panel?.view.state?.notifications == .denied {
            panel?.close()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
            return
        }
        if panel?.view.state?.notifications == .permissionNeeded {
            update(refreshNotifications: true, requestNotificationPermission: true)
            return
        }
        store.toggleNotifications(in: &draft.notifications)
        preferences = draft
        store.save(draft)
        update(refreshNotifications: true, requestNotificationPermission: draft.notifications.isEnabled)
    }

    func menuWillOpen(_ menu: NSMenu) {
        update()
        populateMenu(now: Date())
        menuIsOpen = true
    }
    func menuDidClose(_ menu: NSMenu) { menuIsOpen = false }

    private func populateMenu(now: Date) {
        for _ in 0..<informationRows { menu.removeItem(at: 0) }
        informationRows = 0
        notificationStatusRow = nil
        row("Today’s prayers", heading: true)
        let next = snapshot?.nextPrayer(at: now)
        if let today = snapshot?.today {
            for prayer in today.prayers {
                row("\(prayer.name.rawValue)\(prayer == next ? " →" : "")    \(timeFormatter.string(from: prayer.time))")
            }
            if let next, snapshot?.tomorrow?.prayers.contains(next) == true {
                row("Next: tomorrow’s \(next.name.rawValue) · \(timeFormatter.string(from: next.time))")
            } else if let next, snapshot?.previous?.prayers.contains(next) == true {
                row("Next: \(next.name.rawValue) · \(timeFormatter.string(from: next.time)) (previous evening)")
            } else if next == nil { row("Next prayer unavailable for these inputs.") }
        } else {
            for name in PrayerName.allCases { row("\(name.rawValue)    —") }
            if waitingForTravelLocation {
                row("Your Mac's time zone changed.")
                row("Prayer times and reminders are paused.")
            } else {
                row(preferences == nil ? "Choose a location and calculation in Settings." : "Prayer times unavailable for these inputs.")
            }
        }
        addInformation(.separator())
        if let preferences {
            if let inputs = activeInputs {
                let source = preferences.locationMode == .automatic ? "Automatic" : (preferences.locationLabel.isEmpty ? "Manual" : preferences.locationLabel)
                row(String(format: "%@: %.4f, %.4f", source, inputs.point.latitude, inputs.point.longitude))
                row("Time zone: \(inputs.timeZone.identifier) (\(preferences.locationMode == .automatic ? "system" : "manual"))")
            } else if !waitingForTravelLocation, let zone = preferences.activeTimeZone(system: .current) {
                row("Location unavailable · \(zone.identifier) (\(preferences.locationMode.rawValue))")
            }
            if waitingForTravelLocation {
                if location.permissionBlocked {
                    row("PrayBar can't use your location.")
                    row("Turn on Location Services for PrayBar in System Settings → Privacy & Security.")
                    row("Then choose Refresh Location, or enter a location in Settings.")
                } else if location.state.activeID != nil {
                    row("Finding your location…")
                } else {
                    row(travelFailures > 0 ? "PrayBar will check again in a few minutes." : "PrayBar will try again while your Mac is awake.")
                    row("Choose Refresh Location, or enter a location in Settings.")
                }
            } else if preferences.locationMode == .automatic {
                row(location.state.status)
                if let fix = location.state.cache {
                    row("Fix: \(stampFormatter.string(from: fix.acquiredAt))\(fix.isStale(at: now) ? " · stale" : "")")
                }
            }
            row("\(preferences.method.label) · \(preferences.asr == .hanafi ? "Hanafi Asr" : "Standard Asr")")
            if preferences.notifications.isEnabled, !waitingForTravelLocation {
                notificationStatusRow = row(notificationController?.status ?? "Notifications pending.")
            }
        } else { row("Location not configured.") }
        addInformation(.separator())
        if refreshItem == nil {
            refreshItem = action("Refresh Location", selector: #selector(refreshLocation))
        }
        refreshItem?.isEnabled = preferences?.locationMode == .automatic && location.state.activeID == nil
    }

    private func addInformation(_ item: NSMenuItem) {
        menu.insertItem(item, at: informationRows)
        informationRows += 1
    }

    @discardableResult private func row(_ title: String, heading: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if heading { item.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)]) }
        addInformation(item)
        return item
    }
    @discardableResult private func action(_ title: String, selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self; menu.addItem(item); return item
    }
    @objc private func refreshLocation() { refreshAutomaticLocation(userInitiated: true) }
    @objc private func checkForUpdates() { NSWorkspace.shared.open(URL(string: "https://praybar.com/")!) }
    @objc private func quit() { NSApplication.shared.terminate(nil) }

    @objc private func showSettings() {
        panel?.close()
        if store.shouldOfferSettings { store.didOfferSettings() }
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let settingsWindow { settingsWindow.makeKeyAndOrderFront(nil); return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 660), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "PrayBar Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        populateMenu(now: Date())
        let initial = preferences ?? Preferences()
        let view = SettingsView(preferences: initial, details: menu, checkForUpdates: checkForUpdates,
                                notificationStatus: reminderStatus.detail, save: { [weak self] draft, login in
            self?.save(draft, launchAtLogin: login)
        }, close: { [weak self] in self?.settingsWindow?.close() })
        window.contentView = NSHostingView(rootView: view)
        settingsForm = view.form
        observeReminderPresentation()
        settingsWindow = window
        window.center(); window.makeKeyAndOrderFront(nil)
    }

    private func setLaunchAtLogin(_ enabled: Bool) -> String? {
        let service = SMAppService.mainApp
        do {
            if enabled, service.status != .enabled, service.status != .requiresApproval { try service.register() }
            if !enabled, [.enabled, .requiresApproval].contains(service.status) { try service.unregister() }
        } catch { return "Could not change launch at login: \(error.localizedDescription)" }
        return nil
    }

    private func save(_ draft: Preferences, launchAtLogin: Bool) -> String? {
        if let error = draft.validationError { return error }
        if let error = setLaunchAtLogin(launchAtLogin) { return error }
        apply(draft)
        return nil
    }

    func apply(_ draft: Preferences) {
        location.cancel()
        locationRefreshPending = false
        travelFailures = 0
        preferences = draft
        store.save(draft)
        settingsWindow?.close()
        update(refreshNotifications: true, requestNotificationPermission: draft.notifications.isEnabled)
        if !paused || waitingForTravelLocation { refreshAutomaticLocation(userInitiated: true) }
    }
    func windowWillClose(_ notification: Notification) {
        // Destroy the hosted form, including all SwiftUI state. No hidden settings tree.
        settingsWindow?.contentView = nil
        settingsWindow?.delegate = nil
        settingsWindow = nil
        settingsForm = nil
        observeReminderPresentation()
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        panel?.close()
        let waiting = notificationController?.finishBeforeQuit { sender.reply(toApplicationShouldTerminate: true) }
        return waiting == true ? .terminateLater : .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        scheduler.cancel(); location?.cancel()
        notificationController?.stop()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }
}
