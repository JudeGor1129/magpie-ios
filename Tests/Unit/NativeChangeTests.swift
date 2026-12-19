import XCTest
@testable import Magpie

final class NativeChangeTests: XCTestCase {
  func testInitialValueAndPortChanges() {
    var history = NativeChangeHistory<Int>()
    let initial = history.update(3426, initial: true)
    XCTAssertEqual(initial?.old, 3426)
    XCTAssertEqual(initial?.new, 3426)
    XCTAssertNil(history.update(3426, initial: true))
    XCTAssertEqual(history.update(3427, initial: true)?.old, 3426)
    XCTAssertEqual(history.update(3428, initial: true)?.old, 3427)
  }

  func testOptionalNilIsARealPreviousValue() {
    var history = NativeChangeHistory<Int?>()
    XCTAssertNil(history.update(nil, initial: false))
    let next = history.update(1, initial: false)
    XCTAssertNotNil(next)
    XCTAssertNil(next?.old)
    XCTAssertEqual(next?.new, 1)
    XCTAssertEqual(history.update(nil, initial: false)?.old, 1)
    XCTAssertNil(history.update(nil, initial: false))
  }
}
