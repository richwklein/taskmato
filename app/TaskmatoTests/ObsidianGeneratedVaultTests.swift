//
//  ObsidianGeneratedVaultTests.swift
//  TaskmatoTests
//

import Foundation
import Testing

@testable import Taskmato

// MARK: - Generator

/// A small deterministic generator, so a failing seed reproduces exactly.
nonisolated private struct SplitMix64: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var mixed = state
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }
}

/// A task the generator wrote, with the line ranges it owns according to the generator's model.
nonisolated private struct ModelTask {
  /// Index of the task line.
  let taskIndex: Int
  /// Index just past the last note line, or `taskIndex + 1` without notes.
  var blockEnd: Int
  /// Index just past the last line nested under the task.
  var subtreeEnd: Int
  let title: String
  let dates: String
  let isOpen: Bool
  var notes: String?
  /// Position in the model's task list of the nearest task ancestor.
  let parent: Int?
  /// The ancestor task's title, else the nearest plain list item's text.
  let contextTitle: String?
  var descendantCount: Int
  /// The task line's leading whitespace.
  let indent: String
}

/// A generated markdown file and the model of the tasks in it.
nonisolated private struct GeneratedVault {
  let lines: [String]
  let tasks: [ModelTask]

  var content: String { lines.joined(separator: "\n") }
}

