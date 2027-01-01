import Foundation
import DNSProxyCore
import DNSResolver
import OpenConnectionKit

enum DNSSettingsConversionError: Error, Equatable { case invalidResolver(String), invalidException(String) }

extension DNSProxySettings {
    /// Builds proxy settings from the app's DNS settings. With encryption off (`enabled == false`) the proxy still runs, so
    /// connections can be attributed to the names they were looked up by (host and domain rules need that), but every query
    /// goes to the system's own resolvers, exactly where it would go without the proxy: `.system`, no exceptions, no overrides.
    ///
    /// - A domain exception keeps its scope: `DNSException.profileID == nil` is an all-profiles exception, otherwise it applies only
    ///   while that profile is active. The optional plain server is its resolver (blank means the system resolver). An invalid
    ///   exception is rejected loudly instead of being dropped, because dropping a private-name exception would send that name to
    ///   the public resolver.
    /// - "Disable in Profile" entries become `.encryptionOff` overrides for those profile ids.
    /// - `profileResolvers` become per-profile resolver overrides (`.resolver`) with the same endpoint rules as the base resolvers,
    ///   including `effectiveBootstrap` for DoH, DoT and DoQ. A profile that is both disabled and has its own resolver is rejected.
    /// - `activeProfile` is the profile active now; the host converts again when it changes.
    init(appSettings: DNSSettings, activeProfile: String? = nil) throws {
        guard appSettings.enabled else {
            self.init(source: .system)
            self.activeProfile = activeProfile
            return
        }
        let secondary = try appSettings.secondary.map(Self.endpoint)
        self.init(source: .explicit(primary: try Self.endpoint(appSettings.primary), secondary: secondary))
        var scopes = Set<String>()
        for exception in appSettings.exceptions {
            let server = exception.plainServer.trimmingCharacters(in: .whitespaces)
            do { exceptions.append(try DNSExceptionRule(domain: exception.domain, server: server.isEmpty ? nil : server, profile: exception.profileID)) } catch
            { throw DNSSettingsConversionError.invalidException(exception.domain + (exception.profileID.map { " in profile \($0)" } ?? "")) }
            guard let added = exceptions.last, scopes.insert("\(added.domain)|\(added.profile ?? "")").inserted else {
                throw DNSSettingsConversionError.invalidException(exception.domain)
            }
        }
        for id in appSettings.disabledInProfiles {
            guard Self.validProfileID(id) else { throw DNSSettingsConversionError.invalidException("profile \(id)") }
            profiles[id] = .encryptionOff
        }
        for (id, resolver) in appSettings.profileResolvers.sorted(by: { $0.key < $1.key }) {
            guard Self.validProfileID(id), profiles[id] == nil else { throw DNSSettingsConversionError.invalidException("profile \(id)") }
            profiles[id] = .resolver(primary: try Self.endpoint(resolver.primary), secondary: try resolver.secondary.map(Self.endpoint))
        }
        self.activeProfile = activeProfile
        // The proxy reads them as strictly as this. Settings it would refuse are no settings, and are said here instead of being handed over.
        self = try DNSProxySettings(dictionary: dictionary())
    }
    private static func endpoint(_ choice: DNSResolverChoice) throws -> ResolverEndpoint {
        guard choice.encryptionProblems().isEmpty else { throw DNSSettingsConversionError.invalidResolver(choice.displayName) }
        let preset = choice.preset.flatMap { name in DNSPresets.all.first { $0.name == name } }
        let host = preset?.host ?? choice.host.trimmingCharacters(in: .whitespaces)
        let kind: ResolverProtocol
        switch choice.dnsProtocol {
        case .https: kind = .https
        case .tls: kind = .tls
        case .quic: kind = .quic
        case .udp, .tcp: throw DNSSettingsConversionError.invalidResolver(choice.displayName)
        }
        var url: URL?
        if kind == .https {
            let text = preset?.dohURL ?? choice.url.trimmingCharacters(in: .whitespaces)
            guard let parsed = URL(string: text) else { throw DNSSettingsConversionError.invalidResolver(choice.displayName) }
            url = parsed
        }
        // A public server is used as published. The port, pin and extra address are for a server of one's own, and a stored choice can still
        // hold them from one that was chosen before, where nothing shows them.
        let pinText = preset == nil ? choice.spkiBase64.trimmingCharacters(in: .whitespaces) : ""
        let pin = pinText.isEmpty ? nil : Data(base64Encoded: pinText)
        // A pin that cannot be read is refused, never dropped: without it the resolver would be trusted on its certificate alone.
        guard pin != nil || pinText.isEmpty else { throw DNSSettingsConversionError.invalidResolver(choice.displayName) }
        // `URL.port` is an Int, and an address may say `:70000`.
        let urlPort = url?.port.map { UInt16(exactly: $0) }
        if case .some(.none) = urlPort { throw DNSSettingsConversionError.invalidResolver(choice.displayName) }
        // DoT and DoQ authenticate the configured host name, DoH the one in its URL.
        let serverName = (kind == .tls || kind == .quic) ? host : nil
        // A bootstrap IP lets a named resolver be reached without system DNS while its name is still authenticated.
        // DoT/DoQ take the address as the connection host plus the server name; DoH keeps the URL's host name and
        // carries the address separately (the resolver connects to it and authenticates the URL's host).
        let bootstrap = preset.map(\.bootstrap) ?? choice.effectiveBootstrap
        let connectHost = kind == .https ? (url?.host ?? host) : (bootstrap ?? host)
        let dohBootstrap = kind == .https ? bootstrap : nil
        let port = kind == .https ? urlPort.flatMap { $0 } : preset == nil ? choice.port : nil
        do {
            return try ResolverEndpoint(
                kind: kind, host: connectHost, port: port, serverName: serverName, url: url, spkiSHA256: pin, bootstrapAddress: dohBootstrap)
        } catch { throw DNSSettingsConversionError.invalidResolver(choice.displayName) }
    }
}
