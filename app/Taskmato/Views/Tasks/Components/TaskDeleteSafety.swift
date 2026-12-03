//
//  TaskDeleteSafety.swift
//  Taskmato
//

/// Delete disclosure and cut gating for a task that may own nested subtasks.
///
/// Derived from the provider-reported descendant count, never from the rows currently visible,
/// so a hidden or filtered child cannot make a delete look safer than it is.
struct TaskDeleteSafety {

  /// The task being deleted or cut.
  let task: TaskItem
  /// Whether the task's writable provider supports nested subtasks.
  let supportsSubtasks: Bool

  /// Whether deleting `task` may remove other tasks with it.
  var mayHaveDescendants: Bool {
    task.descendantCount.map { $0 > 0 } ?? supportsSubtasks
  }

  /// The delete-confirmation text naming the subtask count, or `nil` when deletion is local to `task`.
  var deleteMessage: String? {
    if let count = task.descendantCount, count > 0 {
      return AppLabels.Task.deleteSubtasksMessage(count: count)
    }
    return mayHaveDescendants ? AppLabels.Task.deleteMaybeSubtasksMessage : nil
  }

  /// Whether cut is offered; cut deletes the task, so it is withheld when descendants could go too.
  var canCut: Bool { !mayHaveDescendants }
}
