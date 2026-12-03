//
//  ObsidianSubtaskTests.swift
//  TaskmatoTests
//

import Foundation
import Testing

@testable import Taskmato

// MARK: - Helpers

private func parseOpen(_ content: String) -> [TaskItem] {
  ObsidianTaskParser().parse(
    content: content, providerID: "obsidian", fileRelativePath: "tasks.md",
    vaultName: "Vault", list: TaskList(id: "tasks.md", providerID: "obsidian", name: "")
  ).items
}

private func parseDone(_ content: String) -> [TaskItem] {
  ObsidianTaskParser().parseCompleted(
    content: content, providerID: "obsidian", fileRelativePath: "tasks.md",
    vaultName: "Vault", list: TaskList(id: "tasks.md", providerID: "obsidian", name: "")
  ).entries
}

@MainActor
private func makeVault(files: [String: String]) throws -> URL {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  for (name, content) in files { try Data(content.utf8).write(to: dir.appending(path: name)) }
  return dir
}

@MainActor
private func makeProvider(vaultURL: URL) -> ObsidianProvider {
  ObsidianProvider(
    store: SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!),
    vaultURL: vaultURL)
}

@MainActor
private func read(_ name: String, in vault: URL) throws -> String {
  try String(contentsOf: vault.appending(path: name), encoding: .utf8)
}

@MainActor
private func overwrite(_ content: String, _ name: String, in vault: URL) throws {
  try Data(content.utf8).write(to: vault.appending(path: name))
}

private func draft(
  _ title: String, notes: String = "", list: String? = nil, section: String? = nil
) -> TaskDraft {
  var draft = TaskDraft()
  draft.title = title
  draft.notes = notes
  draft.listID = list
  draft.section = section
  return draft
}

// MARK: - Parser

@Suite("Obsidian subtasks — parser")
struct ObsidianSubtaskParserTests {

  @Test(arguments: ["\t", "  ", "    "])
  func indentedChildIsTaskWithParent(unit: String) {
    let tasks = parseOpen("- [ ] Parent\n\(unit)- [ ] Child")
    #expect(tasks.map(\.title) == ["Parent", "Child"])
    #expect(tasks[0].notes == nil)
    #expect(tasks[0].parentID == nil)
    #expect(tasks[1].parentID == tasks[0].id)
    #expect(tasks[1].parentTitle == "Parent")
  }

  @Test func threeLevelsChainParents() {
    let tasks = parseOpen("- [ ] A\n\t- [ ] B\n\t\t- [ ] C")
    #expect(tasks[1].parentID == tasks[0].id)
    #expect(tasks[2].parentID == tasks[1].id)
    #expect(tasks[2].parentTitle == "B")
  }

  @Test func blankSeparatedChildrenStayChildren() {
    let tasks = parseOpen("- [ ] A\n\n\t- [ ] B\n\n\t- [ ] C")
    #expect(tasks[1].parentID == tasks[0].id)
    #expect(tasks[2].parentID == tasks[0].id)
    #expect(tasks[0].descendantCount == 2)
  }

  @Test func headingResetsParent() {
    let tasks = parseOpen("- [ ] A\n## H\n\t- [ ] B")
    #expect(tasks[1].parentID == nil)
    #expect(tasks[1].parentTitle == nil)
  }

  @Test func plainBulletIsContextOnly() {
    let tasks = parseOpen("- Project X\n\t- [ ] Call vendor\n- [ ] Goal")
    #expect(tasks[0].parentID == nil)
    #expect(tasks[0].parentTitle == "Project X")
    #expect(tasks[1].parentTitle == nil)
  }

  @Test func grandchildUnderBulletUnderTaskPointsAtTask() {
    let tasks = parseOpen("- [ ] Goal\n\t- Bullet\n\t\t- [ ] Leaf")
    #expect(tasks[1].parentID == tasks[0].id)
    #expect(tasks[1].parentTitle == "Goal")
    #expect(tasks[0].notes == "- Bullet")
  }

  @Test func descendantCountCoversEveryDepthAndBothStates() {
    let tasks = parseOpen("- [ ] A\n\t- [ ] B\n\t\t- [x] C\n\t- [x] D\n- [ ] E\n    note")
    #expect(tasks.map(\.descendantCount) == [3, 1, 0])
  }

  @Test func notesStopAtFirstChildAndChildKeepsOwn() {
    let tasks = parseOpen("- [ ] A\n    a note\n\t- [ ] B\n\t    b note")
    #expect(tasks[0].notes == "a note")
    #expect(tasks[1].notes == "b note")
  }

