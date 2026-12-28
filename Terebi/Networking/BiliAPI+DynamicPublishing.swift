import Foundation

struct DynamicUpload: Equatable, Sendable {
    let url: String
    let width: Int
    let height: Int
}

extension BiliAPI {
    static func dynamicPublishPayload(text: String, pictures: [DynamicUpload]) throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2000, !trimmed.isEmpty || !pictures.isEmpty, pictures.count <= 9 else {
            throw APIError.server(code: -400, message: "动态最多 2000 字、9 张图片，内容不能为空")
        }
        guard pictures.allSatisfy({ $0.width > 0 && $0.height > 0 && URL(string: $0.url)?.host != nil }) else {
            throw APIError.server(code: -400, message: "图片信息无效，请重新选择图片")
        }
        let request: [String: Any] = [
            "content": ["contents": [["raw_text": trimmed, "type": 1, "biz_id": ""]]],
            "scene": pictures.isEmpty ? 1 : 2,
            "pics": pictures.map { ["img_src": $0.url, "img_width": $0.width, "img_height": $0.height] as [String: Any] },
            "meta": ["app_meta": ["from": "create.dynamic.web", "mobi_app": "web"]]
        ]
        return try JSONSerialization.data(withJSONObject: ["dyn_req": request])
    }

    static func uploadDynamicImage(_ data: Data, account: SocialAccountContext) async throws -> DynamicUpload {
        guard !data.isEmpty, data.count <= 10 * 1024 * 1024 else {
            throw APIError.server(code: -400, message: "图片文件为空或超过 10 MB")
        }
        let boundary = "Boundary-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in [("biz", "new_dyn"), ("category", "daily"), ("csrf", account.csrf)] {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file_up\"; filename=\"dynamic.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let result = try await SocialRequest.send(URL(string: "https://api.bilibili.com/x/dynamic/feed/draw/upload_bfs")!, account: account, body: body, contentType: "multipart/form-data; boundary=\(boundary)")
        guard let url = result?["image_url"]?.stringValue,
              let width = result?["image_width"]?.intValue, width > 0,
              let height = result?["image_height"]?.intValue, height > 0 else { throw APIError.emptyData }
        return DynamicUpload(url: url, width: width, height: height)
    }

    static func publishDynamic(text: String, pictures: [DynamicUpload], account: SocialAccountContext) async throws {
        let body = try dynamicPublishPayload(text: text, pictures: pictures)
        let url = URL(string: "https://api.bilibili.com/x/dynamic/feed/create/dyn?" + QueryEncoder.encode(["csrf": account.csrf]))!
        _ = try await SocialRequest.send(url, account: account, body: body, contentType: "application/json")
    }
}
