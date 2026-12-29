import AVFoundation
import Speech
import SwiftUI
import Translation
#if canImport(LiveKit)
import LiveKit
#endif

/// Live captions of a call and their translation: what the others say as text over the video, recognised and
/// translated on this phone alone, so that the call stays between its people. On only by the person's own tap, off with the call; nothing said
/// is written to disk or to a log. Offered on iOS 26 and newer, where the phone recognises any language at all; elsewhere `available` stays false.
/// One for each call (`CallScreenModel`), personal or group.
@MainActor final class CallCaptionsModel: ObservableObject {
    enum Phase: Equatable {
        case off
        /// The language's model comes from Apple; the part done, when known.
        case loading(Double?)
        case listening
    }
    /// What is asked before captions start: once that speech stays on the phone, and each time a model has to be downloaded.
    struct Question: Identifiable, Equatable {
        let id = UUID()
        let language: String
        let explains: Bool
        let downloads: Bool
        @MainActor var text: String {
            [explains ? Strings.Calls.captionsNote : nil, downloads ? Strings.Calls.captionsDownload(CallCaptionsModel.name(language)) : nil]
                .compactMap { $0 }.joined(separator: " ")
        }
    }

    /// The phone recognises speech: without it the feature is not offered at all.
    @Published private(set) var available = false
    @Published private(set) var phase: Phase = .off
    @Published private(set) var captions: [CallCaption] = []
    /// The spoken language, a locale of the phone's recogniser (`ru_RU`).
    @Published private(set) var language = ""
    /// The languages to choose from: the likely ones, and all the rest.
    @Published private(set) var near: [String] = []
    @Published private(set) var others: [String] = []
    @Published var question: Question?
    /// A short word in place of the captions («iPhone нагрелся»), gone after a moment.
    @Published private(set) var note: String?
    /// The phone can translate the spoken language into the app's.
    @Published private(set) var translationOffered = false
    @Published private(set) var translating = false
    /// Set while the phone has to ask for the translation's languages: the screen shows the system's own sheet (`callCaptions`).
    @Published private(set) var translationRequest: UUID?

    var on: Bool { phase != .off }
    /// The app's language, into which captions are translated.
    var target: String { AppLanguage.code }

    private let store: CallStore
    private let media: CallMedia
    private var demo: Bool { media is DemoCallMedia }
    private var log = CallCaptionLog() { didSet { if captions != log.captions { captions = log.captions } } }
    private var work: Task<Void, Never>?
    private var clock: Task<Void, Never>?
    private var noteTask: Task<Void, Never>?
    private var translator: Task<Void, Never>?
    private var toTranslate: AsyncStream<CallCaption>.Continuation?
    private var failures = 0
    /// How many places on the screen show the captions now: with none (the call is folded, the app is left) nobody is listened to.
    private var shown = 0
    private var away = false
    private var observers: [NSObjectProtocol] = []
    /// `CallCaptionHearing` on iOS 26.
    private var hearing: AnyObject?

    private static let languageKey = "zeyt.call_captions.language", explainedKey = "zeyt.call_captions.explained"
    private static var hot: Bool { [.serious, .critical].contains(ProcessInfo.processInfo.thermalState) }