  @Test func completedChildUnderOpenParentCarriesParent() {
    let content = "- [ ] Parent\n\t- [x] Done child"
    let open = parseOpen(content)
    let done = parseDone(content)
    #expect(done[0].parentID == open[0].id)
    #expect(open[0].descendantCount == 1)
  }

  @Test func openChildUnderCompletedParentIsParsed() {
    let content = "- [x] Parent\n\t- [ ] Open child"
    let open = parseOpen(content)
    #expect(open.map(\.title) == ["Open child"])
    #expect(open[0].parentID == parseDone(content)[0].id)
  }

  @Test func indentedLineFingerprintMatchesUnindented() {
    #expect(
      ObsidianTaskIdentity.fingerprint(for: "\t- [ ] Same")
        == ObsidianTaskIdentity.fingerprint(for: "- [ ] Same"))
    #expect(
      ObsidianTaskIdentity.fingerprint(for: "  2. [x] Same")
        == ObsidianTaskIdentity.fingerprint(for: "2. [x] Same"))
  }

  @Test func contextRoundTripsAndTopLevelIDsAreUnchanged() throws {
    let tasks = parseOpen("- [ ] Top\n- [ ] Parent\n\t- [ ] Child")
    let top = tasks[0].id.nativeID
    #expect(top == "tasks.md#fp=\(ObsidianTaskIdentity.fingerprint(for: "- [ ] Top"))#line=1")
    let child = try #require(ObsidianTaskIdentity.parseNativeID(tasks[2].id.nativeID))
    #expect(child.context == ObsidianTaskIdentity.fingerprint(for: "- [ ] Parent"))
    #expect(child.lineNumber == 3)
    #expect(ObsidianTaskIdentity.parseNativeID(top)?.context == nil)
    #expect(ObsidianTaskIdentity.parseNativeID("tasks.md:3")?.lineNumber == 3)
  }

  @Test func ownBlockEqualsSubtreeWhenNoDescendantTasks() {
    let lines = "- [ ] A\n    note\n\n    more\n- [ ] B\n\t- Bullet\n\t\t- sub\n".components(
      separatedBy: "\n")
    for block in ObsidianTaskParser.blockLayout(lines) {
      #expect(block.descendantCount == 0)
      #expect(block.ownBlockEnd == block.subtreeEnd)
    }
  }
}

// MARK: - Selection and writes

@Suite("Obsidian subtasks — selection and writes")
@MainActor
struct ObsidianSubtaskWriteTests {

  @Test func duplicateChildrenUnderDifferentParentsResolveAfterShift() async throws {
    let content = "- [ ] P1\n\t- [ ] Review inbox\n- [ ] P2\n\t- [ ] Review inbox"
    let vault = try makeVault(files: ["tasks.md": content])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let second = try #require(
      try await provider.tasks(in: nil).last { $0.title == "Review inbox" })
    let shifted = "- [ ] n1\n- [ ] n2\n- [ ] n3\n- [ ] n4\n" + content
    try overwrite(shifted, "tasks.md", in: vault)

