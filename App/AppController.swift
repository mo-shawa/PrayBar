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
    private weak var settingsForm: SettingsDraft?
    let menu = NSMenu()
    private var settingsWindow: NSWindow?
    private var settingsContext: SettingsTimetableContext?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var systemSleeping = false
    private var displaysSleeping = false
    private var paused: Bool { systemSleeping || displaysSleeping }
    private struct Timetable {
        let inputs: ScheduleInputs
        let snapshot: ScheduleSnapshot
    }
    private var timetable: Timetable?
    var snapshot: ScheduleSnapshot? { timetable?.snapshot }
    private var activeInputs: ScheduleInputs? { timetable?.inputs }
    private(set) var lastTitle = ""
    private var lastLocationWarning = false
    private let locationRetry: UpdateScheduler
    private var menuIsOpen = false
    private var preserveLegacyReminders = false
    private var informationItems: [NSMenuItem] = []
    private var confirmItem: NSMenuItem?
    private var refreshItem: NSMenuItem?
    private var locationWarning = false
    // A small template symbol, like the system's own menu extras, shown only while the location is in doubt.
    private lazy var locationWarningSymbol: NSImage? = {
        let symbol = NSImage(systemSymbolName: "location.slash", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .regular))
        symbol?.isTemplate = true
        return symbol
    }()
    private var currentStop: UpcomingStop?
    private var waitingForTravelLocation: Bool { preferences?.locationMode == .automatic && location.state.cache.map { !$0.isUsable(in: .current) } == true }
    private var notificationController: NotificationController?
    private var notificationConfiguration: NotificationConfiguration?
    private struct NotificationConfiguration: Equatable {
        let inputs: ScheduleInputs?
        let rollover: Date?
        let preserveLegacy: Bool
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

    init(store: PreferenceStore = PreferenceStore(), scheduler: UpdateScheduler = UpdateScheduler(), notifications: NotificationController? = nil, locationRetry: UpdateScheduler = UpdateScheduler()) {
        self.scheduler = scheduler
        self.locationRetry = locationRetry
        self.store = store
        notificationController = notifications
        super.init()
    }

    func useLocation(_ provider: LocationProvider) {
        preferences = store.startupPreferences()
        location = provider
        preserveLegacyReminders = preferences?.locationMode == .automatic && location.state.cache.map {
            $0.timeZoneIdentifier == nil && $0.requirement == nil
        } == true
        location.onChange = { [weak self] change in
            guard let self else { return }
            switch change {
            case .checkingOrFailed: self.settingsContext?.fix = nil
            case .measured, .trustChanged:
                if let fix = self.location.state.cache {
                    self.store.save(fix)
                    self.preserveLegacyReminders = false
                    let previous = self.settingsContext?.fix
                    if change == .measured || (previous?.point == fix.point && previous?.acquiredAt == fix.acquiredAt) {
                        self.settingsContext?.fix = fix
                    } else { self.settingsContext?.fix = nil }
                }
            }
            self.update()
        }
    }

    func loadTimetable() {
        useLocation(LocationProvider(cache: store.loadFix()))
        location.observeZone(.current)
        update()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if notificationController == nil { notificationController = NotificationController() }
        useLocation(LocationProvider(cache: store.loadFix()))
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.autoenablesItems = false
        menu.delegate = self
        if #available(macOS 27, *) {
            // The menu-bar host decides whether the original press starts a session.
            statusItem.expandedInterfaceDelegate = self
        } else {
            statusItem.button?.target = self
            statusItem.button?.action = #selector(togglePanel)
            statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        installMenuActions()
        installObservers()
        location.observeZone(.current)
        if preferences?.locationMode == .automatic { location.refresh() }
        update()
        if preferences?.validationError != nil { showSettings() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        guard location != nil else { return }
        if location.permissionBlocked && waitingForTravelLocation { location.recheckPermission() }
        update()
        refreshNotificationAuthorization()
    }

    private func refreshNotificationAuthorization() {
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
        observe(.NSSystemClockDidChange, center: .default) { [weak self] in
            self?.locationRetry.cancel()
            self?.update(refreshNotifications: true)
        }
        observe(.NSSystemTimeZoneDidChange, center: .default) { [weak self] in
            guard let self else { return }
            NSTimeZone.resetSystemTimeZone()
            self.location.observeZone(.current)
            if self.preferences?.locationMode == .automatic, !self.systemSleeping {
                self.location.refresh()
            } else { self.update(refreshNotifications: true) }
        }
        observe(NSLocale.currentLocaleDidChangeNotification, center: .default) { [weak self] in
            self?.stampFormatter.locale = .current
            self?.update()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.willSleepNotification, center: workspace) { [weak self] in
            self?.systemSleeping = true
            self?.scheduler.cancel()
            self?.locationRetry.cancel()
            self?.location.cancel()
            self?.settingsContext?.fix = nil
        }
        observe(NSWorkspace.screensDidSleepNotification, center: workspace) { [weak self] in
            self?.displayDidSleep()
        }
        observe(NSWorkspace.didWakeNotification, center: workspace) { [weak self] in
            self?.systemSleeping = false; self?.resume()
        }
        observe(NSWorkspace.screensDidWakeNotification, center: workspace) { [weak self] in
            self?.displaysSleeping = false; self?.resume()
        }
    }
    private func observe(_ name: Notification.Name, center: NotificationCenter, action: @escaping @MainActor @Sendable () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { action() } }
        observers.append((center, token))
    }
    func displayDidSleep() {
        displaysSleeping = true
        update()
    }

    private func scheduleLocationRetry(now: Date) {
        let state = location.state
        guard !systemSleeping, preferences?.locationMode == .automatic, state.activeID == nil else {
            locationRetry.cancel()
            return
        }
        // A missing or mismatched reading can also result from a zone change racing
        // a successful callback. Every unresolved state has an awake recovery path.
        let unresolved = state.cache?.isUsable(in: .current) != true
        guard let delay = state.retryDelay ?? (unresolved ? 300 : nil) else {
            locationRetry.cancel()
            return
        }
        guard !locationRetry.hasActiveTimer else { return }
        locationRetry.schedule(at: now.addingTimeInterval(delay), tolerance: 3) { [weak self] in self?.location.refresh() }
    }

    private func resume() {
        guard !systemSleeping else { return }
        NSTimeZone.resetSystemTimeZone()
        location.observeZone(.current)
        if preferences?.locationMode == .automatic { location.refresh() }
        update()
    }

    func update(now: Date = Date(), refreshNotifications: Bool = false, requestNotificationPermission: Bool = false) {
        scheduler.cancel()
        if !systemSleeping, preferences?.locationMode == .automatic, location.state.shouldRefreshStaleFix(at: now) {
            location.refresh()
        }
        scheduleLocationRetry(now: now)
        settingsContext?.now = now
        let priorZone = activeInputs?.timeZone
        // Calculate first, then publish both the source and all its days in one main-actor assignment.
        timetable = preferences?.inputs(cache: location.state.cache, systemTimeZone: .current).map { inputs in
            Timetable(inputs: inputs, snapshot: cache.snapshot(at: now, inputs: inputs))
        }
        currentStop = snapshot?.upcomingStop(at: now)
        defer {
            updateNotifications(force: refreshNotifications, requestPermission: requestNotificationPermission)
            refreshReminderPresentation(now: now)
            if menuIsOpen { refreshMenu(now: now) }
        }
        locationWarning = preferences?.locationMode == .automatic && location.state.needsAttention(at: now)
        guard let preferences, preferences.validationError == nil else { setTitle("Prayer · Check settings"); return }
        guard let timetable else {
            if let fix = location.state.cache, fix.requirement == .confirmZone, !fix.isStale(at: now) { setTitle("Prayer · Confirm time zone") }
            else { setTitle("Prayer · " + PanelState.locationTitle(waiting: waitingForTravelLocation, blocked: location.permissionBlocked, locating: location.state.activeID != nil)) }
            return
        }
        let snapshot = timetable.snapshot
        if priorZone != timetable.inputs.timeZone { timeFormatter.timeZone = timetable.inputs.timeZone }
        if let next = currentStop {
            let detail = preferences.displayMode == .clock ? timeFormatter.string(from: next.time) : Indicator.countdown(to: next.time, now: now)
            setTitle("\(next.stop.title) · \(detail)")
            offerSettingsAfterFirstFix()
        } else { setTitle("Prayer · Unavailable") }
        scheduleDisplay(now: now, snapshot: snapshot)
    }

    private func scheduleDisplay(now: Date, snapshot: ScheduleSnapshot) {
        guard !systemSleeping, let preferences else { return }
        let boundary = currentStop?.time
        let mode = panel?.isOpen == true ? DisplayMode.countdown : preferences.displayMode
        var date = displaysSleeping ? snapshot.rollover : Indicator.nextUpdate(
            now: now, nextStop: boundary, rollover: snapshot.rollover, mode: mode)
        if preferences.locationMode == .automatic, let fix = location.state.cache, !fix.isStale(at: now) {
            date = min(date, fix.acquiredAt.addingTimeInterval(LocationRequestState.staleAfter))
        }
        let tolerance: TimeInterval = date == boundary || date == snapshot.rollover ? 0.5 : 3
        scheduler.schedule(at: date, tolerance: tolerance) { [weak self] in self?.displayTick() }
    }

    private func displayTick(now: Date = Date()) {
        // The ordinary minute tick needs only a Date subtraction, changed title,
        // and one timer. Inputs, formatters, location and notification IPC stay idle.
        guard let snapshot, let day = snapshot.today?.day, let next = currentStop,
              now >= day, now < snapshot.rollover, now < next.time,
              let preferences else { update(now: now); return }
        if preferences.locationMode == .automatic, location.state.shouldRefreshStaleFix(at: now) {
            location.refresh()
            return
        }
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
        guard options.isEnabled || notificationController != nil else { return }
        let configuration = NotificationConfiguration(inputs: activeInputs, rollover: snapshot?.rollover, preserveLegacy: preserveLegacyReminders, preferences: options)
        guard force || requestPermission || notificationConfiguration != configuration else { return }
        notificationConfiguration = configuration
        if notificationController == nil {
            notificationController = NotificationController()
        }
        notificationController?.statusChanged = { [weak self] in
            guard let self else { return }
            self.refreshReminderPresentation()
            self.settingsContext?.notificationStatus = self.notificationController?.status
            if self.menuIsOpen { self.refreshMenu(now: Date()) }
        }
        var place = activeInputs?.place
        if preferences?.locationMode == .automatic, let inputs = activeInputs, let fix = location.state.cache {
            place = PrayerPlace(point: fix.confirmedCenter, zone: inputs.timeZone.identifier)
        }
        notificationController?.update(snapshot: snapshot, preferences: options, place: place,
                                       preserveLegacy: preserveLegacyReminders, requestPermission: requestPermission)
    }

    private func offerSettingsAfterFirstFix() {
        guard !paused, store.shouldOfferSettings else { return }
        store.didOfferSettings()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settingsWindow == nil, let preferences = self.preferences else { return }
            let alert = NSAlert()
            alert.messageText = "Prayer times are ready"
            alert.informativeText = "Using \(preferences.locationMode.rawValue) location, \(preferences.method.label), and \(preferences.asr == .hanafi ? "Hanafi" : "Standard") Asr. You can change these choices in Settings at any time."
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
        guard title != lastTitle || locationWarning != lastLocationWarning else { return }
        let warningChanged = locationWarning != lastLocationWarning
        lastTitle = title
        lastLocationWarning = locationWarning
        guard let button = statusItem?.button else { return }
        button.title = title
        if warningChanged {
            // Reassigning a status item image redraws it on every display, so only on change.
            let target = locationWarning ? locationWarningSymbol : nil
            if button.image !== target { button.image = target }
            button.imagePosition = .imageTrailing
        }
        button.setAccessibilityLabel("Next prayer: \(title)" + (locationWarning ? ". Location may be out of date." : ""))
    }

    @objc func togglePanel() {
        if let panel, panel.isOpen { panel.close(); return }
        openPanel()
    }

    private func openPanel() {
        guard panel?.isOpen != true else { return }
        if location.permissionBlocked && waitingForTravelLocation { location.recheckPermission() }
        if panel == nil {
            let controller = PanelController(button: statusItem?.button)
            controller.view.locationRetry.target = self
            controller.view.locationRetry.action = #selector(refreshLocation)
            controller.view.location.invoke = { [weak self] in self?.performLocationAction() }
            controller.view.notifications.invoke = { [weak self] in self?.toggleNotifications() }
            controller.view.settings.invoke = { [weak self] in self?.showSettings() }
            controller.view.quit.invoke = { [weak self] in self?.quit() }
            controller.didClose = { [weak self] in
                guard let self else { return }
                if #available(macOS 27, *) { self.statusItem?.expandedInterfaceSession?.cancel() }
                if self.preferences?.displayMode == .clock, let snapshot = self.snapshot {
                    self.scheduleDisplay(now: Date(), snapshot: snapshot)
                }
            }
            panel = controller
        }
        let now = Date()
        update(now: now)
        let state = panelState(now: now)
        panel?.open(state)
        if panel?.isOpen == true, state.notifications == .denied { refreshNotificationAuthorization() }
        if preferences?.displayMode == .clock, let snapshot { scheduleDisplay(now: now, snapshot: snapshot) }
    }

    private func refreshReminderPresentation(now: Date = Date()) {
        if let form = settingsForm, let options = preferences?.notifications {
            form.follow(options, status: notificationController?.status ?? reminderStatus.detail)
        }
        guard let panel, panel.isOpen else { return }
        panel.view.show(panelState(now: now))
    }

    private func panelState(now: Date) -> PanelState {
        let prefs = preferences ?? Preferences()
        let zone = activeInputs?.timeZone ?? .current
        panelDate.timeZone = zone
        let mosque: MosqueTimetable
        if let inputs = activeInputs, !inputs.offsets.isZero {
            mosque = .matched
        } else if activeInputs != nil, let saved = prefs.mosques.first {
            mosque = .paused(home: saved.place.zone)
        } else {
            mosque = .calculated
        }
        let place = PanelPlace.make(preferences: prefs, location: location.state, blocked: location.permissionBlocked,
                                    zone: .current, mosque: mosque, now: now, clock: timeFormatter.string(from:))
        return PanelState.make(snapshot: snapshot, next: currentStop, now: now, zone: zone, place: place,
                               notifications: reminderStatus, mosque: mosque,
                               waiting: waitingForTravelLocation, clock: timeFormatter.string(from:), date: panelDate.string(from:))
    }

    private var reminderStatus: PanelNotifications {
        guard preferences?.notifications.isEnabled == true else { return .off }
        let controller = notificationController
        if controller?.authorizationStatus == .denied { return .denied }
        if preserveLegacyReminders { return .checkingLocation }
        if activeInputs == nil { return .paused }
        if let controller, controller.status.hasPrefix("Some reminders could not be scheduled") {
            return .failed(controller.status)
        }
        return .on
    }

    private func performLocationAction() {
        switch panel?.view.state?.place.action {
        case .retry, .refresh: refreshLocation()
        case .edit: showSettings()
        case .allow:
            panel?.close()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!)
        case .useHere: showSettings()
        case .confirmZone:
            if let fix = panel?.view.state?.place.confirmation { location.confirmZone(for: fix) }
        case .waiting, nil: break
        }
    }

    private func toggleNotifications() {
        guard var draft = preferences else { return }
        store.toggleNotifications(in: &draft.notifications)
        preferences = draft
        store.save(draft)
        update(refreshNotifications: true, requestNotificationPermission: draft.notifications.isEnabled)
    }

    func menuWillOpen(_ menu: NSMenu) {
        installMenuActions()
        menuIsOpen = true
        update()
        notificationController?.refreshAuthorization { [weak self] in self?.update(refreshNotifications: true) }
    }

    func menuDidClose(_ menu: NSMenu) { menuIsOpen = false }

    private func refreshMenu(now: Date) {
        var lines = ["Today’s prayers"]
        func row(_ text: String) { lines.append(text) }
        confirmItem?.isHidden = true
        let next = snapshot?.nextPrayer(at: now)
        if let today = snapshot?.today {
            for name in PrayerName.allCases {
                if let prayer = today.prayers.first(where: { $0.name == name }) {
                    row("\(name.rawValue)\(prayer == next ? " →" : "")    \(timeFormatter.string(from: prayer.time))")
                } else { row("\(name.rawValue)    —") }
            }
        } else {
            for name in PrayerName.allCases { row("\(name.rawValue)    —") }
        }
        if let next, let snapshot, snapshot.today?.prayers.contains(next) != true {
            row("Next: \(snapshot.nextDayLabel(for: next, at: now)) · \(timeFormatter.string(from: next.time))")
        }
        if activeInputs != nil, snapshot?.today == nil || next == nil {
            row("A timetable is unavailable for this date. Check your location and calculation in Settings.")
        }
        if let today = snapshot?.today {
            for notice in today.unavailableReasons { row(notice) }
            for warning in today.offsetWarnings { row("\(warning) Using the calculated start. Adjust it in Settings.") }
        }
        if let preferences {
            if let inputs = activeInputs {
                let source = preferences.locationMode == .automatic ? "Automatic" : (preferences.locationLabel.isEmpty ? "Manual" : preferences.locationLabel)
                row(String(format: "%@: %.4f, %.4f", source, inputs.point.latitude, inputs.point.longitude))
                row("Time zone: \(inputs.timeZone.identifier) (\(preferences.locationMode == .automatic ? "system" : "manual"))")
            }
            if preferences.locationMode == .automatic {
                row(location.state.guidance(zone: .current, now: now))
                if let fix = location.state.cache {
                    stampFormatter.timeZone = .current
                    row("Last reading: \(stampFormatter.string(from: fix.acquiredAt))")
                    if fix.requirement == .confirmZone, !fix.isStale(at: now), fix.timeZoneIdentifier == TimeZone.current.identifier {
                        row(String(format: "New coordinates: %.4f, %.4f", fix.point.latitude, fix.point.longitude))
                        confirmItem?.title = "Use \(TimeZone.current.identifier) at This Location"
                        confirmItem?.representedObject = fix
                        confirmItem?.isHidden = false
                    }
                }
            }
            row("\(preferences.method.label) · \(preferences.asr == .hanafi ? "Hanafi Asr" : "Standard Asr")")
            if let summary = activeInputs?.offsets.summary { row("Mosque offsets here: \(summary) min") }
            else if activeInputs != nil, !preferences.mosques.isEmpty { row("Mosque offsets are saved for another location.") }
            if preferences.notifications.isEnabled {
                if activeInputs == nil {
                    row(preserveLegacyReminders ? "Keeping previously scheduled reminders while checking your location." :
                        "Reminders paused. Confirm your location or enter it in Settings.")
                } else { row(notificationController?.status ?? "Checking notifications…") }
            }
        } else { row("Location not configured.") }
        // Keep action items and unchanged rows in place while NSMenu is tracking.
        while informationItems.count > lines.count { menu.removeItem(informationItems.removeLast()) }
        for (index, line) in lines.enumerated() {
            if index == informationItems.count {
                let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
                item.isEnabled = false
                if index == 0 {
                    item.attributedTitle = NSAttributedString(string: line, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
                }
                menu.insertItem(item, at: index)
                informationItems.append(item)
            } else if informationItems[index].title != line { informationItems[index].title = line }
        }
        refreshItem?.isEnabled = preferences?.locationMode == .automatic && location.state.activeID == nil
    }

    private func installMenuActions() {
        menu.removeAllItems()
        informationItems.removeAll()
        menu.addItem(.separator())
        confirmItem = action("", selector: #selector(confirmTimeZone(_:)))
        confirmItem?.isHidden = true
        refreshItem = action("Refresh Location", selector: #selector(refreshLocation))
#if DEBUG
        menu.addItem(testLocationItem())
#endif
        action("Settings…", selector: #selector(showSettings), key: ",")
        action("PrayBar Website…", selector: #selector(openWebsite))
        action("Quit", selector: #selector(quit), key: "q")
    }
#if DEBUG
    // Test builds only. Release builds have no such menu.
    private static let testLocations: [(String, LocationProvider.TestLocation?)] = [
        ("Real Location", nil),
        ("Amman", .place(GeoPoint(latitude: 31.9539, longitude: 35.9106))),
        ("Zarqa · 20 km from Amman", .place(GeoPoint(latitude: 32.0728, longitude: 36.0880))),
        ("London", .place(GeoPoint(latitude: 51.5072, longitude: -0.1276))),
        ("Riyadh", .place(GeoPoint(latitude: 24.7136, longitude: 46.6753))),
        ("Every Lookup Fails", .failing),
    ]
    private func testLocationItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Test Location", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for (index, option) in Self.testLocations.enumerated() {
            let entry = NSMenuItem(title: option.0, action: #selector(chooseTestLocation(_:)), keyEquivalent: "")
            entry.target = self; entry.tag = index
            entry.state = location.testLocation == option.1 ? .on : .off
            submenu.addItem(entry)
        }
        item.submenu = submenu
        item.isEnabled = preferences?.locationMode == .automatic
        return item
    }
    @objc private func chooseTestLocation(_ sender: NSMenuItem) {
        location.testLocation = Self.testLocations[sender.tag].1
        guard preferences?.locationMode == .automatic, !paused else { return }
        location.cancel(); location.refresh()
    }
#endif
    @discardableResult private func action(_ title: String, selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self; menu.addItem(item); return item
    }
    @objc private func refreshLocation() { if preferences?.locationMode == .automatic { location.refresh() } }
    @objc private func confirmTimeZone(_ sender: NSMenuItem) {
        guard let fix = sender.representedObject as? LocationFix else { return }
        location.confirmZone(for: fix)
    }
    @objc private func openWebsite() {
        NSWorkspace.shared.open(URL(string: "https://praybar.com/")!)
    }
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
        let context = SettingsTimetableContext(automaticWasActive: preferences?.locationMode == .automatic)
        context.notificationStatus = notificationController?.status
        settingsContext = context
        let view = SettingsView(details: menu, checkForUpdates: openWebsite, preferences: preferences ?? Preferences(), context: context, refresh: { [weak self] in self?.refreshLocation() }, save: { [weak self] draft, login in
            self?.save(draft, launchAtLogin: login)
        }, close: { [weak self] in self?.settingsWindow?.close() })
        window.contentView = NSHostingView(rootView: view)
        settingsForm = view.form
        settingsWindow = window
        window.center(); window.makeKeyAndOrderFront(nil)
        refreshLocation()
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
        let modeChanged = preferences?.locationMode != draft.locationMode
        if modeChanged {
            preserveLegacyReminders = false
            locationRetry.cancel()
            location.cancel()
        }
        preferences = draft
        store.save(draft)
        settingsWindow?.close()
        if modeChanged, draft.locationMode == .automatic, !systemSleeping {
            location.observeZone(.current)
            location.refresh()
        }
        update(refreshNotifications: true, requestNotificationPermission: draft.notifications.isEnabled)
    }
    func windowWillClose(_ notification: Notification) {
        // Destroy the hosted form, including all SwiftUI state. No hidden settings tree.
        settingsWindow?.contentView = nil
        settingsWindow?.delegate = nil
        settingsWindow = nil
        settingsForm = nil
        settingsContext = nil
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        panel?.close()
        let waiting = notificationController?.finishBeforeQuit { sender.reply(toApplicationShouldTerminate: true) }
        return waiting == true ? .terminateLater : .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        scheduler.cancel(); locationRetry.cancel(); location.cancel()
        notificationController?.stop()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        NSStatusBar.system.removeStatusItem(statusItem)
    }
}
@available(macOS 27, *)
extension AppController: @MainActor NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin expandedInterfaceSession: NSStatusItemExpandedInterfaceSession) {
        openPanel()
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        panel?.close()
    }
}
