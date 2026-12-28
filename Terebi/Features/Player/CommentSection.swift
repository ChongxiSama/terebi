import Observation
import PhotosUI
import SwiftUI
import UIKit

enum CommentVisibilityStatus: Equatable, Sendable {
    case normal
    case checking
    case visible
    case hidden
}

struct CommentTimestamp: Identifiable, Hashable, Sendable {
    let label: String
    let seconds: Double

    var id: String { "\(label)-\(Int(seconds))" }
}

struct CommentDraftImage: Identifiable, Equatable, Sendable {
    let id: UUID
    let data: Data
    let fileName: String

    init(id: UUID = UUID(), data: Data, fileName: String = "comment.jpg") {
        self.id = id
        self.data = data
        self.fileName = fileName
    }
}

struct CommentDisplay: Identifiable, Equatable, Sendable {
    let id: Int
    let memberMid: Int64?
    let userName: String
    let avatarURL: URL?
    let message: String
    let emotes: [String: URL]
    let pictures: [URL]
    let referencedBVIDs: [String]
    let timestamps: [CommentTimestamp]
    var like: Int
    var isLiked: Bool
    var isDisliked: Bool
    var replyCount: Int
    let date: Date?
    let location: String?
    let isTop: Bool
    let rootID: Int
    let parentID: Int
    var visibilityStatus: CommentVisibilityStatus
}

@MainActor
@Observable
final class CommentViewModel {
    private static var cachedEmotePackages: [CommentEmotePackage] = []

    private(set) var comments: [CommentDisplay] = []
    private(set) var total = 0
    private(set) var state: LoadState = .idle
    private(set) var sort = 2
    private(set) var isSending = false
    private(set) var hasMore = false
    private(set) var isLoadingMore = false
    private(set) var errorMessage: String?
    private(set) var successMessage: String?
    private(set) var ownerMid: Int64?
    private(set) var replies: [Int: [CommentDisplay]] = [:]
    private(set) var expandedReplies: Set<Int> = []
    private(set) var loadingReplies: Set<Int> = []
    private(set) var likingIDs: Set<Int> = []
    private(set) var dislikingIDs: Set<Int> = []
    private(set) var replyHasMore: [Int: Bool] = [:]
    private(set) var emotePackages: [CommentEmotePackage] = []
    private(set) var isLoadingEmotes = false
    var isEditingComment = false

    private var replyPage: [Int: Int] = [:]
    private var visibilityStatuses: [Int: CommentVisibilityStatus] = [:]
    private var visibilityTasks: [Int: Task<Void, Never>] = [:]

    private var oid: Int64 = 0
    private var commentType: Int = 1
    private var nextOffset = ""
    private var requestToken = 0
    private var configuredKey = ""

    private var contextID = UUID()
    private var submissionID: UUID?
    @ObservationIgnored private let fetchComments: @MainActor (Int64, Int, Int, String) async throws -> CommentListDTO
    @ObservationIgnored private let uploadImage: @MainActor (CommentDraftImage) async throws -> UploadedCommentImage
    @ObservationIgnored private let submitComment: @MainActor (Int64, Int, String, [UploadedCommentImage], Int?, Int?) async throws -> Int64?
    @ObservationIgnored private let currentAccount: @MainActor () -> (mid: Int64?, sessionID: UUID)

    private struct SubmissionContext {
        let oid: Int64
        let type: Int
        let id: UUID
        let account: Int64
        let sessionID: UUID
    }

    init(
        fetchComments: @escaping @MainActor (Int64, Int, Int, String) async throws -> CommentListDTO = {
            try await BiliAPI.comments(aid: $0, type: $1, sort: $2, offset: $3)
        },
        uploadImage: @escaping @MainActor (CommentDraftImage) async throws -> UploadedCommentImage = {
            try await BiliAPI.uploadCommentImage(data: $0.data, fileName: $0.fileName)
        },
        submitComment: @escaping @MainActor (Int64, Int, String, [UploadedCommentImage], Int?, Int?) async throws -> Int64? = { oid, type, text, images, root, parent in
            if let root, let parent {
                return try await BiliAPI.addReply(aid: oid, root: root, parent: parent, message: text, type: type, pictures: images)
            }
            return try await BiliAPI.addComment(aid: oid, message: text, type: type, pictures: images)
        },
        currentAccount: @escaping @MainActor () -> (mid: Int64?, sessionID: UUID) = {
            (AuthStore.shared.profile?.mid, AuthStore.shared.sessionID)
        }
    ) {
        self.fetchComments = fetchComments
        self.uploadImage = uploadImage
        self.submitComment = submitComment
        self.currentAccount = currentAccount
    }

    func configure(aid: Int64, ownerMid: Int64? = nil) async {
        await configure(oid: aid, type: 1, ownerMid: ownerMid)
    }

    func configure(oid: Int64, type: Int = 1, ownerMid: Int64? = nil) async {
        guard oid > 0 else { return }
        let key = "\(oid)-\(type)-\(currentAccount().sessionID)"
        if configuredKey == key, state == .loaded { return }
        if configuredKey != key {
            contextID = UUID()
            submissionID = nil
            isSending = false
            clearMessages()
        }
        configuredKey = key
        self.oid = oid
        self.commentType = type
        self.ownerMid = ownerMid
        cancelVisibilityTasks()
        visibilityStatuses = [:]
        await reload()
    }

    func loadEmotesIfNeeded() async {
        if !emotePackages.isEmpty { return }
        if !Self.cachedEmotePackages.isEmpty {
            emotePackages = Self.cachedEmotePackages
            return
        }
        guard !isLoadingEmotes else { return }
        isLoadingEmotes = true
        defer { isLoadingEmotes = false }
        let fetched = await BiliAPI.commentEmotePackages()
        if !fetched.isEmpty {
            Self.cachedEmotePackages = fetched
            emotePackages = fetched
        }
    }

    func changeSort(_ value: Int) async {
        guard value != sort else { return }
        sort = value
        replies = [:]
        expandedReplies = []
        replyPage = [:]
        replyHasMore = [:]
        await reload()
    }

    func reload() async {
        guard oid > 0 else { return }
        requestToken += 1
        let token = requestToken
        state = .loading
        nextOffset = ""
        hasMore = false
        isLoadingMore = false
        replies = [:]
        expandedReplies = []
        replyPage = [:]
        replyHasMore = [:]

        do {
            let data = try await fetchComments(oid, commentType, sort, "")
            guard token == requestToken else { return }
            let blocked = BlocklistStore.shared.blockedMIDs
            let top = data.top ?? data.upper?.top ?? data.topReplies?.first
            let rawTopDisplay = top.flatMap { Self.display($0, isTop: true, statusMap: visibilityStatuses) }
            let topDisplay: CommentDisplay? = rawTopDisplay.flatMap { item -> CommentDisplay? in
                if let mid = item.memberMid, blocked.contains(mid) { return nil }
                return item
            }
            let items = (data.replies ?? [])
                .compactMap { Self.display($0, statusMap: visibilityStatuses) }
                .filter { item in
                    guard let mid = item.memberMid else { return true }
                    return !blocked.contains(mid)
                }
            var merged: [CommentDisplay] = []
            if let topDisplay {
                merged.append(topDisplay)
            }
            merged.append(contentsOf: items.filter { $0.id != topDisplay?.id })
            comments = merged
            total = data.cursor?.allCount?.value ?? data.page?.count?.value ?? merged.count
            nextOffset = data.cursor?.paginationReply?.nextOffset ?? ""
            if let isEnd = data.cursor?.isEnd {
                hasMore = !isEnd
            } else {
                hasMore = comments.count < total
            }
            state = .loaded
        } catch {
            guard token == requestToken else { return }
            state = .failed(error.localizedDescription)
        }
    }

