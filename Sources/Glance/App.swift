import AVFoundation
import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let store = SettingsStore()
    private lazy var chat = Chat(store: store)
    private let hotkeys = Hotkeys(), picker = AreaPicker(), highlighter = Highlighter()
    private var button: FloatingButton!
    private var tab: EdgeTab!
    /// The chat was pulled out with the tab, so it sits at that side.
    private var pulled = false, pulling = 0.0
    private var item: NSStatusItem!
    private var panel: KeyPanel!
    private var settingsWindow: NSWindow?
    private var lastApp: pid_t?
    private var looking = false, lastEsc = 0.0
    private let recorder = Recorder(), speech = SpeechEngine()
    private var talking: UUID?
    /// The app a step was checked against. It must still be the one that gets the step.
    private var judgedApp: pid_t?, judged = Target()
    private var doubleClicked = false, escMonitor: Any?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.mainMenu = Self.mainMenu()
        lastApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification).sink { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != getpid() else { return }
            self?.lastApp = app.processIdentifier
        }.store(in: &bag)

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        makePanel()
        chat.onPoint = { [weak self] in self?.point($0, $1) }
        chat.judge = { [weak self] in self?.judge($0, $1) ?? .refuse("Glance is closing.") }
        chat.perform = { [weak self] in try await self?.perform($0, $1) }
        chat.$approval.receive(on: RunLoop.main).sink { [weak self] in if $0 != nil { self?.panel.orderFrontRegardless() } }.store(in: &bag)
        button = FloatingButton(store: store, chat: chat, window: { [weak self] in self?.lookAtWindow() }, area: { [weak self] in self?.lookAtArea() },
                                talk: { [weak self] in self?.talk($0) }, menu: { [weak self] in let m = NSMenu(); self?.fill(m); return m })
        tab = EdgeTab(store: store, toggle: { [weak self] in self?.toggleTab() }, pull: { [weak self] in self?.pull($0) })
        store.$settings.receive(on: RunLoop.main).sink { [weak self] in self?.apply($0) }.store(in: &bag)
        store.$settings.map { [$0.windowShortcut, $0.areaShortcut, $0.talkShortcut] }.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] s in
            self?.hotkeys.set([(1, s[0], { if $0 { self?.lookAtWindow() } }), (2, s[1], { if $0 { self?.lookAtArea() } }), (3, s[2], { self?.talk($0) })])
        }.store(in: &bag)
        // Esc twice stops an answer; Esc twice again closes the window.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 53, e.window === panel else { return e }
            escape(e, closes: true)
            return nil
        }
        // Set up again for every job, because it only works if Accessibility was already allowed when it was added.
        chat.$busy.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] in if $0 { self?.watchEsc() } }.store(in: &bag)
        if !Capture.allowed { chat.problem = .permission; showChat() }
    }

    func applicationWillTerminate(_ note: Notification) { store.flush(); chat.reset() }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Clicking the Dock icon, or opening Glance again.
        if !panel.isVisible, store.settings.showTab { toggleTab() } else { showChat() }
        return false
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { let m = NSMenu(); fill(m, dock: true); return m }

    // MARK: Looking

    private func lookAtWindow() {
        let app = lastApp
        look { try await Capture.window(of: app) }
    }

    private func lookAtArea() {
        guard !picker.isOpen, !looking else { return }
        guard Capture.allowed else { chat.problem = .permission; showChat(); return }
        highlighter.clear()
        let wasOpen = panel.isVisible
        panel.orderOut(nil)                 // It might be covering the problem.
        picker.pick(accent: NSColor(hex: store.settings.accent)) { [weak self] result in
            guard let self else { return }
            guard let (area, screen) = result, let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                if wasOpen { panel.orderFrontRegardless() }
                return
            }
            let frame = screen.frame
            look { try await Capture.area(area, on: frame, display: id) }
        }
    }

    private func look(_ take: @escaping () async throws -> Shot) {
        guard !looking else { return }
        looking = true
        highlighter.clear()
        Task {
            defer { looking = false }
            do {
                let shot = try await take()
                if store.settings.flashCapture, shot.frame.width > 0 { highlighter.show(shot.frame, label: "", color: NSColor(hex: store.settings.accent), seconds: 0.7) }
                chat.received(shot)
            } catch { chat.stop(); chat.problem = error as? CaptureError ?? (Capture.allowed ? .failed : .permission) }
            showChat()
        }
    }

    private func point(_ shot: Shot, _ p: Pointer) {
        // Windows move, so ask where this one is now.
        guard let frame = shot.window.map({ Capture.frame(of: $0) }) ?? shot.frame, frame.width > 0 else { return }
        highlighter.show(p.onScreen(frame), label: p.label, color: NSColor(hex: store.settings.accent), seconds: 8)
    }

    /// While Glance works in another app, Esc twice there stops it too. Its own key presses don't count.
    private func watchEsc() {
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 53, chat.busy, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != Control.tag else { return }
            escape(e, closes: false)
        }
    }

    private func escape(_ e: NSEvent, closes: Bool) {
        let quick = e.timestamp - lastEsc < 1
        lastEsc = quick ? 0 : e.timestamp
        highlighter.clear()
        if quick { if chat.busy { chat.stop() } else if closes { hideChat() } }
    }

    // MARK: Talking

    private func talk(_ on: Bool) {
        guard on else { finishTalking(); return }
        guard talking == nil else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { _ in }; return
        default: say("Glance needs the microphone. Turn it on in Settings, under Voice and control."); return
        }
        let mine = UUID()
        talking = mine
        chat.notice = nil
        chat.listening = true
        Task {
            do { try await recorder.start() } catch { _ = await recorder.stop(); talking = nil; chat.listening = false; say(error.localizedDescription) }
        }
        Task { try? await speech.load() }            // Gets ready while you speak.
        Task { try? await Task.sleep(for: .seconds(60)); if talking == mine { finishTalking() } }
    }

    private func finishTalking() {
        guard talking != nil else { return }
        talking = nil
        let app = lastApp, fresh = !panel.isVisible
        Task {
            let samples = await recorder.stop()
            chat.listening = false
            do {
                let words = Name.strip(try await speech.transcribe(samples), name: store.settings.name)
                guard !words.isEmpty else { say("I didn't hear anything. Hold, speak, then let go."); return }
                let shot = Capture.allowed ? try? await Capture.window(of: app) : nil
                chat.heard(words, shot: shot, fresh: fresh)
                showChat(typing: false)
            } catch { say("I couldn't turn that into words: \(error.localizedDescription)") }
        }
    }

    private func say(_ text: String) { chat.notice = text; showChat(typing: false) }

    // MARK: Doing things

    /// Where a click would land, counted from the top left of the main screen.
    private func spot(_ a: Action, _ shot: Shot?) -> CGPoint? {
        guard let x = a.x, let y = a.y, 0...1000 ~= x, 0...1000 ~= y, let shot,
              let f = shot.window.map({ Capture.frame(of: $0) }) ?? shot.frame, f.width > 0 else { return nil }
        return Control.flip(CGPoint(x: f.minX + f.width * x / 1000, y: f.maxY - f.height * y / 1000))
    }

    private func judge(_ a: Action, _ shot: Shot?) -> Verdict {
        judgedApp = lastApp
        if [.click, .type, .key, .scroll, .closeWindow].contains(a.action), !Control.allowed {
            Control.requestAccess()
            return .refuse("Glance needs Accessibility permission to do that. Turn it on in System Settings, then ask again.")
        }
        judged = Target()
        if let pid = lastApp {
            if a.action == .click, let p = spot(a, shot) { judged = Control.target(at: p, in: pid) }
            if a.action == .type { judged.selected = Control.hasSelection(in: pid) ?? doubleClicked }
        }
        return Guardrail.judge(a, app: lastApp.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }, target: judged,
                               secure: IsSecureEventInputEnabled(), policy: store.settings.askFirst)
    }

    private func perform(_ a: Action, _ shot: Shot?) async throws -> Shot? {
        let app = judgedApp
        if [.click, .type, .key, .scroll].contains(a.action) {
            // Keys must go to the app, never into Glance's own window.
            if panel.isKeyWindow { panel.orderOut(nil); panel.orderFrontRegardless() }
            if let app, NSWorkspace.shared.frontmostApplication?.processIdentifier != app {
                if let other = NSRunningApplication(processIdentifier: app) { NSApp.yieldActivation(to: other); other.activate(from: .current) }
                try await Task.sleep(for: .milliseconds(250))
            }
            try await Task.sleep(for: .milliseconds(150))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app else { throw StepFailure("A different app came to the front.") }
        }
        var pause = 0.8
        if a.action != .look { doubleClicked = a.action == .click && a.double == true }
        switch a.action {
        case .openApp: try await Control.open(a.name ?? ""); pause = 1.8
        case .quitApp: try Control.quit(a.name ?? "")
        case .closeWindow: if let app { try Control.closeWindow(of: app) }
        case .openURL: if let u = a.url.flatMap(URL.init(string:)) { NSWorkspace.shared.open(u) }; pause = 2.5
        case .click:
            guard let p = spot(a, shot) else { throw StepFailure("There was no picture to click in. Look first.") }
            // The window may have moved or changed while you were deciding.
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            if let owner = Control.owner(at: p, in: list, me: getpid()), owner != app { throw StepFailure("Another app is covering that spot. Look again.") }
            if let app, Control.target(at: p, in: app) != judged { throw StepFailure("What was there has changed, so I didn't click. Look again.") }
            panel.ignoresMouseEvents = true
            button.letClicksThrough(true)
            tab.letClicksThrough(true)
            await Control.click(p, double: a.double == true)
            try? await Task.sleep(for: .milliseconds(100))
            panel.ignoresMouseEvents = false
            button.letClicksThrough(false)
            tab.letClicksThrough(false)
        case .type: await Control.type(a.text ?? "")
        case .key: if let (code, flags) = Action.parse(keys: a.keys ?? "") { Control.press(code, flags) } else { throw StepFailure("Unknown keys.") }
        case .scroll: Control.scroll(a.direction ?? "down", at: spot(a, shot))
        case .look: pause = 0
        }
        try await Task.sleep(for: .seconds(pause))
        guard let now = lastApp else { return nil }
        return try? await Capture.app(now)
    }

    // MARK: Chat window

    private func makePanel() {
        panel = KeyPanel.chat()
        panel.delegate = self
        let actions = ChatActions(
            window: { [weak self] in self?.lookAtWindow() }, area: { [weak self] in self?.lookAtArea() }, settings: { [weak self] in self?.openSettings() },
            close: { [weak self] in self?.hideChat(); self?.highlighter.clear() },
            allow: { CGRequestScreenCaptureAccess(); Self.openPrivacy() }, relaunch: Self.relaunch,
            point: { [weak self] in self?.point($0, $1) })
        let host = NSHostingView(rootView: ChatView(chat: chat, store: store, actions: actions))
        host.sizingOptions = []
        panel.contentView = host
    }

    private func hideChat() {
        panel.orderOut(nil)
        pulled = false
        tab.chat = nil
    }

    private func toggleTab() {
        if pulled, panel.isVisible { hideChat(); return }
        pulled = true
        slide(from: panel.isVisible ? nil : 40)
    }

    /// Follows the hand while the tab is being dragged.
    private func pull(_ distance: Double?) {
        guard let goal = pulledFrame() else { return }
        if let distance {
            if distance > 0, !panel.isVisible { panel.alphaValue = 0; panel.orderFrontRegardless() }
            pulling = distance
            let left = max(0, goal.width - distance)
            panel.setFrame(goal.offsetBy(dx: store.settings.tabSide == .left ? -left : left, dy: 0), display: true)
            panel.alphaValue = min(1, distance / 160)
        } else if pulling > 60 { pulled = true; slide(from: nil) } else { hideChat(); panel.alphaValue = 1 }
    }

    private func pulledFrame() -> CGRect? {
        let s = store.settings
        return NSScreen.screens.first.map { Place.pulled(s.tabSide, size: CGSize(width: s.chatWidth, height: s.chatHeight), y: s.tabSpot, area: $0.visibleFrame) }
    }

    private func slide(from start: Double?) {
        guard let goal = pulledFrame() else { return }
        if let start { panel.alphaValue = 0; panel.setFrame(goal.offsetBy(dx: store.settings.tabSide == .left ? -start : start, dy: 0), display: true) }
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { c in
            c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            panel.animator().setFrame(goal, display: true)
            panel.animator().alphaValue = 1
        } completionHandler: { [weak self] in MainActor.assumeIsolated { self?.panel.invalidateShadow() } }
        tab.chat = goal
    }

    private func place() {
        if pulled, let f = pulledFrame() { panel.setFrame(f, display: true); tab.chat = f; return }
        let s = store.settings, mouse = NSEvent.mouseLocation, b = button.frame
        let anchor = s.place == .free && s.chatSpot.count == 2 ? CGPoint(x: s.chatSpot[0] + 40, y: s.chatSpot[1] + 40)
            : s.place == .beside ? b.map { CGPoint(x: $0.midX, y: $0.midY) } ?? mouse : mouse
        guard let area = (NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main)?.visibleFrame else { return }
        panel.setFrame(Place.chat(s.place, size: CGSize(width: s.chatWidth, height: s.chatHeight), spot: s.chatSpot, button: b, area: area), display: true)
        panel.invalidateShadow()
    }

    func showChat(typing: Bool = true) {
        if !panel.isVisible { place() }
        panel.orderFrontRegardless()
        if typing { panel.makeKey() }
    }

    private var applied: Settings?
    private func apply(_ s: Settings) {
        let old = applied
        applied = s
        if old?.showInDock != s.showInDock {
            let inSettings = settingsWindow?.isKeyWindow == true
            NSApp.setActivationPolicy(s.showInDock ? .regular : .accessory)
            // Leaving the Dock sends an app to the back.
            if inSettings { DispatchQueue.main.async { [weak self] in self?.openSettings() } }
        }
        item.isVisible = s.showMenuIcon
        item.button?.image = NSImage(systemSymbolName: s.menuIcon, accessibilityDescription: "Glance") ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Glance")
        panel.appearance = s.theme == .system ? nil : NSAppearance(named: s.theme == .dark ? .darkAqua : .aqua)
        guard let old, panel.isVisible, !panel.inLiveResize else { return }
        if pulled, !s.showTab { pulled = false; tab.chat = nil; place() }
        else if pulled, (old.tabSide, old.tabSpot) != (s.tabSide, s.tabSpot) { place() }
        else if old.place != s.place { place() }
        else if (old.chatWidth, old.chatHeight) != (s.chatWidth, s.chatHeight), panel.frame.width != s.chatWidth || panel.frame.height != s.chatHeight { place() }
        if old.cornerRadius != s.cornerRadius { DispatchQueue.main.async { [panel] in panel?.invalidateShadow() } }
    }

    func windowDidEndLiveResize(_ n: Notification) {
        guard n.object as? NSWindow === panel else { return }
        store.settings.chatWidth = panel.frame.width
        if pulled || ![.left, .right].contains(store.settings.place) { store.settings.chatHeight = panel.frame.height }
        if pulled { tab.chat = panel.frame }
        remember()
    }
    func windowDidMove(_ n: Notification) { if n.object as? NSWindow === panel, NSEvent.pressedMouseButtons & 1 == 1, !panel.inLiveResize {
        // Dragged away from the side, so the tab goes back to the edge.
        if pulled, let f = pulledFrame(), abs(panel.frame.minX - f.minX) > 30, panel.alphaValue == 1 { pulled = false; tab.chat = nil }
        remember()
    } }
    private func remember() { if store.settings.place == .free, !pulled, tab.chat == nil, panel.alphaValue == 1 { store.settings.chatSpot = [panel.frame.minX, panel.frame.minY] } }

    // MARK: Menu and settings

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    private func fill(_ menu: NSMenu, dock: Bool = false) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        let s = store.settings
        func add(_ title: String, to m: NSMenu, on: Bool = false, _ shortcut: Shortcut? = nil, _ run: @escaping @MainActor () -> Void) {
            let i = BlockItem(title, run)
            i.state = on ? .on : .off
            if let c = shortcut, c.enabled { i.badge = NSMenuItemBadge(string: Keys.title(c)) }
            m.addItem(i)
        }
        func sub(_ title: String, _ build: (NSMenu) -> Void) {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""), m = NSMenu()
            m.autoenablesItems = false
            build(m)
            i.submenu = m
            menu.addItem(i)
        }
        add("Help with this window", to: menu, s.windowShortcut) { [weak self] in self?.lookAtWindow() }
        add("Help with an area…", to: menu, s.areaShortcut) { [weak self] in self?.lookAtArea() }
        let hold = NSMenuItem(title: "Hold to talk", action: nil, keyEquivalent: "")
        hold.isEnabled = false
        if s.talkShortcut.enabled { hold.badge = NSMenuItemBadge(string: Keys.title(s.talkShortcut)); menu.addItem(hold) }
        add("Open chat", to: menu) { [weak self] in self?.showChat() }
        menu.addItem(.separator())
        sub("AI") { m in for a in AIModel.all { add("\(a.name) (\(a.note))", to: m, on: a.id == s.model) { [store] in store.settings.model = a.id } } }
        sub("Help style") { m in for h in HelpStyle.allCases { add(h.title, to: m, on: h == s.helpStyle) { [store] in store.settings.helpStyle = h } } }
        add("Floating button", to: menu, on: s.showButton) { [store] in store.settings.showButton.toggle() }
        menu.addItem(.separator())
        add("Settings…", to: menu) { [weak self] in self?.openSettings() }
        if !dock { add("Quit Glance", to: menu) { NSApp.terminate(nil) } }
    }

    func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: store, hotkeys: hotkeys)))
            w.title = "Glance"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 760, height: 580))
            w.center()
            settingsWindow = w
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    static func openPrivacy() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }

    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    /// Without an Edit menu, Copy and Paste don't work in text fields.
    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let top = NSMenuItem(), m = NSMenu(title: title)
            items.forEach { m.addItem(withTitle: $0.0, action: $0.1, keyEquivalent: $0.2) }
            top.submenu = m
            main.addItem(top)
        }
        add("Glance", [("Quit Glance", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut(_:)), "x"),
                     ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        return main
    }
}

private final class BlockItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(_ title: String, _ run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    // Waits a moment so the menu has closed before the screen is captured.
    @objc private func fire() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [run] in MainActor.assumeIsolated(run) } }
}
