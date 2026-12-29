import Foundation

/// What a bubble shows of the message it answers: the author and the beginning of the message, or the part of it the
/// reply quotes, and for a message of another chat that chat.
struct ChatReplyInfo: Equatable {
    var sender: String
    var text: String
    var entities: [MessageTextEntity] = []
    var quote = false
    /// Where the quote starts in the message's text (UTF-16), to light it up there.
    var quoteOffset: Int? = nil
    /// The chat of a message elsewhere: its id, to open it there, and its name as the reply's sender saw it.
    var chatID: Int? = nil
    var chat: String? = nil

    /// The author, and after a dot the chat of a message elsewhere; a
    /// personal chat named as its author is not named twice.
    var title: String { chat.flatMap { $0 == sender ? nil : "\(sender) · \($0)" } ?? sender }
}
