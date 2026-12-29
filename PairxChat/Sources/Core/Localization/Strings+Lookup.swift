import Foundation

/// Names written once: texts carry `{app}` and `{study}`, never the names themselves, so that a
/// rename — the messenger is to become Zeyt, «Pairx» stays the study app's — is one line here.
public enum Brand {
    /// The messenger.
    public static let app = "Zeyt"
    /// The built-in app for students (UI/App/AppPairx.swift).
    public static let study = "Pairx"
    /// Links people share — invites, friends' codes, communities, sticker sets, apps.
    public static let links = "zeyt.me"
    /// The site: documents, support, the apps catalog.
    public static let site = "zeyt.org"
    /// Hosts whose links the app opens as its own: zeyt.me, and zeyt.org which earlier links carry (pairx.org ones no longer).
    public static let linkHosts: Set<String> = ["zeyt.me", "www.zeyt.me", "zeyt.org", "www.zeyt.org"]
    public static func isLinkHost(_ host: String?) -> Bool { host.map { linkHosts.contains($0.lowercased()) } ?? false }
    /// The production server: api.zeyt.org. Earlier builds call api.pairx.org, which the server still answers;
    /// these builds know only api.zeyt.org.
    public static let api = Brand.launch("--api=") ?? "https://api.zeyt.org"
    /// The storage service's origin: the same server, or the stand's own in a check.
    public static let drive = Brand.launch("--drive=") ?? api
    /// Whether «Файлы» are offered on the Mac at all. Off until the storage server is on production and the
    /// owner turns them on, so that merging into main shows people nothing: only a copy for checks started with `--drive=`
    /// (the stand, macos/scripts/files-stand.py) or a build whose Info.plist says `ZeytFiles` = YES.
    public static let files = launch("--drive=") != nil || (Bundle.main.object(forInfoDictionaryKey: "ZeytFiles") as? Bool) == true
    /// A copy of the app for checks («Zeyt Dev»): Info.plist `ZeytInstance`, "" for the app itself. Its
    /// data, caches and keychain items are its own, so it never touches the app's.
    public static let instance = (Bundle.main.object(forInfoDictionaryKey: "ZeytInstance") as? String) ?? ""
    /// Application Support, or the copy's own folder in it.
    public static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return instance.isEmpty ? base : base.appendingPathComponent("Zeyt \(instance)", isDirectory: true)
    }
    /// Caches, or the copy's own folder in it.
    public static var caches: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return instance.isEmpty ? base : base.appendingPathComponent("Zeyt \(instance)", isDirectory: true)
    }
    /// A keychain service's name, the copy's own.
    public static func keychain(_ service: String) -> String { instance.isEmpty ? service : service + "." + instance.lowercased() }
    /// `--name=value` the copy for checks was started with; never in a release build, and never in the app itself.
    public static func launch(_ prefix: String) -> String? {
        #if DEBUG
        guard !instance.isEmpty else { return nil }
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        #else
        return nil
        #endif
    }
    public static let apiHosts: Set<String> = ["api.zeyt.org"]
    /// Whether two hosts are the same server: equal, or both production names of it.
    public static func sameServer(_ a: String?, _ b: String?) -> Bool {
        guard let a = a?.lowercased(), let b = b?.lowercased() else { return false }
        return a == b || (apiHosts.contains(a) && apiHosts.contains(b))
    }
}

/// How the generated `Strings` (Strings.swift) read the catalog: in the language the app speaks (AppLanguage), from the
/// app's bundle, where it is compiled into its languages (en, ru); the Swift package's tests have none and read the
/// English text written beside each key.
extension Strings {
    static func text(_ key: String, _ english: String) -> String {
        named(AppLanguage.bundle.localizedString(forKey: key, value: english, table: "Localizable"))
    }
    /// A text with arguments; a plural's form is chosen by the catalog's CLDR rules for the number given.
    static func format(_ key: String, _ english: String, _ arguments: CVarArg...) -> String {
        let format = AppLanguage.bundle.localizedString(forKey: key, value: english, table: "Localizable")
        return named(String(format: format, locale: AppLanguage.locale, arguments: arguments))
    }
    private static func named(_ text: String) -> String {
        guard text.contains("{") else { return text }
        return text.replacingOccurrences(of: "{app}", with: Brand.app).replacingOccurrences(of: "{study}", with: Brand.study)
    }
}
