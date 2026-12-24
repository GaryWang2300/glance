import Combine
import Foundation

enum HelpStyle: String, Codable, CaseIterable, Identifiable {
    case steps, hints, answer
    var id: String { rawValue }
    var title: String {
        switch self {
        case .steps: "Answer plus steps"
        case .hints: "Hints first"
        case .answer: "Just the answer"
        }
    }
    var prompt: String {
        switch self {
        case .steps: "Give the answer first, in bold on its own line. Then explain how to get there in short numbered steps."
        case .hints: "Do not give the answer yet. Give one or two hints that get the user moving, and offer the full solution if they ask."
        case .answer: "Give only the answer, as briefly as possible, with no explanation unless the user asks."
        }
    }
}

enum ChatPlace: String, Codable, CaseIterable, Identifiable {
    case beside, left, right, free
    var id: String { rawValue }
    var title: String {
        switch self {
        case .beside: "Next to the floating button"
        case .left: "Sidebar on the left"
        case .right: "Sidebar on the right"
        case .free: "Wherever I last put it"
        }
    }
}

enum Theme: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct Shortcut: Codable, Equatable {
    var enabled = true
    var keyCode: Int
    /// Raw NSEvent.ModifierFlags.
    var modifiers: UInt
}

struct Settings: Codable, Equatable {
    // AI
    var model = "sonnet"
    var helpStyle = HelpStyle.steps
    var extraInstructions = ""
    var answerRightAway = true
    var newChatEachTime = true
    // Voice and control
    var name = "Athena"
    /// Keeps the microphone on and answers to "Hey Glance".
    var alwaysListen = false
    var canControl = true
    var askFirst = AskFirst.risky
    // Floating button
    var showButton = true
    var showAreaButton = true
    var buttonSize = 40.0
    var buttonOpacity = 0.96
    var buttonVertical = true
    var buttonSnaps = true
    var buttonIcon = "sparkles"
    var accent = "#6C8CFF"
    var buttonBackground = "#17181C"
    /// Center of the button on screen. Empty until it is moved.
    var buttonSpot: [Double] = []
    // Dock, and the pull-out tab on the side of the screen
    var showInDock = true
    var showTab = true
    var tabSide = Side.left
    var tabSpot = 0.5
    // Menu bar
    var showMenuIcon = true
    var menuIcon = "sparkles"
    /// Talking uses the slim bar at the top of the screen instead of the chat window.
    var showBar = true
    // Chat window
    var place = ChatPlace.beside
    var chatWidth = 400.0
    var chatHeight = 540.0
    var chatSpot: [Double] = []
    var theme = Theme.system
    var textSize = 14.0
    var cornerRadius = 22.0
    var showPicture = true
    var showUsage = true
    var pointAtScreen = true
    var flashCapture = true
    // Shortcuts: Option+Command+G and Option+Command+R
    var windowShortcut = Shortcut(keyCode: 5, modifiers: 0x180000)
    var areaShortcut = Shortcut(keyCode: 15, modifiers: 0x180000)
    /// Hold to talk: Option+Command+A
    var talkShortcut = Shortcut(keyCode: 0, modifiers: 0x180000)

    /// Reads each setting on its own, so one bad value never loses the rest.
    static func decode(_ data: Data) -> (settings: Settings, problems: [String])? {
        guard let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var good = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings()))) as? [String: Any] else { return nil }
        var problems: [String] = []
        for (key, value) in saved where good[key] != nil {
            var trial = good
            trial[key] = value
            if (try? JSONDecoder().decode(Settings.self, from: JSONSerialization.data(withJSONObject: trial))) != nil { good = trial } else { problems.append(key) }
        }
        guard var s = try? JSONDecoder().decode(Settings.self, from: JSONSerialization.data(withJSONObject: good)) else { return nil }
        s.buttonSize = min(max(s.buttonSize, 28), 72)
        s.buttonOpacity = min(max(s.buttonOpacity, 0.3), 1)
        s.chatWidth = min(max(s.chatWidth, 320), 900)
        s.chatHeight = min(max(s.chatHeight, 320), 1400)
        s.textSize = min(max(s.textSize, 11), 22)
        s.cornerRadius = min(max(s.cornerRadius, 12), 32)
        s.tabSpot = min(max(s.tabSpot, 0.05), 0.95)
        if !AIModel.all.contains(where: { $0.id == s.model }) { s.model = Settings().model }
        return (s, problems.sorted())
    }
}

@MainActor final class SettingsStore: ObservableObject {
    @Published var settings: Settings
    @Published var saveError: String?
    private let url: URL
    private var bag = Set<AnyCancellable>()
    nonisolated static let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(Bundle.main.bundleIdentifier == "local.glance.preview" ? "Glance Preview/settings.json" : "Glance/settings.json")

    init(url: URL = SettingsStore.file) {
        self.url = url
        var loaded: Settings?
        if let data = try? Data(contentsOf: url) {
            let result = Settings.decode(data)
            if result == nil || !result!.problems.isEmpty {
                try? FileManager.default.copyItem(at: url, to: url.deletingPathExtension().appendingPathExtension("backup-\(Int(Date().timeIntervalSince1970)).json"))
            }
            loaded = result?.settings
        }
        settings = loaded ?? Settings()
        $settings.dropFirst().removeDuplicates().debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] in self?.save($0) }.store(in: &bag)
    }

    func flush() { save(settings) }

    private func save(_ value: Settings) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try encoder.encode(value).write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            saveError = nil
        } catch { saveError = error.localizedDescription }
    }
}
