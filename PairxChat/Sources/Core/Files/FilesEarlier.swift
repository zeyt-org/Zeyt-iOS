import Foundation

/// What the system keeps of «Файлы» past the app: the place in the Files app (the File Provider domain) and the extension's
/// state in the group's folder. The app's side of it, for FilesEarlier (UI/Files/FilesSetup.swift gives the real one).
protocol FilesPlaceSystem: Sendable {
    /// The place is registered with the system (any state: allowed or not, as a reinstall leaves it).
    func placeExists() async -> Bool
    /// Copies the place's files that never reached the storage into `unsent`; nil when the place did not answer in time.
    func rescueUnsent(into unsent: FilesUnsent) async -> Int?
    func removePlace() async
    func addPlace() async throws
    /// The extension's state (FilesShared.space), nil when the group's folder cannot be reached.
    var space: URL? { get }
}

/// Turning «Файлы» on over what an earlier install or turn-on left (a reinstall keeps the keychain and the system's
/// place, and its database is sealed with a key this one does not have). The order is the point: the earlier place's
/// unsent files are kept for the person, the place removed and the old state moved aside — all before this turn-on's
/// keys are written and its place registered, never waiting for the extension, which a place not allowed in the Files
/// app never starts (the Docs stand 12, simulator B).
enum FilesEarlier {
    /// The marker of this install's own turn-on, in the app's own defaults: they go with the app, the keychain does not.
    static let markerKey = "zeyt.files.turned-on.v1"

    /// What every launch of a signed-in app has written to its own defaults (b3ea419af, AppSession) —
    /// before «Файлы» came to the iPhone (02.12, 0246fab11), and «Файлы» are turned on only from a signed-in app, which
    /// writes it first. The app's defaults go with the app; an update keeps them.
    static let launchTraces = ["pairx.launch.signed-in.v1"]

    /// Keys in the keychain without this install's marker. With traces of earlier launches in the app's own defaults it
    /// is an update from a build before the marker: the marker is written and nothing changes. With none — the first
    /// launch after an install — the keys are an earlier install's, and «Файлы» are not on here. Read before the launch
    /// writes anything (the app delegate's first line).
    static func leftByEarlierInstall(hasConfig: Bool, defaults: UserDefaults) -> Bool {
        guard hasConfig, !defaults.bool(forKey: markerKey) else { return false }
        if launchTraces.contains(where: { defaults.object(forKey: $0) != nil }) {
            defaults.set(true, forKey: markerKey)
            return false
        }
        return true
    }

    /// What was done, for the journal (no paths, no keys).
    struct Report: Equatable {
        var kept = 0
        var placeAnswered = true
        var removed = false
        var setAside = false
    }

    /// The earlier place and state out of the way. Safe to call when nothing is there.
    static func setAside(system: FilesPlaceSystem, unsent: FilesUnsent, now: Date = Date()) async -> Report {
        var report = Report()
        if await system.placeExists() {
            if let kept = await system.rescueUnsent(into: unsent) { report.kept = kept } else { report.placeAnswered = false }
            await system.removePlace()
            report.removed = true
        }
        if let space = system.space { report.setAside = (try? FilesUnsent.setAside(space: space, now: now)) != nil }
        return report
    }

    /// The whole turn-on: the earlier one set aside, then this one's keys written (`write`, false when the keychain
    /// refused), then its place registered, and the marker set last — only a place really added marks this install.
    /// A place the system refuses takes the keys back (`undo`: they go, the session made for them ends), as on the Mac:
    /// left, they turned «Файлы» half on, and «Включить» again overwrote a live session's secret.
    static func turnOn(system: FilesPlaceSystem, unsent: FilesUnsent, defaults: UserDefaults,
                       write: () async throws -> Bool, undo: () async -> Void = {}) async throws -> Report {
        let report = await setAside(system: system, unsent: unsent)
        guard try await write() else { return report }
        do { try await system.addPlace() } catch { await undo(); throw error }
        defaults.set(true, forKey: markerKey)
        return report
    }
}
