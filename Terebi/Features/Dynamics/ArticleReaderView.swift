import Observation
import SwiftUI
import UIKit

enum ArticleFontScale: String, CaseIterable, Equatable, Sendable {
    case small = "小"
    case medium = "中"
    case large = "大"

    static let storageKey = "article.reader.fontScale"

    var bodyFontSize: CGFloat {
        switch self {
        case .small: return 15
        case .medium: return 17
        case .large: return 20
        }
    }

    var headingFontSize: CGFloat {
        switch self {
        case .small: return 19
        case .medium: return 22
        case .large: return 25
        }
    }

    var lineSpacing: CGFloat {
        switch self {
        case .small: return 6
        case .medium: return 8
        case .large: return 10
        }
    }
}

@MainActor
@Observable
final class ArticleReaderViewModel {
    let opusID: String?
    let cvid: Int64?
    let initialTitle: String?

    private(set) var document: ArticleDocument?
    private(set) var state: LoadState = .idle
    private(set) var isFollowing = false
    private(set) var isTogglingFollow = false
    private(set) var isLiking = false
    private(set) var errorMessage: String?

    init(opusID: String? = nil, cvid: Int64? = nil, initialTitle: String? = nil) {
        self.opusID = opusID
        self.cvid = cvid
        self.initialTitle = initialTitle
    }

    func loadIfNeeded() async {
        guard state == .idle else { return }
        await reload()
    }