/// Builds a model tree and renders it to lines, recording each task's ranges as it goes.
nonisolated private final class VaultBuilder {

  private struct Ancestor {
    let isTask: Bool
    let text: String
    let modelIndex: Int?
    let depth: Int
  }

  private static let titles = ["Review", "Plan week", "Call vendor", "Write notes"]
  private static let words = ["alpha", "beta", "gamma", "delta"]
  private static let units = ["\t", "  ", "    "]

  private var rng: SplitMix64
  private var lines: [String] = []
  private var tasks: [ModelTask] = []
  private var noteTextByLine: [Int: String] = [:]

  init(seed: UInt64) { rng = SplitMix64(seed: seed) }

  /// Builds a file of nested tasks and plain bullets with notes, headings, paragraphs and blank
  /// lines, in LF, CRLF or mixed line endings.
  func build() -> GeneratedVault {
    for _ in 0..<Int.random(in: 2...10, using: &rng) {
      let unit = Self.units[Int.random(in: 0..<Self.units.count, using: &rng)]
      switch Int.random(in: 0..<10, using: &rng) {
      case 0..<5:
        emitTask(depth: 0, unit: unit, ancestors: [])
      case 5:
        lines.append("## Section \(Int.random(in: 1...3, using: &rng))")
      case 6:
        lines.append("Paragraph \(word())")
      case 7:
        emitBullet(depth: 0, unit: unit, ancestors: [])
      default:
        lines.append(Bool.random(using: &rng) ? "" : "  ")
      }
    }
    if Bool.random(using: &rng) { lines.append("") }
    return GeneratedVault(lines: applyEndings(to: lines), tasks: tasks)
  }

  private func word() -> String {
    Self.words[Int.random(in: 0..<Self.words.count, using: &rng)]
  }

  private func isBlank(_ line: String) -> Bool {
    line.allSatisfy { $0 == " " || $0 == "\t" }
  }

  /// Index just past the last non-blank line in `range`, or `range.lowerBound` when all are blank.
  private func endOfContent(in range: Range<Int>) -> Int {
    range.reversed().first { !isBlank(lines[$0]) }.map { $0 + 1 } ?? range.lowerBound
  }

  private func emitChild(depth: Int, unit: String, ancestors: [Ancestor]) {
    if Int.random(in: 0..<5, using: &rng) == 0 { lines.append("") }
    if Int.random(in: 0..<10, using: &rng) < 7 {
      emitTask(depth: depth, unit: unit, ancestors: ancestors)
    } else {
      emitBullet(depth: depth, unit: unit, ancestors: ancestors)
    }
  }

  private func emitBullet(depth: Int, unit: String, ancestors: [Ancestor]) {
    let markers = ["- ", "* ", "+ ", "3. "]
    let marker = markers[Int.random(in: 0..<markers.count, using: &rng)]
    let text = "bullet \(word())"
    let index = lines.count
    lines.append(String(repeating: unit, count: depth) + marker + text)
    if let task = ancestors.last(where: \.isTask) {
      let relative = String(repeating: unit, count: depth - task.depth)
      noteTextByLine[index] = Self.dropNoteIndent(relative) + marker + text
    }
    guard depth < 3 else { return }
    let current = Ancestor(isTask: false, text: text, modelIndex: nil, depth: depth)
    for _ in 0..<Int.random(in: 1...2, using: &rng) {
      emitChild(depth: depth + 1, unit: unit, ancestors: ancestors + [current])
    }
  }

  /// The whitespace left on a note line after dropping one indent level.
  private static func dropNoteIndent(_ relative: String) -> String {
    if relative.hasPrefix("    ") { return String(relative.dropFirst(4)) }
    if relative.hasPrefix("\t") { return String(relative.dropFirst()) }
    return ""
  }

  private func emitTask(depth: Int, unit: String, ancestors: [Ancestor]) {
    let isOpen = Bool.random(using: &rng)
    let checkbox = isOpen ? "[ ]" : "[x]"
    let marker =
      Bool.random(using: &rng)
      ? "- \(checkbox) " : "\(Int.random(in: 1...9, using: &rng)). \(checkbox) "
    let title = Self.titles[Int.random(in: 0..<Self.titles.count, using: &rng)]
    let trailing = Bool.random(using: &rng) ? "  " : ""
    let indent = String(repeating: unit, count: depth)
    let taskIndex = lines.count
    // Vary the fields the editor cannot change without shifting the generator's random sequence.
    let start = taskIndex.isMultiple(of: 2) ? " 🛫 2026-01-04" : ""
    let scheduled = taskIndex.isMultiple(of: 3) ? " ⏰ 2026-01-05" : ""
    let dates = start + scheduled
    lines.append(indent + marker + title + dates + trailing)

    let parent = ancestors.last(where: \.isTask)
    let modelIndex = tasks.count
    tasks.append(
      ModelTask(
        taskIndex: taskIndex, blockEnd: taskIndex + 1, subtreeEnd: taskIndex + 1, title: title,
        dates: dates, isOpen: isOpen, notes: nil, parent: parent?.modelIndex,
        contextTitle: parent?.text ?? ancestors.last?.text, descendantCount: 0, indent: indent))

    emitNotes(indent: indent)
    if depth < 3 {
      let current = Ancestor(isTask: true, text: title, modelIndex: modelIndex, depth: depth)
      for _ in 0..<Int.random(in: 0...2, using: &rng) {
        emitChild(depth: depth + 1, unit: unit, ancestors: ancestors + [current])
      }
    }

    let firstDescendantLine =
      tasks.count > modelIndex + 1 ? tasks[modelIndex + 1].taskIndex : lines.count
    let blockEnd = endOfContent(in: (taskIndex + 1)..<firstDescendantLine)
    let notes = ((taskIndex + 1)..<blockEnd)
      .map { noteTextByLine[$0] ?? "" }
      .joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    tasks[modelIndex].blockEnd = blockEnd
    tasks[modelIndex].subtreeEnd = endOfContent(in: (taskIndex + 1)..<lines.count)
    tasks[modelIndex].notes = notes.isEmpty ? nil : notes
    tasks[modelIndex].descendantCount = tasks.count - modelIndex - 1
  }

  private func emitNotes(indent: String) {
    for _ in 0..<Int.random(in: 0...3, using: &rng) {
      switch Int.random(in: 0..<4, using: &rng) {
      case 0:
        lines.append("")
      case 1:
        for text in ["```", "let x = 1", "```"] {
          noteTextByLine[lines.count] = text
          lines.append(indent + "    " + text)
        }
      default:
        let text = "note \(word())"
        noteTextByLine[lines.count] = text
        lines.append(indent + "    " + text)
      }
    }
  }

  /// Terminates every line but the last with `"\r"` (CRLF), none (LF), or a random mix.
  private func applyEndings(to lines: [String]) -> [String] {
    let mode = Int.random(in: 0..<3, using: &rng)
    guard mode != 0 else { return lines }
    return lines.enumerated().map { index, line in
      guard index < lines.count - 1 else { return line }
      let isCRLF = mode == 1 || Bool.random(using: &rng)
      return isCRLF ? line + "\r" : line
    }
  }
}

nonisolated private enum VaultGenerator {
  static func make(seed: UInt64) -> GeneratedVault { VaultBuilder(seed: seed).build() }
}

// MARK: - Helpers

nonisolated private let fileName = "tasks.md"

nonisolated private func parseOpen(_ lines: [String], file: String = fileName) -> [TaskItem] {
  ObsidianTaskParser().parse(
    content: lines.joined(separator: "\n"), providerID: "obsidian", fileRelativePath: file,
    vaultName: "Vault", list: TaskList(id: file, providerID: "obsidian", name: "")
  ).items
}

