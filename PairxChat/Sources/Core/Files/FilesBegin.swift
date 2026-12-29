import Foundation

/// Turning «Файлы» on without the recovery code: a later device of the person
/// waits to be let in by one already in — the code is the second way, on the same screen; the device that makes the
/// person's storage owes the code, to seal their key for it. As Android's FilesSetup.begin.
enum FilesBegin {
    /// The debt, in the app's own defaults: set when turning on begins, gone once the iPhone is seen waiting (a later
    /// device) or the key is sealed. An iPhone closed on the code's step is asked again; a later device let in before it
    /// was seen waiting is asked once in vain — sealing is once, the storage keeps the first copy (Drive.sealForCode).
    static let owedKey = "zeyt.files.code-owed.v1"

    static func owed(_ defaults: UserDefaults) -> Bool { defaults.bool(forKey: owedKey) }
    static func paid(_ defaults: UserDefaults) { defaults.removeObject(forKey: owedKey) }

    /// Right after «Файлы» are on here: the extension's phase is asked until it says where this iPhone is. Waiting — a
    /// later device; in — the first (it owes the code); not allowed in the Files app yet — `.hidden`, the overview says
    /// what to do, and the debt stays until the iPhone is seen waiting or seals. Nothing within `tries`, or within
    /// `limit` seconds, is a failure: one phase can take half a minute when the extension does not answer, and the step
    /// «Включаем «Файлы»» has no way out but its end — sixty such asks held the person there for half an hour.
    static func run(defaults: UserDefaults, tries: Int = 60, limit: TimeInterval = 180, now: () -> Date = Date.init,
                    phase: () async -> FilesPhase,
                    pause: () async -> Void = { try? await Task.sleep(nanoseconds: 1_000_000_000) }) async -> FilesEnableResult {
        defaults.set(true, forKey: owedKey)
        let start = now()
        for attempt in 0..<tries {
            if attempt > 0, now().timeIntervalSince(start) >= limit { break }
            switch await phase() {
            case .waiting: paid(defaults); return .waiting
            case .ready: return .first
            case .hidden: return .hidden
            case .off: return .failed
            case .joining: if attempt + 1 < tries { await pause() }
            }
        }
        return .failed
    }

    /// What a phase read later says of the debt: an iPhone seen waiting is a later device.
    static func saw(_ phase: FilesPhase, defaults: UserDefaults) {
        if case .waiting = phase, owed(defaults) { paid(defaults) }
    }
}
