import Combine
import UIKit

/// Comments in the text: «💬» on the bar and «Комментировать» in the edit menu start a thread on
/// the selection (`DocComments.begin` → `addAnchor(thread:)`), a tap on dotted words opens theirs, resolved threads
/// leave the text. The threads themselves are Core/Docs' `DocComments`; the sheet is `DocCommentsSheet`.
extension DocEditorView {
    func watchComments() {
        _ = DocKeyboard.shared
        let comments = store.comments
        comments.onTextChange = { [weak self] in self?.pull() }
        resolvedThreads = Set(comments.threads.filter(\.resolved).map(\.id))
        commentsWatch = comments.$threads.dropFirst().sink { [weak self] threads in
            // After the change is in (`@Published` tells before it).
            DispatchQueue.main.async { self?.threadsChanged(threads) }
        }
    }

    private func threadsChanged(_ threads: [DocCommentThread]) {
        let resolved = Set(threads.filter(\.resolved).map(\.id))
        let changed = resolved.symmetricDifference(resolvedThreads)
        resolvedThreads = resolved
        for id in changed {
            if let range = store.comments.range(of: id) { restyle(range) }
        }
        updateAccessibilityActions()
        bar.update()
    }

    /// «💬»: the selection gets a new thread; a caret in commented words opens theirs.
    func comment() {
        let range = textView.selectedRange
        if range.length > 0, store.role.edits {
            guard let id = store.comments.begin(from: UInt32(range.location), to: UInt32(NSMaxRange(range))) else { return }
            open(.draft(id))
        } else if let thread = thread(at: range.location) {
            open(.thread(thread))
        }
    }

    /// The thread's sheet (the keyboard passes to its field; `DocKeyboard` tells the sheet where it is).
    func open(_ route: DocCommentRoute) {
        store.commentRoute = route
    }

    /// Whether «💬» has something to do: a selection to comment, or a caret in a thread's words.
    var canComment: Bool {
        let range = textView.selectedRange
        return (range.length > 0 && store.role.edits) || thread(at: range.location) != nil
    }

    /// The open thread over the character at `offset` (or just before it, for a caret at the end of the words).
    func thread(at offset: Int) -> String? {
        let length = storage.length
        guard length > 0 else { return nil }
        for at in [offset, offset - 1] where at >= 0 && at < length {
            if let id = storage.attribute(.docComment, at: at, effectiveRange: nil) as? String { return id }
        }
        return nil
    }

    /// The open thread whose words are under the point: only while reading (no keyboard), or for «Просмотр».
    func commentThread(at point: CGPoint) -> String? {
        guard !textView.isFirstResponder || !store.role.edits,
              let position = textView.closestPosition(to: point),
              let range = textView.tokenizer.rangeEnclosingPosition(position, with: .character, inDirection: .storage(.forward)),
              textView.firstRect(for: range).insetBy(dx: -4, dy: -4).contains(point) else { return nil }
        let offset = textView.offset(from: textView.beginningOfDocument, to: range.start)
        guard offset < storage.length else { return nil }
        return storage.attribute(.docComment, at: offset, effectiveRange: nil) as? String
    }

    @objc func tapComment(_ gesture: UITapGestureRecognizer) {
        guard let thread = commentThread(at: gesture.location(in: textView)) else { return }
        open(.thread(thread))
    }

    /// «Показать в тексте»: the thread's words selected and on screen.
    func reveal(thread: String) {
        guard let range = store.comments.range(of: thread) else { return }
        show(offset: range.location)
        textView.selectedRange = range
    }

    /// VoiceOver: «Открыть комментарий» on the text for every open thread (UX review 2), named by its words.
    var commentActions: [UIAccessibilityCustomAction] {
        store.comments.ordered(resolved: false).map { thread in
            let quote = store.comments.quote(of: thread.id)
            return UIAccessibilityCustomAction(name: Strings.Docs.openCommentOn(quote)) { [weak self] _ in
                self?.open(.thread(thread.id))
                return true
            }
        }
    }
}
