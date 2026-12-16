// Copyright 2026 ClipSail contributors
// Use of this source code is governed by the BSD-style license in LICENSE.

import Darwin
import Foundation

/// Parser hints for committed private inputs whose neutral suffix hides BMFF.
/// This never validates media, permits a new input format, or writes source bytes.
enum ClipSailLocalAssetMIME {
  static let maximumHeaderBytes = 4096
  private static let mp4Brands: Set<String> = ["isom", "iso2", "iso6", "mp41", "mp42", "avc1"]

  static func classify(_ header: Data) -> String? {
    let bytes = [UInt8](header)
    guard bytes.count >= 16, bytes.count <= maximumHeaderBytes,
      Array(bytes[4..<8]) == Array("ftyp".utf8)
    else { return nil }
    let size = bytes[0..<4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard Int(size) == bytes.count, (bytes.count - 16) % 4 == 0 else { return nil }
    let major = String(bytes: bytes[8..<12], encoding: .ascii)
    let compatible = stride(from: 16, to: bytes.count, by: 4).map {
      String(bytes: bytes[$0..<($0 + 4)], encoding: .ascii)
    }
    guard let major, !compatible.contains(where: { $0 == nil }) else { return nil }
    let brands = Set(compatible.compactMap { $0 } + [major])
    if mp4Brands.contains(major) && brands.isSubset(of: mp4Brands) { return "video/mp4" }
    // iPhone camera movies: QuickTime major with no other brand.
    if brands == ["qt  "] { return "video/quicktime" }
    // Mixed, unknown and audio-only brands stay unforced until their actual
    // native override behavior has separate qualification evidence.
    return nil
  }

  static func hint(for url: URL) -> String? {
    guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
      url.query == nil, url.fragment == nil,
      url.pathExtension.isEmpty || url.pathExtension.lowercased() == "media"
    else { return nil }
    let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
      guard let path else { return -1 }
      // NONBLOCK prevents an unexpected FIFO/device from blocking before fstat.
      return Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    }
    guard descriptor >= 0 else { return nil }
    defer { Darwin.close(descriptor) }
    var before = stat()
    guard fstat(descriptor, &before) == 0,
      before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), before.st_size >= 16,
      let prefix = read(descriptor, count: 8)
    else { return nil }
    let bytes = [UInt8](prefix)
    guard Array(bytes[4..<8]) == Array("ftyp".utf8) else { return nil }
    let length = bytes[0..<4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard length >= 16, Int(length) <= maximumHeaderBytes, Int64(length) <= before.st_size,
      let header = read(descriptor, count: Int(length))
    else { return nil }
    var after = stat()
    guard fstat(descriptor, &after) == 0,
      before.st_dev == after.st_dev, before.st_ino == after.st_ino,
      before.st_size == after.st_size,
      before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
      before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec
    else { return nil }
    return classify(header)
  }

  private static func read(_ descriptor: Int32, count: Int) -> Data? {
    guard count > 0, count <= maximumHeaderBytes else { return nil }
    var data = Data(count: count)
    let complete = data.withUnsafeMutableBytes { buffer -> Bool in
      guard let start = buffer.baseAddress else { return false }
      var total = 0
      while total < count {
        let copied = pread(descriptor, start.advanced(by: total), count - total, off_t(total))
        if copied < 0 && errno == EINTR { continue }
        guard copied > 0 else { return false }
        total += copied
      }
      return true
    }
    return complete ? data : nil
  }
}
