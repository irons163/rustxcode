import SwiftUI

struct NavigatorArea: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        VStack(spacing: 0) {
            NavigatorTabBar()
            Divider()
            Group {
                switch ws.navigator {
                case .project: ProjectNavigator()
                case .sourceControl: SourceControlNavigator()
                case .symbol: SymbolNavigator()
                case .find: FindNavigator()
                case .issue: IssueNavigator()
                case .test: TestNavigator()
                case .debug: DebugNavigator()
                case .breakpoint: BreakpointNavigator()
                case .report: ReportNavigator()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct NavigatorTabBar: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        HStack(spacing: 0) {
            ForEach(NavigatorKind.allCases) { kind in
                Button {
                    ws.navigator = kind
                } label: {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 13))
                        .symbolVariant(ws.navigator == kind ? .fill : .none)
                        .foregroundStyle(ws.navigator == kind ? Color.accentColor : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .contentShape(Rectangle())
                        .overlay(alignment: .topTrailing) { badge(for: kind) }
                }
                .buttonStyle(.plain)
                .iconHelp("\(kind.title) Navigator (⌘\(kind.rawValue + 1))")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func badge(for kind: NavigatorKind) -> some View {
        if kind == .issue, ws.issues.errorCount + ws.issues.warningCount > 0 {
            Circle()
                .fill(ws.issues.errorCount > 0 ? Color.xcodeError : Color.xcodeWarning)
                .frame(width: 5, height: 5)
                .offset(x: -4, y: 4)
        }
        if kind == .debug, ws.debugger.isActive {
            Circle().fill(Color.accentColor).frame(width: 5, height: 5).offset(x: -4, y: 4)
        }
    }
}

/// Bottom bar used by every navigator.
struct NavigatorBottomBar<Leading: View, Trailing: View>: View {
    @Binding var filter: String
    var prompt = "Filter"
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 6) {
                leading
                NavigatorFilterField(text: $filter, prompt: prompt)
                trailing
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
    }
}

extension NavigatorBottomBar where Leading == EmptyView {
    init(filter: Binding<String>, prompt: String = "Filter", @ViewBuilder trailing: () -> Trailing) {
        _filter = filter
        self.prompt = prompt
        leading = EmptyView()
        self.trailing = trailing()
    }
}

extension NavigatorBottomBar where Leading == EmptyView, Trailing == EmptyView {
    init(filter: Binding<String>, prompt: String = "Filter") {
        _filter = filter
        self.prompt = prompt
        leading = EmptyView()
        trailing = EmptyView()
    }
}
