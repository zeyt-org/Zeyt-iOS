import Foundation

/// The service's one anonymous XPC listener and the connections it served the whole service (FilesServiceSource). One
/// listener for every endpoint the system asks for: a new one each time was kept for the life of the process and never
/// let go. Each connection to it still reaches only the gate (the delegate). `close` ends the served connections for
/// good — the storage here was let go or erased — and the listener goes on answering new ones. Apart from the service so
/// that Files/scripts/listener-check.sh runs this very code.
final class FilesListener: @unchecked Sendable {
    /// Decides who may call (FilesServiceSource: the gate). Set once, before the first endpoint.
    weak var delegate: NSXPCListenerDelegate?
    private let lock = NSLock()
    private var listener: NSXPCListener?
    private let served = NSHashTable<NSXPCConnection>.weakObjects()

    /// The listener's endpoint: the same listener every time, made at the first.
    func endpoint() -> NSXPCListenerEndpoint {
        lock.lock(); defer { lock.unlock() }
        if let listener { return listener.endpoint }
        let made = NSXPCListener.anonymous()
        made.delegate = delegate
        made.resume()
        listener = made
        return made.endpoint
    }

    /// A connection through the gate, served the whole service: closed with the others by `close`.
    func serving(_ connection: NSXPCConnection) {
        lock.lock(); served.add(connection); lock.unlock()
    }

    /// The storage here was let go or erased: every connection served it is closed, so an answer of the earlier storage
    /// never reaches the app after that, and the app comes back through the gate, which checks the account again.
    func close() {
        lock.lock()
        let all = served.allObjects
        served.removeAllObjects()
        lock.unlock()
        for connection in all { connection.invalidate() }
    }
}
