//
//  ObsidianTaskParser+Blocks.swift
//  Taskmato
//

import Foundation

nonisolated extension ObsidianTaskParser {

  // MARK: - Task blocks

  /// The lines a single task owns, and where it sits in the list hierarchy.
  nonisolated struct TaskBlock: Equatable {
    /// Index of the task line.
    let taskIndex: Int
    /// Indent width of the task line, counting a tab as four columns.
    let indent: Int
    /// Index of the nearest task ancestor's line, or `nil` when no task encloses this one.
    let parentIndex: Int?
    /// Title of the nearest task ancestor, or the text of the nearest plain list-item ancestor.
    let contextTitle: String?
    /// Index just past the task's last note line, so trailing blank lines are excluded.
    let ownBlockEnd: Int
    /// Index just past the task's last descendant line, so trailing blank lines are excluded.
    let subtreeEnd: Int
    /// Number of task lines, open or completed, nested under this task.
    let descendantCount: Int
  }

  /// One open list level while ``blockLayout(_:)`` walks a file.
  nonisolated private struct ContextEntry {
    let width: Int
    let isTask: Bool
    let text: String
  }

  /// Returns the block of every task line in `lines`, the single range rule both the parser and
  /// ``ObsidianLineEditor`` use for a task's extent and parent.
  static func blockLayout(_ lines: [String]) -> [TaskBlock] {
    var stack: [ContextEntry] = []
    var blocks: [TaskBlock] = []
    var taskIndexStack: [Int] = []
    for index in lines.indices {
      let line = lines[index]
      if isBlank(line) { continue }
      if isHeading(line) {
        stack.removeAll()
        taskIndexStack.removeAll()
        continue
      }
      let (indent, body) = splitIndent(line)
      let width = indentWidth(indent)
      let isTask = isIncompleteTask(line) || isCompletedTask(line)
      guard isTask || listItemText(body) != nil else {
        if width == 0 {
          stack.removeAll()
          taskIndexStack.removeAll()
        }
        continue
      }
      while let top = stack.last, top.width >= width {
        if top.isTask { taskIndexStack.removeLast() }
        stack.removeLast()
      }
      guard isTask else {
        stack.append(ContextEntry(width: width, isTask: false, text: listItemText(body) ?? ""))
        continue
      }
      let parentIndex = taskIndexStack.last
      let contextTitle = stack.last(where: \.isTask)?.text ?? stack.last?.text
      let ownEnd = ownBlockEnd(ofTaskAt: index, width: width, in: lines)
      let subtreeEnd = subtreeEnd(ofTaskAt: index, width: width, in: lines)
      let descendants = ((index + 1)..<subtreeEnd).filter {
        isIncompleteTask(lines[$0]) || isCompletedTask(lines[$0])
      }.count
      blocks.append(
        TaskBlock(
          taskIndex: index,
          indent: width,
          parentIndex: parentIndex,
          contextTitle: contextTitle,
          ownBlockEnd: ownEnd,
          subtreeEnd: subtreeEnd,
          descendantCount: descendants
        )
      )
      stack.append(ContextEntry(width: width, isTask: true, text: parsedTitle(ofTaskLine: line)))
      taskIndexStack.append(index)
    }
    return blocks
  }

  /// Returns the leading whitespace of the shallowest list item within `range` of `lines`, or
  /// `nil` when none is a list item.
  static func shallowestListIndent(in range: Range<Int>, of lines: [String]) -> String? {
    var best: (width: Int, indent: String)?
    for index in range {
      let (indent, body) = splitIndent(lines[index])
      guard listItemText(body) != nil else { continue }
      let width = indentWidth(indent)
      if width < best?.width ?? .max { best = (width, String(indent)) }
    }
    return best?.indent
  }

  /// Extends over following non-task lines that are blank or indented deeper than the task,
  /// stopping at any task line, heading, or line at the task's indent or shallower.
  private static func ownBlockEnd(ofTaskAt taskIndex: Int, width: Int, in lines: [String]) -> Int {
    var end = taskIndex + 1
    var cursor = taskIndex + 1
    while cursor < lines.count {
      let line = lines[cursor]
      if isBlank(line) {
        cursor += 1
        continue
      }
      guard !isHeading(line), !isIncompleteTask(line), !isCompletedTask(line),
        indentWidth(splitIndent(line).indent) > width
      else { break }
      cursor += 1
      end = cursor
    }
    return end
  }

  /// Extends over every line until a heading or a non-blank line at the task's indent or shallower.
  private static func subtreeEnd(ofTaskAt taskIndex: Int, width: Int, in lines: [String]) -> Int {
    var end = taskIndex + 1
    var cursor = taskIndex + 1
    while cursor < lines.count {
      let line = lines[cursor]
      if isBlank(line) {
        cursor += 1
        continue
      }
      guard !isHeading(line), indentWidth(splitIndent(line).indent) > width else { break }
      cursor += 1
      end = cursor
    }
    return end
  }
}
