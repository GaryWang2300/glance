import Foundation

/// One entry in the AI menu. To add another company's AI, add its models here and give it its own AISession.
struct AIModel: Identifiable, Equatable {
    let id: String, name: String, note: String
    static let all = [
        AIModel(id: "haiku", name: "Claude Haiku", note: "fastest"),
        AIModel(id: "sonnet", name: "Claude Sonnet", note: "balanced"),
        AIModel(id: "opus", name: "Claude Opus", note: "strongest, uses your limits faster"),
    ]
}

struct Picture { let data: Data, type: String }
enum AIEvent: Equatable {
    case text(String), done, failed(String)
    /// How much of the plan's 5-hour limit is used, from 0 to 1.
    case usage(Double)
}

protocol AISession: AnyObject {
    func send(_ text: String, picture: Picture?)
    /// Cuts off the answer being written but remembers the chat. A result still arrives afterwards.
    func interrupt()
    func stop()
    /// False once the program behind it has quit.
    var alive: Bool { get }
}

/// Talks to the Claude Code program on this Mac, so it uses your Claude plan. No API key is involved.
/// Claude gets no tools: it can't open files, run anything or use your other connections. Chats are not saved.
final class ClaudeSession: AISession, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let queue = DispatchQueue(label: "glance.claude")
    private let writer = DispatchQueue(label: "glance.claude.write")
    private var buffer = Data(), complaint = "", ended = false
    private let onEvent: @MainActor (AIEvent) -> Void

    static var program: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Only the basics are passed on, so a stray API key in the environment can never cause a bill.
    static var environment: [String: String] {
        var e = ProcessInfo.processInfo.environment.filter { ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG"].contains($0.key) }
        e["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return e
    }

    init(model: String, system: String, onEvent: @escaping @MainActor (AIEvent) -> Void) throws {
        self.onEvent = onEvent
        guard let program = Self.program else {
            throw NSError(domain: "Glance", code: 1, userInfo: [NSLocalizedDescriptionKey: "Claude Code isn't installed on this Mac, and Glance needs it to use your Claude plan."])
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Glance-empty")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        process.executableURL = program
        process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                             "--tools", "", "--safe-mode", "--strict-mcp-config", "--no-session-persistence", "--model", model, "--system-prompt", system]
        process.environment = Self.environment
        process.currentDirectoryURL = folder
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil }
            guard let self else { return }
            queue.async { self.receive(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil }
            guard let self else { return }
            queue.async { self.complaint = String((self.complaint + String(decoding: data, as: UTF8.self)).suffix(400)) }
        }
        try process.run()
    }

    deinit { if process.isRunning { process.terminate() } }

    func send(_ text: String, picture: Picture?) {
        let line = Self.message(text, picture)
        // Off the main thread: a big picture fills the pipe until Claude reads it.
        writer.async { [handle = input.fileHandleForWriting] in try? handle.write(contentsOf: line) }
    }

    func interrupt() {
        let line = Data(#"{"type":"control_request","request_id":"\#(UUID().uuidString)","request":{"subtype":"interrupt"}}"#.utf8) + Data("\n".utf8)
        writer.async { [handle = input.fileHandleForWriting] in try? handle.write(contentsOf: line) }
    }

    var alive: Bool { process.isRunning && !queue.sync { ended } }

    func stop() { if process.isRunning { process.terminate() } }

    static func message(_ text: String, _ picture: Picture?) -> Data {
        var content: [[String: Any]] = []
        if let p = picture { content.append(["type": "image", "source": ["type": "base64", "media_type": p.type, "data": p.data.base64EncodedString()]]) }
        content.append(["type": "text", "text": text])
        let body: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        return try! JSONSerialization.data(withJSONObject: body) + Data("\n".utf8)
    }

    static func parse(_ line: Data) -> AIEvent? {
        guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return nil }
        switch d["type"] as? String {
        case "stream_event":
            guard let e = d["event"] as? [String: Any], e["type"] as? String == "content_block_delta",
                  let delta = e["delta"] as? [String: Any], delta["type"] as? String == "text_delta", let t = delta["text"] as? String else { return nil }
            return .text(t)
        case "result":
            guard d["is_error"] as? Bool == true || d["subtype"] as? String != "success" else { return .done }
            return .failed(explain(d["result"] as? String ?? ""))
        case "rate_limit_event":
            guard let info = d["rate_limit_info"] as? [String: Any], let all = info["unifiedWindows"] as? [String: Any],
                  let five = all["five_hour"] as? [String: Any], let used = five["utilization"] as? Double else { return nil }
            return .usage(used)
        default: return nil
        }
    }

    static func explain(_ raw: String) -> String {
        let l = raw.lowercased()
        if l.contains("/login") || l.contains("not logged in") || l.contains("authenticat") {
            return "Claude isn't signed in on this Mac. Open Terminal, type claude, and sign in. Then try again."
        }
        return raw.isEmpty ? "Claude stopped before it answered. Try again." : raw
    }

    private func receive(_ data: Data) {
        guard !ended else { return }
        if data.isEmpty { ended = true; emit(.failed(Self.explain(complaint.trimmingCharacters(in: .whitespacesAndNewlines)))); return }
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            if let event = Self.parse(line) { emit(event) }
        }
    }

    private func emit(_ e: AIEvent) { DispatchQueue.main.async { [onEvent] in MainActor.assumeIsolated { onEvent(e) } } }

    /// "Signed in (Pro plan)" for Settings.
    static func status() async -> (ok: Bool, text: String) {
        guard let program else { return (false, "Claude Code isn't installed") }
        return await Task.detached {
            let p = Process(), out = Pipe()
            p.executableURL = program
            p.arguments = ["auth", "status"]
            p.environment = environment
            p.standardOutput = out
            p.standardError = FileHandle.nullDevice
            p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return (false, "Claude Code didn't start") }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            guard d?["loggedIn"] as? Bool == true else { return (false, "Not signed in") }
            return (true, "Signed in" + ((d?["subscriptionType"] as? String).map { " (\($0.capitalized) plan)" } ?? ""))
        }.value
    }
}
