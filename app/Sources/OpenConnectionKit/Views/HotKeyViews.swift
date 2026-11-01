import SwiftUI
import AppKit

/// Records a shortcut: press Record, then the keys. Escape cancels, Delete clears. One settings row ("Show Control Center: [⌃⌥⌘N] Record Clear").
/// Lives inside the settings grid (Control Center and Monitor panes).
struct HotKeyRecorder: View {
    let action: HotKeyAction
    @Binding var combo: HotKeyCombo?
    var detail: String?
    var problem: HotKeyValidation?
    var onChange: () -> Void
    @State private var recording = false
    @State private var monitor: Any?
    var body: some View {
        SettingsRow(label: action.title, detail: detail) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(verbatim: recording ? tr("Press the keys…") : (combo?.display ?? tr("Not set")))
                        .font(.body.monospaced()).foregroundStyle(combo == nil && !recording ? .secondary : .primary)
                        .lineLimit(1).frame(minWidth: 130).padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt4)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.pt6).strokeBorder(
                                recording ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: recording ? 2 : 1)
                        )
                        .accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: action.title)).accessibilityValue(
                            Text(verbatim: combo?.display ?? tr("Not set")))
                    Button(recording ? "Cancel" : "Record") { recording ? stop() : start() }
                    Button("Clear") {
                        combo = nil
                        onChange()
                    }.disabled(combo == nil)
                }
                if let problem {
                    Label {
                        Text(verbatim: String(describing: problem))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }.font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onDisappear { stop() }
    }
    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
                return nil
            }  // Escape
            if event.keyCode == 51 || event.keyCode == 117 {
                combo = nil
                stop()
                onChange()
                return nil
            }  // Delete
            let mods = HotKeyCombo.carbonModifiers(event.modifierFlags)
            if mods != 0 {
                combo = HotKeyCombo(keyCode: UInt32(event.keyCode), modifiers: mods)
                stop()
                onChange()
            }
            return nil
        }
    }
    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// The shortcut note shared by both panes that hold a recorder.
let hotKeyNote = "A shortcut works from any app. It needs Control, Option or Command, and cannot be one of the system's own shortcuts."

/// Control Center's shortcut row: bound to the stored combo, re-registers the shortcut on every change.
struct ControlCenterHotKeyRow: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(HotKeyCoordinator.self) private var hotKeys
    var body: some View {
        @Bindable var store = settingsStore
        HotKeyRecorder(action: .controlCenter, combo: $store.settings.hotKeys.controlCenter, detail: hotKeyNote, problem: hotKeys.errors[.controlCenter]) {
            hotKeys.apply(settingsStore.settings.hotKeys)
        }
    }
}

/// Network Monitor's shortcut row.
struct MonitorHotKeyRow: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(HotKeyCoordinator.self) private var hotKeys
    var body: some View {
        @Bindable var store = settingsStore
        HotKeyRecorder(action: .monitor, combo: $store.settings.hotKeys.monitor, detail: hotKeyNote, problem: hotKeys.errors[.monitor]) {
            hotKeys.apply(settingsStore.settings.hotKeys)
        }
    }
}
