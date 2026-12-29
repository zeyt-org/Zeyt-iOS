import Foundation

/// The colour people chose for their profile and default avatar (`profile_color`): one of the
/// apps' seven, 0-6 in their order; none is the colour counted from the id.
private struct ProfileColorsReply: Decodable {
    struct Person: Decodable { let user_id: String; let color: Int }
    let colors: [Person]
}

extension ChatStore {
    /// The server keeps chosen colours; a demonstration and an older server do not.
    public var profileColorsSupported: Bool { demo == nil && connected && features.contains("profile_colors") }
    /// The colours of those among `ids` who chose one; at most 200 at a time.
    public func profileColors(_ ids: [String]) async throws -> [String: Int] {
        let reply = try await client.request("profile_colors", ["user_ids": Array(ids.prefix(200))], as: ProfileColorsReply.self)
        return Dictionary(reply.colors.map { ($0.user_id, $0.color) }, uniquingKeysWith: { _, last in last })
    }
    public func setProfileColor(_ color: Int?) async throws {
        _ = try await client.request("profile_color", color.map { ["color": $0] } ?? [:], as: EmptyPayload.self)
    }
}
