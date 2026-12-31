import SwiftUI

// Controls and lines whose looks say one thing and whose plain SwiftUI form tells VoiceOver another.

extension View {
    /// One line for VoiceOver in place of the parts it is made of. Without the trait it is an element of no kind, which VoiceOver ends with
    /// "empty".
    func readsAs(_ line: String) -> some View {
        accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: line)).accessibilityAddTraits(.isStaticText)
    }
    /// A value that can be selected, read with its name before it: text that can be selected forgets the label it was given.
    func readsAs(_ value: String, of name: String) -> some View { readsAs("\(tr(name)), \(value)") }
}

extension View {
    /// A part that takes the keyboard itself and has buttons of its own. Without a name, "group" is all VoiceOver says when the keyboard gets there.
    func spokenGroup(_ name: String) -> some View { accessibilityElement(children: .contain).accessibilityLabel(Text(verbatim: name)) }

    /// One of the blocks a page is made of. VoiceOver and the Tab key go through it to its end before they go on to the one beside it: as loose
    /// parts, two blocks side by side were read across both, line by line.
    func onePart() -> some View { accessibilityElement(children: .contain).focusSection() }

    /// The note a list shows in place of its rows. An empty list is still a stop for VoiceOver, with nothing to say but "empty, table", so it steps
    /// aside for the note.
    func replaced(when isEmpty: Bool, @ViewBuilder by note: () -> some View) -> some View {
        accessibilityHidden(isEmpty).overlay { if isEmpty { note() } }
    }
}

extension Text {
    /// A value beside its name in a grid, read with the name before it. The name itself is hidden from VoiceOver there, or it would be a stop of its own.
    init(value: String, of name: String) { self = Text(verbatim: value).accessibilityLabel(Text(verbatim: "\(tr(name)), \(value)")) }
}

/// A name and its value outside a form, read as one. SwiftUI's own stops at the name, and then at the value with the name after it.
struct ValueLine: View {
    let name: String
    let value: String
    init(_ name: String, _ value: String) {
        self.name = tr(name)
        self.value = value
    }
    var body: some View { LabeledContent(name, value: value).readsAs("\(name), \(value)") }
}

extension View {
    /// What a window has to say, in one sentence. With VoiceOver the keyboard starts here: whatever is announced while a window opens is cut
    /// off by the opening, and only the part that has the keyboard is read. macOS gives it to the first part of a window that can take it, so this
    /// comes before every control.
    func saidFirst(_ sentence: String, startsWithKeyboard: Bool = true) -> some View {
        modifier(SaidFirst(sentence: sentence, startsWithKeyboard: startsWithKeyboard))
    }
}

private struct SaidFirst: ViewModifier {
    let sentence: String
    let startsWithKeyboard: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.focusable(voiceOver && startsWithKeyboard).focused($focused).focusEffectDisabled().readsAs(sentence)
            .onAppear { if voiceOver, startsWithKeyboard { focused = true } }
    }
}

/// A switch without words beside it. `labelsHidden()` would turn it into a "toggle button, selected"; this one stays a switch that is on or off.
struct NamedSwitch: View {
    let name: String
    @Binding var isOn: Bool
    init(_ name: String, isOn: Binding<Bool>) {
        self.name = name
        _isOn = isOn
    }
    var body: some View {
        Toggle(isOn: $isOn) { Text(verbatim: name).frame(width: 0, height: 0).clipped().accessibilityHidden(true) }
            .toggleStyle(.switch).fixedSize().accessibilityLabel(Text(verbatim: name))
    }
}

extension View {
    /// A button that has just sent an answer looks off and takes no clicks until the answer is in, but keeps the keyboard. Switched off, it lost
    /// the keyboard and got it back, and VoiceOver read the button again over the news of what became of the answer.
    func keepsKeyboard(whileSending isSending: Bool) -> some View { opacity(isSending ? 0.4 : 1).allowsHitTesting(!isSending) }
}

/// A few choices side by side. It is made again only when one of them, or the choice, is another: made again with each refresh of the page
/// around it, it called VoiceOver back from wherever its cursor was.
struct SegmentedChoice<Value: Hashable>: View {
    private let name: String
    private let selection: Binding<Value>
    private let options: [(value: Value, title: String)]
    @State private var latest = LatestChoice<Value>()
    /// How often something was picked. A pick that changed nothing brings the control back to what holds.
    @State private var picks = 0

    init(_ name: String, selection: Binding<Value>, options: [(value: Value, title: String)]) {
        (self.name, self.selection, self.options) = (name, selection, options)
    }
    var body: some View {
        latest.selection = selection
        return SegmentedControl(name: name, now: selection.wrappedValue, values: options.map(\.value), titles: options.map(\.title), picks: picks) {
            latest.selection?.wrappedValue = $0
            picks += 1
        }
        .equatable()
    }
}

/// What a pick changes at this moment. The control itself is not made again when another app with the same access takes the page, so it must
/// not hold the change: "Block" then blocked the app that was on the page before.
@MainActor private final class LatestChoice<Value> { var selection: Binding<Value>? }

private struct SegmentedControl<Value: Hashable>: View, @preconcurrency Equatable {
    let name: String
    let now: Value
    let values: [Value]
    let titles: [String]
    let picks: Int
    let pick: (Value) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.name == b.name && a.now == b.now && a.values == b.values && a.titles == b.titles && a.picks == b.picks
    }

    var body: some View {
        Picker(tr(name), selection: Binding(get: { now }, set: pick)) { ForEach(Array(zip(values, titles)), id: \.0) { Text(verbatim: $1).tag($0) } }
            .pickerStyle(.segmented).labelsHidden()
    }
}

/// The toolbar's switch for the inspector. As a button that showed and hid it, it did not say which of the two it had done.
struct InspectorToggle: View {
    @Binding var isShown: Bool
    var body: some View {
        Toggle(isOn: $isShown.moving(.standard)) { Label("Inspector", systemImage: "sidebar.right") }.toggleStyle(.button).help("Show or hide the inspector")
    }
}
