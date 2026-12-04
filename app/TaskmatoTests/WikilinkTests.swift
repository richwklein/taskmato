//
//  WikilinkTests.swift
//  TaskmatoTests
//

import Foundation
import Testing

@testable import Taskmato

@Suite("Wikilink")
struct WikilinkTests {

  @Test(
    arguments: [
      ("[[2026-Q4#^q4-c5|Q4-C5]] De-risk the release", "Q4-C5 De-risk the release"),
      ("[[Note]]", "Note"),
      ("[[Note#Heading]]", "Note"),
      ("[[#Heading]]", "Heading"),
      ("[[#^block]]", "block"),
      ("[[Note|  ]]", "Note"),
      ("![[image.png]]", "![[image.png]]"),
      ("See [[A|B]] and [[C]]", "See B and C"),
      ("No links here", "No links here"),
    ])
  func rewritesWikilinks(input: String, expected: String) {
    #expect(Wikilink.displayText(in: input) == expected)
  }

  @Test func markdownAttributedStringUsesAliasAndKeepsFormatting() {
    let rendered = ContentFormat.markdown.attributedString(for: "[[A|B]] **x**")
    #expect(String(rendered.characters) == "B x")
    #expect(rendered.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
  }

  @Test func plainTextFormatIsUnchanged() {
    #expect(ContentFormat.plainText.displayText(for: "[[A|B]]") == "[[A|B]]")
  }

  @Test func displayParentTitleResolvesAliasAndLeavesRawFieldsAlone() {
    var item = TaskItem(
      id: TaskRef(providerID: "obsidian", nativeID: "a"), title: "[[A|B]] child", notes: nil,
      format: .markdown, priority: .none, dueDate: nil, scheduledDate: nil, startDate: nil,
      list: nil, section: nil, sourceURL: nil, createdAt: nil)
    item.parentTitle = "[[2026-Q4#^q4-c5|Q4-C5]] Parent"
    #expect(item.displayParentTitle == "Q4-C5 Parent")
    #expect(item.parentTitle == "[[2026-Q4#^q4-c5|Q4-C5]] Parent")
    #expect(item.title == "[[A|B]] child")
  }

  // MARK: - Markdown links

  @Test(
    arguments: [
      (
        "[[2026-Q4#^q4-c5|Q4-C5]] De-risk",
        "[Q4-C5](obsidian://open?vault=My%20Vault&file=2026-Q4%23%5Eq4-c5) De-risk"
      ),
      ("[[Note]]", "[Note](obsidian://open?vault=My%20Vault&file=Note)"),
      (
        "[[Area/Note (old)]]",
        "[Area/Note (old)](obsidian://open?vault=My%20Vault&file=Area%2FNote%20%28old%29)"
      ),
      ("[[#Heading]]", "[Heading](obsidian://open?vault=My%20Vault&file=Goals%2FQ4%23Heading)"),
      ("![[image.png]]", "![[image.png]]"),
      ("No links here", "No links here"),
    ])
  func rewritesWikilinksAsObsidianLinks(input: String, expected: String) {
    #expect(Wikilink.markdownLinks(in: input, vault: "My Vault", file: "Goals/Q4") == expected)
  }

  @Test func obsidianTaskTitleLinksWikilinks() throws {
    let item = TaskItem(
      id: TaskRef(providerID: "obsidian", nativeID: "a"), title: "[[2026-Q4#^q4-c5|Q4-C5]] De-risk",
      notes: nil, format: .markdown, priority: .none, dueDate: nil, scheduledDate: nil,
      startDate: nil, list: nil, section: nil,
      sourceURL: URL(string: "obsidian://open?vault=My%20Vault&file=Goals%2FQ4"), createdAt: nil)
    let title = item.markdownTitle
    #expect(String(title.characters) == "Q4-C5 De-risk")
    let link = try #require(title.runs.compactMap(\.link).first)
    #expect(link.absoluteString == "obsidian://open?vault=My%20Vault&file=2026-Q4%23%5Eq4-c5")
  }

  @Test func titleWithoutObsidianSourceShowsWikilinkAsText() {
    let item = TaskItem(
      id: TaskRef(providerID: "local", nativeID: "a"), title: "[[A|B]] task", notes: nil,
      format: .markdown, priority: .none, dueDate: nil, scheduledDate: nil, startDate: nil,
      list: nil, section: nil, sourceURL: nil, createdAt: nil)
    let title = item.markdownTitle
    #expect(String(title.characters) == "B task")
    #expect(title.runs.allSatisfy { $0.link == nil })
  }
}
