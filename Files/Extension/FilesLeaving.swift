import Foundation

/// What an erase or a letting go of «Файлы» began with (FileProviderExtension.erase, letGo): the device it is of and the
/// session to end. Each step that takes something away first checks the keychain still holds that device's «Файлы»
/// (`still`), so a turn-on made while it waited — the app shows «Включить снова» as soon as the removal's mark is there —
/// is never ended, cleared, wiped or removed. Apart from the extension so that Files/scripts/leaving-check.sh runs it.
struct FilesLeaving {
    /// What it reads and writes outside: the keychain and the group container (FilesShared). A check gives its own.
    struct Outside {
        var config: () -> (device: String, account: String, base: String)? = {
            FilesShared.config().map { ($0.deviceID, $0.account, $0.accounts) }
        }
        var secret: () -> String? = { FilesShared.refreshSecret() }
        var removed: () -> Bool = { FilesShared.wasRemoved() }
        var setRemoved: (String?) -> Void = { FilesShared.setRemoved($0) }
        var end: @Sendable (String?, String?) async -> Void = { await FilesShared.endSession(secret: $0, base: $1) }
    }

    let device: String?
    let secret: String?
    let base: String?
    /// An erase (the removal's mark stands while it is the same one) or a letting go.
    let removal: Bool
    private let outside: Outside

    /// Read with the session retired (FilesCredentials.State.retire): no refresh rotates the secret after it is read
    /// here. An erase then writes the removal's mark, before anything goes: the process can be killed at any line after,
    /// and the next start finishes from it (FileProviderExtension.connect). Nil when «Файлы» are turned on again
    /// meanwhile: a turn-on takes the mark away before it writes its keys, so a mark read after the secret says the
    /// secret is the removed device's. `device`: the one the extension's instance joined or opened with, when it did —
    /// an instance still running after its device was turned off (its folder removed, the process not ended yet) may hear
    /// `device_removed` after «Файлы» were turned on here again, and the keychain then holds another device's: not its
    /// to mark, end or erase.
    static func begin(removal: Bool, of device: String? = nil, outside: Outside = Outside(),
                      state: FilesCredentials.State = .process) -> FilesLeaving? {
        var leaving: FilesLeaving?
        state.retire {
            let config = outside.config(), secret = outside.secret()
            if let device, let now = config?.device, now != device { return nil }
            // No keys and no mark: «Файлы» were already ended here by the app (turned off, signed out), and a turn-on may
            // be on its way — its folder set aside before its keys are written. A mark now would fall on that turn-on.
            if removal, config == nil, !outside.removed() { return nil }
            let marked = removal && !outside.removed()
            if marked { outside.setRemoved(config?.account ?? "") }
            guard !removal || outside.removed(), outside.config()?.device == config?.device else {
                // Not the removed device's to mark.
                if marked { outside.setRemoved(nil) }
                return nil
            }
            leaving = FilesLeaving(device: config?.device, secret: secret, base: config?.base, removal: removal, outside: outside)
            return secret
        }
        return leaving
    }

    /// Still the «Файлы» this began with. An erase also goes on when the config is gone (the app cleared it on seeing the
    /// mark, or an erase cut off midway did) while the mark stands: a turn-on writes its config only after it takes the
    /// mark away.
    func still() -> Bool {
        if removal && !outside.removed() { return false }
        guard let now = outside.config()?.device else { return removal }
        return now == device
    }

    /// Ends this session at the server (FilesShared.endSession), whatever the keychain holds now; waits `timeout` at most:
    /// unsent, it stays written down.
    func endSession(timeout: TimeInterval = 25) {
        let ending = DispatchSemaphore(value: 0)
        Task { [secret, base, end = outside.end] in await end(secret, base); ending.signal() }
        _ = ending.wait(timeout: .now() + timeout)
    }
}
