# Command line client

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 30 findings below, 11 are closed,
> 19 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#cli). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `cli/` (`Sources/OpenConnectionCLI` 13 files, `Sources/openconnection/main.swift`, `Package.swift`, `Tests/OpenConnectionCLITests` 7 files).
22 files, 2,906 lines (1,598 source, 1,308 tests).

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Mixed | Each command is a spec plus a function, but `ModelCommands` also owns a persisted file format, format sniffing and the settings merge policy, and three commands decide and act in one function. |
| O Open/closed | Good | `CLI.commands` is a table of `Command(spec, run)` and help text is derived from the specs, so a new command is one enum and one row. Modes and formats inside commands are raw strings. |
| L Liskov substitution | Weak | `ServiceAPI` has default bodies for three requirements that throw "not supported", so the production `ClientService` silently inherits them and `dns-log` fails against a service that supports it. |
| I Interface segregation | Weak | `ServiceAPI` has 20 requirements and every command receives the whole `CommandContext`, using one to four calls. |
| D Dependency inversion | Mixed | Everything the CLI touches is behind `CLIEnvironment` closures and `ServiceAPI`, with an injected clock and sleep, but the client library lives in the `app` package and the installed-service identity is hard-coded. |
| Clean code | Weak | 82 lines over 160 characters in production, five functions over 40 lines, six copies of rules that live elsewhere, and eight uncommented `try?`. |
| Tests | Mixed | A fake service and a real-XPC suite give good command coverage, but one 410-line type covers eight commands, and the one test about the missing DNS calls pins the bug instead of catching it. |

## 1. Summary

