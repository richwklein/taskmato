//
//  ObsidianLineEditor.swift
//  Taskmato
//

import Foundation

/// Pure line-array edits behind ``ObsidianProvider``'s write operations: task insertion, update,
/// move, deletion, and checkbox rewriting.
///
/// Every function takes a file's lines and returns the edited lines without touching the
/// filesystem; ``ObsidianProvider`` reads and writes through ``ObsidianFileIO``.
nonisolated enum ObsidianLineEditor {

  /// The style to use for a newly written task line.
  nonisolated enum TaskLineStyle {
    /// A `- [ ] ` bullet task.
    case unordered
    /// An `N. [ ] ` numbered task with this number.
    case ordered(Int)

    /// The literal list number to emit, or `nil` for an unordered line.
    var orderedNumber: Int? {
      switch self {
      case .unordered:
        return nil
      case .ordered(let number):
        return number
      }
    }
  }

  /// A file's lines after inserting a new task, plus where the task line landed.
  nonisolated struct Insertion {
    /// The file's lines including the new task and its notes.
    let lines: [String]
    /// The exact task line written, from which the new task's identity is derived.
    let taskLine: String
    /// The 1-based line number of `taskLine`.
    let lineNumber: Int
  }

  /// How an update applies to the file the task currently lives in.
  nonisolated enum UpdateResult {
    /// The task stays in its file; the associated lines are that file's new content.
    case sameFile([String])
    /// The task moves to another file; the associated lines are the source file without it.
    case movedOut(source: [String])
  }

  // MARK: - Operations

  /// Inserts `draft` as a new task in `list`'s lines, at the end of `draft.section` or the file.
  static func insert(_ draft: TaskDraft, into lines: [String], list: String) throws -> Insertion {
    var lines = lines
    let wasEmptyFile = lines == [""]
    let index = try insertionIndex(forSection: draft.section, in: lines, list: list)
    let style = style(forInsertionAt: index, in: lines, section: draft.section)
    let (taskLine, noteLines) = formatLines(for: draft, orderedNumber: style.orderedNumber)
    lines.insert(
      contentsOf: terminated([taskLine] + noteLines, with: dominantEnding(of: lines)), at: index)
    if wasEmptyFile { lines.removeLast() }
    return Insertion(lines: lines, taskLine: taskLine, lineNumber: index + 1)
  }

  /// Inserts a task moved in from another file or section, without the empty-file handling a
  /// fresh insertion applies.
  static func insertMoved(
    _ draft: TaskDraft,
    into lines: [String],
    list: String
  ) throws -> [String] {
    var lines = lines
    let index = try insertionIndex(forSection: draft.section, in: lines, list: list)
    let style = style(forInsertionAt: index, in: lines, section: draft.section)
    let (taskLine, noteLines) = formatLines(for: draft, orderedNumber: style.orderedNumber)
    lines.insert(
      contentsOf: terminated([taskLine] + noteLines, with: dominantEnding(of: lines)), at: index)
    return lines
  }

  /// Applies `draft` to the task identified by `identity`, rewriting it in place when its file and
  /// section are unchanged and otherwise removing it for reinsertion.
  ///
  /// A move within the file is completed here; a move to another file returns the source lines
  /// and leaves the destination insertion to ``insertMoved(_:into:list:)``.
  static func update(
    _ identity: ObsidianTaskIdentity.Components,
    in lines: [String],
    draft: TaskDraft,
    ref nativeID: String,
    targetList: String
  ) throws -> UpdateResult {
    var lines = lines
    let (taskIndex, noteEndIndex) = try lineRange(for: identity, in: lines, ref: nativeID)
    let currentSection = section(ofLineAt: taskIndex, in: lines)
    let isSameFile = targetList == identity.fileRelativePath

    if isSameFile, draft.section == currentSection {
      let style = style(forTaskLine: lines[taskIndex])
      let (taskLine, noteLines) = formatLines(for: draft, orderedNumber: style.orderedNumber)
      lines.replaceSubrange(
        taskIndex..<noteEndIndex,
        with: terminated([taskLine] + noteLines, with: ending(of: lines[taskIndex])))
      return .sameFile(lines)
    }

    lines.removeSubrange(taskIndex..<noteEndIndex)
    guard isSameFile else { return .movedOut(source: lines) }
    return .sameFile(try insertMoved(draft, into: lines, list: targetList))
  }

  /// Removes the task identified by `identity`, including its trailing indented note lines.
  static func delete(
    _ identity: ObsidianTaskIdentity.Components,
    from lines: [String],
    ref nativeID: String
  ) throws -> [String] {
    var lines = lines
    let (taskIndex, noteEndIndex) = try lineRange(for: identity, in: lines, ref: nativeID)
    lines.removeSubrange(taskIndex..<noteEndIndex)
    return lines
  }

  /// Swaps the checkbox of the task identified by `identity` from `fromCheckbox` (or
  /// `fallbackFrom`) to `toCheckbox`, leaving every other line untouched.
  static func rewriteCheckbox(
    in lines: [String],
    identity: ObsidianTaskIdentity.Components,
    from fromCheckbox: String,
    to toCheckbox: String,
    fallbackFrom: String? = nil,
    ref nativeID: String
  ) throws -> [String] {
    let matches = lines.enumerated().compactMap { index, line -> (Int, String)? in
      if let fingerprint = identity.fingerprint {
        guard ObsidianTaskIdentity.fingerprint(for: line) == fingerprint else { return nil }
      } else {
        guard identity.lineNumber == index + 1 else { return nil }
      }
      guard
        let rewritten = rewriteLine(line, from: fromCheckbox, to: toCheckbox)
          ?? fallbackFrom.flatMap({ rewriteLine(line, from: $0, to: toCheckbox) })
      else { return nil }
      return (index, rewritten)
    }
    let (index, rewritten) = matches[
      try selectPosition(
        among: matches.map { $0.0 + 1 }, lineHint: identity.lineNumber, ref: nativeID)
    ]
    var lines = lines
    lines[index] = rewritten
    return lines
  }

  // MARK: - Line formatting

  /// Appends `ending` (`"\r"` or empty) to each of `lines`.
  private static func terminated(_ lines: [String], with ending: String) -> [String] {
    ending.isEmpty ? lines : lines.map { $0 + ending }
  }

  /// Returns `"\r"` when most of a file's newline-terminated lines are CRLF, otherwise empty.
  private static func dominantEnding(of lines: [String]) -> String {
    let terminatedLines = lines.dropLast()
    let crlfCount = terminatedLines.filter { $0.hasSuffix("\r") }.count
    return crlfCount * 2 > terminatedLines.count ? "\r" : ""
  }

  /// Returns `"\r"` when `line` came from a CRLF line, otherwise empty.
  private static func ending(of line: String) -> String {
    line.hasSuffix("\r") ? "\r" : ""
  }

  /// Swaps the checkbox in `line` from `fromCheckbox` to `toCheckbox`, handling both
  /// unordered (`- [checkbox] `) and ordered (`N. [checkbox] `) list formats.
  /// Returns the rewritten line, or `nil` if no matching checkbox was found.
  private static func rewriteLine(
    _ line: String,
    from fromCheckbox: String,
    to toCheckbox: String
  ) -> String? {
    let unordered = "- [\(fromCheckbox)] "
    if line.hasPrefix(unordered) {
      return "- [\(toCheckbox)] " + line.dropFirst(unordered.count)
    }
    var idx = line.startIndex
    while idx < line.endIndex, line[idx].isNumber {
      idx = line.index(after: idx)
    }
    guard idx > line.startIndex else { return nil }
    let numPart = String(line[..<idx])
    let remainder = String(line[idx...])
    let orderedSuffix = ". [\(fromCheckbox)] "
    guard remainder.hasPrefix(orderedSuffix) else { return nil }
    return numPart + ". [\(toCheckbox)] " + remainder.dropFirst(orderedSuffix.count)
  }

  /// Builds the task line and note lines for `draft` via ``ObsidianTaskLineFormatter``.
  private static func formatLines(for draft: TaskDraft, orderedNumber: Int?) -> (
    taskLine: String, noteLines: [String]
  ) {
    let formatter = ObsidianTaskLineFormatter()
    let taskLine = formatter.formatLine(
      title: draft.title,
      orderedNumber: orderedNumber,
      priority: draft.priority,
      dueDate: draft.dueDate
    )
    return (taskLine, formatter.formatNoteLines(draft.notes))
  }

  /// Returns the style for a new task inserted at `insertionIndex`.
  ///
  /// New tasks use the nearest preceding recognized task within the destination section, or the
  /// nearest preceding recognized task anywhere in the file when `section` is `nil`.
  private static func style(
    forInsertionAt insertionIndex: Int,
    in lines: [String],
    section: String?
  ) -> TaskLineStyle {
    var lineIndex = insertionIndex - 1
    while lineIndex >= 0 {
      let line = lines[lineIndex]
      if ObsidianTaskParser.isIncompleteTask(line) || ObsidianTaskParser.isCompletedTask(line) {
        return style(forInsertedTaskLine: line)
      }
      if section != nil {
        if ObsidianTaskParser.h1(line) != nil || ObsidianTaskParser.subheading(line) != nil {
          break
        }
      }
      lineIndex -= 1
    }
    return .unordered
  }

  /// Returns the style for rewriting `line` in place.
  ///
  /// In-place edits preserve the exact list style and number already present on the line.
  private static func style(forTaskLine line: String) -> TaskLineStyle {
    guard ObsidianTaskParser.isOrderedTask(line) else { return .unordered }
    guard let orderedNumber = ObsidianTaskParser.orderedTaskNumber(line) else {
      return .ordered(1)
    }
    return .ordered(orderedNumber)
  }

  /// Returns the style for a new line following `line`, advancing ordered numbering when needed.
  private static func style(forInsertedTaskLine line: String) -> TaskLineStyle {
    guard ObsidianTaskParser.isOrderedTask(line) else { return .unordered }
    guard let orderedNumber = ObsidianTaskParser.orderedTaskNumber(line) else {
      return .ordered(1)
    }
    return .ordered(orderedNumber == Int.max ? 1 : orderedNumber + 1)
  }

  // MARK: - Line ranges

  /// Resolves the task line identified by `identity` in `lines`, and returns its index plus the
  /// end of its ``ObsidianTaskParser/TaskBlock``, the same range the parser reads as its notes.
  ///
  /// Matches by content fingerprint rather than trusting the persisted line number as ground
  /// truth — the file may have gained or lost lines elsewhere since `ref` was captured. Legacy
  /// refs from before the fingerprint scheme (no `fingerprint` component) fall back to matching
  /// by line number alone.
  private static func lineRange(
    for identity: ObsidianTaskIdentity.Components,
    in lines: [String],
    ref nativeID: String
  ) throws -> (taskIndex: Int, noteEndIndex: Int) {
    let candidates = lines.indices.filter { index in
      guard
        ObsidianTaskParser.isIncompleteTask(lines[index])
          || ObsidianTaskParser.isCompletedTask(lines[index])
      else { return false }
      if let fingerprint = identity.fingerprint {
        return ObsidianTaskIdentity.fingerprint(for: lines[index]) == fingerprint
      }
      return identity.lineNumber == index + 1
    }
    let taskIndex = candidates[
      try selectPosition(
        among: candidates.map { $0 + 1 }, lineHint: identity.lineNumber, ref: nativeID)
    ]
    return (taskIndex, ObsidianTaskParser.blockEnd(afterTaskAt: taskIndex, in: lines))
  }

  /// Returns the position in `lineNumbers` that sits exactly on `lineHint`, via
  /// ``ObsidianTaskIdentity/selectCandidate(lineNumbers:lineHint:requireExactHint:)``, throwing
  /// when none matches or the choice is ambiguous.
  private static func selectPosition(
    among lineNumbers: [Int],
    lineHint: Int?,
    ref nativeID: String
  ) throws -> Int {
    let selection = ObsidianTaskIdentity.selectCandidate(
      lineNumbers: lineNumbers, lineHint: lineHint, requireExactHint: true)
    switch selection {
    case .none:
      throw ObsidianProviderError.taskNotFound(nativeID)
    case .chosen(let position):
      return position
    case .missingHint, .ambiguous:
      throw ObsidianProviderError.ambiguousTaskRef(nativeID)
    }
  }

  /// Returns the section (nearest preceding subheading) for the line at `index`, scanning
  /// backward until a heading of any level or the start of the file.
  private static func section(ofLineAt index: Int, in lines: [String]) -> String? {
    var lineIndex = index - 1
    while lineIndex >= 0 {
      if let heading = ObsidianTaskParser.subheading(lines[lineIndex]) { return heading }
      if ObsidianTaskParser.h1(lines[lineIndex]) != nil { return nil }
      lineIndex -= 1
    }
    return nil
  }

  /// Computes the insertion index for a new task line targeting `section` within `lines`.
  ///
  /// `nil` section inserts at the end of the file (before a single trailing blank line, if
  /// present). A given section inserts after the last non-blank line in that heading's block (or
  /// immediately after the heading if the block is empty), so the new task continues that
  /// section's existing list rather than landing at end of file. The first heading whose text
  /// matches `section` wins on duplicate headings, matching the parser's own read-side behavior.
  private static func insertionIndex(
    forSection section: String?,
    in lines: [String],
    list: String
  ) throws -> Int {
    guard let section else {
      return (lines.last?.isEmpty ?? false) ? max(lines.count - 1, 0) : lines.count
    }

    guard
      let headingIndex = lines.firstIndex(where: { ObsidianTaskParser.subheading($0) == section })
    else {
      throw ObsidianProviderError.sectionNotFound(list: list, section: section)
    }

    var blockEnd = lines.count
    for lineIndex in (headingIndex + 1)..<lines.count {
      let line = lines[lineIndex]
      let isHeading =
        ObsidianTaskParser.h1(line) != nil || ObsidianTaskParser.subheading(line) != nil
      if isHeading {
        blockEnd = lineIndex
        break
      }
    }

    var lastContentIndex = headingIndex
    var lineIndex = blockEnd - 1
    while lineIndex > headingIndex {
      if !ObsidianTaskParser.isBlank(lines[lineIndex]) {
        lastContentIndex = lineIndex
        break
      }
      lineIndex -= 1
    }
    return lastContentIndex + 1
  }
}
