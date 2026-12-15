import AppKit
import BarKit
import PrayBarCore

/// What a press in the panel asks the app to do.
struct PanelActions {
    var location: @MainActor () -> Void = {}
    var retryLocation: @MainActor () -> Void = {}
    var toggleNotifications: @MainActor () -> Void = {}
    var notificationSettings: @MainActor () -> Void = {}
    var settings: @MainActor () -> Void = {}
    var quit: @MainActor () -> Void = {}
}

/// PrayBar's dropdown: BarKit's panel (glass, placement, motion, dismissal, keys, the status item click)
/// holding PrayBar's page. The page is built on each open and released when the panel closes.
@MainActor
final class PrayerPanel {
    let bar: BarPanelController
    var actions = PanelActions()
    /// The state to open with; nil keeps the panel closed.
    var makeState: (() -> PanelState?)?
    var didOpen: (() -> Void)?
    var didClose: (() -> Void)?
    private(set) var page: PrayerPage?

    var isOpen: Bool { bar.isOpen }
    /// What the open panel shows.
    var state: PanelState? { page?.state }

    init(statusItem: BarStatusItem?) {
        bar = BarPanelController(statusItem: statusItem, accessibilityLabel: "PrayBar")
        bar.makeContent = { [weak self] in self?.makePage() }
        bar.didOpen = { [weak self] in self?.didOpen?() }
        bar.didClose = { [weak self] _ in
            self?.page = nil
            self?.didClose?()
        }
    }

    func toggle() { bar.toggle() }
    func open() { bar.open() }
    func close() { bar.close() }

    /// Updates the open panel in place; rows that appear or go slide, and the panel follows.
    func show(_ state: PanelState) {
        guard bar.isOpen else { return }
        page?.show(state, animated: true)
    }

    private func makePage() -> NSView? {
        guard let state = makeState?() else { return nil }
        let page = PrayerPage(actions: actions)
        page.show(state, animated: false)
        self.page = page
        return page.column
    }
}

/// The panel's one page, from top to bottom: the header and date, the card, the location and what
/// it needs, notifications, then Settings and Quit.
@MainActor
final class PrayerPage {
    let column: BarColumn
    let header = BarHeader(title: "Prayer Times")
    let card = PrayerCard(width: BarMetrics.contentWidth)
    /// One row, one action: what it does depends on the place (`LocationAction`), named at its trailing edge.
    let location = BarRow(title: "", leading: .symbol("location.fill"), trailing: .value(""))
    /// Shown while location is blocked, beside the row that opens Location Services.
    let retry = BarRow(title: "Try Again", leading: .symbol("arrow.clockwise"))
    let notifications: BarSwitchRow
    /// Shown while notifications are blocked.
    let notificationSettings = BarRow(title: "Notification Settings…", leading: .symbol("arrow.up.forward.app"))
    let settings = BarRow(title: "Settings…", leading: .symbol("gearshape"), trailing: .shortcut(key: ",", modifiers: .command))
    let quit = BarRow(title: "Quit PrayBar", leading: .symbol("power"), trailing: .shortcut(key: "q", modifiers: .command))
    private(set) var state: PanelState?

    init(actions: PanelActions) {
        notifications = BarSwitchRow(title: "Notifications", leading: .symbol("bell")) { _ in actions.toggleNotifications() }
        location.onPress = { actions.location() }
        // The trailing word is what a press does ("Try Again"), so a long place name gives way to it.
        location.valueIsAction = true
        retry.onPress = { actions.retryLocation() }
        notificationSettings.onPress = { actions.notificationSettings() }
        settings.onPress = { actions.settings() }
        quit.onPress = { actions.quit() }
        retry.setAccessibilityLabel("Try Again to refresh location")
        notificationSettings.setAccessibilityLabel("Open notification settings")
        column = BarColumn([header, BarGroup([card]), BarDivider(), location, retry, notifications, notificationSettings,
                            BarDivider(), settings, quit])
    }

    func show(_ value: PanelState, animated: Bool) {
        let old = state
        guard old != value else { return }
        state = value
        if old?.heading != value.heading { header.setTitle(value.heading) }
        if old?.date != value.date {
            header.setValue(value.date)
            header.toolTip = "\(value.heading), \(value.date)"
        }
        let oldHeight = card.frame.height
        card.show(value)
        if old?.place != value.place { show(place: value.place) }
        if old?.notifications != value.notifications {
            let choice = value.notifications
            notifications.text = choice.title
            notifications.setOn(choice != .off)
            notifications.setAccessibilityLabel("Prayer notifications. " + choice.title)
            notifications.toolTip = choice.detail
            notifications.setAccessibilityHelp(choice.detail)
        }
        let retryShown = value.place.action == .allow
        let settingsShown = value.notifications == .denied
        guard oldHeight != card.frame.height || retry.isHidden == retryShown || notificationSettings.isHidden == settingsShown else { return }
        column.update(animated: animated) {
            retry.isHidden = !retryShown
            notificationSettings.isHidden = !settingsShown
        }
    }

    private func show(place: PanelPlace) {
        let verb: String
        switch place.action {
        case .edit: verb = "Edit"
        case .retry: verb = "Try Again"
        case .allow: verb = "Settings…"
        case .confirmZone: verb = "Confirm"
        case .useHere: verb = "Use Here"
        case .refresh: verb = "Refresh"
        case .waiting: verb = ""
        }
        let title = place.title + place.detail
        location.text = title
        location.setLeading(.symbol(place.symbol))
        location.setTrailing(.value(verb))
        location.isEnabled = place.action != .waiting
        // VoiceOver reads the trailing verb as the row's value; "Settings…" alone would be vague.
        location.setAccessibilityLabel(place.action == .allow ? title + ". Open Location Services in System Settings" : title)
        location.toolTip = [title, place.explanation].joined(separator: "\n")
        location.setAccessibilityHelp(place.explanation)
    }
}
