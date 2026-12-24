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
    private var bar: TopBar!
    /// The chat was pulled out with the tab, so it sits at that side.
    private var pulled = false, pulling = 0.0
    private var item: NSStatusItem!
    private var panel: KeyPanel!
    private var settingsWindow: NSWindow?
    private var lastApp: pid_t?
    private var looking = false, lastEsc = 0.0
    private let recorder = Recorder(), speech = SpeechEngine()
    private var talking: UUID?
    private let ears = Ears()
    private var mic: OpenMic?, sounds: Task<Void, Never>?, locked = false
    private let hands = Hands()
    private var escMonitor: Any?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.mainMenu = Self.mainMenu()
        lastApp = NSWorkspace.shared.frontmostApplication?.processIdentifier
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification).sink { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, app.processIdentifier != getpid() else { return }
            if self?.lastApp != app.processIdentifier { self?.highlighter.clear() }
            self?.lastApp = app.processIdentifier
        }.store(in: &bag)

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        makePanel()
        bar = TopBar(chat: chat, store: store, open: { [weak self] in self?.showChat() })
        chat.onDraw = { [weak self] in _ = self?.draw($0, $1) }
        chat.$busy.removeDuplicates().sink { [weak self] in if $0 { self?.highlighter.clear(); self?.bar.avoid = [] } }.store(in: &bag)
        hands.front = { [weak self] in self?.lastApp }
        hands.letGo = { [weak self] in for p in [self?.panel, self?.bar.panel] { if let p, p.isKeyWindow { p.orderOut(nil); p.orderFrontRegardless() } } }
        hands.clicksThrough = { [weak self] on in
            self?.panel.ignoresMouseEvents = on
            self?.bar.panel.ignoresMouseEvents = on
            self?.button.letClicksThrough(on)
            self?.tab.letClicksThrough(on)
        }
        hands.policy = { [store] in store.settings.askFirst }
        chat.prepare = { [hands] in hands.prepare($0, $1) }
        chat.recheck = { [hands] in await hands.recheck($0, $1) }
        chat.judge = { [hands] in hands.judge($0, $1) }
        chat.perform = { [hands] in try await hands.perform($0, $1, picture: $2) }
        chat.look = { [hands] in await hands.look() }
        chat.$approval.receive(on: RunLoop.main).sink { [weak self] in if $0 != nil, let self { bar.isVisible || (store.settings.showBar && !panel.isVisible) ? bar.show(typing: false) : panel.orderFrontRegardless() } }.store(in: &bag)
        button = FloatingButton(store: store, chat: chat, window: { [weak self] in self?.lookAtWindow() }, area: { [weak self] in self?.lookAtArea() },
                                talk: { [weak self] in self?.talk($0) }, menu: { [weak self] in let m = NSMenu(); self?.fill(m); return m })
        tab = EdgeTab(store: store, toggle: { [weak self] in self?.toggleTab() }, pull: { [weak self] in self?.pull($0) })
        store.$settings.receive(on: RunLoop.main).sink { [weak self] in self?.apply($0) }.store(in: &bag)
        store.$settings.map { [$0.windowShortcut, $0.areaShortcut, $0.talkShortcut] }.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] s in
            self?.hotkeys.set([(1, s[0], { if $0 { self?.lookAtWindow() } }), (2, s[1], { if $0 { self?.lookAtArea() } }), (3, s[2], { self?.talk($0) })])
        }.store(in: &bag)
        ears.name = { [store] in store.settings.name }
        ears.transcribe = { [speech] in (try? await speech.transcribe($0)) ?? "" }
        ears.onWake = { [weak self] in self?.woken() }
        ears.onWords = { [weak self] in self?.told($0) }
        store.$settings.map(\.alwaysListen).removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in self?.listen() }.store(in: &bag)
        // Nobody can give it orders while the Mac is locked.
        for (name, on) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            DistributedNotificationCenter.default().publisher(for: .init(name)).receive(on: RunLoop.main).sink { [weak self] _ in self?.locked = on; self?.listen() }.store(in: &bag)
        }
        // A microphone was plugged in or taken away, or the Mac woke up.
        let changes = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification, AVCaptureSession.runtimeErrorNotification].map { NotificationCenter.default.publisher(for: $0) }
        Publishers.MergeMany(changes + [NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)])
            .debounce(for: .seconds(1), scheduler: RunLoop.main).sink { [weak self] _ in self?.listen() }.store(in: &bag)
        // Esc twice stops an answer; Esc twice again closes the window.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 53, e.window === panel || e.window === bar.panel else { return e }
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
                chat.received(shot)
                if store.settings.flashCapture, shot.frame.width > 0 { highlighter.outline(shot.frame, color: NSColor(hex: store.settings.accent), seconds: 0.7) }
            } catch { chat.stop(); chat.problem = error as? CaptureError ?? (Capture.allowed ? .failed : .permission) }
            showChat()
        }
    }

    @discardableResult private func draw(_ shot: Shot, _ marks: [Mark]) -> Bool {
        // Windows move, so keep asking where this one is.
        let drawn = highlighter.draw(marks, color: NSColor(hex: store.settings.accent), seconds: 12 + 5 * Double(marks.count), size: shot.frame.size) { shot.window.map { Capture.frame(of: $0) } ?? shot.frame }
        bar.avoid = highlighter.covered
        return drawn
    }

    /// While Glance works in another app, Esc twice there stops it too. Its own key presses don't count.
    private func watchEsc() {
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, e.keyCode == 53, chat.busy || highlighter.isShowing, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != Control.tag else { return }
            escape(e, closes: false)
        }
    }

    private func escape(_ e: NSEvent, closes: Bool) {
        let quick = e.timestamp - lastEsc < 1
        lastEsc = quick ? 0 : e.timestamp
        highlighter.clear()
        if quick { if chat.busy { chat.stop() } else if closes { bar.panel.isKeyWindow ? bar.hide() : hideChat() } }
    }

    // MARK: Talking

    /// Turns the open microphone on or off to match the setting.
    private func listen() {
        mic?.stop()
        mic = nil
        sounds?.cancel()
        sounds = nil
        ears.reset()
        guard store.settings.alwaysListen, !locked else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { [weak self] in if ok { self?.listen() } } }; return
        default: say("Glance needs the microphone to hear “Hey Glance”. Turn it on in Settings, under Voice and control."); return
        }
        let (stream, feed) = AsyncStream.makeStream(of: [Float].self, bufferingPolicy: .bufferingNewest(1500))
        let m = OpenMic { feed.yield($0) }
        guard m.start() else { say("No microphone was found, so I can't hear “Hey Glance”."); return }
        mic = m
        Task { try? await speech.load() }
        sounds = Task { [ears, weak self] in
            for await sound in stream {
                if Task.isCancelled { return }
                if self?.talking == nil { await ears.hear(sound) }      // Holding to talk has its own recording.
            }
        }
    }

    private func woken() {
        chat.notice = nil
        chat.handsFree = true
        chat.listening = true
        chat.hold = true
        wasOpen = isOpen
        present()
    }

    private func told(_ words: String) {
        chat.listening = false
        defer { chat.hold = false }
        guard !words.isEmpty else { if !wasOpen, !chat.busy { putAway() }; return }
        if Wake.isStop(words) { chat.busy ? chat.stop() : putAway(); return }
        if highlighter.isShowing, Wake.isClear(words) { highlighter.clear(); if !wasOpen { putAway() }; return }
        let app = lastApp, fresh = !wasOpen
        guard !chat.busy else { chat.heard(words, shot: nil, fresh: false); return }
        Task {
            let shot = Capture.allowed ? try? await Capture.window(of: app) : nil
            chat.heard(words, shot: shot, fresh: fresh)
        }
    }
    private var wasOpen = false

    private func talk(_ on: Bool) {
        guard on else { finishTalking(); return }
        guard talking == nil else { return }
        ears.reset()
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { _ in }; return
        default: say("Glance needs the microphone. Turn it on in Settings, under Voice and control."); return
        }
        let mine = UUID()
        talking = mine
        chat.notice = nil
        chat.handsFree = false
        chat.listening = true
        chat.hold = true
        Task {
            do { try await recorder.start() } catch { _ = await recorder.stop(); talking = nil; chat.listening = false; chat.hold = false; say(error.localizedDescription) }
        }
        Task { try? await speech.load() }            // Gets ready while you speak.
        Task { try? await Task.sleep(for: .seconds(60)); if talking == mine { finishTalking() } }
    }

    private func finishTalking() {
        guard talking != nil else { return }
        talking = nil
        let app = lastApp, fresh = !isOpen
        Task {
            defer { chat.hold = false }
            let samples = await recorder.stop()
            chat.listening = false
            do {
                let words = Name.strip(try await speech.transcribe(samples), name: store.settings.name)
                guard !words.isEmpty else { say("I didn't hear anything. Hold, speak, then let go."); return }
                let shot = Capture.allowed && !chat.busy ? try? await Capture.window(of: app) : nil
                chat.heard(words, shot: shot, fresh: fresh)
                present()
            } catch { say("I couldn't turn that into words: \(error.localizedDescription)") }
        }
    }

    private func say(_ text: String) { chat.notice = text; present() }

    // Talking uses the bar, unless the full chat is already open.
    private var isOpen: Bool { panel.isVisible || bar.isVisible }
    private func present() { store.settings.showBar && !panel.isVisible ? bar.show(typing: false) : showChat(typing: false) }
    private func putAway() { bar.hide(); hideChat() }

    // MARK: Chat window

    private func makePanel() {
        panel = KeyPanel.chat()
        panel.delegate = self
        let actions = ChatActions(
            window: { [weak self] in self?.lookAtWindow() }, area: { [weak self] in self?.lookAtArea() }, settings: { [weak self] in self?.openSettings() },
            close: { [weak self] in self?.hideChat(); self?.highlighter.clear() },
            allow: { CGRequestScreenCaptureAccess(); Self.openPrivacy() }, relaunch: Self.relaunch,
            draw: { [weak self] in if self?.draw($0, $1) == false { self?.chat.notice = "That window was closed or changed size, so I can't draw on it. Ask me again." } })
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
        bar.hide()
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
        bar.hide()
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
        bar.panel.appearance = panel.appearance
        if !s.showBar { bar.hide() }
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
        add("Listen for “Hey Glance”", to: menu, on: s.alwaysListen) { [store] in store.settings.alwaysListen.toggle() }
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
