import K10sCore
import SwiftUI

// What LogsView and ParentLogsView share: line styling, the filter, the toggles bar, the line list and the footer.

struct LogLine: Identifiable {
    let id: Int
    let text: String
    /// Short pod name shown before the line in the combined view; empty otherwise.
    var tag = ""
    /// Full pod name, for pod: in the filter; empty in a single-pod view.
    var pod = ""
}

/// Error and warning lines coloured, timestamp dimmed, the filter's words highlighted.
func styledLogLine(_ s: String, timestamps: Bool, highlights: [String]) -> AttributedString {
    var a = AttributedString(s)
    switch logLevel(s) {
    case .error: a.foregroundColor = Hy.classM
    case .warn: a.foregroundColor = Hy.classK
    case .info: a.foregroundColor = Hy.starlight
    }
    if timestamps, let sp = s.firstIndex(of: " "),
       let lo = AttributedString.Index(s.startIndex, within: a), let hi = AttributedString.Index(sp, within: a) {
        a[lo..<hi].foregroundColor = Hy.faint
    }
    for find in highlights where !find.isEmpty {
        var from = s.startIndex
        while from < s.endIndex, let r = s.range(of: find, options: .caseInsensitive, range: from..<s.endIndex) {
            if let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) {
                a[lo..<hi].backgroundColor = Hy.classG.opacity(0.35)
            }
            from = r.upperBound
        }
    }
    return a
}

/// The filter query of a log view (ADR 0011): the last query that parsed keeps applying while the text does not.
struct LogFilter {
    private(set) var query = LogQuery()
    private(set) var error: String?

    mutating func update(_ text: String) {
        do {
            query = try LogQuery.parse(text)
            error = nil
        } catch {
            self.error = (error as? LogQueryError)?.message ?? error.localizedDescription
        }
    }

    /// The lines the query keeps; `pod` gives a line's pod, `container` its container.
    func apply(_ lines: [LogLine], pod: (LogLine) -> String, container: (LogLine) -> String) -> [LogLine] {
        guard !query.isEmpty else { return lines }
        return lines.filter { query.matches(text: $0.text, pod: pod($0), container: container($0)) }
    }
}

/// The toggles and the filter field; `leading` holds what only one view has (container or mode picker).
struct LogBar<Leading: View>: View {
    @Binding var follow: Bool
    @Binding var previous: Bool
    @Binding var timestamps: Bool
    @Binding var wrap: Bool
    @Binding var filter: String
    /// The filter does not parse: the field shows it.
    var invalid = false
    @ViewBuilder var leading: Leading
    @FocusState private var filterFocused: Bool

    var body: some View {
        HStack(spacing: Hy.s3) {
            leading
            Toggle("Follow", isOn: $follow)
            Toggle("Previous run", isOn: $previous)
            Toggle("Timestamps", isOn: $timestamps)
            Toggle("Wrap", isOn: $wrap)
            Spacer(minLength: 0)
            TextField("Filter, e.g. error -healthz", text: $filter)
                .textFieldStyle(.plain).font(Hy.mono(12)).foregroundStyle(Hy.starlight)
                .focused($filterFocused)
                .padding(.horizontal, Hy.s2).frame(width: 260, height: 24)
                .overlay(RoundedRectangle(cornerRadius: Hy.r1).strokeBorder(invalid ? Hy.classM : Hy.neatlineStrong, lineWidth: 1))
                .help("Words, \"phrases\", /regex/, -exclude, AND, OR, NOT, ( ), pod:, container:, level:error|warn|info")
            Button("") { filterFocused = true }.keyboardShortcut("f").opacity(0).frame(width: 0, height: 0)
        }
        .toggleStyle(.checkbox)
        .font(Hy.ui(12.5))
        .foregroundStyle(Hy.dust)
        .padding(.horizontal, Hy.s3).padding(.vertical, Hy.s2)
    }
}

/// The scrolling lines; follows the bottom while `follow` is on and the bottom is in view.
struct LogLinesView: View {
    let lines: [LogLine]
    let wrap: Bool
    let follow: Bool
    let timestamps: Bool
    let highlights: [String]
    /// Characters the tag is padded to; 0 shows no tag.
    var tagWidth = 0
    @State private var atBottom = true

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(wrap ? .vertical : [.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { l in
                        HStack(alignment: .firstTextBaseline, spacing: Hy.s2) {
                            if tagWidth > 0 {
                                Text(l.tag.padding(toLength: tagWidth, withPad: " ", startingAt: 0)).foregroundStyle(Hy.faint)
                            }
                            Text(styledLogLine(l.text, timestamps: timestamps, highlights: highlights))
                        }
                        .font(Hy.mono(12))
                        .fixedSize(horizontal: !wrap, vertical: true)
                        .frame(maxWidth: wrap ? .infinity : nil, alignment: .leading)
                        .textSelection(.enabled)
                        .onAppear { if l.id == lines.last?.id { atBottom = true } }
                        .onDisappear { if l.id == lines.last?.id { atBottom = false } }
                    }
                }
                .padding(Hy.s3)
            }
            .onChange(of: lines.count) {
                if follow, atBottom, let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }
}

struct LogFooter: View {
    let status: String
    /// Lines shown.
    let count: Int
    /// Lines held; more than `count` while a filter hides some.
    var total: Int? = nil
    /// Why the filter does not parse.
    var filterError: String? = nil

    var body: some View {
        HStack(spacing: Hy.s2) {
            if let filterError {
                Text(filterError).font(Hy.mono(11.5)).foregroundStyle(Hy.classM).lineLimit(1)
            } else {
                if status.hasPrefix("Following") { StarGlyph(state: .building, size: 9) }
                Text(status).font(Hy.mono(11.5)).foregroundStyle(Hy.faint).lineLimit(1)
            }
            Spacer()
            Text(countText).font(Hy.mono(11.5)).foregroundStyle(Hy.faint)
        }
        .padding(.horizontal, Hy.s3).padding(.vertical, Hy.s2)
    }

    private var countText: String {
        let n = count.formatted()
        guard let total, total != count else { return "\(n) lines" }
        return "\(n) of \(total.formatted()) lines"
    }
}
