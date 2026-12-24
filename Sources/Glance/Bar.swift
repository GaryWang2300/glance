import SwiftUI

@MainActor struct BarActions { var open: () -> Void = {}, close: () -> Void = {}, resize: (CGFloat) -> Void = { _ in }, hover: (Bool) -> Void = { _ in } }

/// The slim bar at the top of the screen: what Glance hears, does, asks and answers.
struct BarView: View {
    static let width = 440.0
    @ObservedObject var chat: Chat
    @ObservedObject var store: SettingsStore
    var actions = BarActions()
    @State private var answerHeight = 0.0
    @FocusState private var typing: Bool

    private var s: Settings { store.settings }
    private let gap = 10.0
    private var outer: Double { min(s.cornerRadius, 24) }
    /// Corners inside follow the bar's own curve.
    private var inner: Double { max(6, outer - gap) }
    private var accent: Color { Color(hex: s.accent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let a = chat.approval { ask(a) } else { status }
            input
        }
        .padding(gap)
        .frame(width: Self.width)
        .background(.regularMaterial)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: outer, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: outer, style: .continuous).strokeBorder(.primary.opacity(0.12)))
        .tint(accent)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actions.resize($0) }
        .onHover { actions.hover($0) }
    }

    @ViewBuilder private var status: some View {
        let last = chat.messages.last, text = Mark.hide(in: last?.text ?? "")
        if chat.listening { line("mic.fill", "Listening…", chat.handsFree ? "Say what you need, then pause." : "Let go when you're done.") }
        else if let n = chat.notice { line("info.circle", n) }
        else if let p = chat.problem { line("lock.display", p.errorDescription ?? "Something went wrong.", "Open the chat to fix it.") }
        else if chat.busy {
            HStack(spacing: 9) {
                if chat.paused { Image(systemName: "pause.fill").foregroundStyle(accent).frame(width: 18) } else { ProgressView().controlSize(.small).frame(width: 18) }
                Text(chat.paused ? "Waiting for you…" : doing).font(.system(size: 13, weight: .medium)).lineLimit(2)
            }.padding(.horizontal, 6).padding(.top, 2)
        }
        else if let last, !last.mine, !(text.isEmpty && last.step == nil) {
            ScrollView {
                Group { if text.isEmpty || last.failed { Text(text.isEmpty ? last.step ?? "" : text).foregroundStyle(.secondary) } else { MarkdownView(source: text, size: 13, radius: inner) } }
                    .font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { answerHeight = $0 }
            }
            .frame(height: min(max(answerHeight, 18), 260)).padding(.horizontal, 6).padding(.top, 2)
        }
        else { line(s.buttonIcon, "What do you need?") }
    }

    /// The step it is on, or the words it wrote about it.
    private var doing: String {
        if let step = chat.messages.last?.step?.split(separator: "\n").last { return String(step) }
        if let t = chat.messages.last.map({ Mark.hide(in: $0.text) }), !t.isEmpty { return String(t.replacingOccurrences(of: "**", with: "").prefix(160)) }
        return "Thinking…"
    }

    private func line(_ icon: String, _ title: String, _ detail: String = "") -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).foregroundStyle(accent).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                if !detail.isEmpty { Text(detail).font(.system(size: 12)).foregroundStyle(.secondary) }
            }
        }.padding(.horizontal, 6).padding(.top, 2)
    }

    private func ask(_ a: Approval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(a.title).font(.system(size: 13, weight: .semibold)).lineLimit(6)
            Text(a.reason).font(.system(size: 12)).foregroundStyle(.secondary)
            HStack {
                // No keyboard shortcut on purpose, so typing can never approve a step.
                Button("Allow") { chat.approve() }.buttonStyle(.borderedProminent)
                Button("Don't") { chat.deny() }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: inner, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: inner, style: .continuous).strokeBorder(accent.opacity(0.5)))
    }

    private var input: some View {
        HStack(spacing: 4) {
            HStack(spacing: 6) {
                TextField(chat.busy ? "Type to change course" : s.alwaysListen ? "Say “Hey Glance”, or type" : "Ask a question", text: $chat.draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...4).focused($typing).onSubmit { chat.submit() }
                if chat.busy, chat.draft.isEmpty { round("stop.fill", "Stop (Esc twice)") { chat.stop() } }
                else { round("arrow.up", "Send") { chat.submit() }.disabled(chat.draft.isEmpty) }
            }
            .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: inner, style: .continuous))
            icon("arrow.up.left.and.arrow.down.right", "Open the full chat", actions.open)
            icon("xmark", chat.busy ? "Hide (it keeps working)" : "Close", actions.close)
        }
    }

    private func round(_ name: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Image(systemName: name).font(.system(size: 11, weight: .bold)).foregroundStyle(Color.readable(on: s.accent)).frame(width: 22, height: 22).background(accent, in: Circle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }

    private func icon(_ name: String, _ label: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: name).font(.system(size: 12, weight: .medium)).frame(width: 26, height: 28).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
    }
}

