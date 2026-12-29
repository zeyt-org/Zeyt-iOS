import Foundation

/// The transcripts of the signed-in account's voice messages (Core/Transcription): opened with the chat session,
/// closed with it. Round videos have none. Cells read what to show; a change is posted for the chat to measure the
/// message again.
@MainActor final class TranscriptionService {
    static let shared = TranscriptionService()
    /// `object` is the message id (Int) whose transcript changed.
    static let didChange = Notification.Name("PairxTranscriptDidChange")
    /// `object` is the line to show the reader (String).
    static let didFail = Notification.Name("PairxTranscriptDidFail")
    /// The first voice message transcribed: the open chat offers the enhanced model (SpeechModelOfferSheet) and
    /// answers with `answerOffer`.
    static let offerModel = Notification.Name("PairxTranscriptOfferModel")
    /// `object` is a line to show the reader that is not a failure (String).
    static let notice = Notification.Name("PairxTranscriptNotice")

    private var transcriber: Transcriber?
    /// The voice message waiting for the answer to the offer.
    private var offered: (messageId: Int, url: URL)?
    private var offerShown = false

    func open(account: String, storage: HistoryStorage) {
        transcriber?.close()
        let transcriber = Transcriber(store: TranscriptStore(account: account, storage: storage), engine: TemporaryFiles(base: ChosenSpeech()))
        transcriber.onChange = { id in
            if let id = Int(id) { NotificationCenter.default.post(name: Self.didChange, object: id) }
        }
        transcriber.onFailure = { failure in NotificationCenter.default.post(name: Self.didFail, object: failure.message) }
        self.transcriber = transcriber
    }

    func close(account: String) {
        guard transcriber?.store.account == account else { return }
        offered = nil; offerShown = false
        transcriber?.close()
        transcriber = nil
    }

    /// What to show under a message: nil when it has no transcript or it is folded away.
    func shown(_ messageId: Int) -> Transcript? {
        transcriber?.store.transcript(String(messageId)).flatMap { $0.expanded ? $0 : nil }
    }

    func phase(_ messageId: Int) -> ChatTranscribeButton.Phase {
        guard let transcript = transcriber?.store.transcript(String(messageId)) else { return .idle }
        if transcript.running { return .running }
        return transcript.expanded ? .expanded : .idle
    }

    /// The button in a voice message's bubble: its sound is fetched to a file of its own and heard.
    func toggle(messageId: Int, url: URL) {
        guard let transcriber, messageId > 0 else { return }
        if transcriber.store.transcript(String(messageId)) == nil, SpeechModelCenter.shared.shouldOffer {
            guard !offerShown else { return }
            offered = (messageId, url)
            NotificationCenter.default.post(name: Self.offerModel, object: nil)
            return
        }
        let account = transcriber.store.account
        transcriber.toggle(String(messageId)) {
            // The kept voice message when it was heard before (MediaCache), and kept for the next time otherwise.
            let (data, _) = try await FetchWant.$current.withValue(.opened) { try await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url), keep: .voice) }
            guard PairxChatMedia.account == account else { throw CancellationError() }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(TemporaryFiles.prefix + UUID().uuidString + ".m4a")
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            return file
        }
    }
}

extension TranscriptionService {
    /// Taken once by the chat that shows the offer, so that two open chats never both show it.
    func claimOffer() -> Bool {
        guard offered != nil, !offerShown else { return false }
        offerShown = true
        return true
    }

    /// The answer to the offer; nil when the sheet was closed without one (the next transcription asks again). The
    /// waiting message is transcribed at once either way the person answered.
    func answerOffer(_ choice: SpeechModelChoice?) {
        let waiting = offered
        offered = nil; offerShown = false
        guard let choice, let waiting else { return }
        if choice == .enhanced {
            SpeechModelCenter.shared.download()
            NotificationCenter.default.post(name: Self.notice, object: Strings.SpeechModel.started)
        } else {
            SpeechModelCenter.shared.choice = .builtIn
        }
        toggle(messageId: waiting.messageId, url: waiting.url)
    }
}

/// Removes the sound downloaded for a voice message once it is heard.
private struct TemporaryFiles: SpeechRecognizing {
    static let prefix = "pairx-transcribe-"
    let base: SpeechRecognizing

    func transcribe(file: URL, update: @escaping @Sendable (String) -> Void) async throws -> String {
        defer { if file.lastPathComponent.hasPrefix(Self.prefix) { try? FileManager.default.removeItem(at: file) } }
        return try await base.transcribe(file: file, update: update)
    }
}
