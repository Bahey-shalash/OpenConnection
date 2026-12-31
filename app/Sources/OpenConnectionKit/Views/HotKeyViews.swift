import SwiftUI
import AppKit

/// Records a shortcut: press Record, then the keys. Escape cancels, Delete clears. One settings row ("Show Control Center: [⌃⌥⌘N] Record Clear").
/// Lives inside a settings grid.
struct HotKeyRecorder: View {
    let action: HotKeyAction
    @Binding var combo: HotKeyCombo?
    var detail: String?
    var problem: HotKeyValidation?
    var others: [HotKeyAction: HotKeyCombo] = [:]
    @Environment(HotKeyCoordinator.self) private var hotKeys
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(ChangeHistory.self) private var history
    @State private var monitor: Any?
    /// Why the keys just pressed were not taken.
    @State private var refused: HotKeyValidation?
    private var recording: Bool { hotKeys.recording == action }
    var body: some View {
        SettingsRow(label: action.title, detail: detail) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    field
                    Button {
                        if recording { stop() } else { start() }
                    } label: {
                        MorphingText(recording ? tr("Cancel") : tr("Record"))
                    }
                    .motion(.word, value: recording).named(recording ? tr("Cancel") : tr("Record"), for: action.title)
                    Button("Clear") { clear() }.disabled(combo == nil).named(tr("Clear"), for: action.title)
                }
                if recording {
                    Text("Escape cancels. Delete clears.").font(.caption).foregroundStyle(.secondary)
                        .spoken(tr("Press the keys…") + " " + tr("Escape cancels. Delete clears."))
                }
                if let problem = refused ?? problem {
                    ProblemText(String(describing: problem))
                }
            }
        }
        .motion(.quick, value: refused).motion(.quick, value: recording)
        .onDisappear { stop() }
        // Another row started to listen.
        .onChange(of: hotKeys.recording) { if !recording { removeMonitor() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }
    /// What is stored, or that the keys are awaited.
    private var field: some View {
        let shown = recording ? tr("Press the keys…") : (combo?.display(on: hotKeys.keyboard) ?? tr("Not set"))
        return Text(verbatim: shown)
            .font(.body.monospaced()).foregroundStyle(combo == nil && !recording ? .secondary : .primary)
            .lineLimit(1).frame(minWidth: 130).padding(.horizontal, Theme.Spacing.pt10).padding(.vertical, Theme.Spacing.pt4)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.Radius.pt6))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.pt6).strokeBorder(
                    recording ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: recording ? 2 : 1)
            )
    }
    private func start() {
        removeMonitor()
        refused = nil
        hotKeys.recording = action
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            press(UInt32(event.keyCode), HotKeyCombo.carbonModifiers(event.modifierFlags))
            return nil
        }
    }
    private func press(_ keyCode: UInt32, _ modifiers: UInt32) {
        switch HotKeyPress(keyCode: keyCode, modifiers: modifiers, action: action, existing: others, on: hotKeys.keyboard) {
        case .cancel: stop()
        case .clear:
            clear()
            stop()
        case .take(let new):
            combo = new
            stop()
        case .refuse(let why): refused = why
        }
    }
    /// Takes the shortcut away, as a step that Undo brings back.
    private func clear() {
        history.remove(in: settingsStore, at: action.setting, name: tr("Clear Shortcut"), saying: tr("Shortcut cleared")) { $0 = nil }
    }
    private func stop() {
        if recording { hotKeys.recording = nil }
        refused = nil
        removeMonitor()
    }
    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// The shortcuts that work from any app: one for the menu bar panel, one for the map.
struct ShortcutRows: View {
    @Environment(SettingsStore.self) private var settingsStore
    @Environment(HotKeyCoordinator.self) private var hotKeys
    var body: some View {
        @Bindable var store = settingsStore
        let wanted = store.settings.hotKeys
        let combos: [HotKeyAction: HotKeyCombo] = [.controlCenter: wanted.controlCenter, .monitor: wanted.monitor].compactMapValues { $0 }
        grid {
            HotKeyRecorder(
                action: .controlCenter, combo: $store.settings.hotKeys.controlCenter, problem: hotKeys.errors[.controlCenter], others: combos)
            HotKeyRecorder(
                action: .monitor, combo: $store.settings.hotKeys.monitor,
                detail: "A shortcut works from any app. It needs Control, Option or Command, and cannot be one of the system's own shortcuts.",
                problem: hotKeys.errors[.monitor], others: combos)
        }
    }
}

extension HotKeyAction {
    /// Where the shortcut is kept.
    var setting: WritableKeyPath<AppSettings, HotKeyCombo?> {
        switch self {
        case .controlCenter: \.hotKeys.controlCenter
        case .monitor: \.hotKeys.monitor
        }
    }
}
