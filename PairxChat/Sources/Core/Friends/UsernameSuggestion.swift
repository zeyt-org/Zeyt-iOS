import Foundation

/// A username ready in the field when the person is asked for one (a username is required at
/// sign-up). It comes from the name and the address they gave, in Latin letters, so «Далее» is usually all it takes.
enum UsernameSuggestion {
    /// The longest name the server takes.
    static let limit = 20
    /// How many names are asked about before the field is left with the first one for the person to change.
    static let attempts = 12

    /// Names to try, best first: the whole name, its first word, the address before «@», then each with a number.
    static func candidates(name: String, email: String) -> [String] {
        let words = latin(name).split(separator: " ").map(String.init)
        let local = String(email.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        var bases: [String] = []
        for raw in [words.joined(separator: "_"), words.first ?? "", latin(local)] {
            let base = shape(raw)
            if !base.isEmpty, !bases.contains(base) { bases.append(base) }
        }
        var result = bases
        for number in 1...9 {
            for base in bases {
                let suffix = String(number)
                let name = shape(String(base.prefix(limit - suffix.count)) + suffix)
                if !name.isEmpty, !result.contains(name) { result.append(name) }
            }
        }
        return Array(result.prefix(attempts))
    }

    /// The first name the server called free, or nil when none was (the field then keeps the first to be changed).
    /// A name the check could not reach is not taken: saving checks it again.
    static func firstFree(_ names: [String], isFree: (String) async -> Bool?) async -> String? {
        for name in names {
            if Task.isCancelled { return nil }
            if await isFree(name) == true { return name }
        }
        return nil
    }

    /// Letters as Latin ones, in lower case; everything that cannot be in a username becomes a space.
    static func latin(_ value: String) -> String {
        var out = ""
        for character in value.lowercased() {
            if let mapped = cyrillic[character] { out += mapped; continue }
            let folded = String(character).folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            if folded.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) }) { out += folded }
            else if character == "_" { out += "_" }
            else { out += " " }
        }
        return out.split(whereSeparator: { $0 == " " }).joined(separator: " ")
    }

    /// A username of the server's form, or "" when there is too little to make one: starts with a letter, 4–20
    /// characters, no «__», nothing at the end but a letter or a digit, nothing the server keeps for itself.
    static func shape(_ value: String) -> String {
        var name = value.replacingOccurrences(of: " ", with: "_")
        while name.contains("__") { name = name.replacingOccurrences(of: "__", with: "_") }
        name = String(name.drop(while: { !("a"..."z").contains($0) }))
        name = String(name.prefix(limit))
        while name.hasSuffix("_") { name.removeLast() }
        return FriendsUsername.problem(name) == nil ? name : ""
    }

    /// Russian letters and the ones Chechen, Ingush, Kazakh and Tatar names add, as passports spell them.
    private static let cyrillic: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e", "ж": "zh", "з": "z", "и": "i", "й": "y",
        "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f",
        "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya",
        "ә": "a", "ғ": "g", "қ": "k", "ң": "n", "ө": "o", "ұ": "u", "ү": "u", "һ": "h", "і": "i", "җ": "zh",
        "ӏ": "", "Ӏ": "", "ѣ": "e", "ї": "i", "є": "e", "ґ": "g",
    ]
}

/// When the app asks for a username: always after a sign-up until one is chosen; once, with «Позже», for an older
/// account that has none. Remembered per account on this device.
enum UsernamePrompt {
    enum Mode: Equatable { case required, optional }
    static func mode(username: String?, required: Bool, dismissed: Bool) -> Mode? {
        guard (username ?? "").isEmpty else { return nil }
        if required { return .required }
        return dismissed ? nil : .optional
    }
    private static func requiredKey(_ account: String) -> String { "zeyt.username.required.\(account)" }
    private static func dismissedKey(_ account: String) -> String { "zeyt.username.prompted.\(account)" }
    static func isRequired(_ account: String, defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: requiredKey(account)) }
    static func wasDismissed(_ account: String, defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: dismissedKey(account)) }
    /// A new account: asked until it has a name.
    static func require(_ account: String, defaults: UserDefaults = .standard) { defaults.set(true, forKey: requiredKey(account)) }
    static func dismiss(_ account: String, defaults: UserDefaults = .standard) { defaults.set(true, forKey: dismissedKey(account)) }
    /// A name was chosen: neither is asked again.
    static func chosen(_ account: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: requiredKey(account)); defaults.set(true, forKey: dismissedKey(account))
    }
}
