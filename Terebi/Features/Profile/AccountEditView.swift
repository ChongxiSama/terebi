import PhotosUI
import SwiftUI
import UIKit

struct AccountEditView: View {
    @Environment(AuthStore.self) private var auth
    @State private var originalProfile: AccountProfile?
    @State private var uname = ""
    @State private var usersign = ""
    @State private var sex: UserSex = .secret
    @State private var birthday = ""
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var cropTarget: AvatarCropTarget?
    @State private var previewAvatar: UIImage?
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var isUploadingAvatar = false
    @State private var profileRequestID = UUID()
    @State private var loadError: String?
    @State private var toastMessage: String?

    private static let maxSignLength = 70

    private var hasChanges: Bool {
        guard let original = originalProfile else { return false }
        let trimmedName = uname.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSign = usersign.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBirthday = birthday.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedName != original.uname
            || trimmedSign != original.sign
            || sex.rawValue != original.sex
            || trimmedBirthday != original.birthday
    }

    private var canSave: Bool {
        guard let original = originalProfile,
              hasChanges,
              !isSaving else { return false }
        let trimmedName = uname.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSign = usersign.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBirthday = birthday.trimmingCharacters(in: .whitespacesAndNewlines)
        let birthdayValid = trimmedBirthday.isEmpty
            || trimmedBirthday == original.birthday
            || Self.isValidBirthday(trimmedBirthday)
        return !trimmedName.isEmpty
            && trimmedSign.count <= Self.maxSignLength
            && birthdayValid
    }

