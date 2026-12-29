import Foundation

/// What a message of a protected chat says, between the app's models and the
/// `ZeytContent` that libzeyt pads, signs and seals. The server never sees any of it: a sealed message comes from it
/// as an empty `Message` with a block, and `apply` fills it with what the block said — after which the rest of the app
/// reads it as any other message.
///
/// Everything here is the other person's word, as an open message's fields are: bounded and checked where it is drawn.
public struct SealedContent: Equatable, Sendable {
    /// The sender's clock when it was sealed, milliseconds Unix; of a scheduled message, when it is due.
    public var sentAt: UInt64
    public var text: String
    public var entities: [TextEntity]
    public var mentions: [Mention]
    public var reply: Reply?
    public var forward: Forward?
    /// The message's files: one, or an album's several.
    public var files: [MediaFile]
    public var linkPreview: LinkPreview?
    /// The card's picture, a file of its own.
    public var linkPhoto: MediaFile?
    public var sticker: StickerRef?
    public var app: AppRef?
    public var story: StoryRef?
    /// An edit: the `client_message_id` of the message it replaces.
    public var editOf: String?
    /// A poll of a group chat: its question and options; the votes are
    /// the people's reaction records, counted by the devices.
    public var poll: SealedPoll?
    /// Sent «через @бот»: the sender's word, as everything here — a reader shows the
    /// name it knows for that bot when it knows one (ChatStore+Sealed.swift).
    public var viaBot: ViaBot?
    /// An invitation to a community: the card is the inviter's word; what the
    /// invited person answered the server keeps beside the row (`Message.invite`).
    public var invite: Invite?

    /// The community an invitation is to, as the inviter's app sealed it.
    public struct Invite: Equatable, Sendable {
        public var spaceID: String
        public var code: String
        public var title: String
        public var photo: String?
        public init(spaceID: String, code: String, title: String, photo: String? = nil) {
            self.spaceID = spaceID; self.code = code; self.title = title; self.photo = photo
        }

        /// The other side's word, bounded as the server's card is; nil for one no honest app makes.
        init?(_ value: Zeyt_Content_V1_Invite) {
            guard value.spaceID > 0, Self.isCode(value.code) else { return nil }
            let photo = value.hasPhoto ? String(value.photo.prefix(64)) : nil
            self.init(spaceID: String(value.spaceID), code: value.code, title: String(value.title.prefix(128)), photo: photo?.isEmpty == false ? photo : nil)
        }

        var proto: Zeyt_Content_V1_Invite {
            var value = Zeyt_Content_V1_Invite()
            value.spaceID = Int64(spaceID) ?? 0; value.code = code; value.title = title
            if let photo { value.photo = photo }
            return value
        }

        /// A link's code as the server makes them (`space_invite_messages.code`).
        static func isCode(_ code: String) -> Bool {
            (20...32).contains(code.count) && code.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
        }
    }

    /// A poll as its author sealed it. Never anonymous: a signed vote shows who cast it.
    public struct SealedPoll: Equatable, Sendable {
        public var question: String
        public var options: [String]
        public var multiple: Bool
        public var quiz: Bool
        public var correctOption: Int?
        public var explanation: String?
        /// When it closes by itself, milliseconds Unix.
        public var closesAt: UInt64?
        /// Closed by its author's edit.
        public var closed: Bool
        public init(question: String, options: [String], multiple: Bool = false, quiz: Bool = false, correctOption: Int? = nil,
                    explanation: String? = nil, closesAt: UInt64? = nil, closed: Bool = false) {
            self.question = question; self.options = options; self.multiple = multiple; self.quiz = quiz; self.correctOption = correctOption
            self.explanation = explanation; self.closesAt = closesAt; self.closed = closed
        }

