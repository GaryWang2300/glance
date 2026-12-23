import Combine
import SwiftUI

struct ButtonFace: View {
    let s: Settings
    var busy = false, listening = false
    static let shadowRoom = 14.0
    static func pad(_ s: Settings) -> Double { (s.buttonSize * 0.1).rounded() }

    var body: some View {
        let ink = Color.readable(on: s.buttonBackground), pad = Self.pad(s), size = s.buttonSize
        let layout = s.buttonVertical ? AnyLayout(VStackLayout(spacing: pad)) : AnyLayout(HStackLayout(spacing: pad))
        layout {
            Group {
                if listening { Image(systemName: "mic.fill").font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(.white) }
                else if busy { ProgressView().controlSize(.small).environment(\.colorScheme, NSColor(hex: s.accent).isLight ? .light : .dark) }
                else { Image(systemName: s.buttonIcon).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(Color.readable(on: s.accent)) }
            }.frame(width: size, height: size).background(listening ? Color(hex: "#E5484D") : Color(hex: s.accent), in: Circle())
            if s.showAreaButton {
                Image(systemName: "rectangle.dashed").font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(ink.opacity(0.85)).frame(width: size, height: size)
            }
        }
        .padding(pad)
        // Capsule ends share a center with the round buttons, so the curves match.
        .background(Color(hex: s.buttonBackground), in: Capsule())
        .overlay(Capsule().strokeBorder(ink.opacity(0.14)))
        .opacity(s.buttonOpacity)
        .shadow(color: .black.opacity(0.28), radius: 7, y: 3)
        .padding(Self.shadowRoom)
    }
}

enum Place {
    /// Keeps a box fully inside an area.
    static func inside(_ r: CGRect, _ area: CGRect) -> CGRect {
        CGRect(x: max(area.minX, min(r.minX, area.maxX - r.width)), y: max(area.minY, min(r.minY, area.maxY - r.height)), width: r.width, height: r.height)
    }
    /// Slides a box to the nearer side.
    static func snapped(_ r: CGRect, _ area: CGRect, gap: Double = 10) -> CGRect {
        var o = r
        o.origin.x = r.midX < area.midX ? area.minX + gap : area.maxX - r.width - gap
        return inside(o, area)
    }
    static func chat(_ place: ChatPlace, size: CGSize, spot: [Double], button: CGRect?, area: CGRect) -> CGRect {
        let gap = 12.0
        let w = min(size.width, area.width - gap * 2), h = min(size.height, area.height - gap * 2), tall = area.height - gap * 2
        switch place {
        case .left: return CGRect(x: area.minX + gap, y: area.minY + gap, width: w, height: tall)
        case .right: return CGRect(x: area.maxX - w - gap, y: area.minY + gap, width: w, height: tall)
        case .free where spot.count == 2: return inside(CGRect(x: spot[0], y: spot[1], width: w, height: h), area)
        case .beside, .free:
            guard let b = button else { return CGRect(x: area.maxX - w - gap, y: area.maxY - h - gap, width: w, height: h) }
            let x = b.midX > area.midX ? b.minX - gap - w : b.maxX + gap
            return inside(CGRect(x: x, y: b.midY - h / 2, width: w, height: h), area.insetBy(dx: gap, dy: gap))
        }
    }
}

/// The movable button. It never takes the keyboard, so the app you're in stays in front.
@MainActor final class FloatingButton {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let store: SettingsStore
    private let host: ButtonHost
    private var bag = Set<AnyCancellable>()

