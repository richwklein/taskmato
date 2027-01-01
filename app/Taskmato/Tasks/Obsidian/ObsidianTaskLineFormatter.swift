//
//  ObsidianTaskLineFormatter.swift
//  Taskmato
//

import Foundation

/// Serializes task fields into an obsidian-tasks-plugin formatted markdown line.
///
/// The inverse of ``ObsidianTaskParser``'s field extraction — produces lines the parser can
/// read back unchanged. All formatting is pure (no file I/O), making this testable without a
/// filesystem.
nonisolated struct ObsidianTaskLineFormatter: Sendable {

  /// Time zone the emitted `yyyy-MM-dd` values are rendered in, matching
  /// ``ObsidianTaskParser/timeZone`` so a line round-trips to the same day.
  var timeZone: TimeZone = Calendar.current.timeZone

  /// Builds a single `- [ ] Title 🔺 🛫 yyyy-MM-dd ⏰ yyyy-MM-dd 📅 yyyy-MM-dd` task line.
  ///
  /// - Parameters:
  ///   - title: The task title, written verbatim (trimmed).
  ///   - checkbox: The checkbox character (`" "` for incomplete, `"x"` for complete).
  ///   - orderedNumber: The literal list number to emit for ordered tasks, or `nil` for unordered.
  ///   - priority: Appended as the matching priority emoji, omitted for `.none`.
  ///   - startDate: Appended as `🛫 yyyy-MM-dd`, when present.
  ///   - scheduledDate: Appended with the scheduled marker, when present.
  ///   - scheduledMarker: Preserve an existing `⏳` or use Taskmato's default `⏰`.
  ///   - dueDate: Appended as `📅 yyyy-MM-dd`, when present.
  ///   - indent: Leading whitespace written before the list marker.
  /// - Returns: The formatted task line, with no trailing newline.
  func formatLine(
    title: String,
    checkbox: String = " ",
    orderedNumber: Int? = nil,
    priority: TaskPriority = .none,
    startDate: Date? = nil,
    scheduledDate: Date? = nil,
    scheduledMarker: String = "⏰",
    dueDate: Date? = nil,
    indent: String = ""
  ) -> String {
    let prefix = orderedNumber.map { "\($0)." } ?? "-"
    var line = "\(indent)\(prefix) [\(checkbox)] \(title.trimmingCharacters(in: .whitespaces))"

    if let emoji = Self.priorityEmoji(for: priority) {
      line += " \(emoji)"
    }
    if let startDate {
      line += " 🛫 \(dateString(startDate))"
    }
    if let scheduledDate {
      line += " \(scheduledMarker) \(dateString(scheduledDate))"
    }
    if let dueDate {
      line += " 📅 \(dateString(dueDate))"
    }
    return line
  }

  /// Formats `notes` as 4-space-indented continuation lines following a task line, matching how
  /// ``ObsidianTaskParser`` reads indented lines back as a task's `notes`.
  ///
  /// Blank lines inside the notes stay empty rather than indented, so they read back unchanged.
  /// Returns an empty array when `notes` is blank; `indent` prefixes every non-blank line.
  func formatNoteLines(_ notes: String, indent: String = "") -> [String] {
    let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    return trimmed.components(separatedBy: "\n").map {
      ObsidianTaskParser.isBlank($0) ? "" : indent + "    " + $0
    }
  }

  /// Returns the priority emoji for `priority`, or `nil` for `.none`.
  private static func priorityEmoji(for priority: TaskPriority) -> String? {
    ObsidianTaskParser.priorityEmojis.first { $0.1 == priority }?.0
  }

  /// Formats `date` as `yyyy-MM-dd`, matching ``ObsidianTaskParser``'s date-extraction format.
  private func dateString(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    formatter.timeZone = timeZone
    return formatter.string(from: date)
  }
}
