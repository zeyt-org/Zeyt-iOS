import Foundation

/// Who may talk to the «Файлы» extension's service (FilesService.swift): Zeyt's own app only — signed by its team, with
/// its own bundle identifier — never another process that reaches the service (the epochs' keys
/// of every document pass here). The system checks the caller's code signature on every message of the connection.
enum FilesCallers {
    /// Zeyt's team (macos/project.yml, project.yml `DEVELOPMENT_TEAM`).
    static let team = "XXXXXXXXXX"

    /// The app an extension belongs to: its own identifier without `.files` (`org.zeyt.mac.files` → `org.zeyt.mac`,
    /// `org.zeyt.mac.dev.files` → `org.zeyt.mac.dev`, `org.example.zeyt.files` → `org.example.zeyt`).
    static func app(ofExtension identifier: String) -> String {
        identifier.hasSuffix(".files") ? String(identifier.dropLast(".files".count)) : identifier
    }

    /// The code signing requirement of Zeyt's app: Apple's chain (App Store, Developer ID or development), its team, its
    /// identifier.
    static func requirement(app: String, team: String = team) -> String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(app)\""
    }

    /// Binds a connection to Zeyt's app where the system can check it (macOS 13): a message from any other process then
    /// fails. Whether it is bound; an unbound one gets no keys. iOS has no `setCodeSigningRequirement` at all (the SDK marks
    /// it unavailable): there the iPhone's gate with a shared secret decides, until then no keys.
    static func bind(_ connection: NSXPCConnection, app: String) -> Bool {
        #if os(macOS)
        if #available(macOS 13.0, *) {
            connection.setCodeSigningRequirement(requirement(app: app))
            return true
        }
        #endif
        return false
    }
}
