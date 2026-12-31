import SwiftUI

/// The shape of every sheet that asks for something: what it does, one sentence about it, the fields, what went wrong, and the buttons.
struct SheetPage<Content: View, Buttons: View>: View {
    let title: String
    /// Explains a hard word of the title, beside it.
    let help: HelpTopic?
    let text: String?
    let problem: String?
    let width: CGFloat
    @ViewBuilder let content: () -> Content
    @ViewBuilder let buttons: () -> Buttons
    init(
        _ title: String, help: HelpTopic? = nil, text: String? = nil, problem: String? = nil, width: CGFloat = 460,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder buttons: @escaping () -> Buttons
    ) {
        self.title = title
        self.help = help
        self.text = text
        self.problem = problem
        self.width = width
        self.content = content
        self.buttons = buttons
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(verbatim: tr(title)).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                    if let help { HelpButton(topic: help) }
                }
                if let text { Text(verbatim: tr(text)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            content()
            if let problem { ProblemText(problem) }
            HStack(spacing: 8) { buttons() }
        }
        .motion(.standard, value: problem)
        .padding(Theme.Spacing.pt20).frame(width: width, alignment: .leading).alive()
    }
}

/// What went wrong, in the interface's own words.
struct ProblemText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.callout).foregroundStyle(Theme.deny).transition(.card).spoken(text)
    }
}

/// Empties a form that came back with what was typed into it before.
struct StartOverButton: View {
    let action: () -> Void
    var body: some View { Button("Start Over", action: action).buttonStyle(.link).help("Empty the fields") }
}

extension View {
    /// Escape closes a page whose one button answers Return: a button can have only one key.
    func closesOnEscape(_ close: @escaping () -> Void) -> some View {
        background { Button("Close", action: close).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }
    /// VoiceOver says `text` when this shows up and when it changes, wherever its cursor is.
    func spoken(_ text: String?) -> some View { onChange(of: text, initial: true) { if let text { SpokenNews.say(text) } } }
    /// Tells apart the buttons of a list that all show the same word: VoiceOver says "Allow, example.org".
    func named(_ word: String, for subject: String) -> some View { accessibilityLabel(Text(verbatim: "\(word), \(subject)")) }
}

/// A text field at the end of its row, as wide in every sheet.
struct RowField: View {
    let title: String
    let prompt: String
    @Binding var text: String
    init(_ title: String, prompt: String = "", text: Binding<String>) {
        self.title = title
        self.prompt = prompt
        _text = text
    }
    var body: some View {
        ValueRow(title) {
            TextField(tr(title), text: $text, prompt: Text(verbatim: tr(prompt))).labelsHidden().accessibilityLabel(Text(verbatim: tr(title)))
                .textFieldStyle(.roundedBorder).frame(width: 260)
        }
    }
}

/// A switch at the end of its row.
struct RowSwitch: View {
    let title: String
    @Binding var isOn: Bool
    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }
    var body: some View {
        // The words belong to the switch: a click on them turns it too, and VoiceOver calls it by them.
        Toggle(isOn: $isOn) { Text(verbatim: tr(title)).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.toggleStyle(.switch)
            .controlSize(.small)
    }
}
