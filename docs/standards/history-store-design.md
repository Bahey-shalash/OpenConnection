# Wave 5, item 5 (monitor): one history store

Design for wave 5 item 5, written at `d4c12d9` and accepted on 30 October 2026 with the owner's answers in section 9.
Line counts are code lines (no blanks, no comment-only lines). Sizes in bytes are estimates and are marked as such.

**Decision asked of the reviewer:** `TrafficStats` (`TrafficHistory` + `PersistentTrafficHistory`, served by
`TrafficStatsHub`) becomes the one store. `ConnectionHistoryStore` is retired. Its wire value types move to `PolicyWire`
with the same JSON. Its files are imported once and then deleted. The `history` RPC keeps its reply shape and is answered
from the surviving store. Questions 1 to 6 at the end need an owner answer before step 5 of the plan.

## 1. Facts and owners today

| Fact | `ConnectionHistoryStore` (CHS) | `TrafficStats` (TS) | Where they disagree |
|---|---|---|---|
| Fed by | `ProviderFlowSession.report` only: flows the filter reported, with their reported disposition | `DecisionObserver` (every final decision opens a row), `report` byte deltas, DNS-proxy rule matches, `forgetRules` from configuration edits | TS has rows for decided flows the filter never reported. CHS has rows TS refused (capacity, too old). |
| Per-flow row | `ConnectionDescriptor`: flowID, userID, processInstanceID, executablePath, remoteAddress, remotePort, all verifiedHostnames (at most 64), assertedHostname, transport, direction, startedAt, historicalVerdict, historicalRuleID. Also `latest`: sequence, observedAt, cumulative counters, closed | `Conn`: codeIdentity (path), host (the first verified name, or the address), domain (derived), address, port, ruleID, outcome, via, firstSeen, lastSeen, closedAt, totals (bytes, connections, allowed, denied), a ledger per second | TS lacks transport, direction, instance ID, asserted host, the name list and the report sequence. CHS lacks domain, via, verdict counts. **Verdict:** CHS stores what the filter says it did (disposition). TS stores what the service decided. The rule ID in CHS is kept only when the two agree. |
| Start time | `startedAt` = the filter's `observedAt` at admission (a `Date`) | `firstSeen` = service clock at the decision (`Int64` s) | For a prompt, these differ by the whole wait (up to 29 s). |
| Timelines | Per flow and per user, tiers `recent` 1 s/5 min, `hour` 10 s/1 h, `day` 60 s/1 d. Each delta is added to **every** tier (duplicated). Keys are `"tier|index"` strings. | Per key (all, process, host, domain, rule, hidden), tiers 1 s/5 min, 10 s/1 h, 60 s/1 d, 600 s/3 d. Each sample lives in **one** tier and rolls up. The per-flow ledger is compacted above 512 slots. | Different tier sets and arithmetic (SRP-MON-07). |
| Aggregates | Per user: total, hidden, opened count, hidden count (all-time). | Per key: all-time `totals` (they never age; only hide subtracts). Per-bucket counters. | TS has per-dimension aggregates. CHS only has per-user sums. |
| Hidden digests | 64 hex characters of SHA-256(salt ‖ "uid\|id"), 32-byte salt. Each one keeps the latest observation (to stop double counting) and hiddenAt. Cap 10,000. At the cap, `hide` throws. | First 16 bytes of SHA-256(partitionSalt ‖ id). Keeps the last time seen. Cap 200,000. At the cap, new digests are silently not kept. | Different hash, salt, cap and behaviour at the cap. |
| Hide semantics | Bytes and counts move to `hiddenTraffic` and `hiddenTimeline`. | Bytes and connection counts move to the `hidden` key. Verdict counts are dropped from the dimensions, and `all` keeps them. | Equivalent intent, different arithmetic. |
| Rule usage | None (only `historicalRuleID` per row) | `ruleStats`: last match and count. Cap 100,000 rules. Never ages. `forgetRule` on delete. | Only TS has it. |
| Retention of rows | Closed rows: 1 day (`closedDetailRetentionSeconds`). An idle open row is retired only when the table is full (the BUG-MON-03 fix). | Closed or idle rows: 3 days (`connectionRetentionSeconds`), checked by `sweep` every 600 s. | 1 day against 3 days. Idle open rows follow different rules. |
| Capacity | 10,000 rows, 64 users, 100,000 timeline buckets. At the limit `open` throws, and in `report` that throw aborts the statistics feed (K31 "still open"). | 50,000 rows (evicts the oldest tenth of closed rows), 64 users (the hub's cap), 100,000 names per kind, 50,000 keys per bucket (overflow goes to "(other)"). | TS rejects and counts. CHS throws into the report path. |
| Id limits | flowID at most 128 bytes, path 4,096, address 512, host 253 | every string at most 4,096 (`ByteReader.maxString`) | The service sends canonical UUIDs only (X16), so neither limit binds in practice. |
| Time types | `Date`. The archive stores milliseconds. Watermark persisted and clamped (BUG-MON-04 fix, `clockSkew`). Maximum year 9999. | `Int64` Unix seconds. Watermark = the latest event time. Events more than 300 s in the future are refused. Maximum year 3000. | Two types and two "latest valid time" constants (CC-MON-04). |
| Encryption | AES-256-GCM over the whole JSON state. The envelope's format, version and revision are authenticated. Key: `HistoryKeyDerivation` (salt `OpenConnection.HistoryKey.v1`). | AES-256-GCM snapshot plus journal records, with the magic and sequence as authenticated data. Key: `TrafficKeyDerivation`. | Separate keys. |
| Rollback | Revision is authenticated, but nothing outside the file records it, so an older archive restores silently. | Generation counter outside the store (Keychain account, file, or `traffic.generation`). Refuses an older store. | Only TS detects a rollback. |
| Durability | Whole-file rewrite every `historySaveIntervalSeconds` (template 60 s) and at stop. Up to one interval is lost on a crash. At most 128 MiB. | Journal append per batch (fsync), compaction at 4 MiB. Snapshot and journal at most 512 MiB. | CHS loses data on a crash. |
| Files | `historyPath` (`history.enc`, D41) | `<historyPath>.traffic/` with `traffic.snapshot`, `traffic.log`, `traffic.generation` (D36 to D39) | |
| Read by | agent `history` (legacy, plain-text errors), legacy `hide`, `hideConnections` (`hiddenInHistory`), CLI `log`, the app's demo `StoreHistorySource` | `trafficTop`, `trafficSeries`, `trafficConnections`, `trafficOverview`, `ruleUsage`, `trafficStatus`, `trafficGeoSummary`, `hideConnections`, legacy `hide`, the app's live monitor and map, CLI `log-traffic` | The app's live path reads TS only. |

Two more facts that bind the design:

- `PolicyWire` and `FilterPlatform` import `ConnectionHistory` only for value types (`TrafficObservation` in
  `ProviderReport`, `UserHistorySnapshot` in the `history` reply). The wire contract depends on a store module.
- Ranges today: `top` accepts windows up to 30 days, but data older than 3 days does not exist. The geo summary
  reads rows (3 days) with windows up to 30 days. The app's "All retained" means a 7-day series, a 30-day map and an
  unbounded row list, but the store holds at most 3 days of any of them.

## 2. The one store

**Survivor:** `TrafficHistory` (pure) and `PersistentTrafficHistory` (journal, snapshot, rollback), behind
`TrafficStatsHub`. The module keeps the name `TrafficStats` until decision 6 renames packages.

The reasons:
- It already serves 9 of the 10 reads.
- It has the journal, rollback detection and roll-up.
- It has multi-user partitions and rule usage.
- It bounds memory by construction.

CHS adds three things TS lacks: per-row detail fields, the `history` reply, and the reported disposition. All three are
small additions to TS.

**Retired:** `ConnectionHistoryStore`, `EncryptedHistory`, `HistoryCheckpointer`, and `CurrentRuleProjection` and
`ComparedConnection`, which no production code uses. The wire value types (`ConnectionDescriptor`, `TrafficCounter`,
`TrafficObservation`, `TimelineBucket`, `ConnectionRecord`, `UserHistorySnapshot`, `HistoricalVerdict`,
`HistoryTransport`, `HistoryDirection`) move to `policy-wire/Sources/PolicyWire/HistoryWire.swift` with identical stored
properties and coding keys. A small read-only decoder of the D41 archive remains for the import:
`LegacyConnectionHistoryArchive` in TrafficStats. It is deleted one release after the import has shipped.

### What it keeps, per user partition

**A. Rows (per connection).** Today's `Conn`, plus the CHS-only facts:
- direction, transport, processInstanceID, assertedHostname, all verified names (at most 64);
- `startedAt`: `Flow.timestamp`, the service's own time of first admission (BUG-SVC-03), not the filter's claim;
- the report state: the reported disposition, the last report sequence and the service time of the last accepted
  report.

Retention stays 3 days and the cap stays 50,000 (question 3).

**B. Time buckets.** Tiers 1 to 4 are unchanged, so every answer inside today's 3 days is the same. Three tiers are
added:

| Tier | Bucket | Retention | Key cap per kind per bucket | Serves |
|---|---|---|---|---|
| 1 to 4 | 1 s, 10 s, 60 s, 600 s | 5 min, 1 h, 1 d, 3 d | 50,000 per bucket (today) | today's ranges |
| 5 | 1 h | 35 days | 500 | week and month charts and top lists |
| 6 | 1 day | 400 days | 2,000 | year view |
| 7 | 30 days | **forever** | 5,000 | all time |

- **Single-key kinds have no cap.** `all` and `hidden` are never capped, so the totals chart is exact at every range.
- **How the caps work.** On roll-up into tiers 5 to 7, the source buckets are taken in time order and their entries in
  order of (score descending, key ascending). A key enters the coarse bucket while there is room. The rest is credited
  to the kind's "(other)" slot.
  - Replay stays deterministic. The current roll-up iterates a dictionary, which is harmless only because today's cap
    is never reached.
  - Totals are conserved.
- **The forever tier.** "Forever" is a new `TierSpec` flag allowed on the last tier only. The snapshot writes it as
  retention 0.
- **Size (estimates):**

  | Tier | Typical use | Worst case under the caps |
  |---|---|---|
  | 5 | about 5 MB in all | about 27 MB in all |
  | 6 | about 10 MB in all | about 51 MB in all |
  | 7 | about 1.2 MB per year | about 4 MB per year |

  "Typical" assumes about 360 keys an hour and 1,500 a day.
  - Tier 7 grows at most 12 buckets a year, each bounded by its cap.
  - Today the snapshot is about 15 MB, mostly rows. With the new tiers it is about 30 MB. A budget test pins this
    (step 5).
- **Names.** `totals` (all-time per key) stays as it is. So `top(windowSeconds: nil)` and `counters` keep their
  answers.

**C. Names (the key table) at the cap.** Today a name is freed only by `hide`. Once a kind reaches 100,000 names, every
new name becomes "(other)" for good. All-time data makes this cap reachable.

New rule: when `intern` finds the table full, a name sweep runs.
- **Candidates:** names that nothing in tiers 1 to 5, the live rows or the destination table (D) refers to.
- **Order:** ascending all-time score, then name.
- **Effect:** the bottom tenth of the candidates is folded into "(other)" in the tier 6 and 7 buckets and in `totals`,
  and their slots are freed.
- **Result:** recent data never loses names, and only the least-used old names fall into "(other)".
- **Determinism:** the sweep is triggered by state alone, so journal replay reproduces it.
- **Reporting:** a counter `foldedNames` in `RecoveryInfo` and in the log.

**D. Destinations (question 4).** Kept forever, with a key of (process key, host key) and these fields:
- firstSeen and lastSeen;
- counters for connections, allowed, denied and bytes;
- the last rule key and the last remote address, for the map.

Bounds and behaviour:
- **Cap:** 200,000 pairs per user, about 10 MB (estimate).
- **At the cap:** the tenth with the oldest lastSeen is evicted (ordered by lastSeen, then key). Their counters remain in
  B and C. Only the pairing is lost. Evictions are counted.
- **Purpose:** this is the "which program talked to which server, ever" record that a blocklist is built from. It also
  serves the all-time map and list.
- **Without it:** all-time views can rank hosts but cannot say which program contacted them.

**E. Rule usage and hidden digests.** Unchanged: rule usage keeps its 100,000 cap and never ages. Digests follow the
row retention and the 200,000 cap. The snapshot now persists the per-row `overflowed` map, which completes BUG-MON-05.

### How it serves every query that exists today

| Query | Served from | Same answer within today's range? |
|---|---|---|
| `trafficTop` (window ≤ 3 d or all-time) | tiers 1 to 4, `totals` | Yes. Tier 5 buckets start before `end - 3 d + 1`, so a 3-day window never includes them. |
| `trafficSeries` | tiers 1 to 7 | Yes for spans ≤ 3 d. |
| `trafficConnections` | rows (A) | Yes. `TrafficConnectionRow` has no new fields. |
| `trafficOverview` | `totals`, live rows | Yes, apart from the active count (behaviour change 3). |
| `ruleUsage` | E | Yes |
| `trafficGeoSummary` (window ≤ 3 d) | rows | Yes |
| `trafficStatus` | integrity | Yes |
| `hideConnections`, legacy `hide` | rows, ledger | Yes in the traffic count. See behaviour change 6. |
| `history` (legacy) | new pure `HistorySnapshotProjection` in the service, built from rows and series | Yes for reported flows within 1 day, apart from the named differences in section 6. |

How `HistorySnapshotProjection` builds the `history` reply:
- **connections:** rows of the viewer whose report state is set, so only reported flows are listed, as today. Sorted
  by `startedAt` and then flowID, as today.
- **descriptor:** built from row A. The verdict is the reported disposition. The rule ID is kept only when the
  decision agrees, as today.
- **latest:** sequence and closed come from the report state. Cumulative comes from the row totals (bytesOut is sent,
  bytesIn is received). `observedAt` is the time of the last report.
- **Per-flow `timeline`:** the ledger regrouped per tier (`recent` step 1 over the last 300 s, `hour` step 10 over
  3,600 s, `day` step 60 over 86,400 s).
- **User `timeline` and `hiddenTimeline`:** `timeSeries(.all)` and `timeSeries(.hidden)` with the same three
  step/span pairs. They are exact because 10 and 60 are multiples of 1 and 10, and the retention edges use the same rule
  (`(index+1)·bucket > now − retention`).
- **Totals:** `totalTraffic` and `hiddenTraffic` come from `totals[all]` and `totals[hidden]`. `connectionsOpened`
  and `hiddenConnections` come from their `.connections`.

### The new ranges up to all time

- **Series:** `trafficSeries` already accepts any span with at most 100,000 points. Over a week it reads tier 5,
  over a year tier 6, and over all time tier 7, at a step the app picks.
- **Top lists:** `trafficTop` windows over 3 days read tiers 5 to 7. They are accurate to the coarse bucket at the old
  edge, as documented today. All-time stays `totals`. The 30-day limit in `TrafficStatsHub.top` is raised to
  "nil or any window up to 1,000 years". This changes validation only, not the wire shape.
- **Map:** `trafficGeoSummary` windows over the row retention read the destination table, located by the last
  address. Its 30-day limit is raised in the same way.
- **List:** windows over the row retention list destinations (D) through the new optional `trafficDestinations` call
  (section 5). `trafficConnections` keeps returning rows (at most 3 days).

## 3. The on/off switch

- **Where.** `settings.monitor.recordHistory`, a Bool that defaults to `true`, in the app's settings envelope next to
  `additionalLocalRanges`.
  - It is parsed into `PolicyWire.ServiceSettings.recordHistory` the way `dnsBlocking` is (missing means on).
  - `ConfigurationService.init` and `updateSettings` apply it with `traffic?.setRecording(_:)`, beside
    `filterVerifier.setEnabled`.
  - It is a configuration write, so it follows `ServiceAuthorization` (writers only).
  - A restore lists it among the protected settings, like `filterFailMode`.
- **Recording when off (recommended, question 1).**
  - The hub stops sending connection opens, data and closes to the persistent store, so no row, no per-dimension
    bucket and no destination is written. One exception: a row recorded before is closed when its connection ends, with
    the time recording stopped, or it would show as open for days.
  - Two things are still recorded: anonymous `all`-key counters (bytes, connections, allowed and denied per time) for
    the meter and the daily totals, and rule usage.
  - For the live monitor, the hub feeds an in-memory `TrafficHistory` that has tiers 1 to 3 and a 5-minute row
    retention for closed connections, is never journaled and is lost at restart. Queries merge it with the persisted
    one the way `TrafficHistory` already merges partitions.
- **Existing data when off.** It is kept and stays readable (question 2). Nothing ages while the persistent store
  receives no events. When recording is switched on again, the next event moves the watermark and the roll-up catches
  up. Erasing is a separate, deliberate action.
- **Verifier.** Unaffected. `ProviderFlowSession.report` calls `verifier.check` before anything is recorded and no
  longer needs a history store. Today `guard let history` refuses every report, and with it the verification, when the
  store is missing.
- **Rule usage.** Unaffected. Decisions arrive through `DecisionObserver`, DNS-proxy blocks through
  `ProviderDNSHandler` and `recordRuleMatch`. When off, the hub journals `.ruleMatch(ruleID, at, user)` only, which
  carries no destination.
- **Hide rules.** "Hide from monitor" rules still apply to the in-memory live view.
- **The app's `destinations.csv`.** Gone since merge `c6123ef`: the app writes no list file, so this setting has nothing else to cover.

## 4. Files on disk

**The traffic store** (`<historyPath>.traffic/`, a deliberate format change):
- **Per-user snapshot version 4** has these additions over version 3:
  - the tier list with the forever flag (retention 0) and the per-kind caps;
  - the row detail fields (A) and the report state;
  - `overflowed` per row (BUG-MON-05);
  - the destination table (D).
- **Version numbers.** The container stays version 2, with per-user versions inside it. 4 is free: only version 1 is
  ever written bare, and versions 1, 2 and 3 do not collide.
- **Journal.** Old tags keep their meaning. There are two new tags:
  - open with detail: 81 for user 0, 97 with a user ID, carrying `via` and the detail fields;
  - report state: 4 for user 0, 5 with a user ID.
- **Unchanged:** the `OCTSNP01` and `OCTLOG01` framing, the authenticated data and `traffic.generation`.

**Reading old traffic files.**
- The decoder accepts per-user versions 1 and 3 with exactly today's four tiers.
- Those four are a prefix of the new seven, with identical bucket sizes and retentions, so their buckets load into
  tiers 1 to 4 and tiers 5 to 7 start empty.
- Any other tier list is still refused with `configurationMismatch`.
- The first compaction writes version 4. Nothing is lost: tier 4 never held data older than 3 days.

**The legacy history archive** (`history.enc`, D41) is imported once at the first start of the new daemon. It is a
read-only decode with the still-derived `HistoryKeyDerivation` key, done in `HostWiring` after the hub has opened the
traffic store.
1. **A flow present in both stores** (same user, flowID): the TS row gets the CHS detail fields and report state. No
   counters are touched, because TS already counted the same traffic.
2. **A flow only in CHS** (TS refused it at capacity, or it was too old): it is added as journaled `open` and `data`
   operations at the CHS times, so buckets, totals, the ledger and the row agree. Its age is at most 1 day, so it is
   placed in tier 3.
3. **CHS hidden baselines:** for every TS row, its CHS digest is computed (SHA-256 of the CHS salt and "uid|id"). Every
   match is hidden in TS. A hide that reached only one of the two stores therefore still holds.
4. **Not imported:** the CHS per-user timelines and totals. They duplicate TS's `all` and `hidden` keys, which stay
   authoritative.
5. **Commit and delete.** `compact()` writes the snapshot and raises the generation. Only then is `history.enc` deleted
   (question 6).
   - The import is idempotent: rule 1 overwrites with the same values, rule 2 skips ids that are present, and rule 3
     re-hides nothing new.
   - A crash anywhere repeats it safely.
6. **An archive that cannot be read** (wrong key, damaged, too new) is left untouched and logged, and the daemon runs.
   Today it fails preflight (see behaviour change 9).

**Downgrade.**
- An older build reads per-user version 4 as `unsupportedVersion`. Its hub reports `unavailable`, records nothing and
  touches no file (load happens before any write). The firewall keeps running.
- Upgrading again reads everything back, so the downgrade costs only the statistics recorded while it lasted.
- An older build finds no `history.enc` and starts an empty CHS. Its `log` shows only new flows. The next upgrade
  imports that archive under rules 1 to 3.

**Golden files:**

| File | Change | Why |
|---|---|---|
| `traffic-stats/Tests/Golden/TrafficStore/snapshot-payload.bin`, `traffic.snapshot`, `traffic.log` | **Bytes unchanged**, now used as *read* fixtures for the upgrade. `testEncodingMatchesTheCommittedPayload` and "decode then encode is identity" move to new files. | Pins that old stores still open. |
| New `TrafficStore/v4/snapshot-payload.bin`, `traffic.snapshot`, `traffic.log` | Added | The deliberate version 4 format and the new tags (tiers, detail, overflow, destinations) |
| `TrafficStore/traffic.generation` | Unchanged | |
| `traffic-stats/Tests/Golden/ConnectionHistory/history.enc` | Unchanged, moves to the import tests. A richer fixture recorded before CHS is deleted (hidden baselines, idle open flow, two users) is added. | Pins the import. |
| `app/Tests/Golden/SettingsEnvelope/envelope.json`, `app/Tests/Golden/PersistedState/configuration.json` | Gain `"recordHistory": true` under `monitor` | A new setting. Same precedent as `filterFailMode` in wave 4. |
| `policy-wire/Tests/Golden/**` | **None changed.** New files only if `trafficDestinations` is added. | Section 5 |
| `daemon-host/Tests/Golden/Settings/*` | None. `historyPath` and `historySaveIntervalSeconds` stay required keys. The interval is validated and has no effect from now on. | |
| `DerivedKeyConstantsTests` | None. Both derivations stay; the history key is needed for the import. | |

## 5. Wire and callers

**Changes to existing RPCs or reply shapes:** none.
- `UserHistorySnapshot.json`, `ProviderReport.json`, `HideResult.json` and every `Traffic*.json` stay byte-identical.
- The moved value types keep their coding keys. `WireContractTests` and the goldens pin this.
- **Values that change:** `HideResult.hiddenInHistory` now carries the same count as `hiddenInTraffic`. The app reads
  only `hiddenInTraffic`.
- **Validation that changes:** the window limits of top and geo are raised.

**One addition, if question 4 is answered yes:** the optional `@objc` call `trafficDestinations` (the X14 pattern),
with `TrafficDestinationsQuery` (window, process, host contains, outcome, sort, limit, offset, include other users) and
`[TrafficDestinationRow]`. It is authorized like `trafficConnections`, with new goldens. Optionally there is also
`eraseHistory` (writers only), with the outcome of question 2.

**Call sites:**

| Where | Today | After |
|---|---|---|
| `ProviderFlowSession.report` | Needs `history`. `open`, `observe` and `hide` on CHS, then `recordTraffic` (a CHS throw skips it, K31). | No `history`. Checks the flow, checks the verifier, keeps the descriptor detail per flow (as `reported` does today), then calls `traffic.recordReport(user, flowID, detail?, disposition, sequence, deltas, closed)`. The hub cannot fail a report. `hideFromMonitor` is left to the hub's batched hides. |
| `ProviderFlowSession.close` (`retireAll`) | Only retires the coordinator's flows. | Also calls `traffic.closeFlows(ids, user)` for flows it admitted that are not closed (BUG-MON-03 root cause). |
| `ProviderIPC`, `AgentListener`, `AgentEndpoint`, `AgentTrafficCalls` | Carry `history: ConnectionHistoryStore?` | The parameter goes. `history` is answered by `TrafficStatsHub.historySnapshot(userID:)` and keeps its strings: "History unavailable" when the store is unavailable, "History read failed". Hides go through the hub only. |
| `TrafficStatsHub` (350-line type, split planned) | Recording, integrity, queries, geo in one actor | `TrafficStatsHub` keeps integrity and composition. A `TrafficRecorder` (queue, pump, settle, hides, recording switch, live store), the pure `TrafficQueryMapping`, the pure `HistorySnapshotProjection` and the pure `GeoSummaryBuilder` (already planned, SRP-SVC-09) each get a file. |
| `ConfigurationService` | `filterVerifier.setEnabled` | Also `traffic?.setRecording(settings.recordHistory)` |
| `HostPreflight` / `HostInputs` | Loads CHS. A damaged archive stops the daemon. | Validates `historyPath` storage only. Still derives `historyKey` for the import. |
| `HostWiring` / `HostCore` | `history: ConnectionHistoryStore` in the core | Runs `LegacyHistoryImport` after the hub opens. `HostCore.history` goes. |
| `HistoryCheckpointer`, `EncryptedHistoryCheckpointWriter`, the checkpoint schedule in `DaemonRuntime.start`, `finish` in `completeShutdown` | Save CHS | Deleted. `flushHistory()` stays for its tests and runs `traffic.settle()`, since the journal is already durable. Shutdown keeps `core.traffic.settle()`. |
| CLI `log` | `service.history()` | Unchanged code (it imports `PolicyWire` instead of `ConnectionHistory`). `--last` can now reach 3 days. |
| CLI `log-traffic` | `--top` and `--geo` windows up to 30 days, data up to 3 days | Unchanged code. Longer windows return data. A later `log-traffic --destinations` follows question 4. |
| App `MonitorModel` | Live path through `TrafficSource`. The demo uses `StoreHistorySource(ConnectionHistoryStore)`. | Live path unchanged. The demo builds `UserHistorySnapshot` values directly, and `StoreHistorySource` goes. `MonitorRange` gains `week`, `month`, `year`; `all` keeps its raw value and becomes "All time". The decode is tolerant (an unknown value means `.hour`), so an older build is not broken by a newer value. `seriesQuery` and `Geo.windowSeconds` get steps for the new ranges. The views belong to wave 6. |
| `filter-platform/XPCDecisionBridge` | `import ConnectionHistory` for `TrafficObservation` | `import PolicyWire` |
| `deployment/generate.py`, `Package.swift` of app, cli, wire, platform, deployment | List `ConnectionHistory` | It is removed. `PolicyWire` no longer depends on a store module. |

## 6. Behaviour changes, each named

1. **BUG-MON-03 closed in full.**
   - **A provider connection closes:** the hub closes the flows it admitted, so a restarted filter no longer leaves
     rows open forever.
   - **Idle open rows:** retired by `sweep` 3 days after the last accepted report, whether or not the table is full
     (TS's rule). The CHS rule "only when full" goes.
   - **Quiet but live flows** are still seen: the hub turns an accepted report with no new bytes into a zero-byte data
     event at most once an hour per flow, so a quiet flow that the filter still reports keeps its row.
   - **K31's open half** ("a history failure never stops the statistics feed") is closed. There is no second store to
     fail.
2. **BUG-MON-05 completed.** The overflowed share is persisted, so a `hide` after a restart subtracts from the right
   key.
3. **Active connections.** `trafficOverview.activeConnections` and the monitor's open rows drop flows whose provider
   connection ended.
4. **`history` reply.**
   - Closed rows are listed for 3 days (was 1) and up to 50,000 (was 10,000).
   - Flows that CHS refused (capacity, older than a day) appear.
   - `startedAt` is the service's admission time, not the filter's observation. The wire already rounds both to whole
     seconds.
   - `latest.observedAt` is the service time of the last report.
   - A per-flow timeline over more than 512 distinct seconds shows coarser buckets.
   - `connectionsOpened` counts decided connections (CHS counted reported ones).
5. **Longer windows return data.** `trafficTop` and `trafficGeoSummary` windows over 3 days, `trafficSeries` spans
   over 3 days and CLI `--last` over 1 day now return what was recorded instead of silently stopping at 3 days (or
   1 day).
6. **Hiding.**
   - One store hides, so `HideResult.hiddenInHistory` equals `hiddenInTraffic`.
   - A legacy `hide` of a flow that is only in a hidden digest returns true only if the store knew the flow.
   - At the digest cap a hide never throws (TS's rule). CHS threw `capacityExceeded`.
7. **Durability and rollback now cover the per-flow history.**
   - Acknowledged reports survive a crash. Up to `historySaveIntervalSeconds` was lost before.
   - Restoring an old copy of the history is detected.
   - The 128 MiB archive is no longer rewritten every minute.
8. **Recording switch.** It is new, and it defaults to on, which is today's behaviour.
9. **A damaged legacy archive no longer stops the daemon.** Since wave 5 item 2 it failed preflight. Now the file is
   left untouched and the import is skipped and logged.
10. **The interval setting.** `historySaveIntervalSeconds` is accepted and validated but has no effect.
11. **Name sweep.** At 100,000 names per kind, the least-used old names fold into "(other)" in tiers 6 and 7 and in
    `totals`. Today new names fold instead.
12. **One time model.** `Int64` seconds and year 3000 (CC-MON-04, DIP-MON-02). BUG-MON-04's clamping is no longer
    needed: TS places an event by its own time and never refuses one because it is older than the watermark.

## 7. Plan for the implementation agent

Each step lands as its own commit with `check.py` green. Tests are written first and must fail (or pin) before the
production change. The VM check is at the end.

1. **Pin today's answers (no production change).**
   - `policy-service/Tests/.../HistoryParityTests`: one scripted two-day scenario with `ManualClock` drives today's
     `ProviderFlowSession`, coordinator and both stores. It covers two users, a prompt, a deny, hideFromMonitor, a hide
     RPC, a CHS capacity edge, an idle open flow and a clock stepped back.
   - It records the `history` reply and every traffic reply as new goldens in `policy-service/Tests/Golden/HistoryParity/`.
     Later steps assert equality, except for the deltas of section 6, which each get a named assertion.
   - Monitor: `TrafficQueryRangeTests` pins top, series and row answers for windows up to 3 days over a 4-day
     synthetic stream.
   - Record `ConnectionHistory/history-rich.enc` with today's code (fixed key 0x01, fixed salt).
2. **Swift 6 hygiene in monitor.**
   - The package already builds in Swift 6 mode (tools version 6.0, no override). Its three `@unchecked Sendable` go:
     - `InMemoryGenerationCounter` moves onto `Mutex` and becomes checked.
     - `FileGenerationCounter` drops the annotation: `URL`, `SymmetricKey`, `Bool` and `any FileSystem` are all
       Sendable.
     - `LiveJournalHandle` moves to `traffic-stats/Sources/TrafficStats/ReviewedSendables.swift` with its reason, modelled on
       `policy-service/Sources/PolicyService/ReviewedSendables.swift`: one actor owns the handle, and the class is private and
       never escapes `LiveJournalFiles`.
   - Pinning: the existing rollback and fault tests, and `check.py`'s build.
3. **Move the wire value types to `PolicyWire/HistoryWire.swift`.**
   - The service keeps `adding` and `delta` as internal helpers.
   - Update the imports in wire, platform, cli and app.
   - Pinning: `UserHistorySnapshot.json`, `ProviderReport.json`, `WireContractTests`, and `XPCDecisionBridgeTests`
     unchanged.
4. **Rows and format version 4.**
   - First, split `Snapshot.swift` into per-section encode and decode pairs (SRP-MON-04, OCP-MON-02), with the old
     goldens green.
   - Then add the detail fields, report state, `overflowed`, version 4 and the two journal tags.
   - Tests first:
     - a tag and version table test;
     - version 4 goldens;
     - old version 1 and 3 goldens load;
     - `hide` after a restore subtracts the overflowed share (BUG-MON-05).
5. **Tiers 5 to 7, the name sweep and destinations** (after questions 3 and 4).
   - First extract `KeyTable` and `TierBuckets` (SRP-MON-01). `UserTrafficHistory` is 374 lines, over the 300-line type
     threshold and already "split planned". The roll-up caps and the sweep belong in those two types.
   - Tests first:
     - a 400-day synthetic conservation test (bytes in equal the bucket sum plus "(other)");
     - a bound on buckets per tier;
     - replay equals live under the caps;
     - a sweep test with a small `maxKeysPerKind`;
     - the old four-tier snapshot loads under seven tiers, and a different tier list is refused;
     - a size budget test: a 30-day typical profile stays under 40 MB per partition (estimate to confirm), and the
       worst case at the caps is printed;
     - a 50,000-event conservation test in the default run, with the 1-million run tagged (TST-MON-03).
6. **One feed in the service.**
   - Tests first:
     - `ReportFeedsStatisticsWithoutHistoryTests` (K31);
     - `ProviderCloseClosesItsFlowsTests` (BUG-MON-03);
     - the verifier still compares when nothing is recorded;
     - the parity goldens from step 1 hold with the named deltas.
   - Then the `report`, `close`, `AgentTrafficCalls`, `HistorySnapshotProjection` and hub split of section 5.
   - Size: `TrafficStatsHub` (350 lines, split planned) splits as listed. `ProviderFlowSession` loses `history` (it has
     16 stored properties; the target is under 15). Rerun `deployment/size-report.py` and add rows only for items that
     are one concept.
7. **The switch.**
   - Tests first:
     - a `ServiceSettings` parse table (a missing key is on);
     - the two app settings goldens are re-recorded on purpose;
     - `RecordingSwitchTests`:
       - when off, connection events do not grow the journal;
       - rule usage still counts;
       - the verifier still compares;
       - old data stays readable;
       - the live in-memory view works;
       - switching on again resumes;
       - a non-writer is refused the change.
8. **Daemon.**
   - Tests first, in `LegacyHistoryImportTests`, using the fixtures from step 1 and the fault-injecting
     `InMemoryFileSystem`:
     - import rules 1 to 3;
     - running it twice changes nothing;
     - a crash between compaction and delete, and between import and compaction;
     - an unreadable archive leaves the file and the daemon runs;
     - a downgrade simulation: version 4 refused, files untouched.
   - Then remove CHS from preflight, core and runtime, and delete `HistoryCheckpointer`.
   - Keep `historySaveIntervalSeconds` decoding and validation. The daemon settings goldens stay unchanged.
9. **Delete the `ConnectionHistory` target.**
   - Move its tests that still pin a behaviour (repeat flows, clock injection, file mode) to TrafficStats or service
     tests.
   - Update `generate.py` and every `Package.swift`, and run `verify.py`.
10. **Ranges and wire addition** (after question 4).
    - `trafficDestinations` with goldens, the raised window limits, the destination-backed geo summary for long
      windows, and the app's `MonitorRange` cases with a tolerant decode.
    - Tests first: query validation tables, goldens for the new types, `AppSettingsDecodingTests` for an unknown range.
11. **Docs and the VM.**
    - Update invariants D36 to D42, K31 and X27, `traffic-stats/README.md`, `areas/monitor.md`, the size-review rows and the
      fix-waves progress. Delete the stale `WORKLOG.md`, `checkpoint.json` and `Verification/` (CC-MON-06).
    - VM check: upgrade a daemon that has a day of `history.enc`, and check that `openconnection log --last 1d` shows it
      afterwards and `history.enc` is gone. Toggle the switch and see that no rows are recorded but rule usage and the
      verifier work. Kill the filter extension and see its flows close. Downgrade to the previous build and see
      statistics "unavailable" with the firewall running, then upgrade back with no data lost.

The geo half of item 5 (shared `GeoHeader`) is separate and is not touched here. The `geo-lookup/` package is being edited in
parallel.

## 8. Owner questions (not settled by decision 3)

1. **What does "off" still keep?** Recommendation:
   - Nothing about individual connections or destinations is written to disk.
   - Anonymous totals (bytes and allow/deny counts over time) and rule usage continue.
   - The monitor still shows live connections from memory, which are lost at restart.

   The alternative is "nothing at all", which leaves the menu-bar meter, the daily totals and the rule "last used"
   dates empty while it is off.
2. **Switching off: keep or erase existing history?** Recommendation: keep it, and add a separate **Erase history**
   action for writers (a new optional RPC, plus `openconnection` CLI support). It deletes rows, buckets and
   destinations, and keeps rule usage unless asked.
3. **How long are individual connection rows kept?** Recommendation: 3 days, as today. All-time views come from the
   aggregates and the destination table. 30 days is possible: about 10 times the row memory, roughly 15 MB to 150 MB
   (estimate). The 50,000 cap would also need raising.
4. **A permanent destination table (program × server, first and last seen, counts, allowed and denied) and its list
   call.** Recommendation: yes, in this item, so the record starts accruing now, since nothing can rebuild it later.
   It is capped at 200,000 pairs per user, and the least recently seen pairs are dropped beyond that. The views come
   with wave 6.
5. **Does the switch also govern the app's `destinations.csv`?** Recommendation: yes for now. Later, retire the CSV in
   favour of the destination table, so the record no longer depends on the app being open (goal 1).
6. **The old `history.enc` after import: delete or keep?** Recommendation: delete it once the import is durable. That
   matches "Hide" and leaves no second copy of identities. The cost is that a downgrade starts with an empty `log`.

## 9. Owner's answers (30 October 2026)

1. **Off keeps** the nameless totals (bytes and allow/deny counts over time), each rule's last-used date and count, and
   the live monitor in memory only. Nothing that says which program talked to which server is written to disk, and that
   includes the app's `destinations.csv`.
2. **Existing data is kept** when the switch goes off, and a separate *Erase history* action for writers deletes it.
   The old `history.enc` is deleted once its import is durable.
3. **Connection rows are kept 3 days**, as today.
4. **The destination table** (program and server, first and last seen, counts) is kept from now on, capped at 200,000
   pairs per user, with its list call.
5. **The switch governs `destinations.csv`** (answer 1). Since merge `c6123ef` the file is no longer written; the
   service's destination table replaced it, as question 5 proposed.
6. **`history.enc` is deleted after the import** (answer 2).
