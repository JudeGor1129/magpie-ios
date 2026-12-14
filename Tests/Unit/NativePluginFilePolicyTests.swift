import Foundation
import XCTest
@testable import Magpie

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
