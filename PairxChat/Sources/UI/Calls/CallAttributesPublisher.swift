#if canImport(LiveKit)
import Foundation
import LiveKit
import os

/// Sends the call's participant attributes until the room has them: the frame keys travel by them (CallStore), so a set that did not
/// go out leaves the other side without my key and the call on «Соединение…». Four tries in about two seconds were not enough: an
/// iPhone that came into the room while its connection was still settling never published its keys, and a Samsung waited for them
/// for the whole call. Now the latest set is sent again, a little longer apart each time, for up to about a minute, and
/// a newer set given meanwhile replaces the one being retried. Failures go to the system log (category `CallKeys`), no key material.
/// One per room. Shared by the iPhone and the Mac.
@MainActor final class CallAttributesPublisher {
    nonisolated private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Zeyt", category: "CallKeys")
    private let room: Room
    private var latest: [String: String]?
    private var running = false

    init(room: Room) { self.room = room }

    /// A line about the room's key-related events in the same log (identity tails and attribute names only).
    nonisolated static func trace(_ line: String) { log.notice("\(line, privacy: .public)") }

    /// Gives the room `attributes` and returns at once: CallStore sends its sets one at a time, latest first, and a set retried here
    /// must not hold the next one back — the newest replaces it and goes out at the next turn of the one loop sending them.
    /// `current` tells whether the call is still in this room.
    func publish(_ attributes: [String: String], while current: @escaping @MainActor () -> Bool) {
        latest = attributes
        guard !running else { return }
        running = true
        Task { @MainActor [weak self] in await self?.send(while: current) }
    }

    private func send(while current: @MainActor () -> Bool) async {
        // Cleared with the last look at `latest`, no suspension between: a set given after it starts a loop of its own.
        defer { running = false }
        var attempt = 0
        var delay: UInt64 = 300_000_000
        while let next = latest, current() {
            do {
                try await room.localParticipant.set(attributes: next)
                if attempt > 0 { Self.log.notice("атрибуты ушли с попытки \(attempt + 1)") }
                // Sent: done, unless a newer set came while it was on its way.
                if latest == next { latest = nil }
                attempt = 0
                delay = 300_000_000
            } catch {
                attempt += 1
                Self.log.notice("атрибуты не ушли, попытка \(attempt): \(String(describing: error), privacy: .public)")
                guard attempt < 40 else { latest = nil; return }
                try? await Task.sleep(nanoseconds: delay)
                delay = min(delay * 2, 2_000_000_000)
            }
        }
    }
}
#endif