nonisolated private func parseCompleted(_ lines: [String]) -> [TaskItem] {
  ObsidianTaskParser().parseCompleted(
    content: lines.joined(separator: "\n"), providerID: "obsidian", fileRelativePath: fileName,
    vaultName: "Vault", list: TaskList(id: fileName, providerID: "obsidian", name: "")
  ).entries
}

nonisolated private func lineNumber(of item: TaskItem) -> Int? {
  ObsidianTaskIdentity.parseNativeID(item.id.nativeID)?.lineNumber
}

/// The parsed item and identity for the model task at `task.taskIndex`.
nonisolated private func parsedItem(
  for task: ModelTask,
  in lines: [String]
) throws -> (item: TaskItem, identity: ObsidianTaskIdentity.Components) {
  let candidates = task.isOpen ? parseOpen(lines) : parseCompleted(lines)
  let item = try #require(candidates.first { lineNumber(of: $0) == task.taskIndex + 1 })
  let identity = try #require(ObsidianTaskIdentity.parseNativeID(item.id.nativeID))
  return (item, identity)
}

nonisolated private func draft(
  from item: TaskItem,
  title: String,
  list: String,
  section: String?
) -> TaskDraft {
  var draft = TaskDraft()
  draft.title = title
  draft.notes = item.notes ?? ""
  draft.listID = list
  draft.section = section
  return draft
}

// MARK: - Invariants

