# Defects found during the audit

> Part of the [OpenConnection standards audit](README.md). Code snapshot: commit `1464e3b` (branch `main`), audited
> 28 October 2026. Line numbers refer to that commit.

The audit was about structure, but reading every production line turned up real defects as well. This register lists
all 87. Each entry is written up in its area document with the trigger, the outcome and a minimal fix. The audit
itself changed no source code. Wave 0 fixed the fifteen listed under [Status after wave 0](#status-after-wave-0), and
the branch `fix-all-defects` fixed the rest, see [Status after the defect fixes](#status-after-the-defect-fixes).

The lead auditor checked these against the code a second time: BUG-CFG-01 (the tour's mode choice always starts at
Silent Allow and is applied on Finish or Skip from page 2 on, also when the tour is rerun from Settings),
BUG-CFG-02 (`RuleStore.importBackup` has no `guardEditing()`), BUG-CORE-01 (the merge validates and compares each
incoming rule against the whole group, and `Updater.apply` calls it on every refresh), BUG-CLI-01 (the CLI's
`ClientService` inherits the throwing defaults for `dnsLog` and `dnsMetrics`), BUG-UPD-01 (`FileManager.createFile`
replaces an existing file, so the "exists?" guard never fires), BUG-UPD-02 (`rollbackToPrevious` calls
`restorePrevious` with no verification) and BUG-ACT-02 (`Scenes.swift:23` is the only caller of
`startBackgroundTasks` and `connectToInstalledService`).

## How to read the register

**Verdict**

- **Confirmed:** a concrete trigger was traced through the code to the wrong outcome.
- **Latent:** the code is wrong, but no current caller or input reaches it.
- **Plausible:** the outcome depends on run-time behaviour the code cannot settle (SwiftUI scene timing, Security or
  NetworkExtension behaviour, a race). Each of these needs a check in the Parallels VM before it is fixed.

**Severity**

- **High:** wrong or unsafe firewall behaviour in normal use that the user cannot easily see or undo, or a weakened
  security property (signing, update admission).
- **Medium:** wrong behaviour the user can recover from, or serious behaviour limited to a fallback path.
- **Low:** cosmetic, rare, latent, or limited to tools and tests.

| Severity | Confirmed | Plausible | Latent | Total |
|---|---:|---:|---:|---:|
| High | 4 | 5 | 0 | 9 |
| Medium | 14 | 13 | 3 | 30 |
| Low | 22 | 18 | 8 | 48 |
| **Total** | **40** | **36** | **11** | **87** |

**Duplicates.** Two auditors found three defects independently. They keep both IDs, so each area document stays
complete:

- BUG-ACT-01 and BUG-MDL-11 are the same: alerts open a window only from the menu bar label.
- BUG-UPD-04 and BUG-DEP-02 are the same: a dotted `CFBundleVersion` cannot be read by the updater.
- BUG-CLI-02's code-hash crash also exists in `ServiceConnection.swift:55-61` in the app.

## Status after wave 0

Fixed on branch `wave-0-defect-fixes`, 28 October 2026, one commit per defect with a regression test named after the
behaviour. All 14 packages' tests pass on the branch. "VM" marks a fix whose run-time behaviour still needs the
Parallels VM check from [Fix first](#fix-first); its unit tests pass but cannot settle SwiftUI or NetworkExtension timing.

| Defect | Commit | Regression tests | VM |
|---|---|---|---|
| BUG-CLI-01 | `8ddbc13` | none possible without a live service (ClientService wraps a real `AgentClient`) | |
| BUG-CORE-01 | `ad6cff0` | `LargeListMergeTests` (exact semantics, 20,000 into 20,000 in 1.7 s) | |
| BUG-ACT-03 | `601dd0a` | `AlertShortcutsWhileTypingTests` | VM passed: with the Notes field focused, f, o and d went into the note, the lifetime stayed "Until quit" and More Options stayed dimmed; back on Details, f set the lifetime to Forever |
| BUG-UPD-01 | `89edae9` | `KeygenRefusesExistingKeyTests` | |
| BUG-UPD-02 | `3bea9c3` | `RollbackAdmissionTests` | |
| BUG-UPD-03 | `e6008ec` | `ReplayProtectionSurvivesBadStateFileTests` (a deleted file still looks like a first run; see SRP-UPD-02) | |
| BUG-CFG-01 | `7898110` | `WelcomeTourKeepsTheModeTests`. The first-run tour no longer preselects Silent Allow; it shows the mode in force | |
| BUG-CFG-02 | `f14265c` | `ImportAppStateRespectsTheEditingLockTests` | |
| BUG-MDL-01 | `4c8e210` | `UnreadableConfigurationIsKeptTests` (file moved aside as `.unreadable-<time>`) | |
| BUG-MDL-08 | `d4da250` | `UnreadableDestinationLogIsKeptTests` | |
| BUG-MDL-14 | `6568ae5` | `UnreadableServiceSettingsAreNotOverwrittenTests` | |
| BUG-CORE-02 | `919c53c` | `DNSBlockFollowsRuleRankingTests` (168 generated matcher and engine parity cases). Address allows are still not consulted: a DNS query has no resolved address | |
| BUG-PLAT-02 | `06f291a` | `BridgeFailureBeforeHandlerTests` | VM passed: after `launchctl kickstart -k` of the daemon one flow failed open, and from 3 s on flows were decided again (the exact race cannot be forced by hand) |
| BUG-PLAT-03 | `10bdcff` | `DualStackAndScopedFlowPolicyTests` (5 of 6 fail without the fix) | VM passed: in Silent Deny the kernel logged `CFM_OP_DROP` from the filter for TCP to `::ffff:9.9.9.9` and `::ffff:17.253.254.5` on an AF_INET6 socket (fail-open would PASS); flows to the scoped resolver `fe80::21c:42ff:fe00:18%en0` are decided by the local-network allow rule and appear in the traffic list |
| BUG-ACT-01, BUG-MDL-11, BUG-ACT-02 | `704c8a6` | `LaunchStartsBackgroundWorkTests` | VM: with the menu bar item hidden an alert opened its window and the window closed when the alert went away (passed). Main window closed at launch: SwiftUI reopens the main window on relaunch, so that case cannot arise; launched hidden (`open -j`, no window), the app connected to the service at once (before the fix nothing started until the main window appeared). Gap, not a regression: an alert window opened while the app is hidden stays hidden, because nothing brings the app forward for an alert |

VM checks ran on 28 October 2026 with the branch build (filter `20261028.1855`); the Xcode build of the new app entry
point compiles. Found while formatting (28 October 2026, needs a VM check): the configuration store, the settings and state stores and the connection history write with `.completeFileProtectionUnlessOpen` (`EncryptedConfigurationStore.swift:87`, `EncryptedSettingsStore.swift:71`, `:97`, `EncryptedHistory.swift:131`). On this Mac, from the evening of 28 October, every test that reads one of these files back fails with "you don't have permission to view" (86 tests in clone, service, daemon, monitor, cli and app), on old and new code alike and with the screen unlocked; a ten-line program that writes a file with this option and reads it back fails the same way, while a plain file reads fine. The same tests passed earlier that day, and a full `check.py` run later the same evening passed every test on the wave 1 code, so the process context, not the code, decides whether the file can be read. If the same data protection applies to the root daemon, it could be unable to read its rules while the Mac is locked or before the first unlock after a restart. Check in the VM by locking the screen, then restarting the daemon. Open from the checks: an alert should bring the app forward when it is hidden (part of the "alert with the app closed" decision). Seen in passing: the connection history and traffic list stop showing new connections from a process
they already list (`prltoolsd`, even plain IPv4 to a new address), which is unrelated to the fixes and needs its own look.

Not done in wave 0: the AppSettings sections that fail to decode when a field is added (noted under BUG-MDL-01), and
K09's "count and log an envelope that still cannot be built".

## Found in wave 2

The characterization tests of wave 2 (branch `wave-2-pin-behaviour`, 28 October 2026) turned up eight more defects.
Two of them were already in the register: the profile lock is BUG-MDL-15 and the two status tables are BUG-IDN-02. The
other six have no BUG ID. All eight are fixed on `fix-all-defects`. Severity and verdict follow the rules above. "Read" means the defect was found by reading the
code while writing a test, and no test pins it yet.

| Where | Severity | Verdict | What goes wrong |
|---|---|---|---|
| `PolicyCoordinator.ownAllowance` (service) | Medium | Confirmed (read) | An OpenConnection process whose stored code requirement no longer holds is still allowed as own traffic at admission, while the Apple overlay steps aside in the same case. The process must still match the validated team and code identifier, which limits the reach. |
| `RuleStore.addProfile`, `updateProfile` (app) | Medium | Confirmed | With rule editing locked, adding a profile succeeds when profile switching is on, and `updateProfile` has no lock check at all. This goes against invariants.md F30. Whether profile edits fall under the lock is the owner's call. |
| `CodeSignatureChecker` and `AuditProcessIdentity.swift:110-117` (identity) | Medium | Plausible | The two status tables disagree: `errSecCSSignatureInvalid`, `errSecCSResourceRulesInvalid` and `errSecCSBadObjectFormat` mean invalid in the first and unknown in the second, so one process can be classified two ways. The second table cannot be reached from a test. |
| AppSettings `dns` section (app) | Low | Confirmed | A stored `dns` section without `secondary` decodes to no secondary resolver, while the defaults have one. |
| `DNSBlockMatcher` (policy core) | Low | Confirmed (read) | When several deny rules block a name, the DNS matcher credits the exact host rule and the engine credits the higher-priority rule, so the DNS log and the connection log name different rules for one block. |
| `ServiceReplyError(wire:)` (service) | Low | Confirmed (read) | `revision-conflict:<not a number>` is read as revision 0 without an error. |
| CLI geo summary (cli) | Low | Confirmed | `trafficGeoSummary` is declared and forwarded by `ClientService`, but no CLI command calls it. invariants.md K11 says the geo summary works from the CLI. |
| Generated files (deployment) | Low | Confirmed | The tracked `project.pbxproj` and a local `Config/` carry the owner's team `XXXXXXXXXX`. invariants.md D17 describes the placeholder `XXXXXXXXXX`, which is what `generate.py` writes when no `--team` is given. This is a documentation gap. |

The platform tests create real `NEFilterDataProvider` objects by swapping `-[NEProvider init]` for the framework's
`initAllowUnentitled:` inside the test process (`EntitlementBypass`, `filter-platform/Tests`). A later macOS could break all
of them at once.

## Status after the defect fixes

Fixed on branch `fix-all-defects`, 29 October 2026, before wave 3. Every defect in the register, the eight found in
wave 2 and the gaps left by wave 0 have a fix and a regression test, and no `XCTExpectFailure` is left in any package.
The wave 2 tests that pinned a defect now assert the fixed behaviour. `check.py` passes. Each row in
[invariants.md](invariants.md) that names a defect names its regression test.

Two defects are only partly fixed:

- **BUG-MON-05.** The record of where an overflowed share went is kept in memory only, because the snapshot format is
  pinned. After a restart or a roll-up into a coarser tier, `hide` falls back to the old rule. A full fix changes the
  snapshot format and belongs to wave 5.
- **BUG-SUB-03.** Only the comment was wrong. Adblock and plain-list rule IDs stay different, because changing them
  would change the IDs of rules already stored on installed Macs. The IDs are pinned by `SubscriptionRuleIDTests`.

Choices made while fixing, each the safer option for the user:

- Profile edits are refused while rule editing is locked (BUG-MDL-15, F30).
- A restore shows the backup's settings, the security switches first, and applies them only after a confirmation
  (BUG-MDL-13).
- The CLI exits with status 2 for an option the chosen mode does not use, instead of ignoring it (BUG-CLI-04), and
  `--end-date` filters on the time a connection was last seen, as its help says (BUG-CLI-06).
- "Run Test" and the local list download are hidden in builds that cannot run them (BUG-MDL-09). The unused "Include
  extension traffic" switch is removed, and its stored key still loads (BUG-MDL-10).
- The build number is one integer, the minutes since 1970, so the updater can read it and macOS sees it as newer than
  the dotted numbers already installed (BUG-DEP-02, BUG-UPD-04). The updater refuses a dotted or oversized number with
  the reason.
- Uninstall waits up to five minutes for every extension removal to answer, then leaves the daemon registered if
  macOS has not answered (BUG-DEP-04).
- Endpoint Security reports "not entitled" when the extension is in the bundle and no entitlement grants it. No
  activation path was built, because the entitlement cannot be obtained (BUG-DEP-03).
- An unclassified Security status is `SignatureKind.unknown`: the service treats it as "could not be checked" and
  stores no requirement for it, and the app shows "Signature could not be checked" (BUG-IDN-01).
- With every resolver failed, a trust, pin or certificate failure is reported over a plain transport failure, the
  primary's first (BUG-RES-01).
- The map labels and the monitor's "local network" filter follow the engine's Local Network set. The monitor also
  hides loopback and the broadcast address (BUG-SVC-04, BUG-MDL-06). Both ask `PolicyCore.LocalNetwork`, the type the
  engine matches with, so the app keeps no copy of the ranges (wave 4).
- Flows that stay open but idle are retired only when the table is full (BUG-MON-03).
- The daemon waits and retries, from 2 s up to every 30 s, when a store read is refused before the first unlock after
  a restart, instead of exiting so that launchd restarts it every 10 s (the data-protection risk under
  [Status after wave 0](#status-after-wave-0)).

The owner's report that repeat connections from one process stop appearing in the history could not be reproduced in
`ConnectionHistory` or `TrafficStats`: 1,500 repeat connections to new addresses are all stored and listed. The likely
cause was the history store refusing an observation older than its saved watermark. A clock step in the VM or two
interleaved reports in `ProviderIPC.report` could trigger it, and the BUG-MON-04 fix accepts such observations.

**VM checks, 29 October 2026** (development build `29887167`):

- Passed: the build number. `29887167` replaced the installed `20261028.1855` filter without a prompt (BUG-DEP-02).
- Passed: repeat connections. Eight connections from one program to eight new IPv4 addresses all appear in
  `openconnection log`. As before, `prlctl exec` traffic is attributed to `prltoolsd`.
- Passed: a start before anyone logs in. After a restart the VM stopped at the login window. The daemon started
  once, never exited, read its stores and served the filter. No read was refused, so the new retry never ran: it
  stays as a safety net for a Mac where data protection does refuse the read.

**VM checks after the owner logged in, 29 October 2026** (same build, Interactive and Silent Deny modes):

- Passed: IPv4-mapped flows (BUG-CORE-05, K09). A connection to `::ffff:1.1.1.1` on an IPv6 socket was allowed by an
  allow rule for `1.1.1.1`, and the history lists it as `1.1.1.1:80` under that rule. The control, `::ffff:1.0.0.1` with
  no rule, was dropped in Silent Deny.
- Passed: K09 log lines. No "flow allowed without a policy decision: no envelope" line was logged from the login to the
  end of the checks.
- Passed: no flow left hanging while the daemon is away (BUG-PLAT-05). With the daemon killed, six connections were
  answered within 25 ms (allowed, the current fail mode). With the daemon paused for 8 s, six connections waited and then
  got its answer (denied). None hung.
- Passed: a wrong DNS pin (BUG-RES-01). With a DoH resolver pinned to a key that cannot match, every lookup whose
  connection reached the TLS handshake failed in about 30 ms as "resolver authentication failed". Some lookups timed out
  after 5 s instead; the network log shows that their TCP connection to `1.1.1.1:443` never got an answer to its SYN,
  probably the server throttling repeated failed handshakes, so the resolver reported the timeout correctly.
- Passed: an alert while the app is hidden. With the app launched hidden (`open -j`), a connection that needed an
  answer brought OpenConnection to the front with the Connection Alert window.
- Passed: "Float on top" (BUG-MDL-10). The standalone monitor window sits at the floating window level when the setting
  is on and at the normal level when it is off, and it follows the setting while the app runs. The main window stays at
  the normal level.
- Passed: editing while the service is away (BUG-MDL-04). With the daemon killed and its replacement paused, the Rules
  screen kept the service's rules, showed "The policy service is not reachable, so rules cannot be changed until it
  reconnects", and refused a rule switch with the same message. After the daemon resumed the banner went away and the
  rules showed the service's state. A daemon that is only paused does not break the connection, so the app keeps
  waiting and sends an edit made meanwhile once the daemon answers; that edit is not lost.
- Passed: the restore review (BUG-MDL-13). For a file that flips "Allow Apple programs automatically" and "Verify the
  filter against the service's decisions", the review page listed both with the current and the file's value, and
  "Apply these settings from the file" was off. Restored without ticking it (macOS asks for an administrator password),
  both switches kept their values, and an ordinary setting from the file ("Float on top") was applied.
- Found: the restore wizard's open panel greyed out every `.lsbackup` file, on the VM and on the owner's Mac. Both have
  the vendor's backup type registered for the extension (`at.obdev.littlesnitch.backup`, which conforms to XML), so the
  wizard's type, which had to conform to JSON, fell back to plain JSON. Fixed: the open and save panels take every
  type the system knows for `.lsbackup` (`BackupFileTypeTests`).
- Not checked: uninstall order (BUG-DEP-04, BUG-DEP-05). It removes the filter, the DNS proxy and the daemon from the
  VM, and putting them back needs the owner's approval in System Settings.

## Fix first

These reach users or weaken a protection now. Each needs a regression test, and the Plausible ones a VM check first.

1. **BUG-CFG-01, High.** Rerunning the welcome tour can switch the firewall to Silent Allow. Initialise the tour's mode
   from `model.operationMode` and apply it only when the user picked one.
2. **BUG-UPD-02, High.** Rollback installs whatever is in the backup folder with no signature or Team ID check. Run the
   same admission as an update (see SRP-UPD-01).
3. **BUG-UPD-01, High.** `make-appcast keygen` overwrites the signing key. Refuse when the file exists.
4. **BUG-CORE-01, High.** A large subscription refresh never finishes in the root daemon. Index the group by
   equivalence key once.
5. **BUG-MDL-01, BUG-MDL-08, BUG-MDL-14, Medium to High.** Unreadable configuration, destination CSV or settings
   envelope is replaced by an empty or local value and then written back. Move unreadable data aside and refuse to
   save over it.
6. **BUG-PLAT-03, High (Plausible).** A flow whose remote address family does not match the socket's (IPv4 on a
   dual-stack socket, scoped IPv6) gets no envelope and is allowed without asking the policy. Check in the VM, then
   map IPv4-mapped and scoped addresses before comparing.
7. **BUG-ACT-01/BUG-MDL-11 and BUG-ACT-02, High (Plausible).** Alerts, shortcuts, the ticker and the service
   connection start from views. Check in the VM with the menu bar item hidden and with the main window closed at
   launch.
8. **BUG-ACT-03, High (Plausible).** Single-letter alert shortcuts may answer an alert while the user types a note.
9. **BUG-CFG-02, Medium.** "Import App State" ignores the rule-editing lock.
10. **BUG-CORE-02, Medium.** The DNS block matcher blocks names the engine allows. Derive it from the engine's ranking.
11. **BUG-PLAT-02, Medium.** A bridge that fails before its failure handler is set is never reconnected, and every
    flow is allowed until restart.
12. **BUG-UPD-03, Medium.** Update replay protection resets when the preferences file cannot be read or written.

## Register

Sorted by severity, then verdict. Titles link to the full entry.

| Defect | Severity | Verdict | What goes wrong |
|---|---|---|---|
| [BUG-CFG-01](areas/app-views-configuration.md#bug-cfg-01-finishing-or-skipping-the-welcome-tour-can-switch-the-operation-mode-to-silent-allow) | High | Confirmed | Finishing or skipping the welcome tour can switch the operation mode to Silent Allow |
| [BUG-CORE-01](areas/policy-core.md#bug-core-01-ruleimportermerge-is-quadratic-in-list-size) | High | Confirmed | `RuleImporter.merge` is quadratic in list size |
| [BUG-UPD-01](areas/updater.md#bug-upd-01-make-appcast-keygen-overwrites-an-existing-signing-key) | High | Confirmed | `make-appcast keygen` overwrites an existing signing key |
| [BUG-UPD-02](areas/updater.md#bug-upd-02-rollback-installs-a-backup-without-any-signature-or-team-id-check) | High | Confirmed | Rollback installs a backup without any signature or Team ID check |
| [BUG-ACT-01](areas/app-views-activity.md#bug-act-01-with-the-menu-bar-item-hidden-connection-alerts-never-open-a-window-and-shortcuts-are-never-registered) | High | Plausible | With the menu bar item hidden, connection alerts never open a window and shortcuts are never registered |
| [BUG-ACT-02](areas/app-views-activity.md#bug-act-02-the-service-connection-and-the-one-second-ticker-start-only-when-the-main-window-appears) | High | Plausible | The service connection and the one-second ticker start only when the main window appears |
| [BUG-ACT-03](areas/app-views-activity.md#bug-act-03-unmodified-letter-shortcuts-on-the-alert-may-fire-while-typing-in-the-notes-field) | High | Plausible | Unmodified letter shortcuts on the alert may fire while typing in the Notes field |
| [BUG-MDL-01](areas/app-models.md#bug-mdl-01-a-configuration-file-that-fails-to-decode-starts-an-empty-store-and-is-then-overwritten) | High | Plausible | A configuration file that fails to decode starts an empty store and is then overwritten |
| [BUG-PLAT-03](areas/platform.md#bug-plat-03-a-flow-whose-remote-text-does-not-match-its-socket-family-is-allowed-without-policy) | High | Plausible | A flow whose remote text does not match its socket family is allowed without policy |
| [BUG-CFG-02](areas/app-views-configuration.md#bug-cfg-02-import-app-state-json-ignores-the-rule-editing-lock) | Medium | Confirmed | "Import App State (JSON)…" ignores the rule-editing lock |
| [BUG-CLI-01](areas/cli.md#bug-cli-01-dns-log-and-the-geo-summary-always-fail-against-the-real-service) | Medium | Confirmed | `dns-log` and the geo summary always fail against the real service |
| [BUG-CORE-02](areas/policy-core.md#bug-core-02-dnsblockmatcher-blocks-a-name-the-engine-allows-when-a-higher-priority-allow-any-rule-exists) | Medium | Confirmed | `DNSBlockMatcher` blocks a name the engine allows when a higher-priority allow-any rule exists |
| [BUG-CORE-03](areas/policy-core.md#bug-core-03-lsrulesexporter-writes-hide-notify-and-sound-rules-as-ordinary-allow-rules) | Medium | Confirmed | `LSRulesExporter` writes hide, notify and sound rules as ordinary allow rules |
| [BUG-CORE-04](areas/policy-core.md#bug-core-04-group-level-state-is-dropped-by-the-exporters-without-a-finding) | Medium | Confirmed | Group-level state is dropped by the exporters without a finding |
| [BUG-MDL-02](areas/app-models.md#bug-mdl-02-blocked--24h-depends-on-the-monitor-range-and-the-1000-row-limit) | Medium | Confirmed | "Blocked / 24h" depends on the Monitor range and the 1,000-row limit |
| [BUG-MDL-03](areas/app-models.md#bug-mdl-03-a-failed-automatic-answer-leaves-the-alert-with-no-countdown) | Medium | Confirmed | A failed automatic answer leaves the alert with no countdown |
| [BUG-MDL-04](areas/app-models.md#bug-mdl-04-a-service-drop-switches-the-store-to-local-mode-and-discards-edits-made-meanwhile) | Medium | Confirmed | A service drop switches the store to local mode and discards edits made meanwhile |
| [BUG-MDL-08](areas/app-models.md#bug-mdl-08-destinationlog-overwrites-a-csv-it-cannot-read) | Medium | Confirmed | `DestinationLog` overwrites a CSV it cannot read |
| [BUG-MON-01](areas/monitor.md#bug-mon-01-a-failed-compact-leaves-the-actor-with-a-closed-journal-handle) | Medium | Confirmed | A failed `compact()` leaves the actor with a closed journal handle |
| [BUG-PLAT-01](areas/platform.md#bug-plat-01-a-cancelled-timer-in-dnsblockgateverdict-can-report-unavailable-in-place-of-the-real-answer) | Medium | Confirmed | A cancelled timer in `DNSBlockGate.verdict` can report `.unavailable` in place of the real answer |
| [BUG-PLAT-02](areas/platform.md#bug-plat-02-a-bridge-failure-before-the-failure-handler-is-registered-leaves-a-dead-bridge-and-no-reconnect) | Medium | Confirmed | A bridge failure before the failure handler is registered leaves a dead bridge and no reconnect |
| [BUG-RES-01](areas/resolver.md#bug-res-01-trust-pin-and-certificate-failures-surface-as-transport-and-never-as-typed-errors) | Medium | Confirmed | Trust, pin and certificate failures surface as `transport` and never as typed errors |
| [BUG-UPD-03](areas/updater.md#bug-upd-03-replay-protection-is-lost-when-the-preferences-file-is-unreadable-or-cannot-be-written) | Medium | Confirmed | Replay protection is lost when the preferences file is unreadable or cannot be written |
| [BUG-ACT-04](areas/app-views-activity.md#bug-act-04-show-rules-is-lost-when-the-main-window-is-not-open) | Medium | Plausible | "Show Rules" is lost when the main window is not open |
| [BUG-CORE-05](areas/policy-core.md#bug-core-05-ipv4-mapped-ipv6-remote-addresses-never-match-ipv4-rules) | Medium | Plausible | IPv4-mapped IPv6 remote addresses never match IPv4 rules |
| [BUG-DEP-04](areas/deployment.md#bug-dep-04-uninstallall-unregisters-the-daemon-after-a-fixed-3-seconds-whether-or-not-the-extensions-have-stopped) | Medium | Plausible | `uninstallAll` unregisters the daemon after a fixed 3 seconds, whether or not the extensions have stopped |
| [BUG-IDN-01](areas/identity.md#bug-idn-01-an-unclassified-security-status-is-reported-as-an-unsigned-program) | Medium | Plausible | An unclassified Security status is reported as an unsigned program |
| [BUG-MDL-11](areas/app-models.md#bug-mdl-11-connection-alerts-open-a-window-only-from-the-menu-bar-label) | Medium | Plausible | Connection alerts open a window only from the menu bar label |
| [BUG-MDL-13](areas/app-models.md#bug-mdl-13-a-restore-applies-the-backups-settings-including-security-switches-without-showing-them) | Medium | Plausible | A restore applies the backup's settings, including security switches, without showing them |
| [BUG-MDL-14](areas/app-models.md#bug-mdl-14-an-undecodable-service-settings-envelope-is-overwritten-by-the-local-settings) | Medium | Plausible | An undecodable service settings envelope is overwritten by the local settings |
| [BUG-MON-03](areas/monitor.md#bug-mon-03-flows-that-never-report-closed-are-never-retired-and-later-exhaust-the-table) | Medium | Plausible | Flows that never report `closed` are never retired and later exhaust the table |
| [BUG-MON-04](areas/monitor.md#bug-mon-04-the-persisted-watermark-makes-a-backwards-clock-step-stop-recording) | Medium | Plausible | The persisted watermark makes a backwards clock step stop recording |
| [BUG-PLAT-05](areas/platform.md#bug-plat-05-a-flow-can-be-resumed-before-handlenewflow-returns-pause) | Medium | Plausible | A flow can be resumed before `handleNewFlow` returns `.pause()` |
| [BUG-SUB-05](areas/subscriptions.md#bug-sub-05-a-restart-between-state-saved-and-rules-applied-leaves-old-rules-with-new-validators) | Medium | Plausible | A restart between "state saved" and "rules applied" leaves old rules with new validators |
| [BUG-SVC-01](areas/service.md#bug-svc-01-an-invalid-additional-range-in-the-saved-settings-resets-every-enforced-setting-to-its-default) | Medium | Plausible | An invalid additional range in the saved settings resets every enforced setting to its default |
| [BUG-SVC-03](areas/service.md#bug-svc-03-untildate-rules-are-judged-against-the-filters-timestamp) | Medium | Plausible | `untilDate` rules are judged against the filter's timestamp |
| [BUG-DEP-02](areas/deployment.md#bug-dep-02-the-build-number-written-by-buildpy-cannot-be-read-by-the-updater) | Medium | Latent | The build number written by `build.py` cannot be read by the updater |
| [BUG-MDL-12](areas/app-models.md#bug-mdl-12-without-the-public-suffix-list-a-domain-rule-is-built-for-couk) | Medium | Latent | Without the public suffix list a domain rule is built for `co.uk` |
| [BUG-UPD-04](areas/updater.md#bug-upd-04-a-dotted-or-large-cfbundleversion-makes-the-running-app-unupdatable) | Medium | Latent | A dotted or large `CFBundleVersion` makes the running app unupdatable |
| [BUG-ACT-07](areas/app-views-activity.md#bug-act-07-the-dns-lookups-widget-never-shows-a-value) | Low | Confirmed | The "DNS Lookups" widget never shows a value |
| [BUG-CFG-03](areas/app-views-configuration.md#bug-cfg-03-the-editor-can-say-inactive-because-) | Low | Confirmed | The editor can say "Inactive because ." |
| [BUG-CFG-04](areas/app-views-configuration.md#bug-cfg-04-approve-and-select-next-can-select-a-rule-the-list-does-not-show) | Low | Confirmed | "Approve and Select Next" can select a rule the list does not show |
| [BUG-CLI-02](areas/cli.md#bug-cli-02-a-non-ascii---code-hash-crashes-the-tool-instead-of-printing-a-usage-error) | Low | Confirmed | A non-ASCII `--code-hash` crashes the tool instead of printing a usage error |
| [BUG-CLI-03](areas/cli.md#bug-cli-03-log-traffic---stream---begin-date-never-shows-connections-beyond-the-oldest-500) | Low | Confirmed | `log-traffic --stream --begin-date` never shows connections beyond the oldest 500 |
| [BUG-CLI-04](areas/cli.md#bug-cli-04-log-traffic-totals-and---top-silently-ignore-filters) | Low | Confirmed | `log-traffic` totals and `--top` silently ignore filters |
| [BUG-CLI-05](areas/cli.md#bug-cli-05-a-valid-global-cluster-with-a-valued-option-such-as--vu-root-is-rejected) | Low | Confirmed | A valid global cluster with a valued option, such as `-vu root`, is rejected |
| [BUG-CLI-06](areas/cli.md#bug-cli-06---end-date-is-documented-as-last-seen-before-and-filters-on-first-seen) | Low | Confirmed | `--end-date` is documented as "last seen before" and filters on first seen |
| [BUG-CORE-08](areas/policy-core.md#bug-core-08-encryptedconfigurationstoresave-leaves-the-file-with-default-permissions-until-the-next-call) | Low | Confirmed | `EncryptedConfigurationStore.save` leaves the file with default permissions until the next call |
| [BUG-DEP-01](areas/deployment.md#bug-dep-01-verifypy-records-that-no-executable-was-launched-but-it-runs-the-built-daemon) | Low | Confirmed | `verify.py` records that no executable was launched, but it runs the built daemon |
| [BUG-DEP-03](areas/deployment.md#bug-dep-03-the-activator-reports-endpoint-security-as-unavailable-in-every-build-and-nothing-can-activate-it) | Low | Confirmed | The activator reports Endpoint Security as unavailable in every build, and nothing can activate it |
| [BUG-DMN-02](areas/daemon.md#bug-dmn-02-a-failing-subscription-store-reads-as-no-subscriptions-and-unknown-subscription-inside-the-scheduler) | Low | Confirmed | A failing subscription store reads as "no subscriptions" and "Unknown subscription" inside the scheduler |
| [BUG-GEO-01](areas/geo.md#bug-geo-01-overlapping-ipv6-ranges-are-accepted) | Low | Confirmed | Overlapping IPv6 ranges are accepted |
| [BUG-MDL-05](areas/app-models.md#bug-mdl-05-the-incoming-and-outgoing-monitor-filters-do-nothing-for-service-rows) | Low | Confirmed | The Incoming and Outgoing monitor filters do nothing for service rows |
| [BUG-MDL-06](areas/app-models.md#bug-mdl-06-include-local-network-off-hides-only-four-address-prefixes) | Low | Confirmed | "Include local network" off hides only four address prefixes |
| [BUG-MDL-07](areas/app-models.md#bug-mdl-07-rule-notifications-and-sounds-stop-after-50000-connections) | Low | Confirmed | Rule notifications and sounds stop after 50,000 connections |
| [BUG-MDL-09](areas/app-models.md#bug-mdl-09-run-test-and-local-list-download-cannot-work-in-the-shipped-app) | Low | Confirmed | "Run Test" and local list download cannot work in the shipped app |
| [BUG-MDL-10](areas/app-models.md#bug-mdl-10-three-monitor-settings-are-saved-and-never-read) | Low | Confirmed | Three Monitor settings are saved and never read |
| [BUG-SUB-02](areas/subscriptions.md#bug-sub-02-lists-with-crlf-line-endings-get-doubled-line-numbers) | Low | Confirmed | Lists with CRLF line endings get doubled line numbers |
| [BUG-SUB-03](areas/subscriptions.md#bug-sub-03-adblock-rule-ids-differ-from-plain-list-rule-ids-contrary-to-the-comment) | Low | Confirmed | Adblock rule IDs differ from plain-list rule IDs, contrary to the comment |
| [BUG-SVC-02](areas/service.md#bug-svc-02-re-evaluation-paths-apply-fewer-overlays-than-a-new-admission) | Low | Confirmed | Re-evaluation paths apply fewer overlays than a new admission |
| [BUG-SVC-04](areas/service.md#bug-svc-04-the-map-labels-addresses-local-network-that-the-rule-engine-does-not-treat-as-local) | Low | Confirmed | The map labels addresses "Local Network" that the rule engine does not treat as local |
| [BUG-ACT-05](areas/app-views-activity.md#bug-act-05-the-dns-log-now-button-probably-does-nothing) | Low | Plausible | The DNS log "Now" button probably does nothing |
| [BUG-CFG-05](areas/app-views-configuration.md#bug-cfg-05-a-failed-allow-n-apps-leaves-earlier-rules-in-place-and-the-apps-still-ticked) | Low | Plausible | A failed "Allow N Apps" leaves earlier rules in place and the apps still ticked |
| [BUG-CFG-06](areas/app-views-configuration.md#bug-cfg-06-a-navigation-request-made-while-the-main-window-is-closed-is-dropped) | Low | Plausible | A navigation request made while the main window is closed is dropped |
| [BUG-CORE-07](areas/policy-core.md#bug-core-07-hostnames-with-an-underscore-cannot-be-attributed-by-dns) | Low | Plausible | Hostnames with an underscore cannot be attributed by DNS |
| [BUG-CORE-09](areas/policy-core.md#bug-core-09-disabled-ip-ranges-match-only-by-identical-text-and-only-when-every-value-is-disabled) | Low | Plausible | Disabled IP ranges match only by identical text and only when every value is disabled |
| [BUG-DEP-05](areas/deployment.md#bug-dep-05-the-daemon-step-is-marked-completed-right-after-register-before-approval) | Low | Plausible | The daemon step is marked completed right after `register()`, before approval |
| [BUG-DMN-01](areas/daemon.md#bug-dmn-01-subscriptionmanagerremovedeleterules-true-removes-the-subscription-first-and-can-fail-without-announcing-it) | Low | Plausible | `SubscriptionManager.remove(deleteRules: true)` removes the subscription first and can fail without announcing it |
| [BUG-GEO-02](areas/geo.md#bug-geo-02-a-state-write-failure-after-the-swap-reports-a-failed-update-and-the-new-database-is-not-loaded) | Low | Plausible | A state-write failure after the swap reports a failed update, and the new database is not loaded |
| [BUG-MDL-15](areas/app-models.md#bug-mdl-15-updateprofile-and-addprofile-ignore-the-edit-lock) | Low | Plausible | `updateProfile` and `addProfile` ignore the edit lock |
| [BUG-MON-02](areas/monitor.md#bug-mon-02-append-ignores-a-failed-truncate-and-can-bury-later-records-behind-a-torn-one) | Low | Plausible | `append` ignores a failed truncate and can bury later records behind a torn one |
| [BUG-MON-05](areas/monitor.md#bug-mon-05-bump-and-unbump-disagree-at-the-key-cap-so-hide-can-subtract-from-the-wrong-key) | Low | Plausible | `bump` and `unbump` disagree at the key cap, so `hide` can subtract from the wrong key |
| [BUG-PLAT-04](areas/platform.md#bug-plat-04-a-stop-during-the-settings-retry-loop-leaves-a-running-proxy-behind) | Low | Plausible | A stop during the settings retry loop leaves a running proxy behind |
| [BUG-RES-02](areas/resolver.md#bug-res-02-one-unmatched-udp-datagram-fails-the-whole-exchange) | Low | Plausible | One unmatched UDP datagram fails the whole exchange |
| [BUG-SUB-04](areas/subscriptions.md#bug-sub-04-an-ordinary-exception-removes-a-important-block) | Low | Plausible | An ordinary exception removes a `$important` block |
| [BUG-SVC-06](areas/service.md#bug-svc-06-a-failed-hide-drops-the-whole-pending-batch) | Low | Plausible | A failed hide drops the whole pending batch |
| [BUG-SVC-09](areas/service.md#bug-svc-09-two-concurrent-subscribetochanges-calls-leave-a-subscription-that-is-never-removed) | Low | Plausible | Two concurrent `subscribeToChanges` calls leave a subscription that is never removed |
| [BUG-UPD-05](areas/updater.md#bug-upd-05-ditto-can-block-forever-on-a-full-stderr-pipe-and-the-unpacked-size-is-not-capped) | Low | Plausible | `ditto` can block forever on a full stderr pipe, and the unpacked size is not capped |
| [BUG-UPD-06](areas/updater.md#bug-upd-06-a-failed-restore-can-delete-the-only-copy-of-the-previous-version) | Low | Plausible | A failed restore can delete the only copy of the previous version |
| [BUG-ACT-06](areas/app-views-activity.md#bug-act-06-localpanel-force-unwraps-signatureissue) | Low | Latent | `localPanel` force unwraps `signatureIssue` |
| [BUG-CORE-06](areas/policy-core.md#bug-core-06-a-failed-encode-would-give-every-imported-rule-the-same-id) | Low | Latent | A failed encode would give every imported rule the same ID |
| [BUG-IDN-02](areas/identity.md#bug-idn-02-the-two-validity-classifications-disagree-for-three-security-statuses) | Low | Latent | The two validity classifications disagree for three Security statuses |
| [BUG-SUB-01](areas/subscriptions.md#bug-sub-01-a-cancelled-fetch-is-recorded-as-a-transport-failure-and-starts-the-backoff) | Low | Latent | A cancelled fetch is recorded as a transport failure and starts the backoff |
| [BUG-SUB-06](areas/subscriptions.md#bug-sub-06-updatedue-discards-earlier-results-when-a-later-update-throws) | Low | Latent | `updateDue` discards earlier results when a later update throws |
| [BUG-SVC-05](areas/service.md#bug-svc-05-rejectedrecords-is-read-without-the-lock) | Low | Latent | `rejectedRecords` is read without the lock |
| [BUG-SVC-07](areas/service.md#bug-svc-07-a-failed-permission-change-after-a-save-leaves-the-in-memory-settings-revision-stale) | Low | Latent | A failed permission change after a save leaves the in-memory settings revision stale |
| [BUG-SVC-08](areas/service.md#bug-svc-08-a-stopped-coordinator-turns-a-stored-rule-into-not-stored) | Low | Latent | A stopped coordinator turns a stored rule into "not stored" |
