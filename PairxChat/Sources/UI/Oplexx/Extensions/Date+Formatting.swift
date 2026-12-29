// Adapted from Oplexx Extensions/Date+Formatting.swift
import Foundation

extension Date {
    static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let isoFormatterNoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static let isoFormatterLocal: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(abbreviation: "UTC")
        return f
    }()

    /// A formatter per format, made once. Making one costs about as much as laying out a bubble, and the chat made one
    /// for every bubble's time, for the date pill on every frame of a scroll and for every message on each change of the
    /// state. Formatting with a shared one is thread-safe. Device locale (`ru == false`) is what the bubbles' time used;
    /// otherwise the app's language (AppLanguage), the format read as a template so each language orders it its own way
    /// («8 нояб.», «Nov 8»).
    static func formatter(_ format: String, ru: Bool = true, template: Bool = false) -> DateFormatter {
        let key = "\(ru ? AppLanguage.code : "device")|\(template ? "t" : "f")|\(format)" as NSString
        if let made = formatters.object(forKey: key) { return made }
        let f = DateFormatter()
        f.locale = ru ? AppLanguage.locale : .autoupdatingCurrent
        f.timeZone = .autoupdatingCurrent
        if template || ru { f.setLocalizedDateFormatFromTemplate(format) } else { f.dateFormat = format }
        formatters.setObject(f, forKey: key)
        return f
    }
    private static let formatters = NSCache<NSString, DateFormatter>()
    /// The wire's date strings (`isoFormatterNoFrac`'s shape), for the view state's messages.
    static let isoPlain = ISO8601DateFormatter()

    init?(isoString: String) {
        // The view state writes its dates without a fraction (`isoPlain`), so that shape is tried first: a string of
        // one shape is never read by the other's formatter, and the order does not change what is read.
        // `PlainISODate` reads it without a formatter, which costs over a thousand times more.
        if let d = PlainISODate.read(isoString) ?? Date.isoFormatterNoFrac.date(from: isoString) {
            self = d
        } else if let d = Date.isoFormatter.date(from: isoString) {
            self = d
        } else if let d = Date.isoFormatterLocal.date(from: isoString) {
            self = d
        } else {
            return nil
        }
    }

    var relativeShort: String {
        let now = Date()
        let diff = now.timeIntervalSince(self)

        if diff < 60 { return L10n.date.now }
        if diff < 3600 { return L10n.date.minutesAgo(Int(diff / 60)) }
        if diff < 86400 { return L10n.date.hoursAgo(Int(diff / 3600)) }
        if diff < 604800 { return L10n.date.daysAgo(Int(diff / 86400)) }

        // Pairx: chat labels follow the app's language (AppLanguage), not the device's
        return Date.formatter(Calendar.current.isDate(self, equalTo: now, toGranularity: .year) ? "d MMM" : "d MMM yyyy").string(from: self)
    }

    var timeOnly: String {
        Date.formatter("HH:mm", ru: false).string(from: self)
    }

    var dateSeparator: String {
        if Calendar.current.isDateInToday(self) { return L10n.date.today }
        if Calendar.current.isDateInYesterday(self) { return L10n.date.yesterday }
        // Pairx: chat labels follow the app's language (AppLanguage), not the device's
        return Date.formatter(Calendar.current.isDate(self, equalTo: Date(), toGranularity: .year) ? "d MMMM" : "d MMMM yyyy").string(from: self)
    }
}
