import Foundation

/// Two photos and one video are made ready at a time, whatever sends they are of: a video takes the phone's one encoder and
/// most of its memory. First come, first served, each kind in its own line.
@MainActor public final class MakingTurns {
    nonisolated static let photos = 2, videos = 1
    private var line: [(id: UUID, video: Bool)] = []
    private var going = (photos: 0, videos: 0)
    public nonisolated init() {}

    /// Waits for a place and does `work` in it; cancelled, it leaves the line.
    public func take<Made>(video: Bool, _ work: @MainActor () async throws -> Made) async throws -> Made {
        let mine = UUID()
        line.append((mine, video))
        defer { line.removeAll { $0.id == mine } }
        while line.first(where: { $0.video == video })?.id != mine || (video ? going.videos >= Self.videos : going.photos >= Self.photos) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try Task.checkCancellation()
        line.removeAll { $0.id == mine }
        if video { going.videos += 1 } else { going.photos += 1 }
        defer { if video { going.videos -= 1 } else { going.photos -= 1 } }
        return try await work()
    }
}