    try await provider.complete(second.id)
    #expect(
      try read("tasks.md", in: vault)
        == "- [ ] n1\n- [ ] n2\n- [ ] n3\n- [ ] n4\n- [ ] P1\n\t- [ ] Review inbox\n- [ ] P2\n\t- [x] Review inbox"
    )

    try overwrite(shifted, "tasks.md", in: vault)
    try await provider.deleteTask(second.id)
    #expect(
      try read("tasks.md", in: vault)
        == "- [ ] n1\n- [ ] n2\n- [ ] n3\n- [ ] n4\n- [ ] P1\n\t- [ ] Review inbox\n- [ ] P2")

    try overwrite(shifted, "tasks.md", in: vault)
    let resolved = provider.resolve(second.id, among: try await provider.tasks(in: nil))
    #expect(resolved?.parentTitle == "P2")
  }

  @Test func sameTextParentsAndChildrenWithStaleHintThrowAndLeaveFileUnchanged() async throws {
    let content = "- [ ] P\n\t- [ ] C\n- [ ] P\n\t- [ ] C"
    let vault = try makeVault(files: ["tasks.md": content])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let second = try #require(try await provider.tasks(in: nil).last { $0.title == "C" })
    let shifted = "- [ ] new\n" + content
    try overwrite(shifted, "tasks.md", in: vault)

    await #expect(throws: ObsidianProviderError.self) { try await provider.complete(second.id) }
    await #expect(throws: ObsidianProviderError.self) { try await provider.deleteTask(second.id) }
    #expect(try read("tasks.md", in: vault) == shifted)
  }

  @Test func topLevelAndChildWithSameTextWriteOnlyTheirOwnLine() async throws {
    let content = "- [ ] Review inbox\n- [ ] P\n\t- [ ] Review inbox"
    let vault = try makeVault(files: ["tasks.md": content])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let tasks = try await provider.tasks(in: nil)
    let top = try #require(tasks.first { $0.title == "Review inbox" && $0.parentID == nil })
    let child = try #require(tasks.first { $0.title == "Review inbox" && $0.parentID != nil })
    let shifted = "- [ ] a\n- [ ] b\n" + content
    try overwrite(shifted, "tasks.md", in: vault)

    try await provider.complete(top.id)
    #expect(
      try read("tasks.md", in: vault)
        == "- [ ] a\n- [ ] b\n- [x] Review inbox\n- [ ] P\n\t- [ ] Review inbox")
    try overwrite(shifted, "tasks.md", in: vault)
    try await provider.complete(child.id)
    #expect(
      try read("tasks.md", in: vault)
        == "- [ ] a\n- [ ] b\n- [ ] Review inbox\n- [ ] P\n\t- [x] Review inbox")
  }

  @Test func uniqueChildMovedUnderAnotherParentStillResolves() async throws {
    let vault = try makeVault(files: ["tasks.md": "- [ ] A\n\t- [ ] Kid\n- [ ] B"])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let kid = try #require(try await provider.tasks(in: nil).first { $0.title == "Kid" })
    try overwrite("- [ ] A\n- [ ] B\n\t- [ ] Kid", "tasks.md", in: vault)

    try await provider.complete(kid.id)
    #expect(try read("tasks.md", in: vault) == "- [ ] A\n- [ ] B\n\t- [x] Kid")
  }

  @Test func completeAndReopenKeepIndentOfUnorderedAndOrderedSubtasks() async throws {
    let vault = try makeVault(files: ["tasks.md": "- [ ] P\n\t- [ ] Kid\n\t2. [ ] Num"])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let tasks = try await provider.tasks(in: nil)
    try await provider.complete(try #require(tasks.first { $0.title == "Kid" }).id)
    try await provider.complete(try #require(tasks.first { $0.title == "Num" }).id)
    #expect(try read("tasks.md", in: vault) == "- [ ] P\n\t- [x] Kid\n\t2. [x] Num")
    let done = try await provider.completedTasks()
    for item in done { try await provider.reopen(item.id) }
    #expect(try read("tasks.md", in: vault) == "- [ ] P\n\t- [ ] Kid\n\t2. [ ] Num")
  }

  @Test func editingSubtaskKeepsItsIndent() async throws {
    let vault = try makeVault(files: ["tasks.md": "- [ ] P\n  - [ ] Kid\n      note"])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let kid = try #require(try await provider.tasks(in: nil).first { $0.title == "Kid" })
    try await provider.updateTask(kid.id, draft: draft("Kid2", notes: "n", list: "tasks.md"))
    #expect(try read("tasks.md", in: vault) == "- [ ] P\n  - [ ] Kid2\n      n")
  }

  @Test func editingParentLeavesChildrenByteIdentical() async throws {
    let vault = try makeVault(files: [
      "tasks.md": "- [ ] P\n    old\n\n\t- [ ] Kid\n\t    kid note\n- [ ] After"
    ])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let parent = try #require(try await provider.tasks(in: nil).first { $0.title == "P" })
    try await provider.updateTask(parent.id, draft: draft("P2", notes: "new", list: "tasks.md"))
    #expect(
      try read("tasks.md", in: vault)
        == "- [ ] P2\n    new\n\n\t- [ ] Kid\n\t    kid note\n- [ ] After")
  }

  @Test func deletingParentRemovesSubtreeButKeepsFollowingBlankAndParagraph() async throws {
    let content =
      "- [ ] P\n\n\t- [ ] K1\n\t    ```\n\t    x\n\t    ```\n\n\t- [ ] K2\n\nParagraph\n- [ ] After"
    let vault = try makeVault(files: ["tasks.md": content])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let parent = try #require(try await provider.tasks(in: nil).first { $0.title == "P" })
    try await provider.deleteTask(parent.id)
    #expect(try read("tasks.md", in: vault) == "\nParagraph\n- [ ] After")
  }

  @Test func deletingChildLeavesSiblings() async throws {
    let vault = try makeVault(files: ["tasks.md": "- [ ] P\n\t- [ ] A\n\t- [ ] B\n\t- [ ] C"])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let second = try #require(try await provider.tasks(in: nil).first { $0.title == "B" })
    try await provider.deleteTask(second.id)
    #expect(try read("tasks.md", in: vault) == "- [ ] P\n\t- [ ] A\n\t- [ ] C")
  }

  @Test func movingParentCarriesRebasedSubtreeAcrossSectionAndFile() async throws {
    let vault = try makeVault(files: [
      "a.md": "## Here\n- [ ] P\n\t- [ ] K\n## Other\n- [ ] X",
      "b.md": "## T\n- [ ] E",
    ])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let parent = try #require(try await provider.tasks(in: nil).first { $0.title == "P" })

    try await provider.updateTask(
      parent.id, draft: draft("P", list: "a.md", section: "Other"))
    #expect(
      try read("a.md", in: vault) == "## Here\n## Other\n- [ ] X\n- [ ] P\n\t- [ ] K")

    let moved = try #require(
      try await provider.tasks(in: nil).first { $0.title == "P" })
    try await provider.updateTask(moved.id, draft: draft("P", list: "b.md", section: "T"))
    #expect(try read("a.md", in: vault) == "## Here\n## Other\n- [ ] X")
    #expect(try read("b.md", in: vault) == "## T\n- [ ] E\n- [ ] P\n\t- [ ] K")
  }

  @Test func movingIndentedRootUnderBulletWritesItAtColumnZeroWithRebasedChild() async throws {
    let vault = try makeVault(files: [
      "tasks.md": "- Project\n\t- [ ] Root\n\t\t- [ ] Child\n## T\n- [ ] E"
    ])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let root = try #require(try await provider.tasks(in: nil).first { $0.title == "Root" })
    try await provider.updateTask(root.id, draft: draft("Root", list: "tasks.md", section: "T"))
    #expect(
      try read("tasks.md", in: vault)
        == "- Project\n## T\n- [ ] E\n- [ ] Root\n\t- [ ] Child")
  }

  @Test func addingTopLevelTaskAfterNestedOrderedListUsesTopLevelStyle() async throws {
    let vault = try makeVault(files: ["tasks.md": "1. [ ] A\n\t2. [ ] B"])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    try await provider.addTask(draft("New", list: "tasks.md"))
    #expect(try read("tasks.md", in: vault) == "1. [ ] A\n\t2. [ ] B\n2. [ ] New")
  }
}