    init(store: CallStore, media: CallMedia) {
        self.store = store; self.media = media
        guard #available(iOS 26.0, *) else { return }
        Task { [weak self] in await self?.prepare() }
        for (name, away) in [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.willEnterForegroundNotification, false)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.away = away; self?.follow() }
            })
        }
    }
    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        work?.cancel(); clock?.cancel(); translator?.cancel(); noteTask?.cancel()
    }

    // MARK: What the screen calls

    /// «Субтитры» of the call: the first time it asks, with `question`.
    func toggle() {
        if on { stop() } else { begin(language) }
    }
    /// «Включить» of the question.
    func confirm(_ question: Question) {
        UserDefaults.standard.set(true, forKey: Self.explainedKey)
        start(question.language)
    }
    /// Another spoken language: remembered on this phone. A model that has to be downloaded is asked about first.
    func choose(_ language: String) {
        guard language != self.language || !on else { return }
        begin(language)
    }
    func setTranslating(_ wanted: Bool) {
        guard wanted != translating else { return }
        translating = wanted
        if wanted { translate() } else { stopTranslating() }
    }
    func appeared() { shown += 1; follow() }
    func disappeared() { shown -= 1; follow() }

    /// A person's name for the captions; only those the call let in have one.
    func name(_ speaker: String) -> String { store.remotes.first { $0.id == speaker }?.name ?? "" }

    static func name(_ language: String) -> String {
        let locale = AppLanguage.locale
        let name = CallCaptionLanguages.language(language) == "zh" ? locale.localizedString(forIdentifier: language)
            : locale.localizedString(forLanguageCode: CallCaptionLanguages.language(language))
        return name ?? language
    }

    // MARK: On and off

    @available(iOS 26.0, *) private func prepare() async {
        let supported = demo ? ["en_US"] : await CallCaptionSpeech.supported()
        let preferred = Locale.preferredLanguages
        let offered = CallCaptionLanguages.offered(supported, preferred: preferred)
        guard let start = CallCaptionLanguages.start(offered, chosen: UserDefaults.standard.string(forKey: Self.languageKey), preferred: preferred, interface: AppLanguage.code) else { return }
        near = CallCaptionLanguages.near(offered, preferred: preferred, interface: AppLanguage.code)
        others = offered.filter { !near.contains($0) }.sorted { Self.name($0).localizedCompare(Self.name($1)) == .orderedAscending }
        language = start
        available = true
        await offerTranslation()
    }

    private func begin(_ language: String) {
        guard available, !store.phase.ended else { return }
        guard !Self.hot else { say(Strings.Calls.captionsHot); return }
        work?.cancel()
        work = Task { [weak self] in
            guard let self, #available(iOS 26.0, *) else { return }
            let installed = self.demo ? true : await CallCaptionSpeech.installed(Locale(identifier: language))
            guard !Task.isCancelled else { return }
            let explained = UserDefaults.standard.bool(forKey: Self.explainedKey)
            if explained && installed { self.start(language) } else { self.question = Question(language: language, explains: !explained, downloads: !installed) }
        }
    }

    private func start(_ language: String) {
        guard available, !store.phase.ended, #available(iOS 26.0, *) else { return }
        halt()
        note = nil
        failures = 0
        if language != self.language {
            self.language = language
            if !demo { UserDefaults.standard.set(language, forKey: Self.languageKey) }
        }
        phase = demo ? .listening : .loading(nil)
        clock = Task { [weak self] in
            // The people of the call, their tracks and the phone's heat, once a second while captions are on.
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        if demo { work = Task { [weak self] in await self?.play() }; return }
        work = Task { [weak self] in await self?.open(Locale(identifier: language)) }
    }

    @available(iOS 26.0, *) private func open(_ locale: Locale) async {
        do {
            if await !CallCaptionSpeech.installed(locale) {
                try await CallCaptionSpeech.install(locale) { [weak self] part in
                    Task { @MainActor in if let self, case .loading = self.phase { self.phase = .loading(part) } }
                }
            }
            try Task.checkCancellation()
            guard let format = await CallCaptionSpeech.format(locale) else { throw TranscriptionFailure.unavailable }
            try Task.checkCancellation()
            #if canImport(LiveKit)
            hearing = CallCaptionHearing(locale: locale, format: format) { [weak self] speaker, text, final in
                self?.heard(speaker, text, final)
            } failed: { [weak self] _ in self?.stumbled() }
            #endif
            phase = .listening
            await offerTranslation()
            if translating { translate() }
            follow()
        } catch {
            guard !Task.isCancelled else { return }
            stop(); say(Strings.Calls.captionsFailed)
        }
    }

    func stop() {
        halt()
        phase = .off
        question = nil
        stopTranslating()
    }

    /// Nobody is listened to and nothing said is kept.
    private func halt() {
        work?.cancel(); work = nil
        clock?.cancel(); clock = nil
        #if canImport(LiveKit)
        if #available(iOS 26.0, *) { (hearing as? CallCaptionHearing)?.stop() }
        #endif
        hearing = nil
        log = CallCaptionLog()
    }

    private func tick() {
        if store.phase.ended { stop(); return }
        if Self.hot { stop(); say(Strings.Calls.captionsHot); return }
        follow()
    }

    /// Listens to those the call let in, while the captions are on the screen.
    private func follow() {
        #if canImport(LiveKit)
        guard #available(iOS 26.0, *), let hearing = hearing as? CallCaptionHearing else { return }
        var voices: [String: RemoteAudioTrack] = [:]
        if shown > 0, !away, let media = media as? LiveKitCallMedia {
            let admitted = Set(store.remotes.map(\.id))
            voices = media.voices().filter { admitted.contains($0.key) }
        }
        for gone in hearing.follow(voices) { log.close(gone) }
        #endif
    }

    private func heard(_ speaker: String, _ text: String, _ final: Bool) {
        guard on else { return }
        failures = 0
        if let ended = log.hear(text, final: final, from: speaker) { toTranslate?.yield(ended) }
    }

    /// A recogniser that stopped comes back with the next word; one that keeps stopping is a phone that cannot do it now.
    private func stumbled() {
        guard on else { return }
        // The analyzer worked without the older recogniser's permission wherever it was tried; if it ever wants it, it is asked for once.
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined { SFSpeechRecognizer.requestAuthorization { _ in } }
        failures += 1
        if failures >= 3 { stop(); say(Strings.Calls.captionsFailed) }
    }

    private func say(_ text: String) {
        note = text
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { self?.note = nil }
        }
    }

    // MARK: Translation

    @available(iOS 26.0, *) private func offerTranslation() async {
        guard !demo, CallCaptionLanguages.language(language) != CallCaptionLanguages.language(target) else { translationOffered = false; return }
        let spoken = language
        let status = await CallCaptionTranslation.status(from: spoken, to: target)
        if spoken == language { translationOffered = status != .unsupported }
    }

    private func translate() {
        guard #available(iOS 26.0, *), translating, translationOffered else { return }
        stopTranslator()
        let (phrases, input) = AsyncStream.makeStream(of: CallCaption.self, bufferingPolicy: .bufferingNewest(CallCaptionLog.limit))
        toTranslate = input
        for caption in log.captions where !caption.open { input.yield(caption) }
        let from = language, to = target
        translator = Task { [weak self] in
            guard await CallCaptionTranslation.status(from: from, to: to) == .installed else {
                // The system asks for the languages itself and downloads them; `translationReady` comes back here.
                if !Task.isCancelled { self?.translationRequest = UUID() }
                return
            }
            let session = CallCaptionTranslation.session(from: from, to: to)
            for await phrase in phrases {
                // A phrase that would not translate stays as it was said.
                let text = try? await session.translate(phrase.text).targetText
                if Task.isCancelled { return }
                self?.log.translated(phrase.id, text)
            }
        }
    }

    /// The system's sheet has closed: with the languages, or without them.
    func translationReady() {
        translationRequest = nil
        guard translating, #available(iOS 26.0, *) else { return }
        let from = language, to = target
        Task { [weak self] in
            let installed = await CallCaptionTranslation.status(from: from, to: to) == .installed
            guard let self, self.translating, self.language == from else { return }
            if installed { self.translate() } else { self.stopTranslating() }
        }
    }
    func translationFailed() {
        translationRequest = nil
        guard translating else { return }
        stopTranslating()
        say(Strings.Calls.captionsTranslateFailed)
    }

    private func stopTranslator() {
        translator?.cancel(); translator = nil
        toTranslate?.finish(); toTranslate = nil
    }
    private func stopTranslating() {
        stopTranslator()
        translating = false
        translationRequest = nil
        log.clearTranslations()
    }

    // MARK: Demo

    /// The demo's people say a few lines, word by word, as a recogniser hears them.
    private func play() async {
        var line = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            let people = store.remotes.map(\.id)
            guard !Task.isCancelled else { return }
            guard !people.isEmpty else { continue }
            let speaker = people[line % people.count]
            let words = DemoCallCaptions.lines[line % DemoCallCaptions.lines.count].split(separator: " ")
            for count in 1...words.count {
                try? await Task.sleep(nanoseconds: 260_000_000)
                guard !Task.isCancelled else { return }
                heard(speaker, words.prefix(count).joined(separator: " "), count == words.count)
            }
            line += 1
        }
    }
}

