import SwiftUI

extension NSColor {
    convenience init(hex: String) {
        let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), radix: 16) ?? 0x888888
        self.init(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    var hex: String {
        guard let c = usingColorSpace(.sRGB) else { return "#888888" }
        let p = [c.redComponent, c.greenComponent, c.blueComponent].map { Int((max(0, min(1, $0)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", p[0], p[1], p[2])
    }
    var isLight: Bool {
        guard let c = usingColorSpace(.sRGB) else { return false }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.58
    }
}
extension Color {
    init(hex: String) { self.init(nsColor: NSColor(hex: hex)) }
    static func readable(on hex: String) -> Color { NSColor(hex: hex).isLight ? .black : .white }
}

enum Block: Equatable {
    case heading(String), text(String), item(marker: String, text: String, depth: Int), code(String), rule

    static func parse(_ source: String) -> [Block] {
        var out: [Block] = [], paragraph: [String] = [], code: [String]?
        func flush() { if !paragraph.isEmpty { out.append(.text(paragraph.joined(separator: "\n"))); paragraph = [] } }
        for raw in source.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code!.append(raw); continue }
            if line.isEmpty { flush(); continue }
            let depth = min(raw.prefix { $0 == " " }.count / 2, 3)
            if let m = line.firstMatch(of: #/^#{1,6} +(.+)$/#) { flush(); out.append(.heading(String(m.1))) }
            else if line.wholeMatch(of: #/-{3,}|\*{3,}/#) != nil { flush(); out.append(.rule) }
            else if let m = line.firstMatch(of: #/^[-*•] +(.+)$/#) { flush(); out.append(.item(marker: "•", text: String(m.1), depth: depth)) }
            else if let m = line.firstMatch(of: #/^(\d{1,3})[.)] +(.+)$/#) { flush(); out.append(.item(marker: "\(m.1).", text: String(m.2), depth: depth)) }
            else { paragraph.append(line) }
        }
        flush()
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }      // still being written
        return out
    }

    /// Bold, italics and code. Links are shown as plain text, so nothing on screen can plant a link for you to click.
    static func inline(_ s: String) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for run in a.runs where run.link != nil { a[run.range].link = nil }
        return a
    }
}

struct MarkdownView: View {
    let source: String, size: Double, radius: Double
    var body: some View {
        VStack(alignment: .leading, spacing: size * 0.6) {
            ForEach(Array(Block.parse(source).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let t): Text(Block.inline(t)).font(.system(size: size * 1.12, weight: .semibold)).padding(.top, size * 0.2)
                case .text(let t): Text(Block.inline(t)).lineSpacing(size * 0.2)
                case .item(let marker, let t, let depth):
                    HStack(alignment: .firstTextBaseline, spacing: size * 0.5) {
                        Text(marker).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: size * 1.1, alignment: .trailing)
                        Text(Block.inline(t)).lineSpacing(size * 0.2)
                    }.padding(.leading, Double(depth) * size)
                case .code(let t):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(t).font(.system(size: size * 0.9, design: .monospaced)).padding(10)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                case .rule: Divider()
                }
            }
        }
        .font(.system(size: size)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        // About 60 characters, so lines stay easy to read in a wide window.
        .frame(maxWidth: size * 31, alignment: .leading)
    }
}
