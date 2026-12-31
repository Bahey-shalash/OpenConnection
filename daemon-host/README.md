# OpenConnection daemon host

This Swift package composes the policy service, the encrypted configuration, profile projection and the encrypted store of statistics and connection history (`TrafficStats`) into the daemon executable. Building it installs and activates nothing.

## Startup

`openconnection-daemon --settings /absolute/owned/settings.json` validates the developer-team and bundle pins of each role, the distinct `local.openconnection.*` Mach service names, the key namespace and account and the storage paths. It loads the existing encrypted configuration and validates the selected profile before it builds any listener. A missing or inaccessible key rejects startup without prompting. A distribution build works only with `/Library/Application Support/OpenConnection/settings.json` (`FirstRunSetup.mayUse`).

`--validate-settings <file>` only parses and validates, `--help` only prints usage, and neither touches the Keychain or starts listeners. `--default-settings TEAMID` prints the settings without writing anything.

The Keychain backend is read-only: one exact generic-password service, `local.openconnection.daemon.configuration`, and the configured account. It disables synchronized-item matches and never allows authentication interaction. The configuration uses AES-GCM; the statistics store uses a separate HKDF-SHA256 key (`OpenConnection.TrafficKey.v1`) with its own authenticated journal and snapshot format. The key of the retired history archive is still derived, for the one-time import below. This key management is our own, not compatible with Little Snitch.

Provider and user-agent endpoints are separate and code-pinned (`PolicyService`). Provider flows take identity from the kernel's audit tokens. A user's access to prompts and history is bounded by the connection's effective UID; an administrator also answers for the programs of macOS's service accounts. There is no wildcard or unsigned peer fallback.

`main.swift` is the composition root: it builds the one `SystemClock`, `LiveFileSystem`, `URLSessionTransport` and `SecurityCodeSigning` and hands them to `HostEnvironment`. `DaemonRuntime.prepare` builds every collaborator on these ports. Tests pass a `ManualClock` and a scripted transport.

## First start

Installing means approving the service in the app; nothing has to be run by hand. When the settings file does not exist, `--settings` sets the service up before it starts (`FirstRunSetup`): the folder (root, 0700), a 32-byte key in the System keychain that only the daemon may read, an empty Silent Allow configuration, and last the settings file (0600). An interrupted setup goes on at the next start. Nothing that exists is replaced; if there are encrypted files and no key, it stops and says so instead of making a key that cannot open them. The team it trusts is the one in its own valid signature, so an unsigned or ad-hoc signed daemon does not set itself up.

## Damaged files and an interrupted key change

`HostPreflight` opens the configuration first. A damaged or missing file gives way to the version before the last change, and the log says so. If a re-encryption was cut off, the key the configuration is sealed with decides: settings, service state and code requirements are rewritten under it, and the settings file records it (`DaemonSettings.recordConfigurationKey`). A key that cannot be recorded is logged and tried again at the next start.

`settings.json` has the same step back: the service copies the file it has run well with for a minute to `settings.json.previous` (`DaemonSettings+LastGood`). Rules that can be read but are not valid count as damage too.

## Crashes and hangs

The reasoning is in [`../docs/service-away-plan.md`](../docs/service-away-plan.md).

- `StartGuard` counts the starts that ended within a minute, in `service-starts.json`. After two crashes `HostPreflight` takes the last change to the rules and settings back, unless that would open what is closed (`StepBack`) or a start that lasted has read the file as it is. After three it leaves the long blocklists out of memory; the store goes on naming them in every save. From the fifth start on the service waits before it loads anything, at most 5 minutes. A signal, an update, a restart of the Mac and an uninstall do not count.
- `HangWatch` ends a service whose coordinator gives no sign of life for 15 s, with `abort()`, so the crash report shows what was stuck. Only a request from the filter or the DNS proxy starts the timer. In a development build `sudo kill -USR1 <pid>` makes the coordinator hang, to try it in a VM.
- launchd starts the service again after a crash (`KeepAlive`, at most every 2 s), and after a clean end at the next message for one of its Mach services.

## Shutdown

The statistics store journals every batch as it is recorded, so there are no periodic checkpoints (`historySaveIntervalSeconds` is still accepted and validated and has no effect). SIGTERM and SIGINT shut down in order: stop new admissions, invalidate accepted connections, wait for admitted provider reports and agent changes, stop the coordinator and the schedulers, then write what is queued and apply the batched monitor hides. Concurrent stop callers join the same operation; `flushHistory()` does the same settle for tests. Callers that need a final state must await `stop()`.

