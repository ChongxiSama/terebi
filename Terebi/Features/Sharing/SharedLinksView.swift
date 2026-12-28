import SwiftUI

struct SharedLinksView: View {
    @State private var links: [SharedLink] = []
    @State private var errorMessage: String?
    @State private var openingID: UUID?
    @State private var openingRequestID = UUID()
    @State private var openTask: Task<Void, Never>?
    @State private var destination: BiliLinkTarget?

    var body: some View {
        List {
            if links.isEmpty {
                ContentUnavailableView(
                    "没有待打开的分享",
                    systemImage: "square.and.arrow.down",
                    description: Text("在浏览器或其他 App 的分享菜单中选择 Terebi，链接会保存到这里。")
                )
            }
            ForEach(links) { link in
                Button {
                    open(link)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "link")
                        Text(link.rawValue)
                            .lineLimit(3)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        if openingID == link.id { ProgressView() }
                    }
                }
                .disabled(openingID != nil)
                .swipeActions {
                    Button("移除", role: .destructive) {
                        do {
                            try SharedLinkInbox.remove(id: link.id)
                            load()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
            }
        }
        .navigationTitle("收到的分享")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $destination) { BiliLinkDestination(target: $0) }
        .errorAlert($errorMessage, title: "分享链接处理失败")
        .task { load() }
        .refreshable { load() }
        .onDisappear {
            openingRequestID = UUID()
            openTask?.cancel()
            openTask = nil
            openingID = nil
        }
    }

    private func load() {
        do { links = try SharedLinkInbox.pending() }
        catch { errorMessage = error.localizedDescription }
    }

    private func open(_ link: SharedLink) {
        guard openingID == nil else { return }
        openingID = link.id
        let requestID = UUID()
        openingRequestID = requestID
        openTask = Task {
            defer { if openingRequestID == requestID { openingID = nil } }
            do {
                guard let target = try await BiliLinkResolver.resolve(link.rawValue) else {
                    throw APIError.server(code: -1, message: "暂不支持这个分享链接")
                }
                try Task.checkCancellation()
                guard openingRequestID == requestID else { return }
                try SharedLinkInbox.remove(id: link.id)
                links.removeAll { $0.id == link.id }
                destination = target
            } catch {
                guard !Task.isCancelled, openingRequestID == requestID else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct OpenBiliLinkView: View {
    var initialValue: String = ""
    @State private var draft = ""
    @State private var destination: BiliLinkTarget?
    @State private var errorMessage: String?
    @State private var isOpening = false
    @State private var request: Task<Void, Never>?
    @State private var didLoadInitial = false
    @State private var requestID = UUID()
    @State private var requestedValue: String?

    var body: some View {
        Form {
            Section("链接或编号") {
                TextField("BV、av、ep 或 B 站链接", text: $draft, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(open)
                Button(action: open) {
                    HStack {
                        Text("打开")
                        if isOpening { ProgressView() }
                    }
                }
                .disabled(isOpening || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationTitle("打开链接")
        .navigationDestination(item: $destination) { BiliLinkDestination(target: $0) }
        .errorAlert($errorMessage, title: "链接打开失败")
        .task {
            guard !didLoadInitial else { return }
            didLoadInitial = true
            draft = initialValue
            if !initialValue.isEmpty { open() }
        }
        .onChange(of: draft) { _, value in
            guard value != requestedValue else { return }
            requestID = UUID()
            request?.cancel()
            isOpening = false
        }
        .onDisappear {
            requestID = UUID()
            request?.cancel()
            isOpening = false
        }
    }

    private func open() {
        guard !isOpening else { return }
        request?.cancel()
        let value = draft
        let id = UUID()
        requestID = id
        requestedValue = value
        isOpening = true
        request = Task {
            defer { if requestID == id { isOpening = false } }
            do {
                guard let target = try await BiliLinkResolver.resolve(value) else {
                    throw APIError.server(code: -1, message: "请输入支持的 B 站链接或编号")
                }
                try Task.checkCancellation()
                guard draft == value, requestID == id else { return }
                destination = target
            } catch {
                guard !Task.isCancelled, draft == value, requestID == id else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
}
