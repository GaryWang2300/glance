import SwiftUI

@MainActor struct ChatActions {
    var window: () -> Void = {}, area: () -> Void = {}, settings: () -> Void = {}, close: () -> Void = {}
    var allow: () -> Void = {}, relaunch: () -> Void = {}
    var draw: (Shot, [Mark]) -> Void = { _, _ in }
}

struct ChatView: View {
    @ObservedObject var chat: Chat
    @ObservedObject var store: SettingsStore
    var actions = ChatActions()
    @State private var enlarged: UUID?
    @FocusState private var typing: Bool

    private var s: Settings { store.settings }
    private let gap = 12.0
    /// Corners inside the window follow its curve: the window's radius minus the gap between them.
    private var inner: Double { max(6, s.cornerRadius - gap) }
    private var accent: Color { Color(hex: s.accent) }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
            if let a = chat.approval { ask(a).padding(.horizontal, gap).padding(.top, 8) }
            footer
        }
        .background(.regularMaterial)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: s.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: s.cornerRadius, style: .continuous).strokeBorder(.primary.opacity(0.12)))
        .tint(accent)
        .onChange(of: chat.focusRequests) { typing = true }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Menu {
                Picker("AI", selection: $store.settings.model) { ForEach(AIModel.all) { Text("\($0.name) (\($0.note))").tag($0.id) } }.pickerStyle(.inline)
                Picker("Help style", selection: $store.settings.helpStyle) { ForEach(HelpStyle.allCases) { Text($0.title).tag($0) } }.pickerStyle(.inline)
            } label: { Text(AIModel.all.first { $0.id == s.model }?.name ?? "AI").font(.system(size: 13, weight: .semibold)) }
                .menuStyle(.borderlessButton).fixedSize().help("Choose the AI and how it helps")
            Spacer()
            icon("square.and.pencil", "New chat") { chat.reset() }
            icon("gearshape", "Settings", actions.settings)
            icon("xmark", "Close", actions.close)
        }
        .padding(.leading, gap + 2).padding(.trailing, gap - 4).padding(.top, 9).padding(.bottom, 7)
    }

    private func icon(_ name: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: name).font(.system(size: 13, weight: .medium)).frame(width: 28, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
    }

    @ViewBuilder private var content: some View {
        if chat.listening { status("mic.fill", "Listening…", chat.handsFree ? "Say what you need, then pause." : "Let go when you're done.") }
        else if let n = chat.notice { status("info.circle", n, "") }
        else if let p = chat.problem { problem(p) }
        else if chat.messages.isEmpty && chat.waiting == nil { empty }
        else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(chat.messages) { m in if m.mine { question(m) } else { answer(m) } }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, gap + 4).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: chat.messages.count) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: chat.approval != nil) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: chat.messages.last?.text) { if chat.busy { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
    }

    private func question(_ m: ChatMessage) -> some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let shot = m.shot, s.showPicture { thumbnail(shot, big: enlarged == m.id) { enlarged = enlarged == m.id ? nil : m.id } }
            // The automatic question says nothing new next to its picture.
            if m.shot == nil || !s.showPicture || m.text != Chat.standard {
                Text(m.text).font(.system(size: s.textSize)).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(accent.opacity(0.2), in: RoundedRectangle(cornerRadius: inner, style: .continuous))
            }
        }.frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 32)
    }

    private func thumbnail(_ shot: Shot, big: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            VStack(alignment: .trailing, spacing: 4) {
                Image(nsImage: shot.image).resizable().scaledToFit()
                    .frame(maxWidth: big ? .infinity : 170, maxHeight: big ? 420 : 110)
                    .clipShape(RoundedRectangle(cornerRadius: inner, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: inner, style: .continuous).strokeBorder(.primary.opacity(0.15)))
                Text(shot.source).font(.caption).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain).help(big ? "Make smaller" : "See exactly what was sent").accessibilityLabel("Picture sent: \(shot.source)")
    }

    @ViewBuilder private func answer(_ m: ChatMessage) -> some View {
        let last = m.id == chat.messages.last?.id, shown = Mark.hide(in: m.text)
        VStack(alignment: .leading, spacing: 8) {
            if shown.isEmpty, chat.busy, last {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(chat.paused ? "Waiting for you…" : "Thinking…").foregroundStyle(.secondary) }.font(.system(size: s.textSize))
            } else if m.failed {
                Text(shown).font(.system(size: s.textSize)).foregroundStyle(.secondary).textSelection(.enabled)
                if last { Button("Try again") { chat.retry() } }
            } else {
                if !shown.isEmpty { MarkdownView(source: shown, size: s.textSize, radius: inner) }
                if let step = m.step {
                    Label(step, systemImage: "arrow.turn.down.right").font(.system(size: s.textSize - 1)).foregroundStyle(.secondary).lineLimit(16)
                }
                if !(chat.busy && last), m.step == nil, !shown.isEmpty {
                    HStack(spacing: 2) {
                        icon("doc.on.doc", "Copy answer") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(shown, forType: .string)
                        }
                        if let shot = shot(before: m), !Mark.all(in: m.text).isEmpty { icon("scribble", "Draw it again") { actions.draw(shot, Mark.all(in: m.text)) } }
                    }.padding(.leading, -7)
                }
            }
        }
    }

    private func ask(_ a: Approval) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(a.title).font(.system(size: s.textSize, weight: .semibold)).lineLimit(8).textSelection(.enabled)
            Text(a.reason).font(.system(size: 13)).foregroundStyle(.secondary)
            HStack {
                // No keyboard shortcut on purpose, so typing can never approve a step.
                Button("Allow") { chat.approve() }.buttonStyle(.borderedProminent)
                Button("Don't") { chat.deny() }
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: inner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: inner, style: .continuous).strokeBorder(accent.opacity(0.5)))
    }

    private func shot(before m: ChatMessage) -> Shot? {
        guard let i = chat.messages.firstIndex(where: { $0.id == m.id }) else { return nil }
        return chat.messages[..<i].last { $0.shot != nil }?.shot
    }

    private var empty: some View { status(s.buttonIcon, "What are you stuck on?", s.alwaysListen ? "Say “Hey Glance” and ask, or type it." : s.talkShortcut.enabled ? "Type it, or hold \(Keys.title(s.talkShortcut)) and say it." : "Type it, or look at a window.") }

    private func status(_ icon: String, _ title: String, _ detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(accent)
            Text(title).font(.system(size: 16, weight: .semibold))
            if !detail.isEmpty { Text(detail).font(.system(size: 13)).foregroundStyle(.secondary) }
        }.multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func problem(_ p: CaptureError) -> some View {
        VStack(spacing: 10) {
            Image(systemName: p == .permission ? "lock.display" : "macwindow").font(.system(size: 28)).foregroundStyle(accent)
            Text(p.errorDescription ?? "").font(.system(size: 15, weight: .semibold))
            if p == .permission {
                Text("Turn on Glance under Screen & System Audio Recording, then reopen it. That's Apple's name for it. Glance only takes pictures.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).frame(maxWidth: 300)
                HStack { Button("Open System Settings", action: actions.allow).buttonStyle(.borderedProminent); Button("Reopen Glance", action: actions.relaunch) }
            }
        }.multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let w = chat.waiting {
                HStack(alignment: .top) {
                    thumbnail(w, big: false) {}
                    icon("xmark.circle.fill", "Remove picture") { chat.waiting = nil }
                }
            }
            HStack(spacing: 6) {
                TextField(chat.busy ? "Type to change course" : "Ask a question", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: s.textSize)).lineLimit(1...5).focused($typing)
                    .onSubmit { chat.submit() }
                if chat.busy, chat.draft.isEmpty { round("stop.fill", "Stop (Esc twice)") { chat.stop() } }
                else { round("arrow.up", "Send") { chat.submit() }.disabled(chat.draft.isEmpty && chat.waiting == nil) }
            }
            .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 5)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: inner + 4, style: .continuous))
            if chat.paused {
                Label(chat.hold ? "Paused while you talk" : "Paused while you type. Send it, or clear the box to go on.", systemImage: "pause.fill")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 6)
            }
            HStack(spacing: 14) {
                small("macwindow", "Window", "Look at the whole front window", actions.window)
                small("rectangle.dashed", "Area", "Drag a box around the problem", actions.area)
                Spacer()
                if s.showUsage, let u = chat.usage {
                    Text("\(Int((u * 100).rounded()))% of 5-hour limit").font(.caption).monospacedDigit()
                        .foregroundStyle(u >= 0.8 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).help("How much of your Claude plan's 5-hour limit is used")
                }
            }.padding(.horizontal, 6)
        }
        .padding(.horizontal, gap).padding(.top, 8).padding(.bottom, gap)
    }

    private func round(_ name: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: name).font(.system(size: 12, weight: .bold)).foregroundStyle(Color.readable(on: s.accent))
                .frame(width: 26, height: 26).background(accent, in: Circle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func small(_ name: String, _ title: String, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(title, systemImage: name).font(.system(size: 12, weight: .medium)).padding(.vertical, 3).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(help)
    }
}
