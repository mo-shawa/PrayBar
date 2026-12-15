import AppKit
import BarKit
import PrayBarCore

/// The table is read-only. A highlighted row would look like a menu selection.
private enum Ink {
    static let next = NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua]) {
        case .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua: return .linkColor
        case .darkAqua: return NSColor(srgbRed: 0.506, green: 0.729, blue: 1, alpha: 1)
        default: return NSColor(srgbRed: 0, green: 0.349, blue: 0.718, alpha: 1)
        }
    }
}

/// One static text element per event. Keep the clock column fixed even when an
/// adjacent-day marker is needed, or the countdown changes length.
private final class TimetableRow: BarFlippedView {
    static let height: CGFloat = 24
    private let stop: TimetableStop
    private let title = NSTextField(labelWithString: "")
    private let countdown = NSTextField(labelWithString: "")
    private let clock = NSTextField(labelWithString: "")
    private let dayMark = NSTextField(labelWithString: "")

    init(stop: TimetableStop, width: CGFloat) {
        self.stop = stop
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        for field in [title, countdown, clock, dayMark] {
            field.setAccessibilityElement(false)
            field.lineBreakMode = .byTruncatingTail
            addSubview(field)
        }
        title.stringValue = stop.title
        countdown.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        countdown.textColor = Ink.next
        countdown.alignment = .right
        clock.alignment = .right
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityChildren([])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(time: String, date: String?, reserveMark: Bool, remaining: String?, past: Bool) {
        let next = remaining != nil
        let weight: NSFont.Weight = next ? .semibold : .regular
        let secondary = past || stop == .sunrise || time == "—"
        title.font = .systemFont(ofSize: stop == .sunrise ? 12 : 13, weight: weight)
        title.textColor = next ? Ink.next : secondary ? .secondaryLabelColor : .labelColor
        clock.font = .monospacedDigitSystemFont(ofSize: 13, weight: weight)
        clock.textColor = secondary && !next ? .secondaryLabelColor : .labelColor
        let digits = String(time.prefix { !"⁺⁻*".contains($0) })
        clock.stringValue = digits
        dayMark.stringValue = String(time.dropFirst(digits.count))
        dayMark.font = .systemFont(ofSize: 13, weight: weight)
        dayMark.textColor = clock.textColor
        countdown.stringValue = remaining ?? ""

        let left: CGFloat = stop == .sunrise ? 24 : 10
        let right = bounds.width - 10 - (reserveMark ? 16 : 0)
        dayMark.isHidden = date == nil
        if !dayMark.isHidden { dayMark.frame = NSRect(x: right - 2, y: 3, width: 20, height: 18) }
        // A field's intrinsic width excludes its drawing margins on some AppKit versions.
        let clockWidth = ceil(clock.intrinsicContentSize.width) + 2 * BarMetrics.labelPadding
        let line = NSRect(x: left, y: 3, width: ceil(title.intrinsicContentSize.width) + 2 * BarMetrics.labelPadding, height: 18)
        title.frame = line
        clock.frame = NSRect(x: right - clockWidth, y: 3, width: clockWidth, height: 18)
        countdown.frame = NSRect(x: line.maxX + 2, y: 4, width: clock.frame.minX - 3 - line.maxX, height: 17)

        var parts = [stop.title]
        if stop == .sunrise && !next { parts.append("Fajr ends") }
        parts.append(time == "—" ? "unavailable" : digits)
        if let date { parts.append(date) }
        if let remaining { parts += ["next", remaining] }
        let description = parts.joined(separator: ", ")
        setAccessibilityValue(description)
        toolTip = description
    }
}

final class PrayerCard: BarFlippedView {
    private let rows: [TimetableRow]
    private let status = NSTextField(labelWithString: "")
    private var state: PanelState?

    init(width: CGFloat) {
        rows = TimetableStop.timeline.map { TimetableRow(stop: $0, width: width) }
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 8 + CGFloat(rows.count) * TimetableRow.height))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Daily timetable")
        status.font = .systemFont(ofSize: 13, weight: .medium)
        status.frame = NSRect(x: 10, y: 7, width: width - 20, height: 18)
        addSubview(status)
        for row in rows { addSubview(row) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ value: PanelState) {
        let old = state
        guard old != value else { return }
        state = value
        let next = value.stop.flatMap { TimetableStop.timeline.firstIndex(of: $0) }
        let layoutChanged = old == nil || old?.stop != value.stop || old?.times != value.times || old?.otherDates != value.otherDates
        if next == nil {
            status.stringValue = "\(value.name) · \(value.countdown)"
            status.toolTip = status.stringValue
        }
        if layoutChanged {
            status.isHidden = next != nil
            let available = value.times.contains { $0 != "—" }
            var visible: [NSView] = status.isHidden ? [] : [status]
            for row in rows {
                row.isHidden = !available
                if available {
                    row.setFrameOrigin(NSPoint(x: 0, y: 4 + CGFloat(visible.count) * TimetableRow.height))
                    visible.append(row)
                }
            }
            setFrameSize(NSSize(width: frame.width, height: 8 + CGFloat(visible.count) * TimetableRow.height))
            setAccessibilityChildren(visible)
        }
        for (i, row) in rows.enumerated() where !row.isHidden {
            guard layoutChanged || (next == i && old?.countdown != value.countdown) else { continue }
            // Fajr remains current until sunrise.
            let past = next.map { i < $0 && value.stop != .sunrise } ?? true
            row.show(time: value.times[i], date: value.otherDates[i], reserveMark: value.otherDates.contains { $0 != nil },
                     remaining: i == next ? value.countdown : nil, past: past)
        }
    }
}