    init(store: SettingsStore, chat: Chat, window: @escaping () -> Void, area: @escaping () -> Void, talk: @escaping (Bool) -> Void, menu: @escaping () -> NSMenu) {
        self.store = store
        host = ButtonHost(rootView: ButtonFace(s: store.settings))
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.contentView = host
        host.onClick = { $0 == 0 ? window() : area() }
        host.onHold = talk
        host.makeMenu = menu
        host.onDrop = { [weak self] in self?.dropped() }
        store.$settings.combineLatest(chat.$busy, chat.$listening).receive(on: RunLoop.main).sink { [weak self] s, busy, on in self?.update(s, busy, on) }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in if let self { update(store.settings, chat.busy, chat.listening) } }.store(in: &bag)
    }

    /// The visible button, without the clear space around it for the shadow.
    var frame: CGRect? { panel.isVisible ? panel.frame.insetBy(dx: ButtonFace.shadowRoom, dy: ButtonFace.shadowRoom) : nil }

    /// Lets Glance's own clicks reach the app underneath.
    func letClicksThrough(_ on: Bool) { panel.ignoresMouseEvents = on }

    private func update(_ s: Settings, _ busy: Bool, _ listening: Bool) {
        guard !host.dragging else { return }
        host.rootView = ButtonFace(s: s, busy: busy, listening: listening)
        host.settings = s
        guard s.showButton else { panel.orderOut(nil); return }
        let size = host.fittingSize, room = ButtonFace.shadowRoom
        let spot = s.buttonSpot.count == 2 ? CGPoint(x: s.buttonSpot[0], y: s.buttonSpot[1]) : nil
        guard let area = (NSScreen.screens.first { s in spot.map { s.frame.contains($0) } ?? false } ?? NSScreen.screens.first)?.visibleFrame else { return }
        let c = spot ?? CGPoint(x: area.maxX, y: area.midY)
        let seen = CGSize(width: size.width - room * 2, height: size.height - room * 2)
        var r = CGRect(x: c.x - seen.width / 2, y: c.y - seen.height / 2, width: seen.width, height: seen.height)
        r = s.buttonSnaps ? Place.snapped(r, area) : Place.inside(r, area)
        panel.setFrame(r.insetBy(dx: -room, dy: -room), display: true)
        host.refreshTips()
        panel.orderFrontRegardless()
    }

    private func dropped() {
        store.settings.buttonSpot = [panel.frame.midX, panel.frame.midY]
    }
}

private final class ButtonHost: NSHostingView<ButtonFace> {
    var onClick: (Int) -> Void = { _ in }, onDrop: () -> Void = {}, onHold: (Bool) -> Void = { _ in }, makeMenu: () -> NSMenu = { NSMenu() }
    var settings = Settings()
    private(set) var dragging = false
    private var holding = false, timer: Task<Void, Never>?
    private var from = CGPoint.zero, origin = CGPoint.zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { frame.contains(p) ? self : nil }

    /// 0 is the main button and 1 is the area button.
    private func part(_ e: NSEvent) -> Int {
        guard settings.showAreaButton else { return 0 }
        let p = e.locationInWindow, size = window?.frame.size ?? .zero
        return settings.buttonVertical ? (p.y >= size.height / 2 ? 0 : 1) : (p.x <= size.width / 2 ? 0 : 1)
    }
    override func mouseDown(with e: NSEvent) { from = NSEvent.mouseLocation; origin = window?.frame.origin ?? .zero; dragging = false; holding = false
        guard part(e) == 0 else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled, !dragging else { return }
            holding = true
            onHold(true)
        }
    }
    override func mouseDragged(with e: NSEvent) {
        if holding { return }
        let p = NSEvent.mouseLocation
        if !dragging, hypot(p.x - from.x, p.y - from.y) < 5 { return }
        dragging = true
        timer?.cancel()
        window?.setFrameOrigin(CGPoint(x: origin.x + p.x - from.x, y: origin.y + p.y - from.y))
    }
    override func mouseUp(with e: NSEvent) {
        timer?.cancel()
        if holding { holding = false; onHold(false); return }
        if dragging { dragging = false; onDrop() } else { onClick(part(e)) }
    }
    override func rightMouseDown(with e: NSEvent) { NSMenu.popUpContextMenu(makeMenu(), with: e, for: self) }

    private static let tips: [NSString] = ["Click for help with this window. Hold to talk. Drag to move.", "Drag a box around the problem"]
    func refreshTips() {
        removeAllToolTips()
        let b = bounds
        guard settings.showAreaButton else { addToolTip(b, owner: Self.tips[0], userData: nil); return }
        let (a, z) = b.divided(atDistance: (settings.buttonVertical ? b.height : b.width) / 2, from: settings.buttonVertical ? (isFlipped ? .minYEdge : .maxYEdge) : .minXEdge)
        addToolTip(a, owner: Self.tips[0], userData: nil)
        addToolTip(z, owner: Self.tips[1], userData: nil)
    }
}
