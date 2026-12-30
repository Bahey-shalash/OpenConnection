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
        } catch { problem = errorText(error) }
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
                let earlier = reason.earlier(connection)
                if let earlier {
                    Text(verbatim: earlier).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    Text("What your rules say now:").font(.callout).foregroundStyle(.secondary)
                }
                Text(verbatim: reason.title).fontWeight(.medium).foregroundStyle(reason.access.action.tint).fixedSize(horizontal: false, vertical: true)
                ForEach(reason.details, id: \.self) { Text(verbatim: $0).font(.callout).fixedSize(horizontal: false, vertical: true) }
                if earlier == nil { Text("This is what your rules say now.").font(.callout).foregroundStyle(.secondary) }
                if connection.outcome == .denied {
                    if reason.access == .allow {
                        Text("The next time the app tries, it gets through.").font(.callout).fixedSize(horizontal: false, vertical: true)
                    } else {
                        // Knowing why, the next thing to want is to let it through.
                        AllowMenu(connection: connection)
                    }
                }
            } else if let problem {
                Text(verbatim: problem).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .spoken(reason?.title ?? problem)
    }
}

/// What went wrong, until the person clicks it away.
struct DismissibleProblem: View {
    let text: String
    let dismiss: () -> Void
    init(_ text: String, dismiss: @escaping () -> Void) {
        self.text = text
        self.dismiss = dismiss
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            ProblemText(text)
            Spacer(minLength: 8)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary).frame(width: 20, height: 20).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Close").help("Close")
        }
        .transition(.card)
    }
}