    private static func isValidBirthday(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1900...2100).contains(year), (1...12).contains(month), (1...31).contains(day)
        else {
            return false
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        guard let date = calendar.date(from: components) else { return false }
        let resolved = calendar.dateComponents([.year, .month, .day], from: date)
        return resolved.year == year && resolved.month == month && resolved.day == day
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError, originalProfile == nil {
                ErrorStateView(message: loadError) {
                    await loadProfile()
                }
            } else if let profile = originalProfile {
                Form {
                    AccountAvatarSection(
                        faceURL: auth.profile?.faceURL,
                        previewImage: previewAvatar,
                        isUploading: isUploadingAvatar,
                        selectedPhoto: $selectedPhoto
                    )

                    AccountBasicInfoSection(
                        uname: $uname,
                        usersign: $usersign,
                        sex: $sex,
                        birthday: $birthday,
                        userid: profile.userid,
                        rank: profile.rank,
                        nickFree: profile.nickFree,
                        maxSignLength: Self.maxSignLength
                    )

                    Section("经验与硬币") {
                        NavigationLink {
                            CoinExpView()
                        } label: {
                            Label {
                                Text("每日经验与硬币明细")
                            } icon: {
                                Image(systemName: "bitcoinsign.circle")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }

                    Section {
                        Button {
                            Task { await saveProfile() }
                        } label: {
                            HStack {
                                Spacer()
                                if isSaving {
                                    ProgressView()
                                } else {
                                    Text("保存修改")
                                        .fontWeight(.semibold)
                                }
                                Spacer()
                            }
                        }
                        .disabled(!canSave)
                        .tint(Color.biliPink)
                    }
                }
                .refreshable {
                    await loadProfile()
                }
            } else {
                ContentUnavailableView(
                    "暂无资料",
                    systemImage: "person.crop.circle",
                    description: Text("请登录后编辑个人资料")
                )
            }
        }
        .navigationTitle("编辑资料")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("保存") {
                    Task { await saveProfile() }
                }
                .fontWeight(.semibold)
                .tint(Color.biliPink)
                .disabled(!canSave)
            }
        }
        .toast($toastMessage)
        .fullScreenCover(item: $cropTarget) { target in
            AvatarCropSheet(image: target.image) { croppedImage, jpegData in
                cropTarget = nil
                Task { await uploadAvatar(image: croppedImage, data: jpegData) }
            } onCancel: {
                cropTarget = nil
            }
        }
        .task {
            await loadProfile()
        }
        .onChange(of: selectedPhoto) { _, newItem in
            guard let newItem else { return }
            Task { await prepareAvatarForCrop(from: newItem) }
        }
    }

    private func loadProfile() async {
        let id = UUID()
        let session = auth.sessionID
        profileRequestID = id
        if originalProfile == nil {
            isLoading = true
        }
        loadError = nil
        defer {
            if profileRequestID == id { isLoading = false }
        }
        do {
            let profile = try await BiliAPI.accountProfile()
            guard profileRequestID == id, auth.sessionID == session, !Task.isCancelled else { return }
            if originalProfile != nil && hasChanges {
                toastMessage = "当前有未保存修改，已保留本地输入"
                return
            }
            originalProfile = profile
            uname = profile.uname
            usersign = profile.sign
            sex = UserSex(rawValue: profile.sex) ?? .secret
            birthday = profile.birthday
        } catch {
            guard profileRequestID == id, auth.sessionID == session, !Task.isCancelled else { return }
            loadError = error.localizedDescription
            if originalProfile != nil {
                toastMessage = error.localizedDescription
            }
        }
    }

    private func saveProfile() async {
        guard let original = originalProfile, canSave else { return }
        let trimmedName = uname.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSign = usersign.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBirthday = birthday.trimmingCharacters(in: .whitespacesAndNewlines)

        let nextName = trimmedName != original.uname ? trimmedName : nil
        let nextSign = trimmedSign != original.sign ? trimmedSign : nil
        let nextSex = sex.rawValue != original.sex ? sex : nil
        let nextBirthday = trimmedBirthday != original.birthday ? trimmedBirthday : nil

        isSaving = true
        defer { isSaving = false }

        do {
            try await BiliAPI.updateAccountProfile(
                uname: nextName,
                usersign: nextSign,
                sex: nextSex,
                birthday: nextBirthday
            )
            originalProfile = AccountProfile(
                mid: original.mid,
                uname: trimmedName,
                userid: original.userid,
                sign: trimmedSign,
                birthday: trimmedBirthday,
                sex: sex.rawValue,
                nickFree: original.nickFree,
                rank: original.rank
            )
            uname = trimmedName
            usersign = trimmedSign
            birthday = trimmedBirthday
            toastMessage = "资料已更新"
            await auth.refreshProfile()
        } catch {
            toastMessage = error.localizedDescription
        }
    }

    private func prepareAvatarForCrop(from item: PhotosPickerItem) async {
        defer { selectedPhoto = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  !data.isEmpty,
                  let image = UIImage(data: data)?.normalizedAvatarOrientation() else {
                toastMessage = "无法读取所选图片"
                return
            }
            cropTarget = AvatarCropTarget(image: image)
        } catch {
            toastMessage = error.localizedDescription
        }
    }

    private func uploadAvatar(image: UIImage, data: Data) async {
        guard !isUploadingAvatar else { return }
        let session = auth.sessionID
        isUploadingAvatar = true
        previewAvatar = image
        defer { isUploadingAvatar = false }

        do {
            try await BiliAPI.updateAvatar(imageData: data, fileName: "avatar.jpg")
            guard auth.sessionID == session else {
                previewAvatar = nil
                return
            }
            toastMessage = "头像已更新"
            await auth.refreshProfile()
        } catch {
            guard auth.sessionID == session else { return }
            previewAvatar = nil
            toastMessage = error.localizedDescription
        }
    }
}

private struct AvatarCropTarget: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct AvatarCropSheet: View {
    let image: UIImage
    let onConfirm: (UIImage, Data) -> Void
    let onCancel: () -> Void

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var errorMessage: String?

    private static let minScale: CGFloat = 1
    private static let maxScale: CGFloat = 5
    private static let outputSize: CGFloat = 512

