import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let message = UILabel()
    private let copyButton = UIButton(type: .system)
    private var incoming: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let title = UILabel()
        title.text = "JM downloader"
        title.font = .preferredFont(forTextStyle: .headline)
        message.numberOfLines = 0
        message.textAlignment = .center
        message.text = "正在读取下载码…"
        copyButton.setTitle("复制下载码", for: .normal)
        copyButton.isHidden = true
        copyButton.addAction(UIAction { [weak self] _ in
            guard let self, let value = self.incoming else { return }
            UIPasteboard.general.string = value
            self.finish()
        }, for: .touchUpInside)
        let done = UIButton(type: .system)
        done.setTitle("完成", for: .normal)
        done.addAction(UIAction { [weak self] _ in self?.finish() }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [title, message, copyButton, done])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let type = UTType.plainText.identifier
        guard let source = items.flatMap({ $0.attachments ?? [] }).first(where: { $0.hasItemConformingToTypeIdentifier(type) }) else {
            message.text = "请选择包含下载码的文本。"
            return
        }
        source.loadItem(forTypeIdentifier: type) { [weak self] value, _ in
            let text = (value as? String) ?? (value as? Data).flatMap { String(data: $0, encoding: .utf8) }
            Task { @MainActor in self?.receive(text) }
        }
    }

    private func receive(_ text: String?) {
        guard let text, text.utf8.count <= 2_000_000 else { message.text = "下载码无效"; return }
        let value = text.filter { !$0.isWhitespace }
        guard value.hasPrefix("JM2.") || value.hasPrefix("JMDL1.") else { message.text = "下载码无效"; return }
        incoming = value
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.app.jmdownloader.jmdownloader"),
           (try? Data(value.utf8).write(to: group.appendingPathComponent("incoming-code.txt"), options: [.atomic, .completeFileProtection])) != nil {
            message.text = "已接收。打开 JM downloader 预览并确认下载。"
        } else {
            message.text = "当前签名不支持共享容器，请复制后在应用中粘贴。"
            copyButton.isHidden = false
        }
    }
    private func finish() { extensionContext?.completeRequest(returningItems: nil) }
}
