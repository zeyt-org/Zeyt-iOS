import XCTest
@testable import PairxChatCore

final class FakeMediaTransport: MediaTransport, @unchecked Sendable {
    var calls: [(request: URLRequest, body: Data?)] = []
    var responder: (URLRequest) -> (Data, Int) = { _ in (Data(), 200) }
    var cancelled = 0
    /// What an upload reports while its body goes out; nil leaves the progress unreported.
    var sent: [Double]? = nil
    func perform(_ request: URLRequest, body: Data?) async throws -> (Data, Int) { calls.append((request, body)); return responder(request) }
    func perform(_ request: URLRequest, body: Data?, progress: UploadProgress?) async throws -> (Data, Int) {
        if let progress, let sent { sent.forEach(progress) }
        return try await perform(request, body: body)
    }
    func cancelAll() { cancelled += 1 }
}
final class FixedSession: SessionProvider {
    var tickets = 0
    func ticket() async throws -> ChatTicket { tickets += 1; return ChatTicket(ticket: "private\(tickets)", url: URL(string: "wss://example.invalid/ws?token=discard")!) }
    func avatar(account: String) async throws -> String? { nil }
}

final class MediaURLTests: XCTestCase {
    let id = "deadbeef-0000-4000-8000-000000000001"
    func testDimensionKeysDiscardAccountTagsButKeepThumbnailIdentity() {
        let original = "https://api.zeyt.org/chat/photos/\(id)"
        XCTAssertEqual(AttachmentCacheKey.dimensions(original + "?pairx_session=pulse%3A123"), original)
        XCTAssertEqual(AttachmentCacheKey.dimensions(original + "?preview=1&pairx_session=old&pairx_session=new"), original + "?preview=1")
        XCTAssertEqual(AttachmentCacheKey.dimensions(original + "?preview=1"), original + "?preview=1")
    }
    func testPhotoURLsUseHTTPSAndDiscardSocketQueryCredentials() throws {
        let base = try MediaURL.base(from: URL(string: "wss://chat.example/ws/chat?ticket=private")!)
        XCTAssertEqual(try MediaURL.photo(base: base, id: id).absoluteString, "https://chat.example/chat/photos/" + id)
        XCTAssertEqual(try MediaURL.media(base: base, id: id).absoluteString, "https://chat.example/chat/media/" + id)
        XCTAssertEqual(try MediaURL.media(base: base, id: id, preview: true).absoluteString, "https://chat.example/chat/media/" + id + "/preview")
        XCTAssertEqual(try MediaURL.photo(base: base, id: id, preview: true).absoluteString, "https://chat.example/chat/photos/" + id + "?preview=1")
        let local = try MediaURL.base(from: URL(string: "ws://127.0.0.1:8000/ws/chat")!)
        XCTAssertEqual(try MediaURL.photo(base: local, id: id).absoluteString, "http://127.0.0.1:8000/chat/photos/" + id)
        for url in ["ws://example.com/ws", "https://example.com", "wss://user:pass@example.com"] { XCTAssertThrowsError(try MediaURL.base(from: URL(string: url)!), url) }
        XCTAssertThrowsError(try MediaURL.photo(base: base, id: "../secrets"))
        XCTAssertTrue(MediaURL.isPrivate(try MediaURL.photo(base: base, id: id), base: base))
        XCTAssertFalse(MediaURL.isPrivate(URL(string: "https://evil.example/chat/photos/" + id)!, base: base))
        XCTAssertFalse(MediaURL.isPrivate(URL(string: "https://chat.example/other/" + id)!, base: base))
    }
    func testThumbnailsOnlyWhenTheServerMadeOne() throws {
        let base = try MediaURL.base(from: URL(string: "wss://api.zeyt.org/ws/chat")!)
        var photo = Message(id: "1", conversation_id: "1", sender_id: "2", text: "", created_at: 1, photo_id: id)
        XCTAssertNil(MediaURL.thumbnail(base: base, message: photo))
        photo.photo = AttachmentMetadata(preview: true)
        XCTAssertEqual(MediaURL.thumbnail(base: base, message: photo)?.query, "preview=1")
        var video = Message(id: "1", conversation_id: "1", sender_id: "2", text: "", created_at: 1)
        video.media = MediaAttachment(id: id, kind: .video, name: "v.mp4", size: 1, metadata: AttachmentMetadata(preview: true))
        XCTAssertTrue(MediaURL.thumbnail(base: base, message: video)!.path.hasSuffix("/preview"))
        XCTAssertNil(MediaURL.attachment(base: base, message: Message(id: "1", conversation_id: "1", sender_id: "2", text: "t", created_at: 1)))
    }
}

