import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let groupIdentifier = "group.com.magpie.client"
    private var didFinish = false
    private var receivedCount = 0
    private let statusTitle = UILabel()
    private let statusDetail = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)
    private let doneButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        let effect: UIVisualEffect
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            effect = UIGlassEffect(style: .regular)
        } else {
            effect = UIBlurEffect(style: .systemMaterial)
        }
        #else
        effect = UIBlurEffect(style: .systemMaterial)
        #endif
        let material = UIVisualEffectView(effect: effect)
        material.layer.cornerRadius = 28
        material.clipsToBounds = true
        material.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(material)
        statusTitle.text = "正在接收分享内容"
        statusTitle.font = .preferredFont(forTextStyle: .headline)
        statusTitle.textColor = .label
        statusDetail.text = "保存后打开 Magpie，确认来源可信再导入插件。"
        statusDetail.font = .preferredFont(forTextStyle: .subheadline)
        statusDetail.textColor = .secondaryLabel
        statusDetail.numberOfLines = 0
        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        doneButton.addTarget(self, action: #selector(finish), for: .touchUpInside)
        doneButton.isEnabled = false
        let stack = UIStackView(arrangedSubviews: [activityIndicator, statusTitle, statusDetail, doneButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        material.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            material.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            material.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            material.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            material.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: material.contentView.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: material.contentView.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: material.contentView.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: material.contentView.bottomAnchor, constant: -22)
        ])
        activityIndicator.startAnimating()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didFinish else { return }
        didFinish = true
        Task { await receiveItems() }
    }

    private func receiveItems() async {
        defer {
            activityIndicator.stopAnimating()
            doneButton.isEnabled = true
        }
        let guidance = "请先存到“文件”，再打开 Magpie → 插件 → 本机 → 导入插件。"
        let group = groupIdentifier
        let directory = await Task.detached(priority: .userInitiated) {
            ShareInbox.directory(group: group)
        }.value
        guard let directory else {
            statusTitle.text = "共享收件箱不可用"
            statusDetail.text = "当前安装无法访问共享容器，未保存任何项目。\(guidance)"
            return
        }
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        for provider in providers {
            if await receive(provider, in: directory) { receivedCount += 1 }
        }
        if receivedCount == 0 {
            statusTitle.text = "未保存分享内容"
            statusDetail.text = "请分享有效链接或支持的插件文件。源码最多 1 MiB，插件包最多 20 MiB。\(guidance)"
        } else if receivedCount < providers.count {
            statusTitle.text = "已保存 \(receivedCount) 个，另有 \(providers.count - receivedCount) 个未保存"
            statusDetail.text = "请打开 Magpie 逐项确认导入。其余文件可能不支持或超过限制。\(guidance)"
        } else {
            statusTitle.text = "已保存 \(receivedCount) 个项目"
            statusDetail.text = "请打开 Magpie，逐项确认是否导入。"
        }
    }

    @objc private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    nonisolated private func receive(_ provider: NSItemProvider, in directory: URL) async -> Bool {
        let suggested = provider.suggestedName
        let ids = provider.registeredTypeIdentifiers
        let urlID = UTType.url.identifier
        let fileID = UTType.fileURL.identifier
        let isFile = provider.hasItemConformingToTypeIdentifier(fileID)
        let representations = ids.filter { $0 != urlID && $0 != fileID }
        let pluginTypes = representations.filter { ShareInbox.isPluginType($0) }
        let otherTypes = representations.filter { !pluginTypes.contains($0) }
        var attachment = isFile || ShareInbox.isScriptOrPackage(suggested) || !pluginTypes.isEmpty
        let fileTypes = pluginTypes + otherTypes
        for id in fileTypes {
            let result: ShareInbox.Representation = await withCheckedContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: id) { url, _ in
                    guard let url else {
                        continuation.resume(returning: .unavailable)
                        return
                    }
                    let result = ShareInbox.storeFile(url, suggested: suggested, in: directory)
                    continuation.resume(returning: result)
                }
            }
            switch result {
            case .saved: return true
            case .rejected: attachment = true
            case .unavailable: break
            }
        }
        let identifiers = [fileID, urlID, UTType.text.identifier]
        for id in identifiers where provider.hasItemConformingToTypeIdentifier(id) {
            if id == UTType.text.identifier && attachment { break }
            let allowText = !attachment && id != fileID
            let result: ShareInbox.Representation = await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: id, options: nil) { item, _ in
                    if let file = item as? URL, file.isFileURL {
                        let result = ShareInbox.storeFile(file, suggested: suggested, in: directory)
                        continuation.resume(returning: result == .saved ? .saved : .rejected)
                        return
                    }
                    guard allowText else {
                        continuation.resume(returning: .unavailable)
                        return
                    }
                    let value: String?
                    if let url = item as? URL {
                        value = url.absoluteString
                    } else if let text = item as? String {
                        value = text
                    } else if let data = item as? Data, data.count <= ShareInbox.linkLimit {
                        value = String(data: data, encoding: .utf8)
                    } else {
                        value = nil
                    }
                    let saved = ShareInbox.storeLink(value, in: directory)
                    continuation.resume(returning: saved ? .saved : .unavailable)
                }
            }
            if result == .saved { return true }
            if result == .rejected { attachment = true }
        }
        return false
    }
}

