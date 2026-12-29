// Adapted from Oplexx Models/Post.swift
import Foundation

struct ReactionSummary: Codable, Equatable {
    let emoji: String
    var count: Int
    var me: Bool
    /// Who put it, newest first, when the chip shows them instead of the number (ChatViewStateBuilder.faces).
    var faces: [ReactionFace]? = nil
    /// In a group or a community's chat: the latest who put it, for the faces of the message menu's «N реакций».
    var recent: [ReactionFace]? = nil
}

/// A face on a reaction: the person, and their avatar when they have one.
struct ReactionFace: Codable, Equatable {
    let id: String
    let name: String
    var avatar: String?
}

struct LinkPreviewResponse: Codable {
    let success: Bool
    var title: String?
    var description: String?
    var image: String?
    var siteName: String?
    var url: String?

    enum CodingKeys: String, CodingKey {
        case success, title, description, image, url
        case siteName = "site_name"
    }
}
