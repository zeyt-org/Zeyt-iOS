import AVFoundation
import Speech

/// The speech of one person of the call, recognised on the phone alone: `SpeechAnalyzer` with the dictation's model, as the transcriber
/// of long speech has no Russian (iOS 26 and 27). Sound comes in on the media library's queue and is not kept: it goes to the recogniser and
/// is gone. The recogniser runs only while its person speaks (`CallCaptionGate`), so a quiet call costs next to nothing.
@available(iOS 26.0, macOS 26.0, *)
final class CallCaptionEar: @unchecked Sendable {
    /// Recognisers running at once, whatever the number of people: each costs memory and heat. Who speaks fourth is not heard until
    /// one of the three falls silent.
    static let most = 3
    /// A recogniser with nothing to hear is let go after this long and comes back with the next word.
    static let idle: TimeInterval = 20

    /// Counts the recognisers of one call.
    final class Seats: @unchecked Sendable {
        private let lock = NSLock()
        private var taken = 0
        func take() -> Bool { lock.withLock { if taken >= CallCaptionEar.most { return false }; taken += 1; return true } }
        func leave() { lock.withLock { taken -= 1 } }
    }

    private let locale: Locale
    private let format: AVAudioFormat
    private let seats: Seats
    /// The phrase as heard so far, and whether it is over.
    private let heard: @Sendable (String, Bool) -> Void
    private let failed: @Sendable (Error) -> Void

    private let lock = NSLock()
    private var gate = CallCaptionGate()
    private var converter: AVAudioConverter?
    /// Sound on its way into the next piece of `piece` seconds.
    private var pending: AVAudioPCMBuffer?
    /// The last quiet pieces: the first sound of a word is quieter than the gate lets in.
    private var before: [AVAudioPCMBuffer] = []
    private var session: Session?
    private var lastHeard = Date.distantPast
    private var stopped = false
    private static let piece = 0.1

    init(locale: Locale, format: AVAudioFormat, seats: Seats, heard: @escaping @Sendable (String, Bool) -> Void, failed: @escaping @Sendable (Error) -> Void) {
        self.locale = locale; self.format = format; self.seats = seats; self.heard = heard; self.failed = failed
    }
    deinit { session?.close(); if session != nil { seats.leave() } }

