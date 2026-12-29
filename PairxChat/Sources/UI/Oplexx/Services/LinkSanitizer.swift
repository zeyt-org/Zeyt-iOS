// Adapted from Oplexx Services/LinkSanitizer.swift; upstream provenance: ../../../Upstream/manifest.json
import Foundation

enum LinkSanitizer {
    /// Checks that a URL is safe for link preview fetching (no internal/private IPs).
    static func isSafe(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host?.lowercased() else {
            return false
        }

        // Block localhost and loopback
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "0.0.0.0" {
            return false
        }

        // Block private IP ranges
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 10 { return false }                              // 10.0.0.0/8
            if parts[0] == 172 && (16...31).contains(parts[1]) { return false } // 172.16.0.0/12
            if parts[0] == 192 && parts[1] == 168 { return false }          // 192.168.0.0/16
            if parts[0] == 169 && parts[1] == 254 { return false }          // 169.254.0.0/16
        }

        // Block internal service ports via known internal hostnames
        if host.hasSuffix(".local") || host.hasSuffix(".internal") {
            return false
        }

        return true
    }
}
