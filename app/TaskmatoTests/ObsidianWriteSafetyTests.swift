//
//  ObsidianWriteSafetyTests.swift
//  TaskmatoTests
//

import Foundation
import Synchronization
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
  try Data(content.utf8).write(to: vault.appending(path: relativePath), options: [])
}

@MainActor
private func read(_ relativePath: String, in vault: URL) throws -> String {
  try String(contentsOf: vault.appending(path: relativePath), encoding: .utf8)
}

@MainActor
private func makeProvider(
  vaultURL: URL,
  fileIO: any ObsidianFileIO = ObsidianCoordinatedFileIO()
) -> ObsidianProvider {
  ObsidianProvider(
    store: SettingsStore(defaults: UserDefaults(suiteName: UUID().uuidString)!),
    vaultURL: vaultURL,
    fileIO: fileIO
  )
}

/// File access that simulates another app editing a file between Taskmato's read and its write,
/// and can fail writes to chosen files.
nonisolated private final class InterferingFileIO: ObsidianFileIO {

  private struct Failure: Error {}

  private let base = ObsidianCoordinatedFileIO()
  /// Remaining outside edits to inject, keyed by file name, each one just before a write.
  private let pendingEdits: Mutex<[String: Int]>
  /// File names whose writes throw.
  private let failingWrites: Set<String>
  /// File names in the order writes reached the disk.
  let writeLog = Mutex<[String]>([])

  init(editsBeforeWrite: [String: Int] = [:], failingWrites: Set<String> = []) {
    self.pendingEdits = Mutex(editsBeforeWrite)
    self.failingWrites = failingWrites
  }

  func read(_ url: URL) throws -> ObsidianFileSnapshot { try base.read(url) }

  func verify(_ snapshot: ObsidianFileSnapshot) throws { try base.verify(snapshot) }

  func write(_ lines: [String], replacing snapshot: ObsidianFileSnapshot) throws {
    let name = snapshot.url.lastPathComponent
    if failingWrites.contains(name) { throw Failure() }
    let shouldEdit = pendingEdits.withLock { edits in
      guard let remaining = edits[name], remaining > 0 else { return false }
      edits[name] = remaining - 1
      return true
    }
    if shouldEdit {
      let edited = try String(contentsOf: snapshot.url, encoding: .utf8) + "\n- [ ] Outside edit"
      try Data(edited.utf8).write(to: snapshot.url, options: [])
    }
    try base.write(lines, replacing: snapshot)
    writeLog.withLock { $0.append(name) }
  }
}

// MARK: - Tests

/// Write-path guarantees for the Obsidian provider: exact ref selection, CRLF fidelity, and safe
/// read-modify-write against concurrent edits.
@Suite("Obsidian — write safety")
@MainActor
struct ObsidianWriteSafetyTests {

  // MARK: Selection

