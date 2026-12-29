import Foundation

/// The PUTs of the media storage's uploads (EncryptedMedia), from files: on the iPhone through a background session, so
/// a big file keeps going up while the app is in the background or suspended, as the system's own uploads do; the
/// message is sent once the app runs again. If the system ended the app meanwhile, the queue sends the message again
/// (`client_message_id` keeps it one message), and its file goes on with the parts the storage has not got.
///
/// The session talks to the bucket only, as EncryptedMedia's own: no cookies, no cache, no stored credentials, no
/// redirects. Elsewhere (macOS tests) it is an ordinary session.
final class MediaUploads: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = MediaUploads()
    static let identifier = "org.zeyt.media.uploads"

    private struct Waiting {
        let continuation: CheckedContinuation<Int, Error>
        let progress: (@Sendable (Double) -> Void)?
        /// A byte has gone out: the way works.
        var sent = false
        /// Ended by the watch for sending nothing (BucketRoute.Unreachable), not by its caller.
        var stalled = false
    }
    private let lock = NSLock()
    private var waiting: [Int: Waiting] = [:]
    private var finished: (() -> Void)?
    /// Counts what goes out through the session, whichever task it is.
    private var movement = 0
    /// When it last did: the bucket was within reach of the system's uploads then.
    private var movedAt: Date?
    /// How long that is taken for true once the app is away.
    private static let reachFor: TimeInterval = 600
    /// With the app away the parts wait in the system's hands, for their turn or for the network, and it has all the time there
    /// is. Taken back from it, they would go as requests of an app about to be stopped (BucketRoute.runsOnlyWithTheApp).
    private var systemHasTime: Bool { lock.withLock { isAway && movedAt.map { Date().timeIntervalSince($0) < Self.reachFor } ?? false } }
    private var isAway = false
    /// The app is in the background: it may stop running any moment, and the system goes on with what it has been given.
    var away: Bool {
        get { lock.withLock { isAway } }
        set { lock.withLock { isAway = newValue } }
    }
    /// Returns once the app is away, or the caller is cancelled.
    func untilAway() async {
        while !away, !Task.isCancelled { try? await Task.sleep(nanoseconds: 500_000_000) }
    }
    private var session: URLSession!

    override init() {
        super.init()
        #if os(iOS)
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        #else
        let configuration = URLSessionConfiguration.ephemeral
        #endif
        configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil; configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 120
        // A background session is as fast as an ordinary one while the app is on screen (measured), so all go through it.
        configuration.httpMaximumConnectionsPerHost = PartPace.most
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        // Uploads of an app that is no longer running wait for nobody: its queue starts them again.
        session.getAllTasks { tasks in tasks.forEach { $0.cancel() } }
    }

    /// The status of one PUT of `file`, with the share of it sent told to `progress`. With `patience`, a PUT that has sent
    /// no byte after that many seconds of the app running (a sleep of a suspended app does not count), while no other PUT of
    /// the session moved either (this one may wait behind them), ends with
    /// BucketRoute.Unreachable: the bucket is out of reach from this network, or the system holds the upload back. Not with the
    /// app away, once the session has been seen to reach the bucket.
    func put(_ request: URLRequest, file: URL, progress: (@Sendable (Double) -> Void)?, patience: TimeInterval? = nil) async throws -> Int {
        let task = session.uploadTask(with: request, fromFile: file)
        let id = task.taskIdentifier
        let watch = patience.map { seconds in
            Task { [weak self, weak task] in
                // Counted in one-second steps: a suspended app's steps wait, so its time away is not held against the way.
                var left = max(1, Int(seconds.rounded(.up))), seen = -1
                while left > 0 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if Task.isCancelled { return }
                    guard let self else { return }
                    let (sent, moved) = self.lock.withLock { (self.waiting[id]?.sent ?? true, self.movement) }
                    if sent { return }
                    if self.systemHasTime { left = max(1, Int(seconds.rounded(.up))); continue }
                    if seen >= 0, moved != seen { left = max(1, Int(seconds.rounded(.up))) } else { left -= 1 }
                    seen = moved
                }
                guard let self else { return }
                let stall = self.lock.withLock { () -> Bool in
                    guard var entry = self.waiting[id], !entry.sent else { return false }
                    entry.stalled = true
                    self.waiting[id] = entry
                    return true
                }
                if stall { task?.cancel() }
            }
        }
        defer { watch?.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { waiting[id] = Waiting(continuation: continuation, progress: progress) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// The system woke the app for this session's events (the app delegate hands them over).
    func handleEvents(for identifier: String, completion: @escaping () -> Void) {
        guard identifier == Self.identifier else { return }
        // The system waits for every handler it gives: one not yet called is not dropped for the next.
        let before = lock.withLock { () -> (() -> Void)? in let handler = finished; finished = completion; return handler }
        if let before { DispatchQueue.main.async { before() } }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        let report: (@Sendable (Double) -> Void)? = lock.withLock {
            movement += 1; movedAt = Date()
            guard var entry = waiting[task.taskIdentifier] else { return nil }
            if totalBytesSent > 0 && !entry.sent { entry.sent = true; waiting[task.taskIdentifier] = entry }
            return entry.progress
        }
        guard totalBytesExpectedToSend > 0, let report else { return }
        report(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let entry = lock.withLock({ waiting.removeValue(forKey: task.taskIdentifier) }) else { return }
        if entry.stalled { entry.continuation.resume(throwing: BucketRoute.Unreachable()); return }
        if let error { entry.continuation.resume(throwing: error); return }
        entry.continuation.resume(returning: (task.response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let done = lock.withLock { () -> (() -> Void)? in let handler = finished; finished = nil; return handler }
        DispatchQueue.main.async { done?() }
    }
}
