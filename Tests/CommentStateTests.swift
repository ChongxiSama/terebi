import Foundation
import XCTest
@testable import Terebi

@MainActor
final class CommentStateTests: XCTestCase {
    func testSessionChangeReloadsTheSameCommentTarget() async {
        var session = UUID()
        var fetches = 0
        let model = CommentViewModel(
            fetchComments: { _, _, _, _ in
                fetches += 1
                return Self.emptyComments
            },
            currentAccount: { (42, session) }
        )
        await model.configure(oid: 1)
        await model.configure(oid: 1)
        XCTAssertEqual(fetches, 1)
        session = UUID()
        await model.configure(oid: 1)
        XCTAssertEqual(fetches, 2)
        XCTAssertEqual(model.state, .loaded)
    }

    func testVideoChangeDuringImageUploadCancelsSubmission() async {
        let upload = CommentPendingRequest<UploadedCommentImage>()
        let session = UUID()
        var submissions = 0
        let model = CommentViewModel(
            fetchComments: { _, _, _, _ in Self.emptyComments },
            uploadImage: { _ in try await upload.value() },
            submitComment: { _, _, _, _, _, _ in submissions += 1; return nil },
            currentAccount: { (42, session) }
        )
        await model.configure(oid: 1)
        let task = Task { await model.send("first video", images: [Self.image]) }
        await fulfillment(of: [upload.started], timeout: 2)
        await model.configure(oid: 2)
        upload.complete(Self.uploadedImage)
        let sent = await task.value
        XCTAssertFalse(sent)
        XCTAssertEqual(submissions, 0)
        XCTAssertNil(model.successMessage)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isSending)
    }

    func testAccountChangeDuringUploadCancelsSubmission() async {
        let upload = CommentPendingRequest<UploadedCommentImage>()
        var session = UUID()
        var submissions = 0
        let model = CommentViewModel(
            fetchComments: { _, _, _, _ in Self.emptyComments },
            uploadImage: { _ in try await upload.value() },
            submitComment: { _, _, _, _, _, _ in submissions += 1; return nil },
            currentAccount: { (42, session) }
        )
        await model.configure(oid: 1)
        let task = Task { await model.send("same user, old login", images: [Self.image]) }
        await fulfillment(of: [upload.started], timeout: 2)
        session = UUID()
        upload.complete(Self.uploadedImage)
        let sent = await task.value
        XCTAssertFalse(sent)
        XCTAssertEqual(submissions, 0)
        XCTAssertNil(model.successMessage)
    }

    func testOldSubmissionCannotClearNewSendingState() async {
        let oldRequest = CommentPendingRequest<Int64?>()
        let newRequest = CommentPendingRequest<Int64?>()
        let session = UUID()
        var targets: [Int64] = []
        let model = CommentViewModel(
            fetchComments: { _, _, _, _ in Self.emptyComments },
            submitComment: { oid, _, _, _, _, _ in
                targets.append(oid)
                return try await (oid == 1 ? oldRequest : newRequest).value()
            },
            currentAccount: { (42, session) }
        )
        await model.configure(oid: 1)
        let old = Task { await model.send("old") }
        await fulfillment(of: [oldRequest.started], timeout: 2)
        await model.configure(oid: 2)
        let latest = Task { await model.send("new") }
        await fulfillment(of: [newRequest.started], timeout: 2)
        oldRequest.complete(nil)
        let oldSent = await old.value
        XCTAssertFalse(oldSent)
        XCTAssertTrue(model.isSending)
        XCTAssertNil(model.successMessage)
        newRequest.complete(nil)
        let newSent = await latest.value
        XCTAssertTrue(newSent)
        XCTAssertFalse(model.isSending)
        XCTAssertEqual(targets, [1, 2])
        XCTAssertEqual(model.successMessage, "评论成功")
    }

    func testReplyUploadCannotFollowChangedCommentTarget() async {
        let upload = CommentPendingRequest<UploadedCommentImage>()
        let session = UUID()
        var submissions = 0
        let model = CommentViewModel(
            fetchComments: { _, _, _, _ in Self.emptyComments },
            uploadImage: { _ in try await upload.value() },
            submitComment: { _, _, _, _, _, _ in submissions += 1; return nil },
            currentAccount: { (42, session) }
        )
        await model.configure(oid: 1, type: 1)
        let comment = CommentDisplay(
            id: 11, memberMid: 7, userName: "Test", avatarURL: nil, message: "Reply here",
            emotes: [:], pictures: [], referencedBVIDs: [], timestamps: [], like: 0,
            isLiked: false, isDisliked: false, replyCount: 0, date: nil, location: nil,
            isTop: false, rootID: 11, parentID: 0, visibilityStatus: .normal
        )
        let task = Task { await model.sendReply("reply", to: comment, images: [Self.image]) }
        await fulfillment(of: [upload.started], timeout: 2)
        await model.configure(oid: 2, type: 17)
        upload.complete(Self.uploadedImage)
        let sent = await task.value
        XCTAssertFalse(sent)
        XCTAssertEqual(submissions, 0)
        XCTAssertNil(model.successMessage)
    }

    private static var emptyComments: CommentListDTO {
        CommentListDTO(page: nil, cursor: nil, replies: [], topContainer: nil, upper: nil, topReplies: nil)
    }

    private static var image: CommentDraftImage {
        CommentDraftImage(data: Data([1]), fileName: "test.jpg")
    }

    private static var uploadedImage: UploadedCommentImage {
        UploadedCommentImage(imageURL: "https://example.invalid/image.jpg", imageWidth: 1, imageHeight: 1, imageSize: 1)
    }
}

@MainActor
private final class CommentPendingRequest<Value: Sendable> {
    let started = XCTestExpectation(description: "Comment request started")
    private var continuation: CheckedContinuation<Value, Error>?

    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            started.fulfill()
        }
    }

    func complete(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
