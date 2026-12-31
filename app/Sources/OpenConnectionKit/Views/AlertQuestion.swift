import SwiftUI
import PolicyCore

/// The question of a connection alert, readable in one look: the program, what it wants, and the server, from top to bottom in that order.
struct AlertQuestion: View {
    @Environment(Navigator.self) private var navigator
    @Environment(MonitorScreenModel.self) private var monitor
    let request: AlertRequest
    /// The program has quit since it asked.
    let terminated: Bool
    /// How many other alerts wait behind this one.
    let queuedBehind: Int
    /// The whole question in a sentence, with what is unusual about it and the time there is to answer.
    let spoken: String
    /// The question has a window of its own.
    let isInWindow: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            icon.saidFirst(spoken, startsWithKeyboard: isInWindow)
            VStack(alignment: .leading, spacing: 2) {
                program
                AlertMaker(path: request.helperPath ?? request.processPath)
                Text(verbatim: AlertPresentation.requestText(for: request)).font(.callout).foregroundStyle(.secondary)
                // The end of a name says whose server it is, so a long one loses its beginning.
                Text(verbatim: request.displayHost).font(.title2.weight(.semibold)).lineLimit(2).truncationMode(.head).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).help(Text(verbatim: request.displayHost))
                Text(verbatim: AlertPresentation.destinationDetail(for: request)).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                if terminated { Text("This app has quit.").font(.callout).foregroundStyle(Theme.deny) }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 6) {
                // On the Questions page the others are listed below.
                if queuedBehind > 0, isInWindow {
                    Button {
                        navigator.open(.page(.alerts))
                    } label: {
                        chip(Text("\(queuedBehind) more…"))
                    }.buttonStyle(.plain)
                        .help(Text("More questions wait behind this one."))
                }
                if let attempts = AlertPresentation.attemptsText(for: request) {
                    chip(Text(verbatim: attempts)).help(Text("The app tried again while this question was open. Your answer goes to every attempt."))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: AlertRuleBuilder.summary(for: request)))
        .onChange(of: terminated) { if terminated { SpokenNews.say(tr("This app has quit.")) } }
    }

    private var icon: some View {
        ZStack(alignment: .bottomTrailing) {
            AppIcon(path: request.processPath, size: 48)
            if terminated {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.deny).background(Circle().fill(.background)).accessibilityHidden(true)
            } else if request.direction == .incoming {
                Image(systemName: "arrow.down.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, Theme.received).background(
                    Circle().fill(.background)
                )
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
                Button("Show on the Map") {
                    // The map's search picks out this app.
                    navigator.open(.activity) {
                        monitor.search = request.processName
                        monitor.filter = .all
                    }
                }
                Button("Show Rules") { navigator.showRules(for: request.processName) }
            } label: {
                Text(verbatim: request.processName).font(.title2.weight(.semibold)).lineLimit(1)
            }
            .menuStyle(.button).buttonStyle(.plain).fixedSize().help(Text("Actions for this app"))
            if let file = AppName.fileBehindPlainName(request.processPath) {
                Text(verbatim: tr("%@, part of macOS", file)).font(.callout).foregroundStyle(.secondary)
            }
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

/// "By Example Inc.", or that nobody signed the app, which is what to look at before allowing one that is not known. The line keeps its place
/// while the signature is read, so that nothing below it moves.
private struct AlertMaker: View {
    let path: String
    @State private var signature: CodeSignatureInfo?
    var body: some View {
        let known = signature.map { $0.platformBinary || $0.signer != nil } ?? true
        HStack(spacing: 4) {
            if !known { Image(systemName: "questionmark.circle.fill").foregroundStyle(Theme.ask).accessibilityHidden(true) }
            Text(verbatim: signature?.makerSentence ?? " ").foregroundStyle(known ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.ask))
        }
        .font(.callout).lineLimit(1).task(id: path) { signature = await CodeSignatureInfo.load(path: path) }
    }
}