        /// A poll the composer filled: empty options dropped, the right answer counted among those left.
        public init(_ draft: PollDraft) {
            let kept = draft.options.enumerated().map { ($0.offset, $0.element.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$0.1.isEmpty }
            self.init(question: draft.question.trimmingCharacters(in: .whitespacesAndNewlines), options: kept.map(\.1),
                      multiple: draft.multiple && !draft.quiz, quiz: draft.quiz,
                      correctOption: draft.quiz ? kept.firstIndex { $0.0 == draft.correct_option } ?? 0 : nil,
                      explanation: draft.quiz ? draft.explanation.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } : nil,
                      closesAt: draft.closes_at.map { UInt64(max(0, $0 * 1000)) })
        }

        /// The other side's word, bounded as the server bounds an open poll; nil for one no honest app makes.
        init?(_ value: Zeyt_Content_V1_Poll) {
            let options = value.options.map { String($0.prefix(100)) }
            guard !value.question.isEmpty, (2...10).contains(options.count) else { return nil }
            let correct = value.hasCorrectOption ? Int(value.correctOption) : nil
            if value.quiz, !(0..<options.count).contains(correct ?? -1) { return nil }
            self.init(question: String(value.question.prefix(255)), options: options, multiple: value.multiple && !value.quiz, quiz: value.quiz,
                      correctOption: value.quiz ? correct : nil, explanation: value.quiz && value.hasExplanation ? String(value.explanation.prefix(200)) : nil,
                      closesAt: value.hasClosesAt ? value.closesAt : nil, closed: value.closed)
        }

        var proto: Zeyt_Content_V1_Poll {
            var value = Zeyt_Content_V1_Poll()
            value.question = question; value.options = options; value.multiple = multiple; value.quiz = quiz
            if let correctOption { value.correctOption = UInt32(clamping: correctOption) }
            if let explanation { value.explanation = explanation }
            if let closesAt { value.closesAt = closesAt }
            value.closed = closed
            return value
        }

        /// Whether a vote of `revision` (milliseconds Unix, signed) still counts: made before it ended by itself.
        public func takes(_ revision: UInt64) -> Bool { closesAt.map { revision <= $0 } ?? true }

        /// The choices of a vote as this poll takes them; nil for a vote no honest app casts.
        public func valid(_ choices: [Int]) -> [Int]? {
            let unique = Array(Set(choices)).sorted()
            guard unique.count == choices.count, unique.allSatisfy({ (0..<options.count).contains($0) }) else { return nil }
            if !multiple && unique.count > 1 { return nil }
            return unique
        }
    }

    /// The message a reply answers, as its sender saw it.
    public struct Reply: Equatable, Sendable {
        public var messageID: String
        public var clientMessageID: String?
        public var authorName: String?
        public var preview: String?
        public var previewEntities: [TextEntity]
        public var quote: Bool
        public var quoteOffset: Int?
        public var conversationID: String?
        public var conversationName: String?
        public init(messageID: String, clientMessageID: String? = nil, authorName: String? = nil, preview: String? = nil, previewEntities: [TextEntity] = [],
                    quote: Bool = false, quoteOffset: Int? = nil, conversationID: String? = nil, conversationName: String? = nil) {
            self.messageID = messageID; self.clientMessageID = clientMessageID; self.authorName = authorName; self.preview = preview
            self.previewEntities = previewEntities; self.quote = quote; self.quoteOffset = quoteOffset
            self.conversationID = conversationID; self.conversationName = conversationName
        }
    }

    /// Where a forwarded message came from, as the forwarder's app tells it.
    public struct Forward: Equatable, Sendable {
        public var fromName: String?
        public init(fromName: String? = nil) { self.fromName = fromName }
    }

    public init(sentAt: UInt64, text: String = "", entities: [TextEntity] = [], mentions: [Mention] = [], reply: Reply? = nil, forward: Forward? = nil,
                files: [MediaFile] = [], linkPreview: LinkPreview? = nil, linkPhoto: MediaFile? = nil, sticker: StickerRef? = nil, app: AppRef? = nil,
                story: StoryRef? = nil, editOf: String? = nil, poll: SealedPoll? = nil, invite: Invite? = nil) {
        self.sentAt = sentAt; self.text = text; self.entities = entities; self.mentions = mentions; self.reply = reply; self.forward = forward
        self.files = files; self.linkPreview = linkPreview; self.linkPhoto = linkPhoto; self.sticker = sticker; self.app = app; self.story = story
        self.editOf = editOf; self.poll = poll; self.invite = invite
    }

