//
//  ObsidianFileIO.swift
//  Taskmato
//

import Foundation

/// A vault file as read for a write operation: its exact bytes, kept to detect concurrent edits,
/// and its lines.
nonisolated struct ObsidianFileSnapshot: Sendable {
  /// The file the snapshot was read from.
  let url: URL
  /// The exact bytes read, compared against the file again just before writing.
  let data: Data
  /// The UTF-8 contents split on `"\n"`; a CRLF file's lines keep their trailing `"\r"`.
  let lines: [String]
}

/// Reads and writes vault markdown files for ``ObsidianProvider``'s write operations, refusing to
/// overwrite a file that changed since it was read.
nonisolated protocol ObsidianFileIO: Sendable {

  /// Reads the file at `url`.
  func read(_ url: URL) throws -> ObsidianFileSnapshot

  /// Throws ``ObsidianProviderError/fileChanged(_:)`` when the file no longer matches `snapshot`.
  func verify(_ snapshot: ObsidianFileSnapshot) throws

  /// Replaces the file `snapshot` was read from with `lines` joined by `"\n"`, throwing
  /// ``ObsidianProviderError/fileChanged(_:)`` instead when the file no longer matches `snapshot`.
  func write(_ lines: [String], replacing snapshot: ObsidianFileSnapshot) throws
}

/// File access that coordinates with other file presenters such as iCloud Drive and replaces each
/// file whole, so a reader never sees a partly written note.
nonisolated struct ObsidianCoordinatedFileIO: ObsidianFileIO {

  /// Reads the file at `url`.
  func read(_ url: URL) throws -> ObsidianFileSnapshot {
    let data = try Data(contentsOf: url)
    guard let content = String(data: data, encoding: .utf8) else {
      throw CocoaError(.fileReadInapplicableStringEncoding)
    }
    return ObsidianFileSnapshot(
      url: url, data: data, lines: content.components(separatedBy: "\n"))
  }

  /// Throws ``ObsidianProviderError/fileChanged(_:)`` when the file no longer matches `snapshot`.
  func verify(_ snapshot: ObsidianFileSnapshot) throws {
    guard try Data(contentsOf: snapshot.url) == snapshot.data else {
      throw ObsidianProviderError.fileChanged(snapshot.url.lastPathComponent)
    }
  }

  /// Replaces the file `snapshot` was read from with `lines` joined by `"\n"`.
  func write(_ lines: [String], replacing snapshot: ObsidianFileSnapshot) throws {
    let data = Data(lines.joined(separator: "\n").utf8)
    var coordinationError: NSError?
    var writeError: Error?
    NSFileCoordinator(filePresenter: nil).coordinate(
      writingItemAt: snapshot.url, options: .forReplacing, error: &coordinationError
    ) { url in
      do {
        try verify(snapshot)
        try replace(url, with: data)
      } catch {
        writeError = error
      }
    }
    if let coordinationError { throw coordinationError }
    if let writeError { throw writeError }
  }

  /// Writes `data` to a hidden sibling file, then swaps it in for `url`.
  ///
  /// The temporary file stays in the vault folder because the security-scoped bookmark grants
  /// access only there (ADR-0002). If the swap fails, the file is written in place instead.
  private func replace(_ url: URL, with data: Data) throws {
    let temporaryURL = url.deletingLastPathComponent()
      .appending(path: ".\(url.lastPathComponent).taskmato-\(UUID().uuidString)")
    do {
      try data.write(to: temporaryURL, options: [])
      _ = try FileManager.default.replaceItemAt(url, withItemAt: temporaryURL)
    } catch {
      try? FileManager.default.removeItem(at: temporaryURL)
      try data.write(to: url, options: [])
    }
  }
}
