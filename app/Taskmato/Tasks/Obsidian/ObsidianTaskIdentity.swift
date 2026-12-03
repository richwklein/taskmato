//
//  ObsidianTaskIdentity.swift
//  Taskmato
//

import Foundation

/// Builds and parses Obsidian task references from vault-relative path plus task content.
nonisolated enum ObsidianTaskIdentity {
  private static let fingerprintSeparator = "#fp="
  private static let lineSeparator = "#line="
  private static let contextSeparator = "#ctx="

  /// Components parsed from a current or legacy native ID.
  struct Components: Sendable {
    let fileRelativePath: String
    let fingerprint: String?
    let lineNumber: Int?
    /// Fingerprint of the parent task, or `nil` for a top-level or legacy ID.
    let context: String?
  }

  /// Returns the native ID for a task line in a vault-relative file.
  ///
  /// Top-level tasks keep the bare `path#fp=…#line=…` form; a child appends the parent's
  /// fingerprint as `#ctx=…`.
  static func nativeID(
    fileRelativePath: String,
    rawLine: String,
    lineNumber: Int,
    contextFingerprint: String? = nil
  ) -> String {
    let base =
      "\(fileRelativePath)\(fingerprintSeparator)\(fingerprint(for: rawLine))\(lineSeparator)\(lineNumber)"
    guard let contextFingerprint else { return base }
    return base + contextSeparator + contextFingerprint
  }

  /// Parses current fingerprint IDs and the pre-fingerprint `path:line` format.
  static func parseNativeID(_ nativeID: String) -> Components? {
    if let range = nativeID.range(of: fingerprintSeparator) {
      let fileRelativePath = String(nativeID[..<range.lowerBound])
      let parts = nativeID[range.upperBound...].split(separator: "#").map(String.init)
      guard !fileRelativePath.isEmpty, let fingerprint = parts.first, !fingerprint.isEmpty else {
        return nil
      }
      var lineNumber: Int?
      var context: String?
      for part in parts.dropFirst() {
        if part.hasPrefix("line=") {
          lineNumber = Int(part.dropFirst("line=".count))
        } else if part.hasPrefix("ctx=") {
          context = String(part.dropFirst("ctx=".count))
        }
      }
      return Components(
        fileRelativePath: fileRelativePath, fingerprint: fingerprint, lineNumber: lineNumber,
        context: context)
    }

    guard let separator = nativeID.lastIndex(of: ":"),
      let lineNumber = Int(nativeID[nativeID.index(after: separator)...])
    else { return nil }
    let fileRelativePath = String(nativeID[..<separator])
    guard !fileRelativePath.isEmpty else { return nil }
    return Components(
      fileRelativePath: fileRelativePath, fingerprint: nil, lineNumber: lineNumber, context: nil)
  }

  /// The outcome of choosing one task among candidates that share a content fingerprint.
  enum CandidateSelection: Equatable {
    /// No candidate matched.
    case none
    /// The candidate at this position in the candidate list was chosen.
    case chosen(Int)
    /// Several candidates matched and the reference carried no line hint.
    case missingHint
    /// No single candidate could be chosen from the line hint.
    case ambiguous
  }

  /// A task that shares the referenced fingerprint.
  struct Candidate {
    /// The candidate's 1-based line number, or `nil` when unknown.
    let lineNumber: Int?
    /// Fingerprint of the candidate's parent task, or `nil` for a top-level task.
    let context: String?
  }

  /// Chooses among candidates sharing a fingerprint, the shared rule for every read and write that
  /// resolves a native ID.
  ///
  /// Several matches first narrow to those whose parent context equals `context`, falling back to
  /// all of them when none does. Reads then take the candidate nearest `lineHint`, ranking one with
  /// no known line last. Writes pass `requireExactHint` and accept only the candidate sitting
  /// exactly on the hint, so a shifted file fails as ambiguous rather than editing a guessed line.
  static func selectCandidate(
    _ candidates: [Candidate],
    lineHint: Int?,
    context: String?,
    requireExactHint: Bool = false
  ) -> CandidateSelection {
    guard candidates.count > 1 else { return candidates.isEmpty ? .none : .chosen(0) }
    var pool = candidates.indices.filter { candidates[$0].context == context }
    if pool.isEmpty { pool = Array(candidates.indices) }
    if pool.count == 1 { return .chosen(pool[0]) }
    guard let lineHint else { return .missingHint }
    if requireExactHint {
      let exact = pool.filter { candidates[$0].lineNumber == lineHint }
      return exact.count == 1 ? .chosen(exact[0]) : .ambiguous
    }
    let distances = pool.map { candidates[$0].lineNumber.map { abs($0 - lineHint) } ?? Int.max }
    guard let best = distances.min(), distances.filter({ $0 == best }).count == 1,
      let position = distances.firstIndex(of: best)
    else { return .ambiguous }
    return .chosen(pool[position])
  }

  /// Returns the line content without its indent and unordered or ordered checkbox marker.
  static func stripTaskMarker(from line: String) -> String {
    let body = ObsidianTaskParser.splitIndent(line).body
    for prefix in ["- [ ] ", "- [x] ", "- [X] "] where body.hasPrefix(prefix) {
      return String(body.dropFirst(prefix.count))
    }
    guard let prefixRange = ObsidianTaskParser.orderedTaskPrefixRange(in: line) else {
      return String(body)
    }
    let rest = line[prefixRange.upperBound...]
    for suffix in ["[ ] ", "[x] ", "[X] "] where rest.hasPrefix(suffix) {
      return String(rest.dropFirst(suffix.count))
    }
    return String(body)
  }

  /// Returns a stable hash for the task content after dropping its checkbox marker.
  static func fingerprint(for rawLine: String) -> String {
    stableHash(normalizedContent(from: rawLine))
  }

  private static func normalizedContent(from rawLine: String) -> String {
    stripTaskMarker(from: rawLine)
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func stableHash(_ content: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in content.utf8 {
      hash ^= UInt64(byte)
      hash &*= 0x100_0000_01b3
    }
    return String(format: "%016llx", hash)
  }
}