    public enum Failure: Error, Equatable {
        /// Bytes that are not a `ZeytContent`.
        case malformed
    }

    // MARK: Bytes

    /// The content as libzeyt seals it.
    public func encoded() throws -> Data {
        var out = Zeyt_Content_V1_ZeytContent()
        out.sentAt = sentAt
        out.text = text
        out.entities = entities.map(Self.entity)
        out.mentions = mentions.compactMap { mention in
            guard let user = Int64(mention.user_id) else { return nil }
            var value = Zeyt_Content_V1_Mention()
            value.userID = user; value.offset = Int32(clamping: mention.offset); value.length = Int32(clamping: mention.length)
            return value
        }
        if let reply {
            var value = Zeyt_Content_V1_Reply()
            value.messageID = Int64(reply.messageID) ?? 0
            if let id = reply.clientMessageID { value.clientMessageID = id }
            if let name = reply.authorName { value.authorName = name }
            if let preview = reply.preview { value.preview = preview }
            value.previewEntities = reply.previewEntities.map(Self.entity)
            if reply.quote { value.quote = true }
            if let offset = reply.quoteOffset { value.quoteOffset = Int32(clamping: offset) }
            if let chat = reply.conversationID.flatMap({ Int64($0) }) { value.conversationID = chat }
            if let name = reply.conversationName { value.conversationName = name }
            out.reply = value
        }
        if let forward {
            var value = Zeyt_Content_V1_Forward()
            if let name = forward.fromName { value.fromName = name }
            out.forward = value
        }
        out.media = try files.map(Self.file)
        if let card = linkPreview {
            var value = Zeyt_Content_V1_LinkPreview()
            value.url = card.url
            if let site = card.site_name { value.siteName = site }
            if let title = card.title { value.title = title }
            if let description = card.description { value.description_p = description }
            if let photo = linkPhoto { value.photo = try Self.file(photo) }
            out.linkPreview = value
        }
        if let sticker {
            var value = Zeyt_Content_V1_Sticker()
            value.set = sticker.set; value.name = sticker.name; value.emoji = sticker.emoji; value.video = sticker.video
            if let file = sticker.file { value.file = file }
            out.sticker = value
        }
        if let app {
            var value = Zeyt_Content_V1_App()
            value.id = app.id; value.name = app.name
            if let start = app.start { value.start = start }
            out.app = value
        }
        if let story, let user = Int64(story.user_id), let id = Int64(story.story_id) {
            var value = Zeyt_Content_V1_Story()
            value.userID = user; value.storyID = id; value.kind = story.kind
            out.story = value
        }
        if let editOf { out.editOf = editOf }
        if let poll { out.poll = poll.proto }
        if let invite, Int64(invite.spaceID) != nil, Invite.isCode(invite.code) { out.invite = invite.proto }
        if let viaBot, viaBot.valid {
            var value = Zeyt_Content_V1_ViaBot()
            value.botID = UInt64(viaBot.id); value.username = viaBot.username
            out.viaBot = value
        }
        return try out.serializedData()
    }