/// Holds the bar, keeps it at the top middle of the screen, and puts it away when it's no longer needed.
@MainActor final class TopBar {
    let panel = KeyPanel(contentRect: CGRect(x: 0, y: 0, width: BarView.width, height: 90), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let chat: Chat
    private var height: CGFloat = 90, hovering = false, leaving: Task<Void, Never>?
    var isVisible: Bool { panel.isVisible }
    /// Places it must not cover, such as drawings. It goes to the bottom of the screen if one of them is in its way.
    var avoid: [CGRect] = [] { didSet { if avoid != oldValue { place() } } }
    /// For tests: keeps the bar around this spot instead.
    var fixed: CGPoint?

    init(chat: Chat, store: SettingsStore, open: @escaping () -> Void) {
        self.chat = chat
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        let actions = BarActions(open: open, close: { [weak self] in self?.hide() }, resize: { [weak self] in self?.height = $0; self?.place() }, hover: { [weak self] in self?.hovering = $0 })
        let host = NSHostingView(rootView: BarView(chat: chat, store: store, actions: actions))
        host.sizingOptions = []
        panel.contentView = host
    }

    static func frame(height: CGFloat, in area: CGRect, avoid: [CGRect] = []) -> CGRect {
        let top = CGRect(x: (area.midX - BarView.width / 2).rounded(), y: area.maxY - 8 - height, width: BarView.width, height: height)
        let bottom = CGRect(x: top.minX, y: area.minY + 8, width: top.width, height: height)
        func blocked(_ r: CGRect) -> Bool { avoid.contains { $0.intersects(r.insetBy(dx: -6, dy: -6)) } }
        return blocked(top) && !blocked(bottom) ? bottom : top
    }

    private func place() {
        guard let area = (panel.isVisible ? panel.screen : nil)?.visibleFrame ?? (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame else { return }
        panel.setFrame(fixed.map { CGRect(x: $0.x - BarView.width / 2, y: $0.y - height / 2, width: BarView.width, height: height) } ?? Self.frame(height: height, in: area, avoid: avoid), display: true)
        panel.invalidateShadow()
    }

    func show(typing: Bool) {
        place()
        panel.orderFrontRegardless()
        if typing { panel.makeKey() }
        waitToLeave()
    }

    func hide() { leaving?.cancel(); leaving = nil; panel.orderOut(nil) }

    /// Leaves once you've had time to read, unless it's working, asking, or you're pointing at it or typing.
    private func waitToLeave() {
        leaving?.cancel()
        leaving = Task { [weak self] in
            var idle = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { return }
                let needed = chat.busy || chat.approval != nil || chat.listening || hovering || !chat.draft.isEmpty
                idle = needed ? 0 : idle + 0.5
                if idle >= Self.readingTime(chat.messages.last?.text ?? "") { hide(); return }
            }
        }
    }

    static func readingTime(_ text: String) -> Double { min(60, 8 + Double(text.split(separator: " ").count) / 3) }
}
