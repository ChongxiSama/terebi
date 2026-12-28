import SwiftUI

struct DownloadsView: View {
    @State private var store = DownloadStore.shared
    @State private var errorText: String?
    @State private var deletionTarget: OfflineDownload?

    var body: some View {
        List {
            Section {
                Text("缓存视频时请保持 App 在前台。中断后可重试，重试会从头开始缓存。缓存完成后可离线播放。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let storageError = store.storageError {
                    Text(storageError).foregroundStyle(.red)
                }
            }
            if store.items.isEmpty {
                ContentUnavailableView("暂无离线缓存", systemImage: "arrow.down.circle", description: Text("在播放页右上角的菜单中选择「缓存视频」"))
            }
            ForEach(store.items) { item in
                Section {
                    DownloadRow(item: item, onCancel: { store.cancel(item.id) }, onRetry: { store.retry(item.id) })
                    Button("删除缓存", role: .destructive) { deletionTarget = item }
                        .font(.footnote)
                }
            }
        }
        .navigationTitle("离线缓存")
        .navigationBarTitleDisplayMode(.inline)
        .alert("删除此视频的离线缓存？", isPresented: Binding(get: { deletionTarget != nil }, set: { if !$0 { deletionTarget = nil } })) {
            Button("删除", role: .destructive) {
                guard let target = deletionTarget else { return }
                do { try store.remove(target.id) } catch { errorText = error.localizedDescription }
                deletionTarget = nil
            }
            Button("取消", role: .cancel) { deletionTarget = nil }
        } message: {
            Text("任务和本机离线文件将被删除。")
        }
        .errorAlert($errorText)
    }
}

private struct DownloadRow: View {
    let item: OfflineDownload
    let onCancel: () -> Void
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.title).font(.headline).lineLimit(2)
            Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                .font(.caption).foregroundStyle(.secondary)
            switch item.status {
            case .queued:
                HStack {
                    Text("等待缓存").foregroundStyle(.secondary)
                    Spacer()
                    Button("取消", action: onCancel)
                }
            case .downloading:
                ProgressView(value: item.progress)
                HStack {
                    Text(item.progress, format: .percent.precision(.fractionLength(0)))
                    Spacer()
                    Button("取消", action: onCancel)
                }
            case .paused, .failed:
                Text(item.error ?? "缓存已取消").font(.caption).foregroundStyle(.secondary)
                Button("重新缓存", action: onRetry)
            case .completed:
                NavigationLink {
                    OfflinePlayerView(item: item)
                } label: {
                    Label("离线播放", systemImage: "play.circle.fill")
                }
            }
        }
        .padding(.vertical, 4)
    }
}
