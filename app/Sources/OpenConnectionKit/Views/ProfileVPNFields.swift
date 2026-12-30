import SwiftUI
import PolicyCore

/// Adds a VPN to the networks a profile turns on with: typed, or picked from those connected now.
struct ProfileVPNFields: View {
    @Environment(ConfigurationMirror.self) private var mirror
    /// Takes a VPN's name or server, or `NetworkMatch.anyVPN`.
    let add: (String) -> Void
    @State private var typed = ""

    var body: some View {
        HStack {
            TextField("VPN name or server", text: $typed).onSubmit(addTyped)
            Button("Add VPN", action: addTyped).disabled(entry.isEmpty)
        }
        Menu("Choose VPN") {
            ForEach(connected, id: \.self) { vpn in Button(vpn) { add(vpn) } }
            if !connected.isEmpty { Divider() }
            Button("Any VPN") { add(NetworkMatch.anyVPN) }
        }.fixedSize()
        Text("A VPN is recognized if macOS lists it in System Settings. Other VPN apps count only as “Any VPN”, or not at all.").font(.caption)
            .foregroundStyle(.secondary)
    }
    private var connected: [String] { SettingsText.vpnNames(mirror.status.networkStatus?.snapshot?.vpns ?? []) }
    private var entry: String { typed.trimmingCharacters(in: .whitespaces) }
    private func addTyped() {
        guard !entry.isEmpty else { return }
        add(entry)
        typed = ""
    }
}
