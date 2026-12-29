import Foundation
import Network
import UIKit
import WhisperKit

/// The enhanced transcription's model on this iPhone: offered at the first voice message
/// transcribed, fetched from our bucket on request, managed in «Хранилище». One model for the device, whoever is signed
/// in; until it is ready, and wherever Whisper is not supported, the phone's own recognition works as before.
@MainActor final class SpeechModelCenter: ObservableObject {
    static let shared = SpeechModelCenter()

    enum State: Equatable {
        case absent
        case downloading(done: Int64)
        /// Compiled for this phone after the download (WhisperEngine.prewarm).
        case preparing
        case ready
        case failed(SpeechModelFailure)
    }

    @Published private(set) var state: State = .absent
    private let installer = SpeechModelInstaller(root: SpeechModelInstaller.defaultRoot, fetcher: SpeechModelDownloader())
    private let preference = SpeechModelPreference()
    private var work: Task<Void, Never>?
    private var background: UIBackgroundTaskIdentifier = .invalid
    private let path = NWPathMonitor()
    private var expensive = false

    /// Argmax's own list of phones the model runs well on (A15 and newer; every unknown, newer one too).
    let supported: Bool = WhisperKit.recommendedModels().supported.contains(SpeechModelManifest.whisper.name)
    var size: Int64 { installer.manifest.size }

    var choice: SpeechModelChoice {
        get { preference.choice }
        set { preference.choice = newValue; objectWillChange.send() }
    }

    /// The first transcription asks which one to use: only where the model runs and before any answer.
    var shouldOffer: Bool { supported && choice == .undecided && state == .absent && !installer.started }

    /// The model's folder when Whisper may transcribe now.
    var readyFolder: URL? { state == .ready && choice != .builtIn ? installer.installed : nil }

    /// Mobile data or a hotspot: the download asks first.
    var onCellular: Bool { expensive }

    var fetched: Int64 { if case .downloading(let done) = state { return done }; return installer.fetchedBytes() }

    private init() {
        if installer.installed != nil { state = .ready }
        path.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive
            Task { @MainActor in self?.expensive = expensive }
        }
        path.start(queue: DispatchQueue(label: "org.pairx.speech-model.path"))
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            Task { await WhisperEngine.shared.unload() }
        }
    }

    /// At launch: a download the person started and did not finish goes on by itself.
    func resume() {
        if supported, choice == .enhanced, installer.installed == nil, installer.started, state == .absent { download() }
    }

    func download() {
        guard supported, work == nil, state != .ready else { return }
        choice = .enhanced
        state = .downloading(done: installer.fetchedBytes())
        background = UIApplication.shared.beginBackgroundTask(withName: "speech-model") { [weak self] in
            // The system wants the time back: stop cleanly, what is fetched stays for the next launch.
            Task { @MainActor in self?.work?.cancel() }
        }
        let installer = self.installer
        work = Task { [weak self] in
            do {
                let pace = Pace()
                let folder = try await installer.install { done in
                    // A 420 MB file arrives in thousands of pieces: the screen hears of it a few times a second.
                    guard pace.due(done >= installer.manifest.size) else { return }
                    Task { @MainActor in self?.progress(done) }
                }
                await self?.set(.preparing)
                try await WhisperEngine.shared.prewarm(folder)
                await self?.finish(.ready)
            } catch is CancellationError {
                await self?.finish(.absent)
            } catch let failure as SpeechModelFailure {
                await self?.finish(.failed(failure))
            } catch {
                // The model would not load on this phone: it is of no use here, its room is given back.
                installer.remove()
                await self?.finish(.failed(.corrupt))
            }
        }
    }

    func cancel() {
        work?.cancel()
    }

    /// Removes the model; voice messages are transcribed by the phone's own recognition again.
    func remove() {
        work?.cancel(); work = nil
        Task {
            await WhisperEngine.shared.unload()
            installer.remove()
            state = .absent
        }
        choice = .builtIn
    }

    private func progress(_ done: Int64) {
        guard case .downloading = state else { return }
        state = .downloading(done: done)
    }

    private func set(_ state: State) { self.state = state }

    private func finish(_ state: State) {
        self.state = state
        work = nil
        if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
    }
}

/// At most one progress report every 0.2 s, and always the last one.
private final class Pace: @unchecked Sendable {
    private var last = Date.distantPast
    private let lock = NSLock()
    func due(_ final: Bool) -> Bool {
        lock.withLock {
            let now = Date()
            guard final || now.timeIntervalSince(last) >= 0.2 else { return false }
            last = now
            return true
        }
    }
}

extension SpeechModelFailure {
    var message: String {
        switch self {
        case .noSpace: return Strings.SpeechModel.errorSpace
        case .network: return Strings.SpeechModel.errorNetwork
        case .corrupt: return Strings.SpeechModel.errorBroken
        }
    }
}
