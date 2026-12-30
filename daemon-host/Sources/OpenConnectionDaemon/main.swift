import Clocks
import DaemonHost
import Darwin
import FileSystemPort
import Foundation
import GroupMembershipPort
import HTTPTransport
import PolicyWire
import ProcessIdentityBoundary
import Synchronization

/// Why the running service ends.
private enum Ending: Sendable { case signal, replaced }

/// Hears why the service has to end, from the first moment of its start. Ending on purpose is no failed start, so the start is taken back at once,
/// before a shutdown that may take longer than launchd waits. While the service is still starting there is nothing to shut down: it ends there.
private final class EndingWaiter: Sendable {
    private let starts: StartGuard
    private let stream: AsyncStream<Ending>
    private let continuation: AsyncStream<Ending>.Continuation
    private let isServing = Mutex(false)
    private let sources: [DispatchSourceSignal]
    init(starts: StartGuard) {
        self.starts = starts
        (stream, continuation) = AsyncStream<Ending>.makeStream(bufferingPolicy: .bufferingOldest(1))
        sources = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)
            return DispatchSource.makeSignalSource(signal: number, queue: .global())
        }
        for source in sources {
            source.setEventHandler { [weak self] in self?.end(.signal) }
            source.resume()
        }
    }
    func end(_ ending: Ending) {
        starts.takeBack()
        isServing.withLock { isServing in
            guard isServing else { exit(OpenConnectionDaemon.status(after: ending)) }
            continuation.yield(ending)
        }
    }
    /// From now on an ending shuts the service down in order.
    func serve() { isServing.withLock { $0 = true } }
    func first() async -> Ending {
        for await ending in stream { return ending }
        return .signal
    }
    deinit { for source in sources { source.cancel() } }
}

