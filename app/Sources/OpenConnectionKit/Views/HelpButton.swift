import SwiftUI

/// The quiet ⓘ. It explains what a page or a word is about to those who ask, and never opens by itself. The explanation is made when it opens
/// and gone when it closes, so a button nobody presses costs nothing but its symbol.
struct HelpButton: View {
    let topic: HelpTopic
    @State private var isShown = false
    var body: some View {
        let question = topic.explanation.question
        Button {
            isShown = true
        } label: {
            Image(systemName: "info.circle").foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(Text(verbatim: question)).accessibilityLabel(Text(verbatim: question)).explains(topic, isShown: $isShown)
        // It changes nothing, so it also answers where nothing can be changed: in settings that are locked, or while the service is away.
        .environment(\.isEnabled, true)
    }
}

/// The ⓘ of the page that shows, in the toolbar of the main window. The window keeps whether it is open, for the Help menu.
struct PageHelpButton: View {
    let page: MainSection
    @Binding var isShown: Bool
    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Label("About This Page", systemImage: "info.circle")
        }
        .help("What this page is about").explains(HelpTopic(page: page), isShown: $isShown)
        // Another page by the keyboard: the words would be about the page that left.
        .onChange(of: page) { isShown = false }
    }
}

extension View {
    fileprivate func explains(_ topic: HelpTopic, isShown: Binding<Bool>) -> some View {
        popover(isPresented: isShown, arrowEdge: .bottom) { ExplanationView(explanation: topic.explanation) }
    }
}

/// The two short layers: what the word means, and what one finds or decides here.
struct ExplanationView: View {
    let explanation: Explanation
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            layer(explanation.question, explanation.answer)
            if !explanation.way.isEmpty { WayDrawing(way: explanation.way) }
            Divider()
            layer(explanation.useTitle, explanation.use)
        }
        .padding(Theme.Spacing.pt16).frame(width: 340, alignment: .leading)
    }
    private func layer(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// "Your Mac → Phone book → Website". The words above it say the same, so VoiceOver passes over it.
private struct WayDrawing: View {
    let way: [Explanation.Stop]
    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(way.enumerated()), id: \.offset) { i, stop in
                if i > 0 { Image(systemName: "arrow.right").font(.callout).foregroundStyle(.secondary) }
                VStack(spacing: 4) {
                    Image(systemName: stop.symbol).font(.title2).foregroundStyle(.tint).frame(height: 26)
                    Text(verbatim: stop.name).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, Theme.Spacing.pt10).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.Radius.pt8))
        .accessibilityHidden(true)
    }
}
