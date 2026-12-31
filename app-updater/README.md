# OpenConnectionUpdater

A software updater for OpenConnection that trusts only a signed feed. It has a library, `OpenConnectionUpdater`, which the app links, and the release tool
`make-appcast`. No third-party dependencies (CryptoKit, Security, Foundation).

## What it checks

- **Feed.** An HTTPS URL plus a set of allowed hosts; redirects off HTTPS or off the set are refused. The feed is a JSON appcast signed with Ed25519 over
  its exact bytes, with the public key pinned in the app. `generatedAt` never moves back, so an old feed cannot be replayed.
- **Download.** SHA-256 and exact size must match the signed feed. The size limit is enforced while streaming.
- **Bundle.** Strict static code signature validation, and the Team ID must equal the running app's own (an unsigned running app refuses everything).
  Bundle identifier, version and build must match both the running app and the feed entry.
- **Downgrades** are refused three times: an item not newer than the running build, the bundle's build checked again after unpacking, and a replayed feed.
- **Install.** The new app is copied next to the target and swapped in with `renamex_np(RENAME_SWAP)` (two renames where that is unsupported), its
  signature is checked again, and any failure rolls back. One previous version is kept in the backup folder (`rollbackToPrevious()`).

It also has stable and beta channels (beta sees both), skipped versions (ignored by a forced check), a check interval with an earlier retry after a
failure, and a `minimumOS` per item.

## Feed format

`appcast.json` (the envelope):

```json
{ "payload": "<base64 of the JSON below>", "signature": "<base64 Ed25519 over the decoded payload bytes>" }
```

Payload: `{"schema":1,"generatedAt":"2026-10-27T12:00:00Z","items":[{"version":"1.1","build":11,"channel":"stable","minimumOS":"15.4","releaseNotesURL":"https://...","downloadURL":"https://...zip","sha256":"<64 hex>","size":1234567}]}`. Signing the exact bytes avoids any canonical-JSON problem. The signature is checked before the payload is parsed. All URLs must be HTTPS or the feed is not even signable.

## Using it

```swift
let key = try PinnedKey(base64: "<public key printed by make-appcast keygen>")   // pinned in the app
let cfg = try UpdaterConfiguration.forRunningApp(Bundle.main.bundleURL,
    feedURL: URL(string: "https://updates.example.org/appcast.json")!, publicKey: key,
    allowedHosts: ["updates.example.org"],
    stagingRoot: supportDir.appendingPathComponent("Updates/staging"),
    backupDirectory: supportDir.appendingPathComponent("Updates/previous"))
let updater = UpdateController(configuration: cfg, store: FilePreferencesStore(url: supportDir.appendingPathComponent("updates.json")))

switch try await updater.checkForUpdate(force: userPressedButton) {      // .notDue / .upToDate / .available(item)
case .available(let item): // show item.version, item.releaseNotesURL; offer Install / Skip / Later
    updater.skip(item.version)                                          // "Skip This Version"
    let staged = try await updater.stage(item)                          // download + hash + unpack + signature + Team ID
    let receipt = try updater.install(staged)                           // atomic replace, then relaunch (see "What happens after the swap" below)
default: break }
try updater.rollbackToPrevious()                                        // "Go back"
```

Preferences (`UpdatePreferences`: automaticChecks, checkInterval, retryInterval, channel, skippedVersions, lastCheck) live in a `PreferencesStore`, changed with the atomic `update(_:)`. The replay-protection date is a separate `FeedTrustState` that only the controller writes through `FeedTrustStore`; `FilePreferencesStore` keeps both in the one `updates.json`, so resetting the preferences never resets it. Every failure is a typed `UpdateError`, except that a cancelled check throws `CancellationError` and is not recorded as a failed one. Injection points for tests: `URLSession` (use a `URLProtocol` stub), `BundleVerifier`, `Unarchiver`, `InstallFileOps`, a clock.

## Release tool

```
make-appcast keygen --private-key release.key      # writes a 0600 base64 seed, prints the public key to pin
make-appcast sign   --private-key release.key --items items.json --output appcast.json
make-appcast verify --public-key <base64> --feed appcast.json
make-appcast hash   OpenConnection-1.1.zip
```

`items.json` is an array; give `"archive": "OpenConnection-1.1.zip"` (relative to the file) and the tool fills in `sha256` and `size`. The tool refuses a key file readable by group or others. The private key never belongs in the repository: keep it outside the project; tests generate throwaway keys in memory.

## What happens after the swap

The app asks the person to quit and reopen it. The running service notices that its program was replaced and exits, and launchd starts the new
one (`ExecutableWatch`). At its next start the app asks macOS to replace an enabled but older filter (`replaceOutdatedFilter`). The parts are
not replaced at once, so each release must speak the previous release's protocol. None of this has been tried with a signed release.

## Build and test

`swift build` and `swift test` (in a synced folder such as iCloud Drive, add `--scratch-path <a folder outside it>`). The tests use no real network
(`URLProtocol` stub, temporary directories, injected verifiers) and cover: a valid, wrong-key and tampered feed; refused HTTP and off-list hosts; the three
downgrade refusals; hash, size and truncation failures; code signature, Team ID and bundle identifier mismatches; the atomic install with its rollbacks;
unpacking with the real `ditto`; and the real `SecurityBundleVerifier` refusing an unsigned bundle.

Not covered by tests: a real signed bundle, real system extension activation, and installing into `/Applications` as root (needs a privileged helper).