// MARK: - Delete safety

@Suite("Obsidian subtasks — delete safety")
struct TaskDeleteSafetyTests {

  private func task(descendants: Int?) -> TaskItem {
    TaskItem(
      id: TaskRef(providerID: "obsidian", nativeID: "x"), title: "T", notes: nil,
      format: .markdown, priority: .none, dueDate: nil, scheduledDate: nil, startDate: nil,
      list: nil, section: nil, sourceURL: nil, createdAt: nil, descendantCount: descendants)
  }

  @Test func knownCountNamesSubtasksAndBlocksCut() {
    let safety = TaskDeleteSafety(task: task(descendants: 3), supportsSubtasks: true)
    #expect(safety.deleteMessage?.contains("3 subtasks") == true)
    #expect(!safety.canCut)
  }

  @Test func singleDescendantIsSingular() {
    let safety = TaskDeleteSafety(task: task(descendants: 1), supportsSubtasks: true)
    #expect(safety.deleteMessage?.contains("1 subtask ") == true)
  }

  @Test func zeroDescendantsHasNoMessageAndAllowsCut() {
    let safety = TaskDeleteSafety(task: task(descendants: 0), supportsSubtasks: true)
    #expect(safety.deleteMessage == nil)
    #expect(safety.canCut)
  }

  @Test func unknownCountOnSubtaskProviderFailsClosed() {
    let safety = TaskDeleteSafety(task: task(descendants: nil), supportsSubtasks: true)
    #expect(safety.deleteMessage == "This may also delete its subtasks.")
    #expect(!safety.canCut)
  }

