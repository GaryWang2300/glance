import AppKit
import ScreenCaptureKit

/// A picture of the screen. It is only ever kept in memory.
struct Shot {
    let picture: Picture, image: NSImage, source: String
    /// Where it was on screen, so Glance can point at things in it.
    var frame = CGRect.zero
    var window: CGWindowID?
}

enum CaptureError: LocalizedError {
    case permission, noWindow, failed
    var errorDescription: String? {
        switch self {
        case .permission: "Glance needs permission to see your screen."
        case .noWindow: "There's no open window to look at. Click the one you want, then try again."
        case .failed: "The screen picture didn't work. Try again."
        }
    }
}

enum Capture {
    static let longestSide = 2000.0

    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Windows are listed front to back. Takes the app's front window, skipping tiny helper windows.
    static func frontWindow(in list: [[String: Any]], app: pid_t?, me: pid_t) -> CGWindowID? {
        func usable(_ w: [String: Any]) -> Bool {
            guard w[kCGWindowLayer as String] as? Int == 0, let b = w[kCGWindowBounds as String] as? [String: Any],
                  let width = b["Width"] as? Double, let height = b["Height"] as? Double else { return false }
            return width >= 120 && height >= 80 && (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 && owner(w) != me
        }
        func owner(_ w: [String: Any]) -> pid_t? { (w[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) }
        let good = list.filter(usable)
        let pick = good.first { app != nil && owner($0) == app } ?? good.first
        return (pick?[kCGWindowNumber as String] as? Int).map(CGWindowID.init)
    }

    static func window(of app: pid_t?) async throws -> Shot {
        guard allowed else { throw CaptureError.permission }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let id = frontWindow(in: list, app: app, me: getpid()) else { throw CaptureError.noWindow }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.noWindow }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        var shot = try await take(filter, size: filter.contentRect.size, scale: Double(filter.pointPixelScale), area: nil,
                                  source: window.owningApplication?.applicationName ?? "Window")
        shot.window = id
        shot.frame = await MainActor.run { frame(of: id) } ?? .zero
        return shot
    }

    /// Everything one app shows on its screen, including its menus and pop-ups, and nothing from other apps.
    static func app(_ pid: pid_t) async throws -> Shot {
        let (filter, area, name) = try await view(of: pid)
        // Without an exact area, macOS zooms in on the app's windows, and clicks would land in the wrong place.
        var shot = try await take(filter, size: area.size, scale: Double(filter.pointPixelScale), area: CGRect(origin: .zero, size: area.size), source: name)
        shot.frame = area
        return shot
    }

    private static func view(of pid: pid_t) async throws -> (SCContentFilter, CGRect, String) {
        guard allowed else { throw CaptureError.permission }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let mine = list.filter { ($0[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid }
        let screen: (CGRect, CGDirectDisplayID)? = await MainActor.run {
            let f = frontWindow(in: mine, app: pid, me: getpid()).flatMap { frame(of: $0) }
            func overlap(_ s: NSScreen) -> CGFloat { let r = f.map { s.frame.intersection($0) } ?? .zero; return r.isNull ? 0 : r.width * r.height }
            let s = f == nil ? NSScreen.screens.first : NSScreen.screens.max { overlap($0) < overlap($1) }
            return s.flatMap { s in (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID).map { (s.frame, $0) } }
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let (area, id) = screen, let display = content.displays.first(where: { $0.displayID == id }),
              let app = content.applications.first(where: { $0.processID == pid }) else { throw CaptureError.noWindow }
        // By window, because another copy of the same app would be included otherwise.
        let windows = content.windows.filter { $0.owningApplication?.processID == pid }
        return (SCContentFilter(display: display, including: windows), area, app.applicationName)
    }

    /// Waits until the app stops changing on screen, but never longer than `most` seconds.
    static func settle(_ pid: pid_t, least: Double, most: Double) async throws {
        let end = Date().addingTimeInterval(most)
        try await Task.sleep(for: .seconds(least))
        var old = await small(pid)
        while Date() < end {
            try await Task.sleep(for: .milliseconds(old == nil ? 200 : 60))
            let new = await small(pid)
            if let old, let new, same(old, new) { return }
            old = new
        }
    }

    /// Asks for the windows again each time, so a menu that just opened counts too.
    private static func small(_ pid: pid_t) async -> [UInt8]? {
        guard let (filter, area, _) = try? await view(of: pid) else { return nil }
        let c = SCStreamConfiguration()
        (c.width, c.height) = (480, max(1, Int(480 * area.height / max(area.width, 1))))
        c.sourceRect = CGRect(origin: .zero, size: area.size)
        c.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: c) else { return nil }
        return gray(image)
    }

    static func gray(_ image: CGImage) -> [UInt8]? {
        var dots = [UInt8](repeating: 0, count: image.width * image.height)
        let ok = dots.withUnsafeMutableBytes { b in
            guard let g = CGContext(data: b.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            g.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        return ok ? dots : nil
    }

    /// A blinking cursor is allowed; anything bigger counts as a change.
    static func same(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        var changed = 0
        for i in a.indices where abs(Int(a[i]) - Int(b[i])) > 20 { changed += 1 }
        return changed <= 12
    }

    /// Screen areas count from the bottom left; captures count from the top left of their display.
    static func local(_ area: CGRect, in screen: CGRect) -> CGRect {
        CGRect(x: area.minX - screen.minX, y: screen.maxY - area.maxY, width: area.width, height: area.height)
    }

    static func area(_ area: CGRect, on screen: CGRect, display: CGDirectDisplayID) async throws -> Shot {
        guard allowed else { throw CaptureError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = content.displays.first(where: { $0.displayID == display }) else { throw CaptureError.failed }
        let mine = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: d, excludingApplications: mine, exceptingWindows: [])
        var shot = try await take(filter, size: area.size, scale: Double(filter.pointPixelScale), area: local(area, in: screen), source: "Selected area")
        shot.frame = area
        return shot
    }

    /// A window's place on screen right now, or nil if it's closed or hidden.
    @MainActor static func frame(of id: CGWindowID) -> CGRect? {
        guard let main = NSScreen.screens.first?.frame.height,
              let w = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              w[kCGWindowIsOnscreen as String] as? Bool == true, let b = w[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: b) else { return nil }
        return CGRect(x: r.minX, y: main - r.maxY, width: r.width, height: r.height)
    }

    static func pixels(_ size: CGSize, scale: Double) -> (Int, Int) {
        let w = size.width * scale, h = size.height * scale
        let shrink = min(1, longestSide / max(w, h, 1))
        return (max(1, Int((w * shrink).rounded())), max(1, Int((h * shrink).rounded())))
    }

    private static func take(_ filter: SCContentFilter, size: CGSize, scale: Double, area: CGRect?, source: String) async throws -> Shot {
        let c = SCStreamConfiguration()
        (c.width, c.height) = pixels(size, scale: scale)
        if let area { c.sourceRect = area }
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        c.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: c)
        guard let picture = encode(image) else { throw CaptureError.failed }
        return Shot(picture: picture, image: NSImage(cgImage: image, size: size), source: source)
    }

    /// PNG keeps small text sharp. Very large pictures switch to JPEG so Claude accepts them.
    static func encode(_ image: CGImage) -> Picture? {
        let rep = NSBitmapImageRep(cgImage: image)
        if let png = rep.representation(using: .png, properties: [:]), png.count < 3_500_000 { return Picture(data: png, type: "image/png") }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]).map { Picture(data: $0, type: "image/jpeg") }
    }
}

/// Dims every screen and lets you drag a box. Esc or a plain click cancels.
@MainActor final class AreaPicker {
    private var panels: [KeyPanel] = []
    private var done: ((CGRect, NSScreen)?) -> Void = { _ in }
    var isOpen: Bool { !panels.isEmpty }

    func pick(accent: NSColor, _ done: @escaping ((CGRect, NSScreen)?) -> Void) {
        guard !isOpen else { return }
        self.done = done
        for screen in NSScreen.screens {
            let p = KeyPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hidesOnDeactivate = false
            let v = PickView(frame: CGRect(origin: .zero, size: screen.frame.size))
            v.accent = accent
            v.finish = { [weak self] r in
                self?.close(r.map { ($0.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), screen) })
            }
            p.contentView = v
            p.setFrame(screen.frame, display: true)
            p.orderFrontRegardless()
            panels.append(p)
        }
        let mouse = NSEvent.mouseLocation
        let main = panels.first { $0.frame.contains(mouse) } ?? panels.first
        main?.makeKey()
        main?.makeFirstResponder(main?.contentView)
    }

    private func close(_ result: (CGRect, NSScreen)?) {
        panels.forEach { $0.orderOut(nil) }
        panels = []
        done(result)
    }
}

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    static func chat() -> KeyPanel {
        let panel = KeyPanel(contentRect: CGRect(x: 0, y: 0, width: 400, height: 540), styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: true)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true     // Buttons work without taking the keyboard from your app.
        panel.isMovableByWindowBackground = true
        panel.minSize = CGSize(width: 320, height: 320)
        return panel
    }
}