    func reload() async {
        state = .loading
        do {
            let loaded: ArticleDocument
            if let opusID, !opusID.isEmpty {
                loaded = try await BiliAPI.opusDetail(id: opusID)
            } else if let cvid, cvid > 0 {
                loaded = try await BiliAPI.articleDetail(cvid: cvid)
            } else {
                throw APIError.invalidURL
            }
            document = loaded
            state = .loaded
            await refreshFollowStatus()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func refreshFollowStatus() async {
        guard let mid = document?.authorMid,
              AuthStore.shared.isLoggedIn,
              AuthStore.shared.profile?.mid != mid
        else {
            isFollowing = false
            return
        }
        isFollowing = (try? await BiliAPI.isFollowing(mid: mid)) ?? false
    }

    func toggleFollow() async {
        guard let mid = document?.authorMid, !isTogglingFollow else { return }
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        let target = !isFollowing
        do {
            try await BiliAPI.setFollowing(mid: mid, following: target)
            isFollowing = target
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleLike() async {
        guard var doc = document, !isLiking else { return }
        isLiking = true
        defer { isLiking = false }
        let target = !doc.isLiked
        do {
            if let opusID = doc.opusID, !opusID.isEmpty {
                try await BiliAPI.likeDynamic(id: opusID, liked: target)
            } else if let cvid = doc.cvid, cvid > 0 {
                try await HTTPClient.shared.postVoid(
                    "/x/article/like",
                    form: ["id": "\(cvid)", "type": target ? "1" : "2"]
                )
            } else {
                throw APIError.invalidURL
            }
            doc.isLiked = target
            doc.likeCount = max(0, doc.likeCount + (target ? 1 : -1))
            document = doc
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearError() {
        errorMessage = nil
    }
}

struct ArticleReaderView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var viewModel: ArticleReaderViewModel
    @State private var fontScale: ArticleFontScale = {
        let saved = UserDefaults.standard.string(forKey: ArticleFontScale.storageKey)
        return saved.flatMap(ArticleFontScale.init(rawValue:)) ?? .medium
    }()
    @State private var previewImageURL: IdentifiableURL?
    @State private var showLogin = false
    @State private var presentedError: String?
    @Namespace private var imageNamespace

    init(opusID: String? = nil, cvid: Int64? = nil, initialTitle: String? = nil) {
        _viewModel = State(initialValue: ArticleReaderViewModel(opusID: opusID, cvid: cvid, initialTitle: initialTitle))
    }

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var isSelf: Bool {
        guard let myMid = auth.profile?.mid, let authorMid = viewModel.document?.authorMid else {
            return false
        }
        return myMid == authorMid
    }

    var body: some View {
        Group {
            if case .failed(let message) = viewModel.state, viewModel.document == nil {
                ErrorStateView(message: message) {
                    await viewModel.reload()
                }
            } else if let doc = viewModel.document {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ArticleReaderHeader(
                            title: doc.title.isEmpty ? (viewModel.initialTitle ?? "专栏") : doc.title,
                            coverURL: doc.coverURL,
                            authorMid: doc.authorMid,
                            authorName: doc.authorName,
                            authorAvatar: doc.authorAvatar,
                            pubTimeText: doc.pubTimeText,
                            isSelf: isSelf,
                            isFollowing: viewModel.isFollowing,
                            isTogglingFollow: viewModel.isTogglingFollow,
                            isLoggedIn: auth.isLoggedIn,
                            namespace: imageNamespace,
                            onSelectCover: { previewImageURL = IdentifiableURL(url: $0) },
                            onToggleFollow: { Task { await viewModel.toggleFollow() } },
                            onRequireLogin: { showLogin = true }
                        )

                        if doc.blocks.isEmpty {
                            ContentUnavailableView("暂无正文内容", systemImage: "doc.plaintext")
                                .padding(.vertical, 24)
                        } else {
                            ArticleReaderContentBlocks(
                                blocks: doc.blocks,
                                fontScale: fontScale,
                                namespace: imageNamespace,
                                onSelectImage: { previewImageURL = IdentifiableURL(url: $0) }
                            )
                        }

                        ArticleReaderFooterBar(
                            likeCount: doc.likeCount,
                            isLiked: doc.isLiked,
                            commentCount: doc.commentCount,
                            isLiking: viewModel.isLiking,
                            shareURL: doc.shareURL,
                            shareTitle: doc.title,
                            onToggleLike: {
                                if auth.isLoggedIn {
                                    Task { await viewModel.toggleLike() }
                                } else {
                                    showLogin = true
                                }
                            }
                        )

                        Divider()

                        if let commentOID = doc.commentOID {
                            CommentSection(oid: commentOID, commentType: doc.commentType)
                        }
                    }
                    .padding(.horizontal, isRegular ? 32 : 20)
                    .padding(.top, 16)
                    .padding(.bottom, 32)
                    .readableColumn(maxWidth: 720)
                }
                .background(Color(uiColor: .systemBackground))
                .scrollEdgeEffectStyle(.soft, for: .all)
                .refreshable {
                    await viewModel.reload()
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle("专栏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("正文字号", selection: $fontScale) {
                        ForEach(ArticleFontScale.allCases, id: \.self) { scale in
                            Text("字号：\(scale.rawValue)").tag(scale)
                        }
                    }
                } label: {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel("调节字号")

                if let doc = viewModel.document, let shareURL = doc.shareURL {
                    ShareLink(item: "\(doc.title) - \(shareURL.absoluteString)") {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("分享专栏")
                }
            }
        }
        .task {
            await viewModel.loadIfNeeded()
        }
        .onChange(of: fontScale) { _, newValue in
            UserDefaults.standard.set(newValue.rawValue, forKey: ArticleFontScale.storageKey)
        }
        .onChange(of: auth.isLoggedIn) { _, _ in
            Task { await viewModel.refreshFollowStatus() }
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
        .fullScreenCover(item: $previewImageURL) { item in
            CommentImagePreview(url: item.url)
                .navigationTransition(.zoom(sourceID: item.url, in: imageNamespace))
        }
        .errorAlert($presentedError)
    }
}

private struct ArticleReaderHeader: View {
    let title: String
    let coverURL: URL?
    let authorMid: Int64?
    let authorName: String
    let authorAvatar: URL?
    let pubTimeText: String
    let isSelf: Bool
    let isFollowing: Bool
    let isTogglingFollow: Bool
    let isLoggedIn: Bool
    let namespace: Namespace.ID
    let onSelectCover: (URL) -> Void
    let onToggleFollow: () -> Void
    let onRequireLogin: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let coverURL {
                let fullURL = DynamicPostRow.fullResolutionURL(coverURL)
                Button {
                    onSelectCover(fullURL)
                } label: {
                    Color.clear
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay {
                            RemoteImage(url: coverURL, targetPixelWidth: 1200)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: AppMetrics.cardRadius, style: .continuous))
                        .hairlineBorder(cornerRadius: AppMetrics.cardRadius)
                }
                .buttonStyle(.plain)
                .matchedTransitionSource(id: fullURL, in: namespace)
                .accessibilityLabel("查看封面大图")
            }

            Text(title)
                .font(.title.weight(.bold))
                .lineSpacing(4)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                if let authorMid {
                    NavigationLink {
                        UserProfileView(mid: authorMid)
                    } label: {
                        ArticleAuthorIdentity(
                            authorName: authorName,
                            authorAvatar: authorAvatar,
                            pubTimeText: pubTimeText
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    ArticleAuthorIdentity(
                        authorName: authorName,
                        authorAvatar: authorAvatar,
                        pubTimeText: pubTimeText
                    )
                }

                Spacer(minLength: 8)

                if !isSelf, authorMid != nil {
                    Button {
                        if isLoggedIn { onToggleFollow() } else { onRequireLogin() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isFollowing ? "checkmark" : "plus")
                                .font(.caption2.weight(.bold))
                            Text(isFollowing ? "已关注" : "关注")
                                .font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(isFollowing ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            isFollowing
                                ? AnyShapeStyle(Color(uiColor: .secondarySystemBackground))
                                : AnyShapeStyle(Color.accentColor),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isTogglingFollow)
                    .sensoryFeedback(.success, trigger: isFollowing)
                }
            }

            Divider()
        }
    }
}

private struct ArticleAuthorIdentity: View {
    let authorName: String
    let authorAvatar: URL?
    let pubTimeText: String

    var body: some View {
        HStack(spacing: 10) {
            RemoteImage(url: authorAvatar, targetPixelWidth: 96)
                .frame(width: 38, height: 38)
                .clipShape(Circle())
                .hairlineCircleBorder()

            VStack(alignment: .leading, spacing: 2) {
                Text(authorName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !pubTimeText.isEmpty {
                    Text(pubTimeText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

private struct ArticleReaderContentBlocks: View {
    let blocks: [ArticleBlock]
    let fontScale: ArticleFontScale
    let namespace: Namespace.ID
    let onSelectImage: (URL) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(blocks) { block in
                ArticleBlockRow(
                    block: block,
                    fontScale: fontScale,
                    namespace: namespace,
                    onSelectImage: onSelectImage
                )
            }
        }
    }
}

private struct ArticleBlockRow: View {
    let block: ArticleBlock
    let fontScale: ArticleFontScale
    let namespace: Namespace.ID
    let onSelectImage: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch block {
            case .heading(_, let text):
                Text(text)
                    .font(.system(size: fontScale.headingFontSize, weight: .bold))
                    .lineSpacing(4)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .padding(.top, 6)
                    .fixedSize(horizontal: false, vertical: true)

            case .paragraph(_, let text):
                Text(text)
                    .font(.system(size: fontScale.bodyFontSize))
                    .lineSpacing(fontScale.lineSpacing)
                    .foregroundStyle(.primary.opacity(0.92))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

            case .quote(_, let text):
                HStack(alignment: .top, spacing: 12) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color.accentColor.opacity(0.65))
                        .frame(width: 3)

                    Text(text)
                        .font(.system(size: fontScale.bodyFontSize - 1))
                        .lineSpacing(fontScale.lineSpacing - 1)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: AppMetrics.compactRadius, style: .continuous)
                )

            case .image(_, let url, let caption):
                let fullURL = DynamicPostRow.fullResolutionURL(url)
                Button {
                    onSelectImage(fullURL)
                } label: {
                    RemoteImage(url: url, contentMode: .fit, targetPixelWidth: 1200)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: AppMetrics.mediaRadius, style: .continuous))
                        .hairlineBorder(cornerRadius: AppMetrics.mediaRadius)
                }
                .buttonStyle(.plain)
                .matchedTransitionSource(id: fullURL, in: namespace)
                .accessibilityLabel(caption ?? "查看插图")

                if let caption, !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }

            case .divider:
                Divider()
                    .padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ArticleReaderFooterBar: View {
    let likeCount: Int
    let isLiked: Bool
    let commentCount: Int
    let isLiking: Bool
    let shareURL: URL?
    let shareTitle: String
    let onToggleLike: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onToggleLike) {
                HStack(spacing: 6) {
                    Image(systemName: isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .symbolEffect(.bounce, value: isLiked)
                    Text(likeCount > 0 ? Formatters.count(likeCount) : "赞")
                        .contentTransition(.numericText())
                }
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(isLiked ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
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

            if commentCount > 0 {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.right")
                    Text(Formatters.count(commentCount))
                }
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }

            Spacer(minLength: 0)

            if let shareURL {
                ShareLink(item: "\(shareTitle) - \(shareURL.absoluteString)") {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 8)
    }
}
