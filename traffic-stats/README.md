# Connection history: the one store

`TrafficStats` is the one store of everything the firewall records about connections: the rows of the connection list, the charts and top lists over time, the record of which program talked to which server, and each rule's last use. Design and decisions: [history-store-design.md](../docs/standards/history-store-design.md). It does not capture packets or observe this computer: a trusted adapter (the policy service) feeds it events.

An earlier second store, `ConnectionHistory`, was merged into this one. Its wire value types live in `PolicyWire` (`HistoryWire.swift`), the `history` RPC is answered from this store (`HistorySnapshotProjection` in the service), and its archive `history.enc` is read once by `LegacyConnectionHistoryArchive` for the import (below).

## What it keeps

| What | How long | Served from |
| --- | --- | --- |
| Rows: one per connection, with its program, server, address, port, rule, verdict, times, bytes, the filter's detail and its last report | 3 days after the last traffic or close, at most 50,000 per user | the connection list, the `history` reply, the map within 3 days |
| Time buckets per counter key (all, process, host, domain, rule, hidden) | seven tiers, below | top lists, charts |
| Destinations: one entry per (program, server) with first and last seen, counters of connections, allowed, denied and bytes, the last rule and the last remote address | for good, at most 200,000 pairs per user | the destination list, the map for windows over 3 days |
| Rule usage: last match and count per rule | for good, at most 100,000 rules | the rule list |

| Tier | Bucket | Kept | Named keys per kind and bucket |
| --- | --- | --- | --- |
| 1 to 4 | 1 s, 10 s, 1 min, 10 min | 5 min, 1 h, 1 day, 3 days | 50,000 per bucket |
| 5 | 1 h | 35 days | 500 |
| 6 | 1 day | 400 days | 2,000 |
| 7 | 30 days | forever | 5,000 |

Each sample lives in exactly one tier. New data enters the finest tier that still retains it, and a bucket whose whole interval is older than its tier's retention is rolled into the next coarser one. The roll-up into tiers 5 to 7 takes entries in order of score and then key, keeps the named keys that fit under the cap and credits the rest to the kind's "(other)" key, so every total is conserved and a replay of the journal gives the same state. `all` and `hidden` have one key each and are never capped, so the totals chart is exact at every range. All-time totals per key never age out; only a hide takes from them.

`HistoryConfiguration.allTime` is the configuration the service uses. The default `HistoryConfiguration()` has the first four tiers and no destination table, which is what the older stores were.

### Names and the name sweep

A key table holds the names of one kind (at most 100,000). When it is full, a sweep runs: the candidates are the names that no bucket of tiers 1 to 5, no row and no destination refers to, and the tenth of them with the fewest all-time bytes (then the lowest name) is folded into "(other)" in tiers 6 and 7 and in the totals, and its slots are freed. Recent data never loses a name. The count is `foldedNames`.

### Destinations and the sweep rule

A pair is created by the first connection that has a server name and counts every later connection and its bytes. At the cap, the tenth with the oldest last seen (then the lowest key) leaves; its counters stay in the buckets and the totals, only the pairing is lost, and the count of leavers is kept.

The name sweep may also free names that only the destination table holds. When every candidate name is still held by a pair, the sweep drops pairs, least recently seen first (the order of the cap), until a tenth of those names is free, so a full destination table never sends a new name to "(other)". When recent data holds every name, nothing can go: new names count as "(other)", and the sweep, which reads the whole history, is tried again an hour later or after the next snapshot, not for every new name. A hidden connection takes its share out of its pair, and the pair goes with its last connection.

### New activity

`newActivity(scope:since:program:suffixes:isLocal:)` compares each program's pairs with its own past. A server is new when the program's first connection to its site (the registrable domain, or the address without a name) falls in the time asked about. A program is `newProgram` when its own first connection does, `learning` when it has been known for less than three days, `routine` when it met at least one new server a day over the four weeks before and now at most three times that, and `notable` otherwise. The first day of a program does not count towards what is usual. It is a comparison of numbers and says nothing about intent. A pair that left at the cap, was hidden or was erased is forgotten, so its server looks new again.

