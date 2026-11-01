import SwiftUI
import UniformTypeIdentifiers
import PolicyCore

extension UTType {
    /// Every type the system knows for the `.lsbackup` extension. A Mac where the vendor's app is or was installed declares
    /// its own type for it, which conforms to XML and not to JSON, so a type that had to conform to JSON fell back to plain
    /// JSON and greyed out every `.lsbackup` file in the open panel. With no declaration this is one dynamic type.
    static var configurationBackupTypes: [UTType] { UTType.types(tag: "lsbackup", tagClass: .filenameExtension, conformingTo: nil) }
    /// What the restore wizard's open panel accepts: backups, and JSON files holding one.
    static var restorableBackupTypes: [UTType] { configurationBackupTypes + [.json] }
}

/// Restore wizard: choose a file, review what the file holds and what would be lost, confirm, see the result.
/// There are no options here. The administrator prompt appears when the user confirms.
struct BackupWizardView: View {
    @Environment(BackupController.self) private var backup
    @Environment(\.dismiss) private var dismiss
    var controller: BackupController { backup }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: Theme.FontSize.pt20, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: Theme.Radius.pt9))
                Text("Restore Configuration").font(.title2.weight(.semibold))
                Spacer()
                steps
            }
            switch controller.page {
            case .chooseFile: chooseFile
            case .review: review
            case .finished: finished
            }
        }
        .padding(Theme.Spacing.pt22).frame(width: 560, height: 560, alignment: .topLeading)
        .onAppear { controller.reset() }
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
        }.accessibilityElement(children: .ignore).accessibilityLabel(Text(verbatim: tr("Step %lld of 3", stepIndex + 1)))
    }

    private func problem(_ error: String) -> some View {
        Label {
            Text(verbatim: error).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(Theme.deny).padding(Theme.Spacing.pt10).frame(maxWidth: .infinity, alignment: .leading).background(
            Theme.deny.opacity(0.10), in: RoundedRectangle(cornerRadius: Theme.Radius.pt8))
    }

    private var chooseFile: some View {
        VStack(alignment: .leading, spacing: 12) {
            ToolCard {
                Label {
                    Text(
                        """
                        Choose a backup file (.lsbackup). Restoring replaces all rules, rule groups and profiles with the contents of the file. A copy of \
                        the current configuration is kept first.
                        """
                    ).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "doc.badge.arrow.up")
                }
            }
            if let error = controller.error { problem(error) }
            Spacer()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Choose File…") { choose() }.keyboardShortcut(.defaultAction)
            }
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = UTType.restorableBackupTypes
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { controller.choose(url: url) }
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
                    if let m = r.versionMismatch {
                        ToolNote(
                            m.found.map { "The file was written by build \($0); this app follows build \(m.expected). It is still read." }
                                ?? "The file does not say which build wrote it. It is still read.")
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
                        }
                    }.listStyle(.inset).frame(minHeight: 120)
                }
            }
            if !controller.settingChanges.isEmpty { protectedSettings }
            if let error = controller.error { problem(error) }
            Spacer(minLength: 0)
            HStack {
                Button("Back") { controller.back() }
                Spacer()
                if controller.busy { ProgressView().controlSize(.small) }
                Button("Restore") { Task { await controller.performImport() } }.keyboardShortcut(.defaultAction).disabled(controller.busy)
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
                    .foregroundStyle(o.success ? Theme.allow : Theme.deny)
                }
                if let path = o.copyPath { ToolNote("The configuration from before the restore was saved to \(path).") }
            }
            Spacer()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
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
                report(backup.lastExportMessage ?? "Exported.")
            }
        } catch { report("Export failed: \(error)") }
    }
}
