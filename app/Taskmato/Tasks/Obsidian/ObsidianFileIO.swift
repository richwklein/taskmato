//
//  ObsidianFileIO.swift
//  Taskmato
//

import Foundation

/// Reads and writes vault markdown files as line arrays for ``ObsidianProvider``'s write operations.
nonisolated protocol ObsidianFileIO: Sendable {

  /// Returns the UTF-8 contents of the file at `url`, split on `"\n"`.
  func readLines(at url: URL) throws -> [String]

  /// Replaces the contents of the file at `url` with `lines` joined by `"\n"`.
  func write(_ lines: [String], to url: URL) throws
}

/// Direct file access that writes in place rather than atomically, which security-scoped vault
/// access requires (ADR-0002).
nonisolated struct ObsidianPlainFileIO: ObsidianFileIO {

  /// Returns the UTF-8 contents of the file at `url`, split on `"\n"`.
  func readLines(at url: URL) throws -> [String] {
    try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
  }

  /// Replaces the contents of the file at `url` with `lines` joined by `"\n"`.
  func write(_ lines: [String], to url: URL) throws {
    try Data(lines.joined(separator: "\n").utf8).write(to: url, options: [])
  }
}
