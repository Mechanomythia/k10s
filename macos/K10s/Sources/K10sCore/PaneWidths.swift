import CoreGraphics

/// Defaults and limits for the resizable side panes (ADR 0010). The widths themselves live in
/// UserDefaults; a width stored on a larger display is clamped when shown, not overwritten.
public enum PaneWidths {
    public static let sidebarDefault: CGFloat = 208
    public static let sidebarMin: CGFloat = 160
    public static let sidebarMax: CGFloat = 360
    public static let inspectorDefault: CGFloat = 480
    public static let inspectorLogsDefault: CGFloat = 720
    public static let inspectorMin: CGFloat = 320
    /// The list in the middle never gets narrower than this.
    public static let listMin: CGFloat = 360

    public static func sidebar(_ width: CGFloat) -> CGFloat {
        min(max(width, sidebarMin), sidebarMax)
    }

    /// `window` is the width of the pane row; `sidebar` the space the sidebar takes there (0 when hidden).
    public static func inspector(_ width: CGFloat, window: CGFloat, sidebar: CGFloat) -> CGFloat {
        let maximum = max(inspectorMin, window - sidebar - listMin)
        return min(max(width, inspectorMin), maximum)
    }
}
