import Foundation

/// The story being edited, kept on the device: if the app is closed or put away mid-edit,
/// the next story starts by offering to continue it, as Instagram does. Positions are fractions of the canvas, so the
/// draft fits a canvas of another size; sizes are relative to the canvas width it was saved with.
public struct StoryEditorDraft: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        /// `text`, `emoji`, `mention`, `link`, `place` or `reaction`.
        public var kind: String
        public var text: String?
        public var style: Int?
        public var color: Int?
        public var font: Int?
        /// A text's alignment: 0 centre, 1 left, 2 right; nil in drafts from before it.
        public var align: Int?
        public var user_id: String?
        public var name: String?
        public var url: String?
        public var title: String?
        public var building: String?
        public var room: String?
        public var emoji: String?
        /// The centre, as a fraction of the canvas.
        public var x: Double
        public var y: Double
        public var scale: Double
        /// Degrees.
        public var rotation: Double
        public init(kind: String, x: Double, y: Double, scale: Double = 1, rotation: Double = 0) {
            self.kind = kind; self.x = x; self.y = y; self.scale = scale; self.rotation = rotation
        }
    }

    /// `photo` or `video`.
    public var kind: String
    /// The source file's name in the draft folder.
    public var file: String
    public var items: [Item]
    /// The media's placement over the base fill: a, b, c, d of the transform and the shift as fractions of the canvas.
    public var media: [Double]
    public var trimStart: Double
    public var trimEnd: Double
    /// The video's cover, seconds from its start.
    public var cover: Double?
    public var muted: Bool
    public var canvasWidth: Double
    /// A drawing file is kept beside the draft.
    public var drawing: Bool
    /// What the publication sheet had chosen.
    public var story: StoryDraft
    public var savedAt: Double

    public init(kind: String, file: String, items: [Item] = [], media: [Double] = [1, 0, 0, 1, 0, 0], trimStart: Double = 0, trimEnd: Double = 60,
                cover: Double? = nil, muted: Bool = false, canvasWidth: Double, drawing: Bool = false, story: StoryDraft = StoryDraft(), savedAt: Double) {
        self.kind = kind; self.file = file; self.items = items; self.media = media; self.trimStart = trimStart; self.trimEnd = trimEnd
        self.cover = cover; self.muted = muted; self.canvasWidth = canvasWidth; self.drawing = drawing; self.story = story; self.savedAt = savedAt
    }
}

/// One draft per account in its own folder: `draft.json`, the source file and the drawing. Writes are atomic; the folder is
/// wiped on publication, on «Удалить», and with the account's data.
public final class StoryDraftStore: @unchecked Sendable {
    public let directory: URL
    /// A draft older than this is not offered any more (Instagram keeps drafts for days; the source may be large).
    public var lifetime: TimeInterval = 7 * 86_400

    public init(directory: URL) { self.directory = directory }

    private var manifest: URL { directory.appendingPathComponent("draft.json") }
    public var drawingURL: URL { directory.appendingPathComponent("drawing.data") }
    public func sourceURL(_ draft: StoryEditorDraft) -> URL { directory.appendingPathComponent(draft.file) }

    /// The draft if one is kept and still young enough, with its source in place.
    public func load(now: Date = Date()) -> StoryEditorDraft? {
        guard let data = try? Data(contentsOf: manifest), let draft = try? JSONDecoder().decode(StoryEditorDraft.self, from: data) else { return nil }
        guard now.timeIntervalSince1970 - draft.savedAt < lifetime, FileManager.default.fileExists(atPath: sourceURL(draft).path) else { clear(); return nil }
        return draft
    }

    /// Keeps the draft: the source is copied in once (`source` nil keeps the one already there), the drawing replaced or removed.
    public func save(_ draft: StoryEditorDraft, source: URL?, drawing: Data?) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let source, source.standardizedFileURL != sourceURL(draft).standardizedFileURL {
            // Another story's source left behind goes first.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix("source.") { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
            // A hard link: the editor's file and the draft share the bytes, a long video is not written twice.
            if (try? FileManager.default.linkItem(at: source, to: sourceURL(draft))) == nil {
                try FileManager.default.copyItem(at: source, to: sourceURL(draft))
            }
        }
        if let drawing { try drawing.write(to: drawingURL, options: .atomic) } else { try? FileManager.default.removeItem(at: drawingURL) }
        var value = draft
        value.drawing = drawing != nil
        try JSONEncoder().encode(value).write(to: manifest, options: .atomic)
    }

    public func clear() { try? FileManager.default.removeItem(at: directory) }
}
