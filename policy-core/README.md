# PolicyCore

The rule engine and the configuration format of OpenConnection. It judges the flow descriptions it is given and touches no network itself:
`policy-service` asks it about each connection, and the filter extension (`filter-platform`) carries out the answer.

## How it is put together

| Part | Types |
|---|---|
| Model | `Rule`, `RuleGroup`, `Policy`, `Flow`, `Decision`, `RuleList` |
| Engine | `PolicyValidator`, `PolicyEngine` (matching, ranking, verdict, presentation, once-rules), `PolicyExplanation` |
| Configuration and storage | `Configuration`, `Profile`, `EncryptedConfigurationStore`, `PreviousVersion` |
| Blocklists and policy files | `BlocklistParser`, `RuleImporter`, `PolicyFile`, `PolicyFolder`, `PolicyFilePlan` |
| DNS | `DNSWireParser`, `DNSHostnameCache`, `DNSBlockMatcher` |
| Interchange | `LSRulesImporter`, `LSRulesExporter`, `LSBackup` |

`PolicyEngine` is built from a validated policy and is a value type: `evaluate(flow)` returns a `Decision`. The library makes no network or
DNS requests and reads no Keychain. The adapter that builds a `Flow` supplies identity, verified names, network facts and the time, and is
trusted for them. Do not feed untrusted JSON straight into enforcement.

## Rules and their fields

A `Rule` has an `id`, an `action` (`allow`, `deny`, `ask`) and, all optional:

| Field | Meaning |
|---|---|
| `process`, `helper` | `IdentityPattern`: path, code and team identifier, trusted signature, identifying property. With `helper`, only traffic through it. |
| `userID`, `profileID` | The rule applies only to that user, or while that profile is in force. |
| `direction`, `transport`, `protocolNumber`, `ports` | The raw number is for anything but TCP and UDP. Ports never match a flow without a port. |
| `destination` | `any`, `host`, `domain`, `ip`, `cidr`, `localNetwork`, `multicast`, `broadcast`, `bonjour`. A `values` list is one endpoint. |
| `priority` | A higher priority beats a lower one however specific either rule is. |
| `lifetime` | Forever, until a date, until the process quits, logout or restart, and once. A rule bound to a process, session or boot carries its token. |
| `enabled`, `groupID`, `notes`, `isApproved` | `isApproved` is a review flag only; unapproved rules still match. |
| `presentation` | `hideFromMonitor`, `notify` or `playSound`: the rule is matched separately and its `action` is ignored. |
| `requiresLocalIdentityBaseline`, `bpfTarget` | A stricter local identity check; a BPF target, which no matcher reads. |

A host rule matches exactly that name. A domain rule matches the name and everything below it on a label boundary. Names are compared as
lowercase ASCII (punycode) with one trailing dot removed, so the dot is no way around a rule (`Options.trailingDot` changes that).

The address classes are fixed sets:

- Multicast: 224.0.0.0/4 and ff00::/8.
- Bonjour: 169.254.0.0/16 and fe80::/10 (not `.local` names).
- Local network: RFC 1918, fd00::/8, link-local, 224.0.0.0/24, IPv6 ff01::/16, ff02::/15 and ff05::/16, plus the policy's own ranges.
  Interface subnets are not used.
- Broadcast: 255.255.255.255, 127.255.255.255 and each interface's broadcast address as the adapter reports it.

### Program paths

A process offers identifying properties to rules: its path, `identifier.<team>/<code identifier>` and an app group key. Some paths change
all the time, so `StablePathKey` swaps the version-dependent parts for `*` and the rule keeps matching after an update:

- temporary folders (`/private/tmp`, `/private/var/folders`), where macOS also runs a freshly downloaded app from a random place,
- Homebrew's `Cellar`, `Caskroom` and `Library/Homebrew/vendor`, where each version has its own folder,
- the Nix store, where folder names begin with a hash.

