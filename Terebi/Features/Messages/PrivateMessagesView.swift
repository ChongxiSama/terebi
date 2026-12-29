import Observation
import PhotosUI
import SwiftUI

@MainActor
@Observable
final class PrivateConversationsModel {
    private(set) var items: [PrivateConversation] = []
    private(set) var accountID: UUID?
    private(set) var isLoading = false
    private(set) var isRefreshing = false
    private(set) var hasMore = false
    private(set) var error: String?
    private(set) var pinnedIDs: Set<Int64> = []
    private(set) var mutedIDs: Set<Int64> = []
    private(set) var updatingPeerIDs: Set<Int64> = []
    var toastMessage: String?
    private var cursor: Int64?
    private var generation = UUID()
    private var persistedMid: Int64?
    private var markingReadIDs: Set<Int64> = []

    private func stateKey(_ name: String, mid: Int64) -> String {
        "privateMessages.\(name).\(mid)"
    }

    private func loadPersistedFlags(for mid: Int64?) {
        guard let mid else {
            pinnedIDs = []
            mutedIDs = []
            return
        }
        let defaults = UserDefaults.standard
        let pinned = defaults.array(forKey: stateKey("pinned", mid: mid)) as? [NSNumber] ?? []
        let muted = defaults.array(forKey: stateKey("muted", mid: mid)) as? [NSNumber] ?? []
        pinnedIDs = Set(pinned.map(\.int64Value))
        mutedIDs = Set(muted.map(\.int64Value))
    }

    private func savePersistedFlags(for mid: Int64?) {
        let resolvedMid: Int64?
        if let mid {
            resolvedMid = mid
        } else if AuthStore.shared.isLoggedIn, let loaded = AuthStore.shared.profile?.mid {
            persistedMid = loaded
            resolvedMid = loaded
        } else {
            return
        }
        guard let targetMid = resolvedMid else { return }
        let defaults = UserDefaults.standard
        defaults.set(Array(pinnedIDs), forKey: stateKey("pinned", mid: targetMid))
        defaults.set(Array(mutedIDs), forKey: stateKey("muted", mid: targetMid))
    }

