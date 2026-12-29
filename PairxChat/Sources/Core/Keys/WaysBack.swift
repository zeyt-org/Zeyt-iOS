import Foundation

/// What would bring the person back to the protected chats if this device were lost today: the account's passkey, its recovery code, or
/// another confirmed device that was in use lately and can approve a sign-in. With none of them a new sign-in waits seven
/// days and gets a new account key, which does not open what the chats hold now.
struct WaysBack: Equatable, Sendable {
    /// The account has a passkey, and the service signs in with it.
    var passkey: Bool
    var code: Bool
    /// The account's other confirmed phones and computers the service has seen within a week (`recent`): the ones it asks
    /// to approve a sign-in. A forgotten computer is not among them.
    var devices: Int
    var any: Bool { passkey || code || devices > 0 }
}

/// Whether a reminder of the keys may come by itself over a computer's window now («Сохраните доступ к переписке», «Код
/// восстановления ещё у вас?»; the iPhone asks its list of chats instead): only while the person is at Zeyt and in the
/// middle of nothing. Not over words being written, a call, the screen being shown, a viewer of photos, videos, files or
/// stories, nor a sheet, an alert or a menu.
struct ReminderMoment: Equatable, Sendable {
    /// Zeyt is in front and its window is the key one.
    var atZeyt = true
    /// A sheet, an alert or a menu is over the window.
    var covered = false
    /// The field being written in has words in it.
    var typing = false
    var inCall = false
    var sharingScreen = false
    /// A photo, a video, a file or a story is open over the chats.
    var viewing = false
    var free: Bool { atZeyt && !covered && !typing && !inCall && !sharingScreen && !viewing }
}

/// When «Сохраните доступ к переписке» comes by itself: at once for the first time, a week after it was first closed, a
/// month after the second time, and not again after that — the row in «Аккаунт» stays. Kept per account key on this device.
struct AccessReminder: Codable, Equatable, Sendable {
    /// The waits after each time it was closed with nothing made.
    static let pauses: [TimeInterval] = [7 * 86_400, 30 * 86_400]
    /// How many times it was put off.
    private(set) var putOff = 0
    private(set) var next: Date?

    func isDue(_ now: Date) -> Bool {
        guard putOff > 0 else { return true }
        guard let next else { return false }
        return ReminderClock.reached(next, now: now, longest: Self.pauses.max() ?? 0)
    }
    mutating func later(_ now: Date) {
        next = putOff < Self.pauses.count ? now.addingTimeInterval(Self.pauses[putOff]) : nil
        putOff += 1
    }
    /// The person deleted the last way back themselves, and was told what that means: not asked again the same minute,
    /// but as after it was first closed.
    mutating func wayDeleted(_ now: Date) {
        putOff = 1
        next = now.addingTimeInterval(Self.pauses[0])
    }
}

/// When the one who keeps a recovery code is asked to check it is still at hand, as Signal asks for its PIN: two weeks
/// after it was made, then a month, three months and half a year after each check. Closed without a check, it comes a month later. Kept per
/// account key on this device: the service does not say when the code was made or checked.
struct CodeReminder: Codable, Equatable, Sendable {
    static let pauses: [TimeInterval] = [14 * 86_400, 30 * 86_400, 90 * 86_400, 180 * 86_400]
    static let later: TimeInterval = 30 * 86_400
    private(set) var checks = 0
    private(set) var next: Date

    /// The code was made here, or this device has just learned that there is one.
    init(_ now: Date) { next = now.addingTimeInterval(Self.pauses[0]) }
    func isDue(_ now: Date) -> Bool { ReminderClock.reached(next, now: now, longest: Self.pauses.max() ?? 0) }
    mutating func checked(_ now: Date) {
        checks += 1
        next = now.addingTimeInterval(Self.pauses[min(checks, Self.pauses.count - 1)])
    }
    mutating func later(_ now: Date) { next = now.addingTimeInterval(Self.later) }
}

private enum ReminderClock {
    /// A time further away than any pause was written while the phone's clock was ahead: it counts as reached, or the
    /// reminder would never come.
    static func reached(_ next: Date, now: Date, longest: TimeInterval) -> Bool {
        now >= next || next.timeIntervalSince(now) > longest + 86_400
    }
}

/// Both reminders of one account key, in the app's defaults.
struct KeyReminders: Codable, Equatable {
    var access = AccessReminder()
    var code: CodeReminder?

    static func key(_ account: String, _ version: UInt32) -> String { "zeyt.keys.reminders.\(account).v\(version)" }
    static func load(_ defaults: UserDefaults, _ key: String) -> KeyReminders {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(KeyReminders.self, from: $0) } ?? KeyReminders()
    }
    func save(_ defaults: UserDefaults, _ key: String) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) }
    }
}

/// The day a wait of seven days ends, in the words around it: «27 декабря», with the year once it is another one («3 января
/// 2027 г.»).
enum WaitDay {
    /// `endsSentence`: a full stop follows in the text. The Russian «г.» brings its own, and one is enough.
    static func day(_ date: Date, endsSentence: Bool = true, now: Date = Date(), locale: Locale = AppLanguage.locale, calendar: Calendar = .current) -> String {
        let text = date.formatted(style(date, now, locale, calendar))
        return endsSentence && text.hasSuffix(".") ? String(text.dropLast()) : text
    }
    static func moment(_ date: Date, now: Date = Date(), locale: Locale = AppLanguage.locale, calendar: Calendar = .current) -> String {
        date.formatted(style(date, now, locale, calendar).hour().minute())
    }
    private static func style(_ date: Date, _ now: Date, _ locale: Locale, _ calendar: Calendar) -> Date.FormatStyle {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
        return calendar.component(.year, from: date) == calendar.component(.year, from: now) ? style : style.year()
    }
}

extension Conversation {
    /// Something was already written under protection here: this is what a lost key would close. A chat that has only just
    /// turned protected holds nothing yet. `e2ee_since` is the last message before it.
    var hasProtectedMessages: Bool {
        guard let since = e2ee_since, let last = last_id, !isRequest else { return false }
        return ChatIDs.before(since, last)
    }
}
