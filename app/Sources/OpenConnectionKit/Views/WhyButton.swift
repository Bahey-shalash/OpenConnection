import SwiftUI
import PolicyCore

/// "Why?" beside a connection: which list or rule decides about it, and what would happen without that.
struct WhyButton: View {
    @Environment(ConfigurationMirror.self) private var mirror
    let connection: MonitorConnection
    @State private var isShown = false
    @State private var reason: ConnectionReason?
    @State private var problem: String?

    var body: some View {
        Button("Why?") { isShown = true }
            .accessibilityLabel(Text(verbatim: tr("Why? %@", connection.displayHost)))
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                WhyContent(connection: connection, reason: reason, problem: problem).padding(Theme.Spacing.pt16).frame(width: 340, alignment: .leading)
                    .task { await read() }
            }
    }
    private func read() async {
        do {
            reason = try await mirror.reason(for: connection)
            problem = nil
        } catch { problem = ServiceText.describe(error: error) }
    }
}

/// The answer to "Why?", or why there is none.
struct WhyContent: View {
    let connection: MonitorConnection
    let reason: ConnectionReason?
    let problem: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AppAndPlace(path: connection.processPath, place: connection.displayHost)
            Divider()
            if let reason {
                Text(verbatim: reason.title).fontWeight(.medium).foregroundStyle(reason.access.action.tint).fixedSize(horizontal: false, vertical: true)
                ForEach(reason.details, id: \.self) { Text(verbatim: $0).font(.callout).fixedSize(horizontal: false, vertical: true) }
                Text("This is what your rules say now.").font(.callout).foregroundStyle(.secondary)
            } else if let problem {
                Text(verbatim: problem).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }
}
