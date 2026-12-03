//
//  TaskOutline.swift
//  Taskmato
//

/// One row of the nested task list: a task plus how it is laid out.
struct TaskOutlineRow: Identifiable {
  /// The task shown on this row.
  let task: TaskItem
  /// Nesting level; `0` for roots.
  let depth: Int
  /// Number of direct children present in the same outline.
  ///
  /// Display-only: no destructive path (delete message, Cut gate) may read it. Those use
  /// `descendantCount` through `TaskDeleteSafety`.
  let visibleChildCount: Int
  /// Whether the row shows its "↳ parent" line; only roots that have a parent title do.
  let showsParentContext: Bool
  /// Whether the row is a completed task shown dimmed.
  let isCompleted: Bool

  var id: TaskRef { task.id }
}

/// Arranges tasks into depth-first rows, each parent followed by its children.
///
/// - Parameters:
///   - open: Open tasks in sorter order.
///   - completedChildren: Completed tasks to nest under their parents, after the open siblings.
/// - Returns: One row per input task. A task whose parent is absent is a root.
func buildOutline(
  open: [TaskItem],
  completedChildren: [TaskItem] = []
) -> [TaskOutlineRow] {
  let all = open + completedChildren
  let completedIDs = Set(completedChildren.map(\.id))
  let present = Set(all.map(\.id))
  var children: [TaskRef: [TaskItem]] = [:]
  var roots: [TaskItem] = []
  for task in all {
    if let parentID = task.parentID, parentID != task.id, present.contains(parentID) {
      children[parentID, default: []].append(task)
    } else {
      roots.append(task)
    }
  }

  var rows: [TaskOutlineRow] = []
  var visited = Set<TaskRef>()

  func emit(_ task: TaskItem, depth: Int, isRoot: Bool) {
    guard visited.insert(task.id).inserted else { return }
    let kids = children[task.id] ?? []
    rows.append(
      TaskOutlineRow(
        task: task,
        depth: depth,
        visibleChildCount: kids.count,
        showsParentContext: isRoot && task.parentTitle != nil,
        isCompleted: completedIDs.contains(task.id)
      ))
    for kid in kids { emit(kid, depth: depth + 1, isRoot: false) }
  }

  for root in roots { emit(root, depth: 0, isRoot: true) }
  // Members of a parentID cycle have no root above them; surface them rather than drop them.
  for task in all { emit(task, depth: 0, isRoot: true) }
  return rows
}

/// Splits completed tasks into those shown inline under an open parent and the rest.
///
/// A completed task is inline when its parent is an open task in `openIDs`, or when its parent
/// is itself inline.
///
/// - Parameters:
///   - completed: Completed tasks in display order.
///   - openIDs: Identifiers of the open tasks currently shown.
/// - Returns: The inline tasks and the remainder, each in input order.
func routeCompleted(
  _ completed: [TaskItem],
  openIDs: Set<TaskRef>
) -> (inline: [TaskItem], remainder: [TaskItem]) {
  var inlineIDs = Set<TaskRef>()
  var changed = true
  while changed {
    changed = false
    for task in completed where !inlineIDs.contains(task.id) {
      guard let parentID = task.parentID else { continue }
      if openIDs.contains(parentID) || inlineIDs.contains(parentID) {
        inlineIDs.insert(task.id)
        changed = true
      }
    }
  }
  return (
    completed.filter { inlineIDs.contains($0.id) },
    completed.filter { !inlineIDs.contains($0.id) }
  )
}

/// Nests inline completed tasks into each section's rows.
///
/// - Parameters:
///   - sections: Display sections whose `rows` hold only open tasks.
///   - completed: All loaded completed tasks.
/// - Returns: Sections with completed children nested, and the completed tasks that remain
///   for the Completed section.
func nestCompleted(
  in sections: [TaskSection],
  completed: [TaskItem]
) -> (sections: [TaskSection], remainder: [TaskItem]) {
  var remaining = completed
  var result: [TaskSection] = []
  for section in sections {
    let routed = routeCompleted(remaining, openIDs: Set(section.tasks.map(\.id)))
    var updated = section
    updated.rows = buildOutline(open: section.tasks, completedChildren: routed.inline)
    result.append(updated)
    let inlineIDs = Set(routed.inline.map(\.id))
    remaining = remaining.filter { !inlineIDs.contains($0.id) }
  }
  return (result, remaining)
}
