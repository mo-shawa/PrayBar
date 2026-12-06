import AppKit
import ScreenCaptureKit
import XCTest
@testable import PrayBarAppSupport

/// Set PRAYBAR_PANEL_EVIDENCE to a directory to also capture the live WindowServer
/// composition. Optional backdrop-{light,dark}.png files provide a repeatable wallpaper.
final class PanelRenderTests: XCTestCase {
    @MainActor func testAllFramesAreIdenticalInBothAppearances() async throws {
        _ = NSApplication.shared
        let directory = ProcessInfo.processInfo.environment["PRAYBAR_PANEL_EVIDENCE"].map { URL(fileURLWithPath: $0) }
        let panel = PanelController(button: nil)
        let backdrop = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        defer { panel.close(); backdrop.orderOut(nil) }
        var measurements: [String: [String: [CGFloat]]] = [:]
        var reference: [String: [CGFloat]]?
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            panel.window.appearance = NSAppearance(named: appearance)
            if let directory {
                panel.open(PanelFixture.normal.state())
                if let retina = NSScreen.screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor }) {
                    panel.window.setFrame(PanelController.windowFrame(around: PanelController.frame(center: retina.visibleFrame.midX, visible: retina.visibleFrame)), display: true)
                }
                let frame = panel.window.frame
                backdrop.level = NSWindow.Level(rawValue: panel.window.level.rawValue - 1)
                backdrop.setFrame(frame.insetBy(dx: -16, dy: -16), display: false)
                let image = NSImageView(frame: .init(origin: .zero, size: backdrop.frame.size))
                image.image = NSImage(contentsOf: directory.appendingPathComponent("backdrop-\(theme).png"))
                image.imageScaling = .scaleAxesIndependently
                backdrop.backgroundColor = theme == "light" ? .lightGray : .darkGray
                backdrop.contentView = image
                backdrop.orderFrontRegardless()
                panel.window.orderFrontRegardless()
                try await Task.sleep(nanoseconds: 350_000_000)
            } else {
                panel.window.contentView = panel.view
            }
            for fixture in PanelFixture.allCases {
                let key = "\(fixture.rawValue)-\(theme)"
                panel.view.show(fixture.state())
                panel.view.layoutSubtreeIfNeeded()
                func coords(_ rect: NSRect) -> [CGFloat] { [rect.minX, rect.minY, rect.width, rect.height] }
                var frames = ["panel": coords(panel.view.bounds), "window": coords(panel.window.frame)]
                func record(_ view: NSView, path: String) {
                    for (i, child) in view.subviews.enumerated() {
                        let key = path + "/" + (child.identifier?.rawValue ?? String(i))
                        frames[key] = coords(child.convert(child.bounds, to: panel.view))
                        // Measure each icon and switch slot. AppKit's private glyphs have different aspect ratios.
                        if !(child is NSSwitch || child is NSImageView) { record(child, path: key) }
                    }
                }
                record(panel.view, path: "")
                XCTAssertEqual(frames, reference ?? frames, key)
                reference = reference ?? frames
                measurements[key] = frames
                if let directory {
                    guard #available(macOS 14.4, *) else { throw XCTSkip("Own-window capture requires macOS 14.4") }
                    panel.window.displayIfNeeded()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    try await capture(panel.window, backdrop: backdrop, to: directory.appendingPathComponent("\(key).png"))
                }
            }
        }
        if let directory {
            let json = try JSONSerialization.data(withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: directory.appendingPathComponent("frames.json"))
            if #available(macOS 14.4, *) {
                let frame = panel.window.frame
                panel.close()
                try await Task.sleep(nanoseconds: 250_000_000)
                panel.window.appearance = NSAppearance(named: .accessibilityHighContrastDarkAqua)
                panel.open(PanelFixture.lookupFailed.state())
                panel.window.setFrame(frame, display: true)
                try await Task.sleep(nanoseconds: 300_000_000)
                try await capture(panel.window, backdrop: backdrop, to: directory.appendingPathComponent("reopened-dark.png"))
            }
            backdrop.orderOut(nil)
            try await verifyDisplays(panel, directory: directory)
        }
    }

    @MainActor func testKeyboardActionsAndDismissal() throws {
        _ = NSApplication.shared
        let panel = PanelController(button: nil)
        panel.open(PanelFixture.normal.state())
        defer { panel.close() }
        var actions: [String] = []
        panel.view.notifications.invoke = { actions.append("toggle") }
        panel.view.settings.invoke = { actions.append("settings") }
        panel.view.quit.invoke = { actions.append("quit") }
        panel.window.dismiss = { actions.append("dismiss") }
        func key(_ code: UInt16, text: String, flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                                       timestamp: 0, windowNumber: panel.window.windowNumber,
                                                       context: nil, characters: text, charactersIgnoringModifiers: text,
                                                       isARepeat: false, keyCode: code))
            if flags.contains(.command) { XCTAssertTrue(panel.window.performKeyEquivalent(with: event)) }
            else { panel.window.sendEvent(event) }
        }
        try key(48, text: "\t")
        XCTAssertTrue(panel.window.firstResponder === panel.view.location)
        try key(125, text: "")
        XCTAssertTrue(panel.window.firstResponder === panel.view.notifications)
        try key(49, text: " ")
        try key(48, text: "\t", flags: .shift)
        XCTAssertTrue(panel.window.firstResponder === panel.view.location)
        try key(126, text: "")
        XCTAssertTrue(panel.window.firstResponder === panel.view.quit)
        try key(36, text: "\r")
        try key(43, text: ",", flags: .command)
        try key(12, text: "q", flags: .command)
        try key(53, text: "\u{1b}")
        panel.view.show(PanelFixture.notificationsDenied.state())
        panel.view.notificationSettings.invoke = { actions.append("notification settings") }
        panel.window.makeFirstResponder(panel.view.notifications)
        try key(48, text: "\t")
        XCTAssertTrue(panel.window.firstResponder === panel.view.notificationSettings)
        try key(36, text: "\r")
        panel.view.show(PanelFixture.deniedNoLocation.state())
        let location = panel.view.location, retry = panel.view.locationRetry
        location.invoke = { actions.append("location settings") }
        retry.invoke = { actions.append("retry location") }
        panel.window.makeFirstResponder(panel.window)
        try key(48, text: "\t")
        XCTAssertTrue(panel.window.firstResponder === location)
        try key(36, text: "\r")
        try key(48, text: "\t")
        XCTAssertTrue(panel.window.firstResponder === retry)
        try key(36, text: "\r")
        XCTAssertEqual(actions, ["toggle", "quit", "settings", "quit", "dismiss", "notification settings", "location settings", "retry location"])
        let hint = location.hint.convert(location.hint.bounds, to: panel.view)
        let text = location.text.convert(location.text.bounds, to: panel.view)
        let labelWidth = ("Check location" as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)]).width
        XCTAssertLessThan(text.minX + labelWidth, retry.frame.minX)
        XCTAssertLessThan(retry.frame.maxX, hint.minX)
        for (box, control) in [(retry.frame, retry), (hint, location as PanelAction)] {
            let point = panel.view.convert(.init(x: box.midX, y: box.midY), to: panel.view.superview)
            XCTAssertTrue(panel.view.hitTest(point) === control)
        }
    }

    /// Runs with the capture harness, so routine tests never order windows on a user's desktop.
    @MainActor private func verifyDisplays(_ panel: PanelController, directory: URL) async throws {
        let screens = NSScreen.screens
        var placements: [String] = []
        for screen in screens {
            for x in [screen.visibleFrame.minX + 1, screen.visibleFrame.midX, screen.visibleFrame.maxX - 1] {
                panel.close()
                try await Task.sleep(nanoseconds: 250_000_000)
                XCTAssertNil(panel.window.contentView)
                XCTAssertNil(panel.view.window)
                panel.open(PanelFixture.normal.state(), mouse: NSPoint(x: x, y: screen.frame.maxY - 1))
                let expected = PanelController.windowFrame(around: PanelController.frame(center: x, visible: screen.visibleFrame))
                XCTAssertEqual(panel.window.frame, expected)
                placements.append("\(screen.localizedName) at \(screen.backingScaleFactor)×, pointer x=\(x), window \(panel.window.frame)")
            }
        }
        let outside = NSWindow(contentRect: NSRect(x: 80, y: 100, width: 40, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        outside.orderFrontRegardless()
        defer { outside.orderOut(nil) }
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: outside.windowNumber,
                                                     context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        NSApp.sendEvent(click)
        XCTAssertFalse(panel.isOpen, "Outside click closes the live panel")
        try await Task.sleep(nanoseconds: 250_000_000)
        func layerCounts(_ view: NSView) -> Int {
            (view.layer == nil ? 0 : 1) + view.subviews.reduce(0) { $0 + layerCounts($1) }
        }
        XCTAssertEqual(layerCounts(panel.view), 0)
        placements.append("Ordered out: \(!panel.window.isVisible). Content detached: \(panel.window.contentView == nil). Views with backing layers in detached timetable: \(layerCounts(panel.view)).")
        try placements.joined(separator: "\n").write(to: directory.appendingPathComponent("displays.txt"), atomically: true, encoding: .utf8)
    }

    @available(macOS 14.4, *)
    @MainActor private func capture(_ window: NSWindow, backdrop: NSWindow, to url: URL) async throws {
        let content = try await SCShareableContent.currentProcess
        let screen = try XCTUnwrap(window.screen)
        let id = try XCTUnwrap(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32)
        let display = try XCTUnwrap(content.displays.first { $0.displayID == id })
        let windows = content.windows.filter { [window.windowNumber, backdrop.windowNumber].contains(Int($0.windowID)) }
        XCTAssertEqual(windows.count, 2)
        let filter = SCContentFilter(display: display, including: windows)
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: window.frame.minX - screen.frame.minX, y: screen.frame.maxY - window.frame.maxY,
                                   width: window.frame.width, height: window.frame.height)
        config.width = Int(window.frame.width * screen.backingScaleFactor)
        config.height = Int(window.frame.height * screen.backingScaleFactor)
        config.scalesToFit = true
        config.showsCursor = false
        let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]))
        try data.write(to: url)
    }
}
