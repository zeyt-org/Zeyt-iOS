import Foundation
import os
import WhisperKit

/// Whisper on the device (WhisperKit, Core ML): the enhanced transcription. The model is read only from the folder
/// `SpeechModelInstaller` filled and checked; the library is never let onto the network. It stays in memory while voice
/// messages are being transcribed and a minute after, and leaves at once when the system is short of memory.
actor WhisperEngine {
    static let shared = WhisperEngine()
    /// How long the model stays loaded after the last voice message (seconds).
    static let keep: UInt64 = 60

    private var kit: WhisperKit?
    private var folder: URL?
    private var unloading: Task<Void, Never>?
    private static let log = Logger(subsystem: "org.example.zeyt", category: "whisper")

    /// Compiles the model for this phone's Neural Engine once, right after the download: otherwise the first voice
    /// message would wait tens of seconds for it.
    func prewarm(_ folder: URL) async throws {
        let kit = try await WhisperKit(Self.config(folder, prewarm: true, load: false))
        await kit.unloadModels()
    }

    /// Everything heard in the file; `update` receives the text so far while it grows. Any language Whisper knows: the
    /// language of each message is found by the model.
    func transcribe(_ file: URL, folder: URL, update: @escaping @Sendable (String) -> Void) async throws -> String {
        unloading?.cancel(); unloading = nil
        defer { scheduleUnload() }
        let kit = try await load(folder)
        let options = DecodingOptions(task: .transcribe, language: nil, temperatureFallbackCount: 3, usePrefillPrompt: true,
                                      detectLanguage: true, skipSpecialTokens: true, withoutTimestamps: true, chunkingStrategy: .vad)
        let windows = Windows()
        let results = try await kit.transcribe(audioPath: file.path, decodeOptions: options) { progress in
            update(windows.text(progress.windowId, progress.text))
            return Task.isCancelled ? false : nil
        }
        try Task.checkCancellation()
        return results.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    func unload() async {
        unloading?.cancel(); unloading = nil
        guard let kit else { return }
        self.kit = nil; folder = nil
        await kit.unloadModels()
    }

    private func load(_ folder: URL) async throws -> WhisperKit {
        if let kit, self.folder == folder { return kit }
        await unload()
        let started = Date()
        let kit = try await WhisperKit(Self.config(folder, prewarm: false, load: true))
        Self.log.info("loaded in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
        self.kit = kit; self.folder = folder
        return kit
    }

    private func scheduleUnload() {
        unloading?.cancel()
        unloading = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.keep * 1_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.unload()
        }
    }

    private static func config(_ folder: URL, prewarm: Bool, load: Bool) -> WhisperKitConfig {
        WhisperKitConfig(modelFolder: folder.path,
                         tokenizerFolder: folder.appendingPathComponent(SpeechModelManifest.tokenizerFolder, isDirectory: true),
                         verbose: false, logLevel: .error, prewarm: prewarm, load: load, download: false)
    }
}

/// The text of a long message heard in 30-second windows: each window's latest text, in order.
private final class Windows: @unchecked Sendable {
    private var texts: [Int: String] = [:]
    private let lock = NSLock()
    func text(_ window: Int, _ text: String) -> String {
        lock.withLock {
            texts[window] = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return texts.keys.sorted().compactMap { texts[$0] }.filter { !$0.isEmpty }.joined(separator: " ")
        }
    }
}

/// The transcription the person chose: Whisper once its model is on the phone, the phone's own recognition
/// (OnDeviceSpeech) otherwise — and also when Whisper fails, so a voice message is still transcribed.
struct ChosenSpeech: SpeechRecognizing {
    let builtIn = OnDeviceSpeech()

    func transcribe(file: URL, update: @escaping @Sendable (String) -> Void) async throws -> String {
        if let folder = await SpeechModelCenter.shared.readyFolder {
            do {
                return try await WhisperEngine.shared.transcribe(file, folder: folder, update: update)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                Logger(subsystem: "org.example.zeyt", category: "whisper").error("transcription failed, built-in used: \(String(describing: error), privacy: .public)")
                update("")
            }
        }
        return try await builtIn.transcribe(file: file, update: update)
    }
}
