import Foundation

/// How far a big file is on its way up or down, for the words in its bubble: the bytes gone, the time left by the speed
/// of the last ten seconds, and whether it stands still. The speed of the whole transfer would be wrong for minutes after
/// a change of network, the speed of the last second jumps. The same on Android (TransferMeter.kt).
public struct TransferMeter: Sendable {
    public enum State: Sendable {
        /// Nothing has gone yet: the file is being encrypted.
        case preparing
        case moving
        /// Nothing moves: it goes on by itself once there is a network.
        case waiting
    }
    public struct Reading: Equatable, Sendable {
        public var state: State
        public var done: Int64
        public var total: Int64
        /// Nil while the speed is not known.
        public var secondsLeft: Int?
    }

    /// From this size on a transfer says how much is left; a smaller one is over before it is read.
    public static let fromBytes: Int64 = 2 * 1024 * 1024
    static let window: TimeInterval = 10
    static let measured: TimeInterval = 2
    /// Without a byte for this long it stands still. The phone's buffers empty more slowly than they fill, so not at once.
    static let still: TimeInterval = 15
    /// All of it gone but for the last answer: neither standing still nor a time to tell.
    private static let nearly = 0.995

    public let total: Int64
    private var samples: [(at: TimeInterval, bytes: Int64)] = []
    private var paused = false
    private var share = 0.0

    /// Nil for a file too small to speak of.
    public init?(total: Int64) {
        guard total >= Self.fromBytes else { return nil }
        self.total = total
    }

    public static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// The share gone so far. The first one of an attempt is where it starts from, not something that went just now.
    public mutating func moved(to value: Double, at: TimeInterval = now) {
        share = min(1, max(0, value))
        let bytes = Int64(share * Double(total))
        // Begun again, or after a stop: the time that stood still is no part of the speed.
        if paused || samples.last.map({ bytes < $0.bytes || at - $0.at > Self.still }) ?? true { samples.removeAll() }
        paused = false
        if samples.last?.bytes != bytes { samples.append((at, bytes)) }
        // One older than the window stays, to measure from.
        while samples.count > 2, at - samples[1].at >= Self.window { samples.removeFirst() }
    }

    /// The attempt broke off; the next one begins by itself.
    public mutating func pause() { paused = true }

    public func reading(at: TimeInterval = now) -> Reading {
        let done = Int64(share * Double(total))
        guard let first = samples.first, let last = samples.last else {
            return Reading(state: paused && share > 0 ? .waiting : .preparing, done: done, total: total)
        }
        if paused || (at - last.at > Self.still && share < Self.nearly) { return Reading(state: .waiting, done: done, total: total) }
        let span = at - first.at, gone = last.bytes - first.bytes, left = total - done
        guard span >= Self.measured, gone > 0, left > 0, share < Self.nearly else { return Reading(state: .moving, done: done, total: total) }
        return Reading(state: .moving, done: done, total: total, secondsLeft: Int(min(Double(Int32.max), (Double(left) * span / Double(gone)).rounded(.up))))
    }
}

/// The words of a transfer: «48,2 МБ из 245 МБ · осталось 3 мин».
public enum TransferText {
    public static func line(_ reading: TransferMeter.Reading) -> String {
        let done = size(reading.done), total = size(reading.total)
        switch reading.state {
        case .preparing: return Strings.Bubble.transferPreparing
        case .waiting: return Strings.Bubble.transferWaiting(done, total)
        case .moving: return reading.secondsLeft.map { Strings.Bubble.transferLeft(done, total, time($0)) } ?? Strings.Bubble.transferOf(done, total)
        }
    }
    /// The whole line, then shorter ones for a narrow bubble: the sizes go first, then the share, which the ring shows too;
    /// the time left stays longest.
    static func lines(_ reading: TransferMeter.Reading) -> [String] {
        let share = share(reading)
        switch reading.state {
        case .preparing: return [line(reading)]
        case .waiting: return [line(reading), Strings.Bubble.transferWaitingShare(share), Strings.Bubble.transferWaitingAlone, share]
        case .moving:
            guard let left = reading.secondsLeft.map(time) else { return [line(reading), share, share, share] }
            return [line(reading), Strings.Bubble.transferLeftShare(share, left), Strings.Bubble.transferTimeLeft(left), share]
        }
    }
    /// The fullest line for the place. It goes by the longest one a file of this size shows, not by the one of this
    /// moment: the kind of line does not change as the numbers do.
    public static func fitting(_ reading: TransferMeter.Reading, _ fits: (String) -> Bool) -> String {
        let lines = lines(reading)
        guard lines.count > 1 else { return lines[0] }
        let from = level(total: reading.total, fits)
        return lines[from...].first(where: fits) ?? lines[lines.count - 1]
    }
    /// The longest line `fitting` shows for a file of this size, for a place that must not change with it.
    public static func longest(total: Int64, _ fits: (String) -> Bool = { _ in true }) -> String { widest(total: total, level: level(total: total, fits)) }
    private static func level(total: Int64, _ fits: (String) -> Bool) -> Int { (0..<3).first { fits(widest(total: total, level: $0)) } ?? 3 }
    private static func widest(total: Int64, level: Int) -> String {
        let done = Int64(Double(total) * 0.888)
        let left = lines(.init(state: .moving, done: done, total: total, secondsLeft: 59 * 60))[level], waiting = lines(.init(state: .waiting, done: done, total: total))[level]
        return left.count > waiting.count ? left : waiting
    }
    /// Rounded down: never «100 %» with some of it still to go.
    private static func share(_ reading: TransferMeter.Reading) -> String {
        let percent = reading.total > 0 ? min(100, max(0, reading.done * 100 / reading.total)) : 0
        return (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale(AppLanguage.locale))
    }
    static func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(AppLanguage.locale)) }
    /// Whole minutes from a minute on, steps of five seconds below it: a number that changes every second is not read.
    static func time(_ seconds: Int) -> String {
        let shown: Int
        switch seconds {
        case 3600...: shown = (seconds + 299) / 300 * 300
        case 60...: shown = (seconds + 59) / 60 * 60
        default: shown = max(5, (seconds + 4) / 5 * 5)
        }
        let units: Set<Duration.UnitsFormatStyle.Unit> = shown >= 3600 ? [.hours, .minutes] : shown >= 60 ? [.minutes] : [.seconds]
        return Duration.seconds(shown).formatted(.units(allowed: units, width: .abbreviated).locale(AppLanguage.locale))
    }
}
