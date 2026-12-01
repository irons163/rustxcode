import SwiftUI

/// ⇧⌘O Open Quickly: fuzzy search over files and symbols.
struct OpenQuicklyView: View {
    @Environment(Workspace.self) private var ws
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool

    struct Result: Identifiable {
        var id: String
        var title: String
        var subtitle: String
        var url: URL
        var range: NSRange?
        var kind: OutlineSymbol.Kind?
        var score: Int
        var matched: [Int]
    }

    private var results: [Result] { Self.search(query, in: ws) }

    /// Files and symbols matching `query` (fuzzy), best first; open tabs when empty.
    static func search(_ query: String, in ws: Workspace) -> [Result] {
        guard !query.isEmpty else {
            // Recently opened documents first, like Xcode.
            return ws.tabs.compactMap { tab -> Result? in
                guard case .file(let url) = tab.content else { return nil }
                return Result(id: url.path, title: url.lastPathComponent, subtitle: url.deletingLastPathComponent().relativePath(from: ws.rootURL),
                              url: url, kind: nil, score: 0, matched: [])
            }
        }
        var out: [Result] = []
        let parts = query.split(separator: ":")
        let q = String(parts.first ?? "")
        for file in ws.fileTree?.allFiles() ?? [] {
            if let m = Fuzzy.match(q, in: file.name) {
                out.append(Result(id: file.url.path, title: file.name, subtitle: file.url.deletingLastPathComponent().relativePath(from: ws.rootURL),
                                  url: file.url, kind: nil, score: m.score + 5, matched: m.indices))
            }
        }
        for (url, symbols) in ws.symbolIndex {
            for s in symbols.flatMap({ $0.flattened() }) where s.kind != .mark && s.kind != .impl {
                if let m = Fuzzy.match(q, in: s.name) {
                    out.append(Result(id: url.path + s.id, title: s.name, subtitle: url.lastPathComponent,
                                      url: url, range: s.nameRange, kind: s.kind, score: m.score, matched: m.indices))
                }
            }
        }
        return Array(out.sorted { $0.score != $1.score ? $0.score > $1.score : $0.title.count < $1.title.count }.prefix(60))
    }

    var body: some View {
        let list = results
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 20)).foregroundStyle(.secondary)
                TextField("Open Quickly", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 22, weight: .light))
                    .focused($focused)
                    .onSubmit { open(list) }
                    .onKeyPress(.downArrow) { selected = min(selected + 1, max(0, list.count - 1)); return .handled }
                    .onKeyPress(.upArrow) { selected = max(selected - 1, 0); return .handled }
                    .onExitCommand { ws.showOpenQuickly = false }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            if !list.isEmpty {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { idx, r in
                                row(r, selected: idx == selected)
                                    .id(idx)
                                    .onTapGesture { selected = idx; open(list) }
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: min(CGFloat(list.count) * 40 + 12, 420))
                    .onChange(of: selected) { _, s in proxy.scrollTo(s) }
                }
            }
        }
        .frame(width: 640)
        .background(RoundedRectangle(cornerRadius: 14).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        .onAppear { focused = true; selected = 0 }
        .onChange(of: query) { _, _ in selected = 0 }
    }

    private func row(_ r: Result, selected: Bool) -> some View {
        HStack(spacing: 10) {
            if let k = r.kind { k.badge } else { FileIcon(url: r.url, size: 16) }
            VStack(alignment: .leading, spacing: 1) {
                Text(highlight(r.title, r.matched)).font(.system(size: 13))
                Text(r.subtitle).font(.system(size: 11)).foregroundStyle(selected ? .primary : .secondary).lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor.opacity(0.25) : .clear))
        .contentShape(Rectangle())
    }

    private func highlight(_ s: String, _ indices: [Int]) -> AttributedString {
        var a = AttributedString(s)
        let utf16 = Array(s.utf16)
        for i in indices where i < utf16.count {
            let ns = NSRange(location: i, length: 1)
            if let r = Range(ns, in: s), let ar = Range(r, in: a) { a[ar].font = .system(size: 13, weight: .bold) }
        }
        return a
    }

    private func open(_ list: [Result]) {
        guard selected < list.count else { return }
        let r = list[selected]
        ws.showOpenQuickly = false
        let parts = query.split(separator: ":")
        if r.range == nil, parts.count > 1, let line = Int(parts[1]) {
            ws.openFile(r.url, permanent: true, line: line - 1, focus: true)
        } else {
            ws.openFile(r.url, permanent: true, selecting: r.range, focus: true)
        }
    }
}
