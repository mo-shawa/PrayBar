import AppKit
import PrayBarCore

extension TimetableStop {
    var symbol: String {
        switch self {
        case .prayer(.fajr): return "sun.horizon"
        case .sunrise: return "sunrise"
        case .prayer(.dhuhr): return "sun.max"
        case .prayer(.asr): return "sun.min"
        case .prayer(.maghrib): return "sunset"
        case .prayer(.isha): return "moon.stars"
        }
    }
}

private final class Card: PanelPart {
    override func draw(_ dirtyRect: NSRect) {
        PanelColor.fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }
}

private final class Disc: PanelPart {
    override func draw(_ dirtyRect: NSRect) {
        PanelColor.blue.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

private final class DayLine: PanelPart {
    var next: Int?
    var progress = 0.0
    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x: 23, y: 21.5, width: 230, height: 2)
        PanelColor.divider.setFill()
        NSBezierPath(roundedRect: track, xRadius: 1, yRadius: 1).fill()
        PanelColor.blue.withAlphaComponent(0.55).setFill()
        NSRect(x: track.minX, y: track.minY, width: track.width * progress, height: 2).fill()
        for i in TimetableStop.timeline.indices {
            let dot = NSRect(x: 19.5 + 46 * CGFloat(i), y: 19, width: 7, height: 7)
            let active = next == i
            let past = next.map { i < $0 } ?? false
            if active {
                PanelColor.blue.withAlphaComponent(0.23).setFill()
                NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3)).fill()
            }
            let hollow = TimetableStop.timeline[i] == .sunrise
            (active ? PanelColor.blue : (past || hollow ? PanelColor.secondary : PanelColor.dot)).setFill()
            NSBezierPath(ovalIn: dot).fill()
            if hollow {
                PanelColor.hollow.setFill()
                NSBezierPath(ovalIn: dot.insetBy(dx: 1.5, dy: 1.5)).fill()
            }
        }
    }
}

