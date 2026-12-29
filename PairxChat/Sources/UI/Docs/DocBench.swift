#if DEBUG
import QuartzCore
import UIKit

/// Measurements of the design notes in a debug build, on the demonstration (the design notes here):
/// - `-docPages=100` — a generated document of that many pages instead of the demo one (about 3 000 characters a page:
///   headings, paragraphs with marks, lists, tasks);
/// - `-docMeasure` — NSLog «docbench …»: opening (storage + styling), every 100 own edits the time from the text view's
///   edit to the end of our work for it (p50, p95, max), and frames over budget while the text scrolls;
/// - `-docAutoScroll` — after opening, scrolls to the end and back by itself, for the frame count.
/// - `-docAXDump` — NSLog «docax …»: the accessibility elements of the screen (label, traits, actions, rotors).
/// The Simulator's numbers are the Mac's CPU, not an iPhone 12's: they show the screen's own cost, the device still
/// has to be measured.
enum DocBench {
    static let measuring = ProcessInfo.processInfo.arguments.contains("-docMeasure")
    static let autoScroll = ProcessInfo.processInfo.arguments.contains("-docAutoScroll")
    static let axDump = ProcessInfo.processInfo.arguments.contains("-docAXDump")
    /// `-docParagraph=10000`: the generated document starts with one paragraph of that many characters.
    static var paragraph: Int? {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-docParagraph=") }.flatMap { Int($0.dropFirst(14)) }
    }
    static var pages: Int? {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-docPages=") }.flatMap { Int($0.dropFirst(10)) }
    }

    private static var edits: [Double] = []
    private static var editStart: CFTimeInterval?

    /// A long document: paragraphs of ordinary text with marks, a heading every page, lists and tasks between.
    static func runs(pages: Int) -> [DocRun] {
        // Measurement text only (debug): the words' language does not matter, Cyrillic and Latin are both 1 UTF-16 unit.
        let words = ["revenue", "quarter", "subscription", "client", "contract", "delivery", "warehouse", "report", "plan", "team",
                     "meeting", "deadline", "budget", "expense", "income", "service", "order", "partner", "market", "price"]
        var out: [DocRun] = []
        var seed: UInt64 = 7
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
        func sentence() -> String {
            let n = 8 + next() % 10
            var s = (0..<n).map { _ in words[next() % words.count] }.joined(separator: " ")
            s = s.prefix(1).uppercased() + s.dropFirst() + ". "
            return s
        }
        func end(_ kind: DocBlockKind, _ depth: UInt8 = 0) { out.append(DocRun(text: "\n", attrs: DocAttrs.with(block: DocBlock(kind: kind, depth: depth)))) }
        if let long = paragraph {
            var text = ""
            while text.utf16.count < long { text += sentence() }
            out.append(DocRun(text: String(text.prefix(long)), attrs: .plain)); end(.paragraph)
        }
        for page in 1...max(pages, 1) {
            out.append(DocRun(text: "Section \(page)", attrs: .plain)); end(.heading(level: page % 5 == 1 ? 1 : 2))
            for p in 0..<6 {
                out.append(DocRun(text: sentence() + sentence(), attrs: .plain))
                out.append(DocRun(text: sentence(), attrs: DocAttrs.with(bold: p % 3 == 0, italic: p % 3 == 1)))
                out.append(DocRun(text: sentence() + sentence(), attrs: .plain)); end(.paragraph)
            }
            for i in 0..<3 { out.append(DocRun(text: sentence(), attrs: .plain)); end(i == 2 ? .bullet : .numbered, i == 2 ? 1 : 0) }
            out.append(DocRun(text: sentence(), attrs: .plain)); end(.task(done: page % 2 == 0))
        }
        return out
    }

    static func measureOpen(_ body: () -> Void, length: Int) {
        guard measuring else { body(); return }
        let t0 = CACurrentMediaTime()
        body()
        NSLog("docbench open: %d UTF-16 units, storage + styling %.1f ms", length, (CACurrentMediaTime() - t0) * 1000)
    }

