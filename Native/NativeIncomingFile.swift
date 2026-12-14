import Foundation

struct NativeIncomingPlugin: Identifiable, Sendable {
  enum Content: Sendable {
    case script(NativePluginSource)
    case bundle(data: Data, fileName: String)
  }

  let id = UUID()
  let content: Content
  let inboxFile: URL?

  var fileName: String {
    switch content {
    case .script(let script): return script.fileName
    case .bundle(_, let fileName): return fileName
    }
  }
}

enum NativeIncomingItem: Sendable {
  case plugin(NativeIncomingPlugin)
  case link(URL, inboxFile: URL?)
  case failure(String, inboxFile: URL?)
}

enum NativeIncomingReader {
  private static let linkLimit = 64 * 1024

  static func originalName(_ name: String) -> String {
    guard name.count > 38, UUID(uuidString: String(name.prefix(36))) != nil,
          name.dropFirst(36).hasPrefix("--") else { return name }
    return String(name.dropFirst(38))
  }

  static func nextFile(excluding paths: Set<String>) throws -> URL? {
    let manager = FileManager.default
    guard let group = manager.containerURL(forSecurityApplicationGroupIdentifier: "group.com.magpie.client") else { return nil }
    let inbox = group.appendingPathComponent("inbox", isDirectory: true)
    guard manager.fileExists(atPath: inbox.path) else { return nil }
    let files = try manager.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
    return files.filter { !paths.contains($0.path) }.min { lhs, rhs in
      let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
      let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
      return left == right ? lhs.lastPathComponent < rhs.lastPathComponent : left < right
    }
  }

  static func read(_ url: URL, fromInbox: Bool) -> NativeIncomingItem {
    let inboxFile = fromInbox ? url : nil
    let name = fromInbox ? originalName(url.lastPathComponent) : url.lastPathComponent
    guard url.isFileURL else { return .failure("无法打开此文件地址。", inboxFile: inboxFile) }
    let scoped = !fromInbox && url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      if fromInbox { return try decode(url, fileName: name, inboxFile: inboxFile) }
      var result: Result<NativeIncomingItem, Error>?
      var error: NSError?
      NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { file in
        result = Result { try decode(file, fileName: name, inboxFile: nil) }
      }
      if let error { throw error }
      guard let result else { throw CocoaError(.fileReadUnknown) }
      return try result.get()
    } catch let error as NativePluginFileError {
      return .failure(error.localizedDescription, inboxFile: inboxFile)
    } catch let error as NativePluginBundleError {
      return .failure(error.localizedDescription, inboxFile: inboxFile)
    } catch {
      return .failure("无法读取“\(name)”。请确认文件已下载且可访问，再从插件页重新选择。", inboxFile: inboxFile)
    }
  }

  private static func decode(_ file: URL, fileName name: String, inboxFile: URL?) throws -> NativeIncomingItem {
    let isLink = inboxFile != nil && name.lowercased().hasSuffix(".txt")
    let isBundle = name.lowercased().hasSuffix(".zip") || NativePluginBundlePolicy.isStandalone(name)
    if !isLink && !isBundle { try NativePluginFilePolicy.validateFilename(name) }
    let limit = isLink ? linkLimit : (isBundle ? NativePluginBundlePolicy.maximumArchiveByteCount : NativePluginFilePolicy.maximumByteCount)
    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
    var data = Data()
    if (info.fileSize ?? 0) <= limit {
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      while data.count <= limit {
        let count = min(64 * 1024, limit + 1 - data.count)
        guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { break }
        data.append(chunk)
      }
    }
    guard (info.fileSize ?? 0) <= limit, data.count <= limit else {
      if isLink { return .failure("分享链接超过 64 KiB。", inboxFile: inboxFile) }
      if isBundle { throw NativePluginBundleError.tooLarge }
      throw NativePluginFileError.tooLarge
    }
    if isLink {
      guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.contains(where: { $0.isNewline }), let link = URL(string: text),
            let scheme = link.scheme?.lowercased(), ["magpie", "https", "http"].contains(scheme),
            scheme == "magpie" || link.host?.isEmpty == false else {
        return .failure("请分享 Magpie 导入链接、网页链接或插件文件。", inboxFile: inboxFile)
      }
      return .link(link, inboxFile: inboxFile)
    }
    if isBundle {
      try NativePluginBundlePolicy.validate(fileName: name, data: data)
      return .plugin(NativeIncomingPlugin(content: .bundle(data: data, fileName: name), inboxFile: inboxFile))
    }
    let script = try NativePluginFilePolicy.decode(fileName: name, data: data)
    return .plugin(NativeIncomingPlugin(content: .script(script), inboxFile: inboxFile))
  }
}
