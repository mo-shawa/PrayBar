import AppKit
import BarKit
import BarKitTesting
@testable import PrayBarAppSupport

extension AppController {
    /// Keeps a test's panel on a simulated display and its Settings window unshown, so no test puts a
    /// window on screen or activates the test runner.
    func offscreen() -> AppController {
        panelSetup = { BarOffscreen.use($0) }
        showsWindows = false
        return self
    }
}

extension PrayerPanel {
    /// The open panel's page. Tests read it only while the panel is open.
    var view: PrayerPage {
        guard let page else { fatalError("The panel isn't open") }
        return page
    }
}

/// An open panel for `state`, offscreen, with every action recorded by name.
@MainActor
func openPanel(_ state: PanelState, record: ((String) -> Void)? = nil) -> PrayerPanel {
    let panel = PrayerPanel(statusItem: nil)
    BarOffscreen.use(panel.bar)
    panel.makeState = { state }
    if let record {
        panel.actions = PanelActions(location: { record("location") }, retryLocation: { record("retry") },
                                     toggleNotifications: { record("toggle") },
                                     notificationSettings: { record("notification settings") },
                                     settings: { record("settings") }, quit: { record("quit") })
    }
    panel.open()
    return panel
}