    /// Reads what libzeyt opened. Fields this version does not know are let be; a content with none it knows leaves
    /// an empty message, which the chat draws as «Обновите приложение» (`Message.isUnsupported`).
    public init(decoding data: Data) throws {
        guard let read = try? Zeyt_Content_V1_ZeytContent(serializedBytes: data) else { throw Failure.malformed }
        sentAt = read.sentAt
        text = read.text
        entities = read.entities.map(Self.entity)
        mentions = read.mentions.map { Mention(user_id: String($0.userID), offset: Int($0.offset), length: Int($0.length)) }
        reply = read.hasReply ? Reply(
            messageID: String(read.reply.messageID),
            clientMessageID: read.reply.hasClientMessageID ? read.reply.clientMessageID : nil,
            authorName: read.reply.hasAuthorName ? read.reply.authorName : nil,
            preview: read.reply.hasPreview ? read.reply.preview : nil,
            previewEntities: read.reply.previewEntities.map(Self.entity),
            quote: read.reply.hasQuote && read.reply.quote,
            quoteOffset: read.reply.hasQuoteOffset ? Int(read.reply.quoteOffset) : nil,
            conversationID: read.reply.hasConversationID ? String(read.reply.conversationID) : nil,
            conversationName: read.reply.hasConversationName ? read.reply.conversationName : nil) : nil
        forward = read.hasForward ? Forward(fromName: read.forward.hasFromName ? read.forward.fromName : nil) : nil
        files = read.media.map(Self.file)
        if read.hasLinkPreview {
            let card = read.linkPreview
            linkPhoto = card.hasPhoto ? Self.file(card.photo) : nil
            linkPreview = LinkPreview(id: "", url: card.url, site_name: card.hasSiteName ? card.siteName : nil, title: card.hasTitle ? card.title : nil,
                                      description: card.hasDescription_p ? card.description_p : nil,
                                      photo: linkPhoto.flatMap { photo in
                                          guard let width = photo.width, let height = photo.height else { return nil }
                                          return LinkPreview.Photo(width: width, height: height)
                                      })
        } else {
            linkPreview = nil; linkPhoto = nil
        }
        sticker = read.hasSticker ? StickerRef(set: read.sticker.set, name: read.sticker.name, emoji: read.sticker.emoji,
                                               file: read.sticker.hasFile ? read.sticker.file : nil, video: read.sticker.video) : nil
        app = read.hasApp ? AppRef(id: read.app.id, name: read.app.name, start: read.app.hasStart ? read.app.start : nil) : nil
        story = read.hasStory ? StoryRef(user_id: String(read.story.userID), story_id: String(read.story.storyID), kind: read.story.kind) : nil
        editOf = read.hasEditOf ? read.editOf : nil
        poll = read.hasPoll ? SealedPoll(read.poll) : nil
        invite = read.hasInvite ? Invite(read.invite) : nil
        // A bot's id that is no account's, or a name no bot has, draws no mark.
        let via = read.hasViaBot && read.viaBot.botID <= UInt64(Int64.max) ? ViaBot(id: Int64(read.viaBot.botID), username: read.viaBot.username) : nil
        viaBot = via?.valid == true ? via : nil
    }

    /// The text of a message's notification (`notice`): sealed apart, with the notice key, so
    /// that the notification extension reads it without the chat's ring.
    public static func notice(_ text: String) throws -> Data {
        var out = Zeyt_Content_V1_ZeytContent()
        out.sentAt = UInt64(max(0, Date().timeIntervalSince1970 * 1000))
        out.notice = text
        return try out.serializedData()
    }

    /// A draft: the words and a revision that grows with every replacement, so that the server
    /// cannot bring an older draft back.
    public static func draft(_ text: String, revision: UInt64) throws -> Data {
        var out = Zeyt_Content_V1_ZeytContent()
        out.sentAt = revision; out.revision = revision; out.text = text
        return try out.serializedData()
    }

    public static func draft(_ data: Data) -> (text: String, revision: UInt64)? {
        guard let read = try? Zeyt_Content_V1_ZeytContent(serializedBytes: data), read.revision > 0 else { return nil }
        return (read.text, read.revision)
    }

    /// A personal name and note for another person: a record of kind
    /// `contact` in the account's own group, replaced whole; `revision` grows with every replacement.
    public static func contact(account: String, name: String?, note: String?, revision: UInt64) throws -> Data {
        var out = Zeyt_Content_V1_ZeytContent()
        out.sentAt = revision; out.revision = revision
        var value = Zeyt_Content_V1_Contact()
        value.accountID = account
        if let name { value.name = name }
        if let note { value.note = note }
        out.contact = value
        return try out.serializedData()
    }

    /// A personal name record's content; nil for bytes that are not one.
    public static func contact(_ data: Data) -> (account: String, name: String?, note: String?, revision: UInt64)? {
        guard let read = try? Zeyt_Content_V1_ZeytContent(serializedBytes: data), read.hasContact, read.revision > 0,
              !read.contact.accountID.isEmpty else { return nil }
        let contact = read.contact
        return (contact.accountID, contact.hasName ? contact.name : nil, contact.hasNote ? contact.note : nil, read.revision)
    }

