import AVFoundation

/// Records into memory only. The microphone is on only between start and stop.
final class Recorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "glance.audio", qos: .userInteractive)
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var samples: [Float] = []
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    func start() async throws {
        try await on { [self] in
            guard engine == nil else { return }
            lock.withLock { samples = [] }
            let e = AVAudioEngine(), input = e.inputNode.outputFormat(forBus: 0)
            guard input.sampleRate > 0, input.channelCount > 0, let converter = AVAudioConverter(from: input, to: Self.format) else {
                throw NSError(domain: "Glance", code: 2, userInfo: [NSLocalizedDescriptionKey: "No microphone was found."])
            }
            converter.primeMethod = .none
            e.inputNode.installTap(onBus: 0, bufferSize: 1024, format: input) { [weak self] buffer, _ in
                let new = Self.convert(buffer, converter)
                self?.lock.withLock { self?.samples += new }
            }
            e.prepare()
            do { try e.start() } catch { e.inputNode.removeTap(onBus: 0); throw error }
            engine = e
        }
    }

    func stop() async -> [Float] {
        try? await Task.sleep(for: .milliseconds(200))      // so the last word isn't clipped
        return (try? await on { [self] in
            engine?.inputNode.removeTap(onBus: 0)
            engine?.stop()
            engine = nil
            return lock.withLock { defer { samples = [] }; return samples }
        }) ?? []
    }

    static func convert(_ buffer: AVAudioPCMBuffer, _ converter: AVAudioConverter) -> [Float] {
        let room = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return [] }
        var given = false
        converter.convert(to: out, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        return out.floatChannelData.map { Array(UnsafeBufferPointer(start: $0[0], count: Int(out.frameLength))) } ?? []
    }

    private func on<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Result(catching: work)) } }
    }
}

enum Name {
    /// "Hey Athena, open Notes" becomes "open Notes".
    static func strip(_ text: String, name: String) -> String {
        let n = NSRegularExpression.escapedPattern(for: name.trimmingCharacters(in: .whitespaces))
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let r = trimmed.range(of: "^(?:(?:hey|hi|okay|ok|hello)[,.!]?\\s+)?\(n)\\b[\\s,.!?:]*", options: [.regularExpression, .caseInsensitive]) else { return trimmed }
        return String(trimmed[r.upperBound...])
    }
}