  /// A duplicate whose stale line hint matches neither copy is refused rather than guessed.
  @Test func shiftedDuplicateWithNoCopyOnHintThrowsAndLeavesFileUnchanged() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] Review\n- [ ] Other\n- [ ] Review", at: "tasks.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let second = try #require((try await provider.tasks(in: nil)).last { $0.title == "Review" })
    let shifted = "- [ ] New\n- [ ] Review\n- [ ] Other\n- [ ] Review"
    try write(shifted, at: "tasks.md", in: vault)

    await #expect(throws: ObsidianProviderError.self) { try await provider.complete(second.id) }
    await #expect(throws: ObsidianProviderError.self) { try await provider.deleteTask(second.id) }

    #expect(try read("tasks.md", in: vault) == shifted)
  }

  // MARK: CRLF

  /// Completing a task in a CRLF file keeps every line ending.
  @Test func completeKeepsCRLFLineEndings() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] A\r\n- [ ] B\r\n", at: "tasks.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let task = try #require((try await provider.tasks(in: nil)).first { $0.title == "A" })

    try await provider.complete(task.id)

    #expect(try read("tasks.md", in: vault) == "- [x] A\r\n- [ ] B\r\n")
  }

  /// A task added to a CRLF file, under a heading matched despite its `"\r"`, is written CRLF.
  @Test func addTaskToCRLFSectionWritesCRLF() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("## Work\r\n- [ ] A\r\n\r\n## Home\r\n", at: "tasks.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    var draft = TaskDraft()
    draft.title = "B"
    draft.listID = "tasks.md"
    draft.section = "Work"

    try await provider.addTask(draft)

    #expect(try read("tasks.md", in: vault) == "## Work\r\n- [ ] A\r\n- [ ] B\r\n\r\n## Home\r\n")
  }

  // MARK: Concurrent edits

  /// An outside edit between read and write is retried from a fresh read, keeping the edit.
  @Test func writeRetriesOnceAndKeepsTheOutsideEdit() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] A", at: "tasks.md", in: vault)
    let provider = makeProvider(
      vaultURL: vault, fileIO: InterferingFileIO(editsBeforeWrite: ["tasks.md": 1]))
    let task = try #require((try await provider.tasks(in: nil)).first)

    try await provider.complete(task.id)

    #expect(try read("tasks.md", in: vault) == "- [x] A\n- [ ] Outside edit")
  }

  /// A file that keeps changing is left with only the outside edits and reported as changed.
  @Test func writeGivesUpAfterASecondChange() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] A", at: "tasks.md", in: vault)
    let provider = makeProvider(
      vaultURL: vault, fileIO: InterferingFileIO(editsBeforeWrite: ["tasks.md": 2]))
    let task = try #require((try await provider.tasks(in: nil)).first)

    let error = await #expect(throws: ObsidianProviderError.self) {
      try await provider.complete(task.id)
    }
    guard case .fileChanged? = error else {
      Issue.record("Expected fileChanged, got \(String(describing: error))")
      return
    }

    #expect(try read("tasks.md", in: vault) == "- [ ] A\n- [ ] Outside edit\n- [ ] Outside edit")
  }

  /// Two completions racing on one file both land.
  @Test func concurrentCompletesBothLand() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] A\n- [ ] B", at: "tasks.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let tasks = try await provider.tasks(in: nil)

    async let first: Void = provider.complete(tasks[0].id)
    async let second: Void = provider.complete(tasks[1].id)
    _ = try await (first, second)

    #expect(try read("tasks.md", in: vault) == "- [x] A\n- [x] B")
  }

  // MARK: Moves

  /// A move writes the destination before removing the task from its source.
  @Test func moveWritesDestinationFirst() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] Move me\n- [ ] Stay", at: "a.md", in: vault)
    try write("- [ ] Existing", at: "b.md", in: vault)
    let fileIO = InterferingFileIO()
    let provider = makeProvider(vaultURL: vault, fileIO: fileIO)
    let task = try #require((try await provider.tasks(in: nil)).first { $0.title == "Move me" })
    var draft = TaskDraft()
    draft.title = task.title
    draft.listID = "b.md"

    try await provider.updateTask(task.id, draft: draft)

    #expect(fileIO.writeLog.withLock { $0 } == ["b.md", "a.md"])
    #expect(try read("a.md", in: vault) == "- [ ] Stay")
    #expect(try read("b.md", in: vault) == "- [ ] Existing\n- [ ] Move me")
  }

  /// A source write that fails after the destination write leaves a copy, never a loss.
  @Test func moveSourceFailureLeavesTheTaskInBothFiles() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] Move me", at: "a.md", in: vault)
    try write("- [ ] Existing", at: "b.md", in: vault)
    let provider = makeProvider(vaultURL: vault, fileIO: InterferingFileIO(failingWrites: ["a.md"]))
    let task = try #require((try await provider.tasks(in: nil)).first { $0.title == "Move me" })
    var draft = TaskDraft()
    draft.title = task.title
    draft.listID = "b.md"

    let error = await #expect(throws: ObsidianProviderError.self) {
      try await provider.updateTask(task.id, draft: draft)
    }
    if case .moveIncomplete(let source)? = error {
      #expect(source == "a.md")
    } else {
      Issue.record("Expected moveIncomplete, got \(String(describing: error))")
    }

    #expect(try read("a.md", in: vault) == "- [ ] Move me")
    #expect(try read("b.md", in: vault) == "- [ ] Existing\n- [ ] Move me")
  }

  /// A move to a list that does not exist is refused before any file is written.
  @Test func moveToUnknownListThrowsAndLeavesSourceUnchanged() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] Move me", at: "a.md", in: vault)
    let provider = makeProvider(vaultURL: vault)
    let task = try #require((try await provider.tasks(in: nil)).first)
    var draft = TaskDraft()
    draft.title = task.title
    draft.listID = "missing.md"

    await #expect(throws: ObsidianProviderError.self) {
      try await provider.updateTask(task.id, draft: draft)
    }

    #expect(try read("a.md", in: vault) == "- [ ] Move me")
  }

  // MARK: File replacement

  /// Replacing a file keeps its creation date and leaves no temporary file behind.
  @Test func writeKeepsCreationDateAndCleansUp() async throws {
    let vault = try makeVault()
    defer { try? FileManager.default.removeItem(at: vault) }
    try write("- [ ] A", at: "tasks.md", in: vault)
    let fileURL = vault.appending(path: "tasks.md")
    let created = Date(timeIntervalSince1970: 1_700_000_000)
    try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: fileURL.path)
    let provider = makeProvider(vaultURL: vault)
    let task = try #require((try await provider.tasks(in: nil)).first)

    try await provider.complete(task.id)

    let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
    #expect(attributes[.creationDate] as? Date == created)
    #expect(try FileManager.default.contentsOfDirectory(atPath: vault.path) == ["tasks.md"])
  }
}