Such a key starts with `path.`. A rule written with a plain absolute path is converted the same way before it is compared.

## How a decision is made

1. With the filter off (`filterEnabled == false`) everything is allowed and no rule is read.
2. A rule takes part only if it and its group are switched on, its profile and user fit, its lifetime is in effect, and program and
   destination match.
3. The names to judge are the name the application connected with if the adapter knows it; otherwise each verified name, or none. The name
   macOS reports, and names looked up for the address, can only deny. For TCP, looked-up names deny only if all of them are denied.
4. For each name, ordinary rules are ranked against each other and blocklist hits are collected.
5. If the names disagree, the operation mode decides. The same goes for an `ask` winner and for no matching rule: interactive asks, silent
   allow allows, silent deny denies.

The order follows Little Snitch's, worked out by studying how it behaves and how its program compares rules, so that imported rules act the
same. Between two rules, the first difference in this list decides:

1. Higher priority.
2. Narrower kind of destination: IP address or block, host, domain, broadcast, multicast, Bonjour, local network, any.
3. Within a kind: fewer addresses, or fewer names; between domain lists of equal length, more labels.
4. Fewer ports.
5. A named protocol over any protocol (between two named ones, the lower number).
6. More specific program, then helper: app group over `identifier.` over path over no program.
7. A named user over any user.
8. One direction over both.
9. Deny over allow over ask.

Blocklist hits come in beside that. A hit replaces the ordinary winner unless that winner has a priority above regular or is a rule for an IP
address. Among hits, an address beats a host, a host beats a domain, and the longer domain wins.

Where the facts do not settle the order (the class of a program pattern is unknown, a required signature could not be checked, a once-rule is
tied), the engine does not guess: it answers `ask` with `selectionStatus == .unresolved` and says why in `limitations`. Equal rules with the
same action credit the first in list order. In the silent modes a tie does not ask: a refusing rule wins, and between allow and ask the mode
decides.

Also worth knowing:

- An allow rule that requires a trusted signature does not match when the signature check failed; a lower rule can still win, and the
  failed one is listed in `alternateRuleIDs`.
- Hide, notify and sound rules have no winner: every matching one fires.
- With `Options.alertOnUnsatisfiedStoredRequirement` (off in the bare engine), a stored code requirement that is not satisfied turns allow
  and ask into an alert, or into deny in silent deny.
- A once-rule is used up in memory, per engine, and a repeat of the same flow ID gets the same answer.
- Ended rules are removed by the service; the engine only judges whether a lifetime is in effect.

## Groups and profiles

A `RuleGroup` can be switched off as a whole or for chosen profiles. A blocklist group (`isBlocklist`) holds only plain denies of one host,
domain or address: no program, user, port, profile, lifetime or priority. Single entries can be disabled, and `exceptions` name hosts or
domains the list does not block, per profile and until a date. An exception only removes that list's match; it allows nothing.

A `Profile` has its own operation mode and network matchers (interface, router address and hardware address, Wi-Fi name, VPN name or server).
A matcher needs all of its conditions, a profile any of its matchers. Of the matching profiles the highest priority wins, then the most
conditions matched, then the ID. A router address without a hardware address or Wi-Fi name, as old configurations have it, matches nothing by
itself; `NetworkMatch.mayMean` finds such entries so the app can ask.

## Blocklists and policy files

`BlocklistParser` reads UTF-8 up to 16 MiB with lines up to 4,096 bytes, each line on its own, so a file may mix the forms:

- `name`, `*.name`, hosts-file lines (`0.0.0.0`, `127.0.0.1`, `::` or `::1` and any number of names) and `||name^` (options `$important` and
  `$all`) block the name and everything below it.
- `@@||name^` takes a name and everything below it out again, but not an `$important` block. An exception below a name that stays blocked
  cannot be expressed in a deny-only list and is counted.