#if canImport(LiveKit)
/// Everyone listened to in a call: an ear for each, on the track they speak on now.
@available(iOS 26.0, *)
@MainActor private final class CallCaptionHearing {
    private let locale: Locale
    private let format: AVAudioFormat
    private let seats = CallCaptionEar.Seats()
    private let taps = CallCaptionTaps()
    private var ears: [String: CallCaptionEar] = [:]
    private let heard: @MainActor (String, String, Bool) -> Void
    private let failed: @MainActor (Error) -> Void

    init(locale: Locale, format: AVAudioFormat, heard: @escaping @MainActor (String, String, Bool) -> Void, failed: @escaping @MainActor (Error) -> Void) {
        self.locale = locale; self.format = format; self.heard = heard; self.failed = failed
    }

    /// Whose sound to hear from now on; answers those no longer heard.
    func follow(_ voices: [String: RemoteAudioTrack]) -> [String] {
        let gone = ears.keys.filter { voices[$0] == nil }
        for identity in gone { taps.leave(identity); ears.removeValue(forKey: identity)?.stop() }
        for (identity, track) in voices {
            taps.listen(ears[identity] ?? ear(identity), to: track, of: identity)
            ears[identity]?.rest()
        }
        return gone
    }

    func stop() {
        taps.leaveAll()
        for ear in ears.values { ear.stop() }
        ears = [:]
    }

