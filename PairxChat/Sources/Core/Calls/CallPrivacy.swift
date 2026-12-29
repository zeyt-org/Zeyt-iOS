import Foundation

/// Who may call me: the calls service refuses everyone else's calls with «не
/// принимает звонки». Port of CallPrivacy.kt.
public enum CallPrivacy {
    public static let values = ["everyone", "contacts", "nobody"]
    public static let accepted = ["everyone", "contacts", "friends", "nobody"]
    public static func canonical(_ value: String) -> String { value == "friends" ? "contacts" : value }
}

private struct CallPrivacyValue: Decodable { let who_can_call: String? }

extension ChatStore {
    /// Reads «Кто может мне звонить» once the chat is connected to a server with calls.
    public func loadCallPrivacy() async {
        guard connected, client.supports("calls") || demo != nil else { return }
        let run = runID
        // In turn with the choices made here: what was read before one of them does not take it back.
        _ = await inTurn(["privacy:call"]) { [weak self] in
            guard let self, run == self.runID, !self.ended,
                  let raw = try? await self.client.request("call_privacy", [:], as: CallPrivacyValue.self).who_can_call,
                  CallPrivacy.accepted.contains(raw), run == self.runID, !self.ended else { return }
            self.privacyRead("call", CallPrivacy.canonical(raw)) { $0.callPrivacy = $1 }
            self.notify()
        }.result
    }

    /// Sets who may call me: shown at once and put back if the server refuses, as the group privacy.
    public func setCallPrivacy(_ value: String) {
        let normalized = CallPrivacy.canonical(value)
        guard connected, let before = callPrivacy, CallPrivacy.canonical(before) != normalized, CallPrivacy.values.contains(normalized) else { return }
        let wire = (normalized == "contacts" && !client.supports("contacts") && demo == nil) ? "friends" : normalized
        let step = changePrivacy("call", now: callPrivacy, to: normalized, op: "call_privacy", ["who_can_call": wire]) { $0.callPrivacy = $1 }
        Task { [weak self] in
            // Not known whether it was taken: what the server has is read.
            if case .failure(let error) = await step.result, Self.uncertain(error) { await self?.loadCallPrivacy() }
        }
    }
}
