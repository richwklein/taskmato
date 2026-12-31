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
    /// The content fingerprint of the parent task line a child was nested under, else `nil`.
    var parentFingerprint: String?
  }

  /// Content that moves with a task but is not part of the editable draft.
  nonisolated struct Move {
    let schedule: ObsidianTaskParser.Schedule
    let descendants: [String]
  }

  /// How an update applies to the file the task currently lives in.
  nonisolated enum UpdateResult {
    /// The task stays in its file; the associated lines are that file's new content.
    case sameFile([String])
    /// The task moves to another file; `source` is the file without the task's subtree, and
    /// `carrying` holds its schedule and rebased descendant lines.
    case movedOut(source: [String], carrying: Move)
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

  /// Inserts `draft` as the last child of the task identified by `identity`, after that task's
  /// last descendant or note line.
  ///
  /// The child is indented one unit deeper than its parent. The unit is the extra indent of the
  /// shallowest list item already under the parent, else the parent's own step from its
  /// enclosing task (or from column 0), else a tab. Ordered direct children continue their
  /// numbering; otherwise the child is an unordered task.
  static func insertChild(
    _ draft: TaskDraft,
    under identity: ObsidianTaskIdentity.Components,
    ref nativeID: String,
    into lines: [String]
  ) throws -> Insertion {
    var lines = lines
    let parent = try lineRange(for: identity, in: lines, ref: nativeID)
    let blocks = ObsidianTaskParser.blockLayout(lines)
    let descendants = (parent.taskIndex + 1)..<parent.subtreeEnd
    var enclosingIndent = ""
    if let enclosing = blocks.first(where: { $0.taskIndex == parent.taskIndex })?.parentIndex {
      enclosingIndent = String(ObsidianTaskParser.splitIndent(lines[enclosing]).indent)
    }
    let childIndent = ObsidianTaskParser.shallowestListIndent(in: descendants, of: lines)
    let unit: String =
      extraIndent(childIndent, beyond: parent.indent)
      ?? extraIndent(parent.indent, beyond: enclosingIndent) ?? "\t"
    var childStyle = TaskLineStyle.unordered
    if let lastChild = blocks.last(where: { $0.parentIndex == parent.taskIndex }) {
      childStyle = style(forInsertedTaskLine: lines[lastChild.taskIndex])
    }
    let (taskLine, noteLines) = formatLines(
      for: draft, orderedNumber: childStyle.orderedNumber, indent: parent.indent + unit)
    lines.insert(
      contentsOf: terminated([taskLine] + noteLines, with: dominantEnding(of: lines)),
      at: parent.subtreeEnd)
    return Insertion(
      lines: lines, taskLine: taskLine, lineNumber: parent.subtreeEnd + 1,
      parentFingerprint: ObsidianTaskIdentity.fingerprint(for: lines[parent.taskIndex]))
  }

  /// Inserts a task moved in from another file or section, followed by its rebased descendant
  /// lines, without the empty-file handling a fresh insertion applies.
  static func insertMoved(
    _ draft: TaskDraft,
    into lines: [String],
    list: String,
    carrying move: Move
  ) throws -> [String] {
    var lines = lines
    let index = try insertionIndex(forSection: draft.section, in: lines, list: list)
    let style = style(forInsertionAt: index, in: lines, section: draft.section)
    let (taskLine, noteLines) = formatLines(
      for: draft, orderedNumber: style.orderedNumber, schedule: move.schedule)
    lines.insert(
      contentsOf: terminated([taskLine] + noteLines, with: dominantEnding(of: lines))
        + move.descendants,
      at: index)
    return lines
  }

  /// Applies `draft` to the task identified by `identity`, rewriting it in place when its file and
  /// section are unchanged and otherwise removing it for reinsertion.
  ///
  /// A move within the file is completed here; a move to another file returns the source lines
  /// and leaves the destination insertion to ``insertMoved(_:into:list:carrying:)``.
  static func update(
    _ identity: ObsidianTaskIdentity.Components,
    in lines: [String],
    draft: TaskDraft,
    ref nativeID: String,
    targetList: String
  ) throws -> UpdateResult {
    var lines = lines
    let target = try lineRange(for: identity, in: lines, ref: nativeID)
    let taskIndex = target.taskIndex
    var original = lines[taskIndex]
    let schedule = ObsidianTaskParser().extractSchedule(from: &original)
    let currentSection = section(ofLineAt: taskIndex, in: lines)
    let isSameFile = targetList == identity.fileRelativePath

    if isSameFile, draft.section == currentSection {
      let style = style(forTaskLine: lines[taskIndex])
      let (taskLine, noteLines) = formatLines(
        for: draft, orderedNumber: style.orderedNumber, indent: target.indent, schedule: schedule)
      lines.replaceSubrange(
        taskIndex..<target.ownBlockEnd,
        with: terminated([taskLine] + noteLines, with: ending(of: lines[taskIndex])))
      return .sameFile(lines)
    }

    let descendants = lines[target.ownBlockEnd..<target.subtreeEnd].map {
      rebased($0, byRemoving: target.width)
    }
    lines.removeSubrange(taskIndex..<target.subtreeEnd)
    let move = Move(schedule: schedule, descendants: descendants)
    guard isSameFile else { return .movedOut(source: lines, carrying: move) }
    return .sameFile(try insertMoved(draft, into: lines, list: targetList, carrying: move))
  }

  /// Removes the task identified by `identity`, including its notes and every nested descendant.
  static func delete(
    _ identity: ObsidianTaskIdentity.Components,
    from lines: [String],
    ref nativeID: String
  ) throws -> [String] {
    var lines = lines
    let target = try lineRange(for: identity, in: lines, ref: nativeID)
    lines.removeSubrange(target.taskIndex..<target.subtreeEnd)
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
    let blocks = ObsidianTaskParser.blockLayout(lines)
    typealias Match = (block: ObsidianTaskParser.TaskBlock, line: String)
    let matches = blocks.compactMap { block -> Match? in
      let line = lines[block.taskIndex]
      if let fingerprint = identity.fingerprint {
        guard ObsidianTaskIdentity.fingerprint(for: line) == fingerprint else { return nil }
      } else {
        guard identity.lineNumber == block.taskIndex + 1 else { return nil }
      }
      guard
        let rewritten = rewriteLine(line, from: fromCheckbox, to: toCheckbox)
          ?? fallbackFrom.flatMap({ rewriteLine(line, from: $0, to: toCheckbox) })
      else { return nil }
      return (block, rewritten)
    }
    let position = try selectPosition(
      among: matches.map { candidate(for: $0.block, in: lines) }, identity: identity,
      ref: nativeID)
    var lines = lines
    lines[matches[position].block.taskIndex] = matches[position].line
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
  /// unordered (`- [checkbox] `) and ordered (`N. [checkbox] `) list formats at any indent.
  /// Returns the rewritten line, or `nil` if no matching checkbox was found.
  private static func rewriteLine(
    _ line: String,
    from fromCheckbox: String,
    to toCheckbox: String
  ) -> String? {
    let (indent, body) = ObsidianTaskParser.splitIndent(line)
    let unordered = "- [\(fromCheckbox)] "
    if body.hasPrefix(unordered) {
      return String(indent) + "- [\(toCheckbox)] " + String(body.dropFirst(unordered.count))
    }
    var idx = body.startIndex
    while idx < body.endIndex, body[idx].isNumber {
      idx = body.index(after: idx)
    }
    guard idx > body.startIndex else { return nil }
    let numPart = body[..<idx]
    let remainder = body[idx...]
    let orderedSuffix = ". [\(fromCheckbox)] "
    guard remainder.hasPrefix(orderedSuffix) else { return nil }
    return String(indent) + numPart + ". [\(toCheckbox)] "
      + String(remainder.dropFirst(orderedSuffix.count))
  }

  /// Removes up to `width` columns of leading whitespace from a non-blank `line`.
  private static func rebased(_ line: String, byRemoving width: Int) -> String {
    guard !ObsidianTaskParser.isBlank(line) else { return line }
    var removed = 0
    var index = line.startIndex
    while index < line.endIndex, removed < width {
      let step: Int
      switch line[index] {
      case " ": step = 1
      case "\t": step = 4
      default: return String(line[index...])
      }
      removed += step
      index = line.index(after: index)
    }
    return String(line[index...])
  }

  /// Returns the style for a new task inserted at `insertionIndex`.
  ///
  /// New tasks use the nearest preceding top-level task within the destination section, or the
  /// nearest one anywhere in the file when `section` is `nil`.
  private static func style(
    forInsertionAt insertionIndex: Int,
    in lines: [String],
    section: String?
  ) -> TaskLineStyle {
    var lineIndex = insertionIndex - 1
    while lineIndex >= 0 {
      let line = lines[lineIndex]
      let isTopLevelTask =
        ObsidianTaskParser.splitIndent(line).indent.isEmpty
        && (ObsidianTaskParser.isIncompleteTask(line) || ObsidianTaskParser.isCompletedTask(line))
      if isTopLevelTask { return style(forInsertedTaskLine: line) }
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

  /// A resolved task's line extents and indent.
  private struct LineTarget {
    let taskIndex: Int
    let ownBlockEnd: Int
    let subtreeEnd: Int
    let indent: String
    let width: Int
  }

  /// Resolves the task line identified by `identity` in `lines`, with the extents of its
  /// ``ObsidianTaskParser/TaskBlock``, the same ranges the parser reads.
  ///
  /// Matches by content fingerprint rather than trusting the persisted line number as ground
  /// truth — the file may have gained or lost lines elsewhere since `ref` was captured. Legacy
  /// refs from before the fingerprint scheme (no `fingerprint` component) fall back to matching
  /// by line number alone.
  private static func lineRange(
    for identity: ObsidianTaskIdentity.Components,
    in lines: [String],
    ref nativeID: String
  ) throws -> LineTarget {
    let candidates = ObsidianTaskParser.blockLayout(lines).filter { block in
      if let fingerprint = identity.fingerprint {
        return ObsidianTaskIdentity.fingerprint(for: lines[block.taskIndex]) == fingerprint
      }
      return identity.lineNumber == block.taskIndex + 1
    }
    let block = candidates[
      try selectPosition(
        among: candidates.map { candidate(for: $0, in: lines) }, identity: identity,
        ref: nativeID)
    ]
    return LineTarget(
      taskIndex: block.taskIndex,
      ownBlockEnd: block.ownBlockEnd,
      subtreeEnd: block.subtreeEnd,
      indent: String(ObsidianTaskParser.splitIndent(lines[block.taskIndex]).indent),
      width: block.indent
    )
  }

  /// Returns `block` as a selection candidate, with its parent task's fingerprint as context.
  private static func candidate(
    for block: ObsidianTaskParser.TaskBlock,
    in lines: [String]
  ) -> ObsidianTaskIdentity.Candidate {
    ObsidianTaskIdentity.Candidate(
      lineNumber: block.taskIndex + 1,
      context: block.parentIndex.map { ObsidianTaskIdentity.fingerprint(for: lines[$0]) })
  }

  /// Returns the position in `candidates` that sits exactly on the ref's line hint within its
  /// parent context, via ``ObsidianTaskIdentity/selectCandidate(_:lineHint:context:requireExactHint:)``,
  /// throwing when none matches or the choice is ambiguous.
  private static func selectPosition(
    among candidates: [ObsidianTaskIdentity.Candidate],
    identity: ObsidianTaskIdentity.Components,
    ref nativeID: String
  ) throws -> Int {
    let selection = ObsidianTaskIdentity.selectCandidate(
      candidates, lineHint: identity.lineNumber, context: identity.context,
      requireExactHint: true)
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

/// Returns the whitespace `indent` adds beyond `base`, or `nil` when it adds none or does not
/// extend `base`.
nonisolated private func extraIndent(_ indent: String?, beyond base: String) -> String? {
  guard let indent, indent.hasPrefix(base), indent.count > base.count else { return nil }
  return String(indent.dropFirst(base.count))
}

/// Builds the task line and note lines for `draft` via ``ObsidianTaskLineFormatter``.
nonisolated private func formatLines(
  for draft: TaskDraft,
  orderedNumber: Int?,
  indent: String = "",
  schedule: ObsidianTaskParser.Schedule? = nil
) -> (taskLine: String, noteLines: [String]) {
  let formatter = ObsidianTaskLineFormatter()
  let taskLine = formatter.formatLine(
    title: draft.title,
    orderedNumber: orderedNumber,
    priority: draft.priority,
    startDate: schedule?.startDate,
    scheduledDate: schedule?.scheduledDate,
    scheduledMarker: schedule?.scheduledMarker ?? "⏰",
    dueDate: draft.dueDate,
    indent: indent
  )
  return (taskLine, formatter.formatNoteLines(draft.notes, indent: indent))
}
