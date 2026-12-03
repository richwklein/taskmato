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

/// A task the generator wrote, with the line range it owns according to the generator's model.
private struct ModelTask {
  /// Index of the task line.
  let taskIndex: Int
  /// Index just past the last note line, or `taskIndex + 1` without notes.
  let blockEnd: Int
  let title: String
  let isOpen: Bool
  let notes: String?
}

/// A generated markdown file and the model of the tasks in it.
private struct GeneratedVault {
  let lines: [String]
  let tasks: [ModelTask]

  var content: String { lines.joined(separator: "\n") }
}

private enum VaultGenerator {

  private static let titles = ["Review", "Plan week", "Call vendor", "Write notes"]
  private static let words = ["alpha", "beta", "gamma", "delta"]

  /// Builds a file of top-level tasks with notes, headings, paragraphs, bullets and blank lines,
  /// in LF, CRLF or mixed line endings.
  static func make(seed: UInt64) -> GeneratedVault {
    var rng = SplitMix64(seed: seed)
    var lines: [String] = []
    var tasks: [ModelTask] = []

    for _ in 0..<Int.random(in: 2...10, using: &rng) {
      switch Int.random(in: 0..<10, using: &rng) {
      case 0..<5:
        tasks.append(appendTask(to: &lines, using: &rng))
      case 5:
        lines.append("## Section \(Int.random(in: 1...3, using: &rng))")
      case 6:
        lines.append("Paragraph \(words[Int.random(in: 0..<words.count, using: &rng)])")
      case 7:
        lines.append("- plain bullet")
      default:
        lines.append(Bool.random(using: &rng) ? "" : "  ")
      }
    }
    if Bool.random(using: &rng) { lines.append("") }

    return GeneratedVault(lines: applyEndings(to: lines, using: &rng), tasks: tasks)
  }

  private static func appendTask(
    to lines: inout [String],
    using rng: inout SplitMix64
  ) -> ModelTask {
    let isOpen = Bool.random(using: &rng)
    let checkbox = isOpen ? "[ ]" : "[x]"
    let marker =
      Bool.random(using: &rng)
      ? "- \(checkbox) " : "\(Int.random(in: 1...9, using: &rng)). \(checkbox) "
    let title = titles[Int.random(in: 0..<titles.count, using: &rng)]
    let trailing = Bool.random(using: &rng) ? "  " : ""
    let taskIndex = lines.count
    lines.append(marker + title + trailing)

    let indent = Bool.random(using: &rng) ? "\t" : "    "
    var noteTexts: [String] = []
    var blockEnd = taskIndex + 1
    for _ in 0..<Int.random(in: 0...3, using: &rng) {
      switch Int.random(in: 0..<4, using: &rng) {
      case 0:
        lines.append("")
        noteTexts.append("")
      case 1:
        lines.append(contentsOf: [indent + "```", indent + "let x = 1", indent + "```"])
        noteTexts.append(contentsOf: ["```", "let x = 1", "```"])
        blockEnd = lines.count
      default:
        let text = "note \(words[Int.random(in: 0..<words.count, using: &rng)])"
        lines.append(indent + text)
        noteTexts.append(text)
        blockEnd = lines.count
      }
    }
    let notesInBlock = noteTexts.prefix(blockEnd - taskIndex - 1)
    let notes = notesInBlock.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return ModelTask(
      taskIndex: taskIndex, blockEnd: blockEnd, title: title, isOpen: isOpen,
      notes: notes.isEmpty ? nil : notes)
  }

  /// Terminates every line but the last with `"\r"` (CRLF), none (LF), or a random mix.
  private static func applyEndings(to lines: [String], using rng: inout SplitMix64) -> [String] {
    let mode = Int.random(in: 0..<3, using: &rng)
    guard mode != 0 else { return lines }
    return lines.enumerated().map { index, line in
      guard index < lines.count - 1 else { return line }
      let isCRLF = mode == 1 || Bool.random(using: &rng)
      return isCRLF ? line + "\r" : line
    }
  }
}

// MARK: - Helpers

private let fileName = "tasks.md"

private func parseOpen(_ lines: [String], file: String = fileName) -> [TaskItem] {
  ObsidianTaskParser().parse(
    content: lines.joined(separator: "\n"), providerID: "obsidian", fileRelativePath: file,
    vaultName: "Vault", list: TaskList(id: file, providerID: "obsidian", name: "")
  ).items
}