    var body: some View {
        GeometryReader { proxy in
            let cropSize = min(proxy.size.width, proxy.size.height) * 0.82
            let fitted = baseFittedSize(for: cropSize)

            ZStack {
                Color.black.ignoresSafeArea()

                Image(uiImage: image)
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(dragGesture(fitted: fitted, cropSize: cropSize))
                    .simultaneousGesture(zoomGesture(fitted: fitted, cropSize: cropSize))
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy(duration: 0.25)) {
                            resetTransform()
                        }
                    }

                AvatarCropOverlay(cropSize: cropSize)
                    .allowsHitTesting(false)

                VStack {
                    HStack {
                        Text("移动和缩放以裁切头像")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(.top, max(proxy.safeAreaInsets.top, 20))

                    Spacer()

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.bottom, 8)
                    }

                    HStack {
                        Button("取消", action: onCancel)
                            .foregroundStyle(.white)

                        Spacer()

                        Button("重置") {
                            withAnimation(.snappy(duration: 0.25)) {
                                resetTransform()
                            }
                        }
                        .foregroundStyle(.white.opacity(0.8))

                        Spacer()

                        Button("使用照片") {
                            confirmCrop(fitted: fitted, cropSize: cropSize)
                        }
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.biliPink)
                    }
                    .font(.body)
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                    .padding(.bottom, max(proxy.safeAreaInsets.bottom, 20))
                    .background(Color.black.opacity(0.65))
                }
            }
        }
        .ignoresSafeArea()
        .statusBarHidden(true)
    }

    private func baseFittedSize(for cropSize: CGFloat) -> CGSize {
        let size = image.size
        guard size.width > 0, size.height > 0 else {
            return CGSize(width: cropSize, height: cropSize)
        }
        let ratio = max(cropSize / size.width, cropSize / size.height)
        return CGSize(width: size.width * ratio, height: size.height * ratio)
    }

    private func clampedOffset(_ proposed: CGSize, scale: CGFloat, fitted: CGSize, cropSize: CGFloat) -> CGSize {
        let maxX = max(0, (fitted.width * scale - cropSize) / 2)
        let maxY = max(0, (fitted.height * scale - cropSize) / 2)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    private func dragGesture(fitted: CGSize, cropSize: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let proposed = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
                offset = clampedOffset(proposed, scale: scale, fitted: fitted, cropSize: cropSize)
            }
            .onEnded { _ in
                lastOffset = offset
            }
    }

    private func zoomGesture(fitted: CGSize, cropSize: CGFloat) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let nextScale = min(max(lastScale * value.magnification, Self.minScale), Self.maxScale)
                scale = nextScale
                offset = clampedOffset(offset, scale: nextScale, fitted: fitted, cropSize: cropSize)
            }
            .onEnded { _ in
                lastScale = scale
                lastOffset = offset
            }
    }

    private func resetTransform() {
        scale = 1
        lastScale = 1
        offset = .zero
        lastOffset = .zero
        errorMessage = nil
    }

    private func confirmCrop(fitted: CGSize, cropSize: CGFloat) {
        let renderedWidth = fitted.width * scale
        let renderedHeight = fitted.height * scale
        let imageOriginX = (cropSize - renderedWidth) / 2 + offset.width
        let imageOriginY = (cropSize - renderedHeight) / 2 + offset.height
        let ratio = Self.outputSize / cropSize
        let drawRect = CGRect(
            x: imageOriginX * ratio,
            y: imageOriginY * ratio,
            width: renderedWidth * ratio,
            height: renderedHeight * ratio
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: Self.outputSize, height: Self.outputSize),
            format: format
        )
        let cropped = renderer.image { _ in
            image.draw(in: drawRect)
        }
        guard let jpegData = cropped.jpegData(compressionQuality: 0.9), !jpegData.isEmpty else {
            errorMessage = "裁切失败，请重试"
            return
        }
        onConfirm(cropped, jpegData)
    }
}

private struct AvatarCropOverlay: View {
    let cropSize: CGFloat

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.black.opacity(0.6))
                .mask {
                    ZStack {
                        Rectangle()
                        Circle()
                            .frame(width: cropSize, height: cropSize)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                }

            Circle()
                .strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5)
                .frame(width: cropSize, height: cropSize)
        }
    }
}

