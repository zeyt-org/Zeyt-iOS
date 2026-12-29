#if canImport(ExpoModulesCore)
import ExpoModulesCore
#endif
import Combine
import SwiftUI

/// The friend list, photos and the four list changes cross this bridge. No tokens or cookies enter Swift.
@MainActor final class FriendsBridge {
    static let shared = FriendsBridge()
    private struct Pending {
        let account: String
        let continuation: CheckedContinuation<Data, Error>
        let cancel: () -> Void
        let timeout: Task<Void, Never>
    }
    private var pending: [String: Pending] = [:]
    func request(account: String, call: FriendsCall, emit: @escaping ([String: Any]) -> Void) async throws -> Data {
        let id = UUID().uuidString
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: 40_000_000_000) } catch { return }
                    self?.finish(id, result: .failure(FriendsFailure.message(Strings.Friends.noResponse)), cancel: true)
                }
                pending[id] = Pending(account: account, continuation: continuation,
                                      cancel: { emit(["id": id, "account": account, "kind": "cancel"]) }, timeout: timeout)
                var body: [String: Any] = ["id": id, "account": account, "kind": call.body == nil ? "get" : "post", "path": call.path]
                if let change = call.body { body["body"] = change }
                emit(body)
            }
        } onCancel: { Task { @MainActor in self.finish(id, result: .failure(CancellationError()), cancel: true) } }
    }
    func respond(id: String, account: String, ok: Bool, payload: String) {
        guard pending[id]?.account == account else { return }
        finish(id, result: ok ? .success(Data(payload.utf8)) : .failure(FriendsFailure.message(payload)))
    }
    private func finish(_ id: String, result: Result<Data, Error>, cancel: Bool = false) {
        guard let value = pending.removeValue(forKey: id) else { return }
        value.timeout.cancel()
        if cancel { value.cancel() }
        value.continuation.resume(with: result)
    }
}

@MainActor final class FriendsPresentation: ObservableObject {
    let store: FriendsStore
    let account: String
    @Published var dark: Bool
    let close: () -> Void
    /// Leaves the friends screen for the chat tab and then does `then` there; the native shell sets it.
    var openChat: (@escaping () -> Void) -> Void = { $0() }
    /// A code from a friend's QR link: the add sheet opens with it typed in.
    var pendingAdd: String?
    private var images: [String: (source: String, image: UIImage)] = [:]
    private var requests: AnyCancellable?
    private var photos: AnyCancellable?
    init(store: FriendsStore, account: String, dark: Bool, close: @escaping () -> Void) {
        self.store = store; self.account = account; self.dark = dark; self.close = close
        store.onChange = { [weak self] in self?.objectWillChange.send() }
        // Reloads the list whenever contacts or notes change on this or another device.
        requests = NotificationCenter.default.publisher(for: .pairxContactsChanged).receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, self.store.active, !self.store.preview, !self.store.busy else { return }
            self.store.load()
        }
        photos = NotificationCenter.default.publisher(for: .pairxAvatarsChanged).receive(on: RunLoop.main).sink { [weak self] _ in self?.objectWillChange.send() }
    }
    /// Photos arrive as data URLs; each one is decoded once.
    func image(for id: String) -> UIImage? {
        guard let source = store.avatar(for: id) else { return nil }
        if let cached = images[id], cached.source == source { return cached.image }
        guard source.hasPrefix("data:image/"), let comma = source.firstIndex(of: ","),
              let data = Data(base64Encoded: String(source[source.index(after: comma)...])), let image = UIImage(data: data) else { return nil }
        images[id] = (source, image)
        return image
    }
}

// React Native mounts this view; the native app has no Expo and composes the screen directly.
#if canImport(ExpoModulesCore)
/// The friends overlay: Swift owns the screen and its close button, the shell keeps the modal around it.
final class PairxFriendsView: ExpoView {
    let onRequest = EventDispatcher()
    let onClose = EventDispatcher()
    let onFallback = EventDispatcher()
    private struct Config: Decodable {
        let account: String
        let dark, active, preview: Bool
        let scenario: String
    }
    private var config: Config?
    private var presentation: FriendsPresentation?
    private var controller: UIHostingController<FriendsRoot>?
    required init(appContext: AppContext? = nil) { super.init(appContext: appContext) }
    func apply(_ json: String) {
        guard let next = try? JSONDecoder().decode(Config.self, from: Data(json.utf8)) else {
            // Without a session this view cannot draw its close button: the overlay goes back to React Native.
            let account = ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any])?["account"] as? String
            onFallback(["account": account ?? "", "reason": "config"]); return
        }
        if next.account != config?.account || next.preview != config?.preview {
            presentation?.store.setActive(false)
            detach(); controller?.view.removeFromSuperview()
            let account = next.account
            let store = FriendsStore(preview: next.preview, scenario: next.scenario) { [weak self] call in
                guard let self, self.config?.account == account else { throw CancellationError() }
                return try await FriendsBridge.shared.request(account: account, call: call) { [weak self] body in self?.onRequest(body) }
            }
            let model = FriendsPresentation(store: store, account: account, dark: next.dark) { [weak self] in self?.onClose(["account": account]) }
            presentation = model
            let host = UIHostingController(rootView: FriendsRoot(model: model))
            host.view.backgroundColor = .clear
            controller = host; addSubview(host.view)
        }
        config = next
        presentation?.dark = next.dark
        presentation?.store.setScenario(next.scenario)
        presentation?.store.setActive(next.active && (window != nil || controller?.parent != nil))
        attachController(); setNeedsLayout()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { attachController() }
        // A friend's full-screen profile takes this view out of the window; only an unmount ends the session.
        presentation?.store.setActive(config?.active == true && (window != nil || controller?.parent != nil))
    }
    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if superview == nil { presentation?.store.setActive(false); detach() }
    }
    override func layoutSubviews() { super.layoutSubviews(); controller?.view.frame = bounds }
    // No `dismiss` here, unlike the tab screens: inside the overlay it would close React Native's modal behind its back.
    private func detach() { controller?.willMove(toParent: nil); controller?.removeFromParent() }
    private func attachController() {
        guard window != nil, let controller, controller.parent == nil else { return }
        var responder: UIResponder? = next
        while let current = responder {
            if let parent = current as? UIViewController {
                parent.addChild(controller); controller.didMove(toParent: parent); return
            }
            responder = current.next
        }
    }
}
#endif
