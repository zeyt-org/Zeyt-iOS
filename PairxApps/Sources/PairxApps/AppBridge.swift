import Foundation

/// A failed bridge call; `code` is one of the codes of.
public struct AppBridgeError: Error, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(_ code: String, _ message: String = "") {
        self.code = SandboxPolicy.knownErrorCodes.contains(code) ? code : "internal"
        self.message = message
    }

    public static let unsupported = AppBridgeError("unsupported")
    public static let forbidden = AppBridgeError("forbidden")
    public static let tooLarge = AppBridgeError("too_large")
}

/// What Pairx answers to the app. Calls arrive on the main actor, already checked: main frame, own origin, valid shape.
@MainActor public protocol AppBridgeHandler: AnyObject {
    /// Methods this handler answers; `app.supports` reports them.
    var methods: Set<String> { get }
    /// The result must be JSON-compatible (dictionaries, arrays, strings, numbers, booleans, NSNull).
    func handle(method: String, params: [String: Any], sandbox: AppSandbox) async throws -> Any?
}

/// One call from the page: `{"pairx":1,"id":7,"method":"storage.append","params":{…}}`.
struct BridgeRequest {
    static let maxBytes = 64 * 1024
    /// localStorage is saved in one call with all its items, up to 256 KiB as the page counts them (pairx-bridge.js);
    /// JSONSerialization escapes `/`, so here the same call may count up to twice that. The service keeps the 256 KiB.
    static let privateSetMaxBytes = 2 * 256 * 1024 + 1024
    let id: Int
    let method: String
    let params: [String: Any]

    /// nil when the body is not a call at all (then there is no id to answer).
    static func parse(_ body: Any) -> Result<BridgeRequest, AppBridgeError>? {
        guard let object = body as? [String: Any], let id = (object["id"] as? NSNumber)?.intValue, id > 0 else { return nil }
        guard (object["pairx"] as? NSNumber)?.intValue == 1, let method = object["method"] as? String,
              method.count <= 64, method.range(of: #"^[a-z][a-zA-Z0-9_]*(\.[a-z][a-zA-Z0-9_]*)+$"#, options: .regularExpression) != nil
        else { return .failure(.unsupported) }
        let params = object["params"] ?? [String: Any]()
        guard let dictionary = params as? [String: Any], JSONSerialization.isValidJSONObject(dictionary) else {
            return .failure(AppBridgeError("unsupported", "params is not an object"))
        }
        let limit = method == "storage.private.set" ? privateSetMaxBytes : maxBytes
        guard let size = try? JSONSerialization.data(withJSONObject: dictionary).count, size <= limit else {
            return .failure(.tooLarge)
        }
        return .success(BridgeRequest(id: id, method: method, params: dictionary))
    }

    static func reply(id: Int, result: Any?) -> [String: Any] {
        let value = result ?? NSNull()
        return ["id": id, "result": JSONSerialization.isValidJSONObject(["v": value]) ? value : NSNull()]
    }

    static func reply(id: Int, error: AppBridgeError) -> [String: Any] {
        ["id": id, "error": ["code": error.code, "message": error.message]]
    }
}
