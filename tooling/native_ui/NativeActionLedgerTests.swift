import XCTest
import Foundation

/// Host-only filesystem tests; no application, device, accessibility or SDK
/// command is invoked by these test bodies. Compile alongside NativeUi.swift.
/// Root supplies TMPDIR inside the project .build before running the suite.
final class NativeActionLedgerTests: XCTestCase {
    private func fixture(_ body: (URL, URL) throws -> Void) throws {
        guard let temporary = ProcessInfo.processInfo.environment["TMPDIR"],
              URL(fileURLWithPath: temporary).pathComponents.contains(".build") else {
            XCTFail("Root must supply retained project .build TMPDIR")
            return
        }
        let parent = URL(fileURLWithPath: temporary, isDirectory: true)
            .appendingPathComponent("native-ledger-unit-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) } // This test's new fixture only.
        try body(parent.appendingPathComponent("lineage", isDirectory: true),
                 parent.appendingPathComponent("run-one", isDirectory: true))
    }

    func testContinuationNeverInitializesAMissingDirectoryOrManifest() throws {
        try fixture { root, run in
            XCTAssertThrowsError(try NativeActionLedger(directory: root, ephemeralRunDirectory: run,
                                                       lineage: "episode-family", deviceProductBinding: "device-product"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            XCTAssertThrowsError(try NativeActionLedger(directory: root, ephemeralRunDirectory: run,
                                                       lineage: "episode-family", deviceProductBinding: "device-product"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("lineage.json").path))
            // An existing empty directory is not permission to initialize again.
            XCTAssertThrowsError(try NativeActionLedger.initializeNewLineage(directory: root, ephemeralRunDirectory: run,
                                                                             lineage: "episode-family", deviceProductBinding: "device-product"))
        }
    }

    func testUncertainClaimBlocksANewObserverRunAndDifferentAction() throws {
        try fixture { root, run in
            let first = try NativeActionLedger.initializeNewLineage(directory: root, ephemeralRunDirectory: run,
                                                                    lineage: "family", deviceProductBinding: "device-product")
            _ = try first.claim(episode: "input-delivery-one", action: "send")
            let successor = try NativeActionLedger(directory: root,
                                                   ephemeralRunDirectory: run.deletingLastPathComponent().appendingPathComponent("run-two"),
                                                   lineage: "family", deviceProductBinding: "device-product")
            XCTAssertThrowsError(try successor.claim(episode: "input-delivery-one", action: "send"))
            XCTAssertThrowsError(try successor.claim(episode: "input-delivery-one", action: "renamed-send"))
            _ = try successor.claim(episode: "different-delivery", action: "send")
            XCTAssertThrowsError(try NativeActionLedger.initializeNewLineage(directory: root, ephemeralRunDirectory: run,
                                                                             lineage: "family", deviceProductBinding: "device-product"))
        }
    }

    func testVerifiedOutcomeNeverUnlocksAClaim() throws {
        try fixture { root, run in
            let ledger = try NativeActionLedger.initializeNewLineage(directory: root, ephemeralRunDirectory: run,
                                                                     lineage: "family", deviceProductBinding: "device-product")
            let claim = try ledger.claim(episode: "save-one", action: "save")
            try ledger.recordVerifiedOutcome(claim, proofReference: "independent-retained-proof-sha256")
            XCTAssertThrowsError(try ledger.claim(episode: "save-one", action: "save"))
        }
    }

    func testLostManifestAndWrongBindingRefuseContinuationWithoutRepair() throws {
        try fixture { root, run in
            let ledger = try NativeActionLedger.initializeNewLineage(directory: root, ephemeralRunDirectory: run,
                                                                     lineage: "family", deviceProductBinding: "device-product")
            _ = try ledger.claim(episode: "checkout-one", action: "checkout")
            XCTAssertThrowsError(try NativeActionLedger(directory: root, ephemeralRunDirectory: run,
                                                       lineage: "family", deviceProductBinding: "other-device-product"))
            let before = try FileManager.default.contentsOfDirectory(atPath: root.path)
            try FileManager.default.removeItem(at: root.appendingPathComponent("lineage.json"))
            XCTAssertThrowsError(try NativeActionLedger(directory: root, ephemeralRunDirectory: run,
                                                       lineage: "family", deviceProductBinding: "device-product"))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(),
                           before.filter { $0 != "lineage.json" }.sorted())
        }
    }

    func testEphemeralOrSymlinkLineageCannotBeInitialized() throws {
        try fixture { root, run in
            XCTAssertThrowsError(try NativeActionLedger.initializeNewLineage(directory: run, ephemeralRunDirectory: run,
                                                                             lineage: "family", deviceProductBinding: "device-product"))
            try FileManager.default.createSymbolicLink(at: root, withDestinationURL: run)
            XCTAssertThrowsError(try NativeActionLedger.initializeNewLineage(directory: root, ephemeralRunDirectory: run,
                                                                             lineage: "family", deviceProductBinding: "device-product"))
        }
    }
}
