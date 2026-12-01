import AppKit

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
    static let fill = adaptive(.black.withAlphaComponent(0.045), .white.withAlphaComponent(0.065))
    static let hover = adaptive(.black.withAlphaComponent(0.06), .white.withAlphaComponent(0.085))
    static let divider = adaptive(.black.withAlphaComponent(0.11), .white.withAlphaComponent(0.11), contrast: .secondaryLabelColor)
    static let blue = adaptive(.init(srgbRed: 0, green: 0.478, blue: 1, alpha: 1), .init(srgbRed: 0.039, green: 0.518, blue: 1, alpha: 1))
    static let link = adaptive(.init(srgbRed: 0, green: 0.349, blue: 0.718, alpha: 1), .init(srgbRed: 0.506, green: 0.729, blue: 1, alpha: 1), contrast: .linkColor)
    static let dot = adaptive(.init(srgbRed: 0.596, green: 0.635, blue: 0.678, alpha: 1), .init(srgbRed: 0.384, green: 0.4, blue: 0.463, alpha: 1))
    static let hollow = adaptive(.init(srgbRed: 0.843, green: 0.878, blue: 0.91, alpha: 1), .init(srgbRed: 0.224, green: 0.235, blue: 0.282, alpha: 1))
}

class PanelPart: NSView {
    override var isFlipped: Bool { true }
    convenience init(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
        self.init(frame: NSRect(x: x, y: y, width: width, height: height))
    }
}

/// Draw a single typographic line centered in its Option A line box. The trailing
/// action owns a separate box, so a long place name can only truncate its own text.
final class PanelLabel: PanelPart {
    private var line = NSAttributedString()
    private let size: CGFloat
    private let alignment: NSTextAlignment

    init(_ frame: NSRect, size: CGFloat, alignment: NSTextAlignment = .left) {
        self.size = size
        self.alignment = alignment
        super.init(frame: frame)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ text: String, weight: NSFont.Weight = .regular, color: NSColor = PanelColor.label, detail: String = "", dayMark: String = "") {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        let value = NSMutableAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: dayMark.isEmpty ? size : 22, weight: weight),
                                                                          .foregroundColor: color, .paragraphStyle: style])
        if !dayMark.isEmpty {
            value.append(NSAttributedString(string: dayMark, attributes: [.font: NSFont.systemFont(ofSize: 12), .baselineOffset: 6,
                                                                          .foregroundColor: color, .paragraphStyle: style]))
        }
        if !detail.isEmpty {
            value.append(NSAttributedString(string: detail, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                                                          .foregroundColor: PanelColor.secondary, .paragraphStyle: style]))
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

/// App-owned image slot, drawn at the symbol's natural aspect ratio.
final class PanelSymbol: PanelPart {
    var image: NSImage? { didSet { needsDisplay = true } }
    var contentTintColor = PanelColor.label { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        guard let image = image?.withSymbolConfiguration(.init(paletteColors: [contentTintColor])),
              image.size.width > 0, image.size.height > 0 else { return }
        let scale = min(1, bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

func panelSymbol(_ name: String, size: CGFloat) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .regular))
}

class PanelAction: NSButton {
    private var hover = false
    private var tracking: NSTrackingArea?
    var invoke: (() -> Void)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }

    init(frame: NSRect, label: String) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        focusRingType = .exterior
        setButtonType(.momentaryPushIn)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        target = self
        action = #selector(press)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func press() { invoke?() }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func sendAction(_ action: Selector?, to target: Any?) -> Bool {
        guard isEnabled, !isHidden, window?.ignoresMouseEvents == false else { return false }
        return super.sendAction(action, to: target)
    }
    override func accessibilityPerformPress() -> Bool { sendAction(action, to: target) }
    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (hover || isHighlighted) {
            PanelColor.hover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
    }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 7, yRadius: 7).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking); self.tracking = nil }
        guard window != nil else { return }
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hover = false; updateTrackingAreas() }
    }
    override func mouseEntered(with event: NSEvent) { hover = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hover = false; needsDisplay = true }
}

final class PanelRow: PanelAction {
    let icon = PanelSymbol(frame: NSRect(x: 6, y: 6, width: 18, height: 18))
    let text = PanelLabel(NSRect(x: 32, y: 0, width: 188, height: 30), size: 13)
    let hint = PanelLabel(NSRect(x: 224, y: 0, width: 58, height: 30), size: 12, alignment: .right)
    init(y: CGFloat, title: String, symbol: String, shortcut: String = "") {
        super.init(frame: NSRect(x: 8, y: y, width: 288, height: 30), label: title)
        icon.image = panelSymbol(symbol, size: 14)
        icon.contentTintColor = PanelColor.label
        icon.setAccessibilityElement(false)
        for view in [icon, text, hint] { addSubview(view) }
        text.set(title)
        hint.set(shortcut, color: PanelColor.secondary)
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class PanelRule: PanelPart {
    override func draw(_ dirtyRect: NSRect) {
        PanelColor.divider.setFill()
        NSRect(x: 6, y: 6, width: bounds.width - 12, height: 1 / (window?.backingScaleFactor ?? 1)).fill()
    }
}
