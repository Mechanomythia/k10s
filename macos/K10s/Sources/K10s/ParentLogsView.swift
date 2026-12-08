import K10sCore
import SwiftUI

/// Following the logs of every pod a parent selects (ADR 0009): all lines together, or one tab per pod.
struct ParentLogsView: View {
    let row: Row
    let kind: KindEntry
    @Bindable var tab: TabModel
    @Environment(EngineClient.self) private var engine

    @State private var follow = true
    @State private var previous = false
    @State private var timestamps = false
    @State private var wrap = true
    @State private var filter = LogFilter()
    @State private var combined: [LogLine] = []
    @State private var perPod: [String: [LogLine]] = [:]
    @State private var pods: [PodLog] = []
    @State private var total = 0
    /// The end message once the stream stopped; nil while it runs.
    @State private var ended: String?
    @State private var selected: String?
    @State private var tagWidth = 0
    @State private var nextID = 0

    private struct Key: Hashable {
        var uid: String, previous: Bool, timestamps: Bool, follow: Bool
    }
    private var key: Key { Key(uid: row.uid, previous: previous, timestamps: timestamps, follow: follow) }

    /// The selected pod tab; the first pod until one is chosen.
    private var shown: PodLog? { pods.first { $0.name == selected } ?? pods.first }
    private var held: [LogLine] { tab.logsPerPod ? (shown.flatMap { perPod[$0.name] } ?? []) : combined }
    /// The lines the filter keeps; a line's container is the "[name] " prefix of a multi-container pod.
    private var visible: [LogLine] {
        filter.apply(held, pod: { $0.pod }, container: { LogQuery.containerPrefix(of: $0.text) ?? "" })
    }

    var body: some View {
        VStack(spacing: 0) {
            LogBar(follow: $follow, previous: $previous, timestamps: $timestamps, wrap: $wrap,
                   filter: $tab.logQuery, invalid: filter.error != nil) {
                Picker("", selection: $tab.logsPerPod) {
                    Text("Combined").tag(false)
                    Text("Per pod").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            Neatline()
            if tab.logsPerPod { podTabs }
            let lines = visible
            LogLinesView(lines: lines, wrap: wrap, follow: follow, timestamps: timestamps,
                         highlights: filter.query.highlights, tagWidth: tab.logsPerPod ? 0 : tagWidth)
            Neatline()
            LogFooter(status: status, count: lines.count, total: held.count, filterError: filter.error)
        }
        .onChange(of: tab.logQuery, initial: true) { filter.update(tab.logQuery) }
        .task(id: key) { await stream() }
    }

    private var podTabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Hy.s4) {
                ForEach(pods, id: \.name) { p in
                    Button { selected = p.name } label: {
                        HStack(spacing: Hy.s1) {
                            StarGlyph(state: p.state == "streaming" ? .live : p.error == nil ? .stopped : .failed, size: 9)
                            Text(Self.tag(p.name)).font(Hy.mono(13, 600))
                        }
                        .foregroundStyle(p.name == shown?.name ? Hy.starlight : Hy.dust)
                        .padding(.vertical, Hy.s2)
                        .overlay(alignment: .bottom) {
                            if p.name == shown?.name { Rectangle().fill(Hy.starlight).frame(height: 2) }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(p.name)
                }
            }
            .padding(.horizontal, Hy.s3)
        }
        .overlay(alignment: .bottom) { Neatline() }
    }

    private var status: String {
        if tab.logsPerPod, let e = shown?.error { return e }
        if let ended { return ended }
        guard follow else { return "Not following." }
        let n = pods.filter { $0.state == "streaming" }.count
        let noun = total == 1 ? "pod" : "pods"
        return total > n ? "Following \(n) of \(total) pods." : "Following \(n) \(noun)."
    }

    /// The part of a pod name after the last "-".
    private static func tag(_ pod: String) -> String {
        pod.split(separator: "-").last.map(String.init) ?? pod
    }

    // MARK: engine

    private func stream() async {
        combined = []; perPod = [:]; pods = []; total = 0; ended = nil; tagWidth = 0
        let params = LogsSubscribeParentParams(
            context: row.context, resource: kind.ref, namespace: row.namespace, name: row.name,
            previous: previous ? true : nil, tailLines: 100, follow: follow, timestamps: timestamps ? true : nil)
        do {
            for try await event in try await engine.subscribe(Method.logsSubscribeParent, params: params) {
                switch event.name {
                case EventName.lines:
                    guard let l = try? event.decode(Lines.self), let pod = l.pod else { continue }
                    let tag = Self.tag(pod)
                    tagWidth = max(tagWidth, tag.count)
                    for t in l.lines {
                        let line = LogLine(id: nextID, text: t, tag: tag, pod: pod)
                        nextID += 1
                        combined.append(line)
                        perPod[pod, default: []].append(line)
                    }
                    if combined.count > 20_000 { combined.removeFirst(combined.count - 20_000) }
                    if let n = perPod[pod]?.count, n > 5_000 { perPod[pod]?.removeFirst(n - 5_000) }
                case EventName.pods:
                    guard let p = try? event.decode(Pods.self) else { continue }
                    pods = p.pods
                    total = p.total
                case EventName.end:
                    let e = try? event.decode(End.self)
                    ended = e?.error ?? "Stream ended."
                default:
                    break
                }
            }
            if !Task.isCancelled, ended == nil { ended = "Stream ended." }
        } catch {
            if !Task.isCancelled { ended = error.localizedDescription }
        }
    }
}
