import AppKit
import BarKit
import PrayBarCore

/// PrayBar's own colours, for the next-prayer summary and the day's timeline. Everything around the
/// card uses the family's system colours.
enum PanelColor {
    static func adaptive(_ light: NSColor, _ dark: NSColor, contrast: NSColor? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua, .darkAqua, .aqua])
            if let contrast, match == .accessibilityHighContrastDarkAqua || match == .accessibilityHighContrastAqua { return contrast }
            return match == .darkAqua || match == .accessibilityHighContrastDarkAqua ? dark : light
        }
    }
    static let label = adaptive(.black.withAlphaComponent(0.87), .white.withAlphaComponent(0.94), contrast: .labelColor)
    static let secondary = adaptive(.black.withAlphaComponent(0.64), .white.withAlphaComponent(0.69), contrast: .labelColor)
    static let track = adaptive(.black.withAlphaComponent(0.11), .white.withAlphaComponent(0.11), contrast: .secondaryLabelColor)
    static let blue = adaptive(.init(srgbRed: 0, green: 0.478, blue: 1, alpha: 1), .init(srgbRed: 0.039, green: 0.518, blue: 1, alpha: 1))
    static let next = adaptive(.init(srgbRed: 0, green: 0.349, blue: 0.718, alpha: 1), .init(srgbRed: 0.506, green: 0.729, blue: 1, alpha: 1), contrast: .linkColor)
    static let dot = adaptive(.init(srgbRed: 0.596, green: 0.635, blue: 0.678, alpha: 1), .init(srgbRed: 0.384, green: 0.4, blue: 0.463, alpha: 1))
    static let hollow = adaptive(.init(srgbRed: 0.843, green: 0.878, blue: 0.91, alpha: 1), .init(srgbRed: 0.224, green: 0.235, blue: 0.282, alpha: 1))
}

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

private class CardPart: BarFlippedView {
    convenience init(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        self.init(frame: NSRect(x: x, y: y, width: width, height: height))
    }
}

/// One typographic line centred in its line box. The clock's day mark ("⁺¹") is set smaller and raised.
private final class CardLabel: CardPart {
    private var line = NSAttributedString()
    private var size: CGFloat = 13
    private var alignment: NSTextAlignment = .left

    convenience init(_ frame: NSRect, size: CGFloat, alignment: NSTextAlignment = .left) {
        self.init(frame: frame)
        self.size = size
        self.alignment = alignment
        setAccessibilityElement(false)
    }

    func set(_ text: String, weight: NSFont.Weight = .regular, color: NSColor = PanelColor.label, dayMark: String = "") {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        let value = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: dayMark.isEmpty ? size : 22, weight: weight),
            .foregroundColor: color, .paragraphStyle: style])
        if !dayMark.isEmpty {
            value.append(NSAttributedString(string: dayMark, attributes: [.font: NSFont.systemFont(ofSize: 12), .baselineOffset: 6,
                                                                          .foregroundColor: color, .paragraphStyle: style]))
        }
        guard !line.isEqual(to: value) else { return }
        line = value
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let height = line.size().height
        line.draw(in: NSRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height))
    }
}