private final class PickView: NSView {
    var finish: (CGRect?) -> Void = { _ in }
    var accent = NSColor.controlAccentColor
    private var start: CGPoint?, box = CGRect.zero

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { finish(nil) } }
    override func rightMouseDown(with e: NSEvent) { finish(nil) }
    override func mouseDown(with e: NSEvent) { start = convert(e.locationInWindow, from: nil); box = .zero }
    override func mouseDragged(with e: NSEvent) {
        guard let s = start else { return }
        let p = convert(e.locationInWindow, from: nil)
        box = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y)).intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) { finish(box.width >= 12 && box.height >= 12 ? box : nil) }

    override func draw(_ dirty: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        if box.width > 0 {
            NSColor.clear.setFill()
            box.fill(using: .copy)
            // A barely visible fill, because macOS lets clicks fall through fully clear areas.
            NSColor.black.withAlphaComponent(0.01).setFill()
            box.fill()
            accent.setStroke()
            let line = NSBezierPath(rect: box.insetBy(dx: -1, dy: -1))
            line.lineWidth = 2
            line.stroke()
        } else {
            let text = NSAttributedString(string: "Drag a box around the problem. Esc cancels.",
                                          attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor.white])
            let size = text.size(), pad = CGSize(width: 18, height: 11)
            let r = CGRect(x: bounds.midX - size.width / 2 - pad.width, y: bounds.maxY - 150, width: size.width + pad.width * 2, height: size.height + pad.height * 2)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
            text.draw(at: CGPoint(x: r.minX + pad.width, y: r.minY + pad.height))
        }
    }
}
