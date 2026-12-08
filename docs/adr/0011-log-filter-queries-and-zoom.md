# ADR 0011: Log filter queries and full-window logs

- **Status:** Accepted
- **Date:** 2026-12-08
- **Code:** `macos/K10s/Sources/K10sCore/LogQuery.swift` (new), `macos/K10s/Sources/K10s/LogSupport.swift`, `LogsView.swift`, `ParentLogsView.swift`, `InspectorPane.swift`, `MainWindow.swift`, `WindowKeys.swift`, `TabModel.swift`, `macos/K10s/Tests/K10sTests/LogQueryTests.swift` (new)
- **Builds on:** ADR 0009 (parent logs), ADR 0010 (resizable panes)
- **Werkbank:** proposal #11, revision 1

## Context

The log views have one text field, Find (`LogSupport.swift`, `LogBar`). It only highlights a case-insensitive substring (`styledLogLine`); every line stays visible. With up to 20,000 lines in memory (`LogsView.swift`) and dozens of pods in the combined parent view (`ParentLogsView.swift`), you cannot hide noise (health checks, debug lines) or narrow to the lines you care about. The owner wants to include and exclude lines with a query, in the spirit of Google Cloud Logging but simpler.

The inspector is the right pane of one `HStack` in `MainWindow.swift`. Since ADR 0010 you can drag it wider, but never past the list's 360 px minimum, so logs never get the full window.

## Decision

### A. Filter queries

1. **Find becomes Filter.** The field in `LogBar` is renamed Filter (placeholder `Filter, e.g. error -healthz`), widened to 260 px and still focused with ⌘F. There is no separate highlight-only Find field (owner, question 26). Lines that do not match are hidden; positive terms stay highlighted in the lines that remain. An empty query shows everything, as today.
2. **Grammar** (case-insensitive throughout):
   ```
   query   = or
   or      = and { "OR" and }
   and     = unary { ["AND"] unary }      ; juxtaposition means AND
   unary   = ("NOT" | "-") unary | primary
   primary = "(" or ")" | field | atom
   field   = name ":" atom                 ; name: pod | container | level
   atom    = word | "\"" phrase "\"" | "/" regex "/"
   ```
   - `word`, `"phrase"`: substring match. `/regex/`: `NSRegularExpression`, case-insensitive.
   - `AND`, `OR`, `NOT` are operators only in upper case; `or` is a plain word.
   - Precedence is the usual one: NOT, then AND, then OR (`a b OR c` = `(a b) OR c`). Cloud Logging binds OR tighter than AND; we do not, because that surprises people and parentheses cover it.
   - Examples: `error -healthz`, `"connection refused" OR timeout`, `level:error -pod:canary`, `/5\d\d / NOT GET`.
3. **Fields.**
   - `pod:x`: substring of the line's pod tag (combined parent view). In a single-pod view it matches the pod name, so it is true or false for every line.
   - `container:x`: the `[container] ` prefix the engine adds in all-containers mode (`internal/engine/logs.go`); without a prefix, the selected container's name.
   - `level:error|warn|info`: the same rule the line colouring already uses (`error`/`fatal`/`panic`, then `warn`, else info), moved into one function so colour and filter cannot disagree.
   - An unknown field name (`foo:bar`) is an error, not a silent substring match.
4. **Where it runs.** In the app, not the engine: lines are already in memory, and the engine keeps streaming everything so changing the query never restarts a stream. `LogQuery` lives in K10sCore (no UI) with `parse(_:) throws -> LogQuery` and `matches(text:pod:container:) -> Bool`, unit-tested in `LogQueryTests`. The views compute the visible lines from `lines` and the parsed query; 20,000 lines × a short query is well under a frame.
5. **Bad queries.** While the query does not parse (unbalanced quote or parenthesis, bad regex, unknown field), the field gets a `Hy.classM` border, the footer shows the parse error, and the last valid query keeps applying, so the list does not flash empty while you type.
6. **Footer.** `LogFooter` shows `312 of 20,000 lines` while a filter is active, `20,000 lines` otherwise.
7. **Kept per tab.** The query lives in `TabModel.logQuery`, not in view state, so it survives stepping through pods with j/k and switching Combined/Per pod. It is not saved between launches.

### B. Full-window logs

8. **Zoom the inspector.** `TabModel.inspectorZoomed`. When on, `MainWindow` hides the sidebar, the list and both resize handles, and the inspector fills the pane row. The toolbar and status bar stay. It applies to every inspector tab (logs, YAML, describe, events) (owner, question 27).
9. **Toggles.** Key `z` (free in `WindowKeys` and `InspectorPane`) and a button in the inspector header (`Zoom` / `Unzoom`), plus View menu item "Zoom Inspector" with ⌘⇧↩. Esc unzooms first, a second Esc closes the inspector as today. Closing the inspector or opening the overview unzooms.
10. **Not remembered.** Zoom resets when the inspector closes and is not stored; the drag widths of ADR 0010 are untouched, so unzooming restores the exact layout.

**Size:** 2 tickets, one PR each. T1 filter queries: about 300 lines of Swift plus about 150 lines of tests. T2 zoom: about 60 lines. No engine or protocol change.

## Later, not in this decision

- Field matches on JSON log fields (`json.status>=500`): when structured logs are common in the owner's clusters.
- Comparison operators (`>`, `<`, `>=`) and timestamp ranges: needs parsed timestamps; worth it with JSON fields.
- Server-side filtering in the engine: only if client-side filtering is slow, or to fetch more than the 20,000-line window.
- Saved or recent queries: once the same queries get retyped.
- Show-context mode (matches plus N lines around them, or highlight-only): if hiding lines loses needed context.
- Logs in a separate window or native full screen for the inspector: if zoom inside the window is not enough.

## Consequences

- **Infra, security, cost, operations:** none. No new data leaves the app; nothing stored.
- **Behaviour:** Find stops being highlight-only; typing a word now hides other lines. Regex is user input run locally on log text; a pathological regex can slow the view, which is the user's own doing and recovers when edited.
- **Tests:** `LogQueryTests` covers the grammar (precedence, quotes, negation, fields, errors). The zoom is layout only and checked by hand.