    private func ear(_ identity: String) -> CallCaptionEar {
        // In the order heard: one queue, not a task for each word.
        let ear = CallCaptionEar(locale: locale, format: format, seats: seats) { [weak self] text, final in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.said(identity, text, final) } }
        } failed: { [weak self] error in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.failed(error) } }
        }
        ears[identity] = ear
        return ear
    }
    private func said(_ identity: String, _ text: String, _ final: Bool) { heard(identity, text, final) }
}
#endif

/// The system's translation, on the phone: its quicker models where iOS lets choose, as captions do not wait.
@available(iOS 26.0, *)
enum CallCaptionTranslation {
    static func language(_ identifier: String) -> Locale.Language { Locale.Language(identifier: identifier.replacingOccurrences(of: "_", with: "-")) }
    static func status(from: String, to: String) async -> LanguageAvailability.Status {
        let availability: LanguageAvailability
        if #available(iOS 26.4, *) { availability = LanguageAvailability(preferredStrategy: .lowLatency) } else { availability = LanguageAvailability() }
        return await availability.status(from: language(from), to: language(to))
    }
    static func session(from: String, to: String) -> TranslationSession {
        if #available(iOS 26.4, *) { return TranslationSession(installedSource: language(from), target: language(to), preferredStrategy: .lowLatency) }
        return TranslationSession(installedSource: language(from), target: language(to))
    }
    static func configuration(from: String, to: String) -> TranslationSession.Configuration {
        if #available(iOS 26.4, *) { return TranslationSession.Configuration(source: language(from), target: language(to), preferredStrategy: .lowLatency) }
        return TranslationSession.Configuration(source: language(from), target: language(to))
    }
}