    static func editBegan() { if measuring { editStart = CACurrentMediaTime(); lapAt = editStart ?? 0 } }

    /// The parts of one keystroke (model, the text view's own work, styling, cursors, the bar), p95 by 100 edits.
    private static var laps: [String: [Double]] = [:]
    private static var lapAt: CFTimeInterval = 0
    static func lap(_ name: String) {
        guard measuring, editStart != nil else { return }
        let now = CACurrentMediaTime()
        laps[name, default: []].append((now - lapAt) * 1000)
        lapAt = now
    }

    /// Our work for one edit is done (the text view draws on the next frame).
    static func editEnded(storage: Int, model: Int) {
        guard measuring, let start = editStart else { return }
        if edits.count % 50 == 0 { NSLog("docbench lengths: storage %d, model %d", storage, model) }
        editStart = nil
        edits.append((CACurrentMediaTime() - start) * 1000)
        if edits.count % 100 == 0 {
            let sorted = edits.sorted()
            NSLog("docbench edits: %d, p50 %.2f ms, p95 %.2f ms, max %.2f ms", edits.count, sorted[sorted.count / 2],
                  sorted[Int(Double(sorted.count) * 0.95)], sorted.last ?? 0)
            let parts = laps.keys.sorted().map { key -> String in
                let v = (laps[key] ?? []).suffix(100).sorted()
                return v.isEmpty ? key : String(format: "%@ p50 %.2f p95 %.2f", key, v[v.count / 2], v[Int(Double(v.count) * 0.95)])
            }
            NSLog("docbench parts: %@", parts.joined(separator: " · "))
        }
    }

    // MARK: Frames while scrolling

    final class Frames: NSObject {
        private var link: CADisplayLink?
        private var last: CFTimeInterval = 0
        private var frames = 0
        private var slow = 0
        private var worst: CFTimeInterval = 0
        private weak var scroll: UIScrollView?
        private var phase = 0
        private var startedAt: CFTimeInterval = 0

        func start(_ scroll: UIScrollView) {
            self.scroll = scroll
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func tick(_ link: CADisplayLink) {
            let now = link.timestamp
            let budget = link.targetTimestamp - link.timestamp
            if last > 0 {
                let dt = now - last
                frames += 1
                if dt > budget * 1.5 + 0.001 { slow += 1 }
                worst = max(worst, dt)
            }
            last = now
            guard let scroll else { return }
            // Automatic scrolling: down to the end in 8 s, then up in 8 s.
            if DocBench.autoScroll {
                if startedAt == 0 { startedAt = now }
                let maxY = max(0, scroll.contentSize.height - scroll.bounds.height)
                let t = now - startedAt
                if t < 8 { scroll.contentOffset.y = maxY * t / 8 }
                else if t < 16 { scroll.contentOffset.y = maxY * (1 - (t - 8) / 8) }
                else { report(); link.invalidate() }
            }
        }

        func report() {
            NSLog("docbench scroll: %d frames, %d over 1.5× budget (%.1f %%), worst %.1f ms", frames, slow,
                  frames > 0 ? Double(slow) * 100 / Double(frames) : 0, worst * 1000)
        }
    }

    // MARK: Accessibility tree

    @MainActor private static func findEditor(_ view: UIView) -> DocEditorView? {
        if let editor = view as? DocEditorView { return editor }
        for sub in view.subviews { if let found = findEditor(sub) { return found } }
        return nil
    }