    func loadMore() async {
        guard oid > 0, hasMore, !isLoadingMore, state == .loaded else { return }
        let token = requestToken
        isLoadingMore = true
        defer {
            if token == requestToken {
                isLoadingMore = false
            }
        }

        do {
            let data = try await fetchComments(oid, commentType, sort, nextOffset)
            guard token == requestToken else { return }
            let blocked = BlocklistStore.shared.blockedMIDs
            let items = (data.replies ?? [])
                .compactMap { Self.display($0, statusMap: visibilityStatuses) }
                .filter { item in
                    guard let mid = item.memberMid else { return true }
                    return !blocked.contains(mid)
                }
            let existing = Set(comments.map(\.id))
            comments.append(contentsOf: items.filter { !existing.contains($0.id) })
            if let count = data.cursor?.allCount?.value {
                total = count
            }
            let newOffset = data.cursor?.paginationReply?.nextOffset ?? ""
            nextOffset = newOffset
            if let isEnd = data.cursor?.isEnd {
                hasMore = !isEnd && (!newOffset.isEmpty || !items.isEmpty)
            } else {
                hasMore = !items.isEmpty && comments.count < total
            }
        } catch {
            guard token == requestToken else { return }
            errorMessage = error.localizedDescription
        }
    }

    func toggleLike(_ comment: CommentDisplay) async {
        guard !likingIDs.contains(comment.id) else { return }
        likingIDs.insert(comment.id)
        defer { likingIDs.remove(comment.id) }

        let target = !comment.isLiked
        do {
            try await BiliAPI.setCommentLiked(aid: oid, rpid: Int64(comment.id), liked: target, type: commentType)
            updateLike(id: comment.id, liked: target)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleDislike(_ comment: CommentDisplay) async {
        guard !dislikingIDs.contains(comment.id) else { return }
        dislikingIDs.insert(comment.id)
        defer { dislikingIDs.remove(comment.id) }

        let target = !comment.isDisliked
        do {
            try await BiliAPI.dislikeComment(oid: oid, rpid: Int64(comment.id), type: commentType, disliked: target)
            updateDislike(id: comment.id, disliked: target)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleReplies(_ comment: CommentDisplay) async {
        guard comment.replyCount > 0 else { return }
        if expandedReplies.contains(comment.id) {
            expandedReplies.remove(comment.id)
            return
        }

        if replies[comment.id] == nil {
            loadingReplies.insert(comment.id)
            defer { loadingReplies.remove(comment.id) }
            do {
                let data = try await BiliAPI.replies(aid: oid, root: Int64(comment.id), page: 1, type: commentType)
                let items = (data.replies ?? []).compactMap { Self.display($0, statusMap: visibilityStatuses) }
                replies[comment.id] = items
                replyPage[comment.id] = 1
                let total = data.page?.count?.value ?? items.count
                replyHasMore[comment.id] = items.count < total
            } catch {
                errorMessage = error.localizedDescription
                return
            }
        }
        expandedReplies.insert(comment.id)
    }

    func loadMoreReplies(for comment: CommentDisplay) async {
        guard replyHasMore[comment.id] == true,
              let current = replyPage[comment.id],
              !loadingReplies.contains(comment.id)
        else { return }

        loadingReplies.insert(comment.id)
        defer { loadingReplies.remove(comment.id) }

        do {
            let next = current + 1
            let data = try await BiliAPI.replies(aid: oid, root: Int64(comment.id), page: next, type: commentType)
            let items = (data.replies ?? []).compactMap { Self.display($0, statusMap: visibilityStatuses) }
            let existing = Set((replies[comment.id] ?? []).map(\.id))
            replies[comment.id, default: []].append(contentsOf: items.filter { !existing.contains($0.id) })
            replyPage[comment.id] = next
            let total = data.page?.count?.value ?? 0
            let loaded = replies[comment.id]?.count ?? 0
            replyHasMore[comment.id] = !items.isEmpty && loaded < total
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func sendReply(_ text: String, to comment: CommentDisplay, images: [CommentDraftImage] = []) async -> Bool {
        await submit(text, images: images, replyTo: comment)
    }

    func deleteComment(_ comment: CommentDisplay) async {
        guard oid > 0 else { return }
        do {
            try await BiliAPI.deleteComment(aid: oid, rpid: Int64(comment.id), type: commentType)
            visibilityTasks[comment.id]?.cancel()
            visibilityTasks[comment.id] = nil
            visibilityStatuses[comment.id] = nil
            if let index = comments.firstIndex(where: { $0.id == comment.id }) {
                comments.remove(at: index)
                replies[comment.id] = nil
                expandedReplies.remove(comment.id)
                replyPage[comment.id] = nil
                replyHasMore[comment.id] = nil
                total = max(0, total - 1)
            } else {
                for key in replies.keys {
                    if let index = replies[key]?.firstIndex(where: { $0.id == comment.id }) {
                        replies[key]?.remove(at: index)
                        if let rootIndex = comments.firstIndex(where: { $0.id == key }) {
                            comments[rootIndex].replyCount = max(0, comments[rootIndex].replyCount - 1)
                        }
                        total = max(0, total - 1)
                        break
                    }
                }
            }
            successMessage = "已删除评论"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func send(_ text: String, images: [CommentDraftImage] = []) async -> Bool {
        await submit(text, images: images, replyTo: nil)
    }

    private func submit(_ text: String, images: [CommentDraftImage], replyTo comment: CommentDisplay?) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isSending, (!trimmed.isEmpty || !images.isEmpty), trimmed.count <= 1000, images.count <= 3, oid > 0 else { return false }
        let account = currentAccount()
        guard let mid = account.mid else {
            errorMessage = "请先登录"
            return false
        }
        let context = SubmissionContext(oid: oid, type: commentType, id: contextID, account: mid, sessionID: account.sessionID)
        let submission = UUID()
        submissionID = submission
        isSending = true
        defer {
            if submissionID == submission {
                submissionID = nil
                isSending = false
            }
        }

        do {
            let uploaded = try await uploadImages(images, context: context)
            try Task.checkCancellation()
            guard isCurrent(context) else { return false }
            let message = trimmed.isEmpty ? "图片评论" : trimmed
            let newRPID = try await submitComment(context.oid, context.type, message, uploaded, comment?.rootID, comment?.id)
            guard isCurrent(context), !Task.isCancelled else { return false }
            if let comment {
                if let index = comments.firstIndex(where: { $0.id == comment.rootID }) {
                    comments[index].replyCount += 1
                }
                if expandedReplies.contains(comment.rootID) {
                    await reloadReplies(for: comment.rootID)
                }
            } else {
                sort = 0
                await reload()
            }
            guard isCurrent(context), !Task.isCancelled else { return false }
            successMessage = comment == nil ? "评论成功" : "回复成功"
            if let newRPID {
                scheduleSilentVisibilityCheck(rpid: newRPID, rootID: comment.map { Int64($0.rootID) })
            }
            return true
        } catch {
            guard isCurrent(context), !Task.isCancelled else { return false }
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func isCurrent(_ context: SubmissionContext) -> Bool {
        let account = currentAccount()
        return contextID == context.id && oid == context.oid && commentType == context.type
            && account.mid == context.account && account.sessionID == context.sessionID
    }

    func checkVisibilityManually(for comment: CommentDisplay) async {
        guard oid > 0, comment.id > 0 else { return }
        let targetID = comment.id
        let rootParam: Int64? = comment.rootID != comment.id ? Int64(comment.rootID) : nil
        setVisibilityStatus(.checking, for: targetID)
        let result = await BiliAPI.verifyCommentPublicVisibility(
            oid: oid,
            type: commentType,
            rpid: Int64(targetID),
            root: rootParam
        )
        switch result {
        case .visible:
            setVisibilityStatus(.visible, for: targetID)
            successMessage = "检测结果：公开可见"
        case .hidden:
            setVisibilityStatus(.hidden, for: targetID)
        case .indeterminate:
            setVisibilityStatus(.normal, for: targetID)
            errorMessage = "暂无法确认可见性，请稍后重试"
        }
    }

    func dialogChain(for target: CommentDisplay) -> [CommentDisplay] {
        let rootID = target.rootID
        let pool = replies[rootID] ?? []
        var byID: [Int: CommentDisplay] = [:]
        if let rootComment = comments.first(where: { $0.id == rootID }) {
            byID[rootComment.id] = rootComment
        }
        for item in pool {
            byID[item.id] = item
        }
        byID[target.id] = target

        var chain: [CommentDisplay] = []
        var visited: Set<Int> = []
        var cursor: CommentDisplay? = target
        while let current = cursor, visited.insert(current.id).inserted {
            chain.append(current)
            if current.parentID > 0, current.parentID != current.id, let parent = byID[current.parentID] {
                cursor = parent
            } else {
                cursor = nil
            }
        }
        chain.reverse()

        let directChildren = pool.filter { $0.parentID == target.id && !visited.contains($0.id) }
        chain.append(contentsOf: directChildren)
        return chain
    }

    func clearError() {
        errorMessage = nil
    }

    func clearSuccess() {
        successMessage = nil
    }

    func clearMessages() {
        errorMessage = nil
        successMessage = nil
    }

    private func reloadReplies(for root: Int) async {
        let context = contextID
        loadingReplies.insert(root)
        defer {
            if contextID == context { loadingReplies.remove(root) }
        }
        do {
            let data = try await BiliAPI.replies(aid: oid, root: Int64(root), page: 1, type: commentType)
            guard contextID == context, !Task.isCancelled else { return }
            let items = (data.replies ?? []).compactMap { Self.display($0, statusMap: visibilityStatuses) }
            replies[root] = items
            replyPage[root] = 1
            let total = data.page?.count?.value ?? items.count
            replyHasMore[root] = items.count < total
        } catch {
            guard contextID == context, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func uploadImages(_ images: [CommentDraftImage], context: SubmissionContext) async throws -> [UploadedCommentImage] {
        guard !images.isEmpty else { return [] }
        var uploaded: [UploadedCommentImage] = []
        uploaded.reserveCapacity(images.count)
        for image in images.prefix(3) {
            try Task.checkCancellation()
            guard isCurrent(context) else { throw CancellationError() }
            let result = try await uploadImage(image)
            guard isCurrent(context) else { throw CancellationError() }
            uploaded.append(result)
        }
        return uploaded
    }

    private func scheduleSilentVisibilityCheck(rpid: Int64, rootID: Int64?) {
        let key = Int(rpid)
        let currentOID = oid
        let currentType = commentType
        visibilityTasks[key]?.cancel()
        visibilityTasks[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.oid == currentOID, self.commentType == currentType else { return }
            let result = await BiliAPI.verifyCommentPublicVisibility(
                oid: currentOID,
                type: currentType,
                rpid: rpid,
                root: rootID
            )
            guard !Task.isCancelled, self.oid == currentOID, self.commentType == currentType else { return }
            switch result {
            case .visible:
                self.setVisibilityStatus(.visible, for: key)
            case .hidden:
                self.setVisibilityStatus(.hidden, for: key)
            case .indeterminate:
                self.setVisibilityStatus(.normal, for: key)
            }
            self.visibilityTasks[key] = nil
        }
    }

    private func cancelVisibilityTasks() {
        for task in visibilityTasks.values {
            task.cancel()
        }
        visibilityTasks = [:]
    }

    private func setVisibilityStatus(_ status: CommentVisibilityStatus, for id: Int) {
        visibilityStatuses[id] = status
        if let index = comments.firstIndex(where: { $0.id == id }) {
            comments[index].visibilityStatus = status
        }
        for key in replies.keys {
            if let index = replies[key]?.firstIndex(where: { $0.id == id }), var list = replies[key] {
                list[index].visibilityStatus = status
                replies[key] = list
            }
        }
    }

    private func updateLike(id: Int, liked: Bool) {
        if let index = comments.firstIndex(where: { $0.id == id }) {
            comments[index].isLiked = liked
            comments[index].like = max(0, comments[index].like + (liked ? 1 : -1))
            if liked { comments[index].isDisliked = false }
            return
        }
        for key in replies.keys {
            if let index = replies[key]?.firstIndex(where: { $0.id == id }), var list = replies[key] {
                list[index].isLiked = liked
                list[index].like = max(0, list[index].like + (liked ? 1 : -1))
                if liked { list[index].isDisliked = false }
                replies[key] = list
                return
            }
        }
    }

    private func updateDislike(id: Int, disliked: Bool) {
        if let index = comments.firstIndex(where: { $0.id == id }) {
            if disliked, comments[index].isLiked {
                comments[index].isLiked = false
                comments[index].like = max(0, comments[index].like - 1)
            }
            comments[index].isDisliked = disliked
            return
        }
        for key in replies.keys {
            if let index = replies[key]?.firstIndex(where: { $0.id == id }), var list = replies[key] {
                if disliked, list[index].isLiked {
                    list[index].isLiked = false
                    list[index].like = max(0, list[index].like - 1)
                }
                list[index].isDisliked = disliked
                replies[key] = list
                return
            }
        }
    }

    private static func display(
        _ dto: CommentDTO,
        isTop: Bool = false,
        statusMap: [Int: CommentVisibilityStatus] = [:]
    ) -> CommentDisplay? {
        guard let message = dto.content?.message, !message.isEmpty else { return nil }
        let rpid = dto.rpid?.value ?? 0
        var emotes: [String: URL] = [:]
        if let rawEmotes = dto.content?.emote {
            for (key, value) in rawEmotes {
                if let url = BiliURL.image(value.url, thumbnailWidth: 96) {
                    emotes[key] = url
                }
            }
        }
        let pictures = (dto.content?.pictures ?? []).compactMap { BiliURL.image($0.imgSrc, thumbnailWidth: 480) }
        let bvids = extractBVIDs(from: message)
        let timestamps = extractTimestamps(from: message)
        let rawRoot = dto.root?.value ?? 0
        let rawParent = dto.parent?.value ?? 0
        let actionValue = dto.action?.value ?? 0
        return CommentDisplay(
            id: rpid,
            memberMid: dto.member?.mid.map { Int64($0.value) },
            userName: dto.member?.uname ?? "匿名用户",
            avatarURL: BiliURL.image(dto.member?.avatar, thumbnailWidth: 96),
            message: message,
            emotes: emotes,
            pictures: pictures,
            referencedBVIDs: bvids,
            timestamps: timestamps,
            like: dto.like?.value ?? 0,
            isLiked: actionValue == 1,
            isDisliked: actionValue == 2,
            replyCount: dto.rcount?.value ?? 0,
            date: dto.ctime.map { Date(timeIntervalSince1970: TimeInterval($0.value)) },
            location: Formatters.ipLocation(dto.replyControl?.location),
            isTop: isTop,
            rootID: rawRoot > 0 ? rawRoot : rpid,
            parentID: rawParent,
            visibilityStatus: statusMap[rpid] ?? .normal
        )
    }

    private static func extractBVIDs(from text: String) -> [String] {
        let pattern = #"BV1[0-9A-Za-z]{9}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var seen: Set<String> = []
        var result: [String] = []
        for match in regex.matches(in: text, range: nsRange) {
            if let range = Range(match.range, in: text) {
                let bvid = String(text[range])
                if seen.insert(bvid).inserted {
                    result.append(bvid)
                }
            }
        }
        return result
    }

    private static func extractTimestamps(from text: String) -> [CommentTimestamp] {
        let pattern = #"(?<!\d)(\d{1,2}):(\d{2})(?::(\d{2}))?(?!\d)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var seen: Set<Int> = []
        var result: [CommentTimestamp] = []
        for match in regex.matches(in: text, range: nsRange) {
            guard let fullRange = Range(match.range, in: text),
                  let firstRange = Range(match.range(at: 1), in: text),
                  let secondRange = Range(match.range(at: 2), in: text),
                  let first = Int(text[firstRange]),
                  let second = Int(text[secondRange])
            else { continue }

            let seconds: Int
            if match.range(at: 3).location != NSNotFound,
               let thirdRange = Range(match.range(at: 3), in: text),
               let third = Int(text[thirdRange]),
               second < 60, third < 60 {
                seconds = first * 3600 + second * 60 + third
            } else if second < 60 {
                seconds = first * 60 + second
            } else {
                continue
            }

            if seen.insert(seconds).inserted {
                result.append(CommentTimestamp(label: String(text[fullRange]), seconds: Double(seconds)))
                if result.count >= 4 { break }
            }
        }
        return result
    }
}

struct CommentSection: View {
    private let externalModel: CommentViewModel?
    private let standaloneOID: Int64?
    private let commentType: Int
    private let isModal: Bool
    private let showsHeader: Bool
    private let showsTitle: Bool
    private let onSeek: ((Double) -> Void)?

    @State private var ownedModel = CommentViewModel()
    @Environment(AuthStore.self) private var auth
    @State private var showLogin = false
    @State private var replyTarget: CommentDisplay?
    @State private var dialogTarget: CommentDisplay?
    @State private var deleteTarget: CommentDisplay?
    @State private var previewImageURL: IdentifiableURL?
    @State private var localToastText: String?
    @Namespace private var imagePreviewNamespace

    init(
        model: CommentViewModel,
        showsHeader: Bool = true,
        showsTitle: Bool = true,
        onSeek: ((Double) -> Void)? = nil
    ) {
        self.externalModel = model
        self.standaloneOID = nil
        self.commentType = 1
        self.isModal = false
        self.showsHeader = showsHeader
        self.showsTitle = showsTitle
        self.onSeek = onSeek
    }

    init(
        oid: Int64,
        commentType: Int = 1,
        isModal: Bool = false,
        onSeek: ((Double) -> Void)? = nil
    ) {
        self.externalModel = nil
        self.standaloneOID = oid
        self.commentType = commentType
        self.isModal = isModal
        self.showsHeader = true
        self.showsTitle = !isModal
        self.onSeek = onSeek
    }

    init(
        aid: Int64,
        isModal: Bool = false,
        onSeek: ((Double) -> Void)? = nil
    ) {
        self.init(oid: aid, commentType: 1, isModal: isModal, onSeek: onSeek)
    }

    private var activeModel: CommentViewModel {
        externalModel ?? ownedModel
    }

    private var isStandalone: Bool {
        externalModel == nil
    }

    var body: some View {
        Group {
            if isStandalone && isModal {
                ScrollView {
                    CommentSectionContent(
                        model: activeModel,
                        showsHeader: showsHeader,
                        showsTitle: showsTitle,
                        showsInlineComposer: false,
                        isLoggedIn: auth.isLoggedIn,
                        currentUserMid: auth.profile?.mid,
                        imagePreviewNamespace: imagePreviewNamespace,
                        showLogin: $showLogin,
                        onReply: { replyTarget = $0 },
                        onOpenDialog: { dialogTarget = $0 },
                        onDelete: { deleteTarget = $0 },
                        onPreviewImage: { previewImageURL = IdentifiableURL(url: $0) },
                        onSeek: onSeek
                    )
                    .padding(.horizontal, AppMetrics.pageMargin)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    CommentInputBar(model: activeModel, showLogin: $showLogin)
                }
            } else {
                CommentSectionContent(
                    model: activeModel,
                    showsHeader: showsHeader,
                    showsTitle: showsTitle,
                    showsInlineComposer: isStandalone,
                    isLoggedIn: auth.isLoggedIn,
                    currentUserMid: auth.profile?.mid,
                    imagePreviewNamespace: imagePreviewNamespace,
                    showLogin: $showLogin,
                    onReply: { replyTarget = $0 },
                    onOpenDialog: { dialogTarget = $0 },
                    onDelete: { deleteTarget = $0 },
                    onPreviewImage: { previewImageURL = IdentifiableURL(url: $0) },
                    onSeek: onSeek
                )
            }
        }
        .task(id: standaloneOID.map { "\($0)-\(commentType)-\(auth.sessionID)" } ?? "") {
            if let oid = standaloneOID, oid > 0 {
                await ownedModel.configure(oid: oid, type: commentType)
            }
        }
        .sheet(isPresented: $showLogin) {
            LoginView()
        }
        .sheet(item: $replyTarget) { target in
            ReplyComposer(
                target: target,
                model: activeModel
            ) { text, images in
                await activeModel.sendReply(text, to: target, images: images)
            }
        }
        .sheet(item: $dialogTarget) { target in
            CommentDialogSheet(
                chain: activeModel.dialogChain(for: target),
                ownerMid: activeModel.ownerMid,
                currentUserMid: auth.profile?.mid,
                isLoggedIn: auth.isLoggedIn,
                onLike: { item in Task { await activeModel.toggleLike(item) } },
                onDislike: { item in Task { await activeModel.toggleDislike(item) } },
                onReply: { item in
                    dialogTarget = nil
                    replyTarget = item
                },
                onRequireLogin: {
                    dialogTarget = nil
                    showLogin = true
                },
                onPreviewImage: { url in
                    dialogTarget = nil
                    previewImageURL = IdentifiableURL(url: url)
                },
                onSeek: onSeek
            )
        }
        .confirmationDialog(
            "确定要删除这条评论吗？",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { target in
            Button("删除评论", role: .destructive) {
                deleteTarget = nil
                Task { await activeModel.deleteComment(target) }
            }
            Button("取消", role: .cancel) {
                deleteTarget = nil
            }
        }
        .fullScreenCover(item: $previewImageURL) { item in
            CommentImagePreview(url: item.url)
                .navigationTransition(.zoom(sourceID: item.url, in: imagePreviewNamespace))
        }
        .onChange(of: activeModel.errorMessage) { _, value in
            if isStandalone, let value { localToastText = value }
        }
        .onChange(of: activeModel.successMessage) { _, value in
            if isStandalone, let value { localToastText = value }
        }
        .onChange(of: localToastText) { _, value in
            if isStandalone, value == nil {
                activeModel.clearMessages()
            }
        }
        .toast(isStandalone ? $localToastText : .constant(nil))
    }
}

private struct CommentSectionContent: View {
    let model: CommentViewModel
    let showsHeader: Bool
    let showsTitle: Bool
    let showsInlineComposer: Bool
    let isLoggedIn: Bool
    let currentUserMid: Int64?
    let imagePreviewNamespace: Namespace.ID
    @Binding var showLogin: Bool
    let onReply: (CommentDisplay) -> Void
    let onOpenDialog: (CommentDisplay) -> Void
    let onDelete: (CommentDisplay) -> Void
    let onPreviewImage: (URL) -> Void
    let onSeek: ((Double) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsHeader {
                CommentHeaderView(
                    total: model.total,
                    sort: model.sort,
                    showsTitle: showsTitle,
                    onChangeSort: { value in
                        Task { await model.changeSort(value) }
                    }
                )
            }

            if showsInlineComposer {
                CommentInputBar(model: model, showLogin: $showLogin)
            }

            CommentListBody(
                model: model,
                isLoggedIn: isLoggedIn,
                currentUserMid: currentUserMid,
                imagePreviewNamespace: imagePreviewNamespace,
                onRequireLogin: { showLogin = true },
                onReply: onReply,
                onOpenDialog: onOpenDialog,
                onDelete: onDelete,
                onPreviewImage: onPreviewImage,
                onSeek: onSeek
            )
        }
    }
}

private struct CommentHeaderView: View {
    let total: Int
    let sort: Int
    let showsTitle: Bool
    let onChangeSort: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            if showsTitle {
                Text("评论")
                    .font(.headline)

                if total > 0 {
                    Text(Formatters.count(total))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Menu {
                Button {
                    onChangeSort(2)
                } label: {
                    if sort == 2 {
                        Label("按热度", systemImage: "checkmark")
                    } else {
                        Text("按热度")
                    }
                }
                Button {
                    onChangeSort(0)
                } label: {
                    if sort == 0 {
                        Label("按时间", systemImage: "checkmark")
                    } else {
                        Text("按时间")
                    }
                }
            } label: {
                Label(sort == 2 ? "最热" : "最新", systemImage: "arrow.up.arrow.down")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(.secondary)
            .accessibilityLabel("排序方式")
        }
    }
}

private struct CommentListBody: View {
    let model: CommentViewModel
    let isLoggedIn: Bool
    let currentUserMid: Int64?
    let imagePreviewNamespace: Namespace.ID
    let onRequireLogin: () -> Void
    let onReply: (CommentDisplay) -> Void
    let onOpenDialog: (CommentDisplay) -> Void
    let onDelete: (CommentDisplay) -> Void
    let onPreviewImage: (URL) -> Void
    let onSeek: ((Double) -> Void)?

    var body: some View {
        switch model.state {
        case .idle, .loading:
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)

        case .failed(let message):
            VStack(spacing: 8) {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") {
                    Task { await model.reload() }
                }
                .font(.footnote)
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)

        case .loaded:
            if model.comments.isEmpty {
                Text("还没有评论")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.comments) { comment in
                        VStack(alignment: .leading, spacing: 0) {
                            CommentRowView(
                                comment: comment,
                                ownerMid: model.ownerMid,
                                currentUserMid: currentUserMid,
                                isLoggedIn: isLoggedIn,
                                isExpanded: model.expandedReplies.contains(comment.id),
                                isLoadingReplies: model.loadingReplies.contains(comment.id),
                                loadedReplies: model.replies[comment.id] ?? [],
                                replyHasMore: model.replyHasMore[comment.id] == true,
                                imagePreviewNamespace: imagePreviewNamespace,
                                onToggleLike: { target in Task { await model.toggleLike(target) } },
                                onToggleDislike: { target in Task { await model.toggleDislike(target) } },
                                onToggleReplies: { Task { await model.toggleReplies(comment) } },
                                onLoadMoreReplies: { Task { await model.loadMoreReplies(for: comment) } },
                                onCheckVisibility: { target in Task { await model.checkVisibilityManually(for: target) } },
                                onRequireLogin: onRequireLogin,
                                onReply: onReply,
                                onOpenDialog: onOpenDialog,
                                onDelete: onDelete,
                                onPreviewImage: onPreviewImage,
                                onSeek: onSeek
                            )
                            Divider()
                                .padding(.leading, 42)
                        }
                    }

                    if model.hasMore {
                        Button {
                            Task { await model.loadMore() }
                        } label: {
                            HStack(spacing: 6) {
                                if model.isLoadingMore {
                                    ProgressView()
                                }
                                Text(model.isLoadingMore ? "加载中" : "加载更多评论")
                            }
                            .font(.footnote)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
    }
}

private struct CommentRowView: View {
    let comment: CommentDisplay
    let ownerMid: Int64?
    let currentUserMid: Int64?
    let isLoggedIn: Bool
    let isExpanded: Bool
    let isLoadingReplies: Bool
    let loadedReplies: [CommentDisplay]
    let replyHasMore: Bool
    let imagePreviewNamespace: Namespace.ID
    let onToggleLike: (CommentDisplay) -> Void
    let onToggleDislike: (CommentDisplay) -> Void
    let onToggleReplies: () -> Void
    let onLoadMoreReplies: () -> Void
    let onCheckVisibility: (CommentDisplay) -> Void
    let onRequireLogin: () -> Void
    let onReply: (CommentDisplay) -> Void
    let onOpenDialog: (CommentDisplay) -> Void
    let onDelete: (CommentDisplay) -> Void
    let onPreviewImage: (URL) -> Void
    let onSeek: ((Double) -> Void)?

    private var canDelete: Bool {
        guard let mid = currentUserMid else { return false }
        return comment.memberMid == mid || ownerMid == mid
    }

    private var isSelfComment: Bool {
        guard let mid = currentUserMid else { return false }
        return comment.memberMid == mid
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                CommentAvatarView(url: comment.avatarURL, mid: comment.memberMid, size: 32)

                VStack(alignment: .leading, spacing: 5) {
                    CommentNameLineView(
                        userName: comment.userName,
                        memberMid: comment.memberMid,
                        isTop: comment.isTop,
                        isOwner: ownerMid != nil && comment.memberMid == ownerMid
                    )

                    RichCommentText(text: comment.message, emotes: comment.emotes)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)

                    if comment.visibilityStatus == .hidden || comment.visibilityStatus == .checking {
                        CommentVisibilityBadge(status: comment.visibilityStatus)
                    }

                    if !comment.pictures.isEmpty {
                        CommentPicturesStrip(
                            pictures: comment.pictures,
                            imagePreviewNamespace: imagePreviewNamespace,
                            onPreviewImage: onPreviewImage
                        )
                    }

                    if !comment.referencedBVIDs.isEmpty {
                        CommentBVIDStrip(bvids: comment.referencedBVIDs)
                    }

                    if let onSeek, !comment.timestamps.isEmpty {
                        CommentTimestampStrip(timestamps: comment.timestamps, onSeek: onSeek)
                    }

                    CommentMetaBarView(
                        date: comment.date,
                        location: comment.location,
                        likeCount: comment.like,
                        isLiked: comment.isLiked,
                        isDisliked: comment.isDisliked,
                        showsDialogButton: false,
                        onLike: {
                            if isLoggedIn { onToggleLike(comment) } else { onRequireLogin() }
                        },
                        onDislike: {
                            if isLoggedIn { onToggleDislike(comment) } else { onRequireLogin() }
                        },
                        onReply: {
                            if isLoggedIn { onReply(comment) } else { onRequireLogin() }
                        },
                        onOpenDialog: nil
                    )

                    if comment.replyCount > 0 {
                        Button(action: onToggleReplies) {
                            HStack(spacing: 4) {
                                Text(isExpanded ? "收起回复" : "查看 \(comment.replyCount) 条回复")
                                if isLoadingReplies {
                                    ProgressView()
                                        .controlSize(.mini)
                                } else {
                                    Image(systemName: isExpanded ? "chevron.up" : "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.mini)
                        .tint(.accentColor)
                        .padding(.top, 2)
                    }
                }
            }
            .contextMenu {
                Button("复制评论", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = comment.message
                }
                if isSelfComment {
                    Button("检测是否公开可见", systemImage: "eye") {
                        onCheckVisibility(comment)
                    }
                }
                if canDelete {
                    Button("删除评论", systemImage: "trash", role: .destructive) {
                        onDelete(comment)
                    }
                }
            }

            if isExpanded {
                CommentRepliesListView(
                    rootID: comment.id,
                    items: loadedReplies,
                    hasMore: replyHasMore,
                    isLoading: isLoadingReplies,
                    ownerMid: ownerMid,
                    currentUserMid: currentUserMid,
                    isLoggedIn: isLoggedIn,
                    onToggleLike: onToggleLike,
                    onToggleDislike: onToggleDislike,
                    onReply: onReply,
                    onOpenDialog: onOpenDialog,
                    onCheckVisibility: onCheckVisibility,
                    onDelete: onDelete,
                    onRequireLogin: onRequireLogin,
                    onLoadMore: onLoadMoreReplies
                )
                .padding(.leading, 42)
            }
        }
        .padding(.vertical, 10)
    }
}

private struct CommentRepliesListView: View {
    let rootID: Int
    let items: [CommentDisplay]
    let hasMore: Bool
    let isLoading: Bool
    let ownerMid: Int64?
    let currentUserMid: Int64?
    let isLoggedIn: Bool
    let onToggleLike: (CommentDisplay) -> Void
    let onToggleDislike: (CommentDisplay) -> Void
    let onReply: (CommentDisplay) -> Void
    let onOpenDialog: (CommentDisplay) -> Void
    let onCheckVisibility: (CommentDisplay) -> Void
    let onDelete: (CommentDisplay) -> Void
    let onRequireLogin: () -> Void
    let onLoadMore: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(items) { reply in
                let canShowDialog = reply.parentID > 0 && reply.parentID != rootID
                let canDelete = currentUserMid != nil && (reply.memberMid == currentUserMid || ownerMid == currentUserMid)
                let isSelf = currentUserMid != nil && reply.memberMid == currentUserMid

                HStack(alignment: .top, spacing: 8) {
                    CommentAvatarView(url: reply.avatarURL, mid: reply.memberMid, size: 24)

                    VStack(alignment: .leading, spacing: 3) {
                        CommentNameLineView(
                            userName: reply.userName,
                            memberMid: reply.memberMid,
                            isTop: false,
                            isOwner: ownerMid != nil && reply.memberMid == ownerMid
                        )
                        RichCommentText(text: reply.message, emotes: reply.emotes)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)

                        if reply.visibilityStatus == .hidden || reply.visibilityStatus == .checking {
                            CommentVisibilityBadge(status: reply.visibilityStatus)
                        }

                        CommentMetaBarView(
                            date: reply.date,
                            location: reply.location,
                            likeCount: reply.like,
                            isLiked: reply.isLiked,
                            isDisliked: reply.isDisliked,
                            showsDialogButton: canShowDialog,
                            onLike: {
                                if isLoggedIn { onToggleLike(reply) } else { onRequireLogin() }
                            },
                            onDislike: {
                                if isLoggedIn { onToggleDislike(reply) } else { onRequireLogin() }
                            },
                            onReply: {
                                if isLoggedIn { onReply(reply) } else { onRequireLogin() }
                            },
                            onOpenDialog: canShowDialog ? { onOpenDialog(reply) } : nil
                        )
                    }
                }
                .contextMenu {
                    Button("复制评论", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = reply.message
                    }
                    if canShowDialog {
                        Button("查看对话", systemImage: "bubble.left.and.bubble.right") {
                            onOpenDialog(reply)
                        }
                    }
                    if isSelf {
                        Button("检测是否公开可见", systemImage: "eye") {
                            onCheckVisibility(reply)
                        }
                    }
                    if canDelete {
                        Button("删除评论", systemImage: "trash", role: .destructive) {
                            onDelete(reply)
                        }
                    }
                }
            }

            if hasMore {
                Button(action: onLoadMore) {
                    HStack(spacing: 4) {
                        if isLoading {
                            ProgressView()
                                .controlSize(.mini)
                        }
                        Text("查看更多回复")
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.biliPinkText)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if items.isEmpty, !isLoading {
                Text("暂无回复")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous)
        )
    }
}

private struct CommentVisibilityBadge: View {
    let status: CommentVisibilityStatus

    var body: some View {
        HStack(spacing: 4) {
            if status == .checking {
                ProgressView()
                    .controlSize(.mini)
                Text("检测公开可见性…")
            } else {
                Image(systemName: "eye.slash")
                Text("仅自己可见 / 审核中")
            }
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(status == .hidden ? Color.orange : Color.secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            (status == .hidden ? Color.orange : Color.secondary).opacity(0.12),
            in: Capsule()
        )
    }
}

private struct CommentAvatarView: View {
    let url: URL?
    let mid: Int64?
    let size: CGFloat

    var body: some View {
        let image = RemoteImage(url: url, targetPixelWidth: 96)
            .frame(width: size, height: size)
            .clipShape(Circle())
            .hairlineCircleBorder()
        if let mid {
            NavigationLink {
                UserProfileView(mid: mid)
            } label: {
                image
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看用户主页")
        } else {
            image.accessibilityHidden(true)
        }
    }
}

private struct CommentNameLineView: View {
    let userName: String
    let memberMid: Int64?
    let isTop: Bool
    let isOwner: Bool

    var body: some View {
        HStack(spacing: 6) {
            if let mid = memberMid {
                NavigationLink {
                    UserProfileView(mid: mid)
                } label: {
                    Text(userName)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            } else {
                Text(userName)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if isTop {
                CommentTagBadge(text: "置顶", color: .biliPinkText)
            }

            if isOwner {
                CommentTagBadge(text: "UP主", color: .biliPinkText)
            }
        }
    }
}

private struct CommentTagBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.12), in: Capsule())
    }
}

private struct CommentPicturesStrip: View {
    let pictures: [URL]
    let imagePreviewNamespace: Namespace.ID
    let onPreviewImage: (URL) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(pictures, id: \.absoluteString) { picURL in
                    Button {
                        onPreviewImage(picURL)
                    } label: {
                        RemoteImage(url: picURL, targetPixelWidth: 240)
                            .frame(width: 78, height: 78)
                            .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                            .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                    }
                    .buttonStyle(.plain)
                    .matchedTransitionSource(id: picURL, in: imagePreviewNamespace)
                    .accessibilityLabel("查看评论图片")
                }
            }
        }
        .scrollIndicators(.hidden)
        .padding(.top, 2)
    }
}

private struct CommentBVIDStrip: View {
    let bvids: [String]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(bvids, id: \.self) { bvid in
                    VideoLink(video: VideoCard(
                        bvid: bvid,
                        title: bvid,
                        coverURL: nil,
                        duration: 0,
                        ownerName: "",
                        ownerFaceURL: nil,
                        views: 0,
                        danmakus: 0
                    )) {
                        Label(bvid, systemImage: "play.rectangle")
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .scrollIndicators(.hidden)
        .padding(.top, 2)
    }
}

private struct CommentTimestampStrip: View {
    let timestamps: [CommentTimestamp]
    let onSeek: (Double) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(timestamps) { item in
                    Button {
                        onSeek(item.seconds)
                    } label: {
                        Label(item.label, systemImage: "clock.arrow.circlepath")
                            .font(.caption2.monospacedDigit())
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.mini)
                    .tint(.accentColor)
                }
            }
        }
        .scrollIndicators(.hidden)
        .padding(.top, 2)
    }
}

private struct CommentMetaBarView: View {
    let date: Date?
    let location: String?
    let likeCount: Int
    let isLiked: Bool
    let isDisliked: Bool
    let showsDialogButton: Bool
    let onLike: () -> Void
    let onDislike: () -> Void
    let onReply: () -> Void
    let onOpenDialog: (() -> Void)?

    private var timeAndLocationText: String? {
        var parts: [String] = []
        if let date {
            parts.append(Formatters.relativeDate(date))
        }
        if let location, !location.isEmpty {
            parts.append(location)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 14) {
            if let meta = timeAndLocationText {
                Text(meta)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Button(action: onLike) {
                HStack(spacing: 3) {
                    Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .symbolEffect(.bounce, value: isLiked)
                    if likeCount > 0 {
                        Text(Formatters.count(likeCount))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                    }
                }
                .foregroundStyle(isLiked ? Color.accentColor : Color.secondary)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: isLiked)
            .accessibilityLabel(isLiked ? "取消点赞" : "点赞")

            Button(action: onDislike) {
                Image(systemName: isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                    .symbolEffect(.bounce, value: isDisliked)
                    .foregroundStyle(isDisliked ? Color.orange : Color.secondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: isDisliked)
            .accessibilityLabel(isDisliked ? "取消点踩" : "点踩")

            Button(action: onReply) {
                Text("回复")
                    .foregroundStyle(Color.secondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showsDialogButton, let onOpenDialog {
                Button(action: onOpenDialog) {
                    Text("查看对话")
                        .foregroundStyle(Color.accentColor)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .font(.caption2)
        .padding(.top, 2)
    }
}

private struct CommentDialogSheet: View {
    let chain: [CommentDisplay]
    let ownerMid: Int64?
    let currentUserMid: Int64?
    let isLoggedIn: Bool
    let onLike: (CommentDisplay) -> Void
    let onDislike: (CommentDisplay) -> Void
    let onReply: (CommentDisplay) -> Void
    let onRequireLogin: () -> Void
    let onPreviewImage: (URL) -> Void
    let onSeek: ((Double) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if chain.isEmpty {
                    ContentUnavailableView("暂无对话上下文", systemImage: "bubble.left.and.bubble.right")
                } else {
                    List {
                        ForEach(chain) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .top, spacing: 10) {
                                    CommentAvatarView(url: item.avatarURL, mid: item.memberMid, size: 28)

                                    VStack(alignment: .leading, spacing: 4) {
                                        CommentNameLineView(
                                            userName: item.userName,
                                            memberMid: item.memberMid,
                                            isTop: item.isTop,
                                            isOwner: ownerMid != nil && item.memberMid == ownerMid
                                        )

                                        RichCommentText(text: item.message, emotes: item.emotes)
                                            .font(.subheadline)
                                            .fixedSize(horizontal: false, vertical: true)

                                        if let onSeek, !item.timestamps.isEmpty {
                                            CommentTimestampStrip(timestamps: item.timestamps, onSeek: onSeek)
                                        }

                                        if !item.pictures.isEmpty {
                                            ScrollView(.horizontal) {
                                                HStack(spacing: 8) {
                                                    ForEach(item.pictures, id: \.absoluteString) { url in
                                                        Button {
                                                            onPreviewImage(url)
                                                        } label: {
                                                            RemoteImage(url: url, targetPixelWidth: 240)
                                                                .frame(width: 68, height: 68)
                                                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                        }
                                                        .buttonStyle(.plain)
                                                    }
                                                }
                                            }
                                            .scrollIndicators(.hidden)
                                        }

                                        CommentMetaBarView(
                                            date: item.date,
                                            location: item.location,
                                            likeCount: item.like,
                                            isLiked: item.isLiked,
                                            isDisliked: item.isDisliked,
                                            showsDialogButton: false,
                                            onLike: {
                                                if isLoggedIn { onLike(item) } else { onRequireLogin() }
                                            },
                                            onDislike: {
                                                if isLoggedIn { onDislike(item) } else { onRequireLogin() }
                                            },
                                            onReply: {
                                                if isLoggedIn { onReply(item) } else { onRequireLogin() }
                                            },
                                            onOpenDialog: nil
                                        )
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("查看对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct CommentInputBar: View {
    let model: CommentViewModel
    @Binding var showLogin: Bool

    @Environment(AuthStore.self) private var auth
    @FocusState private var isCommentFocused: Bool
    @State private var draft = ""
    @State private var showEmotePanel = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var draftImages: [CommentDraftImage] = []
    @Namespace private var inputBarNamespace

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draftImages.isEmpty || model.isSending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !draftImages.isEmpty {
                CommentDraftImagesBar(
                    images: draftImages,
                    onRemove: { id in
                        withAnimation(.snappy(duration: 0.2)) {
                            draftImages.removeAll { $0.id == id }
                        }
                    }
                )
            }

            GlassEffectContainer(spacing: 8) {
                HStack(alignment: .bottom, spacing: 8) {
                    Button {
                        if showEmotePanel {
                            showEmotePanel = false
                            isCommentFocused = true
                        } else {
                            isCommentFocused = false
                            showEmotePanel = true
                            Task { await model.loadEmotesIfNeeded() }
                        }
                    } label: {
                        Image(systemName: showEmotePanel ? "keyboard" : "face.smiling")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(showEmotePanel ? Color.accentColor : Color.secondary)
                            .frame(width: 34, height: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSending)
                    .accessibilityLabel(showEmotePanel ? "切换键盘" : "选择表情")

                    PhotosPicker(
                        selection: $selectedPhotoItems,
                        maxSelectionCount: max(1, 3 - draftImages.count),
                        matching: .images
                    ) {
                        Image(systemName: "photo")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(draftImages.count >= 3 ? Color.secondary.opacity(0.4) : Color.secondary)
                            .frame(width: 32, height: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(draftImages.count >= 3 || model.isSending)
                    .accessibilityLabel("添加评论图片")

                    TextField("发一条友善的评论…", text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($isCommentFocused)
                        .disabled(model.isSending)
                        .font(.subheadline)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 20))
                        .glassEffectID("commentInput", in: inputBarNamespace)
                        .onChange(of: isCommentFocused) { _, focused in
                            model.isEditingComment = focused
                            if focused && showEmotePanel {
                                showEmotePanel = false
                            }
                        }
                        .onDisappear {
                            if model.isEditingComment {
                                model.isEditingComment = false
                            }
                        }
                        .onChange(of: draft) { _, value in
                            if value.count > 1000 {
                                draft = String(value.prefix(1000))
                            }
                        }

                    if canSend {
                        Button {
                            if auth.isLoggedIn {
                                let text = draft
                                let images = draftImages
                                Task {
                                    if await model.send(text, images: images) {
                                        draft = ""
                                        draftImages = []
                                        selectedPhotoItems = []
                                        showEmotePanel = false
                                        isCommentFocused = false
                                    }
                                }
                            } else {
                                showLogin = true
                            }
                        } label: {
                            if model.isSending {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 22, height: 22)
                            } else {
                                Image(systemName: "arrow.up")
                                    .font(.subheadline.weight(.bold))
                                    .frame(width: 22, height: 22)
                            }
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.circle)
                        .controlSize(.regular)
                        .glassEffectID("commentSend", in: inputBarNamespace)
                        .accessibilityLabel("发送评论")
                        .disabled(model.isSending)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .animation(.snappy(duration: 0.24), value: canSend)

            if draft.count > 900 {
                HStack {
                    Spacer()
                    Text("\(draft.count)/1000")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(draft.count >= 1000 ? Color.biliPinkText : Color.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 4)
            }

            if showEmotePanel {
                CommentEmotePanel(
                    packages: model.emotePackages,
                    isLoading: model.isLoadingEmotes,
                    onSelectEmote: { token in
                        if draft.count + token.count <= 1000 {
                            draft += token
                        }
                    }
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.24), value: showEmotePanel)
        .onChange(of: selectedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                await appendPickedPhotos(items)
                selectedPhotoItems = []
            }
        }
    }

    private func appendPickedPhotos(_ items: [PhotosPickerItem]) async {
        let remaining = max(0, 3 - draftImages.count)
        guard remaining > 0 else { return }
        for item in items.prefix(remaining) {
            if let raw = try? await item.loadTransferable(type: Data.self),
               let prepared = await CommentImageCompressor.prepareJPEG(from: raw) {
                draftImages.append(CommentDraftImage(data: prepared, fileName: "comment-\(UUID().uuidString.prefix(8)).jpg"))
            }
        }
    }
}

private struct CommentDraftImagesBar: View {
    let images: [CommentDraftImage]
    let onRemove: (UUID) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(images) { item in
                    CommentDraftThumb(data: item.data) {
                        onRemove(item.id)
                    }
                }
                Text("\(images.count)/3")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 2)
        }
    }
}

private struct CommentDraftThumb: View {
    let data: Data
    let onRemove: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color(uiColor: .secondarySystemFill)
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: AppMetrics.hairline)
            }

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.white, .black.opacity(0.65))
            }
            .buttonStyle(.plain)
            .offset(x: 5, y: -5)
            .accessibilityLabel("移除图片")
        }
        .padding(.top, 4)
        .padding(.trailing, 4)
    }
}

private struct CommentEmotePanel: View {
    let packages: [CommentEmotePackage]
    let isLoading: Bool
    let onSelectEmote: (String) -> Void

    @State private var selectedPackageID: Int64?

    private var activePackage: CommentEmotePackage? {
        if let id = selectedPackageID, let found = packages.first(where: { $0.id == id }) {
            return found
        }
        return packages.first
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()

            if isLoading && packages.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .frame(height: 190)
            } else if let pkg = activePackage {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(packages) { item in
                            let selected = item.id == pkg.id
                            Button {
                                selectedPackageID = item.id
                            } label: {
                                HStack(spacing: 4) {
                                    if let iconURL = item.url {
                                        RemoteImage(url: iconURL, targetPixelWidth: 64, showsPlaceholderBackground: false)
                                            .frame(width: 18, height: 18)
                                    }
                                    Text(item.text)
                                        .font(.caption.weight(selected ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? Color.accentColor.opacity(0.12) : Color.clear,
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }

                Divider()

                ScrollView {
                    let isTextOnly = pkg.type == 4
                    let columns = Array(
                        repeating: GridItem(.flexible(), spacing: 8),
                        count: isTextOnly ? 3 : 6
                    )
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(pkg.emotes) { emote in
                            Button {
                                UISelectionFeedbackGenerator().selectionChanged()
                                onSelectEmote(emote.text)
                            } label: {
                                if let url = emote.url {
                                    RemoteImage(url: url, targetPixelWidth: 96, showsPlaceholderBackground: false)
                                        .frame(width: 36, height: 36)
                                        .frame(maxWidth: .infinity, minHeight: 42)
                                        .contentShape(Rectangle())
                                } else {
                                    Text(emote.text)
                                        .font(.caption)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 8)
                                        .frame(maxWidth: .infinity)
                                        .background(
                                            Color(uiColor: .secondarySystemFill),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(emote.text)
                        }
                    }
                    .padding(12)
                }
                .frame(height: 176)
            } else {
                Text("暂无可用表情")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 140)
            }
        }
        .background(Color(uiColor: .secondarySystemBackground))
    }
}

private enum CommentImageCompressor {
    static func prepareJPEG(from raw: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: raw) else { return nil }
            let maxDimension: CGFloat = 1920
            let size = image.size
            let scale = min(1, maxDimension / max(size.width, size.height, 1))
            let targetSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
            let rendered: UIImage
            if scale < 0.99 {
                let renderer = UIGraphicsImageRenderer(size: targetSize)
                rendered = renderer.image { _ in
                    image.draw(in: CGRect(origin: .zero, size: targetSize))
                }
            } else {
                rendered = image
            }
            return rendered.jpegData(compressionQuality: 0.82)
        }.value
    }
}

private struct ReplyComposer: View {
    let target: CommentDisplay
    let model: CommentViewModel
    let send: (String, [CommentDraftImage]) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isDraftFocused: Bool
    @State private var draft = ""
    @State private var isSending = false
    @State private var showEmotes = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var draftImages: [CommentDraftImage] = []

    private var canSubmit: Bool {
        !isSending && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draftImages.isEmpty)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    Section("回复 @\(target.userName)") {
                        TextField("输入回复", text: $draft, axis: .vertical)
                            .lineLimit(3...6)
                            .focused($isDraftFocused)
                            .onChange(of: draft) { _, value in
                                if value.count > 1000 {
                                    draft = String(value.prefix(1000))
                                }
                            }
                    }

                    Section {
                        HStack(spacing: 16) {
                            Button {
                                showEmotes.toggle()
                                if showEmotes {
                                    isDraftFocused = false
                                    Task { await model.loadEmotesIfNeeded() }
                                } else {
                                    isDraftFocused = true
                                }
                            } label: {
                                Label(showEmotes ? "收起表情" : "表情", systemImage: showEmotes ? "keyboard" : "face.smiling")
                                    .font(.subheadline)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            PhotosPicker(
                                selection: $selectedPhotoItems,
                                maxSelectionCount: max(1, 3 - draftImages.count),
                                matching: .images
                            ) {
                                Label("图片 (\(draftImages.count)/3)", systemImage: "photo")
                                    .font(.subheadline)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(draftImages.count >= 3 || isSending)
                        }

                        if !draftImages.isEmpty {
                            CommentDraftImagesBar(images: draftImages) { id in
                                draftImages.removeAll { $0.id == id }
                            }
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        }
                    }
                }

                if showEmotes {
                    CommentEmotePanel(
                        packages: model.emotePackages,
                        isLoading: model.isLoadingEmotes,
                        onSelectEmote: { token in
                            if draft.count + token.count <= 1000 {
                                draft += token
                            }
                        }
                    )
                }
            }
            .navigationTitle("回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发送") {
                        let text = draft
                        let images = draftImages
                        Task {
                            isSending = true
                            if await send(text, images) {
                                isDraftFocused = false
                                dismiss()
                            }
                            isSending = false
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
        }
        .onAppear {
            isDraftFocused = true
        }
        .onChange(of: selectedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            Task {
                let remaining = max(0, 3 - draftImages.count)
                for item in items.prefix(remaining) {
                    if let raw = try? await item.loadTransferable(type: Data.self),
                       let prepared = await CommentImageCompressor.prepareJPEG(from: raw) {
                        draftImages.append(CommentDraftImage(data: prepared, fileName: "reply-\(UUID().uuidString.prefix(8)).jpg"))
                    }
                }
                selectedPhotoItems = []
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct IdentifiableURL: Identifiable {
    let id = UUID()
    let url: URL
}

private struct RichCommentText: View {
    let text: String
    let emotes: [String: URL]

    @State private var loadedEmotes: [String: UIImage] = [:]

    var body: some View {
        composedText
            .task(id: text) {
                await fetchMissingEmotes()
            }
    }

    private var composedText: Text {
        guard !emotes.isEmpty else {
            return Text(text)
        }
        var output = Text("")
        var remaining = text[...]
        while let open = remaining.firstIndex(of: "["),
              let close = remaining[open...].firstIndex(of: "]") {
            if open > remaining.startIndex {
                output = Text("\(output)\(String(remaining[..<open]))")
            }
            let token = String(remaining[open...close])
            if let img = loadedEmotes[token] {
                output = Text("\(output)\(Text(Image(uiImage: img)).baselineOffset(-2.5))")
            } else {
                output = Text("\(output)\(token)")
            }
            remaining = remaining[remaining.index(after: close)...]
        }
        if !remaining.isEmpty {
            output = Text("\(output)\(String(remaining))")
        }
        return output
    }

    private func fetchMissingEmotes() async {
        guard !emotes.isEmpty else { return }
        for (key, url) in emotes where loadedEmotes[key] == nil {
            if let image = await EmoteImageCache.shared.image(for: url) {
                loadedEmotes[key] = image
            }
        }
    }
}

private actor EmoteImageCache {
    static let shared = EmoteImageCache()

    private let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 200
        return c
    }()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    func image(for url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }
        if let existing = inFlight[url] {
            return await existing.value
        }
        let task = Task<UIImage?, Never> {
            defer { inFlight[url] = nil }
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let raw = UIImage(data: data)
            else { return nil }
            let targetSize = CGSize(width: 17, height: 17)
            let resized = await Task.detached(priority: .utility) {
                let renderer = UIGraphicsImageRenderer(size: targetSize)
                return renderer.image { _ in
                    raw.draw(in: CGRect(origin: .zero, size: targetSize))
                }
            }.value
            cache.setObject(resized, forKey: url as NSURL)
            return resized
        }
        inFlight[url] = task
        return await task.value
    }
}

struct CommentImagePreview: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var dismissDragY: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let containerSize = proxy.size
            ZStack(alignment: .topTrailing) {
                Color.black
                    .opacity(max(0.35, 1 - Double(abs(dismissDragY) / 360)))
                    .ignoresSafeArea()

                RemoteImage(
                    url: url,
                    contentMode: .fit,
                    targetPixelWidth: 1600,
                    showsPlaceholderBackground: false
                )
                .scaleEffect(scale)
                .offset(x: offset.width, y: offset.height + dismissDragY)
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            scale = max(1, min(4, baseScale * value.magnification))
                        }
                        .onEnded { _ in
                            baseScale = max(1, min(4, scale))
                            let clamped = clampedOffset(offset, scale: baseScale, in: containerSize)
                            withAnimation(.spring(duration: 0.25)) {
                                if baseScale <= 1.01 {
                                    scale = 1
                                    baseScale = 1
                                    offset = .zero
                                    baseOffset = .zero
                                } else {
                                    offset = clamped
                                    baseOffset = clamped
                                }
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { value in
                            if scale > 1.01 {
                                let raw = CGSize(
                                    width: baseOffset.width + value.translation.width,
                                    height: baseOffset.height + value.translation.height
                                )
                                offset = clampedOffset(raw, scale: scale, in: containerSize)
                            } else if value.translation.height > 0 {
                                dismissDragY = value.translation.height
                            }
                        }
                        .onEnded { value in
                            if scale > 1.01 {
                                baseOffset = clampedOffset(offset, scale: scale, in: containerSize)
                                offset = baseOffset
                            } else if value.translation.height > 110 {
                                dismiss()
                            } else {
                                withAnimation(.spring(duration: 0.25)) {
                                    dismissDragY = 0
                                }
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(duration: 0.25)) {
                        if scale > 1.1 {
                            scale = 1
                            baseScale = 1
                            offset = .zero
                            baseOffset = .zero
                        } else {
                            scale = 2
                            baseScale = 2
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .environment(\.colorScheme, .dark)
                .padding(.trailing, 16)
                .padding(.top, 12)
                .accessibilityLabel("关闭预览")
            }
        }
    }

    private func clampedOffset(_ raw: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let maxX = max(0, (size.width * (scale - 1)) / 2)
        let maxY = max(0, (size.height * (scale - 1)) / 2)
        return CGSize(
            width: min(max(raw.width, -maxX), maxX),
            height: min(max(raw.height, -maxY), maxY)
        )
    }
}
