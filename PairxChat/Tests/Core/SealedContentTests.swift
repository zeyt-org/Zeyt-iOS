import XCTest
@testable import PairxChatCore

/// What a protected chat's message says, to bytes and back: the same schema as
/// libzeyt's `content.proto`, whose vector (libzeyt/crates/content/src/tests.rs) is read here too.
final class SealedContentTests: XCTestCase {
    private func data(_ hex: String) -> Data {
        var out = Data(), index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            out.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return out
    }

    private func sealed(_ id: String = "9001") -> Message {
        Message(id: id, conversation_id: "7001", sender_id: "42", text: "", created_at: 1_780_000_000, client_message_id: "0b8f3c0e-6f0a-4c56-9d1e-2f7a5c1d9e10")
    }

    private var photo: MediaFile {
        MediaFile(object: "0b8f3c0e-6f0a-4c56-9d1e-2f7a5c1d9e10", key: Data(repeating: 7, count: 32).base64EncodedString(),
                  sha256: Data(repeating: 9, count: 32).base64EncodedString(), size: 120_000, kind: "photo", mime: "image/jpeg",
                  width: 1280, height: 960,
                  thumbnail: MediaThumbnail(object: "1b8f3c0e-6f0a-4c56-9d1e-2f7a5c1d9e11", key: Data(repeating: 1, count: 32).base64EncodedString(),
                                            sha256: Data(repeating: 2, count: 32).base64EncodedString(), size: 9_000, width: 320, height: 240),
                  placeholder: Data([1, 2, 3]).base64EncodedString())
    }

    func testTheVectorOfLibzeytReadsAsAMessage() throws {
        // `VECTOR_CONTENT` of zeyt-content: sent_at 1 780 000 000 000, text «Привет».
        let content = try SealedContent(decoding: data("0880909282e7331a0c") + Data("Привет".utf8))
        XCTAssertEqual(content.sentAt, 1_780_000_000_000)
        XCTAssertEqual(content.text, "Привет")
        var message = sealed()
        XCTAssertTrue(message.isUnsupported, "a sealed message says nothing until its block is opened")
        content.apply(to: &message)
        XCTAssertEqual(message.text, "Привет")
        XCTAssertFalse(message.isUnsupported)
    }

    func testEverythingAMessageSaysComesBack() throws {
        let content = SealedContent(
            sentAt: 1_780_000_000_123, text: "смотрите: zeyt.org", entities: [TextEntity(type: "bold", offset: 0, length: 8), TextEntity(type: "text_link", offset: 10, length: 8, url: "https://zeyt.org")],
            mentions: [Mention(user_id: "42", offset: 0, length: 8)],
            reply: .init(messageID: "8999", clientMessageID: "aa8f3c0e-6f0a-4c56-9d1e-2f7a5c1d9e10", authorName: "Маша", preview: "где ты?", quote: true, quoteOffset: 0),
            files: [photo],
            linkPreview: LinkPreview(id: "", url: "https://zeyt.org", site_name: "Zeyt", title: "Мессенджер", description: "Чаты и звонки"))
        let back = try SealedContent(decoding: try content.encoded())
        XCTAssertEqual(back, content)

        var message = sealed()
        back.apply(to: &message)
        XCTAssertEqual(message.text, "смотрите: zeyt.org")
        XCTAssertEqual(message.entities?.count, 2)
        XCTAssertEqual(message.mentions, [Mention(user_id: "42", offset: 0, length: 8)])
        XCTAssertEqual(message.reply_to_id, "8999")
        XCTAssertEqual(message.reply_preview, QuotePreview(id: "8999", sender_name: "Маша", text: "где ты?", quote: true, quote_offset: 0))
        XCTAssertEqual(message.file, photo)
        XCTAssertEqual(message.photo_id, photo.object, "drawn as any photo of the media storage")
        XCTAssertEqual(message.link_preview?.title, "Мессенджер")
        // Nothing of the server's is touched: who, where, when.
        XCTAssertEqual([message.id, message.conversation_id, message.sender_id], ["9001", "7001", "42"])
    }

    func testAForwardsWordsAreItsBody() throws {
        let content = SealedContent(sentAt: 1, text: "пересланные слова", entities: [TextEntity(type: "italic", offset: 0, length: 5)], forward: .init(fromName: "Аня"))
        var message = sealed()
        try SealedContent(decoding: try content.encoded()).apply(to: &message)
        XCTAssertEqual(message.forward_sender_name, "Аня")
        XCTAssertEqual(message.forward_text, "пересланные слова")
        XCTAssertEqual(message.forward_entities, [TextEntity(type: "italic", offset: 0, length: 5)])
        XCTAssertEqual(message.text, "")
        XCTAssertFalse(message.editable)
    }

