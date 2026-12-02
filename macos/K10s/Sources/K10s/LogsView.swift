import K10sCore
import SwiftUI

/// Following logs of the selected pod (T5).
struct LogsView: View {
    let row: Row
    var tab: TabModel
    @Environment(EngineClient.self) private var engine

    @State private var names: [String] = []
    /// "" = all containers.
    @State private var container = ""
    @State private var containersLoaded = false
    @State private var follow = true
    @State private var previous = false
    @State private var timestamps = false
    @State private var wrap = true
    @State private var find = ""
    @State private var lines: [LogLine] = []
    @State private var nextID = 0
    @State private var status = "Following. Last 500 lines, then new lines as they arrive."

    private struct Key: Hashable {
        var uid: String, container: String, previous: Bool, timestamps: Bool, follow: Bool, loaded: Bool
    }
    private var key: Key {
        Key(uid: row.uid, container: container, previous: previous, timestamps: timestamps, follow: follow, loaded: containersLoaded)
    }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Neatline()
            LogLinesView(lines: lines, wrap: wrap, follow: follow, timestamps: timestamps, find: find)
            Neatline()
            footer
        }
        .task(id: row.uid) { await loadContainers() }
        .task(id: key) { await stream() }
        .onChange(of: tab.presetContainer) {
            if let p = tab.presetContainer { container = p; tab.presetContainer = nil }
        }
    }

    private var bar: some View {
        LogBar(follow: $follow, previous: $previous, timestamps: $timestamps, wrap: $wrap, find: $find) {
            if names.count > 1 {
                Picker("", selection: $container) {
                    Text("All containers").tag("")
                    ForEach(names, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        }
    }

    private var footer: some View { LogFooter(status: status, count: lines.count) }

    // MARK: engine

    private func loadContainers() async {
        containersLoaded = false
        names = []
        let p = InspectorContainersParams(context: row.context, namespace: row.namespace ?? "", name: row.name)
        if let r: PodContainersResult = try? await engine.request(Method.podContainers, p) {
            names = r.containers + r.initContainers
            container = r.containers.first ?? names.first ?? ""
            if let p = tab.presetContainer, names.contains(p) { container = p }
        } else {
            container = ""
        }
        tab.presetContainer = nil
        containersLoaded = true
    }

    private func stream() async {
        guard containersLoaded else { return }
        lines = []
        status = follow ? "Following. Last 500 lines, then new lines as they arrive." : "Not following."
        let all = container.isEmpty && names.count > 1
        let params = InspectorLogsParams(
            context: row.context, namespace: row.namespace ?? "", pod: row.name,
            container: container.isEmpty ? nil : container, allContainers: all ? true : nil,
            previous: previous, tailLines: 500, follow: follow, timestamps: timestamps)
        do {
            for try await event in try await engine.subscribe(Method.logsSubscribe, params: params) {
                switch event.name {
                case EventName.lines:
                    guard let l = try? event.decode(Lines.self) else { continue }
                    for t in l.lines { lines.append(LogLine(id: nextID, text: t)); nextID += 1 }
                    if lines.count > 20_000 { lines.removeFirst(lines.count - 20_000) }
                case EventName.end:
                    let e = try? event.decode(End.self)
                    status = e?.error ?? "Stream ended."
                default:
                    break
                }
            }
            if !Task.isCancelled, status.hasPrefix("Following") { status = "Stream ended." }
        } catch {
            if !Task.isCancelled { status = error.localizedDescription }
        }
    }
}

/// PodContainersParams has no public initialiser in K10sCore, so the request body is built here.
struct InspectorContainersParams: Encodable {
    let context: String
    let namespace: String
    let name: String
}