    /// What a notice says; nil when the bytes are not one.
    public static func noticeText(_ data: Data) -> String? {
        guard let read = try? Zeyt_Content_V1_ZeytContent(serializedBytes: data), read.hasNotice else { return nil }
        return read.notice
    }

    /// A person's whole reaction set on one message: the message by the `client_message_id`
    /// its author signed, so that the server cannot move the reactions to another; `revision` grows with every
    /// replacement, so that it cannot bring an older set back.
    /// On a poll the set carries the person's vote too (`choices`), replaced whole with the rest.
    public static func reactions(on clientMessageID: String, emoji: [String], choices: [Int] = [], votedAt: UInt64? = nil, revision: UInt64) throws -> Data {
        var out = Zeyt_Content_V1_ZeytContent()
        out.revision = revision
        var value = Zeyt_Content_V1_Reaction()
        value.clientMessageID = clientMessageID; value.emoji = emoji
        value.pollChoices = choices.map { UInt32(clamping: $0) }
        if !choices.isEmpty, let votedAt { value.votedAt = votedAt }
        out.reaction = value
        return try out.serializedData()
    }

    public struct Reactions: Equatable, Sendable {
        public var clientMessageID: String
        public var emoji: [String]
        /// A vote on a poll: the options' numbers from 0, as sent; the poll checks them (`SealedPoll.valid`).
        public var choices: [Int]
        /// When the vote was cast, signed; never later than the set itself.
        public var votedAt: UInt64?
        public var revision: UInt64
        public init(clientMessageID: String, emoji: [String], choices: [Int] = [], votedAt: UInt64? = nil, revision: UInt64) {
            self.clientMessageID = clientMessageID; self.emoji = emoji; self.choices = choices; self.votedAt = votedAt; self.revision = revision
        }
        /// When the vote counts as cast: its own time, or the set's when it names none.
        public var castAt: UInt64 { min(votedAt ?? revision, revision) }
    }

    /// A group chat's name, description and photo: the record of kind
    /// `profile`. The photo is a file of the chat's media storage, its key inside.
    public struct Profile: Equatable, Sendable {
        public var title: String
        public var about: String?
        public var photo: MediaFile?
        public init(title: String, about: String? = nil, photo: MediaFile? = nil) { self.title = title; self.about = about; self.photo = photo }
    }

    public static func profile(_ profile: Profile, sentAt: UInt64 = UInt64(max(0, Date().timeIntervalSince1970 * 1000))) throws -> Data {
        var out = Zeyt_Content_V1_ZeytContent()
        out.sentAt = sentAt
        var value = Zeyt_Content_V1_GroupProfile()
        value.title = String(profile.title.prefix(128))
        if let about = profile.about, !about.isEmpty { value.about = String(about.prefix(255)) }
        if let photo = profile.photo { value.photo = try file(photo) }
        out.profile = value
        return try out.serializedData()
    }

    /// The other side's word together with its signed `sent_at` (ms Unix), bounded as an open group's name and description are.
    public static func profileWithTime(_ data: Data) -> (profile: Profile, sentAt: UInt64)? {
        guard let content = try? Zeyt_Content_V1_ZeytContent(serializedBytes: data), content.hasProfile else { return nil }
        let value = content.profile
        return (Profile(title: String(value.title.prefix(128)), about: value.hasAbout ? String(value.about.prefix(255)) : nil,
                        photo: value.hasPhoto ? file(value.photo) : nil), content.sentAt)
    }

    /// The other side's word, bounded as an open group's name and description are.
    public static func profile(_ data: Data) -> Profile? { profileWithTime(data)?.profile }

