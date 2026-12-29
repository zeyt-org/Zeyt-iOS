import Foundation

/// What waits 7 days before it takes effect: a new
/// account key asked for without a confirmed device, an email changed without a code from the old address. Every device
/// of the account shows it, and a confirmed one, or the session that asked, can stop it.
struct PendingAction: Equatable, Sendable, Identifiable, Codable {
    enum Kind: String, Sendable, Codable { case email, accountKey = "account_key", backup }
    let id: String
    let kind: Kind
    let endsAt: Date
    /// The address the account would move to.
    var email: String?
    /// This session asked for it.
    var mine = false

    /// When it takes effect, as the rows show it.
    var untilText: String {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.locale; formatter.dateStyle = .long; formatter.timeStyle = .short
        return formatter.string(from: endsAt)
    }
    var title: String {
        switch kind {
        case .email: Strings.Pending.email(email ?? "")
        case .accountKey: Strings.Pending.accountKey
        case .backup: Strings.Pending.backup
        }
    }

    /// The rows of `GET /account/pending`. Kinds this build does not know are left out; a broken row breaks the answer.
    static func list(_ object: [String: Any]) throws -> [PendingAction] {
        guard let rows = object["pending"] as? [[String: Any]] else { throw KeysAPI.bad }
        return try rows.compactMap { row in
            guard let kind = row["kind"] as? String else { throw KeysAPI.bad }
            guard let known = Kind(rawValue: kind) else { return nil }
            guard let action = one(row, kind: known) else { throw KeysAPI.bad }
            return action
        }
    }
    /// A wait in an answer (`{id, kind, ends_at}`).
    static func one(_ row: [String: Any]?, kind: Kind? = nil) -> PendingAction? {
        guard let row, let id = row["id"] as? String, !id.isEmpty,
              let kind = kind ?? (row["kind"] as? String).flatMap(Kind.init(rawValue:)),
              let ends = row["ends_at"] as? NSNumber else { return nil }
        return PendingAction(id: id, kind: kind, endsAt: Date(timeIntervalSince1970: ends.doubleValue),
                             email: row["email"] as? String, mine: row["mine"] as? Bool ?? false)
    }
}

/// The account's waits as `GET /account/pending` lists them; the profile shows them with «Отменить».
@MainActor final class PendingStore {
    typealias Request = @MainActor (String, Data?) async throws -> Data
    var onChange: (() -> Void)?
    private(set) var actions: [PendingAction] = []
    private(set) var busy: String?
    private(set) var notice: String?
    private let request: Request
    private let preview: Bool
    private var generation = 0

    init(preview: Bool, request: @escaping Request) { self.preview = preview; self.request = request }

    /// A failure keeps what is shown.
    func load() {
        guard !preview else { return }
        let token = generation
        Task { [weak self] in
            guard let self else { return }
            guard let data = try? await self.request("/account/pending", nil), self.generation == token,
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let actions = try? PendingAction.list(object) else { return }
            if actions != self.actions { self.actions = actions; self.onChange?() }
        }
    }
    /// A confirmed device or the session that asked; the service says why when it is neither.
    func cancel(_ id: String) async -> Bool {
        guard busy == nil, !preview else { return false }
        busy = id; notice = nil; onChange?()
        let token = generation
        defer { if generation == token { busy = nil; onChange?() } }
        do {
            _ = try await request("/account/pending/cancel", try JSONSerialization.data(withJSONObject: ["id": id]))
            guard generation == token else { return false }
            actions.removeAll { $0.id == id }
            return true
        } catch {
            guard generation == token else { return false }
            notice = (error as? ApiError)?.message ?? Strings.Moderation.actionFailed
            return false
        }
    }
    /// The service said a wait began, ended or was stopped.
    func noteChanged() { load() }
    func teardown() { generation += 1; actions = []; busy = nil; notice = nil }
}