    @MainActor static func dumpAccessibility(_ root: UIView) {
        var lines: [String] = []
        func traits(_ t: UIAccessibilityTraits) -> String {
            var out: [String] = []
            if t.contains(.button) { out.append("button") }
            if t.contains(.header) { out.append("header") }
            if t.contains(.selected) { out.append("selected") }
            if t.contains(.staticText) { out.append("text") }
            if t.contains(.image) { out.append("image") }
            return out.joined(separator: ",")
        }
        func visit(_ element: NSObject, depth: Int) {
            if depth > 40 { return }
            if let view = element as? UIView, view.isHidden || view.alpha == 0 || view.accessibilityElementsHidden { return }
            if element.isAccessibilityElement {
                let actions = (element.accessibilityCustomActions ?? []).map(\.name).joined(separator: "|")
                let rotors = (element.accessibilityCustomRotors ?? []).map { "\($0.systemRotorType.rawValue)" }.joined(separator: "|")
                let label = (element.accessibilityLabel ?? "").replacingOccurrences(of: "\n", with: " ").prefix(60)
                lines.append("\(type(of: element)) «\(label)» [\(traits(element.accessibilityTraits))]"
                             + (actions.isEmpty ? "" : " actions: \(actions)") + (rotors.isEmpty ? "" : " rotors: \(rotors)"))
                return
            }
            var children: [NSObject] = (element.accessibilityElements as? [NSObject]) ?? []
            if children.isEmpty {
                let count = element.accessibilityElementCount()
                if count > 0, count != NSNotFound { children = (0..<count).compactMap { element.accessibilityElement(at: $0) as? NSObject } }
            }
            if children.isEmpty { children = (element as? UIView)?.subviews ?? [] }
            for child in children { visit(child, depth: depth + 1) }
        }
        // Every window of the scene: the keyboard's bar lives in the keyboard's own window.
        for window in (root.window?.windowScene?.windows ?? [root as? UIWindow].compactMap { $0 }) {
            lines.append("— window \(type(of: window))")
            visit(window, depth: 0)
        }
        // The objects inside the text view, which VoiceOver reaches by the rotors.
        if let editor = (root as? UIWindow).flatMap(findEditor) {
            for cell in editor.attachments.tables.values.flatMap(\.orderedCells) {
                lines.append("cell «\(cell.accessibilityLabel ?? "")» value «\(cell.text ?? "")»")
            }
            for image in editor.attachments.images.values {
                lines.append("picture «\(image.focusTarget.accessibilityLabel ?? "")» hint «\(image.focusTarget.accessibilityHint ?? "")»")
            }
            lines.append("rotors on text: \((editor.textView.accessibilityCustomRotors ?? []).map { "\($0.systemRotorType.rawValue)" }.joined(separator: ","))")
            // The bar over the keyboard lives in the keyboard's window: its buttons are listed from the bar itself.
            func buttons(_ v: UIView) -> [UIButton] { (v as? UIButton).map { [$0] } ?? v.subviews.flatMap(buttons) }
            let bar = buttons(editor.bar).map { b -> String in
                let actions = (b.accessibilityCustomActions ?? []).map(\.name)
                return "«\(b.accessibilityLabel ?? b.configuration?.title ?? "—")»" + (actions.isEmpty ? "" : " (\(actions.joined(separator: ", ")))")
            }
            lines.append("keyboard bar: " + bar.joined(separator: " · "))
            // What VoiceOver reads with the text, paragraph by paragraph: heading levels and list places.
            let storage = editor.textView.textStorage
            let text = storage.string as NSString
            var at = 0
            while at < text.length {
                let p = text.paragraphRange(for: NSRange(location: at, length: 0))
                let words = text.substring(with: p).trimmingCharacters(in: .newlines).prefix(40)
                var notes: [String] = []
                if let level = storage.attribute(.accessibilityTextHeadingLevel, at: p.location, effectiveRange: nil) as? Int { notes.append("heading \(level)") }
                if let custom = storage.attribute(.accessibilityTextCustom, at: p.location, effectiveRange: nil) as? [String] { notes.append(custom.joined(separator: ", ")) }
                if !notes.isEmpty { lines.append("text «\(words)» [\(notes.joined(separator: "; "))]") }
                at = NSMaxRange(p)
            }
        }
        NSLog("docax %d elements", lines.count)
        for line in lines { NSLog("docax %@", line) }
    }
}
#endif
