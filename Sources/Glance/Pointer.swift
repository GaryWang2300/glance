import AppKit
import SwiftUI

/// One thing the answer draws on the screen. Spots are fractions of the picture's width and height, counted from the top left.
struct Mark: Equatable {
    enum Kind: String { case box, circle, arrow, note }
    var kind: Kind
    /// The corners of a box or circle, or an arrow's start and tip. A note only uses the first.
    var from: CGPoint, to: CGPoint
    var label = ""

    static let most = 6
    static let help = """
    When it helps to show the user something in the picture, or they ask you to show, mark, circle or draw it, you can draw on their screen. End with up to 6 extra lines like these:
    DRAW: circle, left, top, right, bottom, short label
    DRAW: box, left, top, right, bottom, short label
    DRAW: arrow, start x, start y, tip x, tip y, short label
    DRAW: note, x, y, a few words
    The numbers go from 0 to 1000 across and down the latest picture. Fit circles and boxes closely around the thing itself. An arrow's tip touches what it is about, and its start is in an empty spot nearby. \
    Put notes in empty spots, so they don't cover anything the user needs to read. Labels can be left out, and are at most 6 words; notes at most 12. If the order matters, start labels with 1, 2, 3. \
    Use as few as possible: usually one is enough, and most answers need none. The user sees the drawings instead of these lines, on top of the real window, and they fade by themselves. \
    Always write a few words above them. Draw only in a message without DO lines, once the work is done.
    """

    static func all(in text: String) -> [Mark] {
        Array(text.split(separator: "\n").compactMap { l in
            l.hasPrefix("DRAW:") ? read(l.dropFirst(5)) : l.hasPrefix("POINT:") ? read("box," + l.dropFirst(6)) : nil
        }.prefix(most))
    }

    private static func read(_ line: Substring) -> Mark? { read(String(line)) }
    private static func read(_ line: String) -> Mark? {
        let head = line.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard head.count == 2, let kind = Kind(rawValue: head[0].lowercased()) else { return nil }
        let count = kind == .note ? 2 : 4
        let parts = head[1].split(separator: ",", maxSplits: count).map { $0.trimmingCharacters(in: .whitespaces) }
        let n = parts.prefix(count).compactMap(Double.init)
        guard n.count == count, n.allSatisfy({ 0...1000 ~= $0 }) else { return nil }
        let label = parts.count > count ? String(parts[count].trimmingCharacters(in: CharacterSet(charactersIn: "\"“”")).prefix(kind == .note ? 120 : 60)) : ""
        let a = CGPoint(x: n[0] / 1000, y: n[1] / 1000), b = count == 4 ? CGPoint(x: n[2] / 1000, y: n[3] / 1000) : a
        switch kind {
        case .box, .circle: guard b.x > a.x, b.y > a.y else { return nil }
        case .arrow: guard a != b else { return nil }
        case .note: guard !label.isEmpty else { return nil }
        }
        return Mark(kind: kind, from: a, to: b, label: label)
    }

