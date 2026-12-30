# Making the "service away" case rare: plan

Status: plan only, written after the F-02 work (commits `756bfbc`, `098aaa4`, `4057c86`). Nothing here is built yet.
Scope rule from the owner: no large new system on this branch. Each option below is small, and the ranking says which to do first.

## What already exists

| Piece | Where | What it does today |
|---|---|---|
| Restart after a crash | `deployment/generate.py:312` (`KeepAlive` `{SuccessfulExit: false}`), `:316` (`ExitTimeOut` 60), `LaunchdJobTests` | launchd starts the root service again after any unsuccessful exit. `ThrottleInterval` is not set, so launchd's default applies. |
| Saved protection | this branch: `filter-platform/SavedFailMode.swift` | The filter keeps `open`, `ask` or `closed` on disk. A saved `closed` denies with the service away. |
| Filter's view of the service | `XPCDecisionBridge.swift` (`askForAvailability`, `phase`, `invalidation`) | The bridge notices a lost service; the provider connects again at once and holds connections for up to 3 s meanwhile (invariants.md F09). It asks the service for the availability answer when it connects and then at most every few seconds while flows arrive. |
| Service state on disk | `daemon-host`, settings file under `/Library/Application Support/OpenConnection/` | Settings and rules are saved and read back when the service starts. |

## 1. Does launchd restart the service on a crash, and how fast?

- **Yes for crashes and non-zero exits.** `KeepAlive` with `SuccessfulExit: false` restarts it. A clean exit (for example after an update that asks it to stop) is not restarted, so an update must start the service itself. Check that path before relying on this.
- **How fast:** launchd waits its throttle interval before starting a job again. The plist does not set `ThrottleInterval`, so the launchd default applies. Under the launchd manual this default is 10 seconds. That number has not been measured on a Mac here.
- **Start-up** is covered the same way: a Mac restart starts the job, and the filter's saved state covers the gap before the service answers.
- **Verify on a normal Mac:** kill the service process with `kill -9`, time until `launchctl print system/local.openconnection.policy` shows it running again, and check the filter's log during that time.

## 2. Can the filter keep a last-known rule snapshot on disk?

- The filter already keeps the protection and fail mode (done). A **rule** snapshot would let the filter decide with the rules that were in force, not only with "closed or not".
- **Cost to build:** large. The decision engine lives in `policy-core` and the service. The filter would need a copy of the rules, a format and version for it, an update on every rule change, and tests that the snapshot and the service agree. This is the "large new system" the owner ruled out for this branch.
- **Disk:** a write on every rule change, size grows with the rule count (not measured).
- **Recommendation:** do not build it now. The protection state already covers the case that matters most (a blocked Mac stays blocked). Revisit only if the measured restart gap in option 1 is longer than a user would accept.

## 3. A cheap health check

Three ways to notice the service is gone or not answering:

| Check | Wakeups while idle | Cost to build | Verdict |
|---|---|---|---|
| A. Rely on what exists: XPC invalidation and interruption handlers, and the bridge's availability polling | none added | none | **Use this.** It already detects loss, and the gap is bounded by option 1. |
| B. Check the service on each new flow (only when flows arrive) | none while idle | small (a flag and a timestamp in the bridge) | Good as an addition to A: no timer, only work when there is traffic. |
| C. A heartbeat timer (for example every 30 s) | 2 per minute, always | small | **Do not use.** The roadmap item R-30 removes idle timers, and the idle CPU target is 0.1% of one core. |

## 4. Resident cost against the audit budgets

Budgets as the docs state them: idle CPU target 0.1% of one core (the audit says idle CPU is about three times the target today; `EXECUTIVE_SUMMARY.md:46`). Idle memory: total below 30 MB (`DEVELOPMENT_ROADMAP.md`, R-31). The service and the filter have no separate memory budget in the docs; one should be set.

| Option | Idle CPU | Idle memory | Disk | Build | Test |
|---|---|---|---|---|---|
| 1. launchd KeepAlive, as is | 0 | 0 | 0 | none; optionally set `ThrottleInterval` to a small value (about 1 s, to be measured) | `LaunchdJobTests` already checks `KeepAlive`; add an assertion for `ThrottleInterval`. Live time-to-restart needs a normal Mac. |
| 2. Rule snapshot in the filter | 0 | the rule copy (size not measured) | a write per rule change | large: format, versioning, sync, tests | snapshot equals service rules after each change; restart uses it; an old snapshot is refused |
| 3A. XPC invalidation and polling (exists) | 0 | 0 | 0 | none | existing bridge tests (`XPCDecisionBridgeIntegrationTests+FailureHandler`) |
| 3B. Check on new flows | 0 while idle | a timestamp | 0 | small | a fake service that goes away; the next flow asks again |
| 3C. Heartbeat timer | 2 wakeups a minute | a timer | 0 | small | idle run of 30 minutes with a test clock (R-30 test) |

## Ranking

1. **Measure option 1 on a normal Mac** (time from crash to running again, and whether the filter's gap is covered). Cost: a measurement, no code. If the gap is a few seconds, stop here.
2. **Option 3B** together with the existing 3A. Cost: a small change in the bridge, one test. No idle cost.
3. **Option 1 tuning**: set `ThrottleInterval` if the measurement says the 10-second default is too long. Cost: one plist key and one test.
4. **Option 2**, rule snapshot. Only if 1 shows that a restart is slow enough to matter. Cost: large.
5. **Option 3C**, heartbeat timer. Not recommended: it conflicts with the idle budget and R-30.

## Open questions for the owner

- Is 10 seconds of restart gap acceptable once the protection is saved? (It decides whether option 2 is ever needed.)
- Set a memory budget for the service and the filter separately, so option 2 can be judged against it.