/// Property tests over generated files: every write changes exactly the lines the generator's
/// model says it owns, and the parser reads back exactly the model's tasks.
@Suite("Obsidian — generated vault invariants", .serialized)
nonisolated struct ObsidianGeneratedVaultTests {

  @Test(arguments: 0..<500)
  func parserMatchesModel(seed: Int) throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    let open = parseOpen(vault.lines)
    let done = parseCompleted(vault.lines)
    let expectedOpen = vault.tasks.filter(\.isOpen)
    let expectedDone = vault.tasks.filter { !$0.isOpen }
    let context = "\(vault.content.debugDescription)"

    #expect(open.map(\.title) == expectedOpen.map(\.title), "\(context)")
    #expect(open.map(\.notes) == expectedOpen.map(\.notes), "\(context)")
    #expect(open.map(lineNumber) == expectedOpen.map { $0.taskIndex + 1 }, "\(context)")
    #expect(done.map(\.title) == expectedDone.map(\.title), "\(context)")
    #expect(done.map(\.notes) == expectedDone.map(\.notes), "\(context)")

    let byLine = Dictionary(
      uniqueKeysWithValues: (open + done).compactMap { item in
        lineNumber(of: item).map { ($0, item) }
      })
    for task in vault.tasks {
      let item = try #require(byLine[task.taskIndex + 1], "\(context)")
      #expect(item.parentTitle == task.contextTitle, "\(context) task \(task.taskIndex)")
      #expect(item.descendantCount == task.descendantCount, "\(context) task \(task.taskIndex)")
      let expectedParent = task.parent.map { vault.tasks[$0].taskIndex + 1 }
      let actualParent = item.parentID.flatMap { id in
        ObsidianTaskIdentity.parseNativeID(id.nativeID)?.lineNumber
      }
      #expect(actualParent == expectedParent, "\(context) task \(task.taskIndex)")
      if let expectedParent {
        #expect(item.parentID == byLine[expectedParent]?.id, "\(context) task \(task.taskIndex)")
      }
    }
  }

  @Test(arguments: 0..<500)
  func completeAndReopenChangeOnlyTheCheckbox(seed: Int) throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    for task in vault.tasks {
      let (_, identity) = try parsedItem(for: task, in: vault.lines)
      let output = try ObsidianLineEditor.rewriteCheckbox(
        in: vault.lines, identity: identity,
        from: task.isOpen ? " " : "x", to: task.isOpen ? "x" : " ",
        fallbackFrom: task.isOpen ? nil : "X", ref: "ref")

      var expected = vault.lines
      let line = expected[task.taskIndex]
      let checkbox = try #require(line.range(of: task.isOpen ? "[ ]" : "[x]"))
      expected[task.taskIndex] = line.replacingCharacters(
        in: checkbox, with: task.isOpen ? "[x]" : "[ ]")
      #expect(output == expected, "\(vault.content.debugDescription) task \(task.taskIndex)")
    }
  }

  @Test(arguments: 0..<500)
  func deleteRemovesExactlyTheModelSubtree(seed: Int) throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    for task in vault.tasks {
      let (_, identity) = try parsedItem(for: task, in: vault.lines)
      let output = try ObsidianLineEditor.delete(identity, from: vault.lines, ref: "ref")

      var expected = vault.lines
      expected.removeSubrange(task.taskIndex..<task.subtreeEnd)
      #expect(output == expected, "\(vault.content.debugDescription) task \(task.taskIndex)")
    }
  }

  @Test(arguments: 0..<500)
  func editReplacesOnlyTheModelOwnBlock(seed: Int) throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    for task in vault.tasks where task.isOpen {
      let (item, identity) = try parsedItem(for: task, in: vault.lines)
      let result = try ObsidianLineEditor.update(
        identity, in: vault.lines,
        draft: draft(from: item, title: "Edited", list: fileName, section: item.section),
        ref: "ref", targetList: fileName)
      guard case .sameFile(let output) = result else {
        Issue.record("Edit in place moved the task")
        continue
      }

      let context = "\(vault.content.debugDescription) task \(task.taskIndex)"
      let suffixCount = vault.lines.count - task.blockEnd
      #expect(
        Array(output.prefix(task.taskIndex)) == Array(vault.lines.prefix(task.taskIndex)),
        "\(context)")
      #expect(
        Array(output.suffix(suffixCount)) == Array(vault.lines.suffix(suffixCount)), "\(context)")
      #expect(output[task.taskIndex].hasPrefix(task.indent), "\(context)")
      let edited = parseOpen(output).first { lineNumber(of: $0) == task.taskIndex + 1 }
      #expect(edited?.title == "Edited", "\(context)")
      #expect(edited?.startDate == item.startDate, "\(context)")
      #expect(edited?.scheduledDate == item.scheduledDate, "\(context)")
      #expect(edited?.notes == task.notes, "\(context)")
      #expect(edited?.descendantCount == task.descendantCount, "\(context)")
    }
  }

  @Test(arguments: 0..<500)
  func moveToAnotherFileTransfersTheModelSubtree(seed: Int) throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    let destination = ["## Target", "- [ ] Existing", ""]
    for task in vault.tasks where task.isOpen {
      let (item, identity) = try parsedItem(for: task, in: vault.lines)
      let moved = draft(from: item, title: item.title, list: "dest.md", section: "Target")
      let result = try ObsidianLineEditor.update(
        identity, in: vault.lines, draft: moved, ref: "ref", targetList: "dest.md")
      guard case .movedOut(let source, let carried) = result else {
        Issue.record("Move to another file stayed in place")
        continue
      }
      let output = try ObsidianLineEditor.insertMoved(
        moved, into: destination, list: "dest.md", carrying: carried)

      let context = "\(vault.content.debugDescription) task \(task.taskIndex)"
      var expectedSource = vault.lines
      expectedSource.removeSubrange(task.taskIndex..<task.subtreeEnd)
      #expect(source == expectedSource, "\(context)")

      let noteLines = (task.notes?.components(separatedBy: "\n") ?? []).map {
        $0.isEmpty ? "" : "    " + $0
      }
      let rebased = vault.lines[task.blockEnd..<task.subtreeEnd].map { line -> String in
        let isBlank = line.allSatisfy { $0 == " " || $0 == "\t" || $0 == "\r" }
        return !isBlank && line.hasPrefix(task.indent)
          ? String(line.dropFirst(task.indent.count)) : line
      }
      let expected =
        ["## Target", "- [ ] Existing", "- [ ] \(task.title)\(task.dates)"] + noteLines + rebased
        + [""]
      #expect(output == expected, "\(context)")

      let arrived = parseOpen(output, file: "dest.md").first { $0.title == task.title }
      #expect(arrived?.notes == task.notes, "\(context)")
      #expect(arrived?.descendantCount == task.descendantCount, "\(context)")
    }
  }

  @Test(arguments: 0..<500)
  func addInsertsOnlyNewLinesAtTheEnd(seed: Int) throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    var newTask = TaskDraft()
    newTask.title = "New task"
    newTask.notes = "first\n\nsecond"
    let insertion = try ObsidianLineEditor.insert(newTask, into: vault.lines, list: fileName)

    let index = vault.lines.last?.isEmpty == true ? vault.lines.count - 1 : vault.lines.count
    let added = insertion.lines.count - vault.lines.count
    let context = vault.content.debugDescription
    #expect(insertion.lineNumber == index + 1, "\(context)")
    #expect(Array(insertion.lines.prefix(index)) == Array(vault.lines.prefix(index)), "\(context)")
    #expect(
      Array(insertion.lines.dropFirst(index + added)) == Array(vault.lines.dropFirst(index)),
      "\(context)")
    let inserted = parseOpen(insertion.lines).first { lineNumber(of: $0) == index + 1 }
    #expect(inserted?.title == "New task", "\(context)")
    #expect(inserted?.notes == "first\n\nsecond", "\(context)")
    #expect(inserted?.parentID == nil, "\(context)")
    #expect(
      parseOpen(insertion.lines).count == vault.tasks.filter(\.isOpen).count + 1, "\(context)")
  }

  @Test(arguments: 0..<500)
  func addChildInsertsOnlyNewLinesAtTheModelSubtreeEnd(seed: Int) throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    var child = TaskDraft()
    child.title = "New child"
    child.notes = "note"
    let oldOpen = parseOpen(vault.lines).compactMap { item in
      lineNumber(of: item).map { ($0, item.title) }
    }
    for task in vault.tasks {
      let (item, identity) = try parsedItem(for: task, in: vault.lines)
      let insertion = try ObsidianLineEditor.insertChild(
        child, under: identity, ref: "ref", into: vault.lines)

      let context = "\(vault.content.debugDescription) task \(task.taskIndex)"
      let end = task.subtreeEnd
      let output = insertion.lines
      #expect(output.count == vault.lines.count + 2, "\(context)")
      #expect(Array(output.prefix(end)) == Array(vault.lines.prefix(end)), "\(context)")
      #expect(
        Array(output.dropFirst(end + 2)) == Array(vault.lines.dropFirst(end)), "\(context)")
      let childLine = output[end].replacingOccurrences(of: "\r", with: "")
      let noteLine = output[end + 1].replacingOccurrences(of: "\r", with: "")
      #expect(childLine.hasPrefix(task.indent), "\(context)")
      #expect(childLine.dropFirst(task.indent.count).first?.isWhitespace == true, "\(context)")
      #expect(noteLine.hasSuffix("    note"), "\(context)")
      #expect(insertion.lineNumber == end + 1, "\(context)")

      let reparsed = parseOpen(output)
      let added = try #require(reparsed.first { $0.title == "New child" }, "\(context)")
      #expect(added.parentID == item.id, "\(context)")
      #expect(added.notes == "note", "\(context)")
      #expect(added.id.nativeID.contains("#line=\(end + 1)#"), "\(context)")
      let shifted = oldOpen.map { ($0.0 > end ? $0.0 + 2 : $0.0, $0.1) }
      let others = reparsed.filter { $0.title != "New child" }.compactMap { item in
        lineNumber(of: item).map { ($0, item.title) }
      }
      #expect(others.map(\.0) == shifted.map(\.0), "\(context)")
      #expect(others.map(\.1) == shifted.map(\.1), "\(context)")
    }
  }
}