    /// The answer without its drawing lines, including one that is still being written.
    static func hide(in text: String) -> String {
        let hidden = ["POINT:", "DRAW:", "DO:"]
        var lines = text.components(separatedBy: "\n").filter { l in !hidden.contains { l.hasPrefix($0) } }
        if let l = lines.last, l.count >= 2, hidden.contains(where: { $0.hasPrefix(l) }) { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A mark with its place worked out, in points from the top left of the screen it's on.
struct Placed: Equatable {
    var kind: Mark.Kind
    /// Around the target for a box or circle. Empty for the others.
    var shape = CGRect.zero
    var tail = CGPoint.zero, tip = CGPoint.zero
    var label = "", tag = CGRect.zero

    static let font = NSFont.systemFont(ofSize: 13, weight: .semibold), pad = CGSize(width: 10, height: 5)

    static func measure(_ label: String) -> CGSize {
        let r = (label as NSString).boundingRect(with: CGSize(width: 220, height: 200), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return CGSize(width: ceil(r.width) + 2 * pad.width + 2, height: ceil(r.height) + 2 * pad.height)
    }

    /// `frame` is where the picture is on the screen now, and `size` is the whole screen, both counted from the top left.
    static func all(_ marks: [Mark], frame: CGRect, size: CGSize, measure: (String) -> CGSize = Placed.measure) -> [Placed] {
        let room = CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 6)
        func spot(_ p: CGPoint) -> CGPoint { CGPoint(x: frame.minX + p.x * frame.width, y: frame.minY + p.y * frame.height) }
        var out = marks.map { m in
            let a = spot(m.from), b = spot(m.to)
            var p = Placed(kind: m.kind, label: m.label)
            switch m.kind {
            case .box: p.shape = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).insetBy(dx: -5, dy: -5)
            // A circle needs more room, or it would cut through the corners of what it's around.
            case .circle: p.shape = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).insetBy(dx: -8 - (b.x - a.x) * 0.1, dy: -7 - (b.y - a.y) * 0.2)
            case .arrow: p.tail = a; p.tip = b
            case .note: p.tail = a
            }
            return p
        }
        // Each label takes the first spot that is on the screen and clear of the other marks.
        var taken = out.flatMap { p in p.kind == .arrow ? [CGRect(x: p.tip.x - 12, y: p.tip.y - 12, width: 24, height: 24)] : p.kind == .note ? [] : [p.shape] }
        for i in out.indices where !out[i].label.isEmpty {
            let p = out[i], s = measure(p.label), r = p.shape
            func at(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: x, y: y, width: s.width, height: s.height) }
            let up = p.tip.y > p.tail.y, choices: [CGRect]
            switch p.kind {
            case .box, .circle:
                let x = p.kind == .box ? r.minX : r.midX - s.width / 2
                choices = [at(x, r.minY - s.height - 6), at(x, r.maxY + 6), at(r.maxX + 8, r.midY - s.height / 2), at(r.minX - s.width - 8, r.midY - s.height / 2)]
            case .arrow:
                let over = at(p.tail.x - s.width / 2, p.tail.y - s.height - 3), under = at(p.tail.x - s.width / 2, p.tail.y + 3)
                choices = [up ? over : under, p.tip.x > p.tail.x ? at(p.tail.x - s.width - 4, p.tail.y - s.height / 2) : at(p.tail.x + 4, p.tail.y - s.height / 2), up ? under : over]
            case .note:
                choices = [at(p.tail.x, p.tail.y), at(p.tail.x, p.tail.y + s.height + 6), at(p.tail.x, p.tail.y - s.height - 6)]
            }
            let inside = choices.map { c in CGRect(x: min(max(c.minX, room.minX), room.maxX - s.width), y: min(max(c.minY, room.minY), room.maxY - s.height), width: s.width, height: s.height) }
            out[i].tag = inside.first { c in !taken.contains { $0.intersects(c) } } ?? inside[0]
            taken.append(out[i].tag)
        }
        return out
    }
}

struct DrawingView: View {
    let marks: [Placed], color: NSColor
    /// Off for tests and for people who prefer less motion.
    var animated = true
    @State private var drawn = false

    var body: some View {
        let ink = Color(nsColor: color), edge: Color = color.isLight ? .black.opacity(0.45) : .white.opacity(0.75)
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(marks.enumerated()), id: \.offset) { i, m in
                let on = drawn || !animated, move = animated ? Animation.easeOut(duration: 0.35).delay(Double(i) * 0.25) : nil
                if m.kind != .note {
                    let path = Self.line(m)
                    // A thin edge in the opposite shade keeps it visible on any background.
                    path.trim(from: 0, to: on ? 1 : 0).stroke(edge, style: .init(lineWidth: 6, lineCap: .round, lineJoin: .round)).animation(move, value: drawn)
                    path.trim(from: 0, to: on ? 1 : 0).stroke(ink, style: .init(lineWidth: 3.5, lineCap: .round, lineJoin: .round)).animation(move, value: drawn)
                }
                if !m.label.isEmpty {
                    Text(m.label).font(.init(Placed.font)).foregroundStyle(color.isLight ? .black : .white)
                        .padding(.horizontal, Placed.pad.width).frame(width: m.tag.width, height: m.tag.height, alignment: .leading)
                        .background(ink, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(edge, lineWidth: 1))
                        .opacity(on ? 1 : 0).animation(move, value: drawn)
                        .offset(x: m.tag.minX, y: m.tag.minY)
                }
            }
        }
        .ignoresSafeArea()      // The panel goes under the menu bar and the notch.
        .onAppear { drawn = true }
    }

    static func line(_ m: Placed) -> Path {
        switch m.kind {
        case .box: return Path(roundedRect: m.shape, cornerRadius: 9, style: .continuous)
        case .circle: return Path(ellipseIn: m.shape)
        case .note: return Path()
        case .arrow:
            let dx = m.tip.x - m.tail.x, dy = m.tip.y - m.tail.y, long = max(1, hypot(dx, dy)), bend = min(28, long * 0.15)
            let middle = CGPoint(x: (m.tail.x + m.tip.x) / 2 - dy / long * bend, y: (m.tail.y + m.tip.y) / 2 + dx / long * bend)
            // The head follows the curve's own direction where it ends.
            let angle = atan2(m.tip.y - middle.y, m.tip.x - middle.x), head = min(16, max(8, long * 0.3))
            func side(_ turn: Double) -> CGPoint { CGPoint(x: m.tip.x - head * cos(angle + turn), y: m.tip.y - head * sin(angle + turn)) }
            return Path { p in
                p.move(to: m.tail); p.addQuadCurve(to: m.tip, control: middle)
                p.move(to: side(0.5)); p.addLine(to: m.tip); p.addLine(to: side(-0.5))
            }
        }
    }
}