    func load(reset: Bool) async {
        guard reset || (!isRefreshing && !isLoading && hasMore) else { return }
        if reset {
            generation = UUID()
            isRefreshing = false
            let currentMid = AuthStore.shared.isLoggedIn ? AuthStore.shared.profile?.mid : nil
            if accountID != AuthStore.shared.sessionID || persistedMid != currentMid {
                if currentMid == nil, let previousMid = persistedMid {
                    UserDefaults.standard.removeObject(forKey: stateKey("pinned", mid: previousMid))
                    UserDefaults.standard.removeObject(forKey: stateKey("muted", mid: previousMid))
                }
                persistedMid = currentMid
                loadPersistedFlags(for: currentMid)
            }
            accountID = AuthStore.shared.sessionID
            items = []
            cursor = nil
            hasMore = false
        }
        let id = generation
        isLoading = true
        error = nil
        defer { if generation == id { isLoading = false } }
        do {
            let account = try SocialAccountContext.capture()
            guard account.sessionID == accountID else { throw CancellationError() }
            let previous = cursor
            let page = try await BiliAPI.privateConversations(account: account, before: cursor)
            try account.validate()
            guard generation == id else { return }
            var seen = Set(items.map(\.id))
            items.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
            cursor = page.cursor
            hasMore = page.hasMore && page.cursor != nil && page.cursor != previous
        } catch {
            guard generation == id, accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func refreshLatest() async {
        guard !isLoading, !isRefreshing, accountID == AuthStore.shared.sessionID else { return }
        let id = generation
        isRefreshing = true
        defer { if generation == id { isRefreshing = false } }
        do {
            let account = try SocialAccountContext.capture()
            let page = try await BiliAPI.privateConversations(account: account)
            try account.validate()
            guard generation == id else { return }
            var merged: [Int64: PrivateConversation] = [:]
            for item in items + page.items { merged[item.id] = item }
            items = merged.values.sorted { $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp > $1.timestamp }
            if cursor == nil { cursor = page.cursor; hasMore = page.hasMore && cursor != nil }
            error = nil
        } catch {
            guard generation == id, accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func clearAllUnread() async {
        guard accountID == AuthStore.shared.sessionID else { return }
        do {
            let account = try SocialAccountContext.capture()
            guard account.sessionID == accountID else { throw CancellationError() }
            let count = try await BiliAPI.clearAllPrivateUnread(account: account)
            try account.validate()
            guard accountID == AuthStore.shared.sessionID else { return }
            toastMessage = count > 0 ? "已将 \(count) 个会话标为已读" : "没有未读会话"
            await load(reset: true)
        } catch {
            guard accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            toastMessage = error.localizedDescription
        }
    }

    func togglePinned(peerID: Int64) async {
        guard accountID == AuthStore.shared.sessionID, updatingPeerIDs.insert(peerID).inserted else { return }
        defer { updatingPeerIDs.remove(peerID) }
        let next = !pinnedIDs.contains(peerID)
        do {
            let account = try SocialAccountContext.capture()
            guard account.sessionID == accountID else { throw CancellationError() }
            try await BiliAPI.setPrivateSessionPinned(peerID: peerID, pinned: next, account: account)
            try account.validate()
            guard accountID == AuthStore.shared.sessionID else { return }
            if next { pinnedIDs.insert(peerID) } else { pinnedIDs.remove(peerID) }
            savePersistedFlags(for: persistedMid)
            toastMessage = next ? "已置顶" : "已取消置顶"
        } catch {
            guard accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            toastMessage = error.localizedDescription
        }
    }

    func toggleDoNotDisturb(peerID: Int64) async {
        guard accountID == AuthStore.shared.sessionID, updatingPeerIDs.insert(peerID).inserted else { return }
        defer { updatingPeerIDs.remove(peerID) }
        let next = !mutedIDs.contains(peerID)
        do {
            let account = try SocialAccountContext.capture()
            guard account.sessionID == accountID else { throw CancellationError() }
            try await BiliAPI.setPrivateSessionDoNotDisturb(peerID: peerID, enabled: next, account: account)
            try account.validate()
            guard accountID == AuthStore.shared.sessionID else { return }
            if next { mutedIDs.insert(peerID) } else { mutedIDs.remove(peerID) }
            savePersistedFlags(for: persistedMid)
            toastMessage = next ? "已开启免打扰" : "已关闭免打扰"
        } catch {
            guard accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            toastMessage = error.localizedDescription
        }
    }

    func removeSession(peerID: Int64) async {
        guard accountID == AuthStore.shared.sessionID, updatingPeerIDs.insert(peerID).inserted else { return }
        defer { updatingPeerIDs.remove(peerID) }
        do {
            let account = try SocialAccountContext.capture()
            guard account.sessionID == accountID else { throw CancellationError() }
            try await BiliAPI.removePrivateSession(peerID: peerID, account: account)
            try account.validate()
            guard accountID == AuthStore.shared.sessionID else { return }
            items.removeAll { $0.id == peerID }
            pinnedIDs.remove(peerID)
            mutedIDs.remove(peerID)
            savePersistedFlags(for: persistedMid)
            toastMessage = "已删除会话"
            await refreshLatest()
        } catch {
            guard accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            toastMessage = error.localizedDescription
        }
    }

    func markReadIfNeeded(_ item: PrivateConversation) {
        guard item.unread > 0,
              accountID == AuthStore.shared.sessionID,
              markingReadIDs.insert(item.id).inserted else { return }
        let expectedAccountID = accountID
        let peerID = item.id
        Task {
            defer { markingReadIDs.remove(peerID) }
            do {
                let account = try SocialAccountContext.capture()
                guard account.sessionID == expectedAccountID else { return }
                let page = try await BiliAPI.privateMessages(peerID: peerID, account: account)
                try account.validate()
                let ackSeqno = page.items.map(\.sequence).max() ?? 0
                guard ackSeqno > 0 else { return }
                try await BiliAPI.markPrivateSessionRead(peerID: peerID, ackSeqno: ackSeqno, account: account)
                try account.validate()
                await refreshLatest()
            } catch is CancellationError {
                return
            } catch {
                guard (error as? URLError)?.code != .cancelled,
                      expectedAccountID == AuthStore.shared.sessionID,
                      !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    func cancel() {
        generation = UUID()
        isLoading = false
        isRefreshing = false
    }
}

@MainActor
@Observable
final class PrivateChatModel {
    private(set) var items: [PrivateMessage] = []
    private(set) var accountID: UUID?
    private(set) var ownID: Int64?
    private(set) var isLoading = false
    private(set) var isRefreshing = false
    private(set) var isSending = false
    private(set) var hasMore = false
    private(set) var error: String?
    private(set) var sendError: String?
    var draft = ""
    private var cursor: Int64?
    private var generation = UUID()
    private var sendGeneration = UUID()
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private let captureAccount: @MainActor () throws -> SocialAccountContext
    @ObservationIgnored private let validateAccount: @MainActor (SocialAccountContext) throws -> Void
    @ObservationIgnored private let fetchMessages: @MainActor (Int64, SocialAccountContext, Int64?) async throws -> PrivateMessagesPage
    @ObservationIgnored private let sendText: @MainActor (String, Int64, SocialAccountContext) async throws -> PrivateMessage

    init(
        captureAccount: @escaping @MainActor () throws -> SocialAccountContext = { try SocialAccountContext.capture() },
        validateAccount: @escaping @MainActor (SocialAccountContext) throws -> Void = { try $0.validate() },
        fetchMessages: @escaping @MainActor (Int64, SocialAccountContext, Int64?) async throws -> PrivateMessagesPage = {
            try await BiliAPI.privateMessages(peerID: $0, account: $1, before: $2)
        },
        sendText: @escaping @MainActor (String, Int64, SocialAccountContext) async throws -> PrivateMessage = {
            try await BiliAPI.sendPrivateText($0, peerID: $1, account: $2)
        }
    ) {
        self.captureAccount = captureAccount
        self.validateAccount = validateAccount
        self.fetchMessages = fetchMessages
        self.sendText = sendText
    }

    func load(peerID: Int64, reset: Bool) async {
        guard reset || (!isRefreshing && !isLoading && hasMore) else { return }
        if reset {
            generation = UUID()
            isRefreshing = false
            if accountID != AuthStore.shared.sessionID {
                sendTask?.cancel()
                sendGeneration = UUID()
                isSending = false
                draft = ""
                sendError = nil
                items = []
            }
            accountID = AuthStore.shared.sessionID
            ownID = AuthStore.shared.profile?.mid
            cursor = nil
            hasMore = false
        }
        let id = generation
        isLoading = true
        error = nil
        defer { if generation == id { isLoading = false } }
        do {
            let account = try captureAccount()
            guard accountID == account.sessionID else { throw CancellationError() }
            let previous = cursor
            let page = try await fetchMessages(peerID, account, cursor)
            try validateAccount(account)
            guard generation == id else { return }
            if reset {
                let receivedIDs = Set(page.items.map(\.id))
                let recentSent = items.filter { $0.sequence == 0 && !receivedIDs.contains($0.id) }
                items = page.items + recentSent
            } else {
                var seen = Set(items.map(\.id))
                items.insert(contentsOf: page.items.filter { seen.insert($0.id).inserted }, at: 0)
            }
            cursor = page.cursor
            hasMore = page.hasMore && cursor != nil && cursor != previous
        } catch {
            guard generation == id, accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    static func mergeMessages(_ existing: [PrivateMessage], latest: [PrivateMessage]) -> [PrivateMessage] {
        var merged: [String: PrivateMessage] = [:]
        for message in existing + latest { merged[message.id] = message }
        return merged.values.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
            if $0.sequence != $1.sequence { return $0.sequence < $1.sequence }
            return $0.id < $1.id
        }
    }

    func refreshLatest(peerID: Int64) async {
        guard !isLoading, !isRefreshing, !isSending, accountID == AuthStore.shared.sessionID else { return }
        let id = generation
        isRefreshing = true
        defer { if generation == id { isRefreshing = false } }
        do {
            let account = try captureAccount()
            guard account.sessionID == accountID else { throw CancellationError() }
            let page = try await fetchMessages(peerID, account, nil)
            try validateAccount(account)
            guard generation == id else { return }
            items = Self.mergeMessages(items, latest: page.items)
            if cursor == nil { cursor = page.cursor; hasMore = page.hasMore && cursor != nil }
            error = nil
        } catch {
            guard generation == id, accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func send(peerID: Int64) {
        guard !isSending else { return }
        let account: SocialAccountContext
        do {
            account = try captureAccount()
            guard account.sessionID == accountID else { throw CancellationError() }
            _ = try BiliAPI.privateTextPayload(draft)
        } catch { sendError = error.localizedDescription; return }
        let text = draft
        let sendID = UUID()
        sendGeneration = sendID
        isSending = true
        sendError = nil
        sendTask = Task {
            defer {
                if sendGeneration == sendID { isSending = false }
            }
            do {
                let message = try await sendText(text, peerID, account)
                try validateAccount(account)
                guard accountID == account.sessionID, sendGeneration == sendID else { return }
                if !items.contains(where: { $0.id == message.id }) { items.append(message) }
                if draft == text { draft = "" }
            } catch {
                guard sendGeneration == sendID, accountID == account.sessionID, accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
                sendError = "\(error.localizedDescription)\n若网络中断，请先刷新确认是否送达，再重试，避免重复发送。"
            }
        }
    }

    func reportSendError(_ message: String) {
        sendError = message
    }

    func sendImage(data: Data, fileName: String, peerID: Int64) {
        guard !isSending else { return }
        let account: SocialAccountContext
        do {
            account = try captureAccount()
            guard account.sessionID == accountID else { throw CancellationError() }
        } catch { sendError = error.localizedDescription; return }
        let sendID = UUID()
        sendGeneration = sendID
        isSending = true
        sendError = nil
        sendTask = Task {
            var didSend = false
            do {
                defer {
                    if sendGeneration == sendID { isSending = false }
                }
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try DynamicPhotoProcessor.prepare(data)
                }.value
                try validateAccount(account)
                let message = try await BiliAPI.sendPrivateImage(
                    data: prepared,
                    fileName: fileName,
                    peerID: peerID,
                    account: account
                )
                try validateAccount(account)
                guard accountID == account.sessionID, sendGeneration == sendID else { return }
                if !items.contains(where: { $0.id == message.id }) { items.append(message) }
                didSend = true
            } catch {
                guard sendGeneration == sendID, accountID == account.sessionID, accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
                sendError = error.localizedDescription
            }
            if didSend {
                await refreshLatest(peerID: peerID)
            }
        }
    }

    func recall(message: PrivateMessage, peerID: Int64) async {
        guard message.senderID == ownID, !message.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let account: SocialAccountContext
        do {
            account = try captureAccount()
            guard account.sessionID == accountID else { throw CancellationError() }
        } catch {
            guard accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            sendError = error.localizedDescription
            return
        }
        do {
            try await BiliAPI.recallPrivateMessage(msgKey: message.id, peerID: peerID, account: account)
            try validateAccount(account)
            guard accountID == account.sessionID else { return }
            sendError = nil
            await refreshLatest(peerID: peerID)
        } catch {
            guard accountID == account.sessionID, accountID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            sendError = error.localizedDescription
        }
    }

    func cancel() {
        generation = UUID()
        sendTask?.cancel()
        sendGeneration = UUID()
        sendTask = nil
        isSending = false
        isLoading = false
        isRefreshing = false
    }
}

private struct PrivateChatDestination: Hashable {
    let peerID: Int64
    var name: String?
    var faceURL: URL?
}

@MainActor
@Observable
private final class PrivateProfileLoader {
    private(set) var profile: PrivateProfile?

    func load(peerID: Int64, sessionID: UUID, needsProfile: Bool) async {
        profile = nil
        guard needsProfile else { return }
        let result = await BiliAPI.privateProfile(mid: peerID, sessionID: sessionID)
        guard !Task.isCancelled, sessionID == AuthStore.shared.sessionID else { return }
        profile = result
    }
}

struct PrivateMessagesView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var model = PrivateConversationsModel()
    @State private var showNewChat = false
    @State private var peerText = ""
    @State private var selectedPeer: PrivateChatDestination?
    @State private var pendingDeletePeer: PrivateConversation?
    @State private var isClearingUnread = false

    var body: some View {
        @Bindable var model = model
        List {
            if !auth.isLoggedIn {
                ContentUnavailableView("请先登录", systemImage: "person.crop.circle")
            } else if model.accountID == auth.sessionID {
                ForEach(model.items) { item in
                    let isPinned = model.pinnedIDs.contains(item.id)
                    let isMuted = model.mutedIDs.contains(item.id)
                    let isUpdating = model.updatingPeerIDs.contains(item.id)
                    PrivateConversationRow(
                        item: item,
                        sessionID: auth.sessionID,
                        isPinned: isPinned,
                        isMuted: isMuted
                    ) { destination in
                        model.markReadIfNeeded(item)
                        selectedPeer = destination
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("删除", role: .destructive) {
                            pendingDeletePeer = item
                        }
                        .disabled(isUpdating)
                        Button(isMuted ? "取消免打扰" : "免打扰") {
                            Task { await model.toggleDoNotDisturb(peerID: item.id) }
                        }
                        .tint(.orange)
                        .disabled(isUpdating)
                        Button(isPinned ? "取消置顶" : "置顶") {
                            Task { await model.togglePinned(peerID: item.id) }
                        }
                        .tint(.blue)
                        .disabled(isUpdating)
                    }
                    .contextMenu {
                        Button(isPinned ? "取消置顶" : "置顶", systemImage: isPinned ? "pin.slash" : "pin") {
                            Task { await model.togglePinned(peerID: item.id) }
                        }
                        .disabled(isUpdating)
                        Button(isMuted ? "取消免打扰" : "免打扰", systemImage: isMuted ? "bell" : "bell.slash") {
                            Task { await model.toggleDoNotDisturb(peerID: item.id) }
                        }
                        .disabled(isUpdating)
                        Button("删除会话", systemImage: "trash", role: .destructive) {
                            pendingDeletePeer = item
                        }
                        .disabled(isUpdating)
                    }
                }
                if let error = model.error {
                    Text(error).foregroundStyle(.red)
                    Button("重试") { Task { await model.refreshLatest() } }
                }
                if model.isLoading { ProgressView() }
                else if model.hasMore { Button("加载更多会话") { Task { await model.load(reset: false) } } }
                else if model.items.isEmpty && model.error == nil { Text("暂无私信，可以通过 UID 开始聊天").foregroundStyle(.secondary) }
            }
        }
        .listStyle(.plain)
        .navigationTitle("私信")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("全部已读", systemImage: "envelope.open") {
                    guard !isClearingUnread else { return }
                    isClearingUnread = true
                    Task {
                        defer { isClearingUnread = false }
                        await model.clearAllUnread()
                    }
                }
                .disabled(!auth.isLoggedIn || isClearingUnread || model.items.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("新会话", systemImage: "square.and.pencil") { showNewChat = true }.disabled(!auth.isLoggedIn)
            }
        }
        .alert("新会话", isPresented: $showNewChat) {
            TextField("对方 UID", text: $peerText).keyboardType(.numberPad)
            Button("取消", role: .cancel) {}
            Button("打开") {
                guard let peerID = Int64(peerText), peerID > 0, peerID != auth.profile?.mid else { return }
                selectedPeer = PrivateChatDestination(peerID: peerID)
                peerText = ""
            }
                .disabled(Int64(peerText).map { $0 > 0 && $0 != auth.profile?.mid } != true)
        } message: { Text("输入对方的 B 站 UID") }
        .confirmationDialog(
            "删除会话",
            isPresented: Binding(
                get: { pendingDeletePeer != nil },
                set: { if !$0 { pendingDeletePeer = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletePeer
        ) { peer in
            Button("删除", role: .destructive) {
                Task { await model.removeSession(peerID: peer.id) }
            }
            Button("取消", role: .cancel) {}
        } message: { peer in
            Text("确定删除与「\(peer.name)」的会话吗？")
        }
        .toast($model.toastMessage)
        .navigationDestination(item: $selectedPeer) { destination in
            PrivateChatView(peerID: destination.peerID, displayName: destination.name, faceURL: destination.faceURL)
        }
        .task(id: "\(auth.sessionID)-\(auth.isLoggedIn)") { await model.load(reset: true) }
        .refreshable { await model.refreshLatest() }
        .task(id: "\(auth.sessionID)-\(auth.isLoggedIn)-\(scenePhase)-\(isVisible)") {
            guard scenePhase == .active, isVisible, auth.isLoggedIn else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 20_000_000_000) } catch { return }
                await model.refreshLatest()
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false; model.cancel() }
    }
}

private struct PrivateConversationRow: View {
    let item: PrivateConversation
    let sessionID: UUID
    var isPinned = false
    var isMuted = false
    let onOpen: (PrivateChatDestination) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var loader = PrivateProfileLoader()

    var body: some View {
        let needsName = item.name == "UID \(item.id)"
        let name = needsName ? (loader.profile?.name ?? item.name) : item.name
        let faceURL = item.faceURL ?? loader.profile?.faceURL
        let header = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))

        Button {
            onOpen(PrivateChatDestination(peerID: item.id, name: name, faceURL: faceURL))
        } label: {
            HStack(spacing: 12) {
                PrivateMessageAvatar(name: name, faceURL: faceURL, size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    header {
                        HStack(spacing: 4) {
                            Text(name)
                                .font(.headline)
                                .lineLimit(1)
                            if isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if isMuted {
                                Image(systemName: "bell.slash.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if let date = item.date {
                            PrivateConversationTime(date: date)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                    }
                    HStack(spacing: 8) {
                        Text(item.preview)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2, reservesSpace: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if item.unread > 0 {
                            Text(item.unread > 99 ? "99+" : item.unread.formatted())
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 19, minHeight: 19)
                                .background(.blue, in: Capsule())
                                .fixedSize()
                                .accessibilityLabel("\(item.unread) 条未读")
                        }
                    }
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: sessionID) {
            await loader.load(peerID: item.id, sessionID: sessionID, needsProfile: needsName || item.faceURL == nil)
        }
    }
}

private struct PrivateConversationTime: View {
    let date: Date
    @Environment(\.calendar) private var calendar

    var body: some View {
        let today = calendar.startOfDay(for: .now)
        if calendar.isDateInToday(date) {
            Text(date, format: .dateTime.hour().minute())
        } else if calendar.isDateInYesterday(date) {
            Text("昨天")
        } else if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day, (2...6).contains(days) {
            Text(date, format: .dateTime.weekday(.wide))
        } else if calendar.isDate(date, equalTo: today, toGranularity: .year) {
            Text(date, format: .dateTime.month(.defaultDigits).day())
        } else {
            Text(date, format: .dateTime.year(.twoDigits).month(.defaultDigits).day())
        }
    }
}

private struct PrivateMessageAvatar: View {
    let name: String
    let faceURL: URL?
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(.gray.gradient)
            if name.isEmpty || name.hasPrefix("UID ") {
                Image(systemName: "person.fill")
            } else {
                Text(verbatim: String(name.prefix(1)))
            }
            if let faceURL {
                RemoteImage(url: faceURL, targetPixelWidth: 160, showsPlaceholderBackground: false)
            }
        }
        .font(.system(size: size * 0.45, weight: .medium))
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct PrivateChatView: View {
    let peerID: Int64
    var displayName: String? = nil
    var faceURL: URL? = nil
    @Environment(AuthStore.self) private var auth
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false
    @State private var model = PrivateChatModel()
    @State private var loader = PrivateProfileLoader()

    var body: some View {
        let fallback = "UID \(peerID)"
        let initialName = displayName ?? fallback
        let name = initialName == fallback ? (loader.profile?.name ?? fallback) : initialName
        Group {
            if !auth.isLoggedIn {
                ContentUnavailableView("请先登录", systemImage: "person.crop.circle")
            } else if model.accountID == auth.sessionID {
                PrivateChatTimeline(model: model, peerID: peerID)
                    .id(auth.sessionID)
            }
        }
        .navigationTitle(name)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 7) {
                    PrivateMessageAvatar(name: name, faceURL: faceURL ?? loader.profile?.faceURL, size: 30)
                    Text(name)
                        .font(.headline)
                        .lineLimit(1)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: auth.sessionID) {
            await loader.load(
                peerID: peerID,
                sessionID: auth.sessionID,
                needsProfile: auth.isLoggedIn && (initialName == fallback || faceURL == nil)
            )
        }
        .task(id: "\(auth.sessionID)-\(auth.isLoggedIn)") { await model.load(peerID: peerID, reset: true) }
        .task(id: "\(auth.sessionID)-\(auth.isLoggedIn)-\(scenePhase)-\(isVisible)") {
            guard scenePhase == .active, isVisible, auth.isLoggedIn else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 10_000_000_000) } catch { return }
                await model.refreshLatest(peerID: peerID)
            }
        }
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false; model.cancel() }
    }
}

private struct PrivateChatTimeline: View {
    let model: PrivateChatModel
    let peerID: Int64
    @State private var position = ScrollPosition(idType: String.self, edge: .bottom)
    @State private var nearBottom = true
    @State private var hasNewMessages = false

    var body: some View {
        let items = model.items
        ScrollView {
            LazyVStack(spacing: 0) {
                if model.isLoading {
                    ProgressView().padding()
                } else if model.hasMore {
                    Button("加载更早消息") {
                        Task { await model.load(peerID: peerID, reset: false) }
                    }
                    .disabled(model.isRefreshing)
                    .padding(.vertical, 12)
                }
                if let error = model.error {
                    Text(error).font(.callout).foregroundStyle(.red)
                    Button("重试") { Task { await model.refreshLatest(peerID: peerID) } }
                        .padding(.vertical, 8)
                } else if model.items.isEmpty && !model.isLoading {
                    Text("暂无聊天记录").foregroundStyle(.secondary).padding()
                }
                ForEach(items.enumerated(), id: \.element.id) { index, message in
                    let previous = index > 0 ? items[index - 1] : nil
                    let next = index + 1 < items.count ? items[index + 1] : nil
                    let canRecall = message.senderID == model.ownID
                        && !message.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && message.text != "消息已撤回"
                    PrivateChatBubble(
                        message: message,
                        outgoing: message.senderID == model.ownID,
                        showTime: message.startsTimeGroup(after: previous),
                        endsRun: next?.senderID != message.senderID || next?.startsTimeGroup(after: message) == true,
                        onRecall: canRecall ? { Task { await model.recall(message: message, peerID: peerID) } } : nil
                    )
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position, anchor: .top)
        .scrollDismissesKeyboard(.interactively)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(nearBottom ? .bottom : nil, for: .sizeChanges)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height - geometry.visibleRect.maxY < 56
        } action: { _, close in
            nearBottom = close
            if close { hasNewMessages = false }
        }
        .onChange(of: model.items.last?.id) { previous, _ in
            guard let last = model.items.last else { return }
            if previous == nil || nearBottom || last.senderID == model.ownID {
                position.scrollTo(edge: .bottom)
            } else {
                hasNewMessages = true
            }
        }
        .refreshable { await model.refreshLatest(peerID: peerID) }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: 6) {
                if hasNewMessages {
                    Button("新消息", systemImage: "arrow.down") {
                        position.scrollTo(edge: .bottom)
                        hasNewMessages = false
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                }
                PrivateChatComposer(model: model, peerID: peerID)
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }
}

extension PrivateMessage {
    func startsTimeGroup(after previous: PrivateMessage?, calendar: Calendar = .current) -> Bool {
        guard timestamp > 0 else { return false }
        guard let previous, previous.timestamp > 0, timestamp >= previous.timestamp,
              timestamp - previous.timestamp < 300 else { return true }
        return !calendar.isDate(
            Date(timeIntervalSince1970: Double(timestamp)),
            inSameDayAs: Date(timeIntervalSince1970: Double(previous.timestamp))
        )
    }
}

private struct PrivateChatBubble: View {
    let message: PrivateMessage
    let outgoing: Bool
    let showTime: Bool
    let endsRun: Bool
    var onRecall: (() -> Void)? = nil

    private var fill: Color {
        outgoing ? .blue : Color(uiColor: .systemGray5)
    }

    var body: some View {
        VStack(spacing: 8) {
            if showTime {
                let date = Date(timeIntervalSince1970: Double(message.timestamp))
                HStack(spacing: 5) {
                    if !Calendar.current.isDateInToday(date) {
                        if Calendar.current.isDate(date, equalTo: .now, toGranularity: .year) {
                            Text(date, format: .dateTime.month().day())
                        } else {
                            Text(date, format: .dateTime.year().month().day())
                        }
                    }
                    Text(date, format: .dateTime.hour().minute())
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.top, 12)
            }
            HStack(spacing: 0) {
                if outgoing { Spacer(minLength: 48) }
                Group {
                    if let url = message.imageURL {
                        RemoteImage(url: url, contentMode: .fit, targetPixelWidth: 720)
                            .frame(maxWidth: 240)
                            .frame(height: 200)
                            .clipShape(.rect(cornerRadius: 18))
                            .accessibilityLabel("图片消息")
                    } else {
                        Text(message.text)
                            .textSelection(.enabled)
                            .foregroundStyle(outgoing ? Color.white : Color.primary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(fill, in: .rect(cornerRadius: 19))
                            .background(alignment: outgoing ? .bottomTrailing : .bottomLeading) {
                                if endsRun {
                                    Path { path in
                                        path.move(to: CGPoint(x: 0, y: 0))
                                        path.addQuadCurve(to: CGPoint(x: -5, y: 16), control: CGPoint(x: 1, y: 13))
                                        path.addQuadCurve(to: CGPoint(x: 12, y: 8), control: CGPoint(x: 5, y: 16))
                                        path.closeSubpath()
                                    }
                                    .fill(fill)
                                    .frame(width: 12, height: 16)
                                    .scaleEffect(x: outgoing ? -1 : 1, y: 1)
                                }
                            }
                    }
                }
                .contextMenu {
                    if let onRecall {
                        Button("撤回", systemImage: "arrow.uturn.backward", role: .destructive) {
                            onRecall()
                        }
                    }
                }
                if !outgoing { Spacer(minLength: 48) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(outgoing ? "我，\(message.text)" : "对方，\(message.text)")
        }
        .padding(.bottom, endsRun ? 8 : 3)
    }
}

private struct PrivateChatComposer: View {
    @Bindable var model: PrivateChatModel
    let peerID: Int64
    @State private var pickedPhoto: PhotosPickerItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = model.sendError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 4) {
                PhotosPicker(selection: $pickedPhoto, matching: .images) {
                    Image(systemName: "photo")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                        .frame(width: 40, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(model.isSending)
                .accessibilityLabel("发送图片")
                TextField("输入消息", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .padding(.vertical, 11)
                if model.isSending {
                    ProgressView().frame(width: 44, height: 44)
                } else if !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        model.send(peerID: peerID)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.white, .blue)
                            .frame(width: 44, height: 44)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("发送")
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 4)
            .glassEffect(.regular, in: .rect(cornerRadius: 23))
            .onChange(of: pickedPhoto) { _, item in
                guard let item else { return }
                pickedPhoto = nil
                Task {
                    do {
                        guard let data = try await item.loadTransferable(type: Data.self) else {
                            model.reportSendError("无法读取所选图片")
                            return
                        }
                        model.sendImage(data: data, fileName: "image.jpg", peerID: peerID)
                    } catch {
                        guard !Task.isCancelled else { return }
                        model.reportSendError(error.localizedDescription)
                    }
                }
            }
        }
    }
}
