import AVFoundation
import ServiceManagement
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case general = "General", answers = "Answers", control = "Voice and control", button = "Button and tab", window = "Chat window", shortcuts = "Shortcuts"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: "gearshape"
        case .answers: "text.bubble"
        case .button: "circle.circle"
        case .control: "mic"
        case .window: "macwindow"
        case .shortcuts: "keyboard"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var hotkeys: Hotkeys
    @State var pane = Pane.general
    @State private var claude: (ok: Bool, text: String)?
    @State private var screenOK = Capture.allowed
    @State private var micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var controlOK = Control.allowed
    @State private var login = SMAppService.mainApp.status == .enabled

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Pane.allCases) { p in
                    Button { pane = p } label: {
                        Label { Text(p.rawValue) } icon: { Image(systemName: p.icon).frame(width: 20) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 7)
                            .background(pane == p ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).fontWeight(pane == p ? .semibold : .regular).accessibilityAddTraits(pane == p ? .isSelected : [])
                }
                Spacer()
            }.padding(10).frame(width: 190).background(.primary.opacity(0.04))
            Divider()
            Form {
                if let e = store.saveError { Section { Text("Settings couldn't be saved: \(e)").foregroundStyle(.red) } }
                switch pane {
                case .general: general
                case .answers: answers
                case .button: button
                case .control: control
                case .window: window
                case .shortcuts: shortcuts
                }
            }.formStyle(.grouped).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 700, minHeight: 480)
        .task { claude = await ClaudeSession.status() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenOK = Capture.allowed
            micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            controlOK = Control.allowed
            Task { claude = await ClaudeSession.status() }
        }
    }

    private func note(_ t: String) -> some View { Text(t).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, percent: Bool = false) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range).frame(width: 190)
                Text("\(Int((value.wrappedValue * (percent ? 100 : 1)).rounded()))\(percent ? "%" : "")").monospacedDigit().foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
            }
        }
    }
    private func color(_ title: String, _ hex: Binding<String>) -> some View {
        ColorPicker(title, selection: Binding(get: { Color(hex: hex.wrappedValue) }, set: { hex.wrappedValue = NSColor($0).hex }), supportsOpacity: false)
    }
    private static let icons = ["sparkles", "eye", "magnifyingglass", "questionmark", "lightbulb", "bolt", "graduationcap", "star", "scope"]
    private func icon(_ title: String, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) { ForEach(Self.icons, id: \.self) { Image(systemName: $0).accessibilityLabel($0).tag($0) } }.pickerStyle(.segmented)
    }

    @ViewBuilder private var general: some View {
        Section("Status") {
            LabeledContent {
                if let c = claude { Label(c.text, systemImage: c.ok ? "checkmark.circle.fill" : "exclamationmark.triangle").foregroundStyle(c.ok ? .green : .orange) }
                else { Text("Checking…") }
            } label: { Text("Claude"); Text("Uses your Claude plan. No API key.") }
            LabeledContent {
                if screenOK { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                else { Button("Allow…") { CGRequestScreenCaptureAccess(); AppDelegate.openPrivacy() }; Button("Reopen Glance", action: AppDelegate.relaunch) }
            } label: { Text("Screen"); Text("To take a picture when you click.") }
        }
        Section("AI") {
            Picker("AI", selection: $store.settings.model) { ForEach(AIModel.all) { Text("\($0.name) (\($0.note))").tag($0.id) } }
            Toggle("Show how much of my limit is used", isOn: $store.settings.showUsage)
        }
        Section("Privacy") {
            note("Glance looks only when you click, press a shortcut or talk to it, and after each step while it does something for you. Those pictures and your words go to Claude. Your voice is turned into text on this Mac. Glance doesn't save pictures, sound or chats.")
        }
        Section {
            Toggle("Menu bar icon", isOn: $store.settings.showMenuIcon)
            if store.settings.showMenuIcon { icon("Icon", $store.settings.menuIcon) }
            Toggle("Show in the Dock", isOn: $store.settings.showInDock)
            if !store.settings.showMenuIcon { note("To get back here, open Glance again and click the gear in the chat.") }
            Toggle("Open Glance at login", isOn: Binding(get: { login }, set: { on in
                try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                login = SMAppService.mainApp.status == .enabled
            }))
        }
    }

    @ViewBuilder private var answers: some View {
        Section {
            Picker("Help style", selection: $store.settings.helpStyle) { ForEach(HelpStyle.allCases) { Text($0.title).tag($0) } }
            TextField("Your own instructions", text: $store.settings.extraInstructions, prompt: Text("Explain it simply"), axis: .vertical).lineLimit(3...8)
            note("These are added to every question.")
        }
        Section {
            Toggle("Answer right away", isOn: $store.settings.answerRightAway)
            note("Turn this off to type your own question before the picture is sent.")
            Toggle("Start a new chat each time", isOn: $store.settings.newChatEachTime)
            Toggle("Draw on my screen to show things", isOn: $store.settings.pointAtScreen)
            Toggle("Outline what was captured", isOn: $store.settings.flashCapture)
        }
    }

    private func allowed(_ title: String, _ why: String, _ ok: Bool, _ ask: @escaping () -> Void) -> some View {
        LabeledContent {
            if ok { Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green) } else { Button("Allow…", action: ask) }
        } label: { Text(title); Text(why) }
    }

    @ViewBuilder private var control: some View {
        Section("Talking") {
            TextField("Name it answers to", text: $store.settings.name, prompt: Text("Athena"))
            Toggle("Listen for “Hey Glance”", isOn: $store.settings.alwaysListen)
            note("Say “Hey Glance” and what you want, without touching anything. The microphone stays on, so macOS shows its orange dot. What it hears stays on this Mac until you say the name; then only your request goes to Claude. It doesn't listen while the Mac is locked. Anyone in the room can say it, but risky steps still wait for your click.")
            row("Hold to talk", $store.settings.talkShortcut, 3)
            note("You can also hold the floating button. You don't need to say its name then.")
            allowed("Microphone", "To hear you.", micOK) {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { micOK = ok } } }
                else { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!) }
            }
        }
        Section("Doing things for you") {
            Toggle("Let it use my Mac", isOn: $store.settings.canControl)
            if store.settings.canControl {
                Picker("Asks me", selection: $store.settings.askFirst) { ForEach(AskFirst.allCases) { Text($0.title).tag($0) } }
                note("Risky steps are sending, closing, deleting, buying, submitting and opening websites. It also asks before replacing selected text, clicking something it can't identify, or working in apps such as Terminal and System Settings. Press Esc twice to stop it.")
                allowed(Control.accessPlace.name, "To click and type in other apps." + (controlOK ? "" : " " + Control.accessPlace.how), controlOK) { Control.requestAccess() }
            }
        }
    }

    @ViewBuilder private var button: some View {
        Section {
            Toggle("Floating button", isOn: $store.settings.showButton)
            Toggle("Second button for dragging a box", isOn: $store.settings.showAreaButton)
        }
        Section("Look") {
            HStack { Spacer(); ButtonFace(s: store.settings); Spacer() }
            slider("Size", $store.settings.buttonSize, 28...72)
            slider("Opacity", $store.settings.buttonOpacity, 0.3...1, percent: true)
            color("Color", $store.settings.accent)
            color("Background", $store.settings.buttonBackground)
            icon("Icon", $store.settings.buttonIcon)
            Picker("Direction", selection: $store.settings.buttonVertical) { Text("Up and down").tag(true); Text("Side to side").tag(false) }
        }
        Section("Pull-out tab") {
            Toggle("Tab on the side of the screen", isOn: $store.settings.showTab)
            if store.settings.showTab {
                Picker("Side", selection: $store.settings.tabSide) { ForEach(Side.allCases) { Text($0.title).tag($0) } }
                note("Click or pull the tab to type a question. Drag it up or down to move it.")
            }
        }
        Section("Place") {
            note("Drag the button to move it.")
            Toggle("Stick to the side of the screen", isOn: $store.settings.buttonSnaps)
            Button("Put it back") { store.settings.buttonSpot = [] }.disabled(store.settings.buttonSpot.isEmpty)
        }
    }

    @ViewBuilder private var window: some View {
        Section {
            Toggle("Use the bar at the top when I talk", isOn: $store.settings.showBar)
            note("A slim bar shows what it hears, does and asks, then leaves by itself. The full chat is one click away.")
        }
        Section {
            Picker("Opens", selection: $store.settings.place) { ForEach(ChatPlace.allCases) { Text($0.title).tag($0) } }
            slider("Width", $store.settings.chatWidth, 320...900)
            if ![.left, .right].contains(store.settings.place) { slider("Height", $store.settings.chatHeight, 320...1400) }
        }
        Section("Look") {
            Picker("Appearance", selection: $store.settings.theme) { ForEach(Theme.allCases) { Text($0.title).tag($0) } }
            slider("Text size", $store.settings.textSize, 11...22)
            slider("Corner roundness", $store.settings.cornerRadius, 12...32)
            Toggle("Show the picture that was sent", isOn: $store.settings.showPicture)
        }
    }

    @ViewBuilder private var shortcuts: some View {
        Section {
            row("Help with this window", $store.settings.windowShortcut, 1)
            row("Help with an area", $store.settings.areaShortcut, 2)
            if store.settings.windowShortcut.enabled, store.settings.areaShortcut.enabled,
               store.settings.windowShortcut.keyCode == store.settings.areaShortcut.keyCode, store.settings.windowShortcut.modifiers == store.settings.areaShortcut.modifiers {
                Label("Both use the same keys.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        Section { note("In the chat window, press Esc twice to stop an answer, and twice again to close it.") }
    }

    private func row(_ title: String, _ s: Binding<Shortcut>, _ id: UInt32) -> some View {
        LabeledContent {
            ShortcutField(shortcut: s, hotkeys: hotkeys)
            Toggle("On", isOn: s.enabled).labelsHidden().accessibilityLabel("\(title) shortcut on")
        } label: {
            Text(title)
            if hotkeys.taken.contains(id) { Text("Another app is using these keys.").foregroundStyle(.orange) }
        }
    }
}

private struct ShortcutField: View {
    @Binding var shortcut: Shortcut
    let hotkeys: Hotkeys
    @State private var monitor: Any?
    @State private var problem = false

    var body: some View {
        if problem { Text("Add ⌘, ⌥ or ⌃").font(.callout).foregroundStyle(.orange) }
        Button(monitor == nil ? Keys.title(shortcut) : "Press keys…") { monitor == nil ? begin() : end() }
            .font(.system(.body, design: .rounded).weight(.semibold)).onDisappear(perform: end)
    }
    private func begin() {
        problem = false
        hotkeys.pause(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let key = Int(e.keyCode), flags = e.modifierFlags.intersection(Keys.mask).rawValue
            if key != 53 || flags != 0 {
                if Keys.usable(key, flags) { shortcut = Shortcut(keyCode: key, modifiers: flags) } else { problem = true }
            }
            end()
            return nil
        }
    }
    private func end() {
        guard let m = monitor else { return }
        NSEvent.removeMonitor(m)
        monitor = nil
        hotkeys.pause(false)
    }
}
