import Foundation

/// A person's public profile details (`GET/POST account/profile`): the day they joined
/// and the description they wrote. Only the UTC calendar day is public, the same in every time zone.
public struct ProfileDetails: Equatable, Sendable {
    public let registrationDay: Int64
    public let description: String

    public static let path = "/account/profile"
    public static let maxDescriptionLength = 160
    public static let demo = ProfileDetails(registrationDay: 20_750, description: "")
    private static let secondsPerDay: Int64 = 86_400

    public init(registrationDay: Int64, description: String) {
        self.registrationDay = registrationDay
        self.description = description
    }

    /// Someone else's details: the same request with their account.
    public static func path(account: String) -> String {
        // Every character but letters and digits escaped: `URLComponents` leaves «&» and «+» in a query as they are.
        path + "?account=" + (account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    }

    public static func decode(_ data: Data) throws -> ProfileDetails {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw DecodeError() }
        return try decode(object)
    }

    public static func decode(_ object: [String: Any]) throws -> ProfileDetails {
        guard let day = (object["registration_day"] as? NSNumber)?.int64Value, day >= 0, day <= Int64.max / secondsPerDay,
              let description = object["description"] as? String else { throw DecodeError() }
        return ProfileDetails(registrationDay: day, description: description)
    }

    /// The day they joined in the app's language, «3 дек. 2026 г.».
    public func registrationDate() -> String {
        let format = DateFormatter()
        format.locale = AppLanguage.locale
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateStyle = .medium
        format.timeStyle = .none
        return format.string(from: Date(timeIntervalSince1970: TimeInterval(registrationDay * Self.secondsPerDay)))
    }

    /// What the server takes: at most 160 characters, counted in Unicode scalars as the server counts them.
    public static func fits(_ description: String) -> Bool { description.unicodeScalars.count <= maxDescriptionLength }

    public struct DecodeError: Error {}
}
