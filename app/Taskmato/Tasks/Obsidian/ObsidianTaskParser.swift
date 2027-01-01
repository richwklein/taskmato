//
//  ObsidianTaskParser.swift
//  Taskmato
//

import Foundation

/// Parses the obsidian-tasks plugin format from raw markdown text into ``TaskItem`` values.
///
/// All file I/O is the caller's responsibility — this type accepts a plain `String` and
/// returns parsed tasks, making it straightforward to unit-test without a filesystem.
nonisolated struct ObsidianTaskParser: Sendable {

  /// Time zone the date-only emoji values resolve against, so `📅 2026-10-03` lands on that
  /// zone's midnight rather than UTC's.
  var timeZone: TimeZone = Calendar.current.timeZone

  // MARK: - Public interface

  /// The result of parsing a single markdown file for incomplete tasks.
  nonisolated struct ParseResult {
    /// Incomplete tasks found in the file, in source order.
    let items: [TaskItem]
    /// Text of the first H1 heading in the file, if any — used to name the ``TaskList``.
    let listName: String?
  }

  /// The result of parsing a single markdown file for completed tasks.
  nonisolated struct CompletedParseResult {
    /// Completed tasks, each with `completedAt` set from the `✅ YYYY-MM-DD` emoji when present.
    let entries: [TaskItem]
    /// Text of the first H1 heading in the file, if any — used to name the ``TaskList``.
    let listName: String?
  }

  /// Parses all incomplete tasks from `content`.
  ///
  /// - Parameters:
  ///   - content: The full text of a markdown file.
  ///   - providerID: The ``TaskProvider`` identifier used to build ``TaskRef`` values.
  ///   - fileRelativePath: Vault-relative path used to build stable ``TaskRef`` native IDs
  ///     and the Obsidian deep-link URL.
  ///   - vaultName: Obsidian vault name used in `obsidian://open` deep links.
  ///   - list: The ``TaskList`` this file maps to; passed through to each emitted ``TaskItem``.
  /// - Returns: Parsed tasks and the optional H1-derived list name.
  func parse(
    content: String,
    providerID: ProviderID,
    fileRelativePath: String,
    vaultName: String,
    list: TaskList
  ) -> ParseResult {
    let context = FileContext(
      providerID: providerID,
      fileRelativePath: fileRelativePath,
      vaultName: vaultName,
      list: list
    )
    let (raw, listName) = collectEntries(from: content, isTarget: Self.isIncompleteTask)
    let items = raw.map { buildTaskItem(entry: $0, context: context) }
    return ParseResult(items: items, listName: listName)
  }

  /// Parses all completed (`- [x]` / `- [X]`) tasks from `content`.
  ///
  /// Each ``TaskItem`` in the result has `completedAt` set from the `✅ YYYY-MM-DD` emoji
  /// when present, or `nil` when the date is absent.
  func parseCompleted(
    content: String,
    providerID: ProviderID,
    fileRelativePath: String,
    vaultName: String,
    list: TaskList
  ) -> CompletedParseResult {
    let context = FileContext(
      providerID: providerID,
      fileRelativePath: fileRelativePath,
      vaultName: vaultName,
      list: list
    )
    let (raw, listName) = collectEntries(from: content, isTarget: Self.isCompletedTask)
    let entries = raw.map { buildCompletedEntry(entry: $0, context: context) }
    return CompletedParseResult(entries: entries, listName: listName)
  }

  // MARK: - State machine

  /// Raw task line collected by the state machine before field extraction.
  nonisolated private struct RawEntry {
    let rawLine: String
    let lineNumber: Int
    let section: String?
    let notes: String?
    let parent: RawParent?
    let contextTitle: String?
    let descendantCount: Int
  }

  /// The enclosing task of a collected entry, kept as its raw line so its ID can be rebuilt.
  nonisolated private struct RawParent {
    let rawLine: String
    let lineNumber: Int
    let contextFingerprint: String?
  }

  /// Walks `content` line by line and collects task lines that pass `isTarget`, with each task's
  /// notes and parent taken from its ``TaskBlock`` so reads and writes agree on the hierarchy.
  private func collectEntries(
    from content: String,
    isTarget: (String) -> Bool
  ) -> (entries: [RawEntry], listName: String?) {
    let lines = content.components(separatedBy: "\n").map(Self.droppingCarriageReturn)
    let blocks = Dictionary(
      uniqueKeysWithValues: Self.blockLayout(lines).map { ($0.taskIndex, $0) })
    var collected: [RawEntry] = []
    var listName: String?
    var currentSection: String?

    for (offset, line) in lines.enumerated() {
      if let heading = Self.h1(line) {
        if listName == nil { listName = heading }
      } else if let heading = Self.subheading(line) {
        currentSection = heading
      } else if isTarget(line), let block = blocks[offset] {
        let notes = Self.notes(for: block, in: lines)
        collected.append(
          RawEntry(
            rawLine: line,
            lineNumber: offset + 1,
            section: currentSection,
            notes: notes.isEmpty ? nil : notes,
            parent: block.parentIndex.map { parentIndex in
              RawParent(
                rawLine: lines[parentIndex],
                lineNumber: parentIndex + 1,
                contextFingerprint: blocks[parentIndex]?.parentIndex.map {
                  ObsidianTaskIdentity.fingerprint(for: lines[$0])
                }
              )
            },
            contextTitle: block.contextTitle,
            descendantCount: block.descendantCount
          )
        )
      }
    }

    return (collected, listName)
  }

  /// Returns the notes text for `block`: its own-block lines after the task line, de-indented.
  private static func notes(for block: TaskBlock, in lines: [String]) -> String {
    let taskIndent = String(splitIndent(lines[block.taskIndex]).indent)
    return lines[(block.taskIndex + 1)..<block.ownBlockEnd]
      .map { isBlank($0) ? "" : dropNoteIndent($0, taskIndent: taskIndent) }
      .joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Drops the task's own indent and then one indent level from a note line.
  private static func dropNoteIndent(_ line: String, taskIndent: String) -> String {
    var rest = Substring(line)
    if !taskIndent.isEmpty, rest.hasPrefix(taskIndent) { rest = rest.dropFirst(taskIndent.count) }
    if rest.hasPrefix("    ") { return String(rest.dropFirst(4)) }
    if rest.hasPrefix("\t") { return String(rest.dropFirst()) }
    return String(splitIndent(String(rest)).body)
  }

  /// Returns `true` if `line` is an H1 or subheading.
  static func isHeading(_ line: String) -> Bool {
    h1(line) != nil || subheading(line) != nil
  }

  /// Returns `true` if `line` holds only whitespace, including a CRLF file's trailing `"\r"`.
  static func isBlank(_ line: String) -> Bool {
    line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// Returns `line` without the trailing `"\r"` a CRLF file leaves after splitting on `"\n"`.
  static func droppingCarriageReturn(_ line: String) -> String {
    line.hasSuffix("\r") ? String(line.dropLast()) : line
  }

  /// Splits `line` into its leading spaces and tabs and the rest.
  static func splitIndent(_ line: String) -> (indent: Substring, body: Substring) {
    let bodyStart = line.firstIndex { $0 != " " && $0 != "\t" } ?? line.endIndex
    return (line[..<bodyStart], line[bodyStart...])
  }

  /// Returns the column width of `indent`, counting a tab as four columns.
  static func indentWidth(_ indent: Substring) -> Int {
    indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
  }

  /// Returns the text of a plain or ordered list item body with its marker removed, or `nil`
  /// when `body` is not a list item.
  static func listItemText(_ body: Substring) -> String? {
    for marker in ["- ", "* ", "+ "] where body.hasPrefix(marker) {
      return String(body.dropFirst(marker.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let prefix = orderedPrefixRange(in: body) else { return nil }
    return String(body[prefix.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  // MARK: - Line classification

  /// Returns the heading text of `line` if it is an H1 (`# `) markdown heading, or `nil`.
  ///
  /// Shared with ``ObsidianProvider``'s write-side section-block boundary detection.
  static func h1(_ line: String) -> String? {
    guard line.hasPrefix("# ") else { return nil }
    return String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Returns the heading text of `line` if it is a `##`–`######` markdown subheading, or `nil`.
  ///
  /// Shared with ``ObsidianProvider``'s write-side section matching so both read and write use
  /// the exact same heading-classification rule.
  static func subheading(_ line: String) -> String? {
    guard
      line.hasPrefix("## ") || line.hasPrefix("### ") || line.hasPrefix("#### ")
        || line.hasPrefix("##### ") || line.hasPrefix("###### ")
    else { return nil }
    if let spaceIdx = line.firstIndex(of: " ") {
      return String(line[line.index(after: spaceIdx)...]).trimmingCharacters(
        in: .whitespacesAndNewlines)
    }
    return nil
  }

  /// Returns `true` if `line` is an incomplete task list item (`- [ ] ` or `N. [ ] `), at any
  /// indent.
  ///
  /// Shared with ``ObsidianProvider``'s write-side task-line lookup so both read and write agree
  /// on what counts as a task line.
  static func isIncompleteTask(_ line: String) -> Bool {
    let body = splitIndent(line).body
    return body.hasPrefix("- [ ] ") || matchesOrderedItem(body, bracket: "[ ]")
  }

  /// Returns `true` if `line` is a completed task list item (`- [x] `/`- [X] ` or `N. [x/X] `),
  /// at any indent.
  static func isCompletedTask(_ line: String) -> Bool {
    let body = splitIndent(line).body
    return body.hasPrefix("- [x] ") || body.hasPrefix("- [X] ")
      || matchesOrderedItem(body, bracket: "[x]")
      || matchesOrderedItem(body, bracket: "[X]")
  }

  /// Returns `true` if `line` is an ordered task list item (`N. [ ] `, `N. [x] `, or `N. [X] `).
  ///
  /// Shared with ``ObsidianProvider``'s write-side style detection so both read and write agree
  /// on what counts as an ordered task line.
  static func isOrderedTask(_ line: String) -> Bool {
    orderedTaskPrefixRange(in: line) != nil
  }

  /// Returns the numeric prefix for an ordered task list item, or `nil` when `line` is unordered.
  ///
  /// Shared with ``ObsidianProvider``'s write-side style preservation so both read and write use
  /// the same ordered-number extraction.
  static func orderedTaskNumber(_ line: String) -> Int? {
    guard let numberRange = orderedNumberRange(in: splitIndent(line).body) else { return nil }
    return Int(line[numberRange])
  }

  /// Returns `true` when `body` is an ordered list item (`1. <bracket> `) with the given bracket
  /// content.
  private static func matchesOrderedItem(_ body: Substring, bracket: String) -> Bool {
    guard let prefixRange = orderedPrefixRange(in: body) else { return false }
    return body[prefixRange.upperBound...].hasPrefix("\(bracket) ")
  }

  /// Returns the range covering the numeric portion of an ordered-list prefix.
  private static func orderedNumberRange(in body: Substring) -> Range<String.Index>? {
    var idx = body.startIndex
    while idx < body.endIndex, body[idx].isNumber {
      idx = body.index(after: idx)
    }
    guard idx > body.startIndex, idx < body.endIndex, body[idx] == "." else { return nil }
    let spaceIndex = body.index(after: idx)
    guard spaceIndex < body.endIndex, body[spaceIndex] == " " else { return nil }
    return body.startIndex..<idx
  }

  /// Returns the range covering the ordered-list prefix (`N. `) at the start of `body`.
  private static func orderedPrefixRange(in body: Substring) -> Range<String.Index>? {
    guard let numberRange = orderedNumberRange(in: body) else { return nil }
    let spaceIndex = body.index(after: numberRange.upperBound)
    return body.startIndex..<body.index(after: spaceIndex)
  }

  /// Returns the range covering the ordered-list prefix (`N. `) after `line`'s indent.
  static func orderedTaskPrefixRange(in line: String) -> Range<String.Index>? {
    orderedPrefixRange(in: splitIndent(line).body)
  }

  // MARK: - Task construction

  /// File-level context shared across all tasks parsed from a single file.
  nonisolated private struct FileContext {
    let providerID: ProviderID
    let fileRelativePath: String
    let vaultName: String
    let list: TaskList
  }

  private func buildTaskItem(entry: RawEntry, context: FileContext) -> TaskItem {
    var text = ObsidianTaskIdentity.stripTaskMarker(from: entry.rawLine)

    let priority = Self.extractPriority(from: &text)
    let dueDate = extractDate(emoji: "📅", from: &text)
    let schedule = extractSchedule(from: &text)
    let title = text.trimmingCharacters(in: .whitespaces)

    return TaskItem(
      id: taskRef(for: entry, context: context),
      title: title,
      notes: entry.notes,
      format: .markdown,
      priority: priority,
      dueDate: dueDate,
      scheduledDate: schedule.scheduledDate,
      startDate: schedule.startDate,
      list: context.list,
      section: entry.section,
      sourceURL: obsidianURL(vaultName: context.vaultName, filePath: context.fileRelativePath),
      createdAt: nil,
      parentID: parentRef(for: entry, context: context),
      parentTitle: entry.contextTitle,
      descendantCount: entry.descendantCount
    )
  }

  /// Builds a ``TaskItem`` from a completed task line, setting `completedAt` from the `✅` emoji.
  private func buildCompletedEntry(entry: RawEntry, context: FileContext) -> TaskItem {
    var text = ObsidianTaskIdentity.stripTaskMarker(from: entry.rawLine)

    let completedAt = extractDate(emoji: "✅", from: &text)
    let priority = Self.extractPriority(from: &text)
    let dueDate = extractDate(emoji: "📅", from: &text)
    let schedule = extractSchedule(from: &text)
    let title = text.trimmingCharacters(in: .whitespaces)

    return TaskItem(
      id: taskRef(for: entry, context: context),
      title: title,
      notes: entry.notes,
      format: .markdown,
      priority: priority,
      dueDate: dueDate,
      scheduledDate: schedule.scheduledDate,
      startDate: schedule.startDate,
      list: context.list,
      section: entry.section,
      sourceURL: obsidianURL(vaultName: context.vaultName, filePath: context.fileRelativePath),
      completedAt: completedAt,
      createdAt: nil,
      parentID: parentRef(for: entry, context: context),
      parentTitle: entry.contextTitle,
      descendantCount: entry.descendantCount
    )
  }

  /// Builds the reference for `entry`, carrying its parent's fingerprint when it has a parent task.
  private func taskRef(for entry: RawEntry, context: FileContext) -> TaskRef {
    TaskRef(
      providerID: context.providerID,
      nativeID: ObsidianTaskIdentity.nativeID(
        fileRelativePath: context.fileRelativePath,
        rawLine: entry.rawLine,
        lineNumber: entry.lineNumber,
        contextFingerprint: entry.parent.map { ObsidianTaskIdentity.fingerprint(for: $0.rawLine) }
      )
    )
  }

  /// Builds the reference to `entry`'s parent task, or `nil` when it has none.
  private func parentRef(for entry: RawEntry, context: FileContext) -> TaskRef? {
    guard let parent = entry.parent else { return nil }
    return TaskRef(
      providerID: context.providerID,
      nativeID: ObsidianTaskIdentity.nativeID(
        fileRelativePath: context.fileRelativePath,
        rawLine: parent.rawLine,
        lineNumber: parent.lineNumber,
        contextFingerprint: parent.contextFingerprint
      )
    )
  }

  // MARK: - Field extraction

  /// Priority emoji, in match-priority order. Shared with ``ObsidianTaskLineFormatter`` so read
  /// and write use the exact same emoji↔priority mapping.
  nonisolated static let priorityEmojis: [(String, TaskPriority)] = [
    ("🔺", .highest),
    ("⏫", .high),
    ("🔼", .medium),
    ("🔽", .low),
    ("⏬", .lowest),
  ]

  /// Removes the first matching priority emoji from `text` and returns the mapped priority.
  private static func extractPriority(from text: inout String) -> TaskPriority {
    for (emoji, priority) in Self.priorityEmojis {
      if let range = text.range(of: emoji) {
        text.removeSubrange(range)
        return priority
      }
    }
    return .none
  }

  /// Removes `emoji YYYY-MM-DD` from `text` and returns the date string, or `nil` if absent.
  private static func extractDateString(emoji: String, from text: inout String) -> String? {
    let pattern = "\(emoji) (\\d{4}-\\d{2}-\\d{2})"
    guard let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
      let dateRange = Range(match.range(at: 1), in: text),
      let fullRange = Range(match.range, in: text)
    else { return nil }

    let dateString = String(text[dateRange])
    text.removeSubrange(fullRange)
    return dateString
  }

  /// Returns the title of a task line, parsed exactly as the item builders do.
  static func parsedTitle(ofTaskLine rawLine: String) -> String {
    var text = ObsidianTaskIdentity.stripTaskMarker(from: droppingCarriageReturn(rawLine))
    if isCompletedTask(rawLine) { _ = extractDateString(emoji: "✅", from: &text) }
    _ = extractPriority(from: &text)
    _ = extractDateString(emoji: "📅", from: &text)
    _ = ObsidianTaskParser().extractSchedule(from: &text)
    return text.trimmingCharacters(in: .whitespaces)
  }

  /// The dates the edit sheet does not expose, including the vault's choice of scheduled marker.
  nonisolated struct Schedule {
    let startDate: Date?
    let scheduledDate: Date?
    let scheduledMarker: String
  }

  /// Removes the start and scheduled fields from a task line for parsing or rewriting.
  func extractSchedule(from text: inout String) -> Schedule {
    let scheduled = extractDate(emoji: "⏰", from: &text)
    let hourglass = scheduled == nil ? extractDate(emoji: "⏳", from: &text) : nil
    return Schedule(
      startDate: extractDate(emoji: "🛫", from: &text),
      scheduledDate: scheduled ?? hourglass,
      scheduledMarker: hourglass == nil ? "⏰" : "⏳")
  }

  /// Removes `emoji YYYY-MM-DD` from `text` and returns the parsed `Date`, or `nil` if absent/malformed.
  private func extractDate(emoji: String, from text: inout String) -> Date? {
    guard let dateString = Self.extractDateString(emoji: emoji, from: &text) else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    formatter.timeZone = timeZone
    return formatter.date(from: dateString)
  }

  private func obsidianURL(vaultName: String, filePath: String) -> URL? {
    // Strip .md extension per Obsidian convention
    let file =
      filePath.hasSuffix(".md") ? String(filePath.dropLast(3)) : filePath
    var components = URLComponents()
    components.scheme = "obsidian"
    components.host = "open"
    components.queryItems = [
      URLQueryItem(name: "vault", value: vaultName),
      URLQueryItem(name: "file", value: file),
    ]
    return components.url
  }
}
