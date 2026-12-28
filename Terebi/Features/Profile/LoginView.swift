import Photos
import SwiftUI
import UIKit
import WebKit

private enum LoginMethod: Hashable {
    case web
    case qr
}

struct LoginView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var method: LoginMethod = .web
    @State private var qrViewModel = LoginViewModel()
    @State private var webController = WebLoginController()

    var body: some View {
        NavigationStack {
            Group {
                switch method {
                case .web:
                    WebLoginPane(controller: webController)
                case .qr:
                    QRLoginPane(viewModel: qrViewModel)
                }
            }
            .navigationTitle("登录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }

                ToolbarItem(placement: .principal) {
                    Picker("登录方式", selection: $method) {
                        Text("账号 / 手机").tag(LoginMethod.web)
                        Text("扫码登录").tag(LoginMethod.qr)
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 210)
                }

                if method == .web {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            webController.reload()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(webController.isCompleting)
                        .accessibilityLabel("刷新登录页")
                    }
                }
            }
        }
        .task(id: method) {
            switch method {
            case .web:
                qrViewModel.cancel()
                webController.startIfNeeded()
            case .qr:
                await qrViewModel.start()
            }
        }
        .onDisappear {
            qrViewModel.cancel()
            webController.stop()
        }
        .onChange(of: qrViewModel.phase) { _, phase in
            if phase == .success {
                dismiss()
            }
        }
        .onChange(of: webController.isLoggedIn) { _, isLoggedIn in
            if isLoggedIn {
                dismiss()
            }
        }
        .sensoryFeedback(.selection, trigger: method)
        .sensoryFeedback(.success, trigger: webController.isLoggedIn || qrViewModel.phase == .success)
    }
}

private struct WebLoginPane: View {
    let controller: WebLoginController

    var body: some View {
        ZStack(alignment: .top) {
            WebView(controller.page)
                .ignoresSafeArea(.container, edges: .bottom)

            if controller.page.isLoading {
                ProgressView(value: max(0.08, controller.page.estimatedProgress))
                    .progressViewStyle(.linear)
                    .tint(Color.biliPink)
            }

            if let errorMessage = controller.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("重试") {
                        controller.reload()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color.biliPink)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.ultraThinMaterial)
            }

            if controller.isCompleting {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在完成登录…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct QRLoginPane: View {
    let viewModel: LoginViewModel
    @State private var savedTip = false
    @State private var saveErrorMessage: String?
    @State private var needsPhotoPermission = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Spacer(minLength: 0)

                qrSection

                Text(statusText)
                    .font(.callout)
                    .foregroundStyle(statusColor)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 40)

                #if !targetEnvironment(macCatalyst)
                Button {
                    saveQRToPhotos()
                } label: {
                    Label("保存二维码到相册", systemImage: "square.and.arrow.down")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .disabled(viewModel.qrImage == nil)
                #endif

                VStack(spacing: 4) {
                    Label("扫码后请在手机上的哔哩哔哩 App 中确认", systemImage: "qrcode.viewfinder")
                    #if targetEnvironment(macCatalyst)
                    Text("使用手机上的哔哩哔哩 App 扫描此二维码，确认后即可在 Mac 登录。")
                    #else
                    Text(savedTip ? "已保存到相册：打开哔哩哔哩 App 右上角扫一扫 → 相册，选择这张二维码即可在同一台手机上登录。" : "同一台手机登录：先保存二维码到相册，再打开哔哩哔哩 App 的扫一扫，从相册中选择。")
                    #endif
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center)
        }
        .alert("保存失败", isPresented: Binding(
            get: { saveErrorMessage != nil },
            set: { if !$0 { saveErrorMessage = nil } }
        )) {
            if needsPhotoPermission, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("打开设置") {
                    UIApplication.shared.open(url)
                }
            }
            Button("好", role: .cancel) { saveErrorMessage = nil }
        } message: {
            Text(saveErrorMessage ?? "")
        }
    }

    private func saveQRToPhotos() {
        guard let image = viewModel.qrImage else { return }
        Task {
            var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if status == .notDetermined {
                status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            }
            guard status == .authorized || status == .limited else {
                needsPhotoPermission = true
                saveErrorMessage = "没有相册写入权限，请在系统设置中允许本应用添加照片。"
                return
            }

            needsPhotoPermission = false
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.creationRequestForAsset(from: image)
                    } completionHandler: { success, error in
                        if success {
                            continuation.resume()
                        } else {
                            continuation.resume(throwing: error ?? NSError(domain: "PhotoSave", code: -1))
                        }
                    }
                }
                savedTip = true
            } catch {
                saveErrorMessage = "保存二维码失败：\(error.localizedDescription)"
            }
        }
    }

    private var qrSection: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.white)

            if let image = viewModel.qrImage {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(14)
                    .accessibilityLabel("哔哩哔哩登录二维码")
            } else {
                ProgressView()
            }

            if showsRetry {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.clockwise")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Button("刷新二维码") {
                        Task { await viewModel.start() }
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.biliPinkText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
            }
        }
        .frame(width: 240, height: 240)
    }

    private var showsRetry: Bool {
        switch viewModel.phase {
        case .expired, .failed:
            return true
        default:
            return false
        }
    }

    private var statusText: String {
        switch viewModel.phase {
        case .loading:
            return "正在生成二维码…"
        case .waiting:
            return "请使用哔哩哔哩 App 扫码"
        case .scanned:
            return "已扫码，请在手机上确认登录"
        case .expired:
            return "二维码已失效"
        case .failed(let message):
            return message
        case .success:
            return "登录成功"
        }
    }

    private var statusColor: Color {
        switch viewModel.phase {
        case .scanned, .success:
            return .biliPinkText
        case .failed:
            return .red
        default:
            return .secondary
        }
    }
}