// MARK: - Through the provider

/// Runs a handful of generated files through the real provider and filesystem, covering what the
/// pure editor never sees: snapshots, coordinated replacement, and line splitting on disk.
@Suite("Obsidian — generated vaults on disk")
@MainActor
struct ObsidianGeneratedVaultOnDiskTests {

  @Test(arguments: 0..<10)
  func completeAndDeleteOnDiskMatchTheModel(seed: Int) async throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fileURL = directory.appending(path: fileName)
    let provider = ObsidianProvider(
      store: SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!),
      vaultURL: directory
    )

    for task in vault.tasks where task.isOpen {
      let context = "\(vault.content.debugDescription) task \(task.taskIndex)"
      try Data(vault.content.utf8).write(to: fileURL, options: [])
      let (item, _) = try parsedItem(for: task, in: vault.lines)
      try await provider.complete(item.id)
      var completed = vault.lines
      completed[task.taskIndex] = completed[task.taskIndex].replacingOccurrences(
        of: "[ ]", with: "[x]", options: [], range: completed[task.taskIndex].range(of: "[ ]"))
      #expect(
        try String(contentsOf: fileURL, encoding: .utf8) == completed.joined(separator: "\n"),
        "\(context)")

      try Data(vault.content.utf8).write(to: fileURL, options: [])
      try await provider.deleteTask(item.id)
      var deleted = vault.lines
      deleted.removeSubrange(task.taskIndex..<task.subtreeEnd)
      #expect(
        try String(contentsOf: fileURL, encoding: .utf8) == deleted.joined(separator: "\n"),
        "\(context)")
    }
  }
}
