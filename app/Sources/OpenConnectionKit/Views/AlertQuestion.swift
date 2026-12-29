import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

/// Icon of the connecting program: the enclosing application bundle's icon when there is one, the system's icon for a command-line tool otherwise.
private struct ProcessIcon: View {
    let path: String
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Color.clear
            }
        }
        .frame(width: 48, height: 48)
        .onAppear {
            // Walk up to the .app bundle so a helper inside an application shows the application's icon.
            var url = URL(fileURLWithPath: path)
            var found: URL?
            while url.path != "/" {
                if url.pathExtension == "app" { found = url }
                url.deleteLastPathComponent()
            }
            image = found.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .unixExecutable)
        }
        .accessibilityHidden(true)
    }
}

/// The question of a connection alert, readable in one look: the program, what it wants, and the server, from top to bottom in that order.
struct AlertQuestion: View {
    @Environment(Navigator.self) private var navigator
    let request: AlertRequest
    /// The program has quit since it asked.
    let terminated: Bool
    /// How many other alerts wait behind this one.
    let queuedBehind: Int

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            icon
            VStack(alignment: .leading, spacing: 2) {
                program
                Text(verbatim: AlertPresentation.requestText(for: request)).font(.callout).foregroundStyle(.secondary)
                // The end of a name says whose server it is, so a long one loses its beginning.
                Text(verbatim: request.displayHost).font(.title2.weight(.semibold)).lineLimit(2).truncationMode(.head).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).help(Text(verbatim: request.displayHost))
                Text(verbatim: AlertPresentation.destinationDetail(for: request)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                if terminated { Text("This app has quit.").font(.callout).foregroundStyle(Theme.deny) }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                if queuedBehind > 0 { chip(Text("\(queuedBehind) more…")).help(Text("Other alerts wait behind this one.")) }
                if let attempts = AlertPresentation.attemptsText(for: request) {
                    chip(Text(verbatim: attempts)).help(Text("The app tried again while this alert was open. Your answer goes to every attempt."))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: AlertRuleBuilder.summary(for: request)))
    }

    private var icon: some View {
        ZStack(alignment: .bottomTrailing) {
            ProcessIcon(path: request.processPath)
            if terminated {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.deny).background(Circle().fill(.background)).accessibilityLabel(
                    Text("This app has quit."))
            } else if request.direction == .incoming {
                Image(systemName: "arrow.down.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Theme.received).background(
                    Circle().fill(.background)
                ).accessibilityLabel(Text("Incoming"))
            }
        }.frame(width: 52, height: 52)
    }
    /// The program's name, with what one can do about the program behind it.
    private var program: some View {
        VStack(alignment: .leading, spacing: 2) {
            Menu {
                Button("Copy Name") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(request.processName, forType: .string)
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: request.processPath)]) }
                Button("Show in Network Monitor") { navigator.open(.monitor) }
                Button("Show Rules") { navigator.showRules(for: request.processName) }
            } label: {
                Text(verbatim: request.processName).font(.title2.weight(.semibold)).lineLimit(1)
            }
            .menuStyle(.button).buttonStyle(.plain).fixedSize().help(Text("Actions for this app"))
            if let helper = request.helperPath {
                // The one that really connects counts as much for the answer as the app it belongs to.
                Text("via \((helper as NSString).lastPathComponent)").font(.title2.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled).help(Text(verbatim: helper))
            }
        }
    }
    private func chip(_ text: Text) -> some View {
        text.font(.caption.weight(.medium)).lineLimit(1).fixedSize().padding(.horizontal, Theme.Spacing.pt8).padding(.vertical, Theme.Spacing.pt3)
            .background(.quaternary, in: Capsule())
    }
}
