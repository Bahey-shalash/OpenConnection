import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

extension UTType {
    /// Every type the system knows for the `.lsbackup` extension. A Mac where the vendor's app is or was installed declares
    /// its own type for it. With no declaration this is one dynamic type.
    static var configurationBackupTypes: [UTType] { UTType.types(tag: "lsbackup", tagClass: .filenameExtension, conformingTo: nil) }
}

/// Restore wizard: choose a file, review what the file holds and what would be lost, confirm, see the result.
/// There are no options here. The administrator prompt appears when the user confirms.
struct BackupWizardView: View {
    /// A file dropped on the settings, to review right away.
    var file: URL?
    @Environment(BackupController.self) private var backup
    @Environment(\.dismiss) private var dismiss
    var controller: BackupController { backup }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("Restore a Backup").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                steps
            }
            Group {
                switch controller.page {
                case .chooseFile: chooseFile
                case .review: review
                case .finished: finished
                }
            }
            .transition(.opacity)
        }
        .motion(.standard, value: stepIndex).motion(.standard, value: controller.error)
        .padding(Theme.Spacing.pt20).frame(width: 540, alignment: .topLeading).frame(height: controller.page == .review ? 560 : nil)
        .onAppear {
            controller.reset()
            if let file { controller.choose(url: file) }
        }
        .takes("Review This Backup", accepting: [.file], isOff: controller.page != .chooseFile) { items in
            guard let url = items.compactMap(\.file).first else { return }
            controller.choose(url: url)
        }
        .onExitCommand { if !controller.busy { dismiss() } }
        .interactiveDismissDisabled(controller.busy)
    }

    private var stepIndex: Int {
        switch controller.page {
        case .chooseFile: 0
        case .review: 1
        case .finished: 2
        }
    }
    private var steps: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Capsule().fill(i <= stepIndex ? Color.accentColor : Color.secondary.opacity(0.3)).frame(width: i == stepIndex ? 22 : 8, height: 8)
            }
        }.readsAs(tr("Step %lld of 3", stepIndex + 1))
    }

    private var chooseFile: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                """
                Choose a backup file (.lsbackup). Its rules, rule groups and profiles replace the ones you have. A copy of what you have now is \
                kept first.
                """
            ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let error = controller.error { ProblemText(error) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose File…") { choose() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
    }
    private func choose() {
        if let url = OpenPanelByName.ask(for: ["lsbackup", "json"]) { controller.choose(url: url) }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let preview = controller.preview {
                let r = preview.report
                ToolCard {
                    Label {
                        Text(verbatim: controller.fileName ?? "").font(.headline).lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: "doc.text")
                    }
                    Text(
                        """
                        \(r.carriedRuleCount) of \(r.sourceRuleCount) rules, \(preview.configuration.profiles.count) profiles and \
                        \((preview.configuration.policy.groups ?? []).count) rule groups can be restored.
                        """
                    ).fixedSize(horizontal: false, vertical: true)
                    if controller.newRules > 0 { ToolNote(tr("Rules you have not approved yet, which stay new: %lld.", controller.newRules)) }
                    ForEach(controller.ownerNotes, id: \.self) { ToolNote($0, tint: Theme.ask) }
                    if controller.mayTakeOver {
                        @Bindable var choice = backup
                        Toggle("Make that account's rules mine instead", isOn: $choice.takesOver).toggleStyle(.checkbox)
                    }
                    if let m = r.versionMismatch {
                        ToolNote(
                            m.found.map { "The file comes from another version than OpenConnection knows (\($0) instead of \(m.expected)). It is still read." }
                                ?? "The file does not say which version it comes from. It is still read.")
                    }
                }
                if controller.loss.isEmpty {
                    Label("Nothing is lost.", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.allow)
                } else {
                    Label("Some information cannot be restored:", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.ask)
                    List(Array(controller.loss.enumerated()), id: \.offset) { _, f in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: f.message).font(.callout)
                            Text(verbatim: f.path + (f.count > 1 ? " (\(f.count))" : "")).font(.caption2).foregroundStyle(.secondary)
                        }.accessibilityElement(children: .combine)
                    }.listStyle(.inset).accessibilityLabel("Some information cannot be restored:").frame(minHeight: 120)
                }
            }
            if !controller.settingChanges.isEmpty { protectedSettings }
            if let error = controller.error { ProblemText(error) }
            Spacer(minLength: 0)
            HStack {
                Button("Back") { controller.back() }.disabled(controller.busy)
                Spacer()
                if controller.busy { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(controller.busy)
                Button("Restore") { Task { await controller.performImport() } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(
                    controller.busy)
            }
        }
    }

    /// The protected switches the file would change. They are applied only when the user agrees here.
    private var protectedSettings: some View {
        @Bindable var controller = backup
        return ToolCard(tint: Theme.ask) {
            Label("This file would change these protected settings:", systemImage: "lock.trianglebadge.exclamationmark.fill").foregroundStyle(Theme.ask)
            ForEach(controller.settingChanges) { change in
                HStack(spacing: 6) {
                    Text(verbatim: tr(change.title)).font(.callout)
                    Spacer()
                    Text(verbatim: tr(change.current)).foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: tr(change.backup)).fontWeight(.semibold)
                }
                .readsAs([tr(change.title), tr("Before"), tr(change.current), tr("Now"), tr(change.backup)].joined(separator: ", "))
            }
            Toggle("Apply these settings from the file", isOn: $controller.applyProtectedSettings)
            ToolNote("Without this they stay as they are now. The rules and the other settings are restored either way.")
        }
    }

    private var finished: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let o = controller.outcome {
                ToolCard(tint: o.success ? Theme.allow : Theme.deny) {
                    Label {
                        Text(verbatim: o.message).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: o.success ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    }
                    .foregroundStyle(o.success ? Theme.allow : Theme.deny).spoken(o.message)
                }
                if let path = o.copyPath {
                    let saved = controller.wentBack ? "What you had restored was saved to %@." : "The configuration from before the restore was saved to %@."
                    ToolNote(tr(saved, path))
                }
            }
            if let error = controller.error { ProblemText(error) }
            HStack {
                if controller.mayGoBack { Button("Go Back") { Task { await controller.goBackFromRestore() } }.disabled(controller.busy) }
                Spacer()
                if controller.busy { ProgressView().controlSize(.small) }
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(controller.busy)
                    .closesOnEscape { if !controller.busy { dismiss() } }
            }
        }
    }
}

/// The two ways to write a backup file.
struct BackupExportMenu: View {
    @Environment(BackupController.self) private var backup
    var report: (String) -> Void
    var body: some View {
        Menu {
            Button("OpenConnection Backup (keeps everything)") { export(lossless: true) }
            Button("Standard Backup (.lsbackup format only)") { export(lossless: false) }
        } label: {
            Label("Export Backup…", systemImage: "square.and.arrow.up")
        }
    }
    private func export(lossless: Bool) {
        do {
            let result = try backup.exportBackup(lossless: lossless)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = lossless ? "OpenConnection.lsbackup" : "Standard.lsbackup"
            panel.allowedContentTypes = UTType.configurationBackupTypes
            if panel.runModal() == .OK, let url = panel.url {
                try result.data.write(to: url, options: .atomic)
                report(backup.lastExportMessage ?? tr("Exported to %@.", url.lastPathComponent))
            }
        } catch { report(tr("Export failed: %@", errorText(error))) }
    }
}
