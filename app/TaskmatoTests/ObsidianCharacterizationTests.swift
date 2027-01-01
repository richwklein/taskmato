//
//  ObsidianCharacterizationTests.swift
//  TaskmatoTests
//

import Foundation
import Testing

@testable import Taskmato

// MARK: - Helpers

@MainActor
private func makeVault() throws -> URL {
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

@MainActor
private func write(_ content: String, at relativePath: String, in vault: URL) throws {
  let dest = vault.appending(path: relativePath)
  let parent = dest.deletingLastPathComponent()
  try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
  try Data(content.utf8).write(to: dest, options: [])
}

@MainActor
private func read(_ relativePath: String, in vault: URL) throws -> String {
  try String(contentsOf: vault.appending(path: relativePath), encoding: .utf8)
}

@MainActor
private func makeProvider(vaultURL: URL?) -> ObsidianProvider {
  ObsidianProvider(
    store: SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!),
    vaultURL: vaultURL,
    defaultListID: nil
  )
}

/// A draft that rewrites `task` with its own parsed fields, as the edit sheet does on save.
private func unchangedDraft(for task: TaskItem) -> TaskDraft {
  TaskDraft(
    title: task.title,
    notes: task.notes ?? "",
    priority: task.priority,
    dueDate: task.dueDate,
    listID: task.list?.id,
    section: task.section
  )
}

private func parse(_ content: String) -> [TaskItem] {
  ObsidianTaskParser().parse(
    content: content,
    providerID: "obsidian",
    fileRelativePath: "tasks.md",
    vaultName: "MyVault",
    list: TaskList(id: "tasks.md", providerID: "obsidian", name: "tasks")
  ).items
}

// MARK: - Characterization

/// Pins the Obsidian provider's read/write behavior, quirks included. `characterization_` tests
/// record behavior still in place; a fix flips its test to a `regression_` test, never edits one
/// to make a refactor pass.
@Suite("Obsidian — characterization")
@MainActor
struct ObsidianCharacterizationTests {

