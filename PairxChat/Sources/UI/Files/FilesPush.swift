import FileProvider
import Foundation
import PushKit

/// Instant news of «Файлы»: when the server says
/// `push_apns_fileprovider`, a PushKit token of the File Provider type goes to it over the chat's socket with this app's
/// bundle, the domain and the session of the extension, so that its own changes do not wake it. A push wakes the system,
/// which asks the extension's working set by itself: nothing here handles one. The app registers on every chat session
/// and when the token changes, and takes the token back when «Файлы» go off here. Until the server has the token, the
/// news come as before (FilesSync).
@MainActor final class FilesPush: NSObject {
    static let shared = FilesPush()
    private var registry: PKPushRegistry?
    private var token: String?
    /// The token the server took, and for which chat session: a new session (another account, signed in again) registers
    /// it for itself.
    private var registered: (token: String, session: ObjectIdentifier)?
    private var watching: Task<Void, Never>?
    /// The extension's session (the `sid` of its first access token), kept when «Файлы» turn on (FilesSetup.enable).
    private nonisolated static let sessionKey = "zeyt.files.session.v1"
    /// The token the server last took: taken back once «Файлы» are off, even if the socket was down when they went.
    private nonisolated static let takenKey = "zeyt.files.push.v1"

    /// At launch: PushKit hands the token whenever it likes, and the socket comes up on its own time.
    func start() {
        guard registry == nil else { return }
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.fileProvider]
        self.registry = registry
        watching = Task { [weak self] in
            var seen = -1
            while !Task.isCancelled {
                if let self, let session = ChatRuntime.shared.session, !session.config.preview {
                    let client = session.store.client
                    // Each socket that comes up offers what the server has not taken yet.
                    if client.isConnected, client.socketID != seen {
                        seen = client.socketID
                        if FilesShared.config() == nil { await self.takeBack(session) } else { await self.register(session) }
                    }
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    /// «Файлы» just turned on: the token goes now, not with the next socket.
    func enabled() {
        registered = nil
        if let session = ChatRuntime.shared.session, !session.config.preview { Task { await register(session) } }
    }

    /// «Файлы» go off here: the server stops waking a domain that is gone. If the socket is down now, the next one does it.
    func disabled() async {
        registered = nil
        guard let session = ChatRuntime.shared.session, !session.config.preview else { return }
        await takeBack(session)
    }

    private func takeBack(_ session: ChatSession) async {
        guard let taken = UserDefaults.standard.string(forKey: Self.takenKey), session.store.client.isConnected else { return }
        guard (try? await session.store.client.request("unregister_push", ["token": taken], as: EmptyPayload.self)) != nil else { return }
        UserDefaults.standard.removeObject(forKey: Self.takenKey)
    }

    nonisolated static func keep(session: String?) {
        if let session { UserDefaults.standard.set(session, forKey: sessionKey) } else { UserDefaults.standard.removeObject(forKey: sessionKey) }
    }

    /// The `sid` claim of an access token (a JWT): which session it belongs to.
    nonisolated static func session(ofAccess token: String?) -> String? {
        guard let payload = token?.split(separator: ".").dropFirst().first else { return nil }
        var text = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text), let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return claims["sid"] as? String
    }

    private func register(_ session: ChatSession) async {
        guard let token, FilesShared.config() != nil else { return }
        let id = ObjectIdentifier(session)
        if let registered, registered.token == token, registered.session == id { return }
        let client = session.store.client
        guard client.supports("push_apns_fileprovider"), let bundle = Bundle.main.bundleIdentifier else { return }
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"
        #endif
        var params: [String: Any] = ["platform": "apns_fileprovider", "token": token, "environment": environment, "bundle": bundle,
                                     "domain": FilesShared.domain.identifier.rawValue]
        // Without it the extension is also woken by its own changes: wasteful, not wrong.
        if let files = UserDefaults.standard.string(forKey: Self.sessionKey) { params["files_session"] = files }
        guard (try? await client.request("register_push", params, as: EmptyPayload.self)) != nil,
              ChatRuntime.shared.session === session else { return }
        registered = (token, id)
        UserDefaults.standard.set(token, forKey: Self.takenKey)
    }
}

extension FilesPush: PKPushRegistryDelegate {
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        let token = credentials.token.map { String(format: "%02x", $0) }.joined()
        MainActor.assumeIsolated {
            guard self.token != token else { return }
            self.token = token
            registered = nil
            if let session = ChatRuntime.shared.session, !session.config.preview { Task { await register(session) } }
        }
    }

    nonisolated func pushRegistryDidInvalidatePushToken(_ registry: PKPushRegistry, for type: PKPushType) {
        MainActor.assumeIsolated { token = nil; registered = nil }
    }

    /// The system wakes the extension's working set itself; there is nothing more to do with the push.
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType,
                                  completion: @escaping () -> Void) {
        completion()
    }
}
