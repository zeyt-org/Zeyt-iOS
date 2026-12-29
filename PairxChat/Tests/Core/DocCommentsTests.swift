import XCTest
@testable import PairxChatCore

/// The comment threads both editors share: a draft and its anchor, replies, deletion with the anchor,
/// stepping through open threads, «@» mentions.
@MainActor final class DocCommentsTests: XCTestCase {
    func testThreadsAndAnchors() {
        let text = DocTextStub(runs: [DocRun(text: "one two three\n", attrs: .plain)])
        let comments = DocComments(text: text, threads: [], me: DocDemo.me)
        var changes = 0
        comments.onTextChange = { changes += 1 }
        let first = comments.begin(from: 0, to: 3)!
        XCTAssertEqual(first.count, 32)                          // the thread's 16 bytes in hex
        XCTAssertEqual(comments.draftAnchor, first)
        comments.cancelDraft()
        XCTAssertTrue(text.anchors().isEmpty)
        let a = comments.begin(from: 8, to: 13)!
        comments.send("Later", to: a)
        let b = comments.begin(from: 0, to: 3)!
        comments.send("First", to: b)
        XCTAssertNil(comments.draftAnchor)
        XCTAssertEqual(comments.ordered(resolved: false).map(\.id), [b, a])
        XCTAssertEqual(comments.quote(of: a), "three")
        comments.activeThread = b
        XCTAssertEqual(comments.step(1), a)
        XCTAssertEqual(comments.step(-1), a)                     // wraps around two threads
        comments.resolve(a, true)
        XCTAssertEqual(comments.ordered(resolved: true).map(\.id), [a])
        let entry = comments.threads.first { $0.id == b }!.entries[0]
        XCTAssertTrue(comments.isMine(entry))
        comments.edit(entry.id, in: b, text: "First, edited")
        XCTAssertEqual(comments.threads.first { $0.id == b }?.entries.first?.edited, true)
        comments.delete(entry.id, in: b)
        XCTAssertNil(comments.threads.first { $0.id == b })
        XCTAssertEqual(text.anchors().map(\.id), [a])
        XCTAssertGreaterThanOrEqual(changes, 4)
    }

    func testMentions() {
        let people = [DocMentionCandidate(id: "1", name: "Вера", seed: 1, hasAccess: false),
                      DocMentionCandidate(id: "2", name: "Аня", seed: 2, hasAccess: true),
                      DocMentionCandidate(id: "3", name: "Аня Смирнова", seed: 3, hasAccess: true)]
        XCTAssertEqual(DocComments.mentionQuery(in: "Привет, @Ан", caret: 11), "Ан")
        XCTAssertNil(DocComments.mentionQuery(in: "mail@host", caret: 9))
        XCTAssertNil(DocComments.mentionQuery(in: "@Аня готово", caret: 11))
        XCTAssertEqual(DocComments.candidates("", among: people).map(\.id), ["2", "3", "1"])   // with access first
        XCTAssertEqual(DocComments.candidates("ан", among: people).map(\.id), ["2", "3"])
        let found = DocComments.mentions(in: "Спросим @Аня Смирнова и @Вера", among: people)
        XCTAssertEqual(Set(found.map(\.id)), ["3", "1"])
        XCTAssertEqual(DocComments.withoutAccess(found).map(\.id), ["1"])
    }
}