private extension UIImage {
    func normalizedAvatarOrientation() -> UIImage {
        guard imageOrientation != .up else { return self }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

private struct AccountAvatarSection: View {
    let faceURL: URL?
    let previewImage: UIImage?
    let isUploading: Bool
    @Binding var selectedPhoto: PhotosPickerItem?

    var body: some View {
        Section {
            HStack {
                Spacer()
                VStack(spacing: 12) {
                    ZStack {
                        Group {
                            if let previewImage {
                                Image(uiImage: previewImage)
                                    .resizable()
                                    .scaledToFill()
                            } else if let faceURL {
                                RemoteImage(url: faceURL, targetPixelWidth: 240)
                            } else {
                                Color(uiColor: .tertiarySystemFill)
                                    .overlay {
                                        Image(systemName: "person.fill")
                                            .font(.largeTitle)
                                            .foregroundStyle(.secondary)
                                    }
                            }
                        }
                        .frame(width: 88, height: 88)
                        .clipShape(Circle())
                        .hairlineCircleBorder(opacity: 0.1)

                        if isUploading {
                            Circle()
                                .fill(.black.opacity(0.45))
                                .frame(width: 88, height: 88)
                                .overlay {
                                    ProgressView()
                                        .tint(.white)
                                }
                        }
                    }

                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label(isUploading ? "上传中..." : "更换头像", systemImage: "photo")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color.biliPink)
                    }
                    .disabled(isUploading)
                }
                .padding(.vertical, 8)
                Spacer()
            }
        }
    }
}

private struct AccountBasicInfoSection: View {
    @Binding var uname: String
    @Binding var usersign: String
    @Binding var sex: UserSex
    @Binding var birthday: String
    let userid: String
    let rank: String
    let nickFree: Bool
    let maxSignLength: Int

