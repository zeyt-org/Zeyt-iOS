import Foundation

/// What this phone keeps of the account opened last, and what goes when another one opens (an account's
/// keys, «Файлы» and documents never outlive it into another account's hands). The app remembers the account last
/// opened here in the Keychain beside the session; when an account opens, this says whose leftovers go first.
///
/// A refused session alone erases no keys: a refusal may be wrong, and the device's end-to-end keys are the person's
/// history. They go only when another account opens here — the same account signing in again keeps everything. And if they
/// open protected chats, not before the person has agreed (`admit`).
enum AccountSwitch {
    /// Why the phone leaves an account here. Each one ends the session, «Файлы», notifications and what was shared in;
    /// only a refused session keeps this device's end-to-end keys — a refusal may be wrong, and they go anyway when
    /// another account opens (`sweepKeys`). «Выйти» and a deleted account take them.
    enum SignOut: Equatable {
        case byPerson, accountDeleted, sessionRefused
        var keepsKeys: Bool { self == .sessionRefused }
    }

    struct Decision: Equatable {
        /// The account whose keys, «Файлы» and documents go before the shell opens; nil: nothing goes.
        var forget: String?
        /// What to remember as the account last opened here; nil: leave it as it is.
        var remember: String?
    }

    /// `previous`: the account remembered as opened last (nil when none); `opening`: the one opening now; `preview`: the
    /// demonstration, which is no account — it neither erases nor is remembered.
    static func opening(_ opening: String, previous: String?, preview: Bool) -> Decision {
        guard !preview, !opening.isEmpty else { return Decision(forget: nil, remember: nil) }
        let previous = previous.flatMap { $0.isEmpty ? nil : $0 }
        return Decision(forget: previous == opening ? nil : previous, remember: opening)
    }

    /// What the other accounts would lose here if an account opened: nothing, the keys of a device confirmed for one of
    /// them, or it cannot be told — the Keychain, or one of its items, was not read.
    enum Stake: Equatable { case nothing, keys, unreadable }

    /// `accounts`: the accounts with an item in the Keychain; `load`: the item of one. A folder without its item holds
    /// nothing any more: the item had the key to it.
    static func stake(opening: String, preview: Bool, directory: URL, accounts: () throws -> [String], load: (String) throws -> AccountKeys?) -> Stake {
        guard !preview, !opening.isEmpty else { return .nothing }
        var others = Set(folders(in: directory).map { $0.account }), unreadable = false
        do { others.formUnion(try accounts()) } catch { unreadable = true }
        for account in others.sorted() where !account.isEmpty && account != opening {
            do { if try load(account)?.wasConfirmed == true { return .keys } } catch { unreadable = true }
        }
        return unreadable ? .unreadable : .nothing
    }

    enum Entry: Equatable {
        /// The person decides first: nothing was erased and the shell does not open. `sure`: such keys were found here;
        /// otherwise the Keychain could not be read.
        case asks(sure: Bool)
        /// The shell may open; the accounts whose keys went.
        case opens(swept: [String])
    }
    /// The only way an account's shell opens. Until the person has `agreed`, the keys of a device confirmed for another
    /// account stay whole. Nothing is written about the question either: an app killed while asking asks again, and
    /// «Отменить» has nothing to undo. `previous`: the account opened last. When it opens again and the Keychain cannot
    /// be read, it is not asked about others — it opens, and nothing is erased.
    static func admit(opening: String, previous: String?, agreed: Bool, preview: Bool, directory: URL,
                      accounts: () throws -> [String], load: (String) throws -> AccountKeys?, clear: (String) -> Void) -> Entry {
        if !agreed {
            switch stake(opening: opening, preview: preview, directory: directory, accounts: accounts, load: load) {
            case .nothing: break
            case .keys: return .asks(sure: true)
            case .unreadable: return previous == opening ? .opens(swept: []) : .asks(sure: false)
            }
        }
        return .opens(swept: sweepKeys(opening: opening, preview: preview, directory: directory, vault: (try? accounts()) ?? [], clear: clear))
    }

    /// The accounts' key folders in `directory`; one whose name is not an account's hex is not listed.
    private static func folders(in directory: URL) -> [(account: String, url: URL)] {
        let found = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return found.compactMap { url in account(hex: url.lastPathComponent).map { (account: $0, url: url) } }
    }

    /// Only the account opening keeps end-to-end keys on this phone: every other account's folder in `directory` (one per
    /// account, named by the hex of its id, as KeysStore makes them) and every other account in `vault` (the Keychain's
    /// items) go — accounts lost without a sign-out, older leftovers included; `clear` removes one Keychain item. A folder
    /// whose name is not an account's hex is not touched. The demonstration sweeps nothing. Returns the accounts swept.
    @discardableResult
    static func sweepKeys(opening: String, preview: Bool, directory: URL, vault: [String], clear: (String) -> Void) -> [String] {
        guard !preview, !opening.isEmpty else { return [] }
        var swept = Set<String>()
        for folder in folders(in: directory) where folder.account != opening {
            try? FileManager.default.removeItem(at: folder.url)
            swept.insert(folder.account)
        }
        for account in vault where !account.isEmpty && account != opening { swept.insert(account) }
        for account in swept { clear(account) }
        return swept.sorted()
    }

    /// The account a key folder belongs to: its name is the hex of the id's UTF-8 (KeysAPI.hex).
    static func account(hex: String) -> String? {
        guard !hex.isEmpty, hex.count % 2 == 0 else { return nil }
        var bytes = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return String(data: bytes, encoding: .utf8)
    }
}
