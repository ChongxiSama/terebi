import SwiftUI
import UIKit

struct PopularFeedView: View {
    let mode: PopularMode
    var isActive: Bool = true

    @Environment(AuthStore.self) private var auth
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var viewModel = PopularViewModel()
    @State private var rankingViewModel = RankingViewModel()
    @State private var showShorts = false
    @State private var toastMessage: String?
    @State private var successHapticTick = 0
    @Namespace private var shortsZoomNamespace

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    var body: some View {
        Group {
            if mode == .hot {
                PopularHotContent(
                    viewModel: viewModel,
                    isRegular: isRegular,
                    isLoggedIn: auth.isLoggedIn,
                    onAddWatchLater: { bvid in Task { await addToWatchLater(bvid: bvid) } },
                    onCopyBVID: copyBVID
                )
            } else {
                PopularRankingContent(
                    viewModel: rankingViewModel,
                    isRegular: isRegular,
                    isLoggedIn: auth.isLoggedIn,
                    onAddWatchLater: { bvid in Task { await addToWatchLater(bvid: bvid) } },
                    onCopyBVID: copyBVID
                )
            }
        }
        .toolbar {
            if isActive {
                ToolbarItem(placement: .topBarTrailing) {
                    let activeItems = mode == .hot ? viewModel.items : rankingViewModel.items
                    if !activeItems.isEmpty {
                        Button {
                            showShorts = true
                        } label: {
                            Image(systemName: "play.rectangle.on.rectangle")
                        }
                        .accessibilityLabel("竖屏连播")
                    }
                }
                .matchedTransitionSource(id: "shortsFeed", in: shortsZoomNamespace)
            }
        }
        .fullScreenCover(isPresented: $showShorts) {
            ShortVideoFeedView(videos: mode == .hot ? viewModel.items : rankingViewModel.items)
                .navigationTransition(.zoom(sourceID: "shortsFeed", in: shortsZoomNamespace))
        }
        .toast($toastMessage)
        .sensoryFeedback(.success, trigger: successHapticTick)
        .task(id: mode) {
            switch mode {
            case .hot:
                await viewModel.loadIfNeeded()
            case .ranking:
                await rankingViewModel.loadIfNeeded()
            }
        }
    }

    private func addToWatchLater(bvid: String) async {
        do {
            try await BiliAPI.addWatchLater(bvid: bvid)
            successHapticTick += 1
            toastMessage = "已加入稍后再看"
        } catch {
            toastMessage = "操作失败：\(error.localizedDescription)"
        }
    }

    private func copyBVID(_ bvid: String) {
        UIPasteboard.general.string = bvid
        successHapticTick += 1
        toastMessage = "已复制 \(bvid)"
    }
}

private struct PopularHotContent: View {
    let viewModel: PopularViewModel
    let isRegular: Bool
    let isLoggedIn: Bool
    let onAddWatchLater: (String) -> Void
    let onCopyBVID: (String) -> Void

