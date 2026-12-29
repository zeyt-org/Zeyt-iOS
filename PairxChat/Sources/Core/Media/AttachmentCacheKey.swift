import Foundation

/// Dimensions are independent of the account tag used to isolate in-memory images.
public enum AttachmentCacheKey {
    public static func dimensions(_ value: String) -> String {
        guard var components = URLComponents(string: value) else { return value }
        let items = components.queryItems?.filter { $0.name != "pairx_session" }
        components.queryItems = items?.isEmpty == true ? nil : items
        return components.string ?? value
    }
}
