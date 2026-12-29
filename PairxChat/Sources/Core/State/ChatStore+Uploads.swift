import Foundation

// Which way a message's files go. The media storage takes them encrypted by this phone; the chat's own uploads take them as they
// are. What may not be seen never goes the second way: it is asked before each file, and once more by the upload itself, after
// its last wait (`MediaClient`).

enum UploadRoute { case storage, open }

/// A file for the chat's own uploads, as it is.
enum OpenFile {
    case photo(id: String, jpeg: Data)
    case media(MediaDraft)
}

extension ChatStore {
    /// The way of one file of `item`, asked anew before each: the chat may have turned protected while the one before went
    /// up. It is decided by what the server last offered — a connection lost meanwhile offers nothing, and that is no server
    /// without the storage.
    func uploadRoute(_ item: PendingMessage) throws -> UploadRoute {
        let protected = try sealedInto(item.conversation, marked: item.sealed == true, shared: item.shared == true) != nil
        if storageOffered { return .storage }
        // Its files go to the media storage, encrypted; there is nowhere else for them.
        if protected, guardsChats { throw ChatError.server(code: 0, message: Strings.Store.attachmentsLater, reason: ChatError.lasting) }
        return .open
    }

    /// Nothing that is not for everyone's eyes goes to the server as it is: not into a chat that is protected, or of which
    /// this device does not know it yet, nor what was once written for one. It goes again by itself, sealed.
    func mayGoOpen(_ conversation: String, marked: Bool, shared: Bool) throws {
        guard guardsChats else { return }
        guard !marked, !protectedChats.holds(conversation) else { throw ChatError.server(code: 0, message: Strings.Store.sendInterrupted) }
        guard case .open = sealing(conversation, marked: marked, shared: shared) else { throw Self.waits }
    }

    /// The only way from here to the chat's own uploads.
    func uploadOpen(_ file: OpenFile, conversation: String, marked: Bool, shared: Bool, progress: UploadProgress? = nil) async throws {
        try mayGoOpen(conversation, marked: marked, shared: shared)
        if let demoMedia {
            switch file {
            case .photo(let id, let jpeg): demoMedia.put(photo: id, jpeg: jpeg)
            case .media(let draft): demoMedia.put(media: draft)
            }
            return
        }
        guard let media else { return }
        let allowed: @MainActor () throws -> Void = { [weak self] in
            guard let self else { throw ChatError.cancelled }
            try self.mayGoOpen(conversation, marked: marked, shared: shared)
        }
        switch file {
        case .photo(let id, let jpeg): try await media.uploadPhoto(id: id, conversation: conversation, jpeg: jpeg, progress: progress, allowed: allowed)
        case .media(let draft): try await media.uploadMedia(draft, conversation: conversation, progress: progress, allowed: allowed)
        }
    }
    /// The same for a file of a queued message: a server that has the storage gets no message's file this way at all.
    func uploadOpen(_ file: OpenFile, of item: PendingMessage, progress: UploadProgress?) async throws {
        if demo == nil {
            guard connected else { throw ChatError.server(code: 0, message: Strings.Store.noConnection) }
            guard !storageOffered else { throw ChatError.server(code: 0, message: Strings.Store.sendInterrupted) }
        }
        try await uploadOpen(file, conversation: item.conversation, marked: item.sealed == true, shared: item.shared == true, progress: progress)
    }
}
