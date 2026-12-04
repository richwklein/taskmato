//
//  Wikilink.swift
//  Taskmato
//

import Foundation

/// Rewrites Obsidian wikilinks to the text Obsidian displays for them.
nonisolated enum Wikilink {

  /// Replaces each `[[target|alias]]` with its alias, or the target when there is no alias; embeds are left as-is.
  static func displayText(in text: String) -> String {
    rewrite(text) { label, _ in label }
  }

  /// Replaces each wikilink with a Markdown link that opens its target in `vault`; same-note links resolve against `file`.
  static func markdownLinks(in text: String, vault: String, file: String) -> String {
    rewrite(text) { label, target in
      guard !target.isEmpty else { return label }
      let note = target.hasPrefix("#") ? file + target : target
      return "[\(label)](obsidian://open?vault=\(encoded(vault))&file=\(encoded(note)))"
    }
  }

  private static func rewrite(
    _ text: String, _ replacement: (_ label: String, _ target: String) -> String
  ) -> String {
    guard text.contains("[[") else { return text }
    let pattern = /(!?)\[\[([^\[\]|]*)(?:\|([^\[\]]*))?\]\]/
    return text.replacing(pattern) { match in
      if !match.output.1.isEmpty { return String(match.output.0) }
      let target = String(match.output.2)
      let alias = match.output.3?.trimmingCharacters(in: .whitespaces) ?? ""
      return replacement(alias.isEmpty ? label(forTarget: target) : alias, target)
    }
  }

  private static func label(forTarget target: String) -> String {
    guard let hash = target.firstIndex(of: "#") else { return target }
    let note = target[..<hash]
    if !note.isEmpty { return String(note) }
    let fragment = target[target.index(after: hash)...]
    return fragment.hasPrefix("^") ? String(fragment.dropFirst()) : String(fragment)
  }

  /// Obsidian requires every reserved character, `/` and `#` included, to be percent-encoded;
  /// encoding parentheses also keeps the URL from closing the Markdown link destination early.
  private static func encoded(_ value: String) -> String {
    let unreserved = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
  }
}
