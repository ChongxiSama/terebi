import Observation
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
    private var cursor: Int64?
    private var generation = UUID()

    func load(reset: Bool) async {
        guard reset || (!isRefreshing && !isLoading && hasMore) else { return }
        if reset {
            generation = UUID()
            isRefreshing = false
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

    var body: some View {
        List {
            if !auth.isLoggedIn {
                ContentUnavailableView("请先登录", systemImage: "person.crop.circle")
            } else if model.accountID == auth.sessionID {
                ForEach(model.items) { item in
                    PrivateConversationRow(item: item, sessionID: auth.sessionID) { destination in
                        selectedPeer = destination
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
                        Text(name)
                            .font(.headline)
                            .lineLimit(1)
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
                    PrivateChatBubble(
                        message: message,
                        outgoing: message.senderID == model.ownID,
                        showTime: message.startsTimeGroup(after: previous),
                        endsRun: next?.senderID != message.senderID || next?.startsTimeGroup(after: message) == true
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let error = model.sendError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 4) {
                TextField("输入消息", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .padding(.leading, 16)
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
            .padding(.trailing, 4)
            .glassEffect(.regular, in: .rect(cornerRadius: 23))
        }
    }
}