    func testAStickerAnAppAndAStory() throws {
        let content = SealedContent(sentAt: 1, sticker: StickerRef(set: "birds", name: "hello", emoji: "👋"),
                                    app: AppRef(id: "0123456789abcdefghijkl", name: "Четыре цвета", start: "room_7"),
                                    story: StoryRef(user_id: "42", story_id: "77", kind: "reply"))
        var message = sealed()
        try SealedContent(decoding: try content.encoded()).apply(to: &message)
        XCTAssertEqual(message.sticker, StickerRef(set: "birds", name: "hello", emoji: "👋"))
        XCTAssertEqual(message.app?.start, "room_7")
        XCTAssertEqual(message.story, StoryRef(user_id: "42", story_id: "77", kind: "reply"))
    }

    /// An invitation to a community: the card is the block's, the answer the server's — and
    /// only for the community the block names; a sealed message the block does not make one gets no card from the server.
    func testAnInvitationsCardIsTheBlocksAndOnlyItsAnswerTheServers() throws {
        let card = SealedContent.Invite(spaceID: "5", code: "AbCdEfGhIjKlMnOpQrStUv", title: "Клуб", photo: "42")
        let content = try SealedContent(decoding: try SealedContent(sentAt: 1, text: "Вступайте: https://zeyt.me/join/AbCdEfGhIjKlMnOpQrStUv", invite: card).encoded())
        XCTAssertEqual(content.invite, card)

        // Not answered yet, the server's row not there yet: the card, no answer.
        var fresh = sealed()
        content.apply(to: &fresh)
        XCTAssertEqual(fresh.invite, SpaceInviteInfo(space_id: "5", code: "AbCdEfGhIjKlMnOpQrStUv", title: "Клуб", photo: "42", recipient_id: ""))
        XCTAssertEqual(fresh.text, "Вступайте: https://zeyt.me/join/AbCdEfGhIjKlMnOpQrStUv", "an app without the card shows the link")

        // The server's row beside it: its answer and who may give it; its own name and photo are not taken.
        var answered = sealed()
        answered.invite = SpaceInviteInfo(space_id: "5", code: "ZzZzZzZzZzZzZzZzZzZzZz", title: "Другое", photo: "99", recipient_id: "9", answer: "joined")
        content.apply(to: &answered)
        XCTAssertEqual(answered.invite, SpaceInviteInfo(space_id: "5", code: "AbCdEfGhIjKlMnOpQrStUv", title: "Клуб", photo: "42", recipient_id: "9", answer: "joined"))

        // A row of another community says nothing of this one.
        var other = sealed()
        other.invite = SpaceInviteInfo(space_id: "6", code: "ZzZzZzZzZzZzZzZzZzZzZz", title: "Другое", recipient_id: "9", answer: "declined")
        content.apply(to: &other)
        XCTAssertEqual(other.invite?.space_id, "5")
        XCTAssertNil(other.invite?.answer)

        // The server cannot make a card of a sealed message that is no invitation.
        var plain = sealed()
        plain.invite = SpaceInviteInfo(space_id: "5", code: "AbCdEfGhIjKlMnOpQrStUv", title: "Клуб", recipient_id: "9")
        try SealedContent(decoding: try SealedContent(sentAt: 1, text: "привет").encoded()).apply(to: &plain)
        XCTAssertNil(plain.invite)

        // A card no honest app makes draws none: a code that is not a link's, a community with no id.
        var bad = Zeyt_Content_V1_ZeytContent()
        bad.text = "x"; bad.invite.spaceID = 5; bad.invite.code = "../../etc"; bad.invite.title = "Клуб"
        XCTAssertNil(try SealedContent(decoding: try bad.serializedData()).invite)
        bad.invite.spaceID = 0; bad.invite.code = "AbCdEfGhIjKlMnOpQrStUv"
        XCTAssertNil(try SealedContent(decoding: try bad.serializedData()).invite)
    }

    func testWhatIsNotAContentIsRefusedAndAnUnknownKindAsksToUpdate() throws {
        XCTAssertThrowsError(try SealedContent(decoding: Data([0xff, 0xff, 0xff])))
        // A content of a later version: only a field this version does not know (number 900, a string).
        let later = try SealedContent(decoding: data("c2380568656c6c6f"))
        var message = sealed()
        later.apply(to: &message)
        XCTAssertTrue(message.isUnsupported, "drawn as the notice with «Обновить»")
        // A file whose description is out of bounds draws no file.
        var broken = photo
        broken.key = "AAAA"
        var withFile = sealed()
        try SealedContent(decoding: try SealedContent(sentAt: 1, text: "подпись", files: [broken]).encoded()).apply(to: &withFile)
        XCTAssertNil(withFile.file)
        XCTAssertEqual(withFile.text, "подпись")
    }

