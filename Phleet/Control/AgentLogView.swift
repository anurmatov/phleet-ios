import SwiftUI

/// The tail of one agent's container log, following it while the screen is open.
///
/// The newest line is at the bottom and the view opens there. Lines can be selected, because the
/// reason to read a log on a phone is usually to quote one line of it to someone.
struct AgentLogView: View {

    let agentName: String

    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: AgentLogModel?
    @State private var filter: AgentLogFilter = .all

    var body: some View {
        Group {
            if let model {
                log(model)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(Text("agentLog.title"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if model == nil {
                model = appEnvironment.makeAgentLogModel(agentName: agentName)
            }
            model?.start()
        }
        .onDisappear {
            model?.stop()
        }
    }

    private var levelPicker: some View {
        Picker("agentLog.filter.title", selection: $filter) {
            Text("agentLog.filter.all").tag(AgentLogFilter.all)
            Text("agentLog.filter.error").tag(AgentLogFilter.error)
            Text("agentLog.filter.warn").tag(AgentLogFilter.warn)
            Text("agentLog.filter.info").tag(AgentLogFilter.info)
        }
        .accessibilityIdentifier(AccessibilityIdentifier.agentLogFilter.identifier)
        .accessibilityLabel(AccessibilityIdentifier.agentLogFilter.localizedLabel)
    }

    private func log(_ model: AgentLogModel) -> some View {
        let entries = AgentLogFormatting.entries(in: model.tail).filter(filter.includes)
        return VStack(spacing: 0) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    levelPicker.pickerStyle(.menu)
                } else {
                    levelPicker.pickerStyle(.segmented)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if model.tail.droppedCount > 0 {
                        Text("agentLog.truncated")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(entries) { entry in
                        AgentLogEntryRow(entry: entry)
                    }

                    if entries.isEmpty && !model.tail.lines.isEmpty {
                        Text("agentLog.filter.empty")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    AgentLogStateLine(state: model.state, isEmpty: model.tail.lines.isEmpty)
                        .padding(.top, 8)
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityIdentifier(AccessibilityIdentifier.agentLogReload.identifier)
                .accessibilityLabel(AccessibilityIdentifier.agentLogReload.localizedLabel)
            }
        }
    }
}

struct AgentLogEntryRow: View {
    let entry: LogEntry

    private var tint: Color {
        switch entry.level {
        case .error: .red
        case .warn: .orange
        case .info: .teal
        default: .secondary
        }
    }

    private var accented: Bool { entry.level == .error || entry.level == .warn }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if entry.timestamp != nil || entry.level != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let timestamp = entry.timestamp {
                        Text(verbatim: timestamp).fixedSize()
                    }
                    if let level = entry.level {
                        Text(verbatim: badge(level))
                            .fontWeight(.semibold)
                            .foregroundStyle(tint)
                            .padding(.horizontal, 4)
                            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
                            .accessibilityLabel(Text(levelLabel(level)))
                    }
                    if let source = entry.source {
                        Text(verbatim: source)
                    }
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityIdentifier.agentLogLine.identifier)
            }
            ForEach(entry.lines) { line in
                Text(verbatim: line.text.isEmpty ? " " : line.text)
                    .font(.footnote.monospaced())
                    .foregroundStyle(line.isStack ? .secondary : .primary)
                    .accessibilityIdentifier(AccessibilityIdentifier.agentLogLine.identifier)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, accented ? 8 : 0)
        .padding(.vertical, accented ? 4 : 0)
        .background(accented ? tint.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .overlay(alignment: .leading) {
            if accented {
                Capsule().fill(tint).frame(width: 2)
            }
        }
    }

    private func badge(_ level: LogEntry.Level) -> String {
        switch level {
        case .error: "ERR"
        case .warn: "WRN"
        case .info: "INF"
        case .debug: "DBG"
        }
    }

    private func levelLabel(_ level: LogEntry.Level) -> LocalizedStringKey {
        switch level {
        case .error: "agentLog.filter.error"
        case .warn: "agentLog.filter.warn"
        case .info: "agentLog.filter.info"
        case .debug: "agentLog.level.debug"
        }
    }
}

/// Whether the log is still being followed.
struct AgentLogStateLine: View {

    let state: AgentLogModel.State
    let isEmpty: Bool

    private var messageKey: LocalizedStringKey {
        switch state {
        case .connecting: return "agentLog.state.connecting"
        case .following: return "agentLog.state.following"
        case .ended: return isEmpty ? "agentLog.state.unavailable" : "agentLog.state.ended"
        }
    }

    private var symbolName: String {
        switch state {
        case .connecting: return "ellipsis.circle"
        case .following: return "dot.radiowaves.up.forward"
        case .ended: return "pause.circle"
        }
    }

    var body: some View {
        Label {
            Text(messageKey).font(.footnote)
        } icon: {
            Image(systemName: symbolName)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(AccessibilityIdentifier.agentLogState.identifier)
    }
}