@main struct OpenConnectionDaemon {
    #if OPENCONNECTION_DEVELOPMENT
        private static let developmentBuild = true
    #else
        private static let developmentBuild = false
    #endif
    static let help = """
        openconnection-daemon --settings /absolute/owned/settings.json
        openconnection-daemon --validate-settings /absolute/owned/settings.json
        openconnection-daemon --initialize-configuration /absolute/owned/settings.json
        openconnection-daemon --default-settings TEAMID
        openconnection-daemon --help

        Loads the encrypted OpenConnection configuration with the key of the exact
        Keychain service local.openconnection.daemon.configuration/account.
        Without a settings file, --settings first sets the service up: folder, key, empty configuration, settings.
        It replaces nothing that exists. Never prompts for Keychain access, installs launchd jobs, or enables filters.
        Settings require separate explicit developer-team/bundle pins and Mach service labels.
        A distribution build works only with \(FirstRunSetup.settingsFile.path).
        --validate-settings parses and validates only: no Keychain queries or listener startup.
        --initialize-configuration writes the first encrypted configuration (empty, Silent Allow) with the
        existing key, once; it refuses if a configuration already exists.
        --default-settings prints the settings a first start writes for a daemon signed by that team.
        """
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--help"] || arguments == ["-h"] {
            print(help)
            return
        }
        let programFolder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).standardizedFileURL.deletingLastPathComponent()
        if arguments.count == 2, arguments[0] == "--default-settings" { return printDefaultSettings(team: arguments[1], programFolder: programFolder) }
        checkSettingsCommand(arguments)
        // The composition root: the one live clock, file system, HTTP transport and code-signing adapter of this process. Everything
        // below gets them explicitly. The transport's user agent is the online lists' (the geolocation download names its own).
        let clock = SystemClock()
        let fileSystem = LiveFileSystem()
        let transport = URLSessionTransport(userAgent: "OpenConnection-SubscriptionUpdater/1")
        let codeSigning = SecurityCodeSigning()
        let settingsURL = URL(fileURLWithPath: arguments[1])
        do {
            if arguments[0] != "--settings" {
                let settings = try DaemonSettings.load(from: settingsURL, fileSystem: fileSystem)
                if arguments[0] == "--validate-settings" { return print("Settings valid. No Keychain access or listeners started.") }
                return try await initializeConfiguration(settings: settings, keys: try keyProvider(for: settings), fileSystem: fileSystem)
            }
        } catch { fail("Startup rejected: \(error)") }
        await runService(
            settingsURL: settingsURL, programFolder: programFolder,
            environment: HostEnvironment(
                clock: clock, fileSystem: fileSystem, transport: transport, codeSigning: codeSigning, groupMembership: DirectoryGroupMembership(),
                persistConfigurationKey: { identifier in try DaemonSettings.recordConfigurationKey(identifier, in: settingsURL, fileSystem: fileSystem) },
                forgetSystemNames: { SystemNameCache.live.forget() }))
    }
    /// The service from its start to its end.
    private static func runService(settingsURL: URL, programFolder: URL, environment: HostEnvironment) async {
        let (clock, fileSystem) = (environment.clock, environment.fileSystem)
        // Before anything else is touched: whatever ends this start from here on is counted, or taken back.
        let program = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        let starts = StartGuard(settingsFile: settingsURL, program: program, fileSystem: fileSystem, clock: clock)
        let endings = EndingWaiter(starts: starts)
        starts.begin()
        // Also taken before the start, so a replacement during it, or while the start waits, is seen too.
        let watch = ExecutableWatch(executable: program, fileSystem: fileSystem, clock: clock)
        watch.start { endings.end(.replaced) }
        var environment = environment
        environment.starts = starts
        // Not `exit`: a crash report says what was stuck, and nothing that waits for the stuck part can hold it up.
        environment.onHang = { abort() }
        do {
            try await starts.prepare(settingsFile: settingsURL)
            try await setUpIfNeeded(settingsFile: settingsURL, programFolder: programFolder, fileSystem: fileSystem, codeSigning: environment.codeSigning)
            starts.writeIfMissing()
            let loaded = try DaemonSettings.loadOrRestore(from: settingsURL, fileSystem: fileSystem)
            if loaded.restored {
                Log.error(.config, "The service's settings file was no use, so the version it last ran well with is in force")
                starts.tookBackServiceFile()
            }
            let settings = loaded.settings
            let keys = try keyProvider(for: settings)
            // Before the first unlock the data-protected stores may refuse to be read: wait for that instead of exiting (see DataProtectionRetry).
            let runtime = try await DataProtectionRetry.run(clock: clock) { [environment] in
                try await DaemonRuntime.prepare(settings: settings, keys: keys, environment: environment)
            }
            let endsForGood = try await serve(runtime, endings: endings, watch: watch) {
                starts.runs { DaemonSettings.keepLastGood(loaded, of: settingsURL, fileSystem: fileSystem) }
            }
            if endsForGood { removeData(settingsFile: settingsURL, startedWith: settings, fileSystem: fileSystem) }
        } catch {
            await starts.refused()
            fail("Startup rejected: \(error)")
        }
    }
    /// launchd starts the service again only after an unsuccessful exit (KeepAlive), and then runs the new program. After a signal it is started when
    /// a message for one of its Mach services comes.
    fileprivate static func status(after ending: Ending) -> Int32 {
        guard ending == .replaced else { return EXIT_SUCCESS }
        Log.notice(.config, "The program was updated: starting the new one")
        return EXIT_FAILURE
    }
    /// Ends the program unless the arguments are a command with a settings file this build may use.
    private static func checkSettingsCommand(_ arguments: [String]) {
        guard arguments.count == 2, ["--settings", "--validate-settings", "--initialize-configuration"].contains(arguments[0]), arguments[1].hasPrefix("/")
        else { fail("Expected --settings, --validate-settings or --initialize-configuration and an absolute settings path. Use --help.") }
        guard arguments[0] == "--validate-settings" || FirstRunSetup.mayUse(settingsAt: arguments[1], developmentBuild: developmentBuild) else {
            fail("This build works only with the settings in \(FirstRunSetup.settingsFile.path).")
        }
    }
    /// Runs the host until a signal ends it or an update replaces its program. Returns whether the owner wants its data gone with it.
    private static func serve(
        _ runtime: DaemonRuntime, endings: EndingWaiter, watch: ExecutableWatch, started: () -> Void
    ) async throws -> Bool {
        endings.serve()
        try await runtime.start()
        started()
        print("OpenConnection policy host started with explicit pinned peers. Network filtering activation is separate.")
        #if OPENCONNECTION_DEVELOPMENT
            let hang = hangOnRequest(runtime)
            defer { hang.cancel() }
        #endif
        let ending = await endings.first()
        // Asked before the stop, which can take longer than the order holds.
        let endsForGood = ending == .signal && runtime.removesDataNow
        await watch.stop()
        // launchd ends a service that does not stop when it is told to (ExitTimeOut), but knows nothing of an update.
        DispatchQueue(label: "local.openconnection.policy.stop-limit").asyncAfter(deadline: .now() + 60) { abort() }
        do { try await runtime.stop() } catch {
            // What could not be written last is about to be deleted.
            if !endsForGood { fail("Shutdown failed: \(error)") }
        }
        if ending == .replaced { exit(status(after: ending)) }
        return endsForGood
    }
    #if OPENCONNECTION_DEVELOPMENT
        /// `sudo kill -USR1` makes the coordinator hang for good, to try the replacement of a stuck service (`HangWatch`) in a test VM.
        private static func hangOnRequest(_ runtime: DaemonRuntime) -> any DispatchSourceSignal {
            signal(SIGUSR1, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .global())
            source.setEventHandler { Task { await runtime.policy.hangForGood() } }
            source.resume()
            return source
        }
    #endif
    /// Nothing but the installed service's own folder: a daemon started with other settings deletes nothing.
    private static func removeData(settingsFile: URL, startedWith settings: DaemonSettings, fileSystem: any FileSystem) {
        guard settingsFile.path == FirstRunSetup.settingsFile.path else { return }
        // Read again: the key may have been changed since the start.
        let settings = (try? DaemonSettings.load(from: settingsFile, fileSystem: fileSystem)) ?? settings
        do {
            try InstalledData(fileSystem: fileSystem, keychain: SecurityKeychainItemRemover()).remove(settings: settings)
            Log.notice(.config, "Uninstalled: the folder and the keys are gone")
        } catch { fail("The data could not be removed: \(error)") }
    }
    /// Reads only. Besides the configured keys, a rotation target (`recryptConfiguration`) is looked up as a Keychain account of the
    /// same name as its identifier; the operator provisions that item first.
    private static func keyProvider(for settings: DaemonSettings) throws -> RotatableKeychainKeyProvider {
        var known = [settings.keyIdentifier: settings.keychainAccount]
        known[settings.resolvedConfigurationKeyIdentifier] = settings.resolvedConfigurationKeychainAccount
        return try RotatableKeychainKeyProvider(known: known)
    }
    private static func initializeConfiguration(settings: DaemonSettings, keys: RotatableKeychainKeyProvider, fileSystem: any FileSystem) async throws {
        let revision = try await ConfigurationInitializer.initialize(settings: settings, keys: keys, fileSystem: fileSystem)
        print("Initial configuration written (revision \(revision)): no rules, Silent Allow, filter on.")
    }
    static func setUpIfNeeded(settingsFile: URL, programFolder: URL, fileSystem: any FileSystem, codeSigning: any CodeSigningInspecting) async throws {
        let setup = FirstRunSetup(
            fileSystem: fileSystem, codeSigning: codeSigning, keychain: SecurityKeychainReadBackend(), creator: SecurityKeychainKeyCreator(),
            programFolder: programFolder)
        try await setup.runIfNeeded(settingsFile: settingsFile, auditToken: try AuditProcessIdentity.currentProcessAuditToken())
    }
    /// For deployment/verify.py, which compares them with the built bundles.
    static func printDefaultSettings(team: String, programFolder: URL) {
        do {
            let settings = FirstRunSetup.settings(team: team, folder: FirstRunSetup.dataFolder, programFolder: programFolder)
            try settings.validate()
            print(String(decoding: try FirstRunSetup.encoded(settings), as: UTF8.self))
        } catch { fail("No settings for team \(team): \(error)") }
    }
    /// launchd keeps no output of the service, so the reason goes to the system log as well.
    private static func fail(_ message: String) -> Never {
        Log.error(.config, message)
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(EXIT_FAILURE)
    }
}