    /// The sound of the person as the media library decoded it, in any format.
    func feed(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard !stopped, buffer.frameLength > 0, let sound = converted(buffer) else { return }
            append(sound)
        }
    }

    /// Once a second: a recogniser nobody speaks to is let go. No sound at all comes from a muted microphone, so `feed` cannot tell.
    func rest() {
        lock.withLock {
            guard let session else { return }
            let silence = Date().timeIntervalSince(lastHeard)
            if silence > Self.idle { release(); return }
            // Muted in the middle of a word: the recogniser waits for what follows it, so silence follows.
            if silence > 1.5, gate.talking, let quiet = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * Self.piece)) {
                quiet.frameLength = quiet.frameCapacity
                for buffer in UnsafeMutableAudioBufferListPointer(quiet.mutableAudioBufferList) { memset(buffer.mData, 0, Int(buffer.mDataByteSize)) }
                for _ in 0..<Int(CallCaptionGate.pause / Self.piece) { session.feed(quiet) }
                gate = CallCaptionGate()
            }
            if silence > 1.5 { session.cut() }
        }
    }

    func stop() { lock.withLock { stopped = true; release(); pending = nil; before = [] } }

    // MARK: Sound (under the lock)

    private func converted(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        // Another format in the middle of a call: the person came back on another track.
        if converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: format) }
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 64) else { return nil }
        var given = false
        let status = converter.convert(to: out, error: nil) { _, state in
            if given { state.pointee = .noDataNow; return nil }
            given = true
            state.pointee = .haveData
            return buffer
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }

    private func append(_ sound: AVAudioPCMBuffer) {
        let whole = AVAudioFrameCount(format.sampleRate * Self.piece)
        let size = Int(format.streamDescription.pointee.mBytesPerFrame)
        var from = 0
        while from < Int(sound.frameLength) {
            guard let piece = pending ?? AVAudioPCMBuffer(pcmFormat: format, frameCapacity: whole),
                  let source = sound.audioBufferList.pointee.mBuffers.mData, let target = piece.mutableAudioBufferList.pointee.mBuffers.mData else { return }
            let count = min(Int(sound.frameLength) - from, Int(whole - piece.frameLength))
            memcpy(target + Int(piece.frameLength) * size, source + from * size, count * size)
            piece.frameLength += AVAudioFrameCount(count)
            from += count
            if piece.frameLength == whole { pending = nil; hear(piece) } else { pending = piece }
        }
    }

    private func hear(_ piece: AVAudioPCMBuffer) {
        let step = gate.step(level: Self.level(piece), seconds: Self.piece)
        guard step != .idle else {
            before.append(piece)
            if before.count > 3 { before.removeFirst() }
            return
        }
        lastHeard = Date()
        if session == nil {
            guard seats.take() else { before = []; return }
            session = Session(locale: locale, heard: heard) { [weak self] session, error in self?.lost(session, error) }
        }
        for quiet in before { session?.feed(quiet) }
        before = []
        session?.feed(piece)
        if step != .hear { session?.cut() }
    }

    private func release() {
        guard let session else { return }
        self.session = nil
        seats.leave()
        session.close()
    }

    private func lost(_ session: Session, _ error: Error) {
        let mine = lock.withLock { () -> Bool in
            guard self.session === session else { return false }
            release()
            return true
        }
        if mine { failed(error) }
    }

    private static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        if let samples = buffer.int16ChannelData?[0] {
            for index in 0..<count { let value = Float(samples[index]) / 32768; sum += value * value }
        } else if let samples = buffer.floatChannelData?[0] {
            for index in 0..<count { sum += samples[index] * samples[index] }
        }
        return (sum / Float(count)).squareRoot()
    }

    // MARK: The recogniser

    private final class Session: @unchecked Sendable {
        private enum Order: Sendable { case cut(CMTime), close }
        private let input: AsyncStream<AnalyzerInput>.Continuation
        private let orders: AsyncStream<Order>.Continuation
        private let lock = NSLock()
        /// The phrase on the screen is not final yet.
        private var open = false
        /// Sound given so far, seconds: the recogniser's own clock.
        private var given = 0.0

        init(locale: Locale, heard: @escaping @Sendable (String, Bool) -> Void, failed: @escaping @Sendable (Session, Error) -> Void) {
            // Ten seconds of sound wait at most: a phone that cannot keep up skips words rather than falling behind for good.
            let (sound, input) = AsyncStream.makeStream(of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(Int(10 / CallCaptionEar.piece)))
            let (asked, orders) = AsyncStream.makeStream(of: Order.self, bufferingPolicy: .bufferingNewest(8))
            self.input = input; self.orders = orders
            let module = CallCaptionSpeech.module(locale)
            let analyzer = SpeechAnalyzer(modules: [module], options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering))
            Task { [weak self] in
                do {
                    for try await result in module.results {
                        // Taken out before the callback, so that a closed session's last phrase still reaches the screen.
                        self?.lock.withLock { self?.open = !result.isFinal }
                        heard(String(result.text.characters), result.isFinal)
                    }
                } catch { if let self { failed(self, error) } }
            }
            Task { [weak self] in
                do {
                    try await analyzer.start(inputSequence: sound)
                    for await order in asked {
                        guard case .cut(let end) = order else { break }
                        try await analyzer.finalize(through: end)
                    }
                    input.finish()
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                } catch {
                    await analyzer.cancelAndFinishNow()
                    if let self { failed(self, error) }
                }
            }
        }

        func feed(_ piece: AVAudioPCMBuffer) {
            lock.withLock { open = true; given += Double(piece.frameLength) / piece.format.sampleRate }
            input.yield(AnalyzerInput(buffer: piece))
        }
        /// Ends the phrase in the pause just heard, not at whatever sound has come since: the next word would lose its beginning. The recogniser
        /// goes on listening.
        func cut() {
            guard let end = lock.withLock({ open ? given : nil }) else { return }
            orders.yield(.cut(CMTime(seconds: max(0, end - CallCaptionEar.piece), preferredTimescale: 16000)))
        }
        func close() { orders.yield(.close); orders.finish() }
    }
}

/// The phone's own model of a language: whether it is there, and fetching it from Apple once if it is not.
@available(iOS 26.0, macOS 26.0, *)
enum CallCaptionSpeech {
    static func module(_ locale: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults], attributeOptions: [])
    }

    static func supported() async -> [String] { await DictationTranscriber.supportedLocales.map(\.identifier) }

    /// The model is on the phone. The system says «supported» of a model it has until the app reserves its language
    /// (measured), so that comes first; the keyboard's dictation often has brought the model already.
    static func installed(_ locale: Locale) async -> Bool {
        if await AssetInventory.status(forModules: [module(locale)]) == .installed { return true }
        if await AssetInventory.reservedLocales.count >= AssetInventory.maximumReservedLocales, let old = await AssetInventory.reservedLocales.first {
            await AssetInventory.release(reservedLocale: old)
        }
        _ = try? await AssetInventory.reserve(locale: locale)
        return await AssetInventory.status(forModules: [module(locale)]) == .installed
    }

    static func install(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module(locale)]) else { return }
        let watch = request.progress.observe(\.fractionCompleted) { value, _ in progress(value.fractionCompleted) }
        defer { watch.invalidate() }
        try await request.downloadAndInstall()
    }

    static func format(_ locale: Locale) async -> AVAudioFormat? { await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module(locale)]) }
}
