import AVFoundation
import IOKit.audio

enum Wake {
    /// "Glance", and ways the speech model writes it when it is said quickly, such as "glans" and "glounce". Not "Glen", which is a real name.
    private static let soundsLike = "gl(?:a|o|ou|au)n(?:ce|ces|s|se|ds|ts|tz|z)"

    /// What was said after "Hey Glance", or nil if nobody said it. "Hey" and the chosen name work too.
    static func words(in text: String, name: String) -> String? { find(in: text, name: name).map { text[$0.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines) } }

    static func find(in text: String, name: String) -> Range<String.Index>? {
        let own = name.trimmingCharacters(in: .whitespaces)
        let names = soundsLike + (own.isEmpty ? "" : "|" + NSRegularExpression.escapedPattern(for: own))
        // Some accents come out as "He glanced," so that counts too, but only as the first words and with the pause after it.
        return text.range(of: "(?:\\b(?:hey|hay|hi|okay|ok|k)\\b[,.!]?\\s+(?:\(names))\\b|^\\s*he glanced(?=[,.]))[\\s,.!?:;-]*", options: [.regularExpression, .caseInsensitive])
    }

    /// Asks to take the drawings away.
    static func isClear(_ words: String) -> Bool {
        ["clear", "clear it", "clear that", "clear this", "clear the screen", "clear the drawings", "clear the drawing", "hide that", "hide it", "hide the drawings", "erase that", "erase it"]
            .contains(words.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)))
    }

    static func isStop(_ words: String) -> Bool {
        ["stop", "stop it", "stop that", "cancel", "cancel that", "never mind", "nevermind"].contains(words.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)))
    }
}

/// Finds "Hey Glance" in a stream of sound. Speech becomes text on this Mac; sound is only kept in memory, for a few seconds.
@MainActor final class Ears {
    var name: () -> String = { "" }
    /// It heard its name and is now listening to you.
    var onWake: () -> Void = {}
    /// What you said after its name. Empty if you said nothing.
    var onWords: (String) -> Void = { _ in }
    var transcribe: ([Float]) async -> String = { _ in "" }

    private static let frame = 480, rate = 16000.0        // 30 milliseconds
    private var rest: [Float] = [], clip: [Float] = []
    /// How loud the last 3 seconds were, to know the room's background noise.
    private var levels: [Float] = []
    private var loud = 0, still = 0.0, sinceCheck = 0.0, talking = false, fresh = false
    private(set) var awake = false
    /// How many words came up to and including its name. They are never passed on.
    private var sinceWake = 0.0, before = 2

    func reset() {
        (rest, clip, loud, still, sinceCheck, talking, fresh) = ([], [], 0, 0, 0, false, false)
        if awake { awake = false; onWords("") }
    }

    func hear(_ sound: [Float]) async {
        rest += sound
        var from = 0
        while rest.count - from >= Self.frame {
            let piece = Array(rest[from..<from + Self.frame])
            from += Self.frame
            await take(piece)
            if rest.isEmpty { return }         // reset while it was working
        }
        rest.removeFirst(min(from, rest.count))
    }

    private func take(_ piece: [Float]) async {
        let level = (piece.reduce(0) { $0 + $1 * $1 } / Float(piece.count)).squareRoot(), isLoud = level > max(0.004, background * 2.2)
        levels.append(level)
        if levels.count > 100 { levels.removeFirst() }
        let seconds = Double(piece.count) / Self.rate
        clip += piece
        loud = isLoud ? loud + 1 : 0
        still = isLoud ? 0 : still + seconds
        if loud >= 3 { talking = true; fresh = true }

        if awake {
            sinceWake += seconds
            let long = Double(clip.count) / Self.rate > 30
            if long || (fresh && still >= 1.1) {
                fresh = false
                let text = await transcribe(clip)
                // It heard its name before, even if this time the name was spelled some other way.
                let words = Wake.words(in: text, name: name()) ?? text.split(separator: " ").dropFirst(before).joined(separator: " ")
                if !words.isEmpty || long { end(words); return }
            }
            if !fresh, still >= 1.1, sinceWake > 7 { end("") }
            return
        }
        guard talking else { keep(0.5); return }
        sinceCheck += seconds
        let over = still >= 0.6
        guard over || sinceCheck >= 1.5 else { return }
        sinceCheck = 0
        let text = await transcribe(clip)
        if let r = Wake.find(in: text, name: name()) {
            before = text[..<r.upperBound].split(separator: " ").count
            let words = text[r.upperBound...]
            awake = true
            sinceWake = 0
            fresh = !words.isEmpty || !over
            onWake()
        } else if over { talking = false; fresh = false; keep(0.5) } else if Double(clip.count) / Self.rate > 5 { keep(2) }
    }

    /// Even while someone talks, the quietest moments show how loud the room itself is.
    private var background: Float { levels.isEmpty ? 0 : levels.sorted()[levels.count / 10] }
    private func keep(_ seconds: Double) { let n = Int(seconds * Self.rate); if clip.count > n { clip.removeFirst(clip.count - n) } }
    private func end(_ words: String) { awake = false; talking = false; fresh = false; still = 0; clip = []; onWords(words) }
}

/// Keeps the microphone on and passes the sound along. Prefers the Mac's own microphone, because using the one in Bluetooth headphones makes music sound worse.
final class OpenMic: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "glance.ears", qos: .userInitiated)
    private var session: AVCaptureSession?
    private let onSound: @Sendable ([Float]) -> Void

    init(_ onSound: @escaping @Sendable ([Float]) -> Void) { self.onSound = onSound }

    static func device() -> AVCaptureDevice? {
        let all = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified).devices
        return all.first { $0.transportType == Int32(bitPattern: UInt32(kIOAudioDeviceTransportTypeBuiltIn)) && !$0.isSuspended } ?? AVCaptureDevice.default(for: .audio)
    }

    /// False if there is no microphone to use.
    func start() -> Bool {
        stop()
        guard let device = Self.device(), let input = try? AVCaptureDeviceInput(device: device) else { return false }
        let s = AVCaptureSession(), out = AVCaptureAudioDataOutput()
        out.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
                             AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        out.setSampleBufferDelegate(self, queue: queue)
        guard s.canAddInput(input), s.canAddOutput(out) else { return false }
        s.addInput(input)
        s.addOutput(out)
        session = s
        queue.async { s.startRunning() }
        return true
    }

    func stop() {
        guard let s = session else { return }
        session = nil
        queue.async { s.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let block = CMSampleBufferGetDataBuffer(buffer) else { return }
        var sound = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
        let ok = sound.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
        if ok == noErr { onSound(sound) }
    }
}
