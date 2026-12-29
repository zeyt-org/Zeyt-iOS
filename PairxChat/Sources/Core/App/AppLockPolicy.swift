import CommonCrypto
import Foundation
import Security

/// The app's passcode: four digits kept as a salted PBKDF2 hash, asked
/// for when the app starts and when it comes back after its auto-lock time; Face ID may stand in for it. On the device
/// only. Port of AppLockPolicy.kt.
public struct LockSettings: Codable, Equatable, Sendable {
    public var hash: String
    public var salt: String
    public var iterations: Int
    public var biometric: Bool
    public var autoLockSeconds: Int

    /// The choices of «Автоблокировка», in seconds away. None is «at once»: a call or a share sheet of
    /// another app puts Pairx away for a moment and would lock it each time.
    public static var autoLock: [(seconds: Int, title: String)] { [(60, Strings.Lock.after1Min), (300, Strings.Lock.after5Min), (3600, Strings.Lock.after1Hour), (18_000, Strings.Lock.after5Hours)] }
    public static let defaultAutoLock = 60
    public static func autoLockTitle(_ seconds: Int) -> String { autoLock.first { $0.seconds == seconds }?.title ?? autoLock[0].title }
}

public enum Passcode {
    public static let length = 4
    /// About a tenth of a second on a mid phone: slow enough to guess, quick enough to type.
    public static let iterations = 60_000

    public static func valid(_ code: String) -> Bool { code.count == length && code.allSatisfy { ("0"..."9").contains($0) } }

    public static func newSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    public static func hash(_ code: String, salt: Data, iterations: Int) -> Data {
        var derived = [UInt8](repeating: 0, count: 32)
        let password = Array(code.utf8).map { Int8(bitPattern: $0) }
        let saltBytes = [UInt8](salt)
        _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.count, saltBytes, saltBytes.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &derived, derived.count)
        return Data(derived)
    }

    /// New settings for `code`, keeping the other choices.
    public static func settings(_ code: String, biometric: Bool, autoLockSeconds: Int, salt: Data = newSalt()) -> LockSettings {
        LockSettings(hash: hex(hash(code, salt: salt, iterations: iterations)), salt: hex(salt), iterations: iterations, biometric: biometric, autoLockSeconds: autoLockSeconds)
    }

    /// In constant time: how much of the code matched never shows in how long it took.
    public static func matches(_ code: String, _ settings: LockSettings) -> Bool {
        guard valid(code), settings.iterations > 0, let salt = unhex(settings.salt), let expected = unhex(settings.hash) else { return false }
        let actual = hash(code, salt: salt, iterations: settings.iterations)
        guard actual.count == expected.count else { return false }
        return zip(actual, expected).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    public static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    public static func unhex(_ text: String) -> Data? {
        guard !text.isEmpty, text.count % 2 == 0, text.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return nil }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            bytes.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return Data(bytes)
    }
}

public enum LockPolicy {
    /// Wrong codes allowed before the wait begins.
    public static let freeTries = 5
    private static let firstWait: TimeInterval = 30
    private static let longestWait: TimeInterval = 600

    /// Coming back after `away` seconds asks for the code once the auto-lock time has passed.
    public static func locksAfter(_ away: TimeInterval, autoLockSeconds: Int) -> Bool { away >= TimeInterval(autoLockSeconds) }

    /// After the fifth wrong code in a row: 30 s, then twice as long each time, at most 10 minutes.
    public static func waitAfter(_ failures: Int) -> TimeInterval {
        failures < freeTries ? 0 : min(longestWait, firstWait * pow(2, Double(min(failures - freeTries, 10))))
    }

    /// When a wait saved as `until` (the device's time since it started) ends. A restart resets that clock, so a saved end
    /// too far ahead belongs to before it: the wait starts over from now instead of being skipped.
    public static func waitEnds(_ until: TimeInterval, now: TimeInterval, failures: Int) -> TimeInterval {
        until - now > waitAfter(failures) ? now + waitAfter(failures) : until
    }

    /// «Попробуйте через 30 с», «через 2 мин».
    public static func waitText(_ seconds: TimeInterval) -> String {
        let left = Int(seconds.rounded(.up))
        return left < 60 ? Strings.Lock.tryInSeconds(left) : Strings.Lock.tryInMinutes((left + 59) / 60)
    }
}