final class MediaValidationTests: XCTestCase {
    func testAttachmentNamesRejectTraversalControlsBidiAndOversizedUTF8() {
        for name in ["../a", "a\\b", "\r\nHeader", "\u{202e}txt.exe", String(repeating: "я", count: 121)] { XCTAssertThrowsError(try MediaValidation.safeMediaName(name), name) }
        XCTAssertEqual(try MediaValidation.safeMediaName("  Лекция.pdf  "), "Лекция.pdf")
        XCTAssertEqual(MediaValidation.mediaSize(1_048_576), "1.0 MB")
        XCTAssertEqual(MediaValidation.mediaSize(100), "1 KB")
    }
    func testPhotoBytesRequireJPEG() {
        XCTAssertEqual(try MediaValidation.photoBytes(base64: Data([0xff, 0xd8, 0xff, 1]).base64EncodedString()), Data([0xff, 0xd8, 0xff, 1]))
        XCTAssertThrowsError(try MediaValidation.photoBytes(base64: Data("not a JPEG".utf8).base64EncodedString()))
        XCTAssertThrowsError(try MediaValidation.photoBytes(base64: ""))
    }
}

@MainActor final class MediaClientTests: XCTestCase {
    let id = "deadbeef-0000-4000-8000-000000000001"
    func client(_ transport: FakeMediaTransport) -> MediaClient { MediaClient(tickets: TicketCache(provider: FixedSession()), maxConcurrent: 2, transport: transport) }

    func testPrepareMakesExistingAttachmentsAddressableWithoutAnUpload() async throws {
        let transport = FakeMediaTransport()
        let media = client(transport)
        XCTAssertNil(media.origin)
        _ = try await media.prepare()
        XCTAssertEqual(media.origin?.absoluteString, "https://example.invalid")
        XCTAssertTrue(transport.calls.isEmpty)
    }