private final class Disc: CardPart {
    var image: NSImage? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        PanelColor.blue.setFill()
        NSBezierPath(ovalIn: bounds).fill()
        guard let image = image?.withSymbolConfiguration(.init(paletteColors: [.white])),
              image.size.width > 0, image.size.height > 0 else { return }
        let box = bounds.insetBy(dx: 6.5, dy: 6.5)
        let scale = min(1, box.width / image.size.width, box.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

private final class DayLine: CardPart {
    var next: Int?
    var progress = 0.0

    /// One column per stop; the track runs between the first and last columns' centres.
    private var column: CGFloat { bounds.width / CGFloat(TimetableStop.timeline.count) }

    override func draw(_ dirtyRect: NSRect) {
        let track = NSRect(x: column / 2, y: 21.5, width: bounds.width - column, height: 2)
        PanelColor.track.setFill()
        NSBezierPath(roundedRect: track, xRadius: 1, yRadius: 1).fill()
        PanelColor.blue.withAlphaComponent(0.55).setFill()
        NSRect(x: track.minX, y: track.minY, width: track.width * progress, height: 2).fill()
        for i in TimetableStop.timeline.indices {
            let dot = NSRect(x: column / 2 - 3.5 + column * CGFloat(i), y: 19, width: 7, height: 7)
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

private final class StopView: CardPart {
    let name = CardLabel(NSRect(x: 0, y: 0, width: 46, height: 14), size: 11, alignment: .center)
    let clock = CardLabel(NSRect(x: 0, y: 31, width: 46, height: 15), size: 12, alignment: .center)

    convenience init(index: Int, width: CGFloat) {
        self.init(frame: NSRect(x: CGFloat(index) * width, y: 0, width: width, height: 46))
        name.frame.size.width = width
        clock.frame.size.width = width
        addSubview(name)
        addSubview(clock)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }
}

/// The next prayer, its disc, countdown and clock, over the day's six stops. PrayBar's own part, shown
/// inside a `BarGroup`; it draws no background of its own. Its content sits on the family's text
/// edges, 14 from the glass: the disc on the leading one, the clock's text on the trailing one.
final class PrayerCard: BarFlippedView {
    static let height: CGFloat = 114
    /// The card's content column: a row's width less the family's text inset on each side.
    private static let content = BarMetrics.contentWidth - BarMetrics.inset * 2

    private let summary = CardPart(BarMetrics.inset, 10, content, 35)
    private let disc = Disc(0, 2.5, 30, 30)
    private let name = CardLabel(NSRect(x: 40, y: 0, width: 138, height: 19), size: 15)
    private let countdown = CardLabel(NSRect(x: 40, y: 19, width: 138, height: 16), size: 12)
    private let time = CardLabel(NSRect(x: content - 86, y: 2.5, width: 86, height: 30), size: 25, alignment: .right)
    private let timeline = DayLine(BarMetrics.inset, 59, content, 46)
    private let stops = TimetableStop.timeline.indices.map {
        StopView(index: $0, width: content / CGFloat(TimetableStop.timeline.count))
    }
    private var state: PanelState?

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        addSubview(summary)
        addSubview(timeline)
        summary.addSubview(disc)
        for field in [name, countdown, time] { summary.addSubview(field) }
        for stop in stops { timeline.addSubview(stop) }
        summary.setAccessibilityElement(true)
        summary.setAccessibilityRole(.staticText)
        summary.setAccessibilityChildren([])
        timeline.setAccessibilityElement(true)
        timeline.setAccessibilityRole(.group)
        timeline.setAccessibilityLabel("Daily timetable")
        timeline.setAccessibilityChildren(stops)
        setAccessibilityChildren([summary, timeline])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: Self.height) }

    /// What VoiceOver and the tooltip say for the next prayer.
    var summaryDescription: String? { summary.accessibilityValue() as? String }

    func show(_ value: PanelState) {
        let old = state
        guard old != value else { return }
        state = value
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
            disc.image = NSImage(systemSymbolName: value.stop?.symbol ?? "clock", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        }
        if old == nil || old?.stop != value.stop || old?.times != value.times || old?.otherDates != value.otherDates {
            let prior = old?.stop.flatMap { TimetableStop.timeline.firstIndex(of: $0) }
            for (i, view) in stops.enumerated() {
                guard old == nil || old?.times[i] != value.times[i] || old?.otherDates[i] != value.otherDates[i] || (i == next) != (i == prior) ||
                        (i < (next ?? 0)) != (i < (prior ?? 0)) else { continue }
                let stop = TimetableStop.timeline[i]
                view.name.set(stop.title, weight: i == next ? .semibold : .regular, color: i == next ? PanelColor.next : PanelColor.secondary)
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
    }
}
