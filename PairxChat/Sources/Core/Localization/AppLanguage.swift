import Foundation

/// The language the app speaks: the phone's, or one chosen inside the app. Every text of ours (`Strings`) and every date and number follows a choice at once;
/// what iOS draws itself — permission prompts, the keyboard, its own menus — keeps the phone's language.
public enum AppLanguage {
    /// Sent after a choice: the app draws itself anew in the language (AppRoot).
    public static let didChange = Notification.Name("pairx.language.changed")
    private static let key = "pairx.language"
    /// The extensions («Поделиться», notifications) read the choice here and speak the app's language too.
    private static var shared: UserDefaults? { UserDefaults(suiteName: "group.org.example.zeyt") }

    /// The languages the app is translated into, English first, then by code.
    public static var available: [String] {
        // Once each: iOS lists a language for every place it is declared (the catalogs, CFBundleLocalizations).
        let codes = Set(Bundle.main.localizations.filter { $0 != "Base" })
        return (codes.isEmpty ? ["en"] : Array(codes)).sorted { a, b in a == "en" ? b != "en" : b == "en" ? false : a < b }
    }
    /// The one chosen in the app; nil follows the phone.
    public static var chosen: String? {
        guard let code = UserDefaults.standard.string(forKey: key) ?? shared?.string(forKey: key), available.contains(code) else { return nil }
        return code
    }
    /// The phone's language among ours (or the one set for the app in the iPhone's Settings).
    public static var system: String {
        #if os(macOS)
        // The Mac's own list, not the app's: a choice also sets the app's AppleLanguages for the menus macOS draws, which would otherwise pass for the Mac's language.
        if ownLanguagesAtStart, let global = CFPreferencesCopyValue("AppleLanguages" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String],
           let code = Bundle.preferredLocalizations(from: available, forPreferences: global).first, available.contains(code) { return code }
        #endif
        return Bundle.main.preferredLocalizations.first.flatMap { available.contains($0) ? $0 : nil } ?? "en"
    }
    #if os(macOS)
    /// The app started with AppleLanguages of its own (a choice of an earlier start): the bundle speaks that, not the
    /// Mac's language. Read at the first use, at the start, before a choice can change it.
    public static let ownLanguagesAtStart: Bool =
        Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0)?["AppleLanguages"] } != nil
    #endif
    /// The language the texts are read in when it is not the bundle's own: a choice, or on the Mac the Mac's language
    /// once a choice made at an earlier start is taken back (the app's AppleLanguages still hold it until it restarts).
    private static var override: String? {
        if let chosen { return chosen }
        #if os(macOS)
        if ownLanguagesAtStart, Bundle.main.preferredLocalizations.first != system { return system }
        #endif
        return nil
    }
    /// The language spoken now.
    public static var code: String { chosen ?? system }

    /// Where the texts of the language are; the Swift package's tests have none and read the English beside each key.
    nonisolated(unsafe) public static private(set) var bundle: Bundle = load()
    /// Dates, numbers and plurals in the language, with the phone's region kept (its first day of the week and the like).
    nonisolated(unsafe) public static private(set) var locale: Locale = makeLocale()

    /// Tells the server the language: answers, labels, notifications and letters come in it.
    /// Every request whose answer people read carries it; the chat's socket keeps it for its life, so a choice reconnects.
    public static func tell(_ request: inout URLRequest) {
        request.setValue(code, forHTTPHeaderField: "Accept-Language")
    }

    /// Speaks `code` from now on; nil goes back to the phone's language.
    public static func choose(_ code: String?) {
        let before = self.code
        for defaults in [UserDefaults.standard, shared].compactMap({ $0 }) {
            if let code, available.contains(code) { defaults.set(code, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        bundle = load()
        locale = makeLocale()
        guard self.code != before else { return }
        reopenLanguagePage = true
        NotificationCenter.default.post(name: didChange, object: nil)
    }
    /// The package's tests have no catalog of their own: they speak a language from a bundle they make.
    static func speak(_ bundle: Bundle, locale: Locale) {
        self.bundle = bundle
        self.locale = locale
    }
    /// Set by a choice: the app, drawn anew, opens its language page again instead of the chats (AppShell).
    nonisolated(unsafe) public static var reopenLanguagePage = false

    /// A language's name in another: «English», «Английский»; capitalised as that language does.
    public static func name(_ code: String, in language: String) -> String {
        let locale = Locale(identifier: language)
        return locale.localizedString(forLanguageCode: code)?.capitalized(with: locale) ?? code
    }

    private static func load() -> Bundle {
        // A choice made before the extensions read it: they learn it at the app's next start.
        if let mine = UserDefaults.standard.string(forKey: key), shared?.string(forKey: key) != mine { shared?.set(mine, forKey: key) }
        guard let language = override, let path = Bundle.main.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else { return .main }
        return bundle
    }
    private static func makeLocale() -> Locale {
        guard let language = override else { return .autoupdatingCurrent }
        if #available(iOS 16, macOS 13, *), let region = Locale.current.region?.identifier { return Locale(identifier: "\(language)_\(region)") }
        return Locale(identifier: language)
    }
}