  @Test func unknownCountOnPlainProviderIsUnchanged() {
    let safety = TaskDeleteSafety(task: task(descendants: nil), supportsSubtasks: false)
    #expect(safety.deleteMessage == nil)
    #expect(safety.canCut)
  }
}

// MARK: - Add subtask

@Suite("Obsidian subtasks — add subtask")
@MainActor
struct AddSubtaskTests {

  private struct Added {
    let item: TaskItem
    let parent: TaskItem
    let text: String
  }

  private func addChild(
    _ title: String, notes: String = "", toParent parentTitle: String, content: String
  ) async throws -> Added {
    let vault = try makeVault(files: ["tasks.md": content])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let parent = try #require(
      try await provider.tasks(in: nil).first { $0.title == parentTitle })
    var child = draft(title, notes: notes)
    child.parentID = parent.id
    let item = try await provider.addTask(child)
    return Added(item: item, parent: parent, text: try read("tasks.md", in: vault))
  }

  @Test func parentWithoutChildrenGetsTabIndent() async throws {
    let result = try await addChild("Kid", toParent: "P", content: "- [ ] P\n- [ ] Next")
    #expect(result.text == "- [ ] P\n\t- [ ] Kid\n- [ ] Next")
    #expect(result.item.parentID == result.parent.id)
    #expect(result.item.parentTitle == "P")
  }

  @Test func landsAfterLastDescendantAndBeforeTrailingBlank() async throws {
    let content = "- [ ] P\n  - [ ] A\n    - [ ] G\n        note\n\n- [ ] Next"
    let result = try await addChild("Kid", toParent: "P", content: content)
    #expect(
      result.text == "- [ ] P\n  - [ ] A\n    - [ ] G\n        note\n  - [ ] Kid\n\n- [ ] Next")
    #expect(result.item.parentID == result.parent.id)
  }

  @Test func childOfIndentedParentAddsOneUnit() async throws {
    let result = try await addChild(
      "Kid", toParent: "A", content: "- [ ] P\n  - [ ] A\n    - [ ] G")
    #expect(result.text == "- [ ] P\n  - [ ] A\n    - [ ] G\n    - [ ] Kid")
    let grand = try await addChild("Deep", toParent: "G", content: "- [ ] P\n  - [ ] A\n  - [ ] G")
    #expect(grand.text == "- [ ] P\n  - [ ] A\n  - [ ] G\n    - [ ] Deep")
    #expect(grand.item.parentTitle == "G")
  }

  @Test func childOfTopLevelParentWithoutChildrenUsesTab() async throws {
    let result = try await addChild("Kid", toParent: "P", content: "- [ ] P\n- [ ] Q")
    #expect(result.text == "- [ ] P\n\t- [ ] Kid\n- [ ] Q")
  }

  @Test func orderedChildrenContinueNumbering() async throws {
    let result = try await addChild(
      "Kid", toParent: "P", content: "- [ ] P\n\t1. [ ] A\n\t2. [ ] B")
    #expect(result.text == "- [ ] P\n\t1. [ ] A\n\t2. [ ] B\n\t3. [ ] Kid")
  }

  @Test func crlfFileKeepsEveryLineEnding() async throws {
    let result = try await addChild(
      "Kid", notes: "n", toParent: "P", content: "- [ ] P\r\n- [ ] Next\r\n")
    #expect(result.text == "- [ ] P\r\n\t- [ ] Kid\r\n\t    n\r\n- [ ] Next\r\n")
    #expect(result.item.parentID == result.parent.id)
  }

  @Test func notesAreIndentedDeeperThanTheChild() async throws {
    let result = try await addChild(
      "Kid", notes: "a\nb", toParent: "P", content: "- [ ] P\n  - [ ] A")
    #expect(result.text == "- [ ] P\n  - [ ] A\n  - [ ] Kid\n      a\n      b")
    #expect(result.item.notes == "a\nb")
  }

  @Test func missingParentThrowsAndLeavesFileUntouched() async throws {
    let content = "- [ ] P\n"
    let vault = try makeVault(files: ["tasks.md": content])
    defer { try? FileManager.default.removeItem(at: vault) }
    let provider = makeProvider(vaultURL: vault)
    let parent = try #require(try await provider.tasks(in: nil).first)
    try overwrite("- [ ] Other\n", "tasks.md", in: vault)
    var child = draft("Kid")
    child.parentID = parent.id
    await #expect(throws: (any Error).self) { try await provider.addTask(child) }
    #expect(try read("tasks.md", in: vault) == "- [ ] Other\n")
  }
}
