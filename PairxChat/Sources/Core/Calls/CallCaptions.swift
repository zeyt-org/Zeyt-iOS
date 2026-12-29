import Foundation

/// Live captions of a call, the part without sound or screen: what was said, when a phrase ends, which languages to offer.
/// Nothing of it is written anywhere: the last phrases live in memory while the captions are on.

/// A phrase someone in the call said.
public struct CallCaption: Identifiable, Equatable, Sendable {
    public let id: Int
    /// Media identity (`CallParticipant.id`).
    public let speaker: String
    public var text: String
    /// Still being said: the recogniser may change it.
    public var open: Bool
    public var translation: String?
}

/// The last phrases of a call in the order they began. Several people may speak at once: each has one open phrase at most.
public struct CallCaptionLog: Equatable, Sendable {
    /// A long call keeps no more than this, however much is said.
    public static let limit = 12
    public static let textLimit = 600
    public private(set) var captions: [CallCaption] = []
    private var next = 0
    public init() {}

    /// The phrase of `speaker` as it is heard now. Answers the phrase that has just ended, to translate it.
    @discardableResult public mutating func hear(_ text: String, final: Bool, from speaker: String) -> CallCaption? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A phrase is cut off long before this; what is read is its end.
        if text.count > Self.textLimit { text = String(text.suffix(Self.textLimit)) }
        let index = captions.lastIndex { $0.speaker == speaker && $0.open }
        guard !text.isEmpty else {
            if final, let index { captions.remove(at: index) }
            return nil
        }
        if let index {
            captions[index].text = text
            captions[index].open = !final
            return final ? captions[index] : nil
        }
        let caption = CallCaption(id: next, speaker: speaker, text: text, open: !final)
        next += 1
        captions.append(caption)
        if captions.count > Self.limit { captions.removeFirst(captions.count - Self.limit) }
        return final ? caption : nil
    }

    /// The speaker's recogniser stopped: what it heard last stays as it is.
    public mutating func close(_ speaker: String) {
        for index in captions.indices where captions[index].speaker == speaker { captions[index].open = false }
    }

    /// The translation of a phrase; one that has left the log since is let go.
    public mutating func translated(_ id: Int, _ text: String?) {
        guard let index = captions.firstIndex(where: { $0.id == id }) else { return }
        captions[index].translation = text
    }

    public mutating func clearTranslations() { for index in captions.indices { captions[index].translation = nil } }
}

/// When to listen to someone and when their phrase is over, by the loudness of their sound alone. The Russian dictation ends a
/// phrase by itself only after tens of seconds (measured: one phrase of 40 s), so the pause ends it here; and in silence
/// nothing is recognised at all, which is most of a call.
public struct CallCaptionGate: Sendable {
    public enum Step: Equatable, Sendable {
        /// Silence: nothing to recognise.
        case idle
        case hear
        /// Heard, and the phrase may be ended here though its speaker goes on.
        case cut
        /// Heard, and the speaker fell silent.
        case pause
    }
    /// A pause between phrases.
    public static let pause = 0.7
    /// A phrase this long ends at the first breath instead, so that its text (and its translation) does not wait.
    public static let long = 8.0, breath = 0.2
    /// Someone who never takes one is cut off anyway; rarely, as it may cut a word in two.
    public static let longest = 30.0
    /// Quieter than this is silence whatever the noise around.
    static let quietest: Float = 0.004, loudest: Float = 0.02

    private var noise: Float = 0
    private var spoken = 0.0
    private var quiet = 0.0
    public private(set) var talking = false
    public init() {}

    /// `level` is the root mean square of the next `seconds` of sound, 0…1.
    public mutating func step(level: Float, seconds: Double) -> Step {
        // The noise around the speaker: falls to every quiet moment at once, rises slowly under steady sound.
        noise = level < noise ? level : noise + (level - noise) * Float(min(1, seconds * 0.2))
        let loud = level > min(Self.loudest, max(Self.quietest, noise * 2.5))
        guard talking || loud else { return .idle }
        talking = true
        spoken += seconds
        quiet = loud ? 0 : quiet + seconds
        // The sum of tenths of a second is a little off.
        if quiet >= Self.pause - 0.01 { talking = false; spoken = 0; quiet = 0; return .pause }
        if spoken >= Self.longest || (spoken >= Self.long && quiet >= Self.breath - 0.01) { spoken = 0; return .cut }
        return .hear
    }
}

/// The languages a call can be captioned in, out of the locales the phone recognises.
public enum CallCaptionLanguages {
    /// Where the phone's own region says nothing: the most spoken variant.
    private static let common = ["en": "en_US", "es": "es_ES", "fr": "fr_FR", "de": "de_DE", "it": "it_IT", "pt": "pt_BR", "nl": "nl_NL"]

    /// One locale for each language, that of the person's own region where there is one: nobody chooses between nine Englishes.
    /// Chinese stays whole, as its variants are written differently.
    public static func offered(_ supported: [String], preferred: [String]) -> [String] {
        let preferred = preferred.map(normal)
        let byLanguage = Dictionary(grouping: Set(supported.map(normal)), by: language)
        return byLanguage.flatMap { code, locales -> [String] in
            if code == "zh" { return locales.sorted() }
            if let own = preferred.first(where: locales.contains) { return [own] }
            if let usual = common[code], locales.contains(usual) { return [usual] }
            return locales.min().map { [$0] } ?? []
        }.sorted()
    }

    /// Those likely in this person's calls, first: the app's language, the phone's, English and Russian.
    public static func near(_ offered: [String], preferred: [String], interface: String) -> [String] {
        var near: [String] = []
        for code in [interface] + preferred.map(language) + ["en", "ru"] {
            for locale in offered where language(locale) == language(code) && !near.contains(locale) { near.append(locale) }
        }
        return near
    }

    /// The one chosen before, else the app's own language, else English.
    public static func start(_ offered: [String], chosen: String?, preferred: [String], interface: String) -> String? {
        if let chosen, offered.contains(chosen) { return chosen }
        return offered.first { language($0) == language(interface) } ?? near(offered, preferred: preferred, interface: interface).first
    }

    /// `en-US` and `en_US` are one locale.
    public static func normal(_ identifier: String) -> String { identifier.replacingOccurrences(of: "-", with: "_") }
    public static func language(_ identifier: String) -> String { String(normal(identifier).prefix { $0 != "_" }) }
}

/// What the people of the demo call say.
public enum DemoCallCaptions {
    public static let lines = [
        "Hi! Can you hear me well?",
        "We are going to the lake on Saturday, five or six of us",
        "There is one free seat in the car if you want to come along",
        "We leave at nine, before the traffic gets bad",
        "Bring something warm, it gets cold in the evening",
    ]
}
