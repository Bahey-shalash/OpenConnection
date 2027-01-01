# Ports

Small interfaces every package may import, because they depend on nothing else in the repository. Code that reads the
time, touches a file or fetches over HTTP goes through one of them, so a test can set the time, make a write fail or
script a server instead of sleeping, editing files by hand or reaching the network.

Each process builds the live adapters once, in its composition root (the daemon's `main`, the app's model wiring, the
CLI's entry point, each system extension's entry point), and passes them down. Library initialisers should take the port
as a parameter rather than build a live adapter themselves.

## Products

| Product | Port | Live adapter | Fake (in `PortsTestSupport`) |
|---|---|---|---|
| `Clocks` | `WallClock`: `now()`, `uptime()`, `sleep(until:)` for wall-time schedules, `sleep(untilUptime:)` and `sleep(for:)` for timeouts and delays, `elapsed()` and `sleep(untilElapsed:)` for what must also end while the Mac sleeps, each with a `tolerance`. `WakeableSleep`: a sleep that new work ends early | `SystemClock` | `ManualClock`: `advance(by:)`, `setWallClock(to:)`, `waitForSleepers(_:)`, `waitForNextWake(in:)`, `passQuietly(_:)` |
| `FileSystemPort` | `FileSystem`: read (missing is `notFound`), attributes, list, createDirectory, durable atomic `replace` (also streaming), copy, move, swap, moveAside, remove, setMode. `FolderFiles` reads and writes below a folder somebody else made, never through a link | `LiveFileSystem` | `InMemoryFileSystem`: `failNext`, `tearNextReplace`, `seed` |
| `HTTPTransport` | `HTTPTransport`: `get` and `download` with `TransportLimits` (HTTPS, every redirect hop checked, body cap); `ResponsePolicy` decides what a status means | `URLSessionTransport` | `ScriptedHTTPTransport`: scripted replies, redirects and failures |
| `GroupMembershipPort` | `GroupMembership`: `isMember(userID:ofGroup:)`, nil when the group or user cannot be resolved | `DirectoryGroupMembership` (`getgrnam_r`, then `mbr_check_membership`, nested groups included) | `FixedGroupMembership`: a table of group names to user IDs, `.admins(_:)` |

## Rules

- **No `Date()` outside `SystemClock`.** Timeouts measure elapsed time (`uptime`), so a change of the wall clock neither
  cuts them short nor stretches them. Lifetimes and schedules that the user sets in wall time use `sleep(until:)`.
- **A sleep is one wakeup.** `SystemClock` sleeps until the deadline and not in parts. macOS moves a wall-time timer itself when the clock is
  set or the Mac wakes; `sleep(until:)` still reads the clock every ten minutes, so a deadline is never later than that by a mistake there.
  A `tolerance` lets macOS wake the processor once for several timers. A loop that waits for work sleeps on a `WakeableSleep` instead of
  looking again and again, and `ManualClock.passQuietly(_:)` counts in a test how often it wakes with nothing going on.
- **One atomic replace.** `LiveFileSystem.replace` writes a temporary file beside the target (one fixed name per target, so
  a crash leaves at most one, cleared by the next write), syncs it, renames it over the target and, when `durable`, syncs
  the directory.
- **One response policy.** `ResponsePolicy` is pure: 200 is content, 304 is "not modified" only for a conditional request,
  every other status is refused, and an optional set of media types is enforced. Its rules have table tests.
- **Contracts.** `FileSystemContract`, `ClockContract`, `HTTPTransportContract` and `GroupMembershipContract` hold the behaviour an adapter and its
  fake must share. `PortsTests` runs each suite against both; a new port operation gets a clause in its suite.

## Tests

```bash
swift test --scratch-path <scratch>/ports
```
