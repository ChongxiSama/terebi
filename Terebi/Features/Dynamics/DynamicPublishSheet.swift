import ImageIO
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct DynamicDraftPhoto: Identifiable, Equatable, Sendable {
    let id = UUID()
    let data: Data
}

enum DynamicPhotoProcessor {
    static func prepare(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= 40 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2560,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else {
            throw APIError.server(code: -400, message: "无法读取图片，或原图超过 40 MB")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { throw APIError.emptyData }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length <= 10 * 1024 * 1024 else {
            throw APIError.server(code: -400, message: "处理后的图片超过 10 MB，请选择较小的图片")
        }
        return output as Data
    }
}

@MainActor
@Observable
final class DynamicPublishModel {
    let ownerSessionID = AuthStore.shared.sessionID
    var text = ""
    private(set) var photos: [DynamicDraftPhoto] = []
    private(set) var isImporting = false
    private(set) var isPublishing = false
    private(set) var status = ""
    private(set) var error: String?
    private(set) var published = false
    private var generation = UUID()
    @ObservationIgnored private var publishTask: Task<Void, Never>?

    var canPublish: Bool {
        !isPublishing && !isImporting && !published && text.trimmingCharacters(in: .whitespacesAndNewlines).count <= 2000 && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty)
    }

    func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !isPublishing, ownerSessionID == AuthStore.shared.sessionID else { return }
        let id = generation
        isImporting = true
        error = nil
        defer { if generation == id { isImporting = false } }
        do {
            for item in items.prefix(max(0, 9 - photos.count)) {
                try Task.checkCancellation()
                guard let data = try await item.loadTransferable(type: Data.self) else { throw APIError.emptyData }
                let prepared = try await Task.detached(priority: .userInitiated) { try DynamicPhotoProcessor.prepare(data) }.value
                try Task.checkCancellation()
                guard generation == id, ownerSessionID == AuthStore.shared.sessionID else { return }
                photos.append(DynamicDraftPhoto(data: prepared))
            }
        } catch {
            guard generation == id, ownerSessionID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
    }

    func removePhoto(_ id: UUID) {
        guard !isPublishing else { return }
        photos.removeAll { $0.id == id }
    }

    func publish() {
        guard canPublish, ownerSessionID == AuthStore.shared.sessionID else { return }
        let account: SocialAccountContext
        do { account = try SocialAccountContext.capture() }
        catch { self.error = error.localizedDescription; return }
        let id = generation
        let draft = text
        let selected = photos
        isPublishing = true
        error = nil
        publishTask = Task {
            defer { if generation == id { isPublishing = false } }
            do {
                var uploaded: [DynamicUpload] = []
                for (index, photo) in selected.enumerated() {
                    try account.validate()
                    status = "上传图片 \(index + 1)/\(selected.count)"
                    uploaded.append(try await BiliAPI.uploadDynamicImage(photo.data, account: account))
                }
                try account.validate()
                status = "正在发布"
                try await BiliAPI.publishDynamic(text: draft, pictures: uploaded, account: account)
                try account.validate()
                guard generation == id else { return }
                published = true
            } catch {
                guard generation == id, ownerSessionID == AuthStore.shared.sessionID, !Task.isCancelled else { return }
                self.error = "\(error.localizedDescription)\n若发布时网络中断，请先查看动态是否已发布，再决定是否重试。"
            }
        }
    }

    func cancel() {
        generation = UUID()
        publishTask?.cancel()
        publishTask = nil
        isPublishing = false
        isImporting = false
    }
}

struct DynamicPublishSheet: View {
    var onPublished: (() -> Void)? = nil
    @Environment(AuthStore.self) private var auth
    @Environment(\.dismiss) private var dismiss
    @State private var model = DynamicPublishModel()
    @State private var selection: [PhotosPickerItem] = []

    var body: some View {
        NavigationStack {
            Form {
                Section("动态内容") {
                    TextEditor(text: $model.text).frame(minHeight: 150).disabled(model.isPublishing)
                    Text("\(model.text.trimmingCharacters(in: .whitespacesAndNewlines).count) / 2000 字")
                        .font(.caption).foregroundStyle(model.text.count > 2000 ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                }
                Section("图片（\(model.photos.count)/9）") {
                    if !model.photos.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(model.photos) { photo in
                                    VStack {
                                        if let image = UIImage(data: photo.data) {
                                            Image(uiImage: image).resizable().scaledToFill().frame(width: 100, height: 100).clipped()
                                        }
                                        Button("移除", role: .destructive) { model.removePhoto(photo.id) }
                                            .buttonStyle(.borderless)
                                            .disabled(model.isPublishing || model.isImporting)
                                    }
                                }
                            }
                        }
                    }
                    PhotosPicker(selection: $selection, maxSelectionCount: max(1, 9 - model.photos.count), matching: .images) {
                        Label("选择照片", systemImage: "photo.on.rectangle.angled")
                    }
                    .disabled(model.photos.count >= 9 || model.isImporting || model.isPublishing)
                    Text("最多 9 张；图片会转为 JPEG，长边不超过 2560 像素。动图仅保留首帧。")
                        .font(.caption).foregroundStyle(.secondary)
                    if model.isImporting { ProgressView("处理图片") }
                }
                if model.isPublishing { Section { ProgressView(model.status) } }
                if let error = model.error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("发布动态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { model.cancel(); dismiss() }.disabled(model.isPublishing)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("发布") { model.publish() }.disabled(!model.canPublish || !auth.isLoggedIn)
                }
            }
            .interactiveDismissDisabled(model.isPublishing)
            .task(id: selection) {
                guard !selection.isEmpty else { return }
                await model.importPhotos(selection)
                if !Task.isCancelled { selection = [] }
            }
            .onChange(of: auth.sessionID) { _, _ in model.cancel(); dismiss() }
            .onChange(of: model.published) { _, published in
                if published { onPublished?(); dismiss() }
            }
            .onDisappear { model.cancel() }
        }
    }
}
