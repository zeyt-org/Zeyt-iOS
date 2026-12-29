import Foundation
import Security

/// The chats ran through the shared core only in development builds (`PAIRX_CORE_CHAT`, `PAIRX_CORE_SHADOW`), when the design calls for native chats with only the cryptography shared. What such a
/// build left on a phone — the core's encrypted databases and their Keychain keys — goes, once, at launch and with the
/// account. Nothing of it was ever made on a phone of the App Store or TestFlight.
enum CoreChatLeftovers {
    private static let folders = ["pairx-core", "pairx-core-shadow"]
    private static let services = ["org.pairx.core-chat", "org.pairx.core-chat-shadow"]

    static func remove() {
        MediaTemporary.sweep()
        // A copy for checks has no leftovers of its own, and the app's are not its to remove.
        guard Brand.instance.isEmpty else { return }
        let support = Brand.support
        for folder in folders {
            let url = support.appendingPathComponent(folder, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
        }
        for service in services {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
        }
    }
}
