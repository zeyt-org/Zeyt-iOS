import Foundation

/// A chat picker («Переслать», «Отправить в чат») keeps the order its rows had when it opened.
/// The live list moves a chat to the top on every new message; in a picker that moved the row under the finger, and the
/// tap went to the chat that had just slid into its place.
public enum PickerOrder {
    /// `items` in the order of `frozen` (their keys as the picker opened); ones that came later go after them, in their own
    /// order; ones that are gone are left out. An empty `frozen` keeps `items` as they are.
    public static func arrange<T>(_ items: [T], frozen: [String], key: (T) -> String) -> [T] {
        guard !frozen.isEmpty else { return items }
        var rank: [String: Int] = [:]
        for (index, k) in frozen.enumerated() where rank[k] == nil { rank[k] = index }
        let indexed = items.enumerated().map { (offset: $0.offset, item: $0.element, rank: rank[key($0.element)]) }
        return indexed.sorted { a, b in
            switch (a.rank, b.rank) {
            case let (x?, y?): return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a.offset < b.offset
            }
        }.map(\.item)
    }
}
