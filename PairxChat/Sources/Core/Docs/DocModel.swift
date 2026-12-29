@_exported import ZeytDocs
import Foundation

// Zeyt Docs: the document model as the platforms see it. The types are
// ZeytDocs' — what UniFFI generates from isomorph/crates/docs/src/model.rs (DocText, DocRun, DocAttrs, DocBlock…); they
// are exported to every file of the app from here. What is added here: `DocTextModel`, the part of `DocText` an editor
// uses, so the demonstration's `DocTextStub` stands in for it; and a few conveniences over the generated types, whose
// own initialisers take every field. Positions are UTF-16 units.

/// `DocText` of the design notes, the part an editor uses. The network part (`acceptUpdate`, `takeOutgoing`, `state`,
/// `verify`, `.docx`) is reached through the document's source, not the editor.
public protocol DocTextModel: AnyObject {
    func lengthUtf16() -> UInt32
    func runs() -> [DocRun]
    func runsIn(from: UInt32, to: UInt32) throws -> [DocRun]
    func plainText() -> String
    func blockAt(pos: UInt32) throws -> DocBlock
    func table(id: String) -> DocTable?
    func image(id: String) -> DocImage?
    func anchors() -> [DocAnchor]
    func outline() -> [DocHeading]

    func replace(from: UInt32, to: UInt32, text: String) throws
    func setMark(from: UInt32, to: UInt32, mark: DocMark, on: Bool) throws
    func setBlock(from: UInt32, to: UInt32, block: DocBlock) throws
    func setAlign(from: UInt32, to: UInt32, align: DocAlign) throws
    /// «Начать заново с 1»: a new list id for the item at `at` and the items right after it with the same id.
    func restartList(at: UInt32) throws
    /// «Продолжить нумерацию»: the id of the nearest list of the same kind above.
    func continueList(at: UInt32) throws
    func listNumbers() -> [DocListNumber]
    func insertDivider(at: UInt32) throws
    func insertTable(at: UInt32, rows: UInt32, cols: UInt32) throws -> String
    func tableEdit(id: String, edit: DocTableEdit) throws
    func cellReplace(id: String, row: UInt32, col: UInt32, from: UInt32, to: UInt32, text: String) throws
    func cellSetMark(id: String, row: UInt32, col: UInt32, from: UInt32, to: UInt32, mark: DocMark, on: Bool) throws
    func insertImage(at: UInt32, image: DocImageRef) throws -> String
    func setImageAlt(id: String, alt: String) throws
    /// `thread`: the 16 bytes of the comment thread's id; the anchor's id is their 32 lower-case hex digits.
    func addAnchor(from: UInt32, to: UInt32, thread: Data) throws -> String
    func removeAnchor(id: String) throws

    func undo() throws -> Bool
    func redo() throws -> Bool
    func canUndo() -> Bool
    func canRedo() -> Bool

    func takeChanges() -> [DocTextChange]

    func cursor(at: UInt32, before: Bool) throws -> Data
    func resolve(cursor: Data) -> UInt32?
}


/// The model itself: the generated `DocText` is an editor's model as it is.
extension DocText: DocTextModel {}

public extension DocBlock {
    init(kind: DocBlockKind, depth: UInt8) { self.init(kind: kind, depth: depth, list: nil) }
    static let paragraph = DocBlock(kind: .paragraph, depth: 0, list: nil)
    /// Bullet, numbered or task.
    var isListItem: Bool {
        switch kind {
        case .bullet, .numbered, .task: return true
        default: return false
        }
    }
}

public extension DocAttrs {
    /// Attributes with only what is said set (the generated initialiser takes every field).
    static func with(bold: Bool = false, italic: Bool = false, underline: Bool = false, strike: Bool = false, font: DocFont = .system,
                     color: DocColor? = nil, highlight: DocColor? = nil, link: String? = nil, comments: [String] = [],
                     object: DocObject? = nil, block: DocBlock? = nil, align: DocAlign? = nil) -> DocAttrs {
        DocAttrs(bold: bold, italic: italic, underline: underline, strike: strike, font: font, color: color, highlight: highlight,
                 link: link, comments: comments, object: object, block: block, align: align)
    }
    static let plain = DocAttrs.with()

    /// The marks that grow when typing goes on right after them: not links, anchors or objects.
    var grown: DocAttrs {
        object == nil ? .with(bold: bold, italic: italic, underline: underline, strike: strike, font: font, color: color, highlight: highlight) : .with()
    }
}

extension DocColor: CaseIterable {
    /// The palette's order.
    public static var allCases: [DocColor] { [.gray, .brown, .orange, .yellow, .green, .blue, .purple, .pink, .red] }
}