  /// Editing a task whose notes span a blank line rewrites the whole note block, keeping the blank.
  @Test func regression_editPreservesBlankSeparatedNotes() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] A\n    n1\n\n    n2\n- [ ] B", at: "tasks.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let task = try #require((try await provider.tasks(in: nil)).first { $0.title == "A" })
    #expect(task.notes == "n1\n\nn2")

    try await provider.updateTask(task.id, draft: unchangedDraft(for: task))

    #expect(try read("tasks.md", in: vault) == "- [ ] A\n    n1\n\n    n2\n- [ ] B")
  }

  /// Deleting a task whose notes span a blank line removes every note line.
  @Test func regression_deleteRemovesBlankSeparatedNotes() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] A\n    n1\n\n    n2\n- [ ] B", at: "tasks.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let task = try #require((try await provider.tasks(in: nil)).first { $0.title == "A" })

    try await provider.deleteTask(task.id)

    #expect(try read("tasks.md", in: vault) == "- [ ] B")
  }

  /// Moving a task to a missing heading in another file throws before either file is written.
  @Test func regression_moveToMissingSectionLeavesFilesUnchanged() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("## Here\n- [ ] Move me\n- [ ] Stay", at: "a.md", in: vault)
    try write("## Other\n- [ ] Existing", at: "b.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let task = try #require((try await provider.tasks(in: nil)).first { $0.title == "Move me" })
    var draft = unchangedDraft(for: task)
    draft.listID = "b.md"
    draft.section = "Missing"

    await #expect(throws: ObsidianProviderError.self) {
      try await provider.updateTask(task.id, draft: draft)
    }

    #expect(try read("a.md", in: vault) == "## Here\n- [ ] Move me\n- [ ] Stay")
    #expect(try read("b.md", in: vault) == "## Other\n- [ ] Existing")
  }

  /// A checkbox indented two spaces under a task is a child task, not a note.
  @Test func regression_twoSpaceIndentedTaskIsChild() {
    let tasks = parse("- [ ] Parent\n  - [ ] Child")
    #expect(tasks.map(\.title) == ["Parent", "Child"])
    #expect(tasks[0].notes == nil)
    #expect(tasks[1].parentID == tasks[0].id)
    #expect(tasks[1].parentTitle == "Parent")
  }

  /// A checkbox indented one tab under a task is a child task, leaving the parent without notes.
  @Test func regression_tabIndentedTaskIsChild() {
    let tasks = parse("- [ ] Parent\n\t- [ ] Child")
    #expect(tasks.map(\.title) == ["Parent", "Child"])
    #expect(tasks[0].notes == nil)
    #expect(tasks[1].parentID == tasks[0].id)
  }

  /// A checkbox nested under a plain bullet is a top-level task labeled with the bullet text.
  @Test func regression_taskUnderPlainBulletKeepsBulletAsContext() {
    let tasks = parse("- Project X\n\t- [ ] Call vendor\n- [ ] Goal")
    #expect(tasks.map(\.title) == ["Call vendor", "Goal"])
    #expect(tasks[0].parentID == nil)
    #expect(tasks[0].parentTitle == "Project X")
    #expect(tasks[1].notes == nil)
    #expect(tasks[1].parentTitle == nil)
  }

  /// With duplicate task text and a shifted file, completion takes whichever copy now sits on the
  /// stale line hint, which can be the wrong one.
  @Test func characterization_completeNearestLineWinsForShiftedDuplicate() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] Review\n- [ ] Other\n- [ ] Review", at: "tasks.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let second = try #require((try await provider.tasks(in: nil)).last { $0.title == "Review" })

    try write(
      "- [ ] New 1\n- [ ] New 2\n- [ ] Review\n- [ ] Other\n- [ ] Review", at: "tasks.md",
      in: vault)
    try await provider.complete(second.id)

    #expect(
      try read("tasks.md", in: vault)
        == "- [ ] New 1\n- [ ] New 2\n- [x] Review\n- [ ] Other\n- [ ] Review")
  }

  /// With duplicate task text and a shifted file, deletion removes whichever copy now sits on the
  /// stale line hint, which can be the wrong one.
  @Test func characterization_deleteNearestLineWinsForShiftedDuplicate() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] Review\n- [ ] Other\n- [ ] Review", at: "tasks.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let second = try #require((try await provider.tasks(in: nil)).last { $0.title == "Review" })

    try write(
      "- [ ] New 1\n- [ ] New 2\n- [ ] Review\n- [ ] Other\n- [ ] Review", at: "tasks.md",
      in: vault)
    try await provider.deleteTask(second.id)

    #expect(
      try read("tasks.md", in: vault) == "- [ ] New 1\n- [ ] New 2\n- [ ] Other\n- [ ] Review")
  }

  /// Splitting on `"\n"` leaves a trailing `"\r"` on CRLF lines, which parsing drops from titles
  /// and notes.
  @Test func regression_crlfTitlesExcludeCarriageReturn() {
    #expect("a\r\nb".components(separatedBy: "\n") == ["a\r", "b"])

    let tasks = parse("- [ ] A\r\n    note\r\n- [ ] B\r\n")
    #expect(tasks.map(\.title) == ["A", "B"])
    #expect(tasks.first?.notes == "note")
    #expect(tasks.last?.notes == nil)
  }

  /// The edit sheet has no controls for the task's scheduled and start dates.
  @Test(arguments: ["⏰", "⏳"])
  func regression_editKeepsScheduledAndStartDates(marker: String) async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    let line = "- [ ] Plan \(marker) 2026-01-05 🛫 2026-01-04 📅 2026-01-09"
    try write(line, at: "tasks.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let task = try #require((try await provider.tasks(in: nil)).first)
    #expect(task.scheduledDate != nil)
    #expect(task.startDate != nil)

    var draft = unchangedDraft(for: task)
    try await provider.updateTask(task.id, draft: draft)

    let saved = try read("tasks.md", in: vault)
    let dates = "🛫 2026-01-04 \(marker) 2026-01-05"
    #expect(saved == "- [ ] Plan \(dates) 📅 2026-01-09")
    let edited = try #require(parse(saved).first)
    draft.title = "Revised"
    draft.dueDate = nil
    try await provider.updateTask(edited.id, draft: draft)

    #expect(try read("tasks.md", in: vault) == "- [ ] Revised \(dates)")
  }
}
