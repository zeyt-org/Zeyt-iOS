import Foundation

/// «Прослушано»: a voice or round video message of someone else
/// keeps its dot until I play it; mine keeps it until someone else does. Playing marks it here at once and on the server.
/// Port of ChatStoreListened.kt.
extension ChatStore {
    public var listenedSupported: Bool { client.supports("voice_listened") || demo != nil }

    /// A message of the open chat started playing: someone else's not yet listened to is marked so.
    public func markListened(_ messageID: String) {
        guard let index = messages.firstIndex(where: { $0.id == messageID }), messages[index].listened == false,
              messages[index].sender_id != selfID, listenedSupported else { return }
        messages[index].listened = true
        notify()
        // Lost on the way, it is marked with the next play.
        Task { [weak self] in _ = try? await self?.client.request("voice_listened", ["message_id": messageID], as: EmptyPayload.self) }
    }
}
