import Foundation
import Darwin
import DaemonHost

private final class SignalWaiter: @unchecked Sendable {
    let stream: AsyncStream<Int32>
    private let sources: [DispatchSourceSignal]
    init() {
        let pair = AsyncStream<Int32>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stream = pair.stream
        var list: [DispatchSourceSignal] = []
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { pair.continuation.yield(number) }
            list.append(source)
        }
        sources = list
        for source in sources { source.resume() }
    }
    deinit { for source in sources { source.cancel() } }
}

@main struct OpenConnectionDaemon {
    static let help = """
        openconnection-daemon --settings /absolute/owned/settings.json
        openconnection-daemon --validate-settings /absolute/owned/settings.json
        openconnection-daemon --initialize-configuration /absolute/owned/settings.json
        openconnection-daemon --help

        Loads only existing encrypted OpenConnection configuration and a pre-provisioned key
        from exact Keychain service local.openconnection.daemon.configuration/account.
        Never creates keys, prompts for Keychain access, installs launchd jobs, or enables filters.
        Settings require separate explicit developer-team/bundle pins and Mach service labels.
        --validate-settings parses and validates only: no Keychain queries or listener startup.
        --initialize-configuration writes the first encrypted configuration (empty, Silent Allow) with the
        pre-provisioned key, once; it refuses if a configuration already exists.
        """
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--help"] || arguments == ["-h"] {
            print(help)
            return
        }
        guard arguments.count == 2, ["--settings", "--validate-settings", "--initialize-configuration"].contains(arguments[0]), arguments[1].hasPrefix("/")
        else { fail("Expected --settings, --validate-settings or --initialize-configuration and an absolute settings path. Use --help.") }
        do {
            let settings = try DaemonSettings.load(from: URL(fileURLWithPath: arguments[1]))
            if arguments[0] == "--validate-settings" {
                print("Settings valid. No Keychain access or listeners started.")
                return
            }
            // Reads only. Besides the configured keys, a rotation target (`recryptConfiguration`) is looked up as a Keychain account of the
            // same name as its identifier; the operator provisions that item first.
            var known = [settings.keyIdentifier: settings.keychainAccount]
            known[settings.resolvedConfigurationKeyIdentifier] = settings.resolvedConfigurationKeychainAccount
            let keys = try RotatableKeychainKeyProvider(known: known)
            if arguments[0] == "--initialize-configuration" {
                let revision = try await ConfigurationInitializer.initialize(settings: settings, keys: keys)
                print("Initial configuration written (revision \(revision)): no rules, Silent Allow, filter on.")
                return
            }
            let settingsURL = URL(fileURLWithPath: arguments[1])
            let environment = HostEnvironment(persistConfigurationKey: { identifier in try persistConfigurationKey(identifier, in: settingsURL) })
            // Before the first unlock the data-protected stores may refuse to be read: wait for that instead of exiting (see DataProtectionRetry).
            let runtime = try await DataProtectionRetry.run { try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: environment) }
            let signals = SignalWaiter()
            try await runtime.start()
            print("OpenConnection policy host started with explicit pinned peers. Network filtering activation is separate.")
            for await _ in signals.stream { break }
            do { try await runtime.stop() } catch { fail("Shutdown history checkpoint failed; existing archive retained.") }
        } catch { fail("Startup rejected: \(error)") }
    }
    /// Records the rotated configuration key in the daemon's settings file (atomic replace, same permissions), so a restart opens the stores.
    /// The new Keychain account has the same name as the new identifier. The file is validated before and after.
    static func persistConfigurationKey(_ identifier: String, in url: URL) throws {
        guard KeychainKeyProvider.validToken(identifier) else { throw KeyProviderError.invalidIdentifier }
        guard var object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw DaemonHostError.invalidSettings("Settings file is not an object")
        }
        object["configurationKeyIdentifier"] = identifier
        object["configurationKeychainAccount"] = identifier
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let mode = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber) ?? 0o600
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        try data.write(to: temporary, options: [])
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: temporary.path)
        do {
            _ = try JSONDecoder().decode(DaemonSettings.self, from: data)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(EXIT_FAILURE)
    }
}