## The retired history archive

`historyPath` (`history.enc`) belonged to an earlier history store. At the first start, `LegacyHistoryImport` reads it with the still-derived key and imports it: rows both stores had get the archive's detail, flows only the archive had are added, and every row the archive hid stays hidden. The store then compacts, and only then is `history.enc` deleted. Running it again changes nothing, and a crash anywhere repeats it safely. An archive that cannot be read (wrong key, damaged, too new) is left untouched and logged, and the host runs.

## What the host runs

- **Configuration and subscriptions.** A `ConfigurationService` (encrypted rules and settings), and unless `subscriptionsEnabled` is false a `SubscriptionUpdater`, `SubscriptionScheduler` and `SubscriptionManager`. The scheduler sleeps until the next list is due (at most 1 h, at least 5 s between passes) and applies each download with `ConfigurationService.replaceGroupRules` on the latest revision, so edits made during a download survive and a disabled rule stays disabled. A result that cannot be saved is kept and retried without downloading again, and the list shows as failing with the reason and retry time. `updateNow(id:force:)` joins an update already running.
- **Network discovery** (`NetworkDiscovery`, off with `networkDiscoveryEnabled: false`). `NWPathMonitor` gives interface and gateway, CoreWLAN the SSID (needs Location permission, otherwise nil), the dynamic store the connected VPNs, and routers with one address are told apart by hardware address. Changes go to `ConfigurationService.networkChanged`, in order, retried with back-off. A tunnel without a network service (`wg-quick`, `openvpn` in a terminal) is not seen.
- **Writers.** `configurationWriterUserIDs` names the administrators. Unset (a new installation), the members of the macOS `admin` group are (`GroupMembership` port).
- **Statistics anti-rollback.** `generationCounterKeychainAccount` keeps the counter in a Keychain item (not run: needs signing); `generationCounterPath` keeps it in a file outside the statistics directory, which is what new installations use. With neither, only partial restores are caught. `HostStatus.statistics` and the `trafficStatus` RPC report `ok`, `rollback-detected` or `unavailable`.
- **Application change protection** (`applicationChangeProtection`, default on; requirements in `codeRequirementsPath` or beside the configuration) and the lifecycle listener for the Endpoint Security extension (`lifecycleMachService`, `lifecycleTeam`, `lifecycleBundleIdentifier`, all three or none; the Mach service must also be in the launchd job).
- **Key rotation.** `configurationKeyIdentifier` and `configurationKeychainAccount` give the configuration, settings, state and code-requirement stores a key of their own. `recryptConfiguration` reads a Keychain item named after the new identifier (provisioned by the operator first) and rewrites the settings file; if that write fails the rotation is rolled back.
- **Geolocation.** `geoEnabled` (default true), `geoPath` (default `<configurationPath>.geo`), `geoSeedPath` (the database shipped with the app). `geoUpdatesEnabled` is off by default, so the daemon contacts no server of its own accord. When on, it checks 120 s after start and then every 6 h, downloads this month's DB-IP file (no redirects, DB-IP host only, 400 MB cap), validates it and swaps it in (see [`../geo-lookup`](../geo-lookup/README.md)).
- **DNS telemetry.** A memory-only `DNSTelemetryHub` shared by both listeners.
- **Ticks.** The expiry tick runs every second while something waits, else every five minutes; it also writes connections, applies batched hides and looks for prompts whose process has ended. With nothing going on the host wakes 12 times an hour. `ScheduledLoop` sleeps on wall clock and uptime at once, so a schedule that fell due during sleep runs after waking. `ExecutableWatch` notices through `kqueue` that the app was replaced.

All storage paths (`settingsPath`, `trafficStatsPath`, `subscriptionsPath`, `statePath`, `generationCounterPath`, ...) must be distinct absolute paths; new directories are checked with `LocalStorageBoundary.validateDirectory` and created 0700. Old settings files keep working: the newer keys are optional.

## Tests

```bash
swift test --package-path daemon-host -Xswiftc -warnings-as-errors
```

The tests use generated data, stubbed downloads, manual timers and the test process's own audit token. The real anonymous XPC tests need IPC access. `HostEnvironment` and `ListenerOverride` are the test seams. The Keychain, the production Mach services and launchd are not used.

## Limits

Not tested: a signed daemon under launchd, a System Keychain read under a deployed account, TLS to a real list or geolocation server, callback timing under load, crash and power-loss behaviour. Path checks do not establish the safety of every ancestor directory. The store's files and earlier copies of them can hold identifying data saved before a hide or erase; there is no secure erasure.