private final class StopView: PanelPart {
    let name = PanelLabel(.init(x: 0, y: 0, width: 46, height: 14), size: 11, alignment: .center)
    let clock = PanelLabel(.init(x: 0, y: 31, width: 46, height: 15), size: 12, alignment: .center)
    init(index: Int) {
        super.init(frame: NSRect(x: CGFloat(index) * 46, y: 0, width: 46, height: 46))
        addSubview(name)
        addSubview(clock)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class PanelView: PanelPart {
    static let size = NSSize(width: 304, height: 312)
    let location = PanelRow(y: 171, title: "", symbol: "location.fill")
    let notifications = PanelRow(y: 201, title: "Notifications", symbol: "bell")
    let settings = PanelRow(y: 244, title: "Settings…", symbol: "gearshape", shortcut: "⌘,")
    let quit = PanelRow(y: 274, title: "Quit PrayBar", symbol: "power", shortcut: "⌘Q")
    let locationRetry = PanelAction(frame: .init(x: 164, y: 171, width: 65, height: 30), label: "Try Again to refresh location")
    let notificationSettings = PanelAction(frame: .init(x: 192, y: 201, width: 65, height: 30), label: "Open notification settings")
    var controls: [PanelAction] { [location, locationRetry, notifications, notificationSettings, settings, quit] }

    private let header = PanelPart(8, 8, 288, 30)
    private let heading = PanelLabel(.init(x: 6, y: 7, width: 140, height: 16), size: 13)
    private let date = PanelLabel(.init(x: 150, y: 7, width: 132, height: 16), size: 12, alignment: .right)
    private let card = Card(8, 40, 288, 114)
    private let summary = PanelPart(6, 10, 276, 35)
    private let disc = Disc(6, 2.5, 30, 30)
    private let glyph = PanelSymbol(frame: .init(x: 6.5, y: 6.5, width: 17, height: 17))
    private let name = PanelLabel(.init(x: 46, y: 0, width: 138, height: 19), size: 15)
    private let countdown = PanelLabel(.init(x: 46, y: 19, width: 138, height: 16), size: 12)
    private let time = PanelLabel(.init(x: 194, y: 2.5, width: 76, height: 30), size: 25, alignment: .right)
    private let timeline = DayLine(6, 59, 276, 46)
    private let stops = TimetableStop.timeline.indices.map(StopView.init)
    private let refresh = PanelSymbol(frame: .init(x: 265, y: 7.5, width: 15, height: 15))
    private let switchSlot = PanelPart(256, 7.5, 26, 15)
    private var toggle: NSSwitch?
    // Neutral tint over live glass keeps text contrast close to Option A on vivid wallpapers.
    private let glassTint = PanelColor.adaptive(.init(srgbRed: 0.92, green: 0.91, blue: 0.91, alpha: 0.5),
                                               .init(srgbRed: 0.094, green: 0.094, blue: 0.118, alpha: 0.67))
    private(set) var state: PanelState?

    init() {
        super.init(frame: .init(origin: .zero, size: Self.size))
        let firstRule = PanelRule(8, 158, 288, 13), secondRule = PanelRule(8, 231, 288, 13)
        for (id, view) in [("header", header), ("card", card), ("rule1", firstRule), ("location", location),
                           ("notifications", notifications), ("rule2", secondRule), ("settings", settings), ("quit", quit)] as [(String, NSView)] {
            view.identifier = .init(id)
            addSubview(view)
        }
        for (button, id, title) in [(locationRetry, "locationRetry", "Try Again"), (notificationSettings, "notificationSettings", "Settings…")] {
            button.identifier = .init(id)
            let link = PanelLabel(button.bounds, size: 12, alignment: .center)
            link.set(title, color: PanelColor.link)
            button.addSubview(link)
            button.toolTip = button.accessibilityLabel()
            button.isHidden = true
            addSubview(button)
        }
        header.addSubview(heading)
        header.addSubview(date)
        card.addSubview(summary)
        card.addSubview(timeline)
        summary.addSubview(disc)
        disc.addSubview(glyph)
        glyph.contentTintColor = .white
        for field in [name, countdown, time] { summary.addSubview(field) }
        for stop in stops { timeline.addSubview(stop) }
        for view in [header, summary] {
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.staticText)
            view.setAccessibilityChildren([])
        }
        timeline.setAccessibilityRole(.group)
        timeline.setAccessibilityElement(true)
        timeline.setAccessibilityLabel("Daily timetable")
        timeline.setAccessibilityChildren(stops)
        card.setAccessibilityChildren([summary, timeline])
        glyph.setAccessibilityElement(false)
        refresh.image = panelSymbol("arrow.clockwise", size: 12)
        refresh.contentTintColor = PanelColor.secondary
        refresh.setAccessibilityElement(false)
        location.addSubview(refresh)
        notifications.addSubview(switchSlot)
        for row in controls { row.setAccessibilityChildren([]) }
        notifications.setAccessibilityRole(.checkBox)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else {
            toggle?.removeFromSuperview()
            toggle = nil
            return
        }
        guard toggle == nil else { return }
        let toggle = NSSwitch()
        self.toggle = toggle
        toggle.controlSize = .mini
        toggle.sizeToFit()
        // macOS 27 supplies a 54 × 24 alignment box even for a mini switch.
        // Fit its centered 36 × 16 track to the prototype, retaining native artwork.
        let box = toggle.bounds
        switchSlot.bounds = box.size == NSSize(width: 54, height: 24) ? box.insetBy(dx: 9, dy: 4) : box
        switchSlot.addSubview(toggle)
        toggle.setAccessibilityElement(false)
        toggle.state = state != nil && state?.notifications != .off ? .on : .off
    }

    override func draw(_ dirtyRect: NSRect) {
        glassTint.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
    }

    func show(_ value: PanelState) {
        let old = state
        guard old != value else { return }
        if old?.heading != value.heading { heading.set(value.heading, weight: .semibold) }
        if old?.date != value.date { date.set(value.date, color: PanelColor.secondary) }
        if old?.heading != value.heading || old?.date != value.date {
            let description = "\(value.heading), \(value.date)"
            header.setAccessibilityValue(description)
            header.toolTip = description
        }
        if old?.name != value.name { name.set(value.name, weight: .semibold) }
        let clock = value.clock.prefix(while: { !"⁺⁻*".contains($0) })
        if old?.clock != value.clock { time.set(String(clock), weight: .light, dayMark: String(value.clock.dropFirst(clock.count))) }
        if old?.countdown != value.countdown { countdown.set(value.countdown, color: PanelColor.secondary) }
        let next = value.stop.flatMap { TimetableStop.timeline.firstIndex(of: $0) }
        if old?.countdown != value.countdown || old?.clock != value.clock || old?.name != value.name || old?.otherDates != value.otherDates {
            let prefix = value.stop == nil ? "" : "Next: "
            let date = next.flatMap { value.otherDates[$0] }.map { ", " + $0 } ?? ""
            let description = "\(prefix)\(value.name), \(value.countdown), \(clock)\(date)"
            summary.setAccessibilityValue(description)
            summary.toolTip = description
        }
        if old == nil || old?.stop != value.stop {
            glyph.image = panelSymbol(value.stop?.symbol ?? "clock", size: 15)
        }
        if old == nil || old?.stop != value.stop || old?.times != value.times || old?.otherDates != value.otherDates {
            let prior = old?.stop.flatMap { TimetableStop.timeline.firstIndex(of: $0) }
            for (i, view) in stops.enumerated() {
                guard old == nil || old?.times[i] != value.times[i] || old?.otherDates[i] != value.otherDates[i] || (i == next) != (i == prior) ||
                        (i < (next ?? 0)) != (i < (prior ?? 0)) else { continue }
                let stop = TimetableStop.timeline[i]
                view.name.set(stop.title, weight: i == next ? .semibold : .regular, color: i == next ? PanelColor.link : PanelColor.secondary)
                view.clock.set(value.times[i], weight: i == next ? .semibold : .regular, color: i < (next ?? 0) ? PanelColor.secondary : PanelColor.label)
                let clock = String(value.times[i].prefix(while: { !"⁺⁻*".contains($0) }))
                let description = stop.title + ", " + clock + (value.otherDates[i].map { ", " + $0 } ?? "")
                view.toolTip = description
                view.setAccessibilityValue(description + (i == next ? ", next" : "") + (stop == .sunrise ? ", Fajr ends" : ""))
            }
        }
        if old == nil || timeline.next != next || timeline.progress != value.progress {
            timeline.next = next
            timeline.progress = value.progress
            timeline.needsDisplay = true
        }
        if old?.place != value.place { show(place: value.place) }
        if old?.notifications != value.notifications {
            let choice = value.notifications
            notifications.text.set(choice.title)
            toggle?.state = choice == .off ? .off : .on
            notifications.setAccessibilityLabel("Prayer notifications. " + choice.title)
            notifications.setAccessibilityValue(choice == .off ? 0 : 1)
            notifications.toolTip = choice.detail
            notifications.setAccessibilityHelp(choice.detail)
        }
        let retryVisible = value.place.action == .allow
        let settingsVisible = value.notifications == .denied
        if old == nil || (old?.place.action == .allow) != retryVisible || (old?.notifications == .denied) != settingsVisible {
            locationRetry.isHidden = !retryVisible
            notificationSettings.isHidden = !settingsVisible
            setAccessibilityChildren([header, summary, timeline] + controls.filter { !$0.isHidden })
            if locationRetry.isHidden, window?.firstResponder === locationRetry {
                window?.makeFirstResponder(location.isEnabled ? location : notifications)
            } else if notificationSettings.isHidden, window?.firstResponder === notificationSettings {
                window?.makeFirstResponder(notifications)
            }
        }
        state = value
    }

    private func show(place: PanelPlace) {
        let action: String
        switch place.action {
        case .edit: action = "Edit"
        case .retry: action = "Try Again"
        case .allow: action = "Settings…"
        case .confirmZone: action = "Confirm"
        case .useHere: action = "Use Here"
        case .refresh, .waiting: action = ""
        }
        location.text.set(place.title, detail: place.action == .allow ? "" : place.detail)
        location.hint.set(action, color: PanelColor.link)
        location.icon.image = panelSymbol(place.symbol, size: 14)
        location.isEnabled = place.action != .waiting
        refresh.isHidden = place.action != .refresh
        let verb: String
        switch place.action {
        case .allow: verb = "Open Location Services in System Settings"
        case .refresh: verb = "Refresh location"
        default: verb = action
        }
        location.setAccessibilityLabel([place.title + place.detail, verb].filter { !$0.isEmpty }.joined(separator: ". "))
        location.toolTip = [place.title + place.detail, place.explanation].joined(separator: "\n")
        location.setAccessibilityHelp(place.explanation)
    }
}
