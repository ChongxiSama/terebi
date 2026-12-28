import Observation
import SwiftUI
import UIKit

struct DynamicPictureItem: Identifiable, Hashable, Sendable {
    let id: String
    let thumbURL: URL
    let fullURL: URL

    static func make(from urls: [URL]) -> [DynamicPictureItem] {
        var counts: [String: Int] = [:]
        return urls.map { url in
            let key = url.absoluteString
            let occurrence = counts[key, default: 0]
            counts[key] = occurrence + 1
            return DynamicPictureItem(
                id: occurrence == 0 ? key : "\(key)#\(occurrence)",
                thumbURL: url,
                fullURL: DynamicPostRow.fullResolutionURL(url)
            )
        }
    }
}

@MainActor
@Observable
final class DynamicDetailViewModel {
    let dynamicID: String
    private(set) var post: DynamicPost?
    private(set) var pictures: [DynamicPictureItem] = []
    private(set) var origPictures: [DynamicPictureItem] = []
    private(set) var state: LoadState = .idle
    private(set) var isLiking = false
    private(set) var isDeleting = false
    private(set) var errorMessage: String?

    init(post: DynamicPost) {
        self.dynamicID = post.id
        self.post = post
        self.pictures = DynamicPictureItem.make(from: post.pictures)
        self.origPictures = DynamicPictureItem.make(from: post.orig?.pictures ?? [])
        self.state = .loaded
    }

    init(dynamicID: String) {
        self.dynamicID = dynamicID
    }

    func loadIfNeeded() async {
        if post == nil {
            await reload()
        } else {
            await refreshSilently()
        }
    }

