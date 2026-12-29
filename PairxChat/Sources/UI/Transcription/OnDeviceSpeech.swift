import AVFoundation
import Foundation
import Speech

/// Russian speech recognised on the device alone: the sound is never sent anywhere.
/// iOS 26 analyses it with `SpeechAnalyzer` (the transcriber of long speech, or dictation where that has no Russian),
/// fetching the system's language model once if it is missing; earlier systems use `SFSpeechRecognizer` held to the
/// device. Only voice messages (m4a) are heard; round videos have no transcript.
struct OnDeviceSpeech: SpeechRecognizing {
    static let locale = Locale(identifier: "ru-RU")

    func transcribe(file: URL, update: @escaping @Sendable (String) -> Void) async throws -> String {
        if #available(iOS 26.0, macOS 26.0, *) {
            do {
                if let text = try await Self.analyze(file, update: update) { return text }
            } catch let failure as TranscriptionFailure {
                throw failure
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The analyzer may want the permission the older recogniser asks for; ask once, then try again.
                guard SFSpeechRecognizer.authorizationStatus() == .notDetermined, await Self.authorize() else { throw TranscriptionFailure.failed }
                if let text = try await Self.analyze(file, update: update) { return text }
            }
        }
        return try await Self.recognize(file, update: update)
    }

    // MARK: SpeechAnalyzer (iOS 26)

    @available(iOS 26.0, macOS 26.0, *)
    private static func analyze(_ file: URL, update: @escaping @Sendable (String) -> Void) async throws -> String? {
        // The transcriber may name Russian and still have no model of it for this device: dictation then.
        if SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Self.locale) {
            let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            if let text = try await analyze(file, module: module, update: update, text: { String($0.text.characters) }) { return text }
        }
        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: Self.locale) {
            // As the progressive long dictation, with punctuation: a message reads as written.
            let module = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults], attributeOptions: [])
            return try await analyze(file, module: module, update: update) { String($0.text.characters) }
        }
        return nil
    }

    @available(iOS 26.0, macOS 26.0, *)
    private static func analyze<Module: SpeechModule>(_ file: URL, module: Module, update: @escaping @Sendable (String) -> Void,
                                                      text: @escaping @Sendable (Module.Result) -> String) async throws -> String? {
        switch await AssetInventory.status(forModules: [module]) {
        case .unsupported: return nil
        case .installed: break
        default:
            // The system's model of the language, fetched once from Apple; the sound itself stays on the device.
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) { try await request.downloadAndInstall() }
            } catch is CancellationError { throw CancellationError() } catch { throw TranscriptionFailure.unavailable }
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [module])
        let (input, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let heard = Task { () throws -> String in
            var final = "", volatile = ""
            for try await result in module.results {
                let piece = text(result)
                if result.isFinal { final = joined(final, piece); volatile = "" } else { volatile = piece }
                update(joined(final, volatile))
            }
            return final
        }
        do {
            try await analyzer.start(inputSequence: input)
            try await AudioSamples.read(file, as: format) { feed.yield(AnalyzerInput(buffer: $0)) }
            feed.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            return try await heard.value
        } catch {
            feed.finish()
            heard.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    // MARK: SFSpeechRecognizer (before iOS 26)

    private static func authorize() async -> Bool {
        let status: SFSpeechRecognizerAuthorizationStatus = SFSpeechRecognizer.authorizationStatus() == .notDetermined
            ? await withCheckedContinuation { done in SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) } }
            : SFSpeechRecognizer.authorizationStatus()
        return status == .authorized
    }

    private static func recognize(_ file: URL, update: @escaping @Sendable (String) -> Void) async throws -> String {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else { throw TranscriptionFailure.unavailable }
        guard await authorize() else { throw TranscriptionFailure.denied }
        guard recognizer.isAvailable else { throw TranscriptionFailure.unavailable }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        let once = Once()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<String, Error>) in
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result {
                        let text = result.bestTranscription.formattedString
                        if result.isFinal { once.run { done.resume(returning: text) } } else { update(text) }
                    } else if let error {
                        // «No speech detected» is an answer, not a failure.
                        let nothing = (error as NSError).domain == "kAFAssistantErrorDomain" && (error as NSError).code == 1110
                        once.run { nothing ? done.resume(returning: "") : done.resume(throwing: TranscriptionFailure.failed) }
                    }
                }
                once.task = task
                Task {
                    do {
                        try await AudioSamples.read(file, as: request.nativeAudioFormat) { request.append($0) }
                        request.endAudio()
                    } catch {
                        task.cancel()
                        once.run { done.resume(throwing: error is CancellationError ? error : TranscriptionFailure.failed) }
                    }
                }
            }
        } onCancel: {
            once.task?.cancel()
        }
    }

    /// Two pieces of speech with one space between them.
    private static func joined(_ head: String, _ tail: String) -> String {
        let tail = tail.trimmingCharacters(in: .whitespaces)
        guard !head.isEmpty, !tail.isEmpty else { return head + tail }
        return head.hasSuffix(" ") || head.hasSuffix("\n") ? head + tail : head + " " + tail
    }
}

/// Resumes a continuation once, whichever of the recogniser's callbacks comes first.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private var stored: SFSpeechRecognitionTask?
    var task: SFSpeechRecognitionTask? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    func run(_ body: () -> Void) {
        let first = lock.withLock { () -> Bool in defer { done = true }; return !done }
        if first { body() }
    }
}

/// The sound of a voice message as PCM buffers in the format a recogniser asks for.
enum AudioSamples {
    /// Recognisers take mono speech; anything longer than this is not a voice message.
    static let maxSeconds: Double = 15 * 60

    static func read(_ file: URL, as format: AVAudioFormat, each: (AVAudioPCMBuffer) throws -> Void) async throws {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw TranscriptionFailure.failed }
        let duration = try await asset.load(.duration)
        guard duration.seconds.isFinite, duration.seconds <= maxSeconds else { throw TranscriptionFailure.failed }
        // Read as 32-bit float at the recogniser's rate and channels, then into its own sample type if that differs.
        guard let float = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: format.channelCount, interleaved: true) else {
            throw TranscriptionFailure.failed
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw TranscriptionFailure.failed }
        reader.add(output)
        guard reader.startReading() else { throw TranscriptionFailure.failed }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let converter = float == format ? nil : AVAudioConverter(from: float, to: format)
        if float != format, converter == nil { throw TranscriptionFailure.failed }
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: float, frameCapacity: frames) else { continue }
            buffer.frameLength = frames
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr else {
                throw TranscriptionFailure.failed
            }
            if let converter {
                guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { throw TranscriptionFailure.failed }
                try converter.convert(to: converted, from: buffer)
                try each(converted)
            } else {
                try each(buffer)
            }
        }
        guard reader.status == .completed else { throw TranscriptionFailure.failed }
    }
}