private func parseCompleted(_ lines: [String]) -> [TaskItem] {
  ObsidianTaskParser().parseCompleted(
    content: lines.joined(separator: "\n"), providerID: "obsidian", fileRelativePath: fileName,
    vaultName: "Vault", list: TaskList(id: fileName, providerID: "obsidian", name: "")
  ).entries
}

private func lineNumber(of item: TaskItem) -> Int? {
  ObsidianTaskIdentity.parseNativeID(item.id.nativeID)?.lineNumber
}

/// The parsed item and identity for the model task at `task.taskIndex`.
private func parsedItem(
  for task: ModelTask,
  in lines: [String]
) throws -> (item: TaskItem, identity: ObsidianTaskIdentity.Components) {
  let candidates = task.isOpen ? parseOpen(lines) : parseCompleted(lines)
  let item = try #require(candidates.first { lineNumber(of: $0) == task.taskIndex + 1 })
  let identity = try #require(ObsidianTaskIdentity.parseNativeID(item.id.nativeID))
  return (item, identity)
}

private func draft(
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
@Suite("Obsidian — generated vault invariants")
struct ObsidianGeneratedVaultTests {

  @Test(arguments: 0..<500)
  func parserMatchesModel(seed: Int) {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    let open = parseOpen(vault.lines)
    let done = parseCompleted(vault.lines)
    let expectedOpen = vault.tasks.filter(\.isOpen)
    let expectedDone = vault.tasks.filter { !$0.isOpen }

    #expect(open.map(\.title) == expectedOpen.map(\.title), "\(vault.content.debugDescription)")
    #expect(open.map(\.notes) == expectedOpen.map(\.notes), "\(vault.content.debugDescription)")
    #expect(open.map(lineNumber) == expectedOpen.map { $0.taskIndex + 1 })
    #expect(done.map(\.title) == expectedDone.map(\.title), "\(vault.content.debugDescription)")
    #expect(done.map(\.notes) == expectedDone.map(\.notes), "\(vault.content.debugDescription)")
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
  func deleteRemovesExactlyTheModelBlock(seed: Int) throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    for task in vault.tasks {
      let (_, identity) = try parsedItem(for: task, in: vault.lines)
      let output = try ObsidianLineEditor.delete(identity, from: vault.lines, ref: "ref")

      var expected = vault.lines
      expected.removeSubrange(task.taskIndex..<task.blockEnd)
      #expect(output == expected, "\(vault.content.debugDescription) task \(task.taskIndex)")
    }
  }

  @Test(arguments: 0..<500)
  func editReplacesOnlyTheModelBlock(seed: Int) throws {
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
      let edited = parseOpen(output).first { lineNumber(of: $0) == task.taskIndex + 1 }
      #expect(edited?.title == "Edited", "\(context)")
      #expect(edited?.notes == task.notes, "\(context)")
    }
  }

  @Test(arguments: 0..<500)
  func moveToAnotherFileTransfersOnlyTheModelBlock(seed: Int) throws {
    let vault = VaultGenerator.make(seed: UInt64(seed))
    let destination = ["## Target", "- [ ] Existing", ""]
    for task in vault.tasks where task.isOpen {
      let (item, identity) = try parsedItem(for: task, in: vault.lines)
      let moved = draft(from: item, title: item.title, list: "dest.md", section: "Target")
      let result = try ObsidianLineEditor.update(
        identity, in: vault.lines, draft: moved, ref: "ref", targetList: "dest.md")
      guard case .movedOut(let source) = result else {
        Issue.record("Move to another file stayed in place")
        continue
      }
      let output = try ObsidianLineEditor.insertMoved(moved, into: destination, list: "dest.md")

      let context = "\(vault.content.debugDescription) task \(task.taskIndex)"
      var expectedSource = vault.lines
      expectedSource.removeSubrange(task.taskIndex..<task.blockEnd)
      #expect(source == expectedSource, "\(context)")
      #expect(Array(output.prefix(2)) == Array(destination.prefix(2)), "\(context)")
      #expect(output.last?.isEmpty == true, "\(context)")
      let arrived = parseOpen(output, file: "dest.md").first { $0.title == task.title }
      #expect(arrived?.notes == task.notes, "\(context)")
      #expect(arrived?.section == "Target", "\(context)")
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
    #expect(
      parseOpen(insertion.lines).count == vault.tasks.filter(\.isOpen).count + 1, "\(context)")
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
      deleted.removeSubrange(task.taskIndex..<task.blockEnd)
      #expect(
        try String(contentsOf: fileURL, encoding: .utf8) == deleted.joined(separator: "\n"),
        "\(context)")
    }
  }
}
