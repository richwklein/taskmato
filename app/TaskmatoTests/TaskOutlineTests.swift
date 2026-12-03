//
//  TaskOutlineTests.swift
//  TaskmatoTests
//

import Foundation
import Testing

@testable import Taskmato

@Suite("TaskOutline")
struct TaskOutlineTests {

  private func ref(_ name: String) -> TaskRef {
    TaskRef(providerID: "obsidian", nativeID: name)
  }

  private func task(_ name: String, parent: String? = nil, parentTitle: String? = nil) -> TaskItem {
    var item = TaskItem(
      id: ref(name), title: name, notes: nil, format: .markdown, priority: .none,
      dueDate: nil, scheduledDate: nil, startDate: nil, list: nil, section: nil,
      sourceURL: nil, createdAt: nil)
    item.parentID = parent.map(ref)
    item.parentTitle = parentTitle ?? parent
    return item
  }

  private func names(_ rows: [TaskOutlineRow]) -> [String] { rows.map(\.task.title) }

  // MARK: - buildOutline

  @Test func nestsDepthFirstAcrossThreeLevels() {
    let rows = buildOutline(
      open: [
        task("goal"), task("a", parent: "goal"), task("a1", parent: "a"),
        task("b", parent: "goal"), task("other"),
      ])
    #expect(names(rows) == ["goal", "a", "a1", "b", "other"])
    #expect(rows.map(\.depth) == [0, 1, 2, 1, 0])
  }

  @Test func siblingsKeepInputOrderAndChildBeforeParentStillNests() {
    let rows = buildOutline(
      open: [
        task("z", parent: "goal"), task("goal"), task("m", parent: "goal"),
        task("a", parent: "goal"),
      ]
    )
    #expect(names(rows) == ["goal", "z", "m", "a"])
    #expect(rows.map(\.depth) == [0, 1, 1, 1])
  }

  @Test func orphanWithAbsentParentIsRootWithContext() {
    let rows = buildOutline(open: [task("child", parent: "filtered")])
    #expect(rows[0].depth == 0)
    #expect(rows[0].showsParentContext)
  }

  @Test func plainBulletChildIsRootWithContext() {
    var item = task("child")
    item.parentTitle = "Project X"
    let rows = buildOutline(open: [item])
    #expect(rows[0].depth == 0)
    #expect(rows[0].showsParentContext)
  }

  @Test func rootWithoutParentTitleShowsNoContext() {
    #expect(buildOutline(open: [task("solo")])[0].showsParentContext == false)
  }

  @Test func nestedChildShowsNoParentContext() {
    let rows = buildOutline(open: [task("goal"), task("kid", parent: "goal")])
    #expect(rows[1].showsParentContext == false)
  }

  @Test func inlineCompletedChildrenFollowOpenSiblings() {
    let rows = buildOutline(
      open: [task("goal"), task("open", parent: "goal")],
      completedChildren: [task("done", parent: "goal")])
    #expect(names(rows) == ["goal", "open", "done"])
    #expect(rows.map(\.isCompleted) == [false, false, true])
    #expect(rows[2].depth == 1)
    #expect(rows[2].showsParentContext == false)
  }

  @Test func visibleChildCountCountsDirectChildren() {
    let rows = buildOutline(
      open: [task("goal"), task("a", parent: "goal"), task("a1", parent: "a")],
      completedChildren: [task("done", parent: "goal")])
    #expect(rows.map(\.visibleChildCount) == [2, 1, 0, 0])
  }

  @Test func parentCycleKeepsEveryRowExactlyOnce() {
    let input = [task("a", parent: "b"), task("b", parent: "a"), task("self", parent: "self")]
    let rows = buildOutline(open: input)
    #expect(Set(names(rows)) == ["a", "b", "self"])
    #expect(rows.count == 3)
  }

  // MARK: - routeCompleted

  @Test func completedChildOfOpenParentGoesInline() {
    let routed = routeCompleted(
      [task("done", parent: "goal"), task("loose")], openIDs: [ref("goal")])
    #expect(routed.inline.map(\.title) == ["done"])
    #expect(routed.remainder.map(\.title) == ["loose"])
  }

  @Test func completedGrandchildUnderInlineChildGoesInline() {
    let routed = routeCompleted(
      [task("grand", parent: "child"), task("child", parent: "goal")],
      openIDs: [ref("goal")])
    #expect(routed.inline.map(\.title) == ["grand", "child"])
    #expect(routed.remainder.isEmpty)
  }

  @Test func completedChildOfCompletedParentIsRemainderAndNests() {
    let completed = [task("parent"), task("child", parent: "parent")]
    let routed = routeCompleted(completed, openIDs: [ref("goal")])
    #expect(routed.inline.isEmpty)
    #expect(routed.remainder.map(\.title) == ["parent", "child"])
    let rows = buildOutline(open: routed.remainder)
    #expect(rows.map(\.depth) == [0, 1])
  }

  // MARK: - nestCompleted

  @Test func nestCompletedPlacesInlineChildrenAndReturnsRemainder() {
    let open = [task("goal"), task("kid", parent: "goal")]
    let sections = [
      TaskSection(
        id: "s", listID: "l", header: "H", tasks: open, rows: buildOutline(open: open))
    ]
    let result = nestCompleted(
      in: sections, completed: [task("done", parent: "goal"), task("old")])
    #expect(names(result.sections[0].rows) == ["goal", "kid", "done"])
    #expect(result.remainder.map(\.title) == ["old"])
  }
}
