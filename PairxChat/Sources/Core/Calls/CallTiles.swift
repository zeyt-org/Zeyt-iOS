import Foundation

/// Where the people of a group call stand: everyone in view with no scrolling while they fit, in one order that never
/// changes, the one who speaks larger than the rest. Only sizes change with the talk, so nobody jumps to another place.
public enum CallTiles {
    /// As many as stand in view together; more of them scroll under one large tile.
    public static let most = 6
    /// How much more of its row, and its row of the screen, the speaker's tile takes.
    static let rowGrowth: CGFloat = 1.35
    static let columnGrowth: CGFloat = 1.25

    public static func columns(_ count: Int, in size: CGSize) -> Int {
        guard count > 1 else { return 1 }
        if size.width > size.height { return count <= 3 ? count : (count + 1) / 2 }
        return count == 2 ? 1 : 2
    }

    /// A frame for each of `count` tiles in `size`; `focus` is the speaker's place in the order. An odd last tile spans its row.
    public static func frames(_ count: Int, in size: CGSize, spacing: CGFloat, focus: Int? = nil) -> [CGRect] {
        guard count > 0, size.width > 0, size.height > 0 else { return Array(repeating: .zero, count: max(count, 0)) }
        let columns = columns(count, in: size)
        let rows = (count + columns - 1) / columns
        let focus = focus.flatMap { (0..<count).contains($0) ? $0 : nil }
        let heights = share(size.height - CGFloat(rows - 1) * spacing, among: rows, focus: focus.map { $0 / columns }, growth: rowGrowth)
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for row in 0..<rows {
            let first = row * columns, inRow = min(columns, count - first)
            let here = focus.flatMap { $0 / columns == row ? $0 - first : nil }
            let widths = share(size.width - CGFloat(inRow - 1) * spacing, among: inRow, focus: here, growth: columnGrowth)
            var x: CGFloat = 0
            for width in widths {
                frames.append(CGRect(x: x, y: y, width: width, height: heights[row]))
                x += width + spacing
            }
            y += heights[row] + spacing
        }
        return frames
    }

    private static func share(_ length: CGFloat, among count: Int, focus: Int?, growth: CGFloat) -> [CGFloat] {
        let length = max(length, 0)
        guard let focus, count > 1 else { return Array(repeating: length / CGFloat(max(count, 1)), count: count) }
        let unit = length / (CGFloat(count - 1) + growth)
        return (0..<count).map { $0 == focus ? unit * growth : unit }
    }
}
