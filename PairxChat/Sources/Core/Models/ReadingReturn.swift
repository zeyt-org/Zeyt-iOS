import Foundation

/// The way back to the place a chat was left at (`ReadingMark`). The newest messages may be shown before the page with that
/// place has come: until then the place waits, and what is shown meanwhile is not where the reader stands. It is gone to
/// once, when its message is among the rows, and forgotten as soon as the reader goes somewhere of their own.
public struct ReadingReturn: Equatable, Sendable {
    public struct Place: Equatable, Sendable {
        public let message: Int
        /// How far below the list's visible top the message stood.
        public let offset: Double
        public init(message: Int, offset: Double) { self.message = message; self.offset = offset }
    }
    public private(set) var place: Place?
    public var waits: Bool { place != nil }
    public init() {}

    /// Another chat is shown: its place, or none.
    public mutating func begin(_ place: Place?) { self.place = place }
    /// The reader scrolled, sent a message or went to another one: a page that comes later does not pull them back.
    public mutating func forget() { place = nil }

    /// The rows changed. The place to go to now, when its message is among them (`shows`); `arrived` is told once the list
    /// stands there. `settled`: the history the chat opens with has come, and a place that is not in it will not come.
    public mutating func next(settled: Bool, sent: Bool, shows: (Int) -> Bool) -> Place? {
        guard let place else { return nil }
        if sent { self.place = nil; return nil }
        if shows(place.message) { return place }
        if settled { self.place = nil }
        return nil
    }
    public mutating func arrived() { place = nil }

    /// What is kept of a chat that is left: the place still waited for rather than where the list stands meanwhile.
    public func left(at shown: Place?) -> Place? { place ?? shown }
}
