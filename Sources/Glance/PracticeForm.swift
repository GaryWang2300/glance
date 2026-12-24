import AppKit

/// A made-up form for testing real clicks and typing. It writes what is in it to a file, and its Send button sends nothing.
@MainActor final class PracticeForm: NSObject, NSTextFieldDelegate {
    private static var kept: PracticeForm?
    private let log: URL
    private var fields: [String: NSTextField] = [:], button: NSButton!, sent = false, window: NSWindow!
    /// A pink square that tests look for in pictures.
    private let mark = NSView()

    static func show(_ path: String) async {
        let form = PracticeForm(URL(fileURLWithPath: path))
        kept = form
        try? await Task.sleep(for: .seconds(60))
    }

    private init(_ log: URL) {
        self.log = log
        super.init()
        NSApp.setActivationPolicy(.regular)
        // Pasting only works in an app that has a Paste menu item.
        let main = NSMenu(), edit = NSMenuItem(), menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.submenu = menu
        main.addItem(NSMenuItem()); main.addItem(edit)
        NSApp.mainMenu = main
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Practice form"
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 520, height: 300))
        for (i, name) in ["Name", "City", "Phone"].enumerated() {
            let y = 230 - CGFloat(i) * 60, label = NSTextField(labelWithString: name), field = NSTextField(frame: CGRect(x: 130, y: y, width: 340, height: 26))
            label.frame = CGRect(x: 40, y: y + 2, width: 80, height: 20)
            field.delegate = self
            field.setAccessibilityLabel(name)
            view.addSubview(label); view.addSubview(field)
            fields[name] = field
        }
        button = NSButton(title: "Send", target: self, action: #selector(send))
        button.frame = CGRect(x: 380, y: 30, width: 90, height: 32)
        view.addSubview(button)
        mark.frame = CGRect(x: 40, y: 40, width: 24, height: 24)
        mark.wantsLayer = true
        mark.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).cgColor
        view.addSubview(mark)
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { self.write() } }
    }

    func controlTextDidChange(_ n: Notification) { write() }
    @objc private func send() { sent = true; write() }

    private func write() {
        var d = ["sent": sent ? "yes" : "no"]
        for (name, v) in fields.map({ ($0.key, $0.value as NSView) }) + [("Send", button as NSView), ("Mark", mark)] {
            let r = window.convertToScreen(v.convert(v.bounds, to: nil))
            d["at " + name] = "\(r.midX),\(r.midY)"
            if let f = v as? NSTextField { d[name] = f.stringValue }
        }
        try? JSONEncoder().encode(d).write(to: log, options: .atomic)
    }
}
