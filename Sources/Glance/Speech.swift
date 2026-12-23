import FluidAudio
import Foundation

/// English speech recognition on this Mac. The network is used only if the model has never been downloaded.
actor SpeechEngine {
    enum Status: Equatable { case idle, downloading(Double), loading, ready, failed(String) }

    private var model: Task<AsrManager, Error>?

    func load(status: @escaping @Sendable (Status) -> Void = { _ in }) async throws {
        do {
            _ = try await manager(status)
            status(.ready)
        } catch {
            model = nil // so the next attempt starts over
            status(.failed(error.localizedDescription))
            throw error
        }
    }

    func transcribe(_ samples: [Float]) async throws -> String {
        guard samples.count >= 4800 else { return "" } // the model needs 0.3 seconds
        try await load()
        var state = try TdtDecoderState()
        return try await manager().transcribe(samples, decoderState: &state).text
    }

    private func manager(_ status: @escaping @Sendable (Status) -> Void = { _ in }) async throws -> AsrManager {
        if model == nil {
            model = Task {
                let folder = AsrModels.defaultCacheDirectory(for: .v2)
                let files: AsrModels
                if AsrModels.modelsExist(at: folder, version: .v2) {
                    status(.loading)
                    // loadLocal never downloads or deletes, which matters because other apps can share this folder.
                    files = try AsrModels.loadLocal(from: folder, version: .v2)
                } else {
                    status(.downloading(0))
                    files = try await AsrModels.downloadAndLoad(version: .v2) { status(.downloading($0.fractionCompleted)) }
                }
                let m = AsrManager()
                try await m.loadModels(files)
                return m
            }
        }
        return try await model!.value
    }
}
