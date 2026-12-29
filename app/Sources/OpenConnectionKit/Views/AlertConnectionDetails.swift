import SwiftUI
import PolicyCore

private enum InfoTab: String, CaseIterable, Identifiable {
    case details = "Details", origin = "Origin", notes = "Notes", warnings = "Warnings"
    var id: String { rawValue }
}

/// Everything about the connection that the question itself does not say: the address, the signature and the path, who started the program, a note for the
/// rule, and what is unusual about it.
struct AlertConnectionDetails: View {
    @Environment(AlertCoordinator.self) private var alerts
    let request: AlertRequest
    /// Tells the alert that keys are being typed into the note, so that they do not answer it.
    let noteFieldFocused: FocusState<Bool>.Binding
    @State private var tab: InfoTab = .details
    private var warnings: [String] { AlertPresentation.warnings(for: request) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Section", selection: $tab) {
                Text("Details").tag(InfoTab.details)
                Text("Origin").tag(InfoTab.origin)
                Text("Notes").tag(InfoTab.notes)
                Text(verbatim: AlertPresentation.warningsTitle(count: warnings.count)).tag(InfoTab.warnings)
            }.pickerStyle(.segmented).labelsHidden()
            Group {
                switch tab {
                case .details: details
                case .origin: origin
                case .notes:
                    TextField(
                        "Notes stored with the new rule", text: Binding(get: { alerts.queue.choice.notes }, set: { alerts.queue.choice.notes = $0 }),
                        axis: .vertical
                    )
                    .lineLimit(2...4).textFieldStyle(.roundedBorder).focused(noteFieldFocused)
                case .warnings:
                    if warnings.isEmpty {
                        Label("No warnings for this connection.", systemImage: "checkmark.shield").font(.callout).foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 6) { ForEach(warnings, id: \.self) { Banner(text: $0) } }
                    }
                }
            }.frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        }
        .padding(Theme.Spacing.pt10).background(Theme.panelBackground, in: RoundedRectangle(cornerRadius: Theme.cardCorner))
    }
    /// Who is asking, as LuLu shows it: the helper, the chain of parent processes, the signer, and a VirusTotal lookup.
    private var origin: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: request.processName).font(.callout.weight(.semibold))
                if let helper = request.helperPath {
                    Text(verbatim: tr("via %@", (helper as NSString).lastPathComponent)).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let chain = request.ancestry, !chain.isEmpty {
                ForEach(Array(chain.enumerated()), id: \.offset) { i, parent in
                    HStack(spacing: 4) {
                        Text(verbatim: String(repeating: "  ", count: i) + "└ ").foregroundStyle(.tertiary)
                        Text(verbatim: parent.path.map { ($0 as NSString).lastPathComponent } ?? tr("unknown")).font(.callout)
                        Text(verbatim: tr("pid %lld", Int(parent.pid))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.help(Text(verbatim: parent.path ?? ""))
                }
            } else {
                Text("Which app started this one is not known.").font(.caption).foregroundStyle(.secondary)
            }
            CodeSignatureFacts(path: request.helperPath ?? request.processPath)
            Button {
                Task { _ = await CodeSignatureInfo.openVirusTotal(path: request.helperPath ?? request.processPath) }
            } label: {
                Label("Look Up on VirusTotal", systemImage: "safari")
            }
            .buttonStyle(.link).font(.callout).help("Opens VirusTotal's page for this app's SHA-256 in your browser. Nothing is uploaded.")
        }
    }
    /// The values take the whole width. Left to itself, the grid measured a long line at one width and drew it at another, and the last row stood
    /// below the box.
    private var details: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 3) {
            GridRow {
                Text("Address").foregroundStyle(.secondary)
                Text(verbatim: AlertPresentation.addressText(for: request)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            GridRow {
                Text("Connection").foregroundStyle(.secondary)
                Text(verbatim: AlertPresentation.connectionText(for: request)).frame(maxWidth: .infinity, alignment: .leading)
            }
            GridRow {
                Text("Code").foregroundStyle(.secondary)
                Text(verbatim: AlertPresentation.codeText(for: request)).fixedSize(horizontal: false, vertical: true).frame(
                    maxWidth: .infinity, alignment: .leading)
            }
            GridRow {
                Text("Path").foregroundStyle(.secondary)
                Text(verbatim: request.processPath).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(Text(verbatim: request.processPath))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let a = request.assertedHostname, request.verifiedHostnames.isEmpty {
                GridRow {
                    Text("App claims").foregroundStyle(.secondary)
                    Text(verbatim: tr("%@ (not confirmed by DNS)", a)).foregroundStyle(Theme.ask).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if request.verifiedHostnames.count > 1 {
                GridRow {
                    Text("Other names").foregroundStyle(.secondary)
                    Text(verbatim: request.verifiedHostnames.dropFirst().joined(separator: ", ")).fixedSize(horizontal: false, vertical: true).frame(
                        maxWidth: .infinity, alignment: .leading)
                }
            }
        }.font(.callout)
    }
}
