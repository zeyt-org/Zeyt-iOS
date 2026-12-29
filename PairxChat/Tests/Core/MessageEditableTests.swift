import XCTest
@testable import PairxChatCore

/// What its author may change (Message.editable): a text or a caption, not a voice or round video message.
final class MessageEditableTests: XCTestCase {
    private func message(_ text: String = "") -> Message {
        Message(id: "1", conversation_id: "c", sender_id: "me", text: text, created_at: 0)
    }

    func testTextAndCaptionsAreEditable() {
        XCTAssertTrue(message("Привет").editable)
        var photo = message(); photo.photo_id = "p1"
        XCTAssertTrue(photo.editable)
        for kind in [MediaKind.file, .video] {
            var media = message(); media.media = MediaAttachment(id: "m", kind: kind, name: "a", size: 1)
            XCTAssertTrue(media.editable, "\(kind)")
        }
    }

    func testVoiceAndRoundVideoAreNot() {
        var voice = message(); voice.media = MediaAttachment(id: "m", kind: .voice, name: "a.m4a", size: 1)
        XCTAssertFalse(voice.editable)
        var circle = message(); circle.media = MediaAttachment(id: "m", kind: .videoCircle, name: "a.mp4", size: 1)
        XCTAssertFalse(circle.editable)
        // A received round video is a video marked round.
        var received = message(); received.media = MediaAttachment(id: "m", kind: .video, name: "a.mp4", size: 1, round: true)
        XCTAssertFalse(received.editable)
    }

    func testStickersStoriesAndForwardsAreNot() {
        var sticker = message("😂"); sticker.sticker = StickerRef(set: "s", name: "n", emoji: "😂")
        XCTAssertFalse(sticker.editable)
        var forward = message("Привет"); forward.forward_sender_name = "Анна"
        XCTAssertFalse(forward.editable)
        var story = message(); story.story = StoryRef(user_id: "u", story_id: "s", kind: "share")
        XCTAssertFalse(story.editable)
        story.text = "Смотри"
        XCTAssertTrue(story.editable)
    }
}
