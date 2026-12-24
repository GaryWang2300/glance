import AppKit
import Carbon.HIToolbox

/// Checks and carries out steps in other apps. Every step is checked again right before it happens.
@MainActor final class Hands {
    /// The app you were last in, never Glance itself.
    var front: () -> pid_t? = { nil }
    /// Gives the keyboard back to the other app.
    var letGo: () -> Void = {}
    /// Glance's own windows let clicks through while it clicks.
    var clicksThrough: (Bool) -> Void = { _ in }
    var policy: () -> AskFirst = { .risky }

    /// What the latest step was checked against. It must still be so when the step happens.
    private var judgedApp: pid_t?, judged = Target(), judgedFocus: Target?
    /// What each click of a group was aimed at when Claude saw the picture.
    private var plan: [(step: Action, aim: Target)] = [], planApp: pid_t?
    private var doubleClicked = false
    /// For tests: what the latest step was aimed at. Names and places only.
    var about: String { "at \(judged), cursor in \(judgedFocus.map { "\($0)" } ?? "unknown")" }

    /// Where a click would land, counted from the top left of the main screen.
    private func spot(_ a: Action, _ shot: Shot?) -> CGPoint? {
        guard let x = a.x, let y = a.y, 0...1000 ~= x, 0...1000 ~= y, let shot,
              let f = shot.window.map({ Capture.frame(of: $0) }) ?? shot.frame, f.width > 0 else { return nil }
        return Control.flip(CGPoint(x: f.minX + f.width * x / 1000, y: f.maxY - f.height * y / 1000))
    }

    private func aim(_ a: Action, _ shot: Shot?) -> Target {
        guard a.action == .click, let pid = front(), let p = spot(a, shot) else { return Target() }
        return Control.target(at: p, in: pid)
    }

    // MARK: Groups of steps

    func prepare(_ steps: [Action], _ shot: Shot?) {
        planApp = front()
        plan = steps.count > 1 && Control.allowed ? steps.map { ($0, aim($0, shot)) } : []
    }

    /// Why a later step of a group can't go ahead on the old picture, or nil if all is still as Claude saw it.
    func recheck(_ i: Int, _ shot: Shot?) async -> String? {
        guard plan.indices.contains(i), i > 0 else { return "There is no plan for this step." }
        guard front() == planApp, let pid = planApp else { return "A different app came to the front." }
        let (a, aimed) = plan[i], before = plan[i - 1]
        if a.action == .click {
            guard aimed.isText || !aimed.words.isEmpty else { return "macOS can't tell what this is, so it needs a new picture first." }
            return aim(a, shot) == aimed ? nil : "What was there has changed."
        }
        guard a.action == .type || a.action == .key else { return nil }
        // Typing must land in the box Claude clicked. The app can need a moment to move the cursor there.
        for _ in 0..<8 {
            if let f = Control.focus(in: pid), f.isText {
                if before.step.action != .click { return nil }
                if before.aim.isText, let p = spot(before.step, shot), f.frame.contains(p) { return nil }
            }
            await Control.pause(50)
        }
        return "The cursor isn't in the right box."
    }

    // MARK: One step

    func judge(_ a: Action, _ shot: Shot?) -> Verdict {
        judgedApp = front()
        if [.click, .type, .key, .scroll, .closeWindow].contains(a.action), !Control.allowed {
            Control.requestAccess()
            return .refuse("Glance needs permission to control your Mac to do that. \(Control.accessPlace.how) Then ask again.")
        }
        judged = aim(a, shot)
        judgedFocus = nil
        if let pid = judgedApp {
            if a.action == .type { judged.selected = Control.hasSelection(in: pid) ?? doubleClicked }
            if a.action == .type || a.action == .key { judgedFocus = Control.focus(in: pid) }
        }
        return Guardrail.judge(a, app: judgedApp.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }, target: judged,
                               secure: IsSecureEventInputEnabled(), policy: policy())
    }

    /// With `picture` off, the next step of a group follows right away.
    func perform(_ a: Action, _ shot: Shot?, picture: Bool) async throws -> Shot? {
        let app = judgedApp
        if [.click, .type, .key, .scroll].contains(a.action) {
            try await yieldToUser()
            letGo()         // Keys must go to the app, never into Glance's own window.
            if let app, NSWorkspace.shared.frontmostApplication?.processIdentifier != app {
                if let other = NSRunningApplication(processIdentifier: app) { NSApp.yieldActivation(to: other); other.activate(from: .current) }
                for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.processIdentifier != app { try await Task.sleep(for: .milliseconds(25)) }
                try await Task.sleep(for: .milliseconds(150))
            }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app else { throw StepFailure("A different app came to the front.") }
        }
        if a.action == .type || a.action == .key {
            guard !IsSecureEventInputEnabled() else { throw StepFailure("A password field is active, so I didn't type.") }
            if let was = judgedFocus, let now = app.flatMap(Control.focus), now != was { throw StepFailure("The cursor moved, so I didn't type. Look again.") }
        }
        try Task.checkCancellation()
        var least = 0.2, most = 0.8
        if a.action != .look { doubleClicked = a.action == .click && a.double == true }
        switch a.action {
        case .openApp: try await Control.open(a.name ?? ""); (least, most) = (0.6, 1.8)
        case .quitApp: try Control.quit(a.name ?? "")
        case .closeWindow: if let app { try Control.closeWindow(of: app) }
        case .openURL: if let u = a.url.flatMap(URL.init(string:)) { NSWorkspace.shared.open(u) }; (least, most) = (1.2, 2.5)
        case .click:
            guard let p = spot(a, shot) else { throw StepFailure("There was no picture to click in. Look first.") }
            // The window may have moved or changed while you were deciding.
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            let owner = Control.owner(at: p, in: list, me: getpid())
            // Clicking the bare desktop makes macOS slide every window away.
            if owner == nil, ["", "AXMenuBar", "AXApplication"].contains(judged.role) { throw StepFailure("Nothing of this app is at that spot. Look again.") }
            if let owner, owner != app { throw StepFailure("\(NSRunningApplication(processIdentifier: owner)?.localizedName ?? "Another app") is covering that spot. Look again.") }
            if let app, Control.target(at: p, in: app) != judged { throw StepFailure("What was there has changed, so I didn't click. Look again.") }
            clicksThrough(true)
            await Control.click(p, double: a.double == true)
            await Control.pause(picture ? 100 : 60)
            clicksThrough(false)
        case .type: guard await Control.type(a.text ?? "", in: app) else { throw StepFailure("The text didn't appear in the box.") }
        case .key: if let (code, flags) = Action.parse(keys: a.keys ?? "") { Control.press(code, flags) } else { throw StepFailure("Unknown keys.") }
        case .scroll:
            clicksThrough(true)
            Control.scroll(a.direction ?? "down", at: spot(a, shot))
            await Control.pause(100)
            clicksThrough(false)
        case .look: least = 0; most = 0
        }
        guard picture else { await Control.pause(40); return nil }
        if most > 0, let now = front() { try await Capture.settle(now, least: least, most: most) }
        return await look()
    }

    func look() async -> Shot? {
        guard let now = front() else { return nil }
        return try? await Capture.app(now)
    }

    /// Your own mouse and keyboard come first.
    private func yieldToUser() async throws {
        for _ in 0..<150 {
            guard Control.userIsActive else { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw StepFailure("You were using the Mac, so I waited. Ask me to keep going when you're ready.")
    }
}