/// Draws on top of the screen. Clicks pass through, and it all goes away by itself.
@MainActor final class Highlighter {
    private var panel: NSPanel?
    private var timer: Task<Void, Never>?
    private var watchers: [Any] = []
    var isShowing: Bool { panel != nil }
    /// Where the drawings are on the screen, so other windows can keep out of the way.
    private(set) var covered: [CGRect] = []

    /// `place` gives the picture's place right now, or nil once its window is gone. The drawings follow it.
    /// `size` is how big it was in the picture. After a change of size, things aren't where they were, so nothing is drawn and it returns false.
    @discardableResult func draw(_ marks: [Mark], color: NSColor, seconds: Double, size: CGSize? = nil, place: @escaping () -> CGRect?) -> Bool {
        clear()
        guard !marks.isEmpty, var frame = place(), frame.width > 0, let screen = Self.screen(for: frame) else { return false }
        if let size, abs(size.width - frame.width) > 1 || abs(size.height - frame.height) > 1 { return false }
        let p = make(screen.frame)
        func fill(_ animated: Bool) {
            let area = p.frame, local = CGRect(x: frame.minX - area.minX, y: area.maxY - frame.maxY, width: frame.width, height: frame.height)
            let placed = Placed.all(marks, frame: local, size: area.size)
            covered = placed.flatMap { m in
                [m.shape, m.tag, m.kind == .arrow ? CGRect(x: min(m.tail.x, m.tip.x), y: min(m.tail.y, m.tip.y), width: abs(m.tip.x - m.tail.x), height: abs(m.tip.y - m.tail.y)).insetBy(dx: -10, dy: -10) : .zero]
            }.filter { $0.width > 0 }.map { CGRect(x: area.minX + $0.minX, y: area.maxY - $0.maxY, width: $0.width, height: $0.height) }
            p.contentView = NSHostingView(rootView: DrawingView(marks: placed, color: color, animated: animated).frame(width: area.width, height: area.height))
        }
        fill(!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        p.orderFrontRegardless()
        panel = p
        // After scrolling, the drawings would be around the wrong things.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] e in if abs(e.scrollingDeltaY) + abs(e.scrollingDeltaX) > 2 { self?.clear() } }) { watchers.append(m) }
        timer = Task { [weak self] in
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                guard let now = place(), let on = Self.screen(for: now) else { break }
                guard now != frame else { continue }
                // A new size moves things around inside the window, so only a move can be followed.
                guard now.size == frame.size else { break }
                frame = now
                if on.frame != p.frame { p.setFrame(on.frame, display: false) }
                fill(false)
            }
            self?.clear()
        }
        return true
    }

    /// A plain outline, such as the flash around what was just looked at.
    func outline(_ r: CGRect, color: NSColor, seconds: Double) {
        draw([Mark(kind: .box, from: .zero, to: CGPoint(x: 1, y: 1))], color: color, seconds: seconds) { r }
    }

    func clear() {
        timer?.cancel(); timer = nil
        watchers.forEach(NSEvent.removeMonitor); watchers = []
        panel?.orderOut(nil); panel = nil
        covered = []
    }

    static func screen(for r: CGRect) -> NSScreen? {
        func shared(_ s: NSScreen) -> CGFloat { let i = s.frame.intersection(r); return i.isNull ? 0 : i.width * i.height }
        return NSScreen.screens.max { shared($0) < shared($1) }.flatMap { shared($0) > 0 ? $0 : nil }
    }

    private func make(_ frame: CGRect) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        return p
    }
}
