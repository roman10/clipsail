import XCTest
import CryptoKit

/// Actual host filesystem tests only. No app/AX objects or media success claims.
final class NativeUiCheckpointProtocolTests: XCTestCase {
    private func fixture(_ body: (URL, NativeUiCheckpoint.Contract) throws -> Void) throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("checkpoint-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appendingPathComponent("gate")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let c = NativeUiCheckpoint.Contract(directory: root, ephemeralRunDirectory: parent.appendingPathComponent("run"),
            caseID: String(repeating: "a", count: 32), lineage: "preserved-episode", deviceProductBinding: "device:product",
            inputAttempt: "verified-attempt", inputProofSHA256: String(repeating: "1", count: 64),
            qualityProofSHA256: String(repeating: "2", count: 64), observerBuildSHA256: String(repeating: "3", count: 64),
            protectedBaselineSHA256: String(repeating: "4", count: 64))
        try body(root, c)
    }
    private func permit(_ root: URL, mutate: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        let request = try Data(contentsOf: root.appendingPathComponent("request.json"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
        object["requestSHA256"] = sha(request)
        object["preservationProofSHA256"] = String(repeating: "5", count: 64)
        object["mediaProofSHA256"] = String(repeating: "6", count: 64)
        object["sampleSHA256"] = String(repeating: "7", count: 64)
        object["sampleBytes"] = 12345
        mutate(&object)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
    private func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    func testExactPermitJoinsFreshRequestAndRetainsBytesWithoutClaimingMediaValidity() throws {
        try fixture { root, c in
            var returnedData: Data?; var written = false
            let gate = NativeUiCheckpoint(contract: c, capture: { _ in }, retainPermit: { returnedData = $0 }, timeout: 1, pollInterval: 0.01)
            let digest = try gate.awaitRetainedSampleBeforeReturn {
                if !written, FileManager.default.fileExists(atPath: root.appendingPathComponent("request.json").path) {
                    let data = try self.permit(root)
                    try data.write(to: root.appendingPathComponent("permit.json"), options: .withoutOverwriting)
                    written = true
                }
            }
            XCTAssertEqual(digest, sha(try XCTUnwrap(returnedData)))
            XCTAssertTrue(written)
            XCTAssertThrowsError(try gate.awaitRetainedSampleBeforeReturn {}) // Never adopt a prior gate.
        }
    }
    func testIdentityAndRequestDigestMismatchesRefuse() throws {
        for key in ["caseID", "inputAttempt", "purpose", "requestSHA256", "qualityProofSHA256"] {
            try fixture { root, c in
                var written = false; var accepted = false
                let gate = NativeUiCheckpoint(contract: c, capture: { _ in }, retainPermit: { _ in accepted = true }, timeout: 1)
                XCTAssertThrowsError(try gate.awaitRetainedSampleBeforeReturn {
                    if !written, FileManager.default.fileExists(atPath: root.appendingPathComponent("request.json").path) {
                        let data = try self.permit(root) { $0[key] = "different" }
                        try data.write(to: root.appendingPathComponent("permit.json"), options: .withoutOverwriting); written = true
                    }
                })
                XCTAssertFalse(accepted)
            }
        }
    }
    func testMalformedOversizedDuplicateAndSymlinkPermitsRefuse() throws {
        for kind in ["duplicate", "oversized", "symlink", "booleanBytes"] {
            try fixture { root, c in
                var written = false; var accepted = false
                let gate = NativeUiCheckpoint(contract: c, capture: { _ in }, retainPermit: { _ in accepted = true }, timeout: 1)
                XCTAssertThrowsError(try gate.awaitRetainedSampleBeforeReturn {
                    if !written, FileManager.default.fileExists(atPath: root.appendingPathComponent("request.json").path) {
                        let path = root.appendingPathComponent("permit.json")
                        if kind == "symlink" {
                            let elsewhere = root.deletingLastPathComponent().appendingPathComponent("elsewhere.json")
                            try self.permit(root).write(to: elsewhere, options: .withoutOverwriting)
                            try FileManager.default.createSymbolicLink(at: path, withDestinationURL: elsewhere)
                        } else {
                            var data = try self.permit(root) { if kind == "booleanBytes" { $0["sampleBytes"] = true } }
                            if kind == "oversized" { data.append(Data(repeating: 32, count: 32769)) }
                            if kind == "duplicate" { data.insert(contentsOf: Data("\"caseID\":\"duplicate\",".utf8), at: data.startIndex + 1) }
                            try data.write(to: path, options: .withoutOverwriting)
                        }
                        written = true
                    }
                })
                XCTAssertFalse(accepted)
            }
        }
    }
    func testRootReplacementNeverRedirectsOpenAtWritesOrAcceptance() throws {
        try fixture { root, c in
            var replaced = false
            let gate = NativeUiCheckpoint(contract: c, capture: { _ in }, retainPermit: { _ in XCTFail("Replaced root accepted") }, timeout: 1)
            XCTAssertThrowsError(try gate.awaitRetainedSampleBeforeReturn {
                if !replaced, FileManager.default.fileExists(atPath: root.appendingPathComponent("request.json").path) {
                    try FileManager.default.moveItem(at: root, to: root.deletingLastPathComponent().appendingPathComponent("original-gate"))
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                    replaced = true
                }
            })
            XCTAssertTrue(replaced)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        }
    }
    func testWitnessLossAndTimeoutRetainRequestAndNeverAccept() throws {
        enum LostForeground: Error { case stopped }
        try fixture { root, c in
            var observedRequest = false
            let gate = NativeUiCheckpoint(contract: c, capture: { _ in }, retainPermit: { _ in XCTFail("Witness loss accepted") }, timeout: 0.05, pollInterval: 0.01)
            XCTAssertThrowsError(try gate.awaitRetainedSampleBeforeReturn {
                if FileManager.default.fileExists(atPath: root.appendingPathComponent("request.json").path) {
                    observedRequest = true; throw LostForeground.stopped
                }
            })
            XCTAssertTrue(observedRequest)
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("request.json").path))
        }
        try fixture { root, c in
            let gate = NativeUiCheckpoint(contract: c, capture: { _ in }, retainPermit: { _ in XCTFail("Missing permit accepted") }, timeout: 0.05, pollInterval: 0.01)
            XCTAssertThrowsError(try gate.awaitRetainedSampleBeforeReturn {})
            XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("request.json").path))
        }
    }
}
