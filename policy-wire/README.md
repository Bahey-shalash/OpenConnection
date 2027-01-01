# Wire contract

This package is what the processes of OpenConnection agree on when they talk over XPC: the app, the command line tool,
the daemon and the two system extensions. The server side (listeners, coordinator, stores) lives in `PolicyService`, which
depends on this package; the clients depend on this package only, so none of them links or can call server code.

## Products

| Product | What it holds | Who imports it |
|---|---|---|
| `PolicyWire` | Every message type (`AgentWire`, `ConfigurationWire`, `ManagementWire`, `ProviderWire`, `LifecycleWire`, `DNSTelemetryWire`, `TrafficGeoWire`, `SeenPrograms`, `IdentityChangeWire`, `ProfileState`, `ChangeNotifications`), the RPC protocols, `ServiceReplyError` and the typed `ServiceFailure`, the parsed `ServiceSettings`, `ServiceLog`, `ServiceNames` and the authorization table (`ServiceAuthorization`: who may call each RPC of the three roles) | `PolicyService`, the app, the CLI, the filter and Endpoint Security extensions, the daemon |
| `AgentClient` | The agent-role client the app and the CLI use to reach the daemon | the app, the CLI |
| `PolicyWireTestSupport` | Fixed values for the golden files, shared with the `PolicyService` tests | tests only; never linked into a shipped target |

## Rules for changing the contract

- **One coder.** Every call encodes and decodes with `WireCoding` (ISO 8601 dates in whole seconds, sorted keys). Whole
  seconds are deliberate: stores written with this coder stay readable by an older build after a downgrade.
- **Request versions.** Each request family carries `version` (`WireVersion.agent`, `.provider`, `.lifecycle`). A request
  without it decodes as `WireVersion.initial`. Bump the family's version when a request changes meaning, and keep decoding
  the old shape for as long as an older peer can send it.
- **Closed vocabularies are enums.** Values such as an outcome, a store state or a DNS route conform to `WireVocabulary`:
  the encoded text never changes, and a value this build does not know decodes as `unknown(text)` instead of failing.
- **Failures are typed.** A refusal crosses the wire as `invalid:<code>`; clients switch on `ServiceFailure`, never on the
  text.
- **Names live in one place.** `ServiceNames` holds the mach services, the launchd label and plist name, the bundle
  identifiers and the log subsystem. `deployment/identities.json` is the source for the build scripts, and
  `WireContractTests` fails when the two disagree.
- **Golden files pin the bytes.** Each payload family has golden files under `Tests/Golden/`, read through `#filePath`.
  A change to one is a change to the contract: make it on purpose and say so in the commit. `OPENCONNECTION_RECORD_GOLDEN=1`
  records a missing golden; it never overwrites an existing one.

## Tests

```bash
swift test --scratch-path <scratch>/wire
```

`PolicyWireTests` holds the golden and contract tests, `AgentClientTests` the client tests. The tests that need a real
service listener live in `app/Tests` (`AgentClientServiceTests`), because this package cannot depend on `PolicyService`.