    /// The server cannot redate an honest message unnoticed: when its time is
    /// earlier than the signed one by more than five minutes, or later by more than a day, the message shows the
    /// sender's time and says so.
    func testAServerTimeFarFromTheSignedOneIsNotBelieved() throws {
        func opened(signed: Double, server: Double, edit: Bool = false) -> Message {
            var content = SealedContent(sentAt: UInt64(signed * 1000), text: "x")
            if edit { content.editOf = "m0" }
            var message = Message(id: "9001", conversation_id: "7001", sender_id: "2", text: "", created_at: server)
            content.apply(to: &message)
            return message
        }
        let on = opened(signed: 1_000_000, server: 1_000_002)
        XCTAssertNil(on.delayed); XCTAssertEqual(on.created_at, 1_000_002)
        // A message that waited in a queue for hours is still within the day.
        XCTAssertNil(opened(signed: 1_000_000, server: 1_000_000 + 23 * 3600).delayed)
        XCTAssertNil(opened(signed: 1_000_000, server: 1_000_000 - 4 * 60).delayed, "clocks differ by minutes")
        // Dated before it was written, or held back for days.
        let early = opened(signed: 1_000_000, server: 1_000_000 - 6 * 60)
        XCTAssertEqual(early.delayed, true); XCTAssertEqual(early.created_at, 1_000_000)
        let late = opened(signed: 1_000_000, server: 1_000_000 + 25 * 3600)
        XCTAssertEqual(late.delayed, true); XCTAssertEqual(late.created_at, 1_000_000)
        // An edit is signed when it is made: the message keeps its own time.
        XCTAssertNil(opened(signed: 2_000_000, server: 1_000_000, edit: true).delayed)
    }

    func testAPollAndAVoteComeBackAndWhatNoHonestAppSendsIsNotTaken() throws {
        let poll = SealedContent.SealedPoll(question: "Викторина", options: ["А", "Б"], quiz: true, correctOption: 1, explanation: "Потому что", closesAt: 9_000)
        let read = try SealedContent(decoding: SealedContent(sentAt: 1, poll: poll).encoded())
        XCTAssertEqual(read.poll, poll)
        var message = sealed()
        read.apply(to: &message)
        XCTAssertEqual(message.poll?.question, "Викторина")
        XCTAssertEqual(message.poll?.anonymous, false)
        XCTAssertEqual(message.poll?.quiz, true)
        // A quiz always has one answer; a vote takes options that are there, once each, one of a single-choice poll.
        XCTAssertNil(poll.valid([0, 1]))
        XCTAssertNil(poll.valid([2]))
        XCTAssertNil(poll.valid([1, 1]))
        XCTAssertEqual(poll.valid([1]), [1])
        XCTAssertTrue(poll.takes(9_000)); XCTAssertFalse(poll.takes(9_001))
        // One option, or a quiz without its answer, is not a poll.
        var one = Zeyt_Content_V1_ZeytContent(); one.poll.question = "?"; one.poll.options = ["А"]
        XCTAssertNil(try SealedContent(decoding: one.serializedData()).poll)
        var noAnswer = Zeyt_Content_V1_ZeytContent(); noAnswer.poll.question = "?"; noAnswer.poll.options = ["А", "Б"]; noAnswer.poll.quiz = true
        XCTAssertNil(try SealedContent(decoding: noAnswer.serializedData()).poll)

        let vote = try XCTUnwrap(SealedContent.reactions(SealedContent.reactions(on: "m", emoji: ["👍"], choices: [1], votedAt: 5, revision: 7)))
        XCTAssertEqual(vote.choices, [1]); XCTAssertEqual(vote.votedAt, 5); XCTAssertEqual(vote.castAt, 5)
        // A vote never counts as cast later than its set, nor earlier than the set says when it names no time.
        let late = try XCTUnwrap(SealedContent.reactions(SealedContent.reactions(on: "m", emoji: [], choices: [0], votedAt: 50, revision: 7)))
        XCTAssertEqual(late.castAt, 7)
        let plain = try XCTUnwrap(SealedContent.reactions(SealedContent.reactions(on: "m", emoji: ["👍"], revision: 7)))
        XCTAssertEqual(plain.choices, []); XCTAssertNil(plain.votedAt)
    }

    func testTheRingVersionOfABlockIsReadFromItsHeader() {
        XCTAssertEqual(SealedChats.ringVersion(of: Data([1, 0, 0, 1, 2, 9, 9])), 258)
        XCTAssertNil(SealedChats.ringVersion(of: Data([1, 0, 0])))
    }
}
