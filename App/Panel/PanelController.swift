import AppKit
import QuartzCore

final class TimetablePanel: NSPanel {
    var dismiss: (() -> Void)?
    var command: ((String) -> Bool)?
    var rows: [PanelAction] = []
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { if !ignoresMouseEvents { dismiss?() } }
    override func accessibilityPerformCancel() -> Bool {
        guard !ignoresMouseEvents else { return false }
        dismiss?()
        return true
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard !ignoresMouseEvents else { return false }
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let key = event.charactersIgnoringModifiers, command?(key) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard !ignoresMouseEvents else { return }
        let enabled = rows.filter { $0.isEnabled && !$0.isHidden }
        guard !enabled.isEmpty else { super.keyDown(with: event); return }
        let index = enabled.firstIndex { $0 === firstResponder }
        switch event.keyCode {
        case 53: dismiss?()
        case 36, 76, 49:
            if let index { enabled[index].performClick(nil) }
        case 48, 125, 126:
            let backward = event.keyCode == 126 || (event.keyCode == 48 && event.modifierFlags.contains(.shift))
            let i = (index ?? (backward ? 0 : -1)) + (backward ? -1 : 1)
            makeFirstResponder(enabled[(i + enabled.count) % enabled.count])
        default: super.keyDown(with: event)
        }
    }

    // AppKit normally filters Tab according to the system's full-keyboard-access
    // preference. A menu always offers all its commands.
    override func sendEvent(_ event: NSEvent) {
        guard !ignoresMouseEvents else { return }
        if event.type == .keyDown, [48, 125, 126, 53, 36, 76, 49].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            keyDown(with: event)
        } else { super.sendEvent(event) }
    }
}

/// The window's clear backdrop around the panel. Clicks reach it only in the margin.
private final class PanelMargin: PanelPart {
    var onClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if bounds.inset(by: PanelController.margin).contains(point) { super.mouseDown(with: event) } else { onClick?() }
    }
}

private extension NSRect {
    /// Shrinks a flipped view's bounds by edge insets.
    func inset(by m: NSEdgeInsets) -> NSRect {
        .init(x: minX + m.left, y: minY + m.top, width: width - m.left - m.right, height: height - m.top - m.bottom)
    }
}

private final class OpaqueSurface: PanelPart {
    override func draw(_ dirtyRect: NSRect) {
        PanelColor.adaptive(.init(white: 0.92, alpha: 1), .init(white: 0.16, alpha: 1)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16).fill()
    }
}

@MainActor
final class PanelController {
    let view = PanelView()
    let window: TimetablePanel
    /// Clear room around the glass for its own shadow; none at the top, which sits against the menu bar.
    /// The window draws no shadow of its own: a key window's system shadow adds a square-cornered
    /// outline that doesn't follow the glass.
    static let margin = NSEdgeInsets(top: 0, left: 28, bottom: 36, right: 28)
    private static let windowSize = NSSize(width: PanelView.size.width + margin.left + margin.right,
                                           height: PanelView.size.height + margin.top + margin.bottom)
    private static let surfaceRect = NSRect(origin: .init(x: margin.left, y: margin.top), size: PanelView.size)
    private let root = PanelMargin(frame: .init(origin: .zero, size: windowSize))
    private var surface: NSView?
    private let solid = OpaqueSurface(frame: surfaceRect)
    private(set) var monitors: [Any] = []
    private(set) var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private weak var button: NSStatusBarButton?
    var isOpen: Bool { !window.ignoresMouseEvents }
    private(set) var pendingDismissal: DispatchWorkItem?
    var didClose: (() -> Void)?

    init(button: NSStatusBarButton?) {
        self.button = button
        let rect = NSRect(origin: .zero, size: Self.windowSize)
        window = TimetablePanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.ignoresMouseEvents = true
        view.setFrameOrigin(Self.surfaceRect.origin)
        // Reduce Transparency swaps the glass, and its shadow, for this opaque surface.
        let shade = NSShadow()
        shade.shadowColor = .black.withAlphaComponent(0.22)
        shade.shadowBlurRadius = 14
        shade.shadowOffset = .init(width: 0, height: -5)
        solid.shadow = shade
        root.addSubview(solid)
        root.addSubview(view)
        window.isFloatingPanel = true
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.setAccessibilityLabel("PrayBar")
        window.rows = view.controls
        view.notificationSettings.invoke = { [weak self] in
            self?.close()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
        }
        window.dismiss = { [weak self] in self?.close() }
        root.onClick = { [weak self] in self?.close() }
        window.command = { [weak self] key in
            switch key {
            case ",": self?.view.settings.invoke?()
            case "q": self?.view.quit.invoke?()
            default: return false
            }
            return true
        }
    }

