import UIKit
import Combine

/// The colours people chose for their profile and default avatar (`profile_colors`), as
/// indices into UIAvatarView's seven. Every surface takes its colour through `UIAvatarView.paletteIndex`, which asks
/// here first. A person's id seen on screen is asked for with others a moment later, once a launch, and an answer
/// that changes something redraws the list and the profile. Kept per account, cleared on sign-out.
final class AvatarColors: ObservableObject, @unchecked Sendable {
    static let shared = AvatarColors()
    static let changed = Notification.Name("PairxAvatarColorsChanged")
    /// Bumped on every change, for SwiftUI views that draw a colour.
    @Published private(set) var version = 0
    private let lock = NSLock()
    private var chosen: [Int: Int] = [:]
    private var asked: Set<Int> = []
    private var waiting: Set<Int> = []
    private var scheduled = false
    private var owner: String?
    private static let prefix = "pairx.avatarColors.v1."

    func index(_ seed: Int) -> Int? { lock.withLock { chosen[seed] } }

    /// A person's (or a chat's) id drawn somewhere: asked for in the next batch unless asked this launch.
    func want(_ seed: Int) {
        guard seed > 0 else { return }
        let start: Bool = lock.withLock {
            guard asked.insert(seed).inserted else { return false }
            waiting.insert(seed)
            guard !scheduled else { return false }
            scheduled = true
            return true
        }
        if start { DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Task { @MainActor in await self.flush() } } }
    }

    @MainActor private func flush() async {
        let ids: [Int] = lock.withLock { scheduled = false; defer { waiting.removeAll() }; return Array(waiting) }
        guard !ids.isEmpty else { return }
        guard let store = ChatRuntime.shared.session?.store, store.profileColorsSupported else {
            // Not connected yet, or nothing to ask: these are asked again when next drawn.
            lock.withLock { asked.subtract(ids) }
            return
        }
        adopt(store.selfID)
        for start in stride(from: 0, to: ids.count, by: 200) {
            let part = Array(ids[start..<min(start + 200, ids.count)])
            do {
                let found = try await store.profileColors(part.map(String.init))
                let next = part.map { ($0, found[String($0)].flatMap { (0..<UIAvatarView.paletteCount).contains($0) ? $0 : nil }) }
                apply(next)
            } catch {
                lock.withLock { asked.subtract(part) }
            }
        }
    }

    /// My own choice, shown at once and sent; the previous one comes back if the server refuses it.
    @MainActor func setMine(_ color: Int?) async -> Bool {
        guard let store = ChatRuntime.shared.session?.store, let me = Int(store.selfID) else { return false }
        adopt(store.selfID)
        let before = index(me)
        apply([(me, color)])
        // The demonstration keeps it on this device only.
        guard store.demo == nil else { return true }
        guard store.profileColorsSupported else { apply([(me, before)]); return false }
        do { try await store.setProfileColor(color); return true }
        catch { apply([(me, before)]); return false }
    }

    /// Signed out: no account's colours stay on the device.
    func forget() {
        lock.withLock { chosen = [:]; asked = []; waiting = []; owner = nil }
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(Self.prefix) { UserDefaults.standard.removeObject(forKey: key) }
        DispatchQueue.main.async { self.version += 1 }
    }

    /// Another account's store: its colours from the last launch until they are asked again.
    private func adopt(_ account: String?) {
        guard let account else { return }
        let changed: Bool = lock.withLock {
            guard owner != account else { return false }
            owner = account; asked = []
            let saved = UserDefaults.standard.dictionary(forKey: Self.prefix + account) as? [String: Int] ?? [:]
            chosen = Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in Int(key).map { ($0, value) } })
            return true
        }
        if changed { announce() }
    }

    private func apply(_ values: [(Int, Int?)]) {
        let result: (changed: Bool, owner: String?, saved: [String: Int]) = lock.withLock {
            var changed = false
            for (seed, color) in values where chosen[seed] != color { chosen[seed] = color; changed = true }
            return (changed, owner, Dictionary(uniqueKeysWithValues: chosen.map { (String($0.key), $0.value) }))
        }
        guard result.changed else { return }
        if let owner = result.owner { UserDefaults.standard.set(result.saved, forKey: Self.prefix + owner) }
        announce()
    }
    private func announce() {
        DispatchQueue.main.async {
            self.version += 1
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }
}
