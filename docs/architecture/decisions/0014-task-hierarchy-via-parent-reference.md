# ADR-0014: Task hierarchy via parent reference

## Status

Accepted — 2026-12-03. Amends [ADR-0001](0001-pluggable-task-providers.md).

## Context

Obsidian vault notes nest tasks under a goal. Before this change the parser recognized task
lines only at column 0, so tab-indented children folded into the parent's notes and
2-space-indented or bullet-nested children were dropped. Subtasks are now first-class tasks.

The change needs a shared model for parent/child relationships, a capability signal for
providers that support them, and a delete path that never removes descendants unannounced.

## Decision

### Model

`TaskItem` gains three optional fields, so snapshots already persisted in UserDefaults still
decode:

- `parentID: TaskRef?` — the nearest task ancestor.
- `parentTitle: String?` — that task's title, or the text of the nearest plain list item when
  no task encloses the child.
- `descendantCount: Int?` — open and completed descendant tasks at fetch time.

Hierarchy is a parent reference, not a tree type. Views render a child as an ordinary row
labeled with its parent.

### Capability flag instead of a protocol tier

`WritableTaskProvider.supportsSubtasks` is a `Bool` defaulting to `false`, following the
`supportsDueTime` precedent. This is an exception to ADR-0001's preference for type-level
tiers: only one provider supports subtasks, and a tier would add a protocol with a single
conformer. When a second provider adopts subtasks, replace the flag with
`SubtaskSupport { deleteBehavior, maxDepth, childSupportsMetadata }`.

### Provisional assumptions while the flag is a Bool

1. `deleteTask` cascades to all descendants.
2. Providers set `descendantCount`; `nil` fails closed (the UI assumes descendants may exist).
3. Depth is unlimited.
4. Children inherit their parent's list and section.
5. Children carry full metadata.
6. Re-parenting is not supported.

Not provisional: completion does not cascade, and a child whose parent is not shown renders
as a top-level row with its parent label. Both follow from the data.

### Obsidian identity

Top-level native IDs keep the exact form `path#fp=<fingerprint>#line=<n>`, so stored session
attribution is unaffected. A child appends `#ctx=<parent task fingerprint>`. A child's ID
therefore changes when its parent is retitled. `ctx` is non-authoritative: `matches()` stays
fingerprint-only, and selection among duplicates narrows by `ctx` before applying the line
hint (exact on writes, nearest on reads).

### Adding a child

A new Obsidian child is inserted at the end of its parent's subtree, after the last descendant or
note line. Its indent is the parent's indent plus one unit: the step to the shallowest list item
already under the parent, else the parent's own step from its enclosing task, else a tab.

### Delete safety

Deleting a task removes its whole nested block. The confirmation states the descendant count,
or says subtasks may be deleted when the count is unknown. Cut is disabled for such tasks
because cut deletes. The message derives from the provider-reported count, never from the
visible rows.

### Concurrency non-guarantees

Writes read, validate, re-read, byte-compare, then replace the file under file coordination.
Obsidian and Obsidian Sync do not use file coordination, so a microsecond window remains
between the compare and the replace. There is no undo for a delete or move.

## Consequences

- Checkboxes nested under plain bullets now appear as top-level rows labeled with the bullet
  text. This is an intentional behavior change and needs a release-note line.
- Accepted residual risks: the count in the dialog reflects the last parse; a parent and child
  with identical text whose line hint shifts exactly onto the other copy can be mis-selected.
- Local-provider subtasks, re-parenting, and undo are out of scope.