- Cosmetic rules are counted and block nothing. Paths, wildcards, ports, regular expressions, restrictive options, URLs, IP addresses, names
  with an underscore and malformed names are rejected with their line numbers, never approximated.
- A name without a dot would cover a top-level domain: it is skipped on a hosts-file line and rejected on its own.

Blocklist downloads must use HTTPS without credentials or a fragment; the library itself downloads nothing. Address entries wider than an
IPv4 /8 or IPv6 /7 are refused.

`RuleImporter` merges rules into an existing group with `retainExisting`, `preferImported` or `replaceGroup`. Two rules are equivalent when
everything but ID, switch and group is the same; differently written but equal values (no priority and priority 0, say) are not recognised.

A policy file (`PolicyFile`) describes a folder of plain lists in one JSON file, with per-profile choices and exceptions. `PolicyFilePlan`
shows what applying it would change, including names that would no longer be blocked. It only touches the lists it created.

## Importing from Little Snitch

### `.lsrules` rule groups

`LSRulesImporter` and `LSRulesExporter` read and write the documented keys, including the `denied-remote-*` short form.

- The reader is strict: duplicate keys, trailing commas, comments, lone surrogates, control characters, more than 16 MiB and nesting deeper
  than 64 are refused, and every problem is listed with a path such as `rules[3].ports`.
- Unknown keys are rejected unless `--allow-unknown` is given, which reports them. `owner` is one of them: the format has no key for it.
- A rule needs `process` (`"any"` if it means any) and exactly one remote key.
- CIDR is accepted as an extension, stored as a range and written back in the dash form.
- Names, ports and address ranges are brought to one canonical form, so equivalent files give equal rules. Changes are reported.
- Rule IDs are derived from the group ID and the rule's content, so importing the same content again gives the same IDs.
- The short form imports as ordinary deny rules; `--blocklist` makes a blocklist group of it, with blocklist precedence.
- `bpf` rules are skipped and reported.

Export writes a rule only if the file can say it without changing what it matches. A rule with a user, profile, lifetime, required signature,
stable path key, presentation kind or BPF target is left out and reported. `--split-any-direction` writes a rule without a direction as two
rules. Priorities above `high` are clamped, and that is reported.

### `.lsbackup` backups

`LSBackup` reads and writes Little Snitch's JSON backup format (the replicated-log and legacy configuration files are refused). Only JSON
backups are interchange; the encrypted configuration stays the primary store.

```swift
let exported = try LSBackup.export(configuration, options: LSBackupExportOptions(globalDefaults: settings))
let imported = try LSBackup.import(data, options: LSBackupImportOptions(userMapping: [501: 502]))
```

The reader is tolerant: unknown keys and unexpected values are recorded, not fatal. Some inner shapes (profiles, network triggers, users,
some enum spellings) are not known, so reading and writing them is a guess and reported as an assumption. Compatibility of the written files
with Little Snitch is not tested.

- Rules tied to a process, login session or boot, and expired rules, are not restored.
- A rule the model cannot hold faithfully (BPF, list endpoints, unreadable action, missing profile) is left out; a field without a
  counterpart is dropped. Both are reported.
- Subscription state of rule groups, code requirements and statistics are dropped. Global settings are returned unchanged.
- `userMapping` restores only the listed users' rules (and rules of every user) under the new user IDs.
- `includeCloneExtensions` adds `x-openconnection*` keys for what the format lacks, so a restore into OpenConnection loses nothing. It is off
  by default.

Both directions return a report of findings. `failOnLoss` (`--strict` on the command line) turns any loss into an error.

## Persistence

`EncryptedConfigurationStore` is an actor that keeps the configuration in an AES-256-GCM file. The envelope authenticates format, version,
key identifier and revision. A `ConfigurationKeyProvider` supplies the key; no key is stored with the file, and a lost key cannot be
recovered.

