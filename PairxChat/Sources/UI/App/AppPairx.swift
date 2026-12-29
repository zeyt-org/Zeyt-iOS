import SwiftUI
import UIKit

/// «Pairx»: everything from a university — the scanner, the schedule, БРС, the pass, the maps and Pairx's own friends — is the
/// official web mini app Pairx (daftrent/pairx-app), no longer Swift screens of Zeyt. The messenger keeps
/// the doors to it: a row at the top of the chats with a scanner button, the chats' search, «Профиль → Приложения», the
/// `pairx://` links, the story stickers with a campus room. Each opens the mini app where it should
/// (its start parameter, pairx-app web/src/lib/start.ts).
///
/// The row needs no server: it is there when added by hand on this device. Accounts that had the university connected in the
/// profile before it was removed keep the row they had, unless they removed it.
@MainActor final class PairxEntry {
    static let shared = PairxEntry()
    static var name: String { Brand.study }
    static var summary: String { Strings.Study.summary }

    /// Opens the mini app with a start parameter (`scan`, `schedule`, `room-…`), or on its home with nil. Set while an
    /// account is signed in.
    private(set) var open: ((String?) -> Void)?
    /// The chat list draws its rows again: the row came or went.
    var onChange: (() -> Void)?
    private var account: String?
    /// The demonstration (App Review, the DEV button): Pairx is not a row in the chats there, only in «Профиль →
    /// Приложения» and the search, so the messenger is what a reviewer sees first.
    private(set) var demo = false

    var available: Bool { open != nil }
    /// Whether the row stands in the chats.
    var inChats: Bool {
        guard available, !demo, let account else { return false }
        switch UserDefaults.standard.string(forKey: Self.choiceKey(account)) {
        case "on": return true
        case "off": return false
        default: return UserDefaults.standard.bool(forKey: Self.studyKey(account))
        }
    }

    func install(account: String, demo: Bool = false, open: @escaping (String?) -> Void) {
        let changed = self.account != account || !available || self.demo != demo
        self.account = account
        self.demo = demo
        self.open = open
        if changed { onChange?() }
    }
    func uninstall() {
        open = nil; account = nil; demo = false
        onChange?()
    }
    func setInChats(_ on: Bool) {
        guard let account, on != inChats else { return }
        UserDefaults.standard.set(on ? "on" : "off", forKey: Self.choiceKey(account))
        onChange?()
    }

    private static func choiceKey(_ account: String) -> String { "pairx.miniapp.chats.\(account)" }
    /// Whether the university was connected, as the last build with the connection saw it; read only, for the row's default.
    private static func studyKey(_ account: String) -> String { "pairx.miniapp.study.\(account)" }
}

/// The words that find Pairx in the chats' search: its name and what it does.
enum PairxSearch {
    private static let words = ["pairx", "пейрикс", "пэйрикс", "расписание", "пары", "брс", "баллы",
                                "оценки", "отметка", "отметки", "отметиться", "посещаемость", "учёба", "учеба", "сканер", "пропуск",
                                "schedule", "timetable", "grades", "attendance", "study", "university", "scanner", "scan"]
    /// A word of the query begins one of them (three letters at least), or holds one whole.
    static func matches(_ query: String) -> Bool {
        let typed = query.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 }
        return typed.contains { word in words.contains { $0.hasPrefix(word) || ($0.count >= 4 && word.hasPrefix($0)) } }
    }
}

/// Pairx in «Профиль → Приложения», beside the games.
struct PairxAppsRow: View {
    var body: some View {
        if PairxEntry.shared.available {
            ProfileGroup(footer: Strings.Study.appsNote) {
                ProfileRow(icon: "graduationcap", tint: Color(uiColor: .pairxAccent), title: PairxEntry.name, plain: true) {
                    PairxEntry.shared.open?(nil)
                }
            }
        }
    }
}

/// The official mini app Pairx: its id and how it opens.
@MainActor enum PairxMiniApp {
    static let id = "pKkXAV7URBQBKEvlqJACbS"
    /// Its app link with the start parameter; AppsRuntime opens it over whatever is on screen, or once it can.
    static func link(start: String?) -> URL {
        var components = URLComponents(string: "https://zeyt.me/app/\(id)")!
        if let start, !start.isEmpty { components.queryItems = [URLQueryItem(name: "start", value: start)] }
        return components.url!
    }
    static func open(start: String?) { AppsRuntime.shared.openLink(link(start: start)) }
    /// A room of the campus as the mini app's map takes it (`room-` and the label's base64url, up to 64 characters).
    static func roomStart(label: String) -> String {
        let base64 = Data(label.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return String(("room-" + base64).prefix(64))
    }
}
