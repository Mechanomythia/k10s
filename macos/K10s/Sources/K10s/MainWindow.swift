import AppKit
import K10sCore
import SwiftUI

/// Per-window root: resolves the tab's scope (first window: kubeconfig's current context), then shows the main window.
struct WindowRoot: View {
    @Binding var scope: TabScope?
    @Environment(EngineClient.self) private var engine
    @State private var noContexts = false
    @State private var loadError: String?

    var body: some View {
        Group {
            if let scope {
                MainWindow(scope: scope)
                    .id(scope)
                    .environment(\.replaceScope, { self.scope = $0 })
            } else if let message = engine.errorMessage ?? loadError {
                EngineErrorView(message: message)
            } else if noContexts {
                NoKubeconfigView()
            } else {
                Hy.sky
            }
        }
        .frame(minWidth: 900, minHeight: 560)
        .background(Hy.sky)
        .environment(\.colorScheme, .dark)
        .navigationTitle(scope?.displayName ?? "k10s")
        .background(WindowAccessor(title: scope?.displayName ?? "k10s"))
        .task(id: engine.restarts) {
            guard scope == nil else { return }
            loadError = nil
            let list: [ContextInfo]
            do {
                let r: ContextsListResult = try await engine.request(Method.contextsList, Empty())
                list = r.contexts
            } catch {
                loadError = error.localizedDescription
                return
            }
            if let c = list.first(where: { $0.current }) ?? list.first {
                scope = TabScope(contexts: [c.name])
            } else {
                noContexts = true
            }
        }
    }
}

/// Sets native tabbing and the window title.
struct WindowAccessor: NSViewRepresentable {
    let title: String

    final class Hook: NSView {
        var title = ""
        private var joined = false

        override func viewDidMoveToWindow() {
            apply()
            joinTabs()
        }

        func apply() {
            guard let w = window else { return }
            w.tabbingMode = .preferred
            w.tabbingIdentifier = WindowAccessor.tabbingID
            w.title = title
        }

        /// SwiftUI shows a new window before this view can set its tabbing mode, so macOS
        /// opens it as a separate window. Attach it once, explicitly, to the frontmost other
        /// k10s window's tab group.
        private func joinTabs() {
            guard !joined, let w = window else { return }
            joined = true
            DispatchQueue.main.async { [weak w] in
                MainActor.assumeIsolated {
                    guard let w else { return }
                    let host = NSApp.orderedWindows.first { other in
                        other !== w && other.isVisible
                            && other.tabbingIdentifier == WindowAccessor.tabbingID
                            && !(other.tabbedWindows?.contains(w) ?? false)
                    }
                    guard let host else { return }
                    host.addTabbedWindow(w, ordered: .above)
                    w.makeKeyAndOrderFront(nil)
                }
            }
        }
    }

    static let tabbingID = "k10s.main"

    func makeNSView(context: Context) -> Hook { Hook() }
    func updateNSView(_ view: Hook, context: Context) {
        view.title = title
        view.apply()
    }
}

struct MainWindow: View {
    @Environment(EngineClient.self) private var engine
    @Environment(\.openWindow) private var openWindow
    @State private var tab: TabModel
    // Pane widths, app-wide and kept between launches (ADR 0010).
    @AppStorage("pane.sidebar.width") private var sidebarWidth = Double(PaneWidths.sidebarDefault)
    @AppStorage("pane.inspector.width") private var inspectorWidth = Double(PaneWidths.inspectorDefault)
    @AppStorage("pane.inspector.logsWidth") private var inspectorLogsWidth = Double(PaneWidths.inspectorLogsDefault)

    init(scope: TabScope) {
        _tab = State(initialValue: TabModel(scope: scope))
    }

