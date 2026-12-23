import AppKit

/// A spot in the picture that the answer wants to show, as fractions of its width and height, counted from the top left.
struct Pointer: Equatable {
    var box: CGRect, label: String

    static func find(in text: String) -> Pointer? {
        guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("POINT:") }) else { return nil }
        let parts = line.dropFirst(6).split(separator: ",", maxSplits: 4).map { $0.trimmingCharacters(in: .whitespaces) }
        let n = parts.prefix(4).compactMap(Double.init)
        guard n.count == 4, n.allSatisfy({ 0...1000 ~= $0 }), n[2] > n[0], n[3] > n[1] else { return nil }
        return Pointer(box: CGRect(x: n[0] / 1000, y: n[1] / 1000, width: (n[2] - n[0]) / 1000, height: (n[3] - n[1]) / 1000),
                       label: parts.count > 4 ? String(parts[4].prefix(60)) : "")
    }

    /// The answer without its POINT line, including one that is still being written.
    static func hide(in text: String) -> String {
        var lines = text.components(separatedBy: "\n").filter { !$0.hasPrefix("POINT:") && !$0.hasPrefix("DO:") }
        if let l = lines.last, l.count >= 2, "POINT:".hasPrefix(l) || "DO:".hasPrefix(l) { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func onScreen(_ f: CGRect) -> CGRect {
        CGRect(x: f.minX + box.minX * f.width, y: f.maxY - box.maxY * f.height, width: box.width * f.width, height: box.height * f.height)
    }
}

/// Draws a box on top of the screen. Clicks pass through it, and it goes away by itself.
@MainActor final class Highlighter {
    private var panel: NSPanel?
    private var timer: Task<Void, Never>?

    func show(_ r: CGRect, label: String, color: NSColor, seconds: Double) {
        clear()
        let room = CGFloat(34)
        let p = NSPanel(contentRect: r.insetBy(dx: -room, dy: -room), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.contentView = HighlightView(color: color, label: label, room: room)
        p.orderFrontRegardless()
        panel = p
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.clear() }
        }
    }
    func clear() { timer?.cancel(); timer = nil; panel?.orderOut(nil); panel = nil }
}

final class HighlightView: NSView {
    let color: NSColor, label: String, room: CGFloat
    init(color: NSColor, label: String, room: CGFloat) { self.color = color; self.label = label; self.room = room; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirty: NSRect) {
        let r = bounds.insetBy(dx: room - 5, dy: room - 5)
        let path = NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9)
        path.lineWidth = 3
        color.setStroke()
        path.stroke()
        guard !label.isEmpty else { return }
        let ink: NSColor = color.isLight ? .black : .white
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let t = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: ink, .paragraphStyle: style])
        let w = min(ceil(t.size().width) + 18, bounds.width)
        let tag = CGRect(x: r.minX, y: r.maxY + 4, width: w, height: 22)
        color.setFill()
        NSBezierPath(roundedRect: tag, xRadius: 11, yRadius: 11).fill()
        t.draw(in: CGRect(x: tag.minX + 9, y: tag.minY + 3, width: w - 18, height: 16))
    }
}
