//
//  TaskItemPresenter.swift
//  Taskmato
//

import Foundation

/// Derives the display values and action affordances ``TaskRowView`` needs from a task, its
/// ``TaskItemKind``, and optional ``TaskLineage``.
///
/// The presenter holds the row's display logic — completed-state detection, due-date display,
/// the completed subtitle, the lineage-visibility gate, and the kind-derived
/// complete/restore/delete affordances — leaving the view as a layout-only shell.
/// It exposes plain values (no SwiftUI `View` types), so its rules are unit-testable directly.
struct TaskItemPresenter {

  /// The task being presented.
  let task: TaskItem
  /// Whether the task is active or completed, carrying the relevant action closures.
  let kind: TaskItemKind
  /// The task's provenance, shown only in cross-provider flat modes (Today, search).
  let lineage: TaskLineage?

  /// - Parameters:
  ///   - task: The task being presented.
  ///   - kind: The active/completed kind and its action closures.
  ///   - lineage: The task's provenance, or `nil` when not in a flat cross-provider mode.
  init(task: TaskItem, kind: TaskItemKind, lineage: TaskLineage? = nil) {
    self.task = task
    self.kind = kind
    self.lineage = lineage
  }

  /// `true` when the task is completed.
  var isCompleted: Bool {
    if case .completed = kind { return true }
    return false
  }

  // MARK: - Action affordances

  /// The complete action, present only for an active task whose provider supports completion.
  var onComplete: (() -> Void)? {
    if case .active(let onComplete, _, _) = kind { return onComplete }
    return nil
  }

  /// The restore action, present for any completed task.
  var onRestore: (() -> Void)? {
    if case .completed(let onRestore, _, _) = kind { return onRestore }
    return nil
  }

  /// The permanent-delete action, present for an active or completed task on a writable provider.
  var onDelete: (() -> Void)? {
    switch kind {
    case .active(_, let onDelete, _): return onDelete
    case .completed(_, let onDelete, _): return onDelete
    }
  }

  /// Extra text for the delete confirmation, such as a subtask disclosure, or `nil` for none.
  var deleteMessage: String? {
    switch kind {
    case .active(_, _, let message): return message
    case .completed(_, _, let message): return message
    }
  }

  /// Whether the leading control is a hover-toggling completion circle (active + completable).
  var showsCompletionToggle: Bool { onComplete != nil }

  /// Whether the leading control is a filled restore circle (any completed task).
  var showsRestore: Bool { isCompleted }

  /// Whether a trailing permanent-delete control should be offered.
  var canDelete: Bool { onDelete != nil }

  // MARK: - Metadata

  /// The due-date label and tier, or `nil` for a completed task, which shows
  /// ``completedSubtitle`` instead.
  func dueDisplay(now: Date) -> DueDateDisplay? {
    guard !isCompleted, let due = task.dueDate else { return nil }
    return DueDateDisplay(dueDate: due, includesTime: task.dueDateIncludesTime, now: now)
  }

  /// The lineage to display, or `nil` when there is nothing meaningful to show.
  var displayLineage: TaskLineage? {
    guard let lineage, !lineage.isEmpty else { return nil }
    return lineage
  }

  /// A relative description of when the task was completed, e.g. "2 days ago".
  var completedSubtitle: String {
    task.completedAt.map {
      RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: Date())
    } ?? "Unknown date"
  }
}