    var body: some View {
        VStack(spacing: 0) {
            ToolbarView(tab: tab)
            Neatline()
            GeometryReader { geo in
                let sidebar = tab.sidebarVisible ? PaneWidths.sidebar(CGFloat(sidebarWidth)) + 1 : 0
                let logs = tab.inspectorTab == .logs
                let zoomed = tab.inspectorZoomed && tab.inspectorOpen && !tab.showingOverview
                let clampInspector: (CGFloat) -> CGFloat = { PaneWidths.inspector($0, window: geo.size.width, sidebar: sidebar) }
                HStack(spacing: 0) {
                    if zoomed {
                        // ADR 0011: the inspector alone fills the pane row; the drag widths stay as they were.
                        InspectorPane(tab: tab)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        if tab.sidebarVisible {
                            KindsSidebar(tab: tab)
                                .frame(width: PaneWidths.sidebar(CGFloat(sidebarWidth)))
                            PaneResizer(width: $sidebarWidth, grows: 1, reset: PaneWidths.sidebarDefault,
                                        clamp: PaneWidths.sidebar)
                        }
                        if tab.showingOverview {
                            OverviewPane(tab: tab)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            LevelsView(tab: tab)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        if tab.inspectorOpen && !tab.showingOverview {
                            PaneResizer(width: logs ? $inspectorLogsWidth : $inspectorWidth, grows: -1,
                                        reset: logs ? PaneWidths.inspectorLogsDefault : PaneWidths.inspectorDefault,
                                        clamp: clampInspector)
                            InspectorPane(tab: tab)
                                .frame(width: clampInspector(CGFloat(logs ? inspectorLogsWidth : inspectorWidth)))
                        }
                    }
                }
            }
            Neatline()
            StatusBar(tab: tab)
        }
        .background(Hy.sky)
        .background(WindowKeys(tab: tab))
        .overlay(alignment: .top) {
            if tab.commandBarOpen { CommandBar(tab: tab) }
        }
        .sheet(isPresented: $tab.newTabOpen) { NewTabSheet(tab: tab) }
        .sheet(item: $tab.pendingAction) { PendingActionSheet(pending: $0) }
        .focusedSceneValue(\.tabModel, tab)
        .onAppear { tab.openScope = { openWindow(value: $0) } }
        .onChange(of: tab.namespace) { tab.clearStack() }
        .task(id: engine.restarts) { tab.engine = engine; await tab.load(engine) }
        .task(id: engine.restarts) { await tab.watchNamespaces(engine) }
    }
}

// MARK: - Menu commands

private struct TabModelKey: FocusedValueKey { typealias Value = TabModel }

extension FocusedValues {
    var tabModel: TabModel? {
        get { self[TabModelKey.self] }
        set { self[TabModelKey.self] = newValue }
    }
}

struct ShellCommands: Commands {
    @FocusedValue(\.tabModel) private var tab

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { tab?.newTabOpen = true }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(tab == nil)
        }
        CommandMenu("Actions") {
            if let tab { RowActionItems(tab: tab) } else { Text("No tab") }
        }
        CommandGroup(after: .sidebar) {
            Button(tab?.sidebarVisible == false ? "Show Kinds" : "Hide Kinds") { tab?.sidebarVisible.toggle() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(tab == nil)
            Button(tab?.inspectorZoomed == true ? "Unzoom Inspector" : "Zoom Inspector") { tab?.toggleZoom() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(tab?.inspectorOpen != true || tab?.showingOverview == true)
        }
        CommandGroup(after: .windowArrangement) {
            ForEach(1...9, id: \.self) { n in
                Button("Tab \(n)") {
                    if let ws = NSApp.keyWindow?.tabbedWindows, ws.indices.contains(n - 1) {
                        ws[n - 1].makeKeyAndOrderFront(nil)
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: .command)
            }
        }
    }
}

// MARK: - Replacing a tab's scope in place (`:ctx` and `:set` without ⌘)

private struct ReplaceScopeKey: EnvironmentKey {
    static let defaultValue: (TabScope) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Replaces this window's scope; the main window is rebuilt for the new contexts.
    var replaceScope: (TabScope) -> Void {
        get { self[ReplaceScopeKey.self] }
        set { self[ReplaceScopeKey.self] = newValue }
    }
}

/// The engine could not be reached or did not answer: say so instead of pretending there are no contexts.
struct EngineErrorView: View {
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: Hy.s4) {
            StarGlyph(state: .failed, size: 20)
            Text("k10s could not read your contexts")
                .font(Hy.display(24)).foregroundStyle(Hy.starlight)
            Text(message)
                .font(Hy.mono(12)).foregroundStyle(Hy.faint)
                .textSelection(.enabled)
                .padding(.horizontal, Hy.s4).padding(.vertical, Hy.s3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Hy.skyRaised)
                .overlay(Rectangle().strokeBorder(Hy.neatline, lineWidth: 1))
            Text("Quit and reopen k10s. If it happens again, run the engine from Terminal to see its log: Contents/Resources/bin/k10s-engine inside the app.")
                .font(Hy.ui(14)).foregroundStyle(Hy.dust)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.horizontal, 48).padding(.vertical, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Hy.sky)
    }
}