- Files are created with mode 0600, synced and renamed into place (`PrivateFile`). A save with a stale revision is refused.
- A long blocklist is stored in its own sealed file in `<file>.lists`, written before the main file.
- `loadOrRestore` falls back to the previous version (`.previous`) or the second copy (`.copy`) when the file is damaged or gone, and keeps
  the damaged one as `.damaged`. A wrong key restores nothing. A damaged list file leaves its group empty and is reported at every start until
  the group has names again or is deleted.
- This is not a cross-process transaction: one process should be the only writer.

## DNS

`DNSWireParser` and `DNSHostnameCache` turn observed DNS answers into names for addresses, scoped to process, user and network, with TTL,
negative answers and size limits. This is attribution, not DNSSEC validation, and nothing is intercepted here. `DNSBlockMatcher` decides
whether the DNS proxy may refuse a name itself: only when the answer cannot depend on facts a query does not carry. A deny for one program or
user never blocks a name, because macOS shares one DNS cache between all programs.

## Memory and speed

A long blocklist is kept packed (`RuleList`, `ListEntries`), and `RuleIndex` narrows the rules to look at by name and address prefix. One
blocklist of 150,000 entries, release build, against a `Rule` per entry:

| | packed | a `Rule` for each |
|---|---|---|
| Heap in use for the list in force | 6.4 MiB | 34.9 MiB |
| Memory macOS charges for it after the start | 27 MiB, about 14 of them empty read buffers that `malloc` keeps | 73 MiB |
| Read the stored list | 42 ms | 110 ms |
| Check and index the rules | 9 ms | 160 ms |
| One edit of another rule | 4 ms | 160 ms |
| Save after it | 14 ms | 93 ms |
| Decide one connection, median and 99th of 100 | 3.5 and 4.8 µs | 2.9 and 4.0 µs |
| The same with a list of networks | 4.0 and 5.0 µs | 3.2 and 3.9 µs |
| Decide one DNS name, median and 99th of 100 | 2.3 and 3.5 µs | 1.8 and 2.9 µs |

These are the engine's own costs; most of a filtered connection's time goes into checking the program's signature. Ordinary rules that could
win against each other are compared in pairs, so a very large ordinary group costs quadratic time.

## Limits

- BPF and list endpoints are not matched.
- The order of rules that compare as equal in Little Snitch is not known; see the unresolved answers above.
- How ICMP relates to port-restricted rules is assumed: a rule with ports does not match.

## Command line

```sh
swift run connection-policy Examples/demo.json
swift run connection-policy lsrules validate FILE.lsrules [--allow-unknown] [--blocklist] [--strict]
swift run connection-policy lsrules import FILE.lsrules --group ID [--policy POLICY.json] \
    [--strategy retain-existing|prefer-imported|replace-group] [--blocklist] [--allow-unknown] [--strict] \
    [--output POLICY.json] [--report REPORT.json]
swift run connection-policy lsrules export --policy POLICY.json --group ID [--output FILE.lsrules] [--report REPORT.json] \
    [--split-any-direction] [--short-form | --no-short-form] [--strict]
```

The first form evaluates the made-up flows of a JSON file and filters nothing. `lsrules` exits with 0 on success, 1 when the file is invalid
or strict mode finds a loss, and 2 on wrong usage. It reads and writes only the named files. `Examples/everything.lsrules` uses every key.

## Build and test

The package depends only on the sibling package `../ports` (test support).

```sh
swift build
swift test
```

The scale tests are skipped unless asked for:

```sh
OPENCONNECTION_SCALE=150000 swift test -c release -Xswiftc -enable-testing --filter ScaleTests
```

`ListInForceScaleTests` also needs `OPENCONNECTION_SCALE_FOLDER`, an empty folder, and two runs: the first writes the list, the second
measures. Golden files under `Tests/Golden` pin the stored formats, rule IDs and import and export output.

Open items are listed in [`../docs/standards/open-items.md`](../docs/standards/open-items.md).
