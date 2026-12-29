import Foundation

/// People's account keys for «Файлы»: a shared folder's key is sealed to the same
/// account key the protected chats pin, so a person has one key on this device whatever they share with me. The first use
/// pins it, as a chat does; a different key in the directory later is never taken silently — the screens say so and the
/// person compares the safety code on the person's page, as in a chat.
extension SealedChats {
    public enum FilesPeerKey: Sendable, Equatable {
        /// The key this device pinned for the person (pinned now if it was the first time).
        case pinned(Data)
        /// The directory has another key than the pinned one, or the pinned one was taken without comparing the code after
        /// the person was verified: nothing new is sealed for the person until it is compared.
        case changed(pinned: Data, now: Data)
        /// The person has no account key yet, or the directory did not answer and nothing is pinned.
        case unknown
    }

    /// The account key of each of these people for «Файлы». A person already pinned is answered from the pin; the directory
    /// is asked only to find a change, and a failed answer keeps the pin.
    public func filesKeys(of accounts: [String]) async -> [String: FilesPeerKey] {
        var out: [String: FilesPeerKey] = [:]
        var changed = false
        for account in Set(accounts) where account != me.account {
            let now = try? await directory.accountKey(account)
            if let known = state.pins[account] {
                if let now, now.key != known, state.past?[account]?.contains(now.key) != true {
                    out[account] = .changed(pinned: known, now: now.key)
                } else if state.unchecked?.contains(account) == true {
                    // Taken for the chat alone («Продолжить без сверки»): here the code is still to be compared.
                    out[account] = .changed(pinned: state.past?[account]?.last ?? known, now: known)
                } else {
                    out[account] = .pinned(known)
                }
            } else if let now {
                state.pins[account] = now.key
                changed = true
                out[account] = .pinned(now.key)
            } else {
                out[account] = .unknown
            }
        }
        if changed { storage.save(state) }
        return out
    }
}
