#if DEBUG
import Flutter
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Runner

/// Explicitly injected delegate callbacks, not system late-delivery evidence.
@MainActor
final class RunnerTests: XCTestCase {
  func testInputByteLimitReportedBounds() {
    XCTAssertEqual(InputByteLimit.maximum, 500_000_000)
    XCTAssertTrue(InputByteLimit.acceptsReported(nil))
    XCTAssertTrue(InputByteLimit.acceptsReported(500_000_000))
    XCTAssertFalse(InputByteLimit.acceptsReported(500_000_001))
    XCTAssertFalse(InputByteLimit.acceptsReported(-1))
  }
  func testInputByteLimitUnknownAndUnderstatedChunks() {
    // Actual copy accounting, without allocating a 500 MB test byte array.
    // UI checks separately exercise the real native copy and commit paths.
    for reported: Int64? in [nil, 1] {
      XCTAssertTrue(InputByteLimit.acceptsReported(reported))
      var copied: Int64 = 0
      while copied < InputByteLimit.maximum {
        let count = Int(min(256 * 1024, InputByteLimit.maximum - copied))
        XCTAssertTrue(InputByteLimit.acceptsChunk(copied: copied, count: count))
        copied += Int64(count)
      }
      XCTAssertEqual(copied, 500_000_000)
      XCTAssertFalse(InputByteLimit.acceptsChunk(copied: copied, count: 1))
      XCTAssertFalse(InputByteLimit.acceptsChunk(copied: copied - 1, count: 2))
    }
  }
  func testInputByteLimitInvalidCountersCannotOverflow() {
    XCTAssertFalse(InputByteLimit.acceptsChunk(copied: -1, count: 1))
    XCTAssertFalse(InputByteLimit.acceptsChunk(copied: 0, count: -1))
    XCTAssertFalse(InputByteLimit.acceptsChunk(copied: Int64.max, count: 1))
    XCTAssertFalse(InputByteLimit.acceptsChunk(copied: 1, count: Int.max))
  }
  func testStaleExportCancellationDoesNotCancelCurrentPicker() {
    let platform = MediaPlatform()
    let old = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    let current = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    var replies = 0
    platform.installPickerIdentityFixture(current) { value in
      replies += 1
      XCTAssertNil(value)
    }
    platform.documentPickerWasCancelled(old)
    XCTAssertEqual(replies, 0, "Old cancellation completed the current export")
    platform.documentPickerWasCancelled(current)
    XCTAssertEqual(replies, 1, "Current cancellation must still complete exactly once")
  }

  func testStaleExportSelectionDoesNotCompleteCurrentPicker() {
    let platform = MediaPlatform()
    let old = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    let current = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
    let noReply = expectation(description: "No callback from old picker")
    noReply.isInverted = true
    var observingOld = true
    var replies = 0
    platform.installPickerIdentityFixture(current) { value in
      replies += 1
      if observingOld { noReply.fulfill() }
      else { XCTAssertNil(value) }
    }
    platform.documentPicker(old, didPickDocumentsAt: [FileManager.default.temporaryDirectory])
    wait(for: [noReply], timeout: 0.5)
    observingOld = false
    XCTAssertEqual(replies, 0, "Old selection completed the current export")
    platform.documentPickerWasCancelled(current)
    XCTAssertEqual(replies, 1, "Current cancellation must still complete exactly once")
  }
}
#endif
