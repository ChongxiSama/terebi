import UniformTypeIdentifiers
#if os(macOS)
import AppKit
typealias SharePlatformController = NSViewController
#else
import UIKit
typealias SharePlatformController = UIViewController
#endif

final class ShareViewController: SharePlatformController {
    #if os(macOS)
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let finishButton = NSButton(title: "关闭", target: nil, action: nil)

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 260))
    }
    #else
    private let messageLabel = UILabel()
    private let finishButton = UIButton(type: .system)
    #endif
    private var work: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        #if os(macOS)
        messageLabel.alignment = .center
        finishButton.target = self
        finishButton.action = #selector(finish)
        let stack = NSStackView(views: [messageLabel, finishButton])
        stack.orientation = .vertical
        #else
        view.backgroundColor = .systemBackground
        messageLabel.numberOfLines = 0
        messageLabel.textAlignment = .center
        finishButton.setTitle("关闭", for: .normal)
        finishButton.addTarget(self, action: #selector(finish), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [messageLabel, finishButton])
        stack.axis = .vertical
        #endif
        setMessage("正在接收分享链接…")
        stack.spacing = 24
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        work = Task { await receive() }
    }

    @objc private func finish() {
        work?.cancel()
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func receive() async {
        let inputs = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        var values: [String] = []
        do {
            for item in inputs {
                for provider in item.attachments ?? [] {
                    try Task.checkCancellation()
                    let value: String?
                    if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                        let object = try await load(provider, identifier: UTType.url.identifier)
                        value = (object as? URL)?.absoluteString ?? (object as? String)
                    } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                        value = try await load(provider, identifier: UTType.plainText.identifier) as? String
                    } else { value = nil }
                    if let value, let link = Self.bilibiliLink(in: value), !values.contains(link) { values.append(link) }
                }
                if let text = item.attributedContentText?.string, let link = Self.bilibiliLink(in: text), !values.contains(link) {
                    values.append(link)
                }
            }
            try Task.checkCancellation()
            guard !values.isEmpty else {
                setMessage("没有找到 B 站链接。请分享 bilibili.com 或 b23.tv 的视频链接。")
                return
            }
            var saved = 0
            for value in values {
                do { try SharedLinkInbox.save(rawValue: value); saved += 1 }
                catch {
                    setMessage("已保存 \(saved) 条链接，其余保存失败：\(error.localizedDescription)")
                    return
                }
            }
            setMessage("已保存 \(saved) 条链接。关闭分享窗口并打开 Terebi，即可继续观看。")
            #if os(macOS)
            finishButton.title = "完成"
            #else
            finishButton.setTitle("完成", for: .normal)
            #endif
        } catch {
            guard !Task.isCancelled else { return }
            setMessage("接收失败：\(error.localizedDescription)")
        }
    }

    private func setMessage(_ text: String) {
        #if os(macOS)
        messageLabel.stringValue = text
        #else
        messageLabel.text = text
        #endif
    }

    private func load(_ provider: NSItemProvider, identifier: String) async throws -> NSSecureCoding? {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: item) }
            }
        }
    }

    private static func bilibiliLink(in text: String) -> String? {
        guard text.utf8.count <= 16 * 1024, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host?.lowercased(),
                  host == "b23.tv" || host == "bilibili.com" || host.hasSuffix(".bilibili.com") else { continue }
            return url.absoluteString
        }
        return nil
    }
}
