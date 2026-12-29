import Foundation

/// The model's attributes of a range, kept in the editor's text storage under `.zeytDoc`. The platform's
/// styler turns them into fonts and paragraph styles; nothing else in the storage is the model's.
public final class DocAttrsBox: NSObject {
    public let attrs: DocAttrs
    public init(_ attrs: DocAttrs) { self.attrs = attrs }
    public override func isEqual(_ object: Any?) -> Bool { (object as? DocAttrsBox)?.attrs == attrs }
    public override var hash: Int { attrs.hashValue }
}

public extension NSAttributedString.Key {
    /// `DocAttrsBox`: the model's attributes.
    static let zeytDoc = NSAttributedString.Key("org.zeyt.doc.attrs")
}

/// Runs and deltas of the model applied to an attributed string (`NSTextStorage` on both platforms): the shared half of
/// the iPhone's and the Mac's editors. Styling is the platform's (`restyle`).
public enum DocStorage {
    public static func attributed(_ runs: [DocRun]) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for run in runs { out.append(NSAttributedString(string: run.text, attributes: [.zeytDoc: DocAttrsBox(run.attrs)])) }
        return out
    }

    /// What a delta changed, for the caret and the restyling.
    public struct Applied {
        /// Ranges in the new text whose paragraphs need styling again.
        public var touched: [NSRange] = []
        /// Maps a position of the text before the delta to the text after it (for the selection and co-authors).
        public var map: (Int) -> Int = { $0 }
        /// `retain(restyled)` ranges in the new text: their attributes are read from the model once the whole batch of
        /// `takeChanges()` is applied (`Restyle`), because the model is already at the batch's end.
        public var restyled: [NSRange] = []
    }

    /// The restyled ranges of a batch, carried through each later delta of the batch and read from the model at its end.
    public struct Restyle {
        public private(set) var ranges: [NSRange] = []
        public init() {}

        /// After a delta: earlier ranges follow it, its own are added.
        public mutating func add(_ applied: Applied) {
            ranges = ranges.map { Self.carry($0, applied) } + applied.restyled
        }

        /// A range already in the storage (my own typing) whose attributes come from the model.
        public mutating func include(_ range: NSRange) { ranges.append(range) }

        /// A range of the text before a delta, in the text after it.
        public static func carry(_ range: NSRange, _ applied: Applied) -> NSRange {
            let start = applied.map(range.location)
            let end = range.length > 0 ? applied.map(NSMaxRange(range) - 1) + 1 : start
            return NSRange(location: start, length: max(0, end - start))
        }

        /// Reads the model's attributes for every range (the storage now has the model's text).
        public func apply(to storage: NSMutableAttributedString, reread: (NSRange) -> [DocRun]) {
            for range in ranges where range.length > 0 && NSMaxRange(range) <= storage.length {
                var p = range.location
                for run in reread(range) {
                    let length = (run.text as NSString).length
                    guard p + length <= storage.length else { break }
                    storage.setAttributes([.zeytDoc: DocAttrsBox(run.attrs)], range: NSRange(location: p, length: length))
                    p += length
                }
            }
        }
    }

    /// One delta with its restyled ranges read at once: right only when it is the batch's last delta.
    @discardableResult
    public static func apply(_ ops: [DocDeltaOp], to storage: NSMutableAttributedString, reread: (NSRange) -> [DocRun]) -> Applied {
        let applied = apply(ops, to: storage)
        var restyle = Restyle()
        restyle.add(applied)
        restyle.apply(to: storage, reread: reread)
        return applied
    }

    /// Applies one text delta (`DocTextChange.text`) to `storage`; restyled ranges are left to `Restyle`.
    @discardableResult
    public static func apply(_ ops: [DocDeltaOp], to storage: NSMutableAttributedString) -> Applied {
        var applied = Applied()
        var at = 0          // position in the new text
        var old = 0         // position in the old text
        var shifts: [(old: Int, delta: Int)] = []   // after an old position, positions move by delta
        var restyle: [NSRange] = []
        for op in ops {
            switch op {
            case .retain(let len, let restyled):
                if restyled { restyle.append(NSRange(location: at, length: Int(len))) }
                at += Int(len); old += Int(len)
            case .insert(let text, let attrs):
                let piece = NSAttributedString(string: text, attributes: [.zeytDoc: DocAttrsBox(attrs)])
                storage.insert(piece, at: at)
                applied.touched.append(NSRange(location: at, length: piece.length))
                shifts.append((old, piece.length))
                at += piece.length
            case .delete(let len):
                storage.deleteCharacters(in: NSRange(location: at, length: Int(len)))
                applied.touched.append(NSRange(location: at, length: 0))
                shifts.append((old, -Int(len)))
                old += Int(len)
            }
        }
        applied.restyled = restyle
        applied.touched += restyle
        applied.map = { position in
            var moved = position
            for shift in shifts {
                if shift.delta < 0 {
                    // Inside a deleted range: to its start.
                    if position > shift.old { moved += max(shift.delta, shift.old - position) }
                } else if position > shift.old {
                    // An insertion exactly at a position leaves it before the new text: my caret does not move.
                    moved += shift.delta
                }
            }
            return max(0, min(moved, storage.length))
        }
        return applied
    }

    /// The model's attributes at a position.
    public static func attrs(_ storage: NSAttributedString, at index: Int) -> DocAttrs? {
        guard index >= 0, index < storage.length else { return nil }
        return (storage.attribute(.zeytDoc, at: index, effectiveRange: nil) as? DocAttrsBox)?.attrs
    }

    /// The paragraph's kind for a position: the attribute on the `\n` that ends it.
    public static func block(_ storage: NSAttributedString, at index: Int) -> DocBlock {
        paragraphEnd(storage, at: index)?.block ?? .paragraph
    }

    /// The paragraph's alignment for a position (on its `\n`); none is left.
    public static func align(_ storage: NSAttributedString, at index: Int) -> DocAlign {
        paragraphEnd(storage, at: index)?.align ?? .left
    }

    /// The attributes of the `\n` that ends the paragraph of a position.
    public static func paragraphEnd(_ storage: NSAttributedString, at index: Int) -> DocAttrs? {
        let text = storage.string as NSString
        guard text.length > 0 else { return nil }
        let paragraph = text.paragraphRange(for: NSRange(location: min(max(0, index), text.length - 1), length: 0))
        return attrs(storage, at: NSMaxRange(paragraph) - 1)
    }

    /// Paragraph ranges touched by `ranges`, merged.
    public static func paragraphs(_ storage: NSAttributedString, around ranges: [NSRange]) -> [NSRange] {
        let text = storage.string as NSString
        guard text.length > 0 else { return [] }
        var out: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            let clamped = NSRange(location: min(range.location, text.length), length: min(range.length, text.length - min(range.location, text.length)))
            var p = text.paragraphRange(for: clamped)
            // A paragraph's look depends on its neighbours (numbering): one more on each side.
            if p.location > 0 { p = NSUnionRange(p, text.paragraphRange(for: NSRange(location: p.location - 1, length: 0))) }
            if let last = out.last, NSMaxRange(last) >= p.location { out[out.count - 1] = NSUnionRange(last, p) } else { out.append(p) }
        }
        return out
    }
}
