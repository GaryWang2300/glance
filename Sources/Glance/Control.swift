import AppKit
import ApplicationServices
import Carbon.HIToolbox

struct StepFailure: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

/// Carries out approved steps with the mouse and keyboard.
@MainActor enum Control {
    static let tag: Int64 = 0x474C4E43
    static var allowed: Bool { AXIsProcessTrusted() }
    /// macOS keeps moving this permission. Its name in System Settings, and how to turn it on.
    static let accessPlace: (name: String, how: String) = {
        if #available(macOS 27.3, *) { return ("System & App Protection Override", "In System Settings, under Privacy & Security, open System & App Protection Override. Click +, pick Glance, then Override System Protections.") }
        if #available(macOS 27, *) { return ("Device Control and Data Access", "In System Settings, under Privacy & Security, open Device Control and Data Access and add Glance.") }
        return ("Accessibility", "In System Settings, under Privacy & Security, open Accessibility and turn on Glance.")
    }()
    static func requestAccess() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    // MARK: Apps

    static func findApp(_ name: String, in folders: [String] = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/System/Library/CoreServices", NSHomeDirectory() + "/Applications"]) -> URL? {
        let want = name.lowercased().replacingOccurrences(of: ".app", with: "")
        let all = folders.flatMap { f in ((try? FileManager.default.contentsOfDirectory(atPath: f)) ?? []).filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: f).appendingPathComponent($0) } }
        func title(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent.lowercased() }
        if let exact = all.first(where: { title($0) == want }) { return exact }
        let close = all.filter { title($0).split(separator: " ").contains(Substring(want)) }
        return close.count == 1 ? close[0] : nil         // several matches would be a guess
    }

    static func open(_ name: String) async throws {
        guard let url = findApp(name) else { throw StepFailure("No single app called \(name) was found.") }
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: c)
    }

    static func quit(_ name: String) throws {
        let want = name.lowercased()
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.activationPolicy == .regular && $0.localizedName?.lowercased() == want }) else { throw StepFailure("\(name) isn't open.") }
        app.terminate()         // The polite way: the app can still ask about unsaved work.
    }

    static func closeWindow(of pid: pid_t) throws {
        guard let window = attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute), let button = attribute(window, kAXCloseButtonAttribute),
              AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else { throw StepFailure("This window has no close button I can use.") }
    }

    private static func attribute(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// What macOS says is at a spot in one app, such as "Send". `p` counts from the top left of the main screen.
    static func target(at p: CGPoint, in pid: pid_t) -> Target {
        var found: AXUIElement?
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.7)
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &found) == .success, var e = found else { return Target() }
        let place = frame(e) ?? .zero
        // The words can belong to the button around the thing that was hit.
        var words: [String] = [], hit = ""
        for level in 0..<3 {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
            if level == 0 { hit = role as? String ?? "" }
            if ["AXWindow", "AXWebArea", "AXScrollArea", "AXGroup"].contains(role as? String ?? ""), !words.isEmpty { break }
            for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] + (role as? String == kAXStaticTextRole ? [kAXValueAttribute] : []) {
                var v: CFTypeRef?
                if AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let s = v as? String, !s.isEmpty, !words.contains(s) { words.append(String(s.prefix(80))) }
            }
            if role as? String == kAXButtonRole { break }
            guard let up = attribute(e, kAXParentAttribute) else { break }
            e = up
        }
        return Target(words: words.joined(separator: " "), role: hit, frame: place.offsetBy(dx: -p.x, dy: -p.y))
    }

    private static func frame(_ e: AXUIElement) -> CGRect? {
        var a: CFTypeRef?, b: CFTypeRef?, spot = CGPoint.zero, size = CGSize.zero
        guard AXUIElementCopyAttributeValue(e, kAXPositionAttribute as CFString, &a) == .success, AXUIElementCopyAttributeValue(e, kAXSizeAttribute as CFString, &b) == .success,
              let a, let b, CFGetTypeID(a) == AXValueGetTypeID(), CFGetTypeID(b) == AXValueGetTypeID(),
              AXValueGetValue(a as! AXValue, .cgPoint, &spot), AXValueGetValue(b as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: spot, size: size)
    }

    /// The box that typing would go into. Nil when the app won't say.
    static func focus(in pid: pid_t) -> Target? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.7)
        guard let field = attribute(app, kAXFocusedUIElementAttribute) else { return nil }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role)
        return Target(role: role as? String ?? "", frame: frame(field) ?? .zero)
    }

    private static func value(in pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var v: CFTypeRef?
        guard let field = attribute(app, kAXFocusedUIElementAttribute), AXUIElementCopyAttributeValue(field, kAXValueAttribute as CFString, &v) == .success else { return nil }
        return v as? String
    }

    /// You used the real mouse or keyboard just now. Glance's own clicks and keys don't count.
    static var userIsActive: Bool {
        [CGEventType.mouseMoved, .leftMouseDown, .leftMouseDragged, .rightMouseDown, .scrollWheel, .keyDown]
            .contains { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < 0.5 }
    }

    /// A short wait that Stop can't cut off, so a click or a paste is never left half done.
    static func pause(_ ms: Int) async { await Task.detached { try? await Task.sleep(for: .milliseconds(ms)) }.value }

    /// Whether text is selected where typing would go. Nil when the app won't say.
    static func hasSelection(in pid: pid_t) -> Bool? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.7)
        guard let field = attribute(app, kAXFocusedUIElementAttribute) else { return nil }
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &v) == .success, let v, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        return AXValueGetValue(v as! AXValue, .cfRange, &range) ? range.length > 0 : nil
    }

    /// The app whose window would get a click here. Skips Glance, the Dock and the menu bar.
    static func owner(at p: CGPoint, in list: [[String: Any]], me: pid_t) -> pid_t? {
        list.first { w in
            guard let layer = w[kCGWindowLayer as String] as? Int, 0..<20 ~= layer, (w[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  (w[kCGWindowOwnerPID as String] as? Int) != Int(me), let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return false }
            return r.contains(p)
        }.flatMap { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) }
    }

    // MARK: Mouse and keyboard

    /// Screen spots count from the bottom left; mouse events count from the top left of the main screen.
    static func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - p.y) }

    private static func post(_ e: CGEvent?) { e?.setIntegerValueField(.eventSourceUserData, value: tag); e?.post(tap: .cgSessionEventTap) }

    static func click(_ p: CGPoint, double: Bool) async {
        let source = CGEventSource(stateID: .privateState)
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left))
        await pause(60)
        for n in 1...(double ? 2 : 1) {
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                post(e)
                await pause(30)
            }
        }
    }

    static func scroll(_ direction: String, at p: CGPoint?) {
        if let p { post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)) }
        let n: Int32 = direction == "up" ? 12 : -12
        post(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: n, wheel2: 0, wheel3: 0))
    }

    static func press(_ code: Int, _ flags: NSEvent.ModifierFlags) {
        var f: CGEventFlags = []
        if flags.contains(.command) { f.insert(.maskCommand) }
        if flags.contains(.shift) { f.insert(.maskShift) }
        if flags.contains(.option) { f.insert(.maskAlternate) }
        if flags.contains(.control) { f.insert(.maskControl) }
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
            e?.flags = f
            post(e)
        }
    }

    /// Pastes, then puts your clipboard back. Pasting keeps a new line from sending a half-written message.
    /// False if the app says that the text never arrived.
    static func type(_ text: String, in pid: pid_t?) async -> Bool {
        let before = pid.flatMap(value)
        let board = NSPasteboard.general
        let saved = (board.pasteboardItems ?? []).map { i in Dictionary(uniqueKeysWithValues: i.types.compactMap { t in i.data(forType: t).map { (t, $0) } }) }
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setString("", forType: .init("org.nspasteboard.TransientType"))
        board.writeObjects([item])
        let count = board.changeCount
        press(kVK_ANSI_V, .command)
        // The old clipboard may only come back once the app has taken the new text.
        for _ in 0..<10 {
            await pause(50)
            if let now = pid.flatMap(value), now != before, now.contains(text) { break }
        }
        let after = pid.flatMap(value), arrived = before == nil || after == nil || after != before || text.isEmpty
        guard board.changeCount == count else { return arrived }
        board.clearContents()
        let old = saved.filter { !$0.isEmpty }.map { types in let i = NSPasteboardItem(); types.forEach { i.setData($1, forType: $0) }; return i }
        if !old.isEmpty { board.writeObjects(old) }
        return arrived
    }
}
