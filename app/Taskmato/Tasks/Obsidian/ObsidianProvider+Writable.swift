//
//  ObsidianProvider+Writable.swift
//  Taskmato
//

import Foundation

/// ``TaskProvider/sections(in:)`` and ``WritableTaskProvider`` conformance for
/// ``ObsidianProvider``: heading discovery, task creation, editing, and deletion against vault
/// files. The line edits themselves live in ``ObsidianLineEditor``; this extension reads and
/// writes through ``ObsidianProvider/fileIO`` around them.
///
/// Split into its own file — alongside ``ObsidianProvider``'s existing read/`ClosableTaskProvider`
/// logic — purely to keep both files under the project's size lint limits; there is no
/// architectural boundary between the two.
extension ObsidianProvider {

  /// The captured state needed to apply an update or move to a task.
  private struct UpdateTaskContext {
    let draft: TaskDraft
    let ref: String
    let identity: ObsidianTaskIdentity.Components
    let currentRelPath: String
    let targetRelPath: String
    let vaultURL: URL
  }

  // MARK: - TaskProvider

  /// Returns every heading in `list`'s file, in document order, regardless of whether it
  /// currently has any tasks under it — unlike deriving sections from ``tasks(in:)`` results,
  /// this surfaces headings a user could target even if nothing has been filed under them yet.
  func sections(in list: TaskList) async throws -> [String] {
    guard let vaultURL else { return [] }
    let fileURL = vaultURL.appending(path: list.id)
    return try await Task.detached(priority: .userInitiated) { [weak self] in
      guard let self else { return [] }
      return try self.withVaultAccess(vaultURL) { _ in
        let content = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        var seen = Set<String>()
        return content.components(separatedBy: "\n")
          .compactMap { ObsidianTaskParser.subheading($0) }
          .filter { seen.insert($0).inserted }
      }
    }.value
  }

  // MARK: - WritableTaskProvider

  /// Persists `listID` (a vault-relative file path) as the default target for new tasks.
  ///
  /// Validated against `lists()` so the default stays consistent with what the sidebar shows.
  func setDefaultList(_ listID: String) async throws {
    guard try await lists().contains(where: { $0.id == listID }) else {
      throw ObsidianProviderError.listNotFound(listID)
    }
    defaultListOverride = listID
  }

  /// Appends a new task line to the target file.
  ///
  /// When `draft.section` is given, the line is inserted as the last item in that heading's
  /// existing task block (a continuation of that section's list), rather than at the end of the
  /// file. Targets `draft.listID` if set, otherwise the configured default or first matching file.
  @discardableResult
  func addTask(_ draft: TaskDraft) async throws -> TaskItem {
    guard let vaultURL else {
      throw ObsidianProviderError.vaultNotConfigured
    }
    let parentIdentity = try draft.parentID.map(Self.parentIdentity(of:))
    let availableLists = try await lists()
    let relPath: String
    if let parentIdentity {
      relPath = parentIdentity.fileRelativePath
    } else if let explicitListID = draft.listID {
      guard availableLists.contains(where: { $0.id == explicitListID }) else {
        throw ObsidianProviderError.listNotFound(explicitListID)
      }
      relPath = explicitListID
    } else {
      guard
        let resolved = DefaultListResolver.resolve(
          among: availableLists, storedDefault: defaultListID)
      else {
        throw ObsidianProviderError.noListAvailable
      }
      relPath = resolved
    }
    let fileURL = vaultURL.appending(path: relPath)

    let insertion = try await Task.detached(
      priority: .userInitiated
    ) { [weak self] in
      guard let self else { throw ObsidianProviderError.vaultNotConfigured }
      return try self.withVaultAccess(vaultURL) { _ in
        try Self.retryingOnFileChange {
          let snapshot = try self.fileIO.read(fileURL)
          let insertion: ObsidianLineEditor.Insertion
          if let parentIdentity, let parentID = draft.parentID {
            insertion = try ObsidianLineEditor.insertChild(
              draft, under: parentIdentity, ref: parentID.nativeID, into: snapshot.lines)
          } else {
            insertion = try ObsidianLineEditor.insert(
              draft, into: snapshot.lines, list: relPath)
          }
          try self.fileIO.write(insertion.lines, replacing: snapshot)
          return insertion
        }
      }
    }.value

    let taskList = TaskList(id: relPath, providerID: Self.providerID, name: "")
    // The fingerprint is deterministic from the exact line text we just wrote, so the expected
    // ID can be computed directly instead of re-deriving it from the re-read task — this is the
    // same identity scheme ``ObsidianTaskParser`` uses when it re-parses the file.
    let expectedNativeID = ObsidianTaskIdentity.nativeID(
      fileRelativePath: relPath, rawLine: insertion.taskLine, lineNumber: insertion.lineNumber,
      contextFingerprint: insertion.parentFingerprint
    )
    guard
      let item = try await tasks(in: taskList).first(where: { $0.id.nativeID == expectedNativeID }
      )
    else {
      throw ObsidianProviderError.taskNotFound(expectedNativeID)
    }
    return item
  }