    func reload() async {
        state = .loading
        do {
            let fetched = try await BiliAPI.dynamicDetail(id: dynamicID)
            apply(fetched)
            state = .loaded
        } catch {
            if post == nil {
                state = .failed(error.localizedDescription)
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    func refreshSilently() async {
        guard let fetched = try? await BiliAPI.dynamicDetail(id: dynamicID) else { return }
        apply(fetched)
    }

    func toggleLike() async {
        guard let current = post, !isLiking else { return }
        isLiking = true
        defer { isLiking = false }
        let targetLiked = !current.isLiked
        do {
            try await BiliAPI.likeDynamic(id: current.id, liked: targetLiked)
            var updated = current
            updated.isLiked = targetLiked
            updated.likeCount = max(0, updated.likeCount + (targetLiked ? 1 : -1))
            post = updated
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteDynamic() async -> Bool {
        guard let current = post, !isDeleting else { return false }
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await BiliAPI.deleteDynamic(id: current.id)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func clearError() {
        errorMessage = nil
    }

    private func apply(_ fetched: DynamicPost) {
        post = fetched
        pictures = DynamicPictureItem.make(from: fetched.pictures)
        origPictures = DynamicPictureItem.make(from: fetched.orig?.pictures ?? [])
    }
}

struct DynamicDetailView: View {
    var onDeleted: ((String) -> Void)? = nil
    var onPostUpdated: ((DynamicPost) -> Void)? = nil

    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var viewModel: DynamicDetailViewModel
    @State private var showLogin = false
    @State private var showRepostSheet = false
    @State private var showDeleteConfirm = false
    @State private var previewImageURL: IdentifiableURL?
    @State private var toastMessage: String?
    @State private var presentedError: String?
    @Namespace private var imageNamespace

    init(
        post: DynamicPost,
        onDeleted: ((String) -> Void)? = nil,
        onPostUpdated: ((DynamicPost) -> Void)? = nil
    ) {
        self.onDeleted = onDeleted
        self.onPostUpdated = onPostUpdated
        _viewModel = State(initialValue: DynamicDetailViewModel(post: post))
    }

    init(
        dynamicID: String,
        onDeleted: ((String) -> Void)? = nil,
        onPostUpdated: ((DynamicPost) -> Void)? = nil
    ) {
        self.onDeleted = onDeleted
        self.onPostUpdated = onPostUpdated
        _viewModel = State(initialValue: DynamicDetailViewModel(dynamicID: dynamicID))
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var isSelf: Bool {
        guard let myMid = auth.profile?.mid, let authorMid = viewModel.post?.authorMid else {
            return false
        }
        return myMid == authorMid
    }

    var body: some View {
        Group {
            if case .failed(let message) = viewModel.state, viewModel.post == nil {
                ErrorStateView(message: message) {
                    await viewModel.reload()
                }
            } else if let post = viewModel.post {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        DynamicDetailAuthorHeader(
                            authorMid: post.authorMid,
                            authorName: post.authorName,
                            authorAvatar: post.authorAvatar,
                            pubTimeText: post.pubTimeText
                        )

                        if !post.text.isEmpty {
                            Text(post.text)
                                .font(.body)
                                .lineSpacing(5)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if post.hasReadableArticle {
                            DynamicArticleCard(
                                title: post.articleTitle ?? "查看专栏全文",
                                summary: post.text.isEmpty ? nil : post.text,
                                coverURL: post.pictures.first,
                                opusID: post.opusID,
                                articleID: post.articleID
                            )
                        }

                        if !viewModel.pictures.isEmpty && !post.hasReadableArticle {
                            DynamicDetailPictureGrid(
                                pictures: viewModel.pictures,
                                namespace: imageNamespace,
                                onSelectImage: { previewImageURL = IdentifiableURL(url: $0) }
                            )
                        }

                        if let video = post.video {
                            VideoLink(video: video) {
                                RowVideoCard(video: video, showsAuthor: false)
                            }
                            .buttonStyle(.plain)
                        }

                        if let orig = post.orig {
                            DynamicDetailOrigCard(
                                orig: orig,
                                pictures: viewModel.origPictures,
                                namespace: imageNamespace,
                                onSelectImage: { previewImageURL = IdentifiableURL(url: $0) }
                            )
                        }

                        DynamicDetailActionBar(
                            likeCount: post.likeCount,
                            isLiked: post.isLiked,
                            forwardCount: post.forwardCount,
                            isLiking: viewModel.isLiking,
                            isSelf: isSelf,
                            isDeleting: viewModel.isDeleting,
                            shareURL: post.shareURL,
                            shareTitle: post.articleTitle ?? post.text,
                            onToggleLike: {
                                if auth.isLoggedIn {
                                    Task { await viewModel.toggleLike() }
                                } else {
                                    showLogin = true
                                }
                            },
                            onRepost: {
                                if auth.isLoggedIn {
                                    showRepostSheet = true
                                } else {
                                    showLogin = true
                                }
                            },
                            onRequestDelete: { showDeleteConfirm = true }
                        )

                        Divider()

                        if let commentOID = post.commentOID {
                            CommentSection(oid: commentOID, commentType: post.commentType)
                        }
                    }
                    .padding(.horizontal, AppMetrics.horizontalPadding(isRegular: isRegular))
                    .padding(.vertical, 16)
                    .readableColumn()
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
                .refreshable {
                    await viewModel.reload()
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("动态详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let post = viewModel.post {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let shareURL = post.shareURL {
                            ShareLink(item: "\(post.authorName) 的动态 - \(shareURL.absoluteString)") {
                                Label("分享动态", systemImage: "square.and.arrow.up")
                            }
                        }
                        if isSelf {
                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Label("删除动态", systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("更多操作")
                }
            }
        }
        .task {
            await viewModel.loadIfNeeded()
        }
        .onChange(of: viewModel.post) { _, updated in
            if let updated {
                onPostUpdated?(updated)
            }
        }
        .onChange(of: viewModel.errorMessage) { _, message in
            if let message {
                presentedError = message
            }
        }
        .onChange(of: presentedError) { _, message in
            if message == nil {
                viewModel.clearError()
            }
        }
        .sheet(isPresented: $showLogin) {
            LoginView()
        }
        .sheet(isPresented: $showRepostSheet) {
            if let post = viewModel.post {
                DynamicComposerSheet(repostTarget: post) {
                    toastMessage = "已转发动态"
                    Task { await viewModel.refreshSilently() }
                }
            }
        }
        .confirmationDialog(
            "确定要删除这条动态吗？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除动态", role: .destructive) {
                Task {
                    if await viewModel.deleteDynamic() {
                        onDeleted?(viewModel.dynamicID)
                        dismiss()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .fullScreenCover(item: $previewImageURL) { item in
            CommentImagePreview(url: item.url)
                .navigationTransition(.zoom(sourceID: item.url, in: imageNamespace))
        }
        .toast($toastMessage)
        .errorAlert($presentedError)
    }
}

private struct DynamicDetailAuthorHeader: View {
    let authorMid: Int64?
    let authorName: String
    let authorAvatar: URL?
    let pubTimeText: String

    var body: some View {
        if let authorMid {
            NavigationLink {
                UserProfileView(mid: authorMid)
            } label: {
                DynamicDetailAuthorRowContent(
                    authorName: authorName,
                    authorAvatar: authorAvatar,
                    pubTimeText: pubTimeText,
                    showsChevron: true
                )
            }
            .buttonStyle(.plain)
        } else {
            DynamicDetailAuthorRowContent(
                authorName: authorName,
                authorAvatar: authorAvatar,
                pubTimeText: pubTimeText,
                showsChevron: false
            )
        }
    }
}

private struct DynamicDetailAuthorRowContent: View {
    let authorName: String
    let authorAvatar: URL?
    let pubTimeText: String
    let showsChevron: Bool

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(url: authorAvatar, targetPixelWidth: 120)
                .frame(width: 42, height: 42)
                .clipShape(Circle())
                .hairlineCircleBorder()

            VStack(alignment: .leading, spacing: 3) {
                Text(authorName)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if !pubTimeText.isEmpty {
                    Text(pubTimeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct DynamicDetailPictureGrid: View {
    let pictures: [DynamicPictureItem]
    let namespace: Namespace.ID
    let onSelectImage: (URL) -> Void

    private var columns: [GridItem] {
        let count: Int
        switch pictures.count {
        case 1: count = 1
        case 2, 4: count = 2
        default: count = 3
        }
        return Array(repeating: GridItem(.flexible(), spacing: 8), count: count)
    }

    var body: some View {
        if pictures.count == 1, let first = pictures.first {
            Button {
                onSelectImage(first.fullURL)
            } label: {
                Color.clear
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .overlay {
                        RemoteImage(url: first.thumbURL, targetPixelWidth: 960)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: AppMetrics.mediaRadius, style: .continuous))
                    .hairlineBorder(cornerRadius: AppMetrics.mediaRadius)
            }
            .buttonStyle(.plain)
            .matchedTransitionSource(id: first.fullURL, in: namespace)
            .accessibilityLabel("查看动态大图")
        } else {
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(pictures) { item in
                    Button {
                        onSelectImage(item.fullURL)
                    } label: {
                        Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                RemoteImage(url: item.thumbURL, targetPixelWidth: 480)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                            .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                    }
                    .buttonStyle(.plain)
                    .matchedTransitionSource(id: item.fullURL, in: namespace)
                    .accessibilityLabel("查看动态图片")
                }
            }
        }
    }
}

struct DynamicArticleCard: View {
    let title: String
    let summary: String?
    let coverURL: URL?
    let opusID: String?
    let articleID: Int64?

    var body: some View {
        NavigationLink {
            ArticleReaderView(opusID: opusID, cvid: articleID, initialTitle: title)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("专栏", systemImage: "doc.richtext")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)

                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if let summary, !summary.isEmpty, summary != title {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let coverURL {
                    RemoteImage(url: coverURL, targetPixelWidth: 320)
                        .frame(width: 96, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                        .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                }
            }
            .contentCard(
                cornerRadius: AppMetrics.cardRadius,
                padding: 12,
                backgroundColor: Color(uiColor: .secondarySystemBackground)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct DynamicDetailOrigCard: View {
    let orig: DynamicOrigPost
    let pictures: [DynamicPictureItem]
    let namespace: Namespace.ID
    let onSelectImage: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let mid = orig.authorMid {
                NavigationLink {
                    UserProfileView(mid: mid)
                } label: {
                    Text("@\(orig.authorName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else {
                Text("@\(orig.authorName)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if !orig.text.isEmpty {
                Text(orig.text)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if orig.hasReadableArticle {
                DynamicArticleCard(
                    title: orig.articleTitle ?? "查看专栏全文",
                    summary: nil,
                    coverURL: orig.pictures.first,
                    opusID: orig.opusID,
                    articleID: orig.articleID
                )
            }

            if let origVideo = orig.video {
                VideoLink(video: origVideo) {
                    RowVideoCard(video: origVideo, showsAuthor: false)
                }
                .buttonStyle(.plain)
            }

            if !pictures.isEmpty && !orig.hasReadableArticle {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(pictures) { item in
                            Button {
                                onSelectImage(item.fullURL)
                            } label: {
                                RemoteImage(url: item.thumbURL, targetPixelWidth: 320)
                                    .frame(width: 96, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous))
                                    .hairlineBorder(cornerRadius: AppMetrics.compactRadius)
                            }
                            .buttonStyle(.plain)
                            .matchedTransitionSource(id: item.fullURL, in: namespace)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard(
            cornerRadius: AppMetrics.cardRadius,
            padding: 12,
            backgroundColor: Color(uiColor: .tertiarySystemBackground)
        )
    }
}

private struct DynamicDetailActionBar: View {
    let likeCount: Int
    let isLiked: Bool
    let forwardCount: Int
    let isLiking: Bool
    let isSelf: Bool
    let isDeleting: Bool
    let shareURL: URL?
    let shareTitle: String
    let onToggleLike: () -> Void
    let onRepost: () -> Void
    let onRequestDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggleLike) {
                HStack(spacing: 5) {
                    Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .symbolEffect(.bounce, value: isLiked)
                    Text(likeCount > 0 ? Formatters.count(likeCount) : "点赞")
                        .contentTransition(.numericText())
                }
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(isLiked ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    isLiked
                        ? AnyShapeStyle(Color.accentColor.opacity(0.12))
                        : AnyShapeStyle(Color(uiColor: .secondarySystemBackground)),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(isLiking)
            .sensoryFeedback(.impact(weight: .light), trigger: isLiked)

            Button(action: onRepost) {
                HStack(spacing: 5) {
                    Image(systemName: "arrowshape.turn.up.right")
                    Text(forwardCount > 0 ? Formatters.count(forwardCount) : "转发")
                }
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }
            .buttonStyle(.plain)

            if let shareURL {
                ShareLink(item: "\(shareTitle.isEmpty ? "哔哩哔哩动态" : shareTitle) - \(shareURL.absoluteString)") {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("分享动态")
            }

            Spacer(minLength: 0)

            if isSelf {
                Button(role: .destructive, action: onRequestDelete) {
                    Image(systemName: "trash")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isDeleting)
                .accessibilityLabel("删除动态")
            }
        }
    }
}

struct DynamicComposerSheet: View {
    var repostTarget: DynamicPost? = nil
    var onPublished: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @FocusState private var isFocused: Bool

    private let maxLength = 2000

    private var trimmedLength: Int {
        text.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    private var isOverLimit: Bool {
        trimmedLength > maxLength
    }

    private var canSubmit: Bool {
        guard !isSubmitting, !isOverLimit else { return false }
        if repostTarget != nil {
            return true
        }
        return trimmedLength > 0
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(repostTarget == nil ? "分享此刻的想法…" : "说点什么…（可选）")
                            .font(.body)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }

                    TextEditor(text: $text)
                        .font(.body)
                        .focused($isFocused)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 140)
                }

                if let target = repostTarget {
                    DynamicRepostPreviewCard(
                        authorName: target.authorName,
                        snippet: repostSnippet(for: target)
                    )
                }

                Spacer(minLength: 0)

                HStack {
                    Text(repostTarget == nil ? "纯文动态" : "转发动态")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(trimmedLength) / \(maxLength)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(isOverLimit ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
                .padding(.top, 4)
            }
            .padding(16)
            .navigationTitle(repostTarget == nil ? "发布动态" : "转发动态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        dismiss()
                    }
                    .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSubmitting {
                        ProgressView()
                    } else {
                        Button(repostTarget == nil ? "发布" : "转发") {
                            Task { await submit() }
                        }
                        .fontWeight(.semibold)
                        .disabled(!canSubmit)
                    }
                }
            }
            .onAppear {
                isFocused = true
            }
            .errorAlert($errorMessage)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func repostSnippet(for post: DynamicPost) -> String {
        if let title = post.articleTitle, !title.isEmpty {
            return title
        }
        if !post.text.isEmpty {
            return post.text
        }
        if let video = post.video {
            return video.title
        }
        return "动态内容"
    }

    private func submit() async {
        guard canSubmit else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            if let target = repostTarget {
                try await BiliAPI.repostDynamic(id: target.id, text: text)
            } else {
                try await BiliAPI.publishTextDynamic(text: text)
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onPublished?()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct DynamicRepostPreviewCard: View {
    let authorName: String
    let snippet: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("@\(authorName)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(snippet)
                .font(.footnote)
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard(
            cornerRadius: AppMetrics.compactRadius,
            padding: 10,
            backgroundColor: Color(uiColor: .secondarySystemBackground)
        )
    }
}
