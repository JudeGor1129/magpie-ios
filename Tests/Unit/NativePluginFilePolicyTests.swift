import Foundation
import XCTest
@testable import Magpie

final class NativePluginNavigationTests: XCTestCase {
  @MainActor
  func testRemotePickerSurvivesLocalDocumentUpdatesAndTabChanges() throws {
    let page: NativePageSession = NativePageSession(plugins: true)
    let url: URL = try XCTUnwrap(URL(string: "http://127.0.0.1:8899/?view=plugins"))
    page.begin(url, message: "")
    page.setVisible(true)
    page.preparePluginImport()
    XCTAssertTrue(page.shouldShowImportedPlugin)
    page.selectPluginMode(.remote)
    page.pageDidFinish()
    let document: UUID = try XCTUnwrap(page.documentID)
    XCTAssertFalse(page.shouldShowImportedPlugin)
    page.setVisible(false)
    page.setVisible(true)
    page.preparePluginImport()
    XCTAssertFalse(page.shouldShowImportedPlugin)
    XCTAssertEqual(page.pluginDestination, .remoteList)
    XCTAssertFalse(page.showsWeb)
    page.selectPluginMode(.local)
    XCTAssertTrue(page.showsWeb)
    XCTAssertEqual(page.documentID, document)
    page.preparePluginImport()
    page.setVisible(false)
    XCTAssertFalse(page.shouldShowImportedPlugin)
  }

  @MainActor
  func testRemoteChooserIsIndependentOfRetainedInstanceAndDeletion() throws {
    let page: NativePageSession = NativePageSession(plugins: true)
    let first: UUID = UUID()
    let second: UUID = UUID()
    let url: URL = try XCTUnwrap(URL(string: "https://example.invalid/"))
    page.setVisible(true)
    page.openRemoteView(url, store: first, requestedView: "plugins")
    XCTAssertEqual(page.pluginDestination, .remotePage)
    XCTAssertTrue(page.showsWeb)
    page.selectPluginMode(.remote)
    page.setVisible(false)
    page.setVisible(true)
    XCTAssertEqual(page.pageDataStoreIdentifier, first)
    XCTAssertEqual(page.pluginDestination, .remoteList)
    XCTAssertFalse(page.showsWeb)
    page.openRemoteView(url, store: second, requestedView: "plugins")
    page.setVisible(false)
    page.setVisible(true)
    XCTAssertEqual(page.pageDataStoreIdentifier, second)
    XCTAssertEqual(page.pluginDestination, .remotePage)
    page.closeRemoteView(message: "已移除")
    XCTAssertNil(page.pageDataStoreIdentifier)
    XCTAssertNil(page.pageURL)
    XCTAssertEqual(page.pluginDestination, .remoteList)
    XCTAssertEqual(page.pluginDestination.mode, .remote)
    XCTAssertFalse(page.showsWeb)
  }
}

final class NativePluginFilePolicyTests: XCTestCase {
  func testAcceptsOnlySupportedMiddlewareSuffixes() throws {
    for fileName in ["guard.middleware.js", "guard.middleware.mjs", "guard.gateway.js", "guard.gateway.mjs", "guard.MIDDLEWARE.JS"] {
      XCTAssertEqual(try NativePluginFilePolicy.decode(fileName: fileName, data: Data("export const onRequest = () => {};".utf8)).fileName, fileName)
    }
    for fileName in ["plugin.js", "plugin.ts", "middleware.js", ".middleware.js", "folder/plugin.middleware.js", "plugin\\middleware.js"] {
      XCTAssertThrowsError(try NativePluginFilePolicy.decode(fileName: fileName, data: Data("source".utf8)))
    }
  }

  func testBunHooksAndTools() throws {
    for kind: String in ["hooks", "tools", "plugin"] {
      for ext: String in ["js", "mjs", "ts", "mts"] {
        try NativePluginFilePolicy.validateFilename("demo.\(kind).\(ext)")
        XCTAssertThrowsError(try NativePluginFilePolicy.validateFilename(".\(kind).\(ext)"))
      }
    }
  }

  func testAllowsExactlyOneMiBAndRejectsLargerInput() throws {
    let accepted = Data(repeating: 97, count: NativePluginFilePolicy.maximumByteCount)
    XCTAssertEqual(try NativePluginFilePolicy.decode(fileName: "limit.middleware.js", data: accepted).source.utf8.count, NativePluginFilePolicy.maximumByteCount)
    let oversized = Data(repeating: 97, count: NativePluginFilePolicy.maximumByteCount + 1)
    XCTAssertThrowsError(try NativePluginFilePolicy.decode(fileName: "large.middleware.js", data: oversized)) { error in
      XCTAssertEqual(error as? NativePluginFileError, .tooLarge)
    }
  }

  func testRejectsEmptyInvalidUTF8AndNULSource() {
    XCTAssertThrowsError(try NativePluginFilePolicy.decode(fileName: "empty.middleware.js", data: Data())) { error in
      XCTAssertEqual(error as? NativePluginFileError, .empty)
    }
    XCTAssertThrowsError(try NativePluginFilePolicy.decode(fileName: "invalid.middleware.js", data: Data([0xFF]))) { error in
      XCTAssertEqual(error as? NativePluginFileError, .invalidUTF8)
    }
    XCTAssertThrowsError(try NativePluginFilePolicy.decode(fileName: "nul.middleware.js", data: Data([0x61, 0x00, 0x62]))) { error in
      XCTAssertEqual(error as? NativePluginFileError, .containsNUL)
    }
  }

  func testPluginBundleAllowsExactly20MiBAndRejectsLargerInput() throws {
    let accepted = Data(repeating: 0, count: NativePluginBundlePolicy.maximumArchiveByteCount)
    XCTAssertNoThrow(try NativePluginBundlePolicy.validate(fileName: "plugin.ZIP", data: accepted))
    let oversized = Data(repeating: 0, count: NativePluginBundlePolicy.maximumArchiveByteCount + 1)
    XCTAssertThrowsError(try NativePluginBundlePolicy.validate(fileName: "large.zip", data: oversized)) { error in
      XCTAssertEqual(error as? NativePluginBundleError, .tooLarge)
    }
  }

  func testStandaloneBundleFilesAreRecognized() throws {
    for name: String in ["demo.bundle", "bundle.js", "demo.Bundle.MJS", "demo.bundle.cjs"] {
      XCTAssertTrue(NativePluginBundlePolicy.isStandalone(name))
      XCTAssertNoThrow(try NativePluginBundlePolicy.validate(fileName: name, data: Data("export default {}".utf8)))
    }
    for name: String in ["demo.plugin.ts", "somebundle.js", "ordinary.zip", "demo.bundle.js.txt"] {
      XCTAssertFalse(NativePluginBundlePolicy.isStandalone(name))
    }
  }

  func testPluginBundleRejectsEmptyAndNonZipFiles() {
    XCTAssertThrowsError(try NativePluginBundlePolicy.validate(fileName: "empty.zip", data: Data())) { error in
      XCTAssertEqual(error as? NativePluginBundleError, .empty)
    }
    XCTAssertThrowsError(try NativePluginBundlePolicy.validate(fileName: "plugin.tools.ts", data: Data([1]))) { error in
      XCTAssertEqual(error as? NativePluginBundleError, .unsupportedType)
    }
  }

  func testRejectsUnsafeOrOverlongFilenames() {
    for fileName in ["", "../escape.middleware.js", "folder\\escape.middleware.js", String(repeating: "a", count: 120) + ".middleware.js"] {
      XCTAssertThrowsError(try NativePluginFilePolicy.validateFilename(fileName))
    }
  }
}