`ProgramBuildLog` (`programs.builds`, sealed with the history's key, 0600) keeps the code hashes of the last 8 builds of at most 2,000 programs, and when each first connected. A build after a known one is an update; a return to a known one is not. An unchanged program costs one look into a dictionary. It follows the recording switch and `eraseHistory`, and a connection of a "hide from monitor" rule is not noted; hiding connections later does not remove the program's builds, which only an erase does. A file that cannot be read starts it anew.

## What a query reads

- `top`, `counters`, `timeSeries`: tiers 1 to 7 by bucket start, so a window is accurate to the bucket size at its old edge; no window is limited here (the service accepts up to 1,000 years). All-time reads the totals.
- `connections(matching:sort:limit:offset:scope:)`: rows, at most 3 days old.
- `destinations(matching:sort:limit:offset:scope:)`: the pairs, filtered by exact program, part of the server name, an outcome (a pair has one when one of its connections had it, and its counters are shown whole) and last seen since a time, sorted by last seen, bytes, connections or first seen. Each pair carries its owner. The service lists them as `trafficDestinations` and, for a map window over the 3 days of rows, groups the pairs seen in the window at the place of their last address, each with its whole record.
- Every query takes a `UserScope`. `.user(uid)` sees one partition; `.users(ids)` sees several, `.all` everyone: both are administrator views. This package cannot authenticate anyone: the service passes `.user(authenticatedUID)` for every caller that may not see more.

## Events, rows and reports

- A decided connection opens its row (`open`), carries its bytes (`data`) and ends (`close`). Data events are deltas, not cumulative counters.
- A report of the filter is a `report` operation on a stored row: the disposition it gave, its sequence number and the time. A report of a flow the service has not decided yet (a prompt the filter gave up waiting for) opens the row with the reported disposition, and the decision that follows finds it open.
- When the filter calls `retire` for a flow, or its connection to the service ends, the service closes the rows of the flows that never reported closed, so a restarted filter leaves no row open for good. A row idle for 3 days is retired by the sweep whether or not it was closed.
- A nameless event (`TrafficEvent.nameless`) has an empty connection ID and no names. It adds to the `all` key and its bucket and to nothing else: no row, no name, no destination. The service sends nothing but these, and rule matches, while the recording switch is off.
- Events beyond the injected clock plus `maxFutureSkew` are refused before they are journaled. Under a configuration whose last tier is not kept forever, an event older than all retention is refused as `.tooOld`; with the forever tier none is.

## Hiding and erasing

`hide(connectionIDs:)` and `hide(matching:)` remove the identity of a connection (program, server, address, rule, ID, detail) and move what it added to the anonymous `hidden` key, from every tier, the totals and its destination pair. Each connection keeps a ledger of what it added per slot, and of the share that went to "(other)", so hide subtracts exactly. Only a salted 16-byte digest of the ID remains, so later events of the same connection still count as hidden and an `open` for it creates nothing. There is no unhide. It is not secure erasure: earlier files, backups and filesystem snapshots may still hold the detail.

`eraseHistory(includingRuleUsage:)` removes every row, every bucket and total, the destination table, the stored names and the hidden digests of every user, and keeps rule usage unless asked. The clock stays. A user left with nothing has no partition afterwards. It compacts at once and raises the generation, so neither the snapshot nor the journal holds the history and an older copy of the files is refused. The service offers it as the writers-only `eraseHistory` call and the CLI as `erase-history --yes`.

## Persistence

`PersistentTrafficHistory` is an actor. `traffic.snapshot` and `traffic.log` hold AES-256-GCM sealed data (0600 files, 0700 directory) and the journal records are batches framed `length, sequence, sealed`, with the magic and the sequence as authenticated data, so reordering or splicing fails. Open loads the snapshot (it proves the key before any file is touched), replays the newer records and truncates the tail at the first torn, unauthenticated or out-of-sequence record, reported in `recovery`. Compaction (automatic past 4 MiB, or `compact()`) writes a temporary snapshot, syncs, renames, then swaps in a fresh journal; a crash between the two steps is handled by skipping stale sequence numbers. A compaction that fails part way loses nothing recorded afterwards: the next record never takes the number the snapshot may hold, and the handle is reopened on the journal that is there. If a durable store's new journal could not be synced into the directory, appends are refused until the store is reopened. `hide`, `forgetRules` (once per batch), an import and an erase compact at once. `hideInMemory` leaves that to the caller (`hasUnwrittenChanges`): the service gathers what rules hide and compacts at most once a minute and at a stop.

- **Format.** The container is version 2 with a per-user version inside it. Per-user version 4 adds, over 1 and 3, each tier's forever flag, key cap and sweep flag, the row detail and report state, the overflow shares of each row, the folded-name count and the destination table. A store is written in the oldest version that holds it, so one with the first four tiers and nothing newer is byte-identical to the earlier formats. The decoder reads 1, 3 and 4; the first four tiers of an older store load into the first four of the seven, and a store with any other tier list is refused (`configurationMismatch`).
- **Journal tags.** 1 advance, 2 and 3 rule match without and with a user, 4 and 5 report, 17 to 19 and 33 to 35 events, 49 and 65 open with a helper, 81 and 97 open with detail. Every number keeps its meaning, and an operation is written in the oldest form that holds it. An older build reads a version 4 store as `unsupportedVersion` and records nothing; upgrading again reads everything back.
- **Legacy archive.** `LegacyConnectionHistoryArchive` decodes the old `history.enc` (read-only, with the still-derived history key). `TrafficHistory.importLegacy` completes the rows both stores had, adds the flows only the archive had at the archive's times, and hides every row whose digest the archive kept as hidden; it counts nothing twice and running it again changes nothing. `PersistentTrafficHistory.importLegacy` compacts afterwards, and the daemon (`LegacyHistoryImport`) deletes the archive only then. The decoder is deleted one release after the import has shipped.
- **Anti-rollback.** `generation` is the journal sequence, which also advances on every compaction, so a hide, an import and an erase take one. A `GenerationCounterStore` records the highest committed generation outside the encrypted files (`.directoryFile` is `traffic.generation`, 48 bytes with an HMAC under a key derived from the store key; `.custom` is the daemon's Keychain item). Open throws `rollbackDetected(recorded:found:)` before any file is modified when the recovered generation is below the recorded one: a restored older snapshot or journal, a journal cut at a record boundary, or deleted files with a surviving counter. `allowRollback: true` opens it anyway, after the person confirmed a deliberate restore. A whole-directory restore also restores the directory file, so only the Keychain form catches it.

## Per-user separation

One store holds an independent partition per user ID: separate counters, key tables, connection IDs, destinations and hidden digests, with one shared clock, so a quiet user's data ages out normally. Hidden-digest salts derive from a persisted store salt and the user ID, so replaying a journal rebuilds identical partitions. A rejected first event creates no partition. `maxUsers` bounds the partitions, and each keeps the per-user limits.

## Registrable-domain grouping (Public Suffix List)

`PublicSuffixList` (an own parser) implements the published algorithm with normal, wildcard and exception rules, and converts Unicode rules and hosts to ACE with an own Punycode encoder. IP literals, empty labels and bare suffixes have no registrable domain, so statistics keep the whole host. The pinned data is `Sources/TrafficStats/Resources/public_suffix_list.dat`, with its URL, hash, size, version and license in `public_suffix_list.source.json`; `PublicSuffixList.loadBundled()` verifies the hash and size first, and without a verified list the old two-label rule applies. The list is Mozilla Public License 2.0 third-party data. To update: download, replace, edit the JSON and run the tests. `HistoryConfiguration.domainGrouping` chooses ICANN names only (default), with private names, or the last two labels. Stored domain keys are not rewritten, and a journal replayed with a different list could derive other keys, so keep the list stable between a journal's write and replay.

## Tests

From `traffic-stats/`, with a scratch folder outside the synced checkout:

```sh
swift test --scratch-path <scratch>/monitor
```

They cover roll-up conservation over 400 simulated days, the bound on buckets per tier, replay equal to live state under the caps, the name sweep and the destination sweep, the size budget of a snapshot, hide and erase (rows, buckets, destinations, names, digests and what an older copy of the files does), the destination query, the query ranges, the upgrade from old snapshots and journals (goldens in `Tests/Golden/TrafficStore`, version 4 in `Tests/Golden/TrafficStore/v4`), the legacy import with the archive fixtures in `Tests/Golden/ConnectionHistory`, journal tags and version numbers, corrupted tails, wrong keys, crash between snapshot and journal swap, anti-rollback, file modes and the Public Suffix List.

## Limits

- Hostname correlation, process identity and the kernel-attested UID are the service's job, and so is authorizing `.all` queries.
- A destination pair's counters cover its whole life, so a map or list over a window shows the whole record of each pair seen in it.
- There is no per-connection time series past the ledger of a row, and none for connections older than 3 days.
- Erasing and hiding are not secure erasure.
