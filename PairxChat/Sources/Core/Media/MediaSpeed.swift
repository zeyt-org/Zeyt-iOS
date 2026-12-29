import Foundation

/// How quickly media come on each kind of network: a moving estimate from the dispatcher's own downloads. Nothing is downloaded to measure it, and it lives as long as the app. All the
/// downloads going at one time are measured together: each alone has only its share of the line.
final class MediaSpeed: @unchecked Sendable {
    /// So many bytes make a sample: over fewer the wait for the answer would be measured, not the line.
    static let sample: Int64 = 256 << 10
    /// What is still short of a sample after so many seconds is one: a slow line.
    static let patience: TimeInterval = 2
    /// How much of the estimate each sample moves.
    static let weight = 0.3

    private let lock = NSLock()
    private let clock: @Sendable () -> TimeInterval
    private let network: @Sendable () -> MediaNetwork
    private var rates: [MediaNetwork: Double] = [:]
    private var going = 0, since: TimeInterval = 0, bytes: Int64 = 0
    private var on = MediaNetwork.mobile

    init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         network: @escaping @Sendable () -> MediaNetwork = { MediaAutoload.shared.network ?? .mobile }) {
        self.clock = clock; self.network = network
    }

    /// Bytes a second on this network; nil until something was measured on it.
    var now: Double? {
        let network = network()
        return lock.withLock { rates[network] }
    }

    func began() {
        let network = network(), time = clock()
        lock.withLock {
            if going == 0 || network != on { begin(network, time) }
            going += 1
        }
    }
    func came(_ count: Int) {
        let network = network(), time = clock()
        lock.withLock {
            guard network == on else { return begin(network, time) }
            bytes += Int64(count)
            if bytes >= Self.sample { take(time) }
        }
    }
    func ended() {
        let time = clock()
        lock.withLock {
            going = max(0, going - 1)
            // One that brought nothing had no network, or was stopped: it says nothing of the line.
            if going == 0, bytes > 0, time - since >= Self.patience { take(time) }
        }
    }

    private func begin(_ network: MediaNetwork, _ time: TimeInterval) { on = network; since = time; bytes = 0 }
    private func take(_ time: TimeInterval) {
        let rate = Double(bytes) / max(time - since, 0.001)
        rates[on] = rates[on].map { $0 + (rate - $0) * Self.weight } ?? rate
        begin(on, time)
    }
}