  /// Parses `parentID`'s native ID, throwing when it is not an Obsidian reference.
  private static func parentIdentity(
    of parentID: TaskRef
  ) throws -> ObsidianTaskIdentity.Components {
    guard let identity = ObsidianTaskIdentity.parseNativeID(parentID.nativeID) else {
      throw ObsidianProviderError.invalidNativeID(parentID.nativeID)
    }
    return identity
  }

  /// Applies `draft` to the task identified by `ref`.
  ///
  /// If `draft.listID`/`draft.section` differ from the task's current file/section, the task is
  /// moved: removed from its current location and inserted at the destination using the same
  /// section-continuation rule as ``addTask(_:)``. Otherwise the line is rewritten in place.
  func updateTask(_ ref: TaskRef, draft: TaskDraft) async throws {
    guard let vaultURL else {
      throw ObsidianProviderError.vaultNotConfigured
    }
    guard let identity = ObsidianTaskIdentity.parseNativeID(ref.nativeID) else {
      throw ObsidianProviderError.invalidNativeID(ref.nativeID)
    }
    let currentRelPath = identity.fileRelativePath
    let targetRelPath = draft.listID ?? currentRelPath
    if targetRelPath != currentRelPath {
      let listIDs = try await lists().map(\.id)
      guard listIDs.contains(targetRelPath) else {
        throw ObsidianProviderError.listNotFound(targetRelPath)
      }
    }

    try await Task.detached(priority: .userInitiated) { [weak self] in
      guard let self else { return }
      try self.withVaultAccess(vaultURL) { _ in
        try Self.retryingOnFileChange {
          try Self.writeUpdatedTask(
            context: UpdateTaskContext(
              draft: draft,
              ref: ref.nativeID,
              identity: identity,
              currentRelPath: currentRelPath,
              targetRelPath: targetRelPath,
              vaultURL: vaultURL
            ),
            fileIO: self.fileIO
          )
        }
      }
    }.value
  }

  /// Removes the task identified by `ref`, including its notes and every nested descendant.
  func deleteTask(_ ref: TaskRef) async throws {
    guard let vaultURL else {
      throw ObsidianProviderError.vaultNotConfigured
    }
    guard let identity = ObsidianTaskIdentity.parseNativeID(ref.nativeID) else {
      throw ObsidianProviderError.invalidNativeID(ref.nativeID)
    }
    let fileURL = vaultURL.appending(path: identity.fileRelativePath)

    try await Task.detached(priority: .userInitiated) { [weak self] in
      guard let self else { return }
      try self.withVaultAccess(vaultURL) { _ in
        try Self.retryingOnFileChange {
          let snapshot = try self.fileIO.read(fileURL)
          let lines = try ObsidianLineEditor.delete(
            identity, from: snapshot.lines, ref: ref.nativeID)
          try self.fileIO.write(lines, replacing: snapshot)
        }
      }
    }.value
  }

  /// Applies an update or move to the task identified by `ref`.
  ///
  /// Both files of a move are read and edited before either is written, and the destination is
  /// written first: a failure in between leaves the task in both files, never in neither.
  private nonisolated static func writeUpdatedTask(
    context: UpdateTaskContext,
    fileIO: any ObsidianFileIO
  ) throws {
    let source = try fileIO.read(context.vaultURL.appending(path: context.currentRelPath))
    let result = try ObsidianLineEditor.update(
      context.identity,
      in: source.lines,
      draft: context.draft,
      ref: context.ref,
      targetList: context.targetRelPath
    )
    switch result {
    case .sameFile(let lines):
      try fileIO.write(lines, replacing: source)
    case .movedOut(let sourceLines, let descendants):
      let destination = try fileIO.read(context.vaultURL.appending(path: context.targetRelPath))
      let destinationLines = try ObsidianLineEditor.insertMoved(
        context.draft, into: destination.lines, list: context.targetRelPath,
        carrying: descendants)
      try fileIO.verify(source)
      try fileIO.write(destinationLines, replacing: destination)
      do {
        try fileIO.write(sourceLines, replacing: source)
      } catch {
        throw ObsidianProviderError.moveIncomplete(source: context.currentRelPath)
      }
    }
  }
}
