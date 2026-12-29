import Foundation
import SharedTestSupport
import Testing

private final class BundleAnchor {}

/// Pins the daemon's command line (invariants.md X44) by running the built `openconnection-daemon` executable. Only the forms
/// that never touch the Keychain or start a listener are run: `--help` and `--validate-settings`. `--settings` (listeners, Keychain)
/// and `--initialize-configuration` (writes a configuration) need the provisioned key and are not run here.
@Suite(.tags(.integration))
struct DaemonCommandLineIntegrationTests {
    private let scratch = ScratchFolder("daemon-cli")
    private let usage = """
        openconnection-daemon --settings /absolute/owned/settings.json
        openconnection-daemon --validate-settings /absolute/owned/settings.json
        openconnection-daemon --initialize-configuration /absolute/owned/settings.json
        openconnection-daemon --default-settings TEAMID
        openconnection-daemon --help
        """
    private let refusal = "Expected --settings, --validate-settings or --initialize-configuration and an absolute settings path. Use --help."

    /// The executable is built next to the test bundle (both in the products folder of the scratch path).
    private var executable: URL {
        Bundle(for: BundleAnchor.self).bundleURL.deletingLastPathComponent().appendingPathComponent("openconnection-daemon")
    }

    private func run(_ arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let path = executable
        guard FileManager.default.isExecutableFile(atPath: path.path) else {
            Issue.record("openconnection-daemon is not built next to the test bundle: \(path.path)")
            return (-1, "", "")
        }
        let process = Process()
        process.executableURL = path
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: stdout, as: UTF8.self), String(decoding: stderr, as: UTF8.self))
    }

    private func settingsFile(providerTeam: String = "A1B2C3D4E5") throws -> URL {
        let folder = try scratch.privateDirectory()
        let json = """
            {"providerTeam":"\(providerTeam)","providerBundleIdentifier":"local.openconnection.filter","agentTeam":"A1B2C3D4E5",
            "agentBundleIdentifier":"local.openconnection.app","providerMachService":"local.openconnection.policy.provider",
            "agentMachService":"local.openconnection.policy.agent","configurationPath":"\(folder.path)/configuration.enc",
            "historyPath":"\(folder.path)/history.enc","keychainAccount":"master-v1","keyIdentifier":"configuration-v1",
            "historySaveIntervalSeconds":60}
            """
        let file = folder.appendingPathComponent("settings.json")
        try Data(json.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return file
    }

    /// Pins invariants.md X44: `--help` and `-h` print the four usage lines and exit 0 without touching any settings.
    @Test("help prints the usage and exits zero", arguments: ["--help", "-h"])
    func helpPrintsTheUsageAndExitsZero(flag: String) throws {
        let result = try run([flag])
        #expect(result.status == 0, "\(flag)")
        #expect(result.stdout.hasPrefix(usage + "\n"), "\(flag)")
        #expect(result.stdout.contains("Never prompts for Keychain access, installs launchd jobs, or enables filters."))
    }

    /// Pins invariants.md X44: no arguments, an unknown option, or a relative settings path is refused with exit status 1 and the message.
    @Test(
        "missing or relative arguments are refused with status one",
        arguments: [[String](), ["--start", "/absolute/settings.json"], ["--settings", "relative/settings.json"], ["--settings"]])
    func missingOrRelativeArgumentsAreRefusedWithStatusOne(arguments: [String]) throws {
        let result = try run(arguments)
        #expect(result.status == 1, "\(arguments)")
        #expect(result.stderr == refusal + "\n", "\(arguments)")
        #expect(result.stdout == "", "\(arguments)")
    }

    /// Pins invariants.md X44: `--validate-settings` parses and validates a file, reports it, starts nothing and exits 0.
    @Test("validate-settings accepts a valid file")
    func validateSettingsAcceptsAValidFile() throws {
        let file = try settingsFile()
        let result = try run(["--validate-settings", file.path])
        #expect(result.status == 0)
        #expect(result.stdout == "Settings valid. No Keychain access or listeners started.\n")
        #expect(result.stderr == "")
    }

    /// Pins invariants.md X44: `--validate-settings` on an invalid or missing file exits with status 1 (launchd restarts a rejected start).
    @Test("validate-settings refuses an invalid or missing file")
    func validateSettingsRefusesAnInvalidOrMissingFile() throws {
        let invalid = try settingsFile(providerTeam: "*")
        let rejected = try run(["--validate-settings", invalid.path])
        #expect(rejected.status == 1)
        #expect(rejected.stderr.hasPrefix("Startup rejected: "), "\(rejected.stderr)")
        let missing = try run(["--validate-settings", "/private/tmp/daemon-cli-missing-\(UUID().uuidString)/settings.json"])
        #expect(missing.status == 1)
        #expect(missing.stderr.hasPrefix("Startup rejected: "), "\(missing.stderr)")
    }

    /// deployment/verify.py compares these with the built bundles, so they must be what the daemon itself accepts.
    @Test("default-settings prints settings that validate, for a well-formed team only")
    func defaultSettingsPrintsSettingsThatValidate() throws {
        let printed = try run(["--default-settings", "A1B2C3D4E5"])
        #expect(printed.status == 0)
        let file = try scratch.privateDirectory().appendingPathComponent("settings.json")
        try Data(printed.stdout.utf8).write(to: file)
        #expect(try run(["--validate-settings", file.path]).status == 0)
        #expect(printed.stdout.contains(#""configurationPath" : "/Library/Application Support/OpenConnection/configuration.enc""#))
        #expect(try run(["--default-settings", "*"]).status == 1)
    }
}
