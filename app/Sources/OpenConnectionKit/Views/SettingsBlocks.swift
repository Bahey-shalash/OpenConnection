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

/// Pane frame: fixed window width, a scrolling centered column, and the "settings editing is off" banner above it.
struct PaneScaffold<Content: View>: View {
    @Environment(SettingsStore.self) private var settingsStore
    let pane: SettingsPane
    var locked = true
    @ViewBuilder let content: () -> Content
    init(_ pane: SettingsPane, locked: Bool = true, @ViewBuilder content: @escaping () -> Content) {
        self.pane = pane
        self.locked = locked
        self.content = content
    }
    var body: some View {
        let editable = !locked || settingsStore.settings.security.allowSettingsEditing
        VStack(spacing: 0) {
            if !editable { Banner(text: "Settings editing is turned off in Security. Re-enable it there.").padding([.horizontal, .top], Theme.Spacing.pt16) }
            ScrollView {
                content().frame(maxWidth: Pane.column, alignment: .leading).padding(.horizontal, Theme.Spacing.pt24).padding(.vertical, Theme.Spacing.pt24)
                    .frame(maxWidth: .infinity)
            }
            .disabled(!editable)
        }
        .frame(width: Pane.width, height: CGFloat(pane.height))
    }
}

/// A row that has no label: its content sits in the control column of the grid (a checkbox, a button).
struct IndentRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Color.clear.frame(width: 0, height: 0)
            content().frame(maxWidth: 420, alignment: .leading)
        }
    }
}

/// Checkbox with an explanation underneath.
struct CheckBlock: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    init(_ title: String, detail: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.detail = detail
        _isOn = isOn
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(isOn: $isOn) { Text(verbatim: tr(title)) }.toggleStyle(.checkbox)
            if let detail {
                Text(verbatim: tr(detail)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(
                    .leading, Theme.Spacing.pt22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct CheckRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    var body: some View { IndentRow { CheckBlock(title, detail: detail, isOn: $isOn) } }
}

/// Big on/off switch with its state word, as in the General and DNS panes.
struct OnOffSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        HStack(spacing: 10) {
            Toggle(tr(title), isOn: $isOn).labelsHidden().toggleStyle(.switch)
            Text(verbatim: tr(isOn ? "On" : "Off")).font(.headline).foregroundStyle(isOn ? Color.accentColor : Color.secondary)
        }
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

/// Titled group: a heading and a rounded panel whose rows are separated by hairlines.
struct CardSection<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content
    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(verbatim: tr(title)).font(.headline).foregroundStyle(.secondary).padding(.leading, Theme.Spacing.pt4).accessibilityAddTraits(.isHeader)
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

/// Small colored dot and a word ("Active").
struct StatusDot: View {
    let text: String
    var tint: Color = .green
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