    var body: some View {
        if case .failed(let message) = viewModel.state, viewModel.items.isEmpty {
            ErrorStateView(message: message) { await viewModel.loadInitial() }
        } else if viewModel.items.isEmpty {
            if viewModel.state == .loaded {
                ContentUnavailableView {
                    Label("暂无热门内容", systemImage: "flame")
                } description: {
                    Text("下拉刷新或稍后再试")
                } actions: {
                    Button("刷新") {
                        Task { await viewModel.loadInitial() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if isRegular {
            ScrollView {
                LazyVGrid(columns: AppMetrics.videoGridColumns(isRegular: true), spacing: 20) {
                    ForEach(viewModel.items) { video in
                        VideoLink(video: video) {
                            GridVideoCard(video: video)
                        }
                        .buttonStyle(CardPressButtonStyle())
                        .contextMenu {
                            PopularCardContextMenu(
                                video: video,
                                isLoggedIn: isLoggedIn,
                                onAddWatchLater: onAddWatchLater,
                                onCopyBVID: onCopyBVID
                            )
                        } preview: {
                            VideoContextPreview(video: video)
                        }
                    }
                }
                .padding(.horizontal, AppMetrics.regularPageMargin)
                .padding(.top, 10)

                if viewModel.isLoadingMore {
                    ProgressView().padding(.vertical, 20)
                } else if let error = viewModel.loadMoreError {
                    VStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button("重试加载") { Task { await viewModel.loadMore() } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    .padding(.vertical, 16)
                } else if viewModel.hasMore {
                    Color.clear.frame(height: 1).onAppear {
                        Task { await viewModel.loadMore() }
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .refreshable { await viewModel.refresh() }
        } else {
            List {
                ForEach(viewModel.items) { video in
                    VideoLink(video: video) {
                        RowVideoCard(video: video)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        PopularCardContextMenu(
                            video: video,
                            isLoggedIn: isLoggedIn,
                            onAddWatchLater: onAddWatchLater,
                            onCopyBVID: onCopyBVID
                        )
                    } preview: {
                        VideoContextPreview(video: video)
                    }
                }

                if viewModel.isLoadingMore {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .listRowSeparator(.hidden)
                } else if let error = viewModel.loadMoreError {
                    VStack(spacing: 8) {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button("重试加载") { Task { await viewModel.loadMore() } }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .listRowSeparator(.hidden)
                } else if viewModel.hasMore {
                    Color.clear.frame(height: 1).listRowSeparator(.hidden).onAppear {
                        Task { await viewModel.loadMore() }
                    }
                }
            }
            .listStyle(.plain)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .refreshable { await viewModel.refresh() }
        }
    }
}

private struct PopularRankingContent: View {
    let viewModel: RankingViewModel
    let isRegular: Bool
    let isLoggedIn: Bool
    let onAddWatchLater: (String) -> Void
    let onCopyBVID: (String) -> Void

    var body: some View {
        if case .failed(let message) = viewModel.state, viewModel.items.isEmpty {
            ErrorStateView(message: message) { await viewModel.loadIfNeeded() }
        } else if viewModel.items.isEmpty {
            if viewModel.state == .loaded {
                ContentUnavailableView {
                    Label("暂无排行内容", systemImage: "chart.bar")
                } description: {
                    Text("下拉刷新或稍后再试")
                } actions: {
                    Button("刷新") {
                        Task { await viewModel.loadIfNeeded() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if isRegular {
            ScrollView {
                LazyVGrid(columns: AppMetrics.videoGridColumns(isRegular: true), spacing: 20) {
                    ForEach(Array(viewModel.items.enumerated()), id: \.element.bvid) { index, video in
                        VideoLink(video: video) {
                            GridVideoCard(video: video, rank: index + 1)
                        }
                        .buttonStyle(CardPressButtonStyle())
                        .contextMenu {
                            PopularCardContextMenu(
                                video: video,
                                isLoggedIn: isLoggedIn,
                                onAddWatchLater: onAddWatchLater,
                                onCopyBVID: onCopyBVID
                            )
                        } preview: {
                            VideoContextPreview(video: video)
                        }
                    }
                }
                .padding(.horizontal, AppMetrics.regularPageMargin)
                .padding(.top, 10)
                .padding(.bottom, 24)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .refreshable { await viewModel.refresh() }
        } else {
            List {
                ForEach(Array(viewModel.items.enumerated()), id: \.element.bvid) { index, video in
                    VideoLink(video: video) {
                        RowVideoCard(video: video, rank: index + 1)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        PopularCardContextMenu(
                            video: video,
                            isLoggedIn: isLoggedIn,
                            onAddWatchLater: onAddWatchLater,
                            onCopyBVID: onCopyBVID
                        )
                    } preview: {
                        VideoContextPreview(video: video)
                    }
                }
            }
            .listStyle(.plain)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .refreshable { await viewModel.refresh() }
        }
    }
}

private struct PopularCardContextMenu: View {
    let video: VideoCard
    let isLoggedIn: Bool
    let onAddWatchLater: (String) -> Void
    let onCopyBVID: (String) -> Void

    var body: some View {
        if isLoggedIn {
            Button {
                onAddWatchLater(video.bvid)
            } label: {
                Label("稍后再看", systemImage: "clock")
            }
        }
        if let shareURL = URL(string: "https://www.bilibili.com/video/\(video.bvid)") {
            ShareLink(item: "\(video.title) - \(shareURL.absoluteString)") {
                Label("分享视频", systemImage: "square.and.arrow.up")
            }
        }
        Button {
            onCopyBVID(video.bvid)
        } label: {
            Label("复制 BV 号", systemImage: "doc.on.doc")
        }
    }
}
