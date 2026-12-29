import Foundation
import Network

/// Keeps ServerRoute's choice right for the network the phone is on: a check at launch (in the background when a way was kept
/// from last time), another whenever the network changes (Wi-Fi to cellular, a VPN switched on or off — seen only as a change of
/// the path, nothing asks what the networks are), and while on the way round a look every few minutes for the main way. The
/// media storage's bucket (BucketRoute) is checked on the same changes.
@MainActor final class ServerRouteMonitor {
    static let shared = ServerRouteMonitor()
    private let monitor = NWPathMonitor()
    private var timer: Timer?
    private var started = false
    /// The interfaces of the last path that worked.
    private var lastPath: String?
    /// There was no path since: the same interfaces may lead to another network (another Wi-Fi).
    private var interrupted = false

    func start() {
        guard !started else { return }
        started = true
        let route = ServerRoute.shared
        // A socket left on the old way may still answer pings and stall later: it moves at once, resuming its session.
        route.onChange = { _ in Task { @MainActor in ChatRuntime.shared.session?.store.routeChanged() } }
        Task { await route.launch() }
        monitor.pathUpdateHandler = { path in
            // Any change of the path counts (its interfaces, as the status alone misses some); nothing is kept or sent.
            let interfaces = path.availableInterfaces.map(\.name).joined(separator: ",")
            let satisfied = path.status == .satisfied
            Task { @MainActor in ServerRouteMonitor.shared.changed(interfaces, satisfied: satisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "org.zeyt.route"))
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Task { await route.recheckIfDue(); BucketRoute.shared.recheckIfDue() } }
    }

    private func changed(_ interfaces: String, satisfied: Bool) {
        guard satisfied else { interrupted = true; return }
        let before = lastPath, wasInterrupted = interrupted
        lastPath = interfaces; interrupted = false
        guard let before, before != interfaces || wasInterrupted else { return }
        // The media storage's bucket is looked at again too: another network may or may not reach it.
        BucketRoute.shared.check()
        // Connections kept on the old network are of no use on the new one: the next requests open their own.
        URLSession.shared.flush {}
        // A path that went and came back the same (a phone taken out of a pocket) holds nothing up; other interfaces do, until
        // the way is known on them.
        if before != interfaces { Task { await ServerRoute.shared.check() } } else { Task { await ServerRoute.shared.look() } }
    }
}
