# ADR 0010: Resizable inspector and sidebar

- **Status:** Accepted
- **Date:** 2026-12-07
- **Code:** `macos/K10s/Sources/K10s/MainWindow.swift`, `macos/K10s/Sources/K10s/ShellChrome.swift`, `macos/K10s/Sources/K10s/PaneResizer.swift` (new), `macos/K10s/Sources/K10sCore/PaneWidths.swift` (new), `macos/K10s/Sources/K10s/InspectorPane.swift` (doc comment only)
- **Builds on:** ADR 0003 (main window layout), ADR 0009 (parent logs)
- **Werkbank:** proposal #10, revision 0

## Context

The main window is one `HStack` in `MainWindow.swift`: kinds sidebar, list (or overview), inspector. Both side panes had fixed widths. The sidebar was `.frame(width: 208)` (`ShellChrome.swift`, `KindsSidebar`). The inspector was `.frame(width: tab.inspectorTab == .logs ? 720 : 480)` (`MainWindow.swift`). Long log lines, wide YAML and describe output get cut or wrapped at 480/720 px, and on a large display the list keeps space it does not need; on a small one the 720 px logs pane squeezes the list. The owner wants to drag the inner panels, such as the log and describe panel, to the size they need.

## Decision

1. **A drag handle on the existing neatline.** New `PaneResizer` view: the 1 px `Hy.neatline` stays as drawn, with an invisible 7 px hit area centred on it. Hovering shows the `resizeLeftRight` cursor; dragging changes the width live. No `HSplitView`/`NSSplitView`: those draw their own divider and do not fit the 1 px neatline or the per-mode widths below.
2. **Inspector.** Its width comes from the handle instead of the constant. Two remembered widths, as before: one for Logs (default 720) and one for Describe, YAML and Events (default 480), so switching to logs still widens the pane.
3. **Sidebar.** Same handle on its right neatline; default 208.
4. **Limits** (`K10sCore/PaneWidths.swift`). Inspector 320 px minimum; sidebar 160 to 360 px. The list keeps at least 360 px: the inspector maximum is the pane row's width minus the space the sidebar takes (0 when hidden) minus 360. A width stored on a larger display is clamped when shown, not overwritten.
5. **Remembered between launches, app-wide.** `@AppStorage` keys `pane.inspector.width`, `pane.inspector.logsWidth`, `pane.sidebar.width`. App-wide, not per tab or per window: every window opens with the last width you dragged.
6. **Reset.** Double-clicking a handle resets that pane to its default.

Size: 1 ticket, about 120 lines of Swift plus a unit test of the clamping functions. No engine or protocol change.

## Later, not in this decision

- Resizing the pod strip or splitting logs and describe vertically inside the inspector: if the owner wants two inspector views at once.
- Per-tab or per-context-set widths: only if one global width turns out wrong in practice.
- Keyboard shortcuts to grow or shrink panes, or a View menu "Reset pane sizes": if double-click proves hard to find.
- Collapsing a pane by dragging it below its minimum: the sidebar and inspector already have toggles.

## Consequences

- **Infra, security, cost, operations:** none. Three numbers in the app's UserDefaults.
- **Behaviour:** first launch looks exactly as before (same defaults).
