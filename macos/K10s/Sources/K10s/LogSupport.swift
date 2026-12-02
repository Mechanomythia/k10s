import SwiftUI

// What LogsView and ParentLogsView share: line styling, find, the toggles bar, the line list and the footer.

struct LogLine: Identifiable {
    let id: Int
    let text: String
    /// Short pod name shown before the line in the combined view; empty otherwise.
    var tag = ""
}

/// Error and warning lines coloured, timestamp dimmed, find matches highlighted.
func styledLogLine(_ s: String, timestamps: Bool, find: String) -> AttributedString {
    var a = AttributedString(s)
    let lower = s.lowercased()
    let color: Color = ["error", "fatal", "panic"].contains(where: { lower.contains($0) }) ? Hy.classM
        : lower.contains("warn") ? Hy.classK : Hy.starlight
    a.foregroundColor = color
    if timestamps, let sp = s.firstIndex(of: " "),
       let lo = AttributedString.Index(s.startIndex, within: a), let hi = AttributedString.Index(sp, within: a) {
        a[lo..<hi].foregroundColor = Hy.faint
    }
    if !find.isEmpty {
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

/// The toggles and the find field; `leading` holds what only one view has (container or mode picker).
struct LogBar<Leading: View>: View {
    @Binding var follow: Bool
    @Binding var previous: Bool
    @Binding var timestamps: Bool
    @Binding var wrap: Bool
    @Binding var find: String
    @ViewBuilder var leading: Leading
    @FocusState private var findFocused: Bool

    var body: some View {
        HStack(spacing: Hy.s3) {
            leading
            Toggle("Follow", isOn: $follow)
            Toggle("Previous run", isOn: $previous)
            Toggle("Timestamps", isOn: $timestamps)
            Toggle("Wrap", isOn: $wrap)
            Spacer(minLength: 0)
            TextField("Find", text: $find)
                .textFieldStyle(.plain).font(Hy.mono(12)).foregroundStyle(Hy.starlight)
                .focused($findFocused)
                .padding(.horizontal, Hy.s2).frame(width: 120, height: 24)
                .overlay(RoundedRectangle(cornerRadius: Hy.r1).strokeBorder(Hy.neatlineStrong, lineWidth: 1))
            Button("") { findFocused = true }.keyboardShortcut("f").opacity(0).frame(width: 0, height: 0)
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
    let find: String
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
                            Text(styledLogLine(l.text, timestamps: timestamps, find: find))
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
    let count: Int

    var body: some View {
        HStack(spacing: Hy.s2) {
            if status.hasPrefix("Following") { StarGlyph(state: .building, size: 9) }
            Text(status).font(Hy.mono(11.5)).foregroundStyle(Hy.faint).lineLimit(1)
            Spacer()
            Text("\(count) lines").font(Hy.mono(11.5)).foregroundStyle(Hy.faint)
        }
        .padding(.horizontal, Hy.s3).padding(.vertical, Hy.s2)
    }
}
