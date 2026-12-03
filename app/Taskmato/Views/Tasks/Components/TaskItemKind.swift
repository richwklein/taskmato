//
//  TaskItemKind.swift
//  Taskmato
//

/// Distinguishes an active task from a completed one in the task picker.
///
/// The kind drives ``TaskRowView``'s leading button, title style, primary-metadata slot, and
/// optional trailing delete button.
enum TaskItemKind {
  /// An incomplete task. `onComplete` is `nil` for read-only providers; `onDelete` is `nil` for
  /// non-writable providers (permanent delete is offered only against writable ones).
  /// `deleteMessage` is extra text for the delete confirmation, such as a subtask disclosure.
  case active(
    onComplete: (() -> Void)?, onDelete: (() -> Void)?, deleteMessage: String? = nil)
  /// A completed task. `onDelete` is `nil` for non-writable providers.
  case completed(
    onRestore: () -> Void, onDelete: (() -> Void)?, deleteMessage: String? = nil)
}
