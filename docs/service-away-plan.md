# When the background service is away

Decided on 30 December 2026. The filter asks a root service about every new connection. While the service is away, connections pass unchecked or, in
Block mode, not at all. Neither should happen in practice, so every way to lose the service has an answer that ends the outage within seconds.

## Measured (test VM, macOS 27.3.1)

- Killed after it had run for a while: launchd starts the next service within 0.01 s, and it listens after about 0.3 s.
- Killed again 2 s after its start: launchd waited until 10 s had passed, its default.
- After the service listened again, the filter let connections through without a decision for at least 2 s.
- A service that lives but is stuck made every new connection wait 29 s.

## What was decided

| Cause | Answer | Where |
|---|---|---|
| A crash | The filter connects again at once and holds new connections for up to 3 s per outage. | `filter-platform` |
| A second crash soon after | `ThrottleInterval` 2: the next start comes 2 s after the last one, not 10. | `deployment/generate.py` |
| A stuck service | A request of the filter asks the coordinator for a sign of life. After 15 s without one the service aborts and launchd starts another. | `HangWatch` |
| A crash at every start | Two crashes take the last change to the rules and settings back, if it is newer than the last start that lasted. Three leave the long blocklists out of memory. | `StartGuard` |
| A damaged file | The version before it is in force. This now holds for the service's own `settings.json` and for rules that can be read but are not valid. | `PreviousVersion`, `DaemonSettings+LastGood` |
| A loop that never ends | From the fifth start on the service waits before it loads anything: 10 s, then twice as long each time, up to 5 minutes. | `StartGuard` |

**The hang watch costs nothing while the service works.** The answer comes at once and takes the timer back. It asks at most every 5 s, and only
when a request came. A connection that waits for a person does not hold the coordinator up, so it is no hang. The clock stands still while the Mac
sleeps, and a look that comes late, because the Mac swaps, starts the count again.

**A careful start never opens the Mac.** The step back is skipped for a file whose current version has Block Everything, Block mode or the
protection switched on and whose earlier version has not. Rules stay when the lists are left out. The lists stay on the disk and in the saved
configuration. They are back at the next start, or when a person updates them. The file taken out of force stays as `<file>.damaged`, one copy.
The app tells what is not in force (Rules, and the page of the service), and so does `openconnection status`.

**What counts as a crash.** A start is written down when it begins (`service-starts.json`) and forgotten after 60 s of running. A signal
(`launchctl kickstart -k`, shutdown, uninstall) and an update take the start back. Another boot or another program starts the count afresh. A start
that is refused with an error counts for the wait and for the service's own settings file, but takes no rule back: while the Keychain is not ready,
that would lose a change for nothing.

**An old change is not the cause.** The same file keeps which versions of the rules and settings the last lasting start ran well with: those it has
read, and those that were at least 75 s old when it ended or crashed. A file that is still the same stays, so two times Force Quit do not cost a person a rule that worked. If both are the same, the long blocklists are left out right
after two crashes.

## A clean end

`KeepAlive {SuccessfulExit: false}` starts the service again only after a crash or an exit with an error. After SIGTERM it exits with 0. From
`launchd.plist(5)`: "If launchd finds no reason to restart the job, it falls back on demand based invocation". The three `MachServices` are that
demand. launchd keeps their ports while no service runs, and the first message to one of them starts it. `ResetAtClose` is not set, so the ports
survive the end of the process. A connection that only exists does not count: something has to be sent. The filter sends a message for the next new
connection, and the app does when it reconnects. `launchctl kickstart -k` starts the service itself, whatever its exit status.

To check in the VM: `sudo kill -TERM <pid>`, then one new connection, and the service has to be there again with the connection decided.

## Rejected

- **A standby copy of the service.** It would take 11 MB all the time. The files and the Mach names have one owner, so it could not take over
  without being started anyway. It would die of the same bad file. launchd is back in 0.3 s.
- **A copy of the rules or of recent decisions in the filter.** That is a second engine, which can disagree with the first. To be looked at again only
  if long outages in Block mode turn out to happen.
- **A heartbeat.** It wakes the Mac all day to find what the next request finds anyway.

## Known limits

- The last change is often the update of an online list and not something a person did. That goes back too, and returns with the list's next update.
- A service that crashes more than a minute after each start is started again at once each time, and never takes the careful way.
- A hang that no request of the filter or the DNS proxy meets is not noticed. Nobody waits then, except the app.
- Blocklists below 1,000 entries are part of the configuration file, so they are not left out.
- The state (active profile, last network) and the remembered signatures are not taken back: a person does not edit them, and an earlier version
  could turn another profile on or trust another program.
