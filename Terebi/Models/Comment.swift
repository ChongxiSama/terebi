import Foundation

struct CommentListDTO: Decodable, Sendable {
    let page: CommentPageDTO?
    let cursor: CommentCursorDTO?
    let replies: [CommentDTO]?
    let topContainer: CommentTopDTO?
    let upper: CommentUpperDTO?
    let topReplies: [CommentDTO]?

    var top: CommentDTO? {
        topContainer?.upper ?? topContainer?.admin
    }

    enum CodingKeys: String, CodingKey {
        case page
        case cursor
        case replies
        case topContainer = "top"
        case upper
        case topReplies = "top_replies"
    }
}

struct CommentCursorDTO: Decodable, Sendable {
    let isEnd: Bool?
    let allCount: FlexibleInt?
    let paginationReply: CommentPaginationReplyDTO?

    enum CodingKeys: String, CodingKey {
        case isEnd = "is_end"
        case allCount = "all_count"
        case paginationReply = "pagination_reply"
    }
}

struct CommentPaginationReplyDTO: Decodable, Sendable {
    let nextOffset: String?

    enum CodingKeys: String, CodingKey {
        case nextOffset = "next_offset"
    }
}

struct CommentTopDTO: Decodable, Sendable {
    let admin: CommentDTO?
    let upper: CommentDTO?
    let vote: CommentDTO?
}

struct CommentUpperDTO: Decodable, Sendable {
    let top: CommentDTO?
}

struct CommentPageDTO: Decodable, Sendable {
    let count: FlexibleInt?
    let num: FlexibleInt?
    let size: FlexibleInt?
}

struct CommentDTO: Decodable, Sendable {
    let rpid: FlexibleInt?
    let like: FlexibleInt?
    let action: FlexibleInt?
    let ctime: FlexibleInt?
    let rcount: FlexibleInt?
    let root: FlexibleInt?
    let parent: FlexibleInt?
    let member: CommentMemberDTO?
    let content: CommentContentDTO?
    let replyControl: CommentReplyControlDTO?

    enum CodingKeys: String, CodingKey {
        case rpid, like, action, ctime, rcount, root, parent, member, content
        case replyControl = "reply_control"
    }
}

struct CommentReplyControlDTO: Decodable, Sendable {
    let location: String?
}

struct CommentMemberDTO: Decodable, Sendable {
    let mid: FlexibleInt?
    let uname: String?
    let avatar: String?
}

struct CommentContentDTO: Decodable, Sendable {
    let message: String?
    let emote: [String: CommentEmoteDTO]?
    let pictures: [CommentPictureDTO]?
}

struct CommentEmoteDTO: Decodable, Sendable {
    let text: String?
    let url: String?
}

struct CommentPictureDTO: Decodable, Sendable {
    let imgSrc: String?

    enum CodingKeys: String, CodingKey {
        case imgSrc = "img_src"
    }
}