    /// The window around a panel at `surface`, including the clear shadow margin.
    static func windowFrame(around surface: NSRect) -> NSRect {
        .init(x: surface.minX - margin.left, y: surface.minY - margin.bottom,
              width: surface.width + margin.left + margin.right, height: surface.height + margin.top + margin.bottom)
    }

    /// Where the panel itself (the glass) sits.
    static func frame(center: CGFloat, visible: NSRect) -> NSRect {
        .init(x: min(max(center - PanelView.size.width / 2, visible.minX + 8), visible.maxX - PanelView.size.width - 8),
              y: visible.maxY - 1 - PanelView.size.height, width: PanelView.size.width, height: PanelView.size.height)
    }

    func open(_ state: PanelState, mouse: NSPoint = NSEvent.mouseLocation) {
        guard !isOpen else { return }
        let icon = button.flatMap { button in button.window?.convertToScreen(button.convert(button.bounds, to: nil)) }
        let mouseScreen = NSScreen.screens.first { $0.frame.contains(mouse) && mouse.y >= $0.visibleFrame.maxY - 2 }
        guard let screen = mouseScreen ?? button?.window?.screen ?? NSScreen.main else { return }
        let center: CGFloat
        if let icon, screen.frame.intersects(icon), mouseScreen == nil || icon.insetBy(dx: -2, dy: -2).contains(mouse) {
            center = icon.midX
        } else { center = mouseScreen != nil ? mouse.x : screen.visibleFrame.midX }
        pendingDismissal?.cancel()
        pendingDismissal = nil
        window.ignoresMouseEvents = false
        if surface == nil {
            let material = makeSurface()
            root.addSubview(material, positioned: .below, relativeTo: solid)
            surface = material
        }
        window.contentView = root
        refreshMaterial()
        view.show(state)
        window.setFrame(Self.windowFrame(around: Self.frame(center: center, visible: screen.visibleFrame)), display: false)
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window)
        if #unavailable(macOS 27) { button?.highlight(true) }
        fade(to: 1, duration: 0.16)
        installMonitors()
    }

    func close() {
        guard isOpen else { return }
        window.ignoresMouseEvents = true
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        if #unavailable(macOS 27) { button?.highlight(false) }
        didClose?()
        let dismissal = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingDismissal = nil
            self.window.orderOut(nil)
            self.window.contentView = nil
            // AppKit's glass and switch have private always-backed views. Release
            // their artwork between sessions and keep the actual controls, focus
            // order, labels, timetable, and NSPanel for the next opening.
            self.surface?.removeFromSuperview()
            self.surface = nil
            self.releaseBacking(of: self.root)
        }
        pendingDismissal = dismissal
        fade(to: 0, duration: 0.2) { dismissal.perform() }
    }

    private func makeSurface() -> NSView {
        let rect = Self.surfaceRect
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView(frame: rect)
            glass.style = .regular
            glass.cornerRadius = 16
            return glass
        } else {
            let material = NSVisualEffectView(frame: rect)
            material.material = .popover
            material.blendingMode = .behindWindow
            material.state = .active
            material.wantsLayer = true
            material.layer?.cornerRadius = 16
            material.layer?.masksToBounds = true
            return material
        }
    }

    private func releaseBacking(of view: NSView) {
        for child in view.subviews where child is PanelPart || child is PanelAction {
            releaseBacking(of: child)
        }
        view.layer = nil
    }

    private func fade(to alpha: CGFloat, duration: TimeInterval, completion: (() -> Void)? = nil) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            window.alphaValue = alpha
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: alpha == 1 ? .easeOut : .easeInEaseOut)
            window.animator().alphaValue = alpha
        } completionHandler: { MainActor.assumeIsolated { completion?() } }
    }

    private func refreshMaterial() {
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        solid.isHidden = !opaque
        surface?.isHidden = opaque
    }

    private func installMonitors() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let token = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in self?.close() }) { monitors.append(token) }
        if let token = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] event in
            if let self, event.window !== self.window, event.window !== self.button?.window { self.close() }
            return event
        }) { monitors.append(token) }
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWindow.didResignKeyNotification, object: window, center: .default) { [weak self] _ in self?.close() }
        observe(NSApplication.didResignActiveNotification, center: .default) { [weak self] _ in self?.close() }
        // The nonactivating panel can be key while a different application is frontmost.
        observe(NSWorkspace.didActivateApplicationNotification, center: workspace) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app != .current { self?.close() }
        }
        observe(NSWorkspace.activeSpaceDidChangeNotification, center: workspace) { [weak self] _ in self?.close() }
        observe(NSApplication.didChangeScreenParametersNotification, center: .default) { [weak self] _ in self?.close() }
        observe(NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, center: workspace) { [weak self] _ in self?.refreshMaterial() }
    }

    private func observe(_ name: Notification.Name, object: AnyObject? = nil, center: NotificationCenter, action: @escaping (Notification) -> Void) {
        observers.append((center, center.addObserver(forName: name, object: object, queue: .main) { action($0) }))
    }
}
