import UIKit

/// The document on paper: printing and «Отправить копию → PDF» from the same pages. Always light; A4
/// with 2 cm margins; the page number at the foot, in the middle, on every page. The pages are the editor's own view of
/// the document laid out whole off screen (headings, lists and their markers, tasks, quotes, code, tables and pictures as
/// in the document), cut between lines — a line is never split across two pages. Comments' dotted lines and co-authors'
/// cursors are not printed.
@MainActor enum DocPaper {
    static let page = CGSize(width: 595.2, height: 841.8)
    static let margin: CGFloat = 56.7
    private static let foot: CGFloat = 28

    /// The pages of a document laid out in their light window, its pictures read; drawn once, then let go.
    final class Pages {
        fileprivate let view: DocEditorView
        fileprivate let window: UIWindow
        /// Pictures that are not here (not downloaded, no network): they would print as empty frames.
        let missing: [String]
        fileprivate init(view: DocEditorView, window: UIWindow, missing: [String]) { self.view = view; self.window = window; self.missing = missing }
    }

    /// Lays the document out and waits for every picture to be decrypted and downloaded (paper never loses a
    /// picture quietly). Paper is always light: the view is made in the light theme and kept in a light window of its
    /// own, whose colours its parts (tables, code's band, markers) take.
    static func prepare(_ model: DocTextModel) async -> Pages {
        var made: (DocEditorView, UIWindow)!
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let view = paperView(model)
            made = (view, paperWindow(view))
        }
        let missing = await made.0.attachments.picturesLoaded()
        return Pages(view: made.0, window: made.1, missing: missing)
    }

    /// The PDF of prepared pages; the window goes after.
    static func pdf(_ pages: Pages) -> Data {
        var out = Data()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent { out = draw(pages.view) }
        pages.view.removeFromSuperview()
        pages.window.isHidden = true
        return out
    }

    /// Pages not drawn after all (the person cancelled): their window goes.
    static func discard(_ pages: Pages) {
        pages.view.removeFromSuperview()
        pages.window.isHidden = true
    }

    /// The PDF of a document, with what could not be put in it.
    static func pdf(_ model: DocTextModel) async -> (Data, missing: [String]) {
        let pages = await prepare(model)
        return (pdf(pages), pages.missing)
    }

    private static func draw(_ view: DocEditorView) -> Data {
        view.layoutIfNeeded()
        let text = view.textView
        let pages = pageCuts(text, height: page.height - margin * 2 - foot)
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: page))
        let x = margin - DocTextStyle.margin, width = view.bounds.width
        func slice(_ part: Range<CGFloat>, at y: CGFloat, in cg: CGContext) {
            cg.saveGState()
            cg.translateBy(x: x, y: y - part.lowerBound)
            cg.clip(to: CGRect(x: 0, y: part.lowerBound, width: width, height: part.upperBound - part.lowerBound))
            view.layer.render(in: cg)
            cg.restoreGState()
        }
        return renderer.pdfData { context in
            for (index, cut) in pages.enumerated() {
                context.beginPage()
                let cg = context.cgContext
                var top = margin
                // A table going on from the page before starts with its header row again.
                if let header = cut.header {
                    slice(header, at: top, in: cg)
                    top += header.upperBound - header.lowerBound
                }
                slice(cut.part.lowerBound..<(cut.part.upperBound + cut.closing), at: top, in: cg)
                if let close = cut.close {
                    // The table's frame closed under its last row here, in its own line and colour.
                    let y = top + cut.part.upperBound - cut.part.lowerBound + close.width / 2
                    cg.saveGState()
                    cg.setStrokeColor(close.color ?? UIColor.separator.cgColor)
                    cg.setLineWidth(max(close.width, 0.5))
                    cg.move(to: CGPoint(x: x + close.x.lowerBound, y: y))
                    cg.addLine(to: CGPoint(x: x + close.x.upperBound, y: y))
                    cg.strokePath()
                    cg.restoreGState()
                }
                number(index + 1, in: cg)
            }
        }
    }

    /// A file of a PDF for a share sheet (DocExportFiles: its own folder, removed when the sheet closes).
    static func pdfFile(_ pdf: Data, name: String) -> URL? { DocExportFiles.write(pdf, name: name, ext: "pdf") }

    /// «Печать»: the system's printing with the same pages.
    static func print(_ pdf: Data, name: String) {
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo.printInfo()
        info.outputType = .general
        info.jobName = name
        controller.printInfo = info
        controller.printingItem = pdf
        controller.present(animated: true)
    }

    // MARK: Laying out

    private static func paperWindow(_ view: DocEditorView) -> UIWindow {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.overrideUserInterfaceStyle = .light
        window.frame = CGRect(x: -view.bounds.width - 100, y: 0, width: view.bounds.width, height: view.bounds.height)
        window.windowLevel = .normal - 1
        window.isHidden = false
        window.alpha = 0.01
        window.addSubview(view)
        view.frame.origin = .zero
        view.setNeedsLayout()
        view.layoutIfNeeded()
        if let layout = view.textView.textLayoutManager {
            layout.ensureLayout(for: layout.documentRange)
            layout.textViewportLayoutController.layoutViewport()
        }
        view.textView.layer.layoutIfNeeded()
        view.layer.displayIfNeeded()
        return window
    }

    /// The editor's view of the text, read only, light, the column's width, laid out whole.
    private static func paperView(_ model: DocTextModel) -> DocEditorView {
        let store = DocEditorStore(request: DocOpenRequest(volume: "paper", node: "", docId: "", name: "", role: .view, preview: true),
                                   model: model)
        store.showsCursors = false
        store.paper = true
        let view = DocEditorView(store: store)
        view.overrideUserInterfaceStyle = .light
        let width = page.width - margin * 2 + DocTextStyle.margin * 2
        view.frame = CGRect(x: 0, y: 0, width: width, height: 1000)
        view.layoutIfNeeded()
        let text = view.textView
        // No safe area on paper: the text starts at the top margin.
        text.contentInsetAdjustmentBehavior = .never
        text.backgroundColor = .white
        view.backgroundColor = .white
        if let layout = text.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        let height = max(text.contentSize.height, 1000)
        view.frame.size.height = height
        text.frame = view.bounds
        view.layoutIfNeeded()
        if let layout = text.textLayoutManager {
            layout.ensureLayout(for: layout.documentRange)
            text.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        view.layoutIfNeeded()
        return view
    }

    /// A page: the part of the text view it shows; the header row of a table it continues (drawn first); how much
    /// past its end it shows (a table's line under its last row on the page).
    struct PageCut: Equatable {
        var part: Range<CGFloat>
        var header: Range<CGFloat>? = nil
        var closing: CGFloat = 0
        /// A table broken here: its frame is closed under its last row on the page (as Word and Pages do).
        var close: (x: Range<CGFloat>, width: CGFloat, color: CGColor?)? = nil

        static func == (a: PageCut, b: PageCut) -> Bool { a.part == b.part && a.header == b.header && a.closing == b.closing }
    }

    /// A line of the text, or a table's row (a table breaks between rows and repeats its header row).
    private struct Line {
        var range: Range<CGFloat>
        /// Keeps with what follows: a heading's line, a table's header row.
        var keep = false
        /// A table's row after the header: its header's band, and the grid's line width.
        var header: Range<CGFloat>? = nil
        var grid: CGFloat = 0
        var frame: (x: Range<CGFloat>, width: CGFloat, color: CGColor?)? = nil
    }

    /// Where each page begins and ends in the text view: at most `height` tall, cut between line fragments and between
    /// a table's rows; a picture is never cut.
    static func pageCuts(_ text: UITextView, height: CGFloat) -> [PageCut] {
        var lines: [Line] = []
        let storage = text.textStorage
        if let layout = text.textLayoutManager {
            layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
                let frame = fragment.layoutFragmentFrame
                var heading = false
                if let start = fragment.textElement?.elementRange?.location,
                   let content = layout.textContentManager, storage.length > 0 {
                    let at = min(content.offset(from: content.documentRange.location, to: start), storage.length - 1)
                    heading = DocStorage.block(storage, at: max(at, 0)).headingLevel != nil
                }
                if !fragment.textAttachmentViewProviders.isEmpty {
                    // A table goes row by row, its header row kept with the next one.
                    if let table = fragment.textAttachmentViewProviders.first?.view as? DocTableView, table.window != nil {
                        let at = table.convert(CGPoint.zero, to: text)
                        let origin = at.y
                        let rows = table.paperRows().map { (origin + $0.lowerBound)..<(origin + $0.upperBound) }
                        let frame = (x: at.x..<(at.x + table.bounds.width), width: table.layer.borderWidth, color: table.layer.borderColor)
                        for (r, row) in rows.enumerated() {
                            lines.append(Line(range: row, keep: r == 0 && rows.count > 1, header: r > 0 ? rows[0] : nil,
                                              grid: table.gridLine, frame: frame))
                        }
                        return true
                    }
                    // A picture is one piece, as tall as what it draws.
                    let drawn = fragment.renderingSurfaceBounds.offsetBy(dx: frame.minX, dy: frame.minY).union(frame)
                    let y = drawn.minY + text.textContainerInset.top
                    lines.append(Line(range: y..<(y + drawn.height)))
                    return true
                }
                for line in fragment.textLineFragments {
                    let y = frame.minY + line.typographicBounds.minY + text.textContainerInset.top
                    lines.append(Line(range: y..<(y + line.typographicBounds.height), keep: heading))
                }
                if fragment.textLineFragments.isEmpty {
                    let y = frame.minY + text.textContainerInset.top
                    lines.append(Line(range: y..<(y + frame.height), keep: heading))
                }
                return true
            }
        }
        let total = max(text.contentSize.height, lines.last?.range.upperBound ?? 0)
        guard !lines.isEmpty else { return [PageCut(part: 0..<min(total, height))] }
        var pages: [PageCut] = []
        var start: CGFloat = 0
        var header: Range<CGFloat>? = nil
        for (index, line) in lines.enumerated() {
            let room = height - (header.map { $0.upperBound - $0.lowerBound } ?? 0)
            guard line.range.upperBound - start > room else { continue }
            // The page ends where this line begins (a line taller than the page is cut where it must), or before the
            // heading or header row just above it.
            var end = line.range.lowerBound > start ? line.range.lowerBound : start + room
            var first = index
            var before = index - 1
            while before >= 0, lines[before].keep, lines[before].range.lowerBound > start {
                end = lines[before].range.lowerBound; first = before; before -= 1
            }
            // Inside a table the page keeps the line under its last row.
            let closing = lines[first].header != nil && end == lines[first].range.lowerBound ? lines[first].grid : 0
            pages.append(PageCut(part: start..<end, header: header, closing: closing, close: closing > 0 ? lines[first].frame : nil))
            start = end
            header = closing > 0 ? lines[first].header : nil
        }
        pages.append(PageCut(part: start..<max(start + 1, max(total, lines.last!.range.upperBound + 8)), header: header))
        return pages
    }

    private static func number(_ n: Int, in cg: CGContext) {
        let text = NSAttributedString(string: "\(n)", attributes: [.font: UIFont.systemFont(ofSize: 10), .foregroundColor: UIColor.darkGray])
        let size = text.size()
        UIGraphicsPushContext(cg)
        text.draw(at: CGPoint(x: (page.width - size.width) / 2, y: page.height - margin / 2 - size.height / 2))
        UIGraphicsPopContext()
    }
}

