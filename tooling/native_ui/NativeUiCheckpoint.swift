import Foundation
import CryptoKit
import Darwin

/// Reusable filesystem protocol only. The caller supplies foreground/route
/// witnesses and capture callbacks; no UI action or media verdict is invented.
final class NativeUiCheckpoint {
    struct Contract {
        let directory: URL
        let ephemeralRunDirectory: URL
        let caseID: String
        let lineage: String
        let deviceProductBinding: String
        let inputAttempt: String
        let inputProofSHA256: String
        let qualityProofSHA256: String
        let observerBuildSHA256: String
        let protectedBaselineSHA256: String
    }
    private let contract: Contract
    private let capture: (String) -> Void
    private let retainPermit: (Data) -> Void
    private let timeout: TimeInterval
    private let pollInterval: TimeInterval
    init(contract: Contract, capture: @escaping (String) -> Void,
         retainPermit: @escaping (Data) -> Void,
         timeout: TimeInterval = 120, pollInterval: TimeInterval = 0.1) {
        self.contract = contract; self.capture = capture; self.retainPermit = retainPermit
        self.timeout = timeout; self.pollInterval = pollInterval
    }
    func awaitRetainedSampleBeforeReturn(witness: () throws -> Void) throws -> String {
        let c = contract
        let root = c.directory.standardizedFileURL
        let run = c.ephemeralRunDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard timeout.isFinite, timeout > 0, timeout <= 120,
              pollInterval.isFinite, pollInterval > 0, pollInterval <= 1,
              c.directory.isFileURL, c.ephemeralRunDirectory.isFileURL,
              root.path == c.directory.path, root.resolvingSymlinksInPath().path == root.path,
              root.path != run.path, !root.path.hasPrefix(run.path + "/"),
              c.caseID.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
              !c.lineage.isEmpty, !c.deviceProductBinding.isEmpty, !c.inputAttempt.isEmpty,
              [c.lineage, c.deviceProductBinding, c.inputAttempt].allSatisfy({ !$0.contains("\n") }),
              [c.inputProofSHA256, c.qualityProofSHA256, c.observerBuildSHA256, c.protectedBaselineSHA256].allSatisfy(Self.hex)
        else { throw Failure.invalidContract }
        let rootFD = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFD >= 0 else { throw Failure.io }
        defer { Darwin.close(rootFD) }
        var originalRoot = stat()
        guard Darwin.fstat(rootFD, &originalRoot) == 0,
              originalRoot.st_mode & S_IFMT == S_IFDIR,
              originalRoot.st_uid == geteuid(), originalRoot.st_mode & 0o022 == 0
        else { throw Failure.io }
        func rootExact() throws {
            var held = stat(); var named = stat()
            guard root.resolvingSymlinksInPath().path == root.path,
                  Darwin.fstat(rootFD, &held) == 0, Darwin.lstat(root.path, &named) == 0,
                  Self.rootIdentity(held) == Self.rootIdentity(originalRoot),
                  Self.rootIdentity(named) == Self.rootIdentity(originalRoot)
            else { throw Failure.io }
        }
        try rootExact()
        guard try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty else { throw Failure.invalidContract }
        try witness(); try rootExact()
        let identity: [String: Any] = ["version": 1, "caseID": c.caseID,
            "checkpointID": "sample-ready-before-return", "lineage": c.lineage,
            "deviceProductBinding": c.deviceProductBinding, "inputAttempt": c.inputAttempt,
            "inputProofSHA256": c.inputProofSHA256, "qualityProofSHA256": c.qualityProofSHA256,
            "observerBuildSHA256": c.observerBuildSHA256, "protectedBaselineSHA256": c.protectedBaselineSHA256,
            "purpose": "retain-and-verify-generated-sample-before-return"]
        let request = try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys])
        guard request.count <= 16 * 1024 else { throw Failure.invalidContract }
        // openat pins the parent even if its pathname is concurrently replaced.
        try Self.exclusive(rootFD, name: "request.json", data: request)
        try rootExact()
        let requestSHA = Self.sha(request)
        capture("sample-ready-host-checkpoint-requested")
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        do {
            while ProcessInfo.processInfo.systemUptime < deadline {
                try witness(); try rootExact()
                var entry = stat()
                let present = Darwin.fstatat(rootFD, "permit.json", &entry, AT_SYMLINK_NOFOLLOW)
                if present == 0 {
                    let data = try Self.boundedStableRead(rootFD, name: "permit.json", limit: 32 * 1024)
                    try rootExact()
                    guard String(data: data, encoding: .utf8) != nil,
                          let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) == data,
                          Set(object.keys) == Set(identity.keys).union(["requestSHA256", "preservationProofSHA256", "mediaProofSHA256", "sampleSHA256", "sampleBytes"])
                    else { throw Failure.invalidPermit }
                    for (key, value) in identity {
                        let expected = try JSONSerialization.data(withJSONObject: ["v": value], options: [.sortedKeys])
                        guard let actual = object[key],
                              try JSONSerialization.data(withJSONObject: ["v": actual], options: [.sortedKeys]) == expected
                        else { throw Failure.invalidPermit }
                    }
                    guard object["requestSHA256"] as? String == requestSHA,
                          let preservation = object["preservationProofSHA256"] as? String, Self.hex(preservation),
                          let media = object["mediaProofSHA256"] as? String, Self.hex(media),
                          let body = object["sampleSHA256"] as? String, Self.hex(body),
                          let bytes = object["sampleBytes"] as? NSNumber,
                          String(cString: bytes.objCType) != "c", bytes.doubleValue.isFinite,
                          bytes.doubleValue.rounded() == bytes.doubleValue,
                          bytes.int64Value > 0, bytes.int64Value <= 16 * 1024 * 1024,
                          try Self.boundedStableRead(rootFD, name: "request.json", limit: 16 * 1024) == request
                    else { throw Failure.invalidPermit }
                    try witness(); try rootExact()
                    retainPermit(data)
                    return Self.sha(data)
                }
                guard errno == ENOENT else { throw Failure.io }
                Thread.sleep(forTimeInterval: pollInterval)
            }
            throw Failure.timeout
        } catch { capture("sample-host-checkpoint-refused-no-return"); throw error }
    }
    private static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private static func hex(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func rootIdentity(_ value: stat) -> String {
        "\(value.st_dev):\(value.st_ino):\(value.st_mode):\(value.st_uid):\(value.st_gid)"
    }
    private static func exclusive(_ rootFD: Int32, name: String, data: Data) throws {
        let fd = Darwin.openat(rootFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw Failure.io }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data); try handle.synchronize(); try handle.close()
        guard Darwin.fsync(rootFD) == 0 else { throw Failure.io }
    }
    private static func boundedStableRead(_ rootFD: Int32, name: String, limit: Int) throws -> Data {
        let fd = Darwin.openat(rootFD, name, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure.io }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat(); var after = stat(); var named = stat()
        guard Darwin.fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_size >= 0, before.st_size <= Int64(limit) else { throw Failure.io }
        var data = Data()
        while data.count <= limit {
            let chunk = try handle.read(upToCount: limit + 1 - data.count) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        guard data.count <= limit, Int64(data.count) == before.st_size,
              Darwin.fstat(fd, &after) == 0, Darwin.fstatat(rootFD, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              signature(before) == signature(after), signature(after) == signature(named)
        else { throw Failure.io }
        return data
    }
    private static func signature(_ value: stat) -> String {
        "\(value.st_dev):\(value.st_ino):\(value.st_mode):\(value.st_uid):\(value.st_gid):\(value.st_size):\(value.st_mtimespec.tv_sec):\(value.st_mtimespec.tv_nsec):\(value.st_ctimespec.tv_sec):\(value.st_ctimespec.tv_nsec)"
    }
    enum Failure: Error { case invalidContract, invalidPermit, io, timeout }
}
