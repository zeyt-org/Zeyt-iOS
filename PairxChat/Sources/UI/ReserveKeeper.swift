import UIKit

/// The smart reserve on this iPhone (Core's MediaReserve): what the phone says of itself, and the way of a file into the cache.
/// It works only while the app is on the screen.
@MainActor final class ReserveKeeper {
    private let reserve: MediaReserve
    private var observers: [NSObjectProtocol] = []

    init(store: ChatStore) {
        store.keepsHabits = true
        let account = store.account
        reserve = MediaReserve(store: store, source: MediaReserve.Source(
            phone: { EncryptedMedia.shared.available ? Self.phone() : nil },
            used: {
                let files = MediaCache.shared.files
                return await Task.detached(priority: .utility) { StorageModel.media(files, account: account).values.reduce(0, +) }.value
            },
            items: { [weak store] count in await store?.reserveItems(chats: count) ?? [] },
            has: { item in Self.address(item.object, account: account).map { MediaCache.shared.file(for: $0, touch: false) != nil } ?? true },
            fetch: { item in try await Self.fetch(item, account: account) }))
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.start() } },
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } },
        ]
        if UIApplication.shared.applicationState == .active { start() }
    }

    func teardown() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        stop()
    }

    private func start() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        reserve.start()
    }
    private func stop() {
        reserve.stop()
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    private static func phone() -> MediaReserve.Phone {
        let device = UIDevice.current, level = device.batteryLevel, folder = FileManager.default.temporaryDirectory
        return MediaReserve.Phone(network: MediaAutoload.shared.network, busy: MediaDispatcher.shared.isBusy, battery: level < 0 ? nil : Double(level),
                                  charging: device.batteryState == .charging || device.batteryState == .full, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                  free: (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage,
                                  limit: MediaCache.shared.limit, speed: MediaDispatcher.shared.measured)
    }

    /// The address its bubble has: the file is found under it.
    nonisolated private static func address(_ object: String, preview: Bool = false, account: String) -> URL? {
        guard let url = MediaURL.file(base: PairxChatMedia.baseURL, object: object, preview: preview),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "pairx_session", value: account)]
        return components.url
    }

    nonisolated private static func fetch(_ item: MediaReserve.Item, account: String) async throws {
        guard let url = address(item.object, account: account), AttachmentURL.isEncrypted(url) else { throw URLError(.badURL) }
        let session = PairxChatMedia.session
        if item.thumbnail > 0, let preview = address(item.object, preview: true, account: account) {
            _ = try await session.data(for: AttachmentURL.authorizedRequest(preview))
        }
        guard item.video else { _ = try await session.data(for: AttachmentURL.authorizedRequest(url), keep: .photos); return }
        try await VideoStream.reserve(url, account: account)
    }
}
