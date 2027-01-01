# Connection history: the one store

How OpenConnection keeps what it records about connections, and why. The code is `traffic-stats` (`TrafficHistory`, pure, and
`PersistentTrafficHistory`, with journal, snapshot and rollback detection), fed by `TrafficStatsHub` in the policy service.

## 1. One store

There is one store for the connection list, the charts and top lists over time, the record of which program talked to which server, each rule's last
use and the `history` reply. It replaced an earlier second store of per-flow history, whose archive is still imported once (section 4). Its wire value
types live in `policy-wire` (`HistoryWire.swift`). Memory and disk are bounded by construction, and every user has a partition of their own.

## 2. What it keeps, per user

**A. Rows, one per connection:** the counters, direction, transport, process instance, asserted and verified names (at most 64), the time the service
first admitted the flow, and the filter's report (what it said it did, and its last accepted report). Rows are kept 3 days, at most 50,000.

**B. Time buckets** in seven tiers:

| Tier | Bucket | Kept | Named keys per kind and bucket | Serves |
|---|---|---|---|---|
| 1 to 4 | 1 s, 10 s, 60 s, 600 s | 5 min, 1 h, 1 d, 3 d | 50,000 | the short ranges |
| 5 | 1 h | 35 days | 500 | week and month |
| 6 | 1 day | 400 days | 2,000 | year |
| 7 | 30 days | forever | 5,000 | all time |

The single-key kinds (`all` and `hidden`) are never capped, so the totals are exact at every range. On roll-up into tiers 5 to 7 the entries are taken in
a fixed order (score descending, then key); a key enters the coarse bucket while there is room and the rest is counted as "(other)". Journal replay is
therefore deterministic and totals are conserved.

**C. Names.** When a kind's table of 100,000 names is full, a name sweep runs: of the names that no tier 1 to 5 bucket, live row or destination refers
to, the least used tenth is folded into "(other)" in tiers 6 and 7 and in the all-time totals, and their slots are freed. Recent data never loses its
names. The sweep is triggered by the state alone, so a replay repeats it.

**D. Destinations.** One entry per program and server, kept for good: first and last seen, counts of connections, allowed, denied and bytes, the latest
rule and the latest remote address. At most 200,000 pairs per user; at the cap the least recently seen tenth leaves. Their counters stay in the buckets
and totals, only the pairing is lost. This is the record a blocklist can be built from.

**E. Rule usage and hidden digests.** Each rule's use (at most 100,000 rules) never ages. Digests of hidden connections follow the row retention, at most
200,000.

## 3. The recording switch

`settings.monitor.recordHistory`, on by default. It is a configuration write (writers only), and a restore lists it among the protected settings.

While it is off, nothing that says which program talked to which server is written to disk. Still recorded: nameless totals (bytes and allowed and denied
counts over time) and each rule's last use and count. The live monitor works from memory (the fine tiers and 5 minutes of rows) and is lost at restart.
What was recorded before is kept and stays readable until it is erased. A row recorded before is
closed when its connection ends, with the time recording stopped, or it would show as open for days.
The filter's verification of reports and the hide rules are not affected.

## 4. Upgrading

**Older traffic files.** The decoder accepts per-user snapshot versions 1 and 3 with the four tiers of 3 days; their buckets load into tiers 1 to 4 and the
coarser tiers start empty. Any other tier list is refused. The first compaction writes the current version. An older build reads the current version as
unsupported: it records nothing and touches no file, and the firewall keeps running.

**The retired history archive** (`history.enc`) is imported once, after the store has opened:

1. A flow in both stores: the row gets the archive's detail and report. No counter changes, because it was counted already.
2. A flow only in the archive: it is added at the archive's times, so buckets, totals and the row agree.
3. Flows hidden in the archive stay hidden.
4. The archive's per-user timelines and totals are not imported; they repeat the store's own.
5. The archive is deleted only after the store has been compacted, so the import is durable. It is safe to repeat after a crash.
6. An archive that cannot be read (wrong key, damaged, too new) is left untouched and logged, and the daemon runs.

## 5. Queries and wire

`trafficConnections` answers from the rows (at most 3 days). `trafficTop`, `trafficSeries` and the all-time totals read the tiers, so long windows are
accurate to the coarse bucket at their old edge. `trafficGeoSummary` over more than 3 days reads the destination table. `trafficDestinations` lists the
destination table and is authorized like `trafficConnections`. `eraseHistory` is for writers only. The `history` reply is built from the rows and series
(`HistorySnapshotProjection`).

## 6. Where the `history` reply differs from the retired store's

Tests compare the current answers with recorded ones (`policy-service/Tests/Golden/HistoryParity`); each difference is named.

1. A failure of the history can no longer stop the statistics feed, since there is no second store. When a provider connection closes, the flows it admitted
   are closed; idle open rows are retired 3 days after their last report; a quiet flow that the filter still reports keeps its row.
2. The overflowed share of a row is persisted, so a hide after a restart subtracts from the right key.
3. Closed rows are listed for 3 days, up to 50,000, including flows the retired store refused. `startedAt` is the service's admission time.
   `connectionsOpened` counts decided connections.
4. Hiding is done once, so the hidden counts for history and traffic are equal, and a hide never fails at the digest cap.
5. Acknowledged reports survive a crash, and restoring an old copy of the history is detected.

## 7. Files

`<historyPath>.traffic/` holds `traffic.snapshot`, `traffic.log` and `traffic.generation`, encrypted. Committed golden files under
`traffic-stats/Tests/Golden` pin both the current format and the older ones that must still open.

## 8. Known limits

History is written at the service's tick, so a crash can lose about the last second of it.

## 9. Decisions

1. With recording off we keep the nameless totals, each rule's last use and count, and the live monitor in memory only.
2. Existing data is kept when recording is switched off; a separate "Erase history" action for writers deletes it (rows, buckets, destinations and names;
   rule usage stays unless asked). The retired archive is deleted once its import is durable.
3. Connection rows are kept 3 days.
4. The destination table is kept, capped at 200,000 pairs per user, with its list call.
