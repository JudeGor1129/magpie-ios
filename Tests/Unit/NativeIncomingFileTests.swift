import Foundation
import XCTest
@testable import Magpie

final class NativeIncomingFileTests: XCTestCase {
  private func makeFile(_ name: String, data: Data) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent(name)
    try data.write(to: file)
    return file
  }

  func testSharedScriptKeepsCompoundSuffixAndOriginalSource() throws {
    let name = "demo.tools.js"
    let source = "export default {}"
    let file = try makeFile("\(UUID().uuidString)--\(name)", data: Data(source.utf8))
    guard case .plugin(let plugin) = NativeIncomingReader.read(file, fromInbox: true),
          case .script(let script) = plugin.content else { return XCTFail("Expected a script preview") }
    XCTAssertEqual(script.fileName, name)
    XCTAssertEqual(script.source, source)
    XCTAssertEqual(plugin.inboxFile, file)
  }

  func testDirectSelectionNeverIdentifiesTheSourceAsInboxData() throws {
    let name = "\(UUID().uuidString)--demo.bundle.mjs"
    let bytes = Data("export default {}".utf8)
    let file = try makeFile(name, data: bytes)
    guard case .plugin(let plugin) = NativeIncomingReader.read(file, fromInbox: false),
          case .bundle(let data, let fileName) = plugin.content else { return XCTFail("Expected a bundle preview") }
    XCTAssertEqual(fileName, name)
    XCTAssertEqual(data, bytes)
    XCTAssertNil(plugin.inboxFile)
  }

  func testLegacyInboxNamesAndZIPFilesRemainSupported() throws {
    let file = try makeFile("plugin.ZIP", data: Data([0x50, 0x4B, 0x03, 0x04]))
    guard case .plugin(let plugin) = NativeIncomingReader.read(file, fromInbox: true),
          case .bundle = plugin.content else { return XCTFail("Expected a ZIP preview") }
    XCTAssertEqual(plugin.fileName, "plugin.ZIP")
  }

  func testOversizedSourceReturnsFailureWithoutRemovingAttachment() throws {
    let data = Data(repeating: 65, count: NativePluginFilePolicy.maximumByteCount + 1)
    let file = try makeFile("demo.plugin.ts", data: data)
    guard case .failure(let reason, let original) = NativeIncomingReader.read(file, fromInbox: true) else {
      return XCTFail("Expected the source limit to apply")
    }
    XCTAssertEqual(reason, NativePluginFileError.tooLarge.localizedDescription)
    XCTAssertEqual(original, file)
    XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
  }

  func testJavaScriptIsNeverParsedAsAnImportLink() throws {
    let bytes = Data("magpie://import?preset=demo".utf8)
    let script = try makeFile("ordinary.js", data: bytes)
    let text = try makeFile("shared.txt", data: bytes)
    guard case .failure = NativeIncomingReader.read(script, fromInbox: true),
          case .link(let url, let original) = NativeIncomingReader.read(text, fromInbox: true) else {
      return XCTFail("Expected only inbox text to produce a link")
    }
    XCTAssertEqual(url.scheme, "magpie")
    XCTAssertEqual(original, text)
  }

  func testSharedTextRejectsLocalFilesAndMultipleLinks() throws {
    for value in ["file:///demo.plugin.js", "https://example.com\nmagpie://plugin", "not a link"] {
      let file = try makeFile("shared.txt", data: Data(value.utf8))
      guard case .failure = NativeIncomingReader.read(file, fromInbox: true) else {
        return XCTFail("Expected invalid shared text to fail")
      }
    }
  }
}