    private static let birthdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private var signCount: Int {
        usersign.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    private var birthdayDateBinding: Binding<Date> {
        Binding(
            get: { Self.birthdayFormatter.date(from: birthday) ?? Date(timeIntervalSince1970: 946_684_800) },
            set: { birthday = Self.birthdayFormatter.string(from: $0) }
        )
    }

    var body: some View {
        Section {
            HStack {
                Text("昵称")
                Spacer()
                TextField("请输入昵称", text: $uname)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            if nickFree {
                HStack {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text("当前享有一次免费改名机会")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("个性签名")
                    Spacer()
                    Text("\(signCount)/\(maxSignLength)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(signCount > maxSignLength ? Color.red : Color.secondary)
                }
                TextField("介绍一下自己吧", text: $usersign, axis: .vertical)
                    .lineLimit(2...5)
            }

            Picker("性别", selection: $sex) {
                ForEach(UserSex.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("生日")
                    Spacer()
                    TextField("YYYY-MM-DD", text: $birthday)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .monospacedDigit()
                }
                DatePicker(
                    "选择日期",
                    selection: birthdayDateBinding,
                    in: ...Date(),
                    displayedComponents: .date
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .tint(Color.biliPink)
            }
        } header: {
            Text("基本资料")
        } footer: {
            if !userid.isEmpty || !rank.isEmpty {
                let parts = [
                    userid.isEmpty ? nil : "账号 \(userid)",
                    rank.isEmpty ? nil : "等级代码 \(rank)",
                ].compactMap { $0 }
                Text(parts.joined(separator: " · "))
            }
        }
    }
}

@MainActor
@Observable
private final class SpacePrivacyModel {
    private(set) var settings: SpacePrivacySettings?
    private(set) var isLoading = true
    private(set) var loadError: String?
    private(set) var updatingFields: Set<SpacePrivacyField> = []
    var toastMessage: String?

    func load() async {
        if settings == nil {
            isLoading = true
        }
        loadError = nil
        do {
            settings = try await BiliAPI.spacePrivacy()
        } catch {
            loadError = error.localizedDescription
            if settings != nil {
                toastMessage = error.localizedDescription
            }
        }
        isLoading = false
    }

    subscript(field field: SpacePrivacyField) -> Bool {
        get {
            guard let settings else { return true }
            return value(of: field, in: settings)
        }
        set {
            guard let current = settings else { return }
            let previous = value(of: field, in: current)
            guard previous != newValue, !updatingFields.contains(field) else { return }
            settings = updating(field, to: newValue, in: current)
            updatingFields.insert(field)
            Task {
                await commit(field: field, newValue: newValue, previousValue: previous)
            }
        }
    }

    private func commit(field: SpacePrivacyField, newValue: Bool, previousValue: Bool) async {
        defer { updatingFields.remove(field) }
        do {
            try await BiliAPI.updateSpacePrivacy(field: field, isPublic: newValue)
        } catch {
            if let current = settings {
                settings = updating(field, to: previousValue, in: current)
            }
            toastMessage = error.localizedDescription
        }
    }

    private func value(of field: SpacePrivacyField, in s: SpacePrivacySettings) -> Bool {
        switch field {
        case .favVideo: s.favVideo
        case .bangumi: s.bangumi
        case .groups: s.groups
        case .likesVideo: s.likesVideo
        case .coinsVideo: s.coinsVideo
        case .tags: s.tags
        case .userInfo: s.userInfo
        case .playedGame: s.playedGame
        case .channel: s.channel
        }
    }

    private func updating(_ field: SpacePrivacyField, to newValue: Bool, in s: SpacePrivacySettings) -> SpacePrivacySettings {
        SpacePrivacySettings(
            favVideo: field == .favVideo ? newValue : s.favVideo,
            bangumi: field == .bangumi ? newValue : s.bangumi,
            groups: field == .groups ? newValue : s.groups,
            likesVideo: field == .likesVideo ? newValue : s.likesVideo,
            coinsVideo: field == .coinsVideo ? newValue : s.coinsVideo,
            tags: field == .tags ? newValue : s.tags,
            userInfo: field == .userInfo ? newValue : s.userInfo,
            playedGame: field == .playedGame ? newValue : s.playedGame,
            channel: field == .channel ? newValue : s.channel
        )
    }
}

struct SpacePrivacyView: View {
    @State private var model = SpacePrivacyModel()

    var body: some View {
        @Bindable var model = model

        Group {
            if model.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.loadError, model.settings == nil {
                ErrorStateView(message: error) {
                    await model.load()
                }
            } else if model.settings != nil {
                Form {
                    Section {
                        ForEach(SpacePrivacyField.allCases, id: \.self) { field in
                            HStack {
                                Text(field.displayTitle)
                                Spacer()
                                if model.updatingFields.contains(field) {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Toggle(field.displayTitle, isOn: $model[field: field])
                                    .labelsHidden()
                                    .tint(Color.biliPink)
                                    .disabled(model.updatingFields.contains(field))
                            }
                        }
                    } header: {
                        Text("公开展示")
                    } footer: {
                        Text("开启后，其他用户可在你的个人空间查看对应内容。")
                    }
                }
                .refreshable {
                    await model.load()
                }
            } else {
                ContentUnavailableView(
                    "暂无隐私设置",
                    systemImage: "lock.shield",
                    description: Text("请登录后管理空间隐私")
                )
            }
        }
        .navigationTitle("空间隐私")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
        .toast($model.toastMessage)
        .task {
            await model.load()
        }
    }
}

private extension SpacePrivacyField {
    var displayTitle: LocalizedStringKey {
        switch self {
        case .favVideo: "收藏视频"
        case .bangumi: "追番追剧"
        case .groups: "关注列表"
        case .likesVideo: "最近点赞"
        case .coinsVideo: "最近投币"
        case .tags: "订阅标签"
        case .userInfo: "个人资料"
        case .playedGame: "玩过的游戏"
        case .channel: "频道"
        }
    }
}

struct CoinExpView: View {
    @Environment(AuthStore.self) private var auth
    @State private var reward: DailyExpReward?
    @State private var coinBalance: Double?
    @State private var coinLogs: [CoinLogEntry] = []
    @State private var isLoading = true
    @State private var loadRequestID = UUID()
    @State private var loadError: String?
    @State private var toastMessage: String?

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError, reward == nil, coinBalance == nil, coinLogs.isEmpty {
                ErrorStateView(message: loadError) {
                    await loadData()
                }
            } else {
                List {
                    if let coinBalance {
                        CoinBalanceSection(balance: coinBalance)
                    }

                    if let reward {
                        DailyExpChecklistSection(reward: reward)
                    }

                    CoinLogSection(entries: coinLogs)
                }
                .refreshable {
                    await loadData()
                }
            }
        }
        .navigationTitle("经验与硬币")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
        .toast($toastMessage)
        .task {
            await loadData()
        }
    }

    private func loadData() async {
        let id = UUID()
        let session = auth.sessionID
        loadRequestID = id
        if reward == nil && coinBalance == nil && coinLogs.isEmpty {
            isLoading = true
        }
        loadError = nil
        defer {
            if loadRequestID == id { isLoading = false }
        }

        async let rewardTask = BiliAPI.dailyExpReward()
        async let balanceTask = BiliAPI.coinBalance()
        async let logTask = BiliAPI.coinLog()

        var nextReward: DailyExpReward?
        var nextBalance: Double?
        var nextLogs: [CoinLogEntry]?
        var errors: [String] = []
        do {
            nextReward = try await rewardTask
        } catch {
            errors.append(error.localizedDescription)
        }
        do {
            nextBalance = try await balanceTask
        } catch {
            errors.append(error.localizedDescription)
        }
        do {
            nextLogs = try await logTask
        } catch {
            errors.append(error.localizedDescription)
        }

        guard loadRequestID == id, auth.sessionID == session, !Task.isCancelled else { return }

        if let nextReward { reward = nextReward }
        if let nextBalance { coinBalance = nextBalance }
        if let nextLogs { coinLogs = nextLogs }

        if let firstError = errors.first {
            loadError = firstError
            if reward != nil || coinBalance != nil || !coinLogs.isEmpty {
                toastMessage = firstError
            }
        }
    }
}

private struct CoinBalanceSection: View {
    let balance: Double

    var body: some View {
        Section("硬币余额") {
            HStack {
                Label {
                    Text("当前硬币")
                } icon: {
                    Image(systemName: "bitcoinsign.circle.fill")
                        .foregroundStyle(.orange)
                }
                Spacer()
                Text(balance, format: .number.precision(.fractionLength(0...1)))
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            .padding(.vertical, 4)
        }
    }
}

private struct DailyExpChecklistSection: View {
    let reward: DailyExpReward

    var body: some View {
        Section("每日经验") {
            ExpChecklistRow(title: "每日登录", statusText: reward.login ? "已完成" : "未完成", isDone: reward.login)
            ExpChecklistRow(title: "观看视频", statusText: reward.watch ? "已完成" : "未完成", isDone: reward.watch)
            ExpChecklistRow(
                title: "投币奖励",
                statusText: "\(reward.coins)/50",
                isDone: reward.coins >= 50
            )
            ExpChecklistRow(title: "分享视频", statusText: reward.share ? "已完成" : "未完成", isDone: reward.share)
        }

        Section("账号认证") {
            ExpChecklistRow(title: "绑定邮箱", statusText: reward.email ? "已绑定" : "未绑定", isDone: reward.email)
            ExpChecklistRow(title: "绑定手机", statusText: reward.tel ? "已绑定" : "未绑定", isDone: reward.tel)
            ExpChecklistRow(title: "设置密保", statusText: reward.safeQuestion ? "已设置" : "未设置", isDone: reward.safeQuestion)
            ExpChecklistRow(title: "实名认证", statusText: reward.identifyCard ? "已认证" : "未认证", isDone: reward.identifyCard)
        }
    }
}

private struct ExpChecklistRow: View {
    let title: LocalizedStringKey
    let statusText: String
    let isDone: Bool

    var body: some View {
        HStack {
            Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(isDone ? Color.biliPink : Color.secondary)
            Text(title)
            Spacer()
            Text(statusText)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(isDone ? Color.primary : Color.secondary)
        }
    }
}

private struct CoinLogSection: View {
    let entries: [CoinLogEntry]

    var body: some View {
        Section("近期硬币变动") {
            if entries.isEmpty {
                Text("暂无硬币变动记录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(entries) { entry in
                    CoinLogRow(entry: entry)
                }
            }
        }
    }
}

private struct CoinLogRow: View {
    let entry: CoinLogEntry

    private var formattedDelta: String {
        let prefix = entry.delta > 0 ? "+" : ""
        if abs(entry.delta.rounded() - entry.delta) < 0.01 {
            return "\(prefix)\(Int(entry.delta.rounded()))"
        }
        return "\(prefix)\(String(format: "%.1f", entry.delta))"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.reason)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(entry.time)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(formattedDelta)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(entry.delta > 0 ? Color.green : Color.secondary)
        }
        .padding(.vertical, 2)
    }
}
