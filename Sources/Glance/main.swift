import AppKit

signal(SIGPIPE, SIG_IGN)      // Claude quitting early must not take Glance down with it.
let arguments = CommandLine.arguments
if let i = arguments.firstIndex(of: "--self-test") {
    let group = arguments.count > i + 1 ? arguments[i + 1] : "all"
    let extra = arguments.count > i + 2 ? arguments[i + 2] : nil
    Task { @MainActor in exit(await SelfTest.run(group, extra) ? 0 : 1) }
    NSApplication.shared.setActivationPolicy(.prohibited)
    NSApplication.shared.run()
} else {
    let delegate = MainActor.assumeIsolated { AppDelegate() }
    NSApplication.shared.delegate = delegate
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.run()
}