    /// What a reaction record says; nil when the bytes are not one. At most three of a person, as the open chats'.
    public static func reactions(_ data: Data) -> Reactions? {
        guard let read = try? Zeyt_Content_V1_ZeytContent(serializedBytes: data), read.hasReaction else { return nil }
        var seen = Set<String>()
        let emoji = read.reaction.emoji.filter { !$0.isEmpty && $0.utf8.count <= 64 && seen.insert($0).inserted }.prefix(3)
        return Reactions(clientMessageID: read.reaction.clientMessageID, emoji: Array(emoji),
                         choices: read.reaction.pollChoices.prefix(10).map { Int($0) },
                         votedAt: read.reaction.hasVotedAt ? read.reaction.votedAt : nil, revision: read.revision)
    }

    // MARK: The message

    /// Fills a sealed message — as the server gave it: who, where, when, and no words — with what its block said.
    /// A forward's words are its body, as an open forward's are (`forward_text`).
    /// How far the server's time may be from the signed one before the message says so: the server cannot redate an
    /// honest message unnoticed.
    public static let earliest: Double = 5 * 60, latest: Double = 24 * 60 * 60

    public func apply(to message: inout Message) {
        // An edit is signed when it was made, not when the message was: its time is not the message's.
        if editOf == nil, sentAt > 0, message.created_at > 0 {
            let signed = Double(sentAt) / 1000
            if message.created_at < signed - Self.earliest || message.created_at > signed + Self.latest {
                message.created_at = signed.rounded(.down)
                message.delayed = true
            }
        }
        if let forward {
            message.forward_sender_name = forward.fromName ?? ""
            message.forward_text = text
            message.forward_entities = entities.isEmpty ? nil : entities
            message.text = ""
            message.entities = nil
        } else {
            message.text = text
            message.entities = entities.isEmpty ? nil : entities
        }
        message.mentions = mentions.isEmpty ? nil : mentions
        if let reply {
            message.reply_to_id = reply.messageID
            message.reply_preview = QuotePreview(id: reply.messageID, sender_name: reply.authorName ?? "", text: reply.preview ?? "",
                                                 entities: reply.previewEntities.isEmpty ? nil : reply.previewEntities,
                                                 quote: reply.quote ? true : nil, quote_offset: reply.quoteOffset,
                                                 conversation_id: reply.conversationID, conversation_name: reply.conversationName)
        }
        // A description out of bounds draws no file, as an open message's (`MediaFile.valid`).
        // An album is one message with several files: photos and videos only, ten at most, as the server's album.
        let shown = files.filter(\.valid)
        let album = shown.count > 1 && shown.count <= OutboxLimits.albumItems && shown.count == files.count
            && shown.allSatisfy { $0.isPhoto || $0.attachment?.kind == .video }
        message.file = shown.first
        message.files = album ? shown : nil
        // A reader keeps the key of a file it was shown, for the downloads — as for an open message's (`MediaFile`).
        for file in album ? shown : Array(shown.prefix(1)) { EncryptedFiles.shared.remember(file) }
        message.link_preview = linkPreview.flatMap { $0.showable ? $0 : nil }
        message.link_photo = message.link_preview?.photo != nil ? linkPhoto.flatMap { $0.valid && $0.isPhoto ? $0 : nil } : nil
        if let photo = message.link_photo { EncryptedFiles.shared.remember(photo) }
        message.sticker = sticker
        message.app = app
        message.story = story
        message.via_bot = viaBot
        // The card is the block's; the server adds nothing to a sealed message but the answer it keeps beside an
        // invitation, which counts only for the community the block names.
        if let invite {
            let row = message.invite?.space_id == invite.spaceID ? message.invite : nil
            message.invite = SpaceInviteInfo(space_id: invite.spaceID, code: invite.code, title: invite.title, photo: invite.photo,
                                             recipient_id: row?.recipient_id ?? "", answer: row?.answer)
        } else {
            message.invite = nil
        }
        // The votes are counted apart, from the people's reaction records (ChatStore+SealedPolls.swift).
        if let poll {
            message.text = poll.question
            message.entities = nil
            message.poll = Poll(id: message.id, question: poll.question,
                                options: poll.options.enumerated().map { .init(text: $0.element, correct: poll.correctOption == $0.offset) },
                                anonymous: false, multiple: poll.multiple, quiz: poll.quiz, explanation: poll.explanation,
                                closed: poll.closed || (poll.closesAt.map { Double($0) / 1000 <= Date().timeIntervalSince1970 } ?? false),
                                closes_at: poll.closesAt.map { Double($0) / 1000 })
        }
    }