private enum ShareInbox {
    enum Representation: Equatable, Sendable {
        case saved
        case rejected
        case unavailable
    }

    static let linkLimit = 64 * 1024

    static func directory(group: String) -> URL? {
        let manager = FileManager.default
        guard let container = manager.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let inbox = container.appendingPathComponent("inbox", isDirectory: true)
        do {
            try manager.createDirectory(at: inbox, withIntermediateDirectories: true)
            return inbox
        } catch {
            return nil
        }
    }

    static func isPluginType(_ identifier: String) -> Bool {
        guard let type = UTType(identifier) else { return false }
        if type.conforms(to: .sourceCode) || type.conforms(to: .archive) { return true }
        guard let ext = type.preferredFilenameExtension else { return false }
        return isScriptOrPackage("file." + ext)
    }

    static func isScriptOrPackage(_ name: String?) -> Bool {
        guard let name else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return ["js", "mjs", "cjs", "ts", "mts", "bundle", "zip"].contains(ext)
    }

    private static func fileLimit(_ name: String) -> Int? {
        guard !name.isEmpty, name.utf8.count <= 200,
              !name.contains("/"), !name.contains("\\"), !name.contains(":"),
              name.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) else { return nil }
        let lower = name.lowercased()
        if lower.hasSuffix(".zip") || lower.hasSuffix(".bundle") ||
            ["bundle.js", "bundle.mjs", "bundle.cjs"].contains(where: { lower == $0 || lower.hasSuffix("." + $0) }) {
            return 20 * 1_048_576
        }
        let parts = lower.split(separator: ".", omittingEmptySubsequences: false)
        guard name.utf8.count <= 128, parts.count >= 3,
              !parts.dropLast(2).joined(separator: ".").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let kind = String(parts[parts.count - 2])
        let ext = String(parts[parts.count - 1])
        if ["middleware", "gateway"].contains(kind), ["js", "mjs"].contains(ext) { return 1_048_576 }
        if ["plugin", "hooks", "tools"].contains(kind), ["js", "mjs", "ts", "mts"].contains(ext) { return 1_048_576 }
        return nil
    }

    static func storeFile(_ url: URL, suggested: String?, in directory: URL) -> Representation {
        guard url.isFileURL else { return .unavailable }
        let actual = url.lastPathComponent
        var candidates = [actual]
        if let suggested {
            candidates.append(suggested)
            if !url.pathExtension.isEmpty { candidates.append(suggested + "." + url.pathExtension) }
        }
        guard let name = candidates.first(where: { fileLimit($0) != nil }), let limit = fileLimit(name) else {
            return isScriptOrPackage(actual) || isScriptOrPackage(suggested) ? .rejected : .unavailable
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let id = UUID().uuidString
        let staging = directory.appendingPathComponent(".\(id).partial")
        let destination = directory.appendingPathComponent("\(id)--\(name)")
        let manager = FileManager.default
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  (info.fileSize ?? 0) <= limit else { return .rejected }
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            guard manager.createFile(atPath: staging.path, contents: nil) else { return .rejected }
            let output = try FileHandle(forWritingTo: staging)
            do {
                var size = 0
                while let chunk = try input.read(upToCount: min(64 * 1024, limit + 1 - size)), !chunk.isEmpty {
                    size += chunk.count
                    guard size <= limit else { throw CocoaError(.fileReadTooLarge) }
                    try output.write(contentsOf: chunk)
                }
                guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
                try output.close()
            } catch {
                try? output.close()
                throw error
            }
            try manager.moveItem(at: staging, to: destination)
            return .saved
        } catch {
            try? manager.removeItem(at: staging)
            return .rejected
        }
    }

    static func storeLink(_ value: String?, in directory: URL) -> Bool {
        guard let value, value.utf8.count <= linkLimit else { return false }
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: { $0.isNewline }), let url = URL(string: text),
              let scheme = url.scheme?.lowercased(), ["magpie", "https", "http"].contains(scheme),
              scheme == "magpie" || url.host?.isEmpty == false else { return false }
        do {
            try Data(text.utf8).write(to: directory.appendingPathComponent("\(UUID().uuidString).txt"), options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
