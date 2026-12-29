import XCTest
@testable import PairxChatCore

/// Reading files of the media storage by ranges (EncryptedStream): a server that ignores `Range` is cut off once the
/// bytes asked have come, and the players' streams make way for new ones oldest first.
final class RangeFetchTests: XCTestCase {
    /// A server that ignores `Range`: 200 and the whole object, 64 KiB at a time, counting what it sent.
    final class WholeObject: URLProtocol, @unchecked Sendable {
        static let size = 4 * 1024 * 1024
        nonisolated(unsafe) static var sent = 0
        private var stopped = false

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Length": String(Self.size)])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            DispatchQueue.global().async {
                let chunk = Data(repeating: 7, count: 64 * 1024)
                var offset = 0
                while offset < Self.size, !self.stopped {
                    self.client?.urlProtocol(self, didLoad: chunk)
                    Self.sent += chunk.count
                    offset += chunk.count
                    Thread.sleep(forTimeInterval: 0.001)
                }
                if !self.stopped { self.client?.urlProtocolDidFinishLoading(self) }
            }
        }

        override func stopLoading() { stopped = true }
    }

    /// What was handed on.
    private final class Taken: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = 0, last: BodyFetch.Body?
        var count: Int { lock.withLock { bytes } }
        var body: BodyFetch.Body? { lock.withLock { last } }
        func add(_ body: BodyFetch.Body, _ data: Data) -> Int { lock.withLock { last = body; bytes += data.count; return bytes } }
    }

    func testAServerThatIgnoresRangesIsReadOnlyAsFarAsAsked() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WholeObject.self]
        let session = URLSession(configuration: configuration)
        WholeObject.sent = 0
        var request = URLRequest(url: URL(string: "https://s3.test/o/aa/object")!)
        request.setValue("bytes=0-39", forHTTPHeaderField: "Range")
        let taken = Taken()
        let status = try await BodyFetch { body, data in taken.add(body, data) < 40 }.run(request, session: session)
        XCTAssertEqual(status, 200)
        XCTAssertGreaterThanOrEqual(taken.count, 40)
        XCTAssertEqual(taken.body?.start, 0)
        XCTAssertEqual(taken.body?.total, Int64(WholeObject.size), "the object's size from its length")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertLessThan(WholeObject.sent, WholeObject.size / 2, "cut off, not read whole")
    }

    func testStreamsMakeWayOldestFirst() {
        let streams = EncryptedStreams()
        func object(_ n: Int) -> EncryptedObject {
            EncryptedObject(object: "object-\(n)", key: Data(count: 32), sha256: Data(count: 32), size: 10, mime: "video/mp4")
        }
        let first = streams.stream(object(1))
        for n in 2...6 { _ = streams.stream(object(n)) }
        // The first is asked for again: it is now the newest, and the second goes for a seventh.
        XCTAssertTrue(streams.stream(object(1)) === first)
        _ = streams.stream(object(7))
        XCTAssertFalse(streams.has(object(2)))
        XCTAssertTrue(streams.has(object(3)))
        XCTAssertTrue(streams.stream(object(1)) === first, "the one playing stays")
        // Pushed out or cleared away, one that is held is found again.
        for n in 8...13 { _ = streams.stream(object(n)) }
        XCTAssertFalse(streams.has(object(1)))
        XCTAssertTrue(streams.stream(object(1)) === first)
        streams.letGo()
        XCTAssertFalse(streams.has(object(1))); XCTAssertFalse(streams.has(object(13)))
        XCTAssertTrue(streams.stream(object(1)) === first)
    }
}
