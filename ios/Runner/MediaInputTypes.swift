import Foundation
import UniformTypeIdentifiers

/// Discovery hints only. FFmpeg probes the committed private copy before setup;
/// a filename or provider type never establishes conversion compatibility.
enum MediaInputTypes {
  static let expandedExtensions: Set<String> = ["mkv", "webm", "avi", "flac", "ogg", "oga", "opus"]
  static let importedIdentifiers = [
    "org.matroska.mkv", "org.webmproject.webm", "public.avi",
    "org.xiph.flac", "org.xiph.ogg-audio",
  ]
  static var documentTypes: [UTType] {
    [.movie, .audio] + importedIdentifiers.compactMap { UTType($0) }
      + expandedExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
  }

  static func representationType(identifiers: [String], suggestedName: String?) -> String? {
    // Request the actual registered representation, including dynamic UTIs
    // supplied by third-party providers, rather than assuming public.movie.
    if let media = identifiers.first(where: { identifier in
      if importedIdentifiers.contains(identifier) { return true }
      guard let type = UTType(identifier) else { return false }
      return type.conforms(to: .movie) || type.conforms(to: .audio) ||
        type.preferredFilenameExtension.map { expandedExtensions.contains($0.lowercased()) } == true
    }) { return media }
    // Some file providers advertise only data. Limit this fallback to the
    // requested extensions; unrelated generic documents remain disabled.
    guard let name = suggestedName,
      expandedExtensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
    if identifiers.contains(UTType.data.identifier) { return UTType.data.identifier }
    return identifiers.first { identifier in
      guard let type = UTType(identifier) else { return false }
      // Images, text and documents may be alternate previews of the file.
      // Only opaque data representations may stand in for its original bytes.
      return type.conforms(to: .data) && !type.conforms(to: .content) && !type.conforms(to: .url)
    }
  }
}