    // MARK: Parts

    private static func entity(_ entity: TextEntity) -> Zeyt_Content_V1_TextEntity {
        var value = Zeyt_Content_V1_TextEntity()
        value.type = entity.type; value.offset = Int32(clamping: entity.offset); value.length = Int32(clamping: entity.length)
        if let url = entity.url { value.url = url }
        if let language = entity.language { value.language = language }
        return value
    }

    private static func entity(_ entity: Zeyt_Content_V1_TextEntity) -> TextEntity {
        TextEntity(type: entity.type, offset: Int(entity.offset), length: Int(entity.length), url: entity.hasURL ? entity.url : nil,
                   language: entity.hasLanguage ? entity.language : nil)
    }

    private static func file(_ file: MediaFile) throws -> Zeyt_Content_V1_MediaFile {
        guard let key = Data(base64Encoded: file.key), let hash = Data(base64Encoded: file.sha256) else { throw Failure.malformed }
        var value = Zeyt_Content_V1_MediaFile()
        value.object = file.object; value.key = key; value.sha256 = hash; value.size = UInt64(max(0, file.size))
        value.kind = file.kind; value.mime = file.mime
        if let name = file.name { value.name = name }
        if let width = file.width { value.width = UInt32(clamping: width) }
        if let height = file.height { value.height = UInt32(clamping: height) }
        if let duration = file.duration_ms { value.durationMs = UInt32(clamping: duration) }
        value.waveform = (file.waveform ?? []).map { UInt32(clamping: $0) }
        if file.round == true { value.round = true }
        if let thumbnail = file.thumbnail, let thumbKey = Data(base64Encoded: thumbnail.key), let thumbHash = Data(base64Encoded: thumbnail.sha256) {
            var small = Zeyt_Content_V1_MediaFile()
            small.object = thumbnail.object; small.key = thumbKey; small.sha256 = thumbHash; small.size = UInt64(max(0, thumbnail.size))
            small.kind = thumbnail.kind; small.mime = thumbnail.mime
            if let width = thumbnail.width { small.width = UInt32(clamping: width) }
            if let height = thumbnail.height { small.height = UInt32(clamping: height) }
            value.thumbnail = small
        }
        if let placeholder = file.placeholder.flatMap({ Data(base64Encoded: $0) }) { value.placeholder = placeholder }
        return value
    }

    private static func file(_ file: Zeyt_Content_V1_MediaFile) -> MediaFile {
        let thumbnail: MediaThumbnail? = file.hasThumbnail ? MediaThumbnail(
            object: file.thumbnail.object.lowercased(), key: file.thumbnail.key.base64EncodedString(), sha256: file.thumbnail.sha256.base64EncodedString(),
            size: Int64(clamping: file.thumbnail.size), mime: file.thumbnail.mime,
            width: file.thumbnail.hasWidth ? Int(file.thumbnail.width) : nil, height: file.thumbnail.hasHeight ? Int(file.thumbnail.height) : nil) : nil
        return MediaFile(object: file.object.lowercased(), key: file.key.base64EncodedString(), sha256: file.sha256.base64EncodedString(),
                         size: Int64(clamping: file.size), kind: file.kind, mime: file.mime, name: file.hasName && !file.name.isEmpty ? file.name : nil,
                         width: file.hasWidth && file.width > 0 ? Int(file.width) : nil, height: file.hasHeight && file.height > 0 ? Int(file.height) : nil,
                         duration_ms: file.hasDurationMs && file.durationMs > 0 ? Int(file.durationMs) : nil,
                         waveform: file.waveform.isEmpty ? nil : file.waveform.map(Int.init), round: file.hasRound && file.round ? true : nil,
                         thumbnail: thumbnail, placeholder: file.hasPlaceholder && !file.placeholder.isEmpty ? file.placeholder.base64EncodedString() : nil)
    }
}