    func testPhotosUseOnlyRawJPEGOnTheWireWithAnAuthenticatedPreview() async throws {
        let bytes = Data([0xff, 0xd8, 0xff, 1])
        let transport = FakeMediaTransport()
        transport.responder = { request in
            request.httpMethod == "PUT" ? (try! JSONSerialization.data(withJSONObject: ["photo_id": self.id]), 200) : (bytes, 200)
        }
        let media = client(transport)
        try await media.uploadPhoto(id: id, conversation: "42", jpeg: bytes, allowed: {})
        XCTAssertEqual(transport.calls[0].request.url?.absoluteString, "https://example.invalid/chat/photos/\(id)?conversation_id=42")
        XCTAssertEqual(transport.calls[0].body, bytes)
        XCTAssertEqual(transport.calls[0].request.value(forHTTPHeaderField: "Authorization"), "Bearer private1")
        XCTAssertEqual(transport.calls[0].request.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        let preview = try await media.download(try MediaURL.photo(base: media.origin!, id: id, preview: true), kind: .jpeg(max: MediaLimits.previewBytes))
        XCTAssertEqual(preview, bytes)
        XCTAssertEqual(transport.calls[1].request.url?.query, "preview=1")
        XCTAssertEqual(transport.calls[1].request.value(forHTTPHeaderField: "Authorization"), "Bearer private1", "one ticket serves many requests")
    }
    func testInvalidOrOversizedJPEGResponsesAreRejectedWithoutFallback() async throws {
        let transport = FakeMediaTransport()
        var response = (Data("not a JPEG".utf8), 200)
        transport.responder = { _ in response }
        let media = client(transport)
        let url = try MediaURL.photo(base: try MediaURL.base(from: URL(string: "wss://example.invalid")!), id: id)
        do { _ = try await media.download(url, kind: .jpeg(max: MediaLimits.photoBytes)); XCTFail() } catch {}
        response = (Data([0xff, 0xd8, 0xff]) + Data(count: MediaLimits.previewBytes), 200)
        do { _ = try await media.download(url, kind: .jpeg(max: MediaLimits.previewBytes)); XCTFail() } catch {}
        do { _ = try await media.download(URL(string: "https://evil.example/chat/photos/" + id)!, kind: .jpeg(max: 10)); XCTFail() } catch {}
        XCTAssertEqual(transport.calls.count, 2, "the foreign host never receives the ticket")
    }
    func testUploadResponseMustEchoTheIdAndErrorsAreMapped() async throws {
        let transport = FakeMediaTransport()
        transport.responder = { _ in (try! JSONSerialization.data(withJSONObject: ["media_id": "other"]), 200) }
        let media = client(transport)
        let draft = MediaDraft(id: id, kind: .file, name: "test.txt", size: 4, bytes: Data([1, 2, 3, 4]))
        do { try await media.uploadMedia(draft, conversation: "7", allowed: {}); XCTFail() } catch { XCTAssertEqual((error as? ChatError)?.code, 502) }
        XCTAssertEqual(transport.calls[0].request.url?.absoluteString, "https://example.invalid/chat/media/\(id)?conversation_id=7&name=test.txt&kind=file")
        transport.responder = { _ in (Data(), 413) }
        do { try await media.uploadMedia(draft, conversation: "7", allowed: {}); XCTFail() } catch { XCTAssertEqual((error as? ChatError)?.code, 413) }
        var voice = draft; voice.kind = .voice; voice.bytes = Data(count: MediaLimits.voiceBytes + 1); voice.size = Int64(voice.bytes.count)
        do { try await media.uploadMedia(voice, conversation: "7", allowed: {}); XCTFail() } catch { XCTAssertEqual((error as? ChatError)?.message, "The voice message is too large.") }
    }
    func testUploadsReportTheTransportsProgress() async throws {
        let transport = FakeMediaTransport()
        transport.sent = [0.25, 1]
        transport.responder = { _ in (try! JSONSerialization.data(withJSONObject: ["media_id": self.id, "photo_id": self.id]), 200) }
        let media = client(transport)
        final class Reports: @unchecked Sendable { var values: [Double] = [] }
        let reports = Reports()
        let draft = MediaDraft(id: id, kind: .file, name: "test.txt", size: 4, bytes: Data([1, 2, 3, 4]))
        try await media.uploadMedia(draft, conversation: "7", progress: { reports.values.append($0) }, allowed: {})
        try await media.uploadPhoto(id: id, conversation: "7", jpeg: Data([0xff, 0xd8, 0xff, 1]), progress: { reports.values.append($0) }, allowed: {})
        XCTAssertEqual(reports.values, [0.25, 1, 0.25, 1])
        // Without a listener nothing is asked of the transport.
        try await media.uploadMedia(draft, conversation: "7", allowed: {})
        XCTAssertEqual(reports.values.count, 4)
    }
    func testDownloadsDedupeInFlightRequestsAndRetryOn429() async throws {
        let transport = FakeMediaTransport()
        var statuses = [429, 200]
        transport.responder = { _ in (Data([1, 2, 3]), statuses.isEmpty ? 200 : statuses.removeFirst()) }
        let media = client(transport)
        let url = try MediaURL.media(base: try MediaURL.base(from: URL(string: "wss://example.invalid")!), id: id)
        async let a = media.download(url, kind: .bytes(max: 10, exact: 3))
        async let b = media.download(url, kind: .bytes(max: 10, exact: 3))
        let results = try await [a, b]
        XCTAssertEqual(results, [Data([1, 2, 3]), Data([1, 2, 3])])
        XCTAssertEqual(transport.calls.count, 2, "one 429 retry, shared by both callers")
        do { _ = try await media.download(url, kind: .bytes(max: 10, exact: 4)); XCTFail() } catch { XCTAssertEqual((error as? ChatError)?.message, "The file didn’t upload completely.") }
    }
}

final class PushTests: XCTestCase {
    func testPushTargetAndPlatformGate() {
        XCTAssertEqual(PushTarget.conversation(in: ["type": "chat", "conversation_id": "1234567890123456789"]), "1234567890123456789")
        XCTAssertNil(PushTarget.conversation(in: ["type": "chat", "conversation_id": "12345678901234567890"]))
        XCTAssertNil(PushTarget.conversation(in: ["type": "other", "conversation_id": "1"]))
        XCTAssertNil(PushTarget.conversation(in: [:]))
        XCTAssertTrue(PushTarget.enabled(["push", "push_apns"], platform: .apns))
        XCTAssertFalse(PushTarget.enabled(["push"], platform: .apns))
        XCTAssertFalse(PushTarget.enabled(["push_apns"], platform: .apns))
    }
    func testRegistrarSendsOncePerSocketAndTokenAndForgetsOnFailure() {
        var registrar = PushRegistrar()
        XCTAssertNil(registrar.due(socket: 1, features: ["push", "push_apns"]))
        let token = PushToken(platform: .apns, token: String(repeating: "a", count: 64), environment: .sandbox)
        registrar.token = token
        XCTAssertEqual(registrar.due(socket: 1, features: ["push", "push_apns"]), token)
        XCTAssertNil(registrar.due(socket: 1, features: ["push"]))
        registrar.markSent(socket: 1, token: token)
        XCTAssertNil(registrar.due(socket: 1, features: ["push", "push_apns"]))
        XCTAssertEqual(registrar.due(socket: 2, features: ["push", "push_apns"]), token, "a new socket registers again")
        registrar.forget(socket: 1)
        XCTAssertEqual(registrar.due(socket: 1, features: ["push", "push_apns"]), token)
        XCTAssertEqual(token.params["environment"] as? String, "sandbox")
    }
    /// «Файлы»: a File Provider token goes only where the server takes it, names its app, domain and the extension's
    /// session, and is sent again when any of them changes.
    func testFilesPushTokenNamesItsAppDomainAndExtension() {
        var registrar = FilesPushRegistrar()
        let token = FilesPushToken(token: String(repeating: "b", count: 64), environment: .production, bundle: "org.zeyt.mac", domain: "zeyt", filesSession: "s-files")
        registrar.token = token
        XCTAssertNil(registrar.due(socket: 1, features: ["push", "push_apns"]), "a server without it is not asked")
        XCTAssertEqual(registrar.due(socket: 1, features: ["push", "push_apns_fileprovider"]), token)
        registrar.markSent(socket: 1, token: token)
        XCTAssertNil(registrar.due(socket: 1, features: ["push", "push_apns_fileprovider"]))
        registrar.token?.filesSession = "s-files-2"
        XCTAssertNotNil(registrar.due(socket: 1, features: ["push", "push_apns_fileprovider"]), "a new extension session is told")
        let params = token.params
        XCTAssertEqual(params["platform"] as? String, "apns_fileprovider")
        XCTAssertEqual(params["bundle"] as? String, "org.zeyt.mac")
        XCTAssertEqual(params["domain"] as? String, "zeyt")
        XCTAssertEqual(params["files_session"] as? String, "s-files")
        XCTAssertNil(FilesPushToken(token: "c", environment: .sandbox, bundle: "b", domain: "d", filesSession: nil).params["files_session"])
    }
}
