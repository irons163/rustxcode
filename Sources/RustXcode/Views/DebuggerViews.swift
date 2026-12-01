import SwiftUI

/// Xcode's breakpoint editor: condition, ignore count, actions, automatically continue.
struct BreakpointEditorView: View {
    @Environment(Workspace.self) private var ws
    let breakpointID: UUID

    private var bp: Breakpoint? { ws.breakpoints.first { $0.id == breakpointID } }

    private func binding<T>(_ kp: WritableKeyPath<Breakpoint, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { bp?[keyPath: kp] ?? fallback },
                set: { v in ws.updateBreakpoint(breakpointID) { $0[keyPath: kp] = v } })
    }

    var body: some View {
        if let bp {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "arrowshape.right.fill").foregroundStyle(Color(nsColor: EditorTheme.breakpoint))
                    Text(verbatim: "\(bp.fileURL.lastPathComponent):\(bp.line + 1)").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Toggle("Enabled", isOn: binding(\.isEnabled, true)).toggleStyle(.checkbox).font(.system(size: 11))
                }
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow {
                        Text("Condition").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        TextField("", text: binding(\.condition, ""), prompt: Text("x > 10"))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    GridRow {
                        Text("Ignore").foregroundStyle(.secondary)
                        HStack {
                            TextField("", value: binding(\.ignoreCount, 0), format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 50)
                            Stepper("", value: binding(\.ignoreCount, 0), in: 0...100_000).labelsHidden()
                            Text("times before stopping").foregroundStyle(.secondary)
                        }
                    }
                    GridRow(alignment: .top) {
                        Text("Action").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(bp.actions) { action in
                                ActionRow(breakpointID: breakpointID, action: action)
                            }
                            Menu("Add Action") {
                                ForEach(BreakpointAction.Kind.allCases, id: \.self) { kind in
                                    Button(kind.rawValue) {
                                        ws.updateBreakpoint(breakpointID) { $0.actions.append(BreakpointAction(kind: kind, text: "")) }
                                    }
                                }
                            }
                            .fixedSize()
                        }
                    }
                    GridRow {
                        Text("Options").foregroundStyle(.secondary)
                        Toggle("Automatically continue after evaluating actions", isOn: binding(\.autoContinue, false))
                            .toggleStyle(.checkbox)
                    }
                }
                .font(.system(size: 12))
                Text("Use {expression} in log messages to print values, e.g. “x = {x}”.")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
                HStack {
                    Button("Delete", role: .destructive) {
                        ws.removeBreakpoint(url: bp.fileURL, line: bp.line)
                        ws.closePopover()
                    }
                    Spacer()
                    Button("Done") { ws.closePopover() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
            .frame(width: 420)
        } else {
            Text("Breakpoint removed").padding()
        }
    }

    private struct ActionRow: View {
        @Environment(Workspace.self) private var ws
        let breakpointID: UUID
        let action: BreakpointAction

        var body: some View {
            HStack(spacing: 6) {
                Image(systemName: action.kind == .log ? "text.bubble" : "terminal").foregroundStyle(.secondary)
                TextField(action.kind.rawValue, text: Binding(
                    get: { ws.breakpoints.first { $0.id == breakpointID }?.actions.first { $0.id == action.id }?.text ?? "" },
                    set: { v in ws.updateBreakpoint(breakpointID) { bp in
                        if let i = bp.actions.firstIndex(where: { $0.id == action.id }) { bp.actions[i].text = v }
                    } }))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                Button { ws.updateBreakpoint(breakpointID) { $0.actions.removeAll { $0.id == action.id } } } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.plain).iconHelp("Delete Action")
            }
        }
    }
}

/// Xcode's debug gauges (CPU / Memory / Disk) with a short history graph.
struct DebugGaugesView: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        let m = ws.monitor
        VStack(spacing: 2) {
            GaugeRow(title: "CPU", value: String(format: "%.0f%%", m.cpuPercent), history: m.cpuHistory, maxValue: max(100, m.cpuHistory.max() ?? 100),
                     color: Color(nsColor: NSColor(hex: 0x3B7CF5)))
            GaugeRow(title: "Memory", value: ProcessMonitor.format(bytes: Double(m.memoryBytes)), history: m.memoryHistory,
                     maxValue: max(1, Double(m.peakMemory)), color: Color(nsColor: NSColor(hex: 0x34B35A)))
            GaugeRow(title: "Disk", value: ProcessMonitor.format(bytes: m.diskBytesPerSecond) + "/s", history: [], maxValue: 1,
                     color: Color(nsColor: NSColor(hex: 0xE8892E)))
        }
    }

    private struct GaugeRow: View {
        let title: String
        let value: String
        let history: [Double]
        let maxValue: Double
        let color: Color

        var body: some View {
            HStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.33percent").foregroundStyle(color).font(.system(size: 11))
                Text(title).font(.system(size: 12))
                Spacer()
                Sparkline(values: history, maxValue: maxValue, color: color)
                    .frame(width: 60, height: 14)
                Text(value).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
            }
            .padding(.vertical, 2)
        }
    }
}

struct Sparkline: View {
    let values: [Double]
    let maxValue: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let count = max(values.count, 2)
            Path { p in
                for (i, v) in values.enumerated() {
                    let x = geo.size.width * CGFloat(i) / CGFloat(count - 1)
                    let y = geo.size.height * (1 - CGFloat(min(1, v / max(maxValue, 0.0001))))
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(color, lineWidth: 1.2)
        }
    }
}

/// Alert-style field for adding a watch expression.
struct AddWatchButton: View {
    @Environment(Workspace.self) private var ws
    @State private var show = false
    @State private var expression = ""

    var body: some View {
        Button { show = true } label: { Image(systemName: "plus") }
            .buttonStyle(.borderless)
            .iconHelp("Add Expression…")
            .alert("Add Expression", isPresented: $show) {
                TextField("Expression", text: $expression)
                Button("Add") { ws.debugger.addWatch(expression); expression = "" }
                Button("Cancel", role: .cancel) { expression = "" }
            } message: {
                Text("The expression is evaluated every time the program stops.")
            }
    }
}
