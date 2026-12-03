//
//  TaskDetailCompletedViews.swift
//  Taskmato
//

import SwiftUI

/// Completed-task row builder for `TaskDetailView`, plus the active-task list section builder —
/// moved here to keep `TaskDetailView`'s own type body under the repo's length limit.
extension TaskDetailView {

  /// A ``TaskRowView``-backed section of `section`'s active tasks, wired to the row context menu.
  ///
  /// Rows carry no tap gesture: `List` owns selection, so the platform handles clicking,
  /// arrow-key movement, and context-menu targeting, and marks the row accessibility-selected.
  @ViewBuilder
  func listSection(for section: TaskSection) -> some View {
    SwiftUI.Section {
      SwiftUI.ForEach(section.rows) { row in
        if row.isCompleted {
          completedRow(row)
        } else {
          TaskRowView(
            task: row.task,
            kind: activeKind(for: row.task),
            lineage: lineage(for: row.task),
            depth: row.depth,
            showsParentContext: row.showsParentContext,
            now: clock
          )
          .contextMenu { taskContextMenu(for: row.task).labelStyle(.titleAndIcon) }
        }
      }
    } header: {
      if shouldShowHeader(section) {
        Text(section.header).font(.sectionHeader)
      }
    }
  }

  /// A ``TaskRowView`` wired to this view's restore and delete handlers.
  func completedRow(_ row: TaskOutlineRow) -> some View {
    TaskRowView(
      task: row.task,
      kind: completedKind(for: row.task),
      lineage: lineage(for: row.task),
      depth: row.depth,
      showsParentContext: row.showsParentContext,
      now: clock
    )
    .contextMenu { completedTaskContextMenu(for: row.task).labelStyle(.titleAndIcon) }
  }

  /// The sections with inline completed subtasks nested in, and the completed tasks left for
  /// the Completed section. Completed tasks are left out entirely while Show Completed is off.
  var completedLayout: (sections: [TaskSection], remainder: [TaskItem]) {
    guard showCompleted else { return (sections, []) }
    return nestCompleted(in: sections, completed: completedTasks)
  }
}