/// «Отправить копию» as a file (DocEditorStore.exportFile): the file, or the pictures not here — then whoever
/// shows the sheet asks the question below and, on yes, asks again with `allowFrames`.
enum DocExportResult: Equatable {
    case file(URL)
    /// The captions (or «Фото») of the pictures that are not downloaded.
    case missingPhotos([String])
    /// Word only: a picture's bytes are not a picture the writer can read (a PDF can be sent instead).
    case pictureUnreadable
    case failed

    /// the design notes's question in Docs' own words, for the sheet of «Файлы» as for the editor: the title, the phrase, the
    /// button that goes on (a PDF, so «Сохранить с пустыми рамками»); «Отмена» is the other.
    static func question(_ missing: [String]) -> (title: String, note: String, goOn: String) {
        (missing.count == 1 ? Strings.Docs.paperPhotoMissing(missing[0]) : Strings.Docs.paperPhotosMissing(missing.count),
         missing.count > 1 ? Strings.Docs.paperMissingNoteMany : Strings.Docs.paperMissingNote,
         Strings.Docs.paperSaveEmpty)
    }
}

/// The files «Отправить копию» hands a share sheet (the core's release rules: what is decrypted is never left in tmp or
/// Caches). Each in a folder of its own in tmp, protected while the phone is locked, removed as soon as the sheet
/// closes (`remove`); whatever a killed app left goes at the next sign-in and at sign-out (`sweep`).
enum DocExportFiles {
    private static let prefix = "doc-export-"

    static func write(_ data: Data, name: String, ext: String) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return nil }
        let safe = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        let file = folder.appendingPathComponent((safe.isEmpty ? Strings.Docs.newDocument : safe) + "." + ext)
        do { try data.write(to: file, options: [.atomic, .completeFileProtection]) } catch { remove(file); return nil }
        return file
    }

    /// The file and its folder, once the sheet that took it is closed.
    static func remove(_ file: URL) {
        let folder = file.deletingLastPathComponent()
        guard folder.lastPathComponent.hasPrefix(prefix) else { try? FileManager.default.removeItem(at: file); return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Every export left behind (and the older fixed folders).
    static func sweep() {
        let tmp = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
        for name in names where name.hasPrefix(prefix) || name == "doc-paper" || name == "doc-export" {
            try? FileManager.default.removeItem(at: tmp.appendingPathComponent(name))
        }
    }
}
