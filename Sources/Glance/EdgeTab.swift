import AppKit
import Combine
import SwiftUI

enum Side: String, Codable, CaseIterable, Identifiable {
    case left, right
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

extension Place {
    static let tab = CGSize(width: 20, height: 68)

    /// The chat when it has been pulled out from the side. `y` goes from 0 at the bottom to 1 at the top.
    static func pulled(_ side: Side, size: CGSize, y: Double, area: CGRect) -> CGRect {
        let room = area.insetBy(dx: 12, dy: 12), w = min(size.width, room.width - tab.width), h = min(size.height, room.height)
        return inside(CGRect(x: side == .left ? room.minX : room.maxX - w, y: area.minY + area.height * y - h / 2, width: w, height: h), room)
    }
    /// On the screen edge, or on the inner side of the chat when it is out.
    static func tab(_ side: Side, y: Double, area: CGRect, chat: CGRect?) -> CGRect {
        let x = side == .left ? chat?.maxX ?? area.minX : (chat?.minX ?? area.maxX) - tab.width
        let r = CGRect(origin: CGPoint(x: x, y: area.minY + area.height * y - tab.height / 2), size: tab)
        return inside(r, chat.map { $0.insetBy(dx: -tab.width, dy: 24) } ?? area)
    }
}

struct TabFace: View {
    var s: Settings, out = false
    var body: some View {
        let left = s.tabSide == .left, r = 10.0
        Image(systemName: left != out ? "chevron.compact.right" : "chevron.compact.left")
            .font(.system(size: 20, weight: .semibold)).foregroundStyle(Color(hex: s.accent))
            .frame(width: Place.tab.width, height: Place.tab.height)
            .background(Color(hex: s.buttonBackground).opacity(s.buttonOpacity),
                        in: UnevenRoundedRectangle(topLeadingRadius: left ? 0 : r, bottomLeadingRadius: left ? 0 : r, bottomTrailingRadius: left ? r : 0, topTrailingRadius: left ? r : 0, style: .continuous))
            .accessibilityLabel(out ? "Push the chat back" : "Pull out the chat").accessibilityAddTraits(.isButton)
    }
}

/// The handle on the side of the screen. Click it or pull it to bring out the chat. Drag it up or down to move it.
@MainActor final class EdgeTab {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let host: TabHost
    private let store: SettingsStore
    private var bag = Set<AnyCancellable>()
    /// Where the chat is when it is pulled out.
    var chat: CGRect? { didSet { update(store.settings) } }

    /// `pull` gets how far the handle was dragged in from the edge, and nil when a drag ends without opening.
    init(store: SettingsStore, toggle: @escaping () -> Void, pull: @escaping (Double?) -> Void) {
        self.store = store
        host = TabHost(rootView: TabFace(s: store.settings))
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.contentView = host
        host.toolTip = "Click or pull to open the chat. Drag up or down to move."
        host.onClick = toggle
        host.onPull = { [weak self] dx in
            guard let self, chat == nil else { return }
            pull(dx.map { max(0, self.store.settings.tabSide == .left ? $0 : -$0) })
        }
        host.onSlide = { [weak self] dy in
            guard let self, let area = NSScreen.screens.first?.visibleFrame else { return }
            self.store.settings.tabSpot = min(max(self.store.settings.tabSpot + dy / area.height, 0.05), 0.95)
        }
        store.$settings.receive(on: RunLoop.main).sink { [weak self] in self?.update($0) }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).receive(on: RunLoop.main)
            .sink { [weak self] _ in if let self { update(self.store.settings) } }.store(in: &bag)
    }

    func letClicksThrough(_ on: Bool) { panel.ignoresMouseEvents = on }

    private func update(_ s: Settings) {
        host.rootView = TabFace(s: s, out: chat != nil)
        guard s.showTab, let area = NSScreen.screens.first?.visibleFrame else { panel.orderOut(nil); return }
        panel.setFrame(Place.tab(s.tabSide, y: s.tabSpot, area: area, chat: chat), display: true)
        panel.orderFrontRegardless()
    }
}

private final class TabHost: NSHostingView<TabFace> {
    var onClick: () -> Void = {}, onPull: (Double?) -> Void = { _ in }, onSlide: (Double) -> Void = { _ in }
    private enum Drag { case none, pull, slide }
    private var drag = Drag.none, from = CGPoint.zero, last = CGPoint.zero

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { frame.contains(p) ? self : nil }
    override func mouseDown(with e: NSEvent) { from = NSEvent.mouseLocation; last = from; drag = .none }
    override func mouseDragged(with e: NSEvent) {
        let p = NSEvent.mouseLocation, dx = p.x - from.x, dy = p.y - from.y
        if drag == .none, hypot(dx, dy) >= 5 { drag = abs(dx) >= abs(dy) ? .pull : .slide }
        if drag == .pull { onPull(dx) }
        if drag == .slide { onSlide(p.y - last.y) }
        last = p
    }
    override func mouseUp(with e: NSEvent) {
        if drag == .none { onClick() }
        if drag == .pull { onPull(nil) }
        drag = .none
    }
}
