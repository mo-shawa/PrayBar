// Run with the bundle ID of an already-running, isolated build and its panel closed.
// WindowServer routes every click. Accessibility only locates and verifies its target.
import AppKit
import ApplicationServices

struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, key as CFString, &value)
    return value
}

func buttonCenter(pid: pid_t) throws -> CGPoint {
    let app = AXUIElementCreateApplication(pid)
    guard let bar = attribute(app, kAXExtrasMenuBarAttribute),
          let items = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement],
          let button = items.first(where: { attribute($0, kAXRoleAttribute) as? String == kAXMenuBarItemRole }),
          let position = attribute(button, kAXPositionAttribute),
          let size = attribute(button, kAXSizeAttribute) else { throw CheckFailure("Cannot locate status item") }
    var origin = CGPoint.zero, extent = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &origin)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    let p = CGPoint(x: origin.x + extent.width / 2, y: origin.y + extent.height / 2)
    var hit: AXUIElement?, owner: pid_t = 0
    AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit)
    guard let hit, AXUIElementGetPid(hit, &owner) == .success, owner == pid else {
        throw CheckFailure("Another item covers the isolated build's button")
    }
    return p
}

func panelVisible(pid: pid_t) throws -> Bool {
    guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else {
        throw CheckFailure("WindowServer unavailable")
    }
    return windows.contains { window in
        guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
              let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
        return rect.size == CGSize(width: 304, height: 312)
    }
}

func check() throws {
    guard CommandLine.arguments.count == 2, let id = CommandLine.arguments.last,
          id.hasPrefix("dev.personal.PrayBar."), id != "dev.personal.PrayBar.panelpreview",
          NSRunningApplication.runningApplications(withBundleIdentifier: id).count == 1,
          let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
          let url = app.bundleURL, !url.path.hasPrefix("/Applications/") else {
        throw CheckFailure("Pass the bundle ID of one running, isolated PrayBar test build")
    }
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess(), let original = CGEvent(source: nil)?.location else {
        throw CheckFailure("This test needs Accessibility and permission to post desktop events")
    }
    let pid = app.processIdentifier
    guard try !panelVisible(pid: pid) else { throw CheckFailure("Start with the panel closed") }
    let source = CGEventSource(stateID: .hidSystemState)
    func post(_ kind: CGEventType, at point: CGPoint) {
        CGEvent(mouseEventSource: source, mouseType: kind, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    defer { post(.mouseMoved, at: original) }
    for (index, expected) in [true, false, true, false].enumerated() {
        let point = try buttonCenter(pid: pid)
        post(.mouseMoved, at: point)
        post(.leftMouseDown, at: point)
        usleep(15_000)
        post(.leftMouseUp, at: point)
        // Past both fades and the remote menu-bar host's forwarded action.
        usleep(550_000)
        let actual = try panelVisible(pid: pid)
        print("Click \(index + 1) at \(point): \(actual ? "open" : "closed")")
        guard actual == expected else { throw CheckFailure("Expected panel \(expected ? "open" : "closed") after click \(index + 1)") }
    }
}

do { try check() } catch { fputs("\(error)\n", stderr); exit(1) }
