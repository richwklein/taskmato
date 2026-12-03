//
//  TaskItemTests.swift
//  TaskmatoTests
//

import Foundation
import Testing

@testable import Taskmato

@Suite("TaskItem")
struct TaskItemTests {

  // MARK: - TaskRef

  @Test func taskRefCodableRoundTrip() throws {
    let ref = TaskRef(providerID: "reminders", nativeID: "abc-123")
    let data = try JSONEncoder().encode(ref)
    let decoded = try JSONDecoder().decode(TaskRef.self, from: data)
    #expect(decoded == ref)
  }

  @Test func taskRefHashableDistinguishesByProvider() {
    let remindersRef = TaskRef(providerID: "reminders", nativeID: "1")
    let obsidianRef = TaskRef(providerID: "obsidian", nativeID: "1")
    #expect(remindersRef != obsidianRef)
    #expect(Set([remindersRef, obsidianRef]).count == 2)
  }

  @Test func taskItemWithoutHierarchyKeysStillDecodes() throws {
    let item = TaskItem(
      id: TaskRef(providerID: "obsidian", nativeID: "a"), title: "T", notes: nil,
      format: .markdown, priority: .none, dueDate: nil, scheduledDate: nil, startDate: nil,
      list: nil, section: nil, sourceURL: nil, createdAt: nil)
    var json = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
    for key in ["parentID", "parentTitle", "descendantCount"] { json.removeValue(forKey: key) }
    let decoded = try JSONDecoder().decode(
      TaskItem.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(decoded == item)
    #expect(decoded.parentID == nil)
    #expect(decoded.descendantCount == nil)
  }

  // MARK: - TaskPriority

  @Test func taskPriorityOrdering() {
    #expect(TaskPriority.none < .lowest)
    #expect(TaskPriority.lowest < .low)
    #expect(TaskPriority.low < .medium)
    #expect(TaskPriority.medium < .high)
    #expect(TaskPriority.high < .highest)
  }

  @Test func taskPriorityCodableRoundTrip() throws {
    for priority in TaskPriority.allCases {
      let data = try JSONEncoder().encode(priority)
      let decoded = try JSONDecoder().decode(TaskPriority.self, from: data)
      #expect(decoded == priority)
    }
  }

  // MARK: - TaskItem

  @Test func taskItemMinimalCodableRoundTrip() throws {
    let item = TaskItem(
      id: TaskRef(providerID: "cli", nativeID: "x"),
      title: "Write tests",
      notes: nil,
      format: .plainText,
      priority: .none,
      dueDate: nil,
      scheduledDate: nil,
      startDate: nil,
      list: nil,
      section: nil,
      sourceURL: nil,
      completedAt: nil,
      createdAt: nil
    )
    let data = try JSONEncoder().encode(item)
    let decoded = try JSONDecoder().decode(TaskItem.self, from: data)
    #expect(decoded == item)
  }

  @Test func taskItemFullCodableRoundTrip() throws {
    let list = TaskList(id: "work", providerID: "obsidian", name: "Work")
    let item = TaskItem(
      id: TaskRef(providerID: "obsidian", nativeID: "vault/tasks.md:42"),
      title: "Review PR",
      notes: "Check the **diff** carefully",
      format: .markdown,
      priority: .high,
      dueDate: Date(timeIntervalSince1970: 1_000_000),
      scheduledDate: Date(timeIntervalSince1970: 900_000),
      startDate: Date(timeIntervalSince1970: 800_000),
      list: list,
      section: "In Progress",
      sourceURL: URL(string: "obsidian://open?vault=Main&file=tasks"),
      completedAt: nil,
      createdAt: Date(timeIntervalSince1970: 500_000)
    )
    let data = try JSONEncoder().encode(item)
    let decoded = try JSONDecoder().decode(TaskItem.self, from: data)
    #expect(decoded == item)
  }

  @Test func taskItemDecodesLegacyJSONWithoutCreatedAt() throws {
    // Round-trip a TaskItem, strip the createdAt key, then decode — simulates a
    // JSON blob written before createdAt was added to the struct.
    let original = TaskItem(
      id: TaskRef(providerID: "local", nativeID: "abc"),
      title: "Legacy task",
      notes: nil,
      format: .plainText,
      priority: .none,
      dueDate: nil,
      scheduledDate: nil,
      startDate: nil,
      list: nil,
      section: nil,
      sourceURL: nil,
      completedAt: nil,
      createdAt: Date()
    )
    let encoded = try JSONEncoder().encode(original)
    var dict = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    dict.removeValue(forKey: "createdAt")
    let stripped = try JSONSerialization.data(withJSONObject: dict)
    let decoded = try JSONDecoder().decode(TaskItem.self, from: stripped)
    #expect(decoded.createdAt == nil)
    #expect(decoded.title == "Legacy task")
  }

  @Test func taskItemContentFormatCodableRoundTrip() throws {
    for format in [ContentFormat.plainText, ContentFormat.markdown] {
      let data = try JSONEncoder().encode(format)
      let decoded = try JSONDecoder().decode(ContentFormat.self, from: data)
      #expect(decoded == format)
    }
  }

  @Test func plainTextFormatRendersVerbatim() {
    let result = ContentFormat.plainText.attributedString(for: "**not bold**")
    #expect(String(result.characters) == "**not bold**")
  }

  @Test func markdownFormatParsesStrongEmphasis() {
    let result = ContentFormat.markdown.attributedString(for: "**bold**")
    let hasBold = result.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized }
    #expect(hasBold)
  }
}
