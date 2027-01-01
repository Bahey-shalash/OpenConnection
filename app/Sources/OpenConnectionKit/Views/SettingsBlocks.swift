import AppKit
import SwiftUI

/// A small gray explanation under a control.
struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(verbatim: tr(text)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

// MARK: building blocks of the settings panes

enum Pane {
    static let width: CGFloat = 800
    static let column: CGFloat = 720
}

/// Pane frame: fixed window width, a height that goes up to the pane's own, a scrolling centered column, and the "settings editing is off" banner above it.
struct PaneScaffold<Content: View>: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(QuickControls.self) private var controls
    @Environment(ConfigurationMirror.self) private var mirror
    let pane: SettingsPane
    var locked = true
    @ViewBuilder let content: () -> Content
    init(_ pane: SettingsPane, locked: Bool = true, @ViewBuilder content: @escaping () -> Content) {
        self.pane = pane
        self.locked = locked
        self.content = content
    }
    private var height: CGFloat {
        guard let screen = NSScreen.main else { return CGFloat(pane.height) }
        return CGFloat(pane.height(inVisibleHeight: Double(screen.visibleFrame.height)))
    }
    var body: some View {
        let editable = !locked || settingsStore.settings.security.allowSettingsEditing
        VStack(spacing: 0) {
            if mirror.serviceAway, !controls.isReturning {
                Banner(text: "The background service is not answering. You can change settings again when it is back.")
                    .padding([.horizontal, .top], Theme.Spacing.pt16)
            }
            if !editable { EditingOffBanner().padding([.horizontal, .top], Theme.Spacing.pt16) }
            ScrollView {
                content().frame(maxWidth: Pane.column, alignment: .leading).padding(.horizontal, Theme.Spacing.pt24).padding(.vertical, Theme.Spacing.pt24)
                    .frame(maxWidth: .infinity)
            }
            // What is changed while the service is away would be overwritten when it returns.
            .alive().disabled(!editable || mirror.serviceAway)
        }
        // As high as what it holds: a pane with few settings stood in a window that was half empty.
        .frame(width: Pane.width).frame(maxHeight: height).fixedSize(horizontal: false, vertical: true)
    }
}

/// A control outside the settings that changes one of them: it is off whenever the settings are.
private struct ChangesSettings: ViewModifier {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ConfigurationMirror.self) private var mirror
    func body(content: Content) -> some View { content.disabled(!settingsStore.settings.security.allowSettingsEditing || mirror.serviceAway) }
}
extension View {
    func changesSettings() -> some View { modifier(ChangesSettings()) }
}

/// A banner that names another page or setting, with the button that leads there.
struct BannerWithLink: View {
    let text: String
    var kind = Banner.Kind.warning
    let button: String
    let action: () -> Void
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Banner(text: text, kind: kind)
            Button(tr(button), action: action)
        }
    }
}

private struct EditingOffBanner: View {
    @Environment(Navigator.self) private var navigator
    var body: some View {
        BannerWithLink(text: "Settings editing is turned off in Security. Re-enable it there.", button: "Open Security") {
            navigator.showSettings(.security)
        }
    }
}

/// Checkbox with an explanation underneath.
struct CheckBlock: View {
    let title: String
    var detail: String?
    /// The words of the heading, for a title that only finishes its sentence. VoiceOver reads both when Tab lands on the box.
    var heading: String?
    @Binding var isOn: Bool
    init(_ title: String, detail: String? = nil, heading: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        self.heading = heading
        _isOn = isOn
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(isOn: $isOn) { Text(verbatim: tr(title)) }.toggleStyle(.checkbox)
                .accessibilityLabel(Text(verbatim: [heading, title].compactMap { $0 }.map { tr($0) }.joined(separator: " ")))
            if let detail {
                Text(verbatim: tr(detail)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(
                    .leading, Theme.Spacing.pt22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A setting with its name on the left and its control on the right.
struct ValueRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: () -> Control
    init(_ title: String, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.control = control
    }
    var body: some View {
        HStack {
            Text(verbatim: tr(title))
            Spacer(minLength: 8)
            control()
        }
    }
}

extension Picker {
    /// For a menu of names that a person gave. It is as wide as its longest name, which is shortened where the row has less room: otherwise the row
    /// grows out of its window.
    func fitsItsRow() -> some View {
        ViewThatFits(in: .horizontal) {
            fixedSize()
            self
        }
    }
}

/// Titled group: a heading and a rounded panel whose rows are separated by hairlines.
struct CardSection<Content: View>: View {
    let title: String?
    /// Explains a hard word of the group, beside its heading.
    let help: HelpTopic?
    @ViewBuilder let content: () -> Content
    init(_ title: String? = nil, help: HelpTopic? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.help = help
        self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 6) {
                    Text(verbatim: tr(title)).font(.headline).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                    if let help { HelpButton(topic: help) }
                }
                .padding(.leading, Theme.Spacing.pt4)
            }
            VStack(alignment: .leading, spacing: 0) {
                Group(subviews: content()) { subviews in
                    ForEach(subviews.indices, id: \.self) { i in
                        if i > 0 { Divider() }
                        subviews[i].padding(.vertical, Theme.Spacing.pt9).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.pt12)
            .background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
        }
    }
}

/// A label with its value at the end of the row, as in System Settings. Set it on rows of values only: a checkbox under this
/// style moves to the end of its row, away from its explanation.
struct ValueAtTheEndStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline) {
            configuration.label
            Spacer(minLength: 16)
            configuration.content.foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
extension LabeledContentStyle where Self == ValueAtTheEndStyle {
    static var valueAtTheEnd: ValueAtTheEndStyle { ValueAtTheEndStyle() }
}

/// Small colored dot and a word ("Active").
struct StatusDot: View {
    let text: String
    var tint: Color = Theme.allow
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 9, height: 9).accessibilityHidden(true)
            Text(verbatim: tr(text)).foregroundStyle(.secondary)
        }
    }
}

func grid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 16) { content() }.frame(maxWidth: .infinity)
}