- **Command dispatch is table-driven.** `CLI.commands` lists 15 `Command` values, each a `CommandSpec` and an `async throws` function
  ([`CLI.swift:11-27`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L11)). `execute` finds the command with `commands.first(where:)`
  and the overview and per-command help are generated from the specs ([`CLI.swift:40-51`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L40),
  [`ArgumentParsing.swift:39-47`](../../../cli/Sources/OpenConnectionCLI/ArgumentParsing.swift#L39)). There is no hand-written `switch` over command names.
  Inside commands, formats and modes are still raw strings (OCP-CLI-01).
- **`dns-log` and the geo summary cannot work against the real service.** `ClientService` forwards 17 calls and leaves `dnsMetrics`, `dnsLog` and
  `trafficGeoSummary` to the `ServiceAPI` defaults, which throw `CLIError.unsupported` (exit status 3)
  ([`ClientService.swift:29-30`](../../../cli/Sources/OpenConnectionCLI/ClientService.swift#L29),
  [`Environment.swift:34-38`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L34)). `AgentClient` now has all three methods ([`AgentClient.swift:248-271`](../../../app/Sources/AgentClient/AgentClient.swift#L248)). See BUG-CLI-01 and LSP-CLI-01.
- **The CLI depends on the `app` package for `AgentClient`.** `cli/Package.swift` declares `.package(path: "../app")` and uses the `AgentClient` product
  ([`Package.swift:7`](../../../cli/Package.swift#L7), [`Package.swift:10`](../../../cli/Package.swift#L10)). The CLI imports only `AgentClient`, `PolicyCore`,
  `PolicyService`, `ConnectionHistory`, `Security` and `Darwin`, never `OpenConnectionKit` or SwiftUI. The edge still points from a tool to the UI
  package's manifest, and the README says the missing DNS wrappers were blocked because "app/ is not ours" (DIP-CLI-01).
- **Business rules are copied into the CLI.** The per-profile group toggle exists in `RuleStore.setGroup` and in `ruleGroup`, the hex parse of a code hash is
  in the app and the CLI, the CLI has its own `JSONValue` next to `PolicyCore.JSONValue`, `restrictions` re-derives the service's authorization decision,
  and the lsbackup restore counts dropped rules by searching for the text "user mapping" in a message (CC-CLI-03, SRP-CLI-05).
- **Five functions are over 40 lines and each hides an extractable stage.** `ModelCommands.restore` 58, `LogCommands.logTraffic` 56,
  `ManagementCommands.ruleGroup` 55, `ArgumentParser.parse` 54, `CLI.execute` 48, plus `DNSCommands.run` 45 (CC-CLI-01).
  `logTraffic` is three commands (ranking, totals, list and stream) in one function.
- **Six real defects, all in the command layer.** `dns-log` always exits 3 (BUG-CLI-01), a non-ASCII `--code-hash` crashes instead of printing a usage error
  (BUG-CLI-02), `log-traffic --stream --begin-date` never shows connections beyond the oldest 500 (BUG-CLI-03), `log-traffic` totals and `--top` silently
  ignore filters (BUG-CLI-04), a valid global cluster `-vu root` is rejected (BUG-CLI-05), and `--end-date` is documented as "last seen before" but filters on first seen (BUG-CLI-06).
- **The test seam is good.** `CLIEnvironment` injects the streams, files, clock, sleep, time zone, user lookup and connection, so stream commands are tested with a
  recorded sleep log and no real waiting ([`TestSupport.swift:220-226`](../../../cli/Tests/OpenConnectionCLITests/TestSupport.swift#L220)). `RealServiceTests` runs the commands
  against a real code-pinned XPC service.
- **Writes are checked against the revision just read.** `restore-model`, `write-preference`, `rulegroup`, `recrypt-config` and `profile` all send an expected revision,
  so a concurrent change is refused instead of overwritten. `restore-model` is two writes (configuration, then settings) and says so when the second fails
  ([`ModelCommands.swift:259-269`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L259)).
- **`ServiceAPI` is too wide.** 20 requirements, three with default bodies, a fourth place (the `Minimal` struct in a test) that must list all of them when one is added
  (ISP-CLI-01).
- **User text and exit codes are consistent but not centralized.** Exit statuses 0, 1, 2 and 3 come from `CLIError.Kind`, and `Format.describe` switches over the client and
  service error enums without `default:` ([`Formatting.swift:50-81`](../../../cli/Sources/OpenConnectionCLI/Formatting.swift#L50)). The status table is written out again in the overview text, and every
  message is an inline English literal (CC-CLI-05).
- **`CommandTests` is one 410-line type** for global routing, export, restore, preferences, profiles, rule groups, log and traffic, while `BackupFormatTests` and
  `ServiceExtrasTests` are named after topics, not types (TST-CLI-01).

## 2. File inventory

| File | Code lines | Types declared | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `Sources/OpenConnectionCLI/CLI.swift` | 105 | `Command`, `CLI` | Command table, global options, overview, run and execute | PolicyService | Mixed: `execute` also resolves the connection |
| `Sources/OpenConnectionCLI/ArgumentParsing.swift` | 135 | `OptionSpec`, `PositionalSpec`, `CommandSpec`, `ParseError`, `ParsedArguments`, `ArgumentParser` | Option and command specs, help text, tokenizer | Foundation only | Good, one extraction in `parse` |
| `Sources/OpenConnectionCLI/Environment.swift` | 107 | `ServiceAPI`, `TextSink`, `HandleSink`, `BufferSink`, `ConnectionOptions`, `CLIEnvironment`, `CLIError`, `CommandContext` | Service port, output sinks, connection options, environment, errors, context | AgentClient, PolicyCore, PolicyService, ConnectionHistory | Mixed: seven concepts in one file |
| `Sources/OpenConnectionCLI/LiveEnvironment.swift` | 47 | extension of `CLIEnvironment` | Real streams, files, clock, user lookup, signing team | Security, Darwin, PolicyService | Good, the CLI's composition point |
| `Sources/OpenConnectionCLI/ClientService.swift` | 55 | `ClientService`, `ServiceConnector` | `ServiceAPI` over `AgentClient`, code-hash pin parsing | AgentClient, PolicyService | Mixed: forwarding plus pin parsing, three calls missing |
| `Sources/OpenConnectionCLI/Formatting.swift` | 77 | `Format` | Dates, durations, bytes, tables, JSON, error wording | AgentClient, PolicyService | Mixed: formatting plus error presentation |
| `Sources/OpenConnectionCLI/JSONValue.swift` | 71 | `JSONValue` | Editable JSON document, dotted paths | Foundation | Duplicate of `PolicyCore.JSONValue` |
| `Sources/OpenConnectionCLI/ModelCommands.swift` | 260 | `ModelFile`, `ModelCommands` | `export-model`, `restore-model`, backup file format, sniffing, user map, settings merge | PolicyCore, PolicyService | Split: file format, restore planner, commands |
| `Sources/OpenConnectionCLI/LogCommands.swift` | 164 | `LogCommands` (+`Filters`, `LogEntry`) | `log`, `log-traffic`, filters, numeric option helpers | PolicyCore, PolicyService, ConnectionHistory | Split: one command per type, helpers shared |
| `Sources/OpenConnectionCLI/ManagementCommands.swift` | 135 | `ManagementCommands` | `profile`, `rulegroup`, `update-rule-groups`, name matching | PolicyCore, PolicyService | Split: per command, rule-group planner to Core |
| `Sources/OpenConnectionCLI/SettingsCommands.swift` | 102 | `SettingsCommands` (+`Report`) | `list-preferences`, `read-preference`, `write-preference`, `restrictions` | PolicyCore, PolicyService | Mixed: `restrictions` repeats service policy |
| `Sources/OpenConnectionCLI/DNSCommands.swift` | 100 | `DNSCommands` | `dns-log`, log rendering, metrics rendering | PolicyService | One concept, filter parsing to extract |
| `Sources/OpenConnectionCLI/OtherCommands.swift` | 82 | `OtherCommands` | `capture-traffic` stub, `recrypt-config`, `debug-categories` | PolicyService | Mixed: bucket name for three unrelated commands |
| `Sources/openconnection/main.swift` | 4 | none | Calls `CLI.run` with the live environment | OpenConnectionCLI | Good |
| `Package.swift` | 17 | none | Package manifest | `app`, `clone`, `service`, `monitor`, `identity` | Depends on the `app` package |
| `Tests/OpenConnectionCLITests/CommandTests.swift` | 421 | `SeenOptions`, `CommandTests` | Routing, export, restore, preferences, profile, rule groups, log, traffic, errors | CLI, fake service | Split by command |
| `Tests/OpenConnectionCLITests/ServiceExtrasTests.swift` | 216 | `ServiceExtrasTests` | recrypt, debug-categories, dns-log | CLI, fake service | Rename by command |
| `Tests/OpenConnectionCLITests/BackupFormatTests.swift` | 197 | `BackupFormatTests` | lsbackup export and restore | CLI, fake service | Rename `ModelCommandsTests` |
| `Tests/OpenConnectionCLITests/TestSupport.swift` | 242 | `FakeService`, `MemoryFiles`, `Run`, `SleepLog`, helpers | Fake service, environment builder, `invoke` | CLI | Good, belongs in test support |
| `Tests/OpenConnectionCLITests/RealServiceTests.swift` | 95 | `RealServiceTests` | Commands against a real XPC service | CLI, PolicyService | Good, misses dns-log |
| `Tests/OpenConnectionCLITests/ParsingTests.swift` | 89 | `ParsingTests` | Parser, specs, duration and date, `JSONValue`, formatting | CLI | Mixed: four types in one class |
| `Tests/OpenConnectionCLITests/TestDirectoryCleanup.swift` | 23 | `TestDirectoryCleanup` | Temp folder tracking | Foundation | Identical copy of the daemon's file |

## 3. Responsibility maps of the major types

### 3.1 `ModelCommands` ([`ModelCommands.swift:21-284`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L21), 260 code lines)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Persisted model file (`ModelFile`, schema 1) | [6-19](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L6), built at [51-55](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L51) and [277-281](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L277), read at [150-155](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L150) | none | `Configuration`, `JSONValue` |
| `export-model` command | [22-62](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L22) | none | `ServiceAPI`, `Format`, `writeFile` |
| lsbackup export and loss report | [118-148](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L118) | none | `LSBackup` in PolicyCore |
| Format choice and sniffing (`"auto"`, `"model"`, `"lsbackup"` as strings) | [33-37](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L33), [107-116](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L107) | none | `LSBackup.sniff` |
| User mapping | [83-95](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L83), [167-173](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L167) | none | `Rule.userID` |
| Prepare a restore from a model or a backup | [97-105](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L97), [150-211](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L150) | none | `ConfigurationWire`, `LSBackup` |
| Settings merge and terminal-access policy | [230-249](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L230) | none | `JSONValue`, service settings keys |
| Restore sequence (revision check, dry run, backup, two writes) | [213-271](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L213) | none | `ServiceAPI` |
| Save current model before a restore | [274-283](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L274) | none | `ServiceAPI` |

**Verdict.** The enum holds no state, so the size is not a problem by itself. It holds three different kinds of thing: a file format that other tools may read,
decisions (which settings to write, which rules to keep), and I/O sequencing. **Split:** `ModelFile` with its encoder and decoder in `ModelFile.swift`, a pure
`RestorePlan` (settings merge, terminal-access preservation, user mapping) that returns what to write, and the two commands as thin sequences over the plan.

### 3.2 `CLI.execute` ([`CLI.swift:65-115`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L65), 48 code lines)

| Stage | Lines | Kind |
|---|---|---|
| Split leading global options from the command | [66-73](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L66) | Parsing |
| Parse the global options | [74](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L74) | Parsing |
| Version, help and empty-command routing | [75-82](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L75) | Routing |
| Find the command, parse its arguments, command help | [83-88](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L83) | Routing |
| Check `--user` against the process user | [90-96](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L90) | Policy |
| Resolve connection options from flags, environment and the installed app | [97-111](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L97) | Policy |
| Run the command | [112-114](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L112) | Effect |

**Verdict.** Stages 6 and 7 are a pure function from (parsed options, environment variables, installed identity) to `ConnectionOptions` and a thrown usage error.
Today they can only be tested by running a whole command. **Split:** `ConnectionOptions.resolve(parsed:environment:installed:)` and a `GlobalOptions` parse.

### 3.3 `Environment.swift` ([`Environment.swift:8-127`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L8))

| Type | Lines | Role | Notes |
|---|---|---|---|
| `ServiceAPI` | [8-38](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L8) | Port to the service | 20 requirements, 3 default bodies |
| `TextSink`, `HandleSink`, `BufferSink` | [40-52](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L40) | Output | `BufferSink` is only used by tests |
| `ConnectionOptions` | [55-69](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L55) | Where to connect | Holds the installed-service literals |
| `CLIEnvironment` | [71-98](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L71) | Everything the commands touch | 14 stored properties, an 11-parameter initializer |
| `CLIError` | [100-110](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L100) | Exit statuses | Good |
| `CommandContext` | [112-127](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L112) | Lazy service plus output helpers | `@unchecked Sendable` with a lock |

## 4. Findings

### 4.1 Single responsibility

#### SRP-CLI-01 `ModelCommands` owns a persisted format, format detection and the restore decisions as well as two commands
- **Severity:** Medium
- **Rules:** FR-03, FR-11, FR-23
- **Where:** [`ModelCommands.swift:6-19`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L6), [`:107-116`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L107), [`:150-211`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L150)
- **Evidence:** `ModelFile` is a public `Codable` that other tools may read, with `schema: Int` and no validating initializer. It is built from the same four lines in `export` and
  `saveCurrent`. `detectFormat` returns `"lsbackup"` or `"model"` after sniffing.
- **Why it matters:** the backup file is the user's safety net for the whole rule set. Its encoder, decoder and version rule sit in the middle of a command file, with no golden file test.
- **Fix direction:** `ModelFile.swift` with `static func make(snapshot:settings:userID:now:)` (used by both call sites), a `decode(_:)` that checks format and schema, and a golden
  JSON test for schema 1.

#### SRP-CLI-02 `ModelCommands.restore` decides the settings merge inline and the logic is untestable without a service
- **Severity:** Medium
- **Rules:** FR-03, FR-41
- **Where:** [`ModelCommands.swift:213-271`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L213)
- **Evidence:** lines 230-249 read live settings, merge keys, look up `settings.security.allowTerminalAccess` or `allowCommandLineAccess`, and `set` one of two key spellings, all between
  two `await service` calls.
- **Why it matters:** "which settings does a restore write, and does it keep terminal access on" is a security setting rule. Testing a case means building a `FakeService` with settings.
- **Fix direction:** `RestorePlan.settings(restored:live:mergeSettings:preserveTerminalAccess:) -> JSONValue?`, a pure function with a table test, and `restore` as seven named steps.

#### SRP-CLI-03 `LogCommands.logTraffic` is three commands in one function
- **Severity:** Medium
- **Rules:** FR-41, FR-11
- **Where:** [`LogCommands.swift:110-166`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L110)
- **Evidence:** one function handles the ranking (`--top`, lines 119-130), the totals (no `--begin-date`, lines 131-138) and the list or stream (lines 139-165), with
  four early `return`s. `LogCommands` also holds `log` and the numeric helpers `number` and `count` that `DNSCommands` calls.
- **Why it matters:** each mode accepts a different subset of the options, and the function does not say which. That is the cause of BUG-CLI-04.
- **Fix direction:** `TrafficRankingCommand`, `TrafficTotalsCommand`, `TrafficListCommand` chosen by one small function, sharing `PollingOptions` (interval, count) and
  `Filters`. Move `number` and `count` to an `OptionValues` helper.

#### SRP-CLI-04 `ManagementCommands.ruleGroup` lists, plans and applies, and repeats the apply tail
- **Severity:** Medium
- **Rules:** FR-03, FR-04, FR-41
- **Where:** [`ManagementCommands.swift:58-112`](../../../cli/Sources/OpenConnectionCLI/ManagementCommands.swift#L58)
- **Evidence:** the listing (lines 63-76), name resolution (77-84), the per-profile plan (87-102) and the global plan (103-111) are one function. Lines 99-100 and 110-111 are
  the same two statements: `if !operations.isEmpty { _ = try await service.updateConfiguration(...) }` and `lines.forEach { ctx.out($0) }`.
- **Why it matters:** the per-profile toggle (`disabledInProfiles` as a set, empty means `nil`, sorted) is also implemented in
  [`RuleStore.setGroup`](../../../app/Sources/OpenConnectionKit/Models/BuiltInBlocklists.swift#L76) in the app. A rule about which profiles a group applies in has two owners.
- **Fix direction:** a `RuleGroup.setting(disabled:inProfile:)` in PolicyCore used by the app and the CLI, a `RuleGroupPlan` that returns operations and messages, and a renderer for the list.

#### SRP-CLI-05 `restrictions` re-derives the service's authorization decision on the client
- **Severity:** Medium
- **Rules:** FR-04
- **Where:** [`SettingsCommands.swift:79-95`](../../../cli/Sources/OpenConnectionCLI/SettingsCommands.swift#L79)
- **Evidence:** `let blocked = (origin == .terminal && !s.allowTerminalAccess) || (origin == .guiScripting && !s.allowGUIScripting)` repeats the check in
  [`ConfigurationService.swift:158-159`](../../../policy-service/Sources/PolicyService/ConfigurationService.swift#L158), and the notes hard-code which operations need an administrator.
- **Why it matters:** the command prints "refused by the service" or "allowed by settings" from a copy of the rule. If the service changes the rule, the CLI reports the old one.
- **Fix direction:** a `ServiceSettings.authorizes(origin:)` (or an `authorizationReport` call) in PolicyService that both the service and the CLI call.

#### SRP-CLI-06 `CLI.execute` resolves the connection and checks the user inside the dispatcher
- **Severity:** Low
- **Rules:** FR-03, FR-41
- **Where:** [`CLI.swift:90-111`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L90)
- **Evidence:** see section 3.2. The resolution of `serviceName`, `team`, `bundleIdentifier` and `codeHash` from flag, then `OPENCONNECTION_*`, then the installed app, is 15 lines inside `execute`.
- **Why it matters:** it is the identity pin the CLI trusts. Its precedence rules are only tested through whole-command tests (`testConnectionOptionsComeFromFlagsThenEnvironment`).
- **Fix direction:** `ConnectionOptions.resolve(...)` as in section 3.2.

#### SRP-CLI-07 Bucket names and a seven-type file
- **Severity:** Low
- **Rules:** FR-11
- **Where:** [`OtherCommands.swift:4`](../../../cli/Sources/OpenConnectionCLI/OtherCommands.swift#L4), [`ManagementCommands.swift:5`](../../../cli/Sources/OpenConnectionCLI/ManagementCommands.swift#L5),
  [`Environment.swift:8-127`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L8)
- **Evidence:** `OtherCommands` holds an unsupported stub, key rotation and log categories. `ManagementCommands` holds profiles, rule groups and subscription updates. `Environment.swift`
  declares 8 types.
- **Why it matters:** a name like "Other" says the file has no concept.
- **Fix direction:** one file per command (`ProfileCommand`, `RuleGroupCommand`, `UpdateRuleGroupsCommand`, `RecryptCommand`, `DebugCategoriesCommand`, `CaptureTrafficCommand`) and `ServiceAPI.swift`, `Output.swift`,
  `CLIEnvironment.swift`, `CLIError.swift`, `CommandContext.swift`.

### 4.2 Open/closed

#### OCP-CLI-01 Formats, modes, dimensions and outcomes are raw strings compared inside commands
- **Severity:** Medium
- **Rules:** FR-13, FR-14, FR-15, FR-05
- **Where:** [`ModelCommands.swift:33-40`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L33), [`:215-220`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L215),
  [`OtherCommands.swift:56-79`](../../../cli/Sources/OpenConnectionCLI/OtherCommands.swift#L56), [`LogCommands.swift:12`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L12),
  [`ManagementCommands.swift:138`](../../../cli/Sources/OpenConnectionCLI/ManagementCommands.swift#L138)
- **Evidence:** `format(args, allowed: ["auto", "model", "lsbackup"], default: "auto")`, `chosen == "lsbackup" ? ... : ...`, `let modes = ["add", "delete", "set", "factory-reset"].filter(args.flag)` with
  `switch modes[0] { case "add": ... default: // set }`, `["allowed", "denied"].contains(o)`, and `r.outcome == "failed"`.
- **Why it matters:** `default:` in the `debug` switch catches any new mode as "set". A new format needs edits in five places the compiler does not list.
- **Fix direction:** `enum ModelFormat: String, CaseIterable`, `enum LogCategoryAction`, and the service's `TrafficOutcome` and `SubscriptionOutcome` as enums with raw values and an `unknown` case.
  Help text lists `allCases`, as `dns-log --outcome` already does ([`DNSCommands.swift:17`](../../../cli/Sources/OpenConnectionCLI/DNSCommands.swift#L17)).

#### OCP-CLI-02 Adding a command touches three places and a hard-coded test count
- **Severity:** Low
- **Rules:** FR-14
- **Where:** [`CLI.swift:11-27`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L11), [`ParsingTests.swift:49-61`](../../../cli/Tests/OpenConnectionCLITests/ParsingTests.swift#L49)
- **Evidence:** a new command needs its spec, its function and one row. The table is the only list, which is the right shape. The test asserts `CLI.commands.count == vendor.count + 1`, so adding a
  command fails an unrelated test. The global options are a separate hand-written array ([`CLI.swift:29-38`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L29)).
- **Why it matters:** low. The structure is sound and this is the pattern to keep.
- **Fix direction:** let each command type conform to `CLICommand { static var spec; static func run }` and register the types, so the row cannot pair the wrong spec and function. Change the test to check that
  the vendor commands are a subset.

### 4.3 Liskov substitution

#### LSP-CLI-01 `ServiceAPI` defaults make the production service silently "not supported"
- **Severity:** Medium
- **Rules:** FR-21, FR-19
- **Where:** [`Environment.swift:34-38`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L34)
- **Evidence:** `func dnsMetrics() async throws -> DNSMetricsSnapshot { throw CLIError.unsupported("the client library has no DNS metrics call yet") }` and two more. `ClientService` is a `ServiceAPI`
  that omits the three, so the compiler is satisfied.
- **Why it matters:** a protocol requirement with an observable effect has a default body, so the adapter that should implement it compiles without it. That is exactly how BUG-CLI-01 shipped.
- **Fix direction:** remove the three bodies. Make `ClientService` forward the calls. Where an optional capability is real (an older service), model it as a separate protocol or a typed `.unavailable` reply.

### 4.4 Interface segregation

#### ISP-CLI-01 `ServiceAPI` has 20 requirements and every command gets all of them
- **Severity:** Medium
- **Rules:** FR-26
- **Where:** [`Environment.swift:8-32`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L8), [`Environment.swift:112-127`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L112)
- **Evidence:** the limit is 7. Commands use 1 to 4: `profile` uses `configuration`, `setActiveProfile`, `activeProfile`. `trafficGeoSummary` is a requirement that no command calls.
  Adding a service call edits `ServiceAPI`, `ClientService`, `FakeService` and, because of the defaults trick, the `Minimal` struct in
  [`ServiceExtrasTests.swift:192-209`](../../../cli/Tests/OpenConnectionCLITests/ServiceExtrasTests.swift#L192).
- **Why it matters:** the fake and the minimal test struct grow with every call, and no command states what it needs.
- **Fix direction:** capability protocols (`ConfigurationEditing`, `HistoryReading`, `TrafficReading`, `SubscriptionUpdating`, `LogCategoryEditing`, `DNSReading`), `ServiceAPI` as their composition,
  and each command taking the capability it uses.

#### ISP-CLI-02 `CLIEnvironment` is a bag of 14 members for commands that use two to four
- **Severity:** Low
- **Rules:** FR-26, FR-41
- **Where:** [`Environment.swift:71-98`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L71)
- **Evidence:** 14 stored properties and an initializer with 11 parameters (limit 6). `restrictions` needs `clientOrigin`, `log` needs `now`, `timeZone` and `sleep`.
- **Why it matters:** the test builder `makeEnvironment` has to supply all of them every time.
- **Fix direction:** group into `Output` (stdout, stderr), `Files` (read, write, stdin), `Clock` (now, sleep, timeZone) and `Identity` (user ID, lookup, origin, installed service).

### 4.5 Dependency inversion

#### DIP-CLI-01 The CLI depends on the `app` package for `AgentClient`
- **Severity:** Medium
- **Rules:** FR-34
- **Where:** [`Package.swift:7`](../../../cli/Package.swift#L7), [`Package.swift:10`](../../../cli/Package.swift#L10), [`app/Package.swift`](../../../app/Package.swift)
- **Evidence:** `.package(path: "../app")` and `.product(name: "AgentClient", package: "app")`. The `app` package also declares the `OpenConnectionKit` library and the `OpenConnectionApp` executable, which depend on
  `updater` and `geo`. The CLI source imports `AgentClient` in `Environment.swift`, `ClientService.swift` and `Formatting.swift` and nothing from the UI.
  `cli/README.md` records the DNS gap as "needs the app package".
- **Why it matters:** a command line tool resolves and versions a UI package to get a transport client. The ownership of the client is blurred, which is why a CLI feature waited on a change in `app/`.
- **Fix direction:** move `AgentClient` (350 lines, depends on `PolicyService`, `PolicyCore`, `ProcessIdentityBoundary`, `ConnectionHistory`) into its own package that the app and the CLI both depend on.

#### DIP-CLI-02 The installed-service identity is typed in three places
- **Severity:** Low
- **Rules:** FR-40, FR-04
- **Where:** [`Environment.swift:64-68`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L64),
  [`ServiceConnection.swift:42`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L42), `deployment/Config/DaemonSettings.template.json:4` (generated by `generate.py`, not tracked)
- **Evidence:** `options.serviceName = "local.openconnection.policy.agent"` and `options.bundleIdentifier = "local.openconnection.daemon"` are in the CLI and again in the app. The deployment template and `generate.py`
  hold the Mach name too. The environment variable names `OPENCONNECTION_SERVICE`, `_TEAM`, `_BUNDLE_ID`, `_CODE_HASH` are literals in `CLI.swift:99-102` and in four help strings.
- **Why it matters:** these names are the pin the CLI trusts. A rename in the deployment config leaves the CLI and the app pointing at the old service.
- **Fix direction:** one `InstalledService` value in the shared client package, used by the app and the CLI, checked against the deployment template in a test.

### 4.6 Clean code

#### CC-CLI-01 Five functions over 40 lines, and one nearby
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** see the table
- **Evidence:**

| Function | Code lines | What the extra lines hold |
|---|---|---|
| [`ModelCommands.restore`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L213) | 58 | input, revision check, settings merge, summary, dry run, backup, two writes (SRP-CLI-02) |
| [`LogCommands.logTraffic`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L110) | 56 | three modes (SRP-CLI-03) |
| [`ManagementCommands.ruleGroup`](../../../cli/Sources/OpenConnectionCLI/ManagementCommands.swift#L58) | 55 | list, resolve, two plans (SRP-CLI-04) |
| [`ArgumentParser.parse`](../../../cli/Sources/OpenConnectionCLI/ArgumentParsing.swift#L89) | 54 | tokenizer for long and short options, then the positional arity check at lines 135-142 |
| [`CLI.execute`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L65) | 48 | globals, routing, user check, connection resolution (SRP-CLI-06) |
| [`DNSCommands.run`](../../../cli/Sources/OpenConnectionCLI/DNSCommands.swift#L26) | 45 | filter and limit parsing, then the poll loop |

- **Why it matters:** in each case a pure stage is buried between two awaits and cannot be tested alone.
- **Fix direction:** as listed per finding. `parse` keeps its single tokenizer loop and only moves the positional check to `checkPositionals`.

#### CC-CLI-02 82 lines over 160 characters in production sources
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** `awk 'length>160'` over `cli/`: production 81 plus `Package.swift`, tests 67
- **Evidence:** worst lines are `ModelCommands.swift:81` (411), `DNSCommands.swift:89` (323), `:23` (293), `LogCommands.swift:107` (285), `ModelCommands.swift:143` (246), `OtherCommands.swift:15` (244), `:38` (242),
  `SettingsCommands.swift:72` (241). Per file: `OtherCommands.swift` 12 of 87 lines (13.8 %), `DNSCommands.swift` 14 of 107 (13.1 %), `ManagementCommands.swift` 9 of 146, `ModelCommands.swift` 20 of 284 (7 %).
  Most are help strings in `CommandSpec` notes and long `ctx.out("...")` interpolations.
- **Why it matters:** a 411-character help note cannot be reviewed or diffed. The long `ctx.out` lines hide three formatted values each.
- **Fix direction:** help text as multi-line string constants or a `notes` array of short lines, and row formatters (`TrafficRow.text`, `LogEntry.text`) split into named parts. Mechanical wrapping first.

#### CC-CLI-03 Rules and shapes are copied inside the CLI and from other modules
- **Severity:** Medium
- **Rules:** FR-04, FR-10
- **Where:** see the list
- **Evidence:**
  - Two JSON value types: [`JSONValue.swift:4`](../../../cli/Sources/OpenConnectionCLI/JSONValue.swift#L4) and `PolicyCore.JSONValue`. `ModelCommands` spells `PolicyCore.JSONValue` three times and converts between them
    through `jsonData` and `parse` ([`ModelCommands.swift:206`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L206)).
  - Message text as logic: `result.report.findings.filter { $0.ruleSkipped && $0.message.contains("user mapping") }`
    ([`ModelCommands.swift:208`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L208)) matches the sentence "its owner (uid N) is not in the user mapping" built in
    [`LSBackupImporter.swift:184`](../../../policy-core/Sources/PolicyCore/LSBackupImporter.swift#L184). Rewording the message silently reports 0 dropped rules.
  - The code-hash hex parse is in [`ClientService.swift:44-50`](../../../cli/Sources/OpenConnectionCLI/ClientService.swift#L44) and [`ServiceConnection.swift:55-61`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L55).
  - The per-profile group toggle is in `ruleGroup` and in `RuleStore.setGroup` (SRP-CLI-04). "Apple" subscriptions are detected by `hasPrefix("apple")` on the ID or the group ID in
    [`ManagementCommands.swift:126`](../../../cli/Sources/OpenConnectionCLI/ManagementCommands.swift#L126) only, a classification rule with no owner.
  - Client-side `LogCommands.matches` filters history by `localizedCaseInsensitiveContains`, while `log-traffic` sends the same filters to the service, which has its own matching
    ([`LogCommands.swift:46-52`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L46), [`Queries.swift:18`](../../../traffic-stats/Sources/TrafficStats/Queries.swift#L18)).
  - Key-identifier validation: [`OtherCommands.swift:24`](../../../cli/Sources/OpenConnectionCLI/OtherCommands.swift#L24) accepts any 1 to 128 printable characters, while the daemon accepts only `[A-Za-z0-9._-]`
    ([`KeychainKeyProvider.swift:35`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L35)).
  - Repeated inside the CLI: `ModelFile` construction (twice), the `padding(toLength: 7...)` outcome column (twice), the apply tail of `ruleGroup` (twice), `number` and `count` called from `DNSCommands` through `LogCommands`.
- **Why it matters:** each copy is a place where the CLI and the app or service disagree after the next change, and the message-text match fails silently.
- **Fix direction:** one `JSONValue` (the PolicyCore one, extended with the dotted-path helpers), a `kind` or `key` on `LSBackupFinding` for "owner not mapped", `CodeHash.init(hex:)` in the shared client package,
  `RuleGroup` toggle and `SubscriptionInfo.isApple` in Core, and a shared `KeyIdentifier` validator.

#### CC-CLI-04 Literals in logic, and `try?` without reasons
- **Severity:** Low
- **Rules:** FR-43, FR-38, FR-20
- **Where:** [`Formatting.swift:24-26`](../../../cli/Sources/OpenConnectionCLI/Formatting.swift#L24), [`LogCommands.swift:143`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L143),
  [`JSONValue.swift:10-13`](../../../cli/Sources/OpenConnectionCLI/JSONValue.swift#L10), [`JSONValue.swift:46`](../../../cli/Sources/OpenConnectionCLI/JSONValue.swift#L46),
  [`Environment.swift:44`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L44)
- **Evidence:** literals: `3650 * 86400` and the unit table `["s": 1, "m": 60, "h": 3600, "d": 86400]`, page size `500`, limits `1000` and `10`, the `60`-second stream window, `25` findings, `30` seconds
  for stale DNS metrics ([`DNSCommands.swift:86`](../../../cli/Sources/OpenConnectionCLI/DNSCommands.swift#L86)), `0.1...3600` and `1...1_000_000` in the helpers, `"*"` as the all-categories name
  ([`OtherCommands.swift:71`](../../../cli/Sources/OpenConnectionCLI/OtherCommands.swift#L71)), the 10 and 60 second timeouts in two files. `try?` appears 8 times, none with a reason: four decode probes in
  `JSONValue.init(from:)`, one in `fromCommandLine`, `HandleSink.write`, `detectFormat`, and `encoded(pretty:)`, which returns the bytes of `null` when encoding fails. `encoded()` produces the settings
  payload of `write-preference` and `restore-model`, so a failed encode would send `null` as the settings.
- **Why it matters:** the `null` fallback is a destructive write on a failure path. It is unreachable today (`JSONValue` cannot hold a value that fails to encode) but nothing says so.
- **Fix direction:** a `CLILimits` value with named constants, `encoded` that throws, and `// harmless:` comments on the decode probes.

#### CC-CLI-05 Exit codes and user text are consistent, written out twice, and a few paths are rough
- **Severity:** Low
- **Rules:** FR-46, FR-37, FR-20
- **Where:** [`Environment.swift:100-110`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L100), [`CLI.swift:48-49`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L48),
  [`CLI.swift:81`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L81), [`Formatting.swift:68`](../../../cli/Sources/OpenConnectionCLI/Formatting.swift#L68),
  [`LiveEnvironment.swift:17`](../../../cli/Sources/OpenConnectionCLI/LiveEnvironment.swift#L17)
- **Evidence:** the exit status table is `CLIError.Kind` and the sentence "Exit status: 0 success, 1 failure, 2 usage error, 3 not supported by this stack." in the overview. Parse errors map to 2, `CLIError` to its kind and
  anything else to 1, which is a clean scheme. Rough paths: `openconnection help log` prints the overview, not the help of `log` (`if name == "help" { env.stdout.write(overview) }`). `Format.describe` ends in
  `String(describing: error)`, which can print a decoding error's internals. `writeFile` with `--force` opens with `O_TRUNC`, so a failed write leaves the earlier backup truncated. All messages are inline English
  literals and tests match on them.
- **Why it matters:** low. A CLI does not need a string catalogue yet. The truncation matters for the one file users keep as a backup.
- **Fix direction:** derive the overview status line from `CLIError.Kind.allCases`, make `help <command>` print the command help, write to a temporary file and `rename` for `--force`, and map unknown errors to a
  generic sentence plus a debug detail flag.

#### CC-CLI-06 Comments with dates, and members nothing needs
- **Severity:** Low
- **Rules:** FR-45, FR-47
- **Where:** [`Environment.swift:23`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L23), [`Environment.swift:47`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L47),
  [`OtherCommands.swift:5-12`](../../../cli/Sources/OpenConnectionCLI/OtherCommands.swift#L5), [`CLI.swift:82`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L82)
- **Evidence:** `// Added 27 October 2026.` above three requirements. `BufferSink` is used only by tests but ships. `trafficGeoSummary` is a requirement with no caller. `capture-traffic` accepts the vendor's
  arguments and always throws `unsupported`. `if parsed.helpRequested && name.isEmpty` cannot fire for a real command name and duplicates line 88.
- **Why it matters:** each is surface to maintain. The stub is intentional (compatibility), so keep it but say so in its spec.
- **Fix direction:** remove the date, move `BufferSink` to test support, remove `trafficGeoSummary` or add the command that uses it, delete line 82.

### 4.7 Tests

#### TST-CLI-01 `CommandTests` is one 410-line type, and the other classes are named after topics
- **Severity:** Medium
- **Rules:** FR-11, FR-49
- **Where:** [`CommandTests.swift:14-446`](../../../cli/Tests/OpenConnectionCLITests/CommandTests.swift#L14), [`ServiceExtrasTests.swift:8`](../../../cli/Tests/OpenConnectionCLITests/ServiceExtrasTests.swift#L8),
  [`BackupFormatTests.swift:8`](../../../cli/Tests/OpenConnectionCLITests/BackupFormatTests.swift#L8)
- **Evidence:** `CommandTests` has about 30 tests across eight commands and global routing. The size report lists the file (421) and the type (410). `ServiceExtrasTests` covers `recrypt-config`, `debug-categories`
  and `dns-log`. `BackupFormatTests` repeats the restore race and dry-run scenarios of `CommandTests` for the lsbackup format. All are XCTest.
- **Why it matters:** the test for `ruleGroup` or `log-traffic` cannot be found by type name, and the same scenario exists in two classes.
- **Fix direction:** `CLITests` (routing, global options), `ModelCommandsTests` (both formats, parameterised), `SettingsCommandsTests`, `LogCommandsTests`, `RuleGroupCommandTests`, `ProfileCommandTests`,
  `DNSCommandsTests`, `RecryptCommandTests`, `DebugCategoriesCommandTests`, `ArgumentParserTests`, `FormatTests`, `JSONValueTests`. Move to Swift Testing as files are touched.

#### TST-CLI-02 The only test about the missing DNS calls pins the defaults, and no test calls `ClientService` for them
- **Severity:** Medium
- **Rules:** FR-04, FR-49, FR-19
- **Where:** [`ServiceExtrasTests.swift:190-215`](../../../cli/Tests/OpenConnectionCLITests/ServiceExtrasTests.swift#L190), [`RealServiceTests.swift:44-95`](../../../cli/Tests/OpenConnectionCLITests/RealServiceTests.swift#L44)
- **Evidence:** `testClientServiceFallsBackToUnsupportedForCallsTheClientLibraryLacks` builds a local `struct Minimal: ServiceAPI` and never touches `ClientService`. `RealServiceTests` runs settings, rule groups, profiles,
  export and restore through the real client, and no DNS command.
- **Why it matters:** the test name claims to cover `ClientService`, and it passes whether or not `ClientService` forwards the calls. That is why BUG-CLI-01 is green in CI.
- **Fix direction:** delete the `Minimal` test with the defaults, and add `dns-log -m` and `dns-log` to `RealServiceTests`.

#### TST-CLI-03 Coverage gaps in the parser and the live adapters
- **Severity:** Low
- **Rules:** FR-49
- **Where:** [`ClientService.swift:36-59`](../../../cli/Sources/OpenConnectionCLI/ClientService.swift#L36), [`LiveEnvironment.swift:16-29`](../../../cli/Sources/OpenConnectionCLI/LiveEnvironment.swift#L16),
  [`CLI.swift:65-73`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L65)
- **Evidence:** no test passes a non-ASCII or a malformed `--code-hash` (BUG-CLI-02), no test uses a valued short option inside a global cluster (BUG-CLI-05), none covers `--top` with filters (BUG-CLI-04) or a stream with
  more than one page (BUG-CLI-03). `writeFile` (`O_EXCL`, `O_TRUNC`, partial write) and `bundledTeam` are untested.
- **Why it matters:** each defect in section 4.8 sits in a path the suite does not enter.
- **Fix direction:** one regression test per BUG, and a temp-directory test for `writeFile`.

#### TST-CLI-04 Test support is duplicated and the tests assert on message text
- **Severity:** Low
- **Rules:** FR-19, FR-49
- **Where:** [`TestDirectoryCleanup.swift`](../../../cli/Tests/OpenConnectionCLITests/TestDirectoryCleanup.swift), [`TestSupport.swift:56-192`](../../../cli/Tests/OpenConnectionCLITests/TestSupport.swift#L56)
- **Evidence:** `TestDirectoryCleanup.swift` is byte-identical in `cli/Tests` and `daemon-host/Tests` (three copies in the repo). Assertions such as `XCTAssertTrue(unknown.err.contains("unknown command"))` match output text.
  For a CLI the output is the contract, so most of this is fair, but `err.contains` on error sentences ties tests to wording.
- **Why it matters:** low. Reword a message and eight tests fail for no behaviour change.
- **Fix direction:** one shared test-support target, and assertions on `CLIError.Kind` and exit status where the wording is not the point.

### 4.8 Defects

#### BUG-CLI-01 `dns-log` and the geo summary always fail against the real service
- **Verdict:** Confirmed
- **Severity:** Medium
- **Where:** [`ClientService.swift:29-30`](../../../cli/Sources/OpenConnectionCLI/ClientService.swift#L29), [`Environment.swift:34-38`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L34),
  [`AgentClient.swift:248-271`](../../../app/Sources/AgentClient/AgentClient.swift#L248)
- **Trace:** `openconnection dns-log -m` runs `DNSCommands.run`, which calls `service.dnsMetrics()`. `service` is a `ClientService`, which does not define `dnsMetrics`, so the `ServiceAPI` extension body runs and
  throws `CLIError.unsupported("the client library has no DNS metrics call yet")`. `AgentClient` defines `dnsMetrics()`, `dnsLog(filter:limit:)` and `trafficGeoSummary(_:)`, and the daemon serves them
  (`GeoAndDNSHostTests.testDNSTelemetryFlowsFromTheProviderRoleToAgentsThroughTheHost` reads them over XPC).
- **Outcome:** `dns-log` exits 3 with "not supported" on a host where the service supports it. The `cli/README.md` note ("until they exist") is stale.
- **Fix direction:** add the three forwarding lines to `ClientService`, delete the defaults (LSP-CLI-01), and add the real-service test (TST-CLI-02).

#### BUG-CLI-02 A non-ASCII `--code-hash` crashes the tool instead of printing a usage error
- **Verdict:** Confirmed
- **Severity:** Low
- **Where:** [`ClientService.swift:43-50`](../../../cli/Sources/OpenConnectionCLI/ClientService.swift#L43) (the same loop is in [`ServiceConnection.swift:55-61`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L55))
- **Trace:** the guard checks `hash.utf8.count == 40`, but the loop steps by two characters with `hash.index(index, offsetBy: 2)`. A value of 38 ASCII digits and one two-byte character such as `é`
  has 40 UTF-8 bytes and 39 characters. At the 20th step `index` is at the 39th character and `offsetBy: 2` runs past `endIndex`, which traps. The value can come from `--code-hash` or `OPENCONNECTION_CODE_HASH`.
  A pair such as `+f` is also accepted by `UInt8(_, radix: 16)` as 0x0f.
- **Outcome:** the process aborts with a signal (status 132 or similar) instead of exit status 2 and a message. The pin is not built, so nothing unsafe is trusted.
- **Fix direction:** a single `CodeHash(hex:)` that requires 40 ASCII hex digits and uses `utf8` pairs.

#### BUG-CLI-03 `log-traffic --stream --begin-date` never shows connections beyond the oldest 500
- **Verdict:** Confirmed
- **Severity:** Low
- **Where:** [`LogCommands.swift:150-165`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L150), [`LogCommands.swift:98-104`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L98)
- **Trace:** each poll builds the query with `sort: .firstSeenAscending`, `limit: min(500, limit)`, `offset: 0` and `since: begin ?? now - 60`. With `--begin-date` far in the past the service
  returns the 500 connections that were first seen earliest and were last seen since `begin`. Connections first seen later are beyond the page and every poll asks for the same page.
- **Outcome:** after 500 matching connections, new connections never print. Without `--begin-date` the window is 60 seconds and the problem needs more than 500 connections in a minute.
- **Fix direction:** follow with `.lastSeenDescending` and a cursor, or page through all results each poll, as the non-stream path does at lines 140-146.

#### BUG-CLI-04 `log-traffic` totals and `--top` silently ignore filters
- **Verdict:** Confirmed
- **Severity:** Low
- **Where:** [`LogCommands.swift:111-138`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L111)
- **Trace:** `Filters(args)` is built at line 111 and only used by the list and stream paths (`query(args, filters: filters, ...)`, lines 143 and 155). With `--top`, the call at line 124 sends a
  `TrafficTopQuery` that has no filter fields. Without `--begin-date` and `--stream`, `trafficOverview()` takes no query. `--end-date`, `--min-bytes` and `--limit` (for totals) are also ignored.
- **Outcome:** `openconnection log-traffic --top host --process Safari` prints the ranking for all processes with no warning, and `log-traffic --outcome denied` prints the totals of all connections.
- **Fix direction:** reject options that a mode does not use with a usage error (`--top` with `--process`), or add the filters to the service's top query.

#### BUG-CLI-05 A valid global cluster with a valued option, such as `-vu root`, is rejected
- **Verdict:** Confirmed
- **Severity:** Low
- **Where:** [`CLI.swift:69-74`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L69)
- **Trace:** `valued` holds the exact tokens `-u`, `--user`, `--service` and so on. `-vu` is not in it, so `root` is not taken as the value and the loop ends. `ArgumentParser.parse(["-vu"])` then finds a valued
  option at the end of a cluster with no next argument and throws "option -u needs a value". `-uroot` and `-u root` work.
- **Outcome:** a cluster the parser's own documentation allows ("clustered flags (`-ab`)") fails for global options only. It exits with status 2.
- **Fix direction:** let `ArgumentParser` return the consumed count and the first positional index, so global and command parsing share one tokenizer.

#### BUG-CLI-06 `--end-date` is documented as "last seen before" and filters on first seen
- **Verdict:** Confirmed
- **Severity:** Low
- **Where:** [`LogCommands.swift:87`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L87), [`LogCommands.swift:101`](../../../cli/Sources/OpenConnectionCLI/LogCommands.swift#L101),
  [`Queries.swift:19`](../../../traffic-stats/Sources/TrafficStats/Queries.swift#L19)
- **Trace:** the option help says "Stop at connections last seen before this time". The CLI sends `seenUntil`, and the monitor keeps a connection unless `c.firstSeen > u`. A connection that started before the end date
  and is still active after it is printed.
- **Outcome:** the output includes rows the help says it excludes.
- **Fix direction:** change the help to "first seen at or before", or send a last-seen bound once the query supports one.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| `CLI.commands` as a table of spec plus function, with help generated from it | A new command is one declaration and one row, and the usage text cannot drift from the options | [`CLI.swift:11-27`](../../../cli/Sources/OpenConnectionCLI/CLI.swift#L11), [`ArgumentParsing.swift:30-56`](../../../cli/Sources/OpenConnectionCLI/ArgumentParsing.swift#L30) |
| A small local parser with no dependency | Behaviour is fully specified and tested: `--long=value`, clusters, `--`, help stops parsing | [`ArgumentParsing.swift:83-144`](../../../cli/Sources/OpenConnectionCLI/ArgumentParsing.swift#L83), `ParsingTests` |
| `CLIEnvironment` injects streams, files, clock, sleep, time zone, user and connection | Commands, including stream loops, run in tests with no real time, files or service | [`Environment.swift:71-98`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L71), `SleepLog` |
| One live composition point | `main` calls `CLIEnvironment.live()` and nothing else builds adapters. `Date()` and `Task.sleep` appear once each | [`LiveEnvironment.swift:8-38`](../../../cli/Sources/OpenConnectionCLI/LiveEnvironment.swift#L8) |
| `CLIError.Kind` and the exit status scheme | Success, failure, usage and not-supported are distinct and used consistently | [`Environment.swift:100-110`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L100) |
| Pinned peer, no default pin | A pin (team plus bundle, or hash) is required and there is no default that accepts any peer | [`ClientService.swift:36-59`](../../../cli/Sources/OpenConnectionCLI/ClientService.swift#L36), `testMissingPinIsRefusedBeforeConnecting` |
| Writes carry the expected revision | A concurrent change aborts the command and nothing is overwritten | [`ModelCommands.swift:259`](../../../cli/Sources/OpenConnectionCLI/ModelCommands.swift#L259), [`SettingsCommands.swift:65`](../../../cli/Sources/OpenConnectionCLI/SettingsCommands.swift#L65), `testRestoreRefusesWhenSomeoneElseWritesInBetween` |
| `Format.describe` is an exhaustive switch over client and service error enums | A new error case fails to compile until it has wording | [`Formatting.swift:50-81`](../../../cli/Sources/OpenConnectionCLI/Formatting.swift#L50) |
| Backups written with owner-only permissions and `O_EXCL` unless `--force` | A backup of the rule set is not world-readable and is not replaced by accident | [`LiveEnvironment.swift:16-29`](../../../cli/Sources/OpenConnectionCLI/LiveEnvironment.swift#L16) |
| `RealServiceTests` runs commands against a real code-pinned XPC service | It exercises the production client path | [`RealServiceTests.swift:44`](../../../cli/Tests/OpenConnectionCLITests/RealServiceTests.swift#L44) |
| `dns-log --outcome` help derived from `DNSLogOutcome.allCases` | The pattern the other enum-valued options should follow | [`DNSCommands.swift:17`](../../../cli/Sources/OpenConnectionCLI/DNSCommands.swift#L17) |

## 6. Rule verdicts for this area

| FR | Status | Evidence |
|---|---|---|
| FR-01 | Supported | No aggregate. `CLIEnvironment` is a bag of closures and `CommandContext` holds one cached service |
| FR-02 | Supported | No type has more than 14 stored properties |
| FR-03 | Partial | `restore`, `ruleGroup` and `execute` decide and act in one function |
| FR-04 | Open | Six copies: `JSONValue`, group toggle, hex parse, authorization check, message-text match, key validation |
| FR-05 | Partial | Debug modes and formats are string sets, not enums |
| FR-06 | Supported | No derived state |
| FR-07 | Supported | Outcomes are return values |
| FR-09 | Supported | Computed properties (`overview`, `usageLine`, `help`) are pure |
| FR-11 | Partial | `Environment.swift` 8 types, `OtherCommands` and `ManagementCommands` bucket names, `CommandTests` 410 lines, tests named after topics |
| FR-13 | Partial | `default:` over the app enum `JSONValue` (`JSONValue.swift:41`) and over strings in the debug switch |
| FR-14 | Partial | Commands are a table. Formats, modes, dimensions are not |
| FR-15 | Partial | Traffic outcome and subscription outcome are strings on the wire and in the CLI |
| FR-19 | Open | `ServiceAPI` has `ClientService` and `FakeService`, no contract suite, and they differ on three calls |
| FR-20 | Partial | `restore` reports a partial result honestly, but `--force` truncates before writing and `encoded()` falls back to `null` |
| FR-21 | Open | Three `ServiceAPI` requirements have default bodies in an extension |
| FR-23 | Partial | `ModelFile` has a format name and schema 1, but no validating constructor and no golden test |
| FR-24 | Open | `BufferSink` and `CommandContext` are `@unchecked Sendable` |
| FR-26 | Open | `ServiceAPI` has 20 requirements, `CLIEnvironment` 14 members |
| FR-28 | Supported | One `[String: Any]` (Security signing info), tests use `@testable` |
| FR-30 | Supported | `CLIEnvironment.live()` is the one root, called from `main` |
| FR-31 | Supported | No `shared`, no static mutable state |
| FR-32 | Supported | Security, Darwin and `FileHandle` are only in `LiveEnvironment.swift` behind closures |
| FR-33 | Supported | `Date()` once (live clock), `Task.sleep` once (live sleep), the rest injected |
| FR-34 | Partial | The CLI imports only `AgentClient` but takes it from the `app` package |
| FR-35 | Supported | All service access is through `ServiceAPI` |
| FR-36 | Supported | No sample or preview flags |
| FR-37 | Partial | `CLIError.Kind` and `ParseError` are typed, messages are strings, unknown errors print `String(describing:)` |
| FR-38 | Open | 8 `try?`, none with a reason |
| FR-39 | Supported | No `Task {`. Stream loops use the injected `sleep` between polls |
| FR-40 | Partial | Installed-service names and `OPENCONNECTION_*` variables are literals in several places |
| FR-41 | Open | 82 lines over 160, six functions over 40, an 11-parameter initializer |
| FR-42 | Partial | `rulegroup` and `update-rule-groups`, `dns-log` and `log-traffic` use different word shapes |
| FR-43 | Open | `3650 * 86400`, page 500, window 60, limits 1000, 10, 25 and 30 in logic |
| FR-45 | Partial | One dated comment, otherwise present tense |
| FR-46 | Partial | All text is inline English literals, with consistent exit codes and no catalogue |
| FR-47 | Partial | `BufferSink`, `trafficGeoSummary` (no caller) ship |
| FR-49 | Partial | Good fakes and a real-XPC suite, but XCTest, topic-named classes, a 410-line type and a test that pins a defect |
| FR-08, FR-10, FR-12, FR-16, FR-17, FR-18, FR-22, FR-25, FR-27, FR-29, FR-44, FR-48 | N/A | No views, Core presentation, destinations, refreshable sources, widgets or scripts in this module |

## 7. Proposed fix order for this area

1. **Fix BUG-CLI-01 first, with its tests** (LSP-CLI-01, TST-CLI-02). Add the three forwarding lines to `ClientService`, add `dns-log` and `dns-log -m` to `RealServiceTests`, then delete the
   three default bodies. Update the stale note in `cli/README.md`.
2. **Regression tests for the other five defects** (TST-CLI-03), then fix them (BUG-CLI-02 to BUG-CLI-06) with `CodeHash(hex:)` as the shared fix for the hex parse.
3. **Mechanical wrapping of lines over 160** in the command files, moving long help notes into short-line arrays (CC-CLI-02). Add the 160 check to CI for `cli/`.
4. **Pin the file format** with a golden `ModelFile` test, then move it to `ModelFile.swift` with one `make` used by both call sites (SRP-CLI-01).
5. **Extract the pure stages** behind existing tests: `ConnectionOptions.resolve` (SRP-CLI-06), `RestorePlan.settings` (SRP-CLI-02), `RuleGroupPlan` and a shared `RuleGroup` toggle in PolicyCore
   (SRP-CLI-04, part of CC-CLI-03), `checkPositionals` and the DNS filter parser (CC-CLI-01).
6. **Split `logTraffic` into three modes** that each reject options they do not use (SRP-CLI-03, BUG-CLI-04).
7. **Replace the string vocabularies** with enums (`ModelFormat`, `LogCategoryAction`, traffic and subscription outcomes) and derive help from `allCases` (OCP-CLI-01).
8. **Move the shared rules to their owners**: one `JSONValue`, `kind` on the lsbackup finding, `ServiceSettings.authorizes(origin:)`, `SubscriptionInfo.isApple`, one key-identifier validator
   (CC-CLI-03, SRP-CLI-05).
9. **Move `AgentClient` to its own package** and put the installed-service identity next to it (DIP-CLI-01, DIP-CLI-02).
10. **Narrow `ServiceAPI` into capability protocols** and group `CLIEnvironment` (ISP-CLI-01, ISP-CLI-02).
11. **Split the files by command and type** (SRP-CLI-07), rename and split the test classes by production type, share `TestDirectoryCleanup`, and move `BufferSink` to test support
    (TST-CLI-01, TST-CLI-04, CC-CLI-06).
12. **Small clean-ups**: `help <command>`, `--force` through a temporary file, `encoded()` that throws, named limits (CC-CLI-04, CC-CLI-05).

## Appendix: size review

Only items over a threshold appear in the size report. All other files in the module are under 400 code lines and all other types under 300.

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `Tests/OpenConnectionCLITests/CommandTests.swift` | file | 421 | split planned | By production type: routing, model, settings, log, rule group, profile (TST-CLI-01). |
| `Tests/OpenConnectionCLITests/CommandTests.swift` | `CommandTests` | 410 | split planned | Same split. Each group tests a different command. |
| `Sources/OpenConnectionCLI/ModelCommands.swift` | `ModelCommands.restore` (line 213) | 58 | split planned | Settings merge goes to `RestorePlan`, the rest stays a short sequence (SRP-CLI-02). |
| `Sources/OpenConnectionCLI/LogCommands.swift` | `LogCommands.logTraffic` (line 110) | 56 | split planned | Ranking, totals and list or stream become three commands (SRP-CLI-03). |
| `Sources/OpenConnectionCLI/ManagementCommands.swift` | `ManagementCommands.ruleGroup` (line 58) | 55 | split planned | Listing, plan and apply separate, toggle moves to Core (SRP-CLI-04). |
| `Sources/OpenConnectionCLI/ArgumentParsing.swift` | `ArgumentParser.parse` (line 89) | 54 | split planned | The tokenizer loop is one concept and stays whole. The positional arity check (lines 135-142) moves to `checkPositionals`. |
| `Sources/OpenConnectionCLI/CLI.swift` | `CLI.execute` (line 65) | 48 | split planned | Connection resolution moves to `ConnectionOptions.resolve` (SRP-CLI-06). |
| `Sources/OpenConnectionCLI/DNSCommands.swift` | `DNSCommands.run` (line 26) | 45 | split planned | Filter and limit parsing move to a `DNSLogRequest(arguments)`. The poll loop is one concept and stays. |
