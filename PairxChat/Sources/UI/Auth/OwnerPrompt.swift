import UIKit

/// Asks the person for the proof that the service wants (Core's OwnerProof): Face ID or Touch ID for the owner key, or the
/// password in a system alert.
struct OwnerPrompt: OwnerProver {
    @MainActor func sign(_ message: Data, account: String) async -> OwnerSignature {
        guard await Self.inFront() else { return .cancelled }
        return await EnclaveOwnerKey().sign(message, account, reason: Strings.Owner.reason)
    }
    @MainActor func password(refusal: String?) async -> String? {
        guard await Self.inFront() else { return nil }
        return await OwnerPasswordAlert().ask(refusal: refusal)
    }
    /// Only over the app itself. The Face ID asked a moment ago (OwnerCheck) may still be leaving.
    @MainActor private static func inFront() async -> Bool {
        for _ in 0..<20 {
            let state = UIApplication.shared.applicationState
            if state == .active, !AppLock.shared.locked { return true }
            if state == .background { return false }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return false
    }
}

@MainActor private final class OwnerPasswordAlert {
    private var answer: CheckedContinuation<String?, Never>?

    func ask(refusal: String?) async -> String? {
        let alert = UIAlertController(title: Strings.Owner.passwordTitle,
                                      message: [refusal, Strings.Owner.passwordNote].compactMap { $0 }.joined(separator: "\n\n"), preferredStyle: .alert)
        let confirm = UIAlertAction(title: Strings.Owner.confirm, style: .default) { [weak alert] _ in self.finish(alert?.textFields?.first?.text) }
        confirm.isEnabled = false
        alert.addTextField { field in
            field.placeholder = Strings.Owner.passwordField
            field.isSecureTextEntry = true
            field.textContentType = .password
            field.addAction(UIAction { [weak field, weak confirm] _ in confirm?.isEnabled = field?.text?.isEmpty == false }, for: .editingChanged)
        }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { _ in self.finish(nil) })
        alert.addAction(confirm)
        alert.preferredAction = confirm
        return await withCheckedContinuation { answer in
            self.answer = answer
            ScreenFront.present(alert)
            // Never shown, or gone with the screen under it: nobody will answer.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                while alert.presentingViewController != nil { try? await Task.sleep(nanoseconds: 500_000_000) }
                try? await Task.sleep(nanoseconds: 500_000_000)
                self.finish(nil)
            }
        }
    }
    private func finish(_ password: String?) {
        answer?.resume(returning: password)
        answer = nil
    }
}
