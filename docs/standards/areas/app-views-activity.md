# App views: activity, monitor, alerts and menu bar

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 43 findings below, 17 are closed,
> 26 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#act). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `app/Sources/OpenConnectionKit/Views/` files `MonitorView.swift`, `GeoMapView.swift`, `DestinationsView.swift`,
`DNSViews.swift`, `MenuBarView.swift`, `AlertViews.swift`, `DashboardView.swift`, `HotKeyViews.swift`, `Common.swift`,
`Scenes.swift`, `Theme.swift`. 11 files, 3,619 lines (3,619 source, 0 tests). Two test files (105 lines) and one test
class inside `ThirdPassTests.swift` (32 lines) pin parts of these views, see section 4.7.

Every file was read as committed at `1464e3b` (`git show`), not from the working tree. `GeoMapView.swift` in the working
tree is being edited by another session and differs from the snapshot (the committed file has the `Camera` observable and
`HangingPills`, the working copy does not). Commit `2e66dd7`, after the snapshot, replaced `HangingPills` with pills drawn as map annotations and added
scroll to zoom; [invariants.md](../invariants.md) U rows cite that commit.

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Weak | `MonitorWindowView` (492 code lines), `GeoMapView.swift` (7 types), `MenuBarContent` (317 lines) and `DestinationsView` (329) each own several jobs, and views run application startup, window lifecycle and rule creation. |
| O Open/closed | Mixed | Presentation tables for `Action`, `DestinationKind` and `LifetimeKind` use exhaustive switches, but mode styling is a ternary chain, one `default:` hides a status case, and the alert shortcuts are nine hand-written buttons. |
| L Liskov substitution | Good | No protocols are declared or conformed to in these files apart from `View`, `Scene` and `Commands`. Nothing to violate. |
| I Interface segregation | Weak | 17 views take the whole `AppModel` and reach through it 21 times to `model.store.settings`, plus `model.monitor.here`, `model.alerts` and `model.verdicts`. |
| D Dependency inversion | Weak | Views call `FileManager`, `NSWorkspace`, `NSSavePanel`, `MKLocalSearch`, `NSEvent` monitors and the history store directly, a Models type depends on a type declared in `GeoMapView.swift`, and demo data ships in production. |
| Clean code | Weak | 239 lines exceed 160 characters, 110 literal paddings and 31 literal corner radii bypass `Theme`, getters are re-run many times per `body`, and `String(describing: error)` reaches the user. |
| Tests | Weak | 0 of about 45 view types are exercised. Only `GeoMapView.framed/rect` and `MenuBarRates` have tests, and the view logic that matters is private inside bodies. |

## 1. Summary

- **Two of the biggest files mix a pure core with a view.** `GeoMapView.swift` holds the time-zone city tables, great-circle
  maths, camera framing, dock layout, a Maps search sheet and the map itself
  ([`GeoMapView.swift:7-55`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L7),
  [`:58-84`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L58),
  [`:310-372`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L310),
  [`:530-563`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L530)). The pure parts are the only parts with tests
  ([`MapFramingTests.swift`](../../../app/Tests/OpenConnectionKitTests/MapFramingTests.swift)), because they happen to be
  `static`. SRP-ACT-03, TST-ACT-01.
- **`MonitorWindowView` is the largest type in the app UI.** 492 code lines in one struct cover the connection tree state,
  chart zoom and paging maths, three inspectors, the log, the toolbar and a first-open policy
  ([`MonitorView.swift:8-563`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L8)). Its file holds 14 types and
  the demo-history seeder. SRP-ACT-01, SRP-ACT-02.
- **Views run application startup and window lifecycle.** The service connection, the one-second ticker, the alert window
  and the global shortcuts are started from `.onAppear` and `.task` of two views
  ([`Scenes.swift:23-27`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L23),
  [`MenuBarView.swift:34-41`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L34)). If either view is not on
  screen those jobs do not run. BUG-ACT-01, BUG-ACT-02, SRP-ACT-05.
- **The alert card is the security decision surface and has no tests.** It re-derives the auto-confirmation verdict that
  `AlertCoordinator` also derives, and answers by unmodified letter keys next to a free-text Notes field
  ([`AlertViews.swift:74-77`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L74),
  [`:236-249`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L236)). SRP-ACT-07, BUG-ACT-03.
- **Presentation depends on the whole `AppModel`.** 17 views declare `@Bindable var model: AppModel` and reach 21 times into
  `model.store.settings` alone. A view that needs "bits or bytes" computes the same expression in six places. ISP-ACT-01, CC-ACT-09.
- **Views touch the platform directly.** Icon lookup through `FileManager` and `NSWorkspace` exists three times, pasteboard
  writes six times, and there are an `NSSavePanel`, an `MKLocalSearch`, an `NSEvent` monitor, code-signature loading and the
  history store inside view files. DIP-ACT-02.
- **A Models type depends on a View file.** `MyLocationProvider` calls `MyLocation.current()`, declared in
  `GeoMapView.swift` ([`MyLocationProvider.swift:30`](../../../app/Sources/OpenConnectionKit/Models/MyLocationProvider.swift#L30)).
  DIP-ACT-01.
- **Derived values are recomputed on every `body`.** `MonitorModel.records` aggregates up to 1,000 connections and reads the
  clock, and `MonitorWindowView` reaches it 5 to 6 times per pass. `GeoMapModel.placed` sorts and filters on each access and
  `GeoMapView` reads it about a dozen times. Two views invalidate themselves with dummy reads (`now`, `camera.tick`). CC-ACT-03, CC-ACT-04.
- **Design tokens are barely used.** `Theme` has two colours, one radius, one panel fill and one unused spacing. Views carry
  110 literal paddings, 31 literal corner radii, 8 `Color(red:)` literals and duplicate the verdict colours in
  `Action.tint`. There is no contrast test. CC-ACT-02.
- **Demo data and environment-variable test hooks ship in production.** `Demo`, `DemoHistory` and `DemoData`, plus 7 reads of
  `OPENCONNECTION_*` variables in these views. DIP-ACT-05.
- **Line width is far over the rule.** 239 lines exceed 160 characters in this scope (worst 366), and bodies are written
  as one-line functions with several statements. CC-ACT-01.
- **Real strengths:** exhaustive presentation tables with no `default:` over app enums, accessibility labels on almost every
  control, `DashboardLayout` as a tested pure type, `MenuBarRates` with injectable `now` and a test, and a frozen
  `framed/rect` camera maths pinned by tests. See section 5.

## 2. File inventory

Code lines exclude blanks and comments. Lines over 160 characters were counted with `awk 'length>160'` on the committed file.

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `MonitorView.swift` | 761 (862 total) | `MonitorWindowView`, `Fact`, `ProcessFacts`, `CodeSignatureFacts`, `FilterBar`, `EntityIcon`, `IconCache`, `ActivityStrip`, `ConnectionListRow`, `HiddenRow`, `PaneHeader`, `LogRow`, `TrafficChart`, `DemoHistory` | Monitor window: list tree, chart, log, inspectors, toolbar, first-open policy, icon cache, demo history seeding | `MonitorModel`, `GeoMapModel`, `AppModel`, `CodeSignatureInfo`, `ConnectionHistoryStore`, Charts, AppKit | Split: view groups, chart, inspectors, log, icon, demo out |
| `GeoMapView.swift` | 526 (624) | `MyLocation`, `GeoArc`, `GeoMapView` (+`Camera`, `DockItem`, `Arc`), `GeoPlacesList`, `PlaceSearchSheet`, `HangingPills` | City tables, great-circle maths, camera framing, dock layout, pins, plot, place search | MapKit, `GeoMapModel`, `MyLocationProvider`, `AppSettings` | Split: data and maths out of the view file |
| `DestinationsView.swift` | 351 (394) | `DestinationsView` (+`StatusFilter`, `Row`), `DestinationIconCache`, `DestinationIcon` | Destination table, filters, status polling, export panel, block/allow actions with messages | `DestinationLog`, `RuleStore`, `DestinationStatus`, AppKit panels | Split: table model out |
| `DNSViews.swift` | 252 (265) | `DNSDashboardView`, `DNSLogView`, `DNSLogRow` | DNS charts and cards, log table, allow-rule creation, copy | `DNSDashboardModel`, `RuleStore`, Charts | Mixed: views fine, rule creation out |
| `MenuBarView.swift` | 433 (490) | `MenuBarLabel`, `MenuBarRates`, `PickerChoice`, `MenuBarContent`, `StatusStrip`, `TrafficBar` | Menu bar item, rate maths and rendering, Control Center panel, alert window lifecycle, hotkey registration | `AppModel`, `MonitorModel`, `AlertCoordinator`, `HotKeys`, AppKit | Split: rates, label lifecycle, panel sections |
| `AlertViews.swift` | 428 (467) | `ProcessIcon`, `AlertCardView`, `MinimizedAlertBadge`, `AlertHeading`, `GeneralAlertCard`, `NewNetworkAlertCard`, `AlertWindowView`, `AlertQueueView`, `InfoTab` | Connection alert card, identity panels, other alert kinds, queue section | `AlertCoordinator`, `AlertRuleBuilder`, `ProfileController`, `CodeSignatureInfo` | Mixed: cohesive family, identity panel and shortcuts separable |
| `DashboardView.swift` | 130 (144) | `DashboardView` | Control Center widget tiles, paging, edit mode | `DashboardLayout`, `MonitorModel` | Good, one concept |
| `HotKeyViews.swift` | 55 (64) | `HotKeyRecorder`, `ControlCenterHotKeyRow`, `MonitorHotKeyRow` | Shortcut recorder row | AppKit `NSEvent`, `HotKeyCombo` | Good, small, one duplicated pair |
| `Common.swift` | 61 (67) | `ActionBadge`, `Banner`, `CountBadge`, extensions on `Action`, `OperationMode`, `Direction`, `Transport`, `DestinationKind`, `LifetimeKind` | Presentation tables and small shared views | `PolicyCore`, `tr` | Good, the right place for presentation |
| `Scenes.swift` | 58 (69) | `OpenConnectionScenes`, `AboutCommand`, `Demo` | Window list, app startup, demo seeding | `AppModel`, `PackageUpdater`, `DestinationLog` | Mixed: it is the composition point but also runs startup in a view |
| `Theme.swift` | 147 (173) | `Theme`, `CategoryHeader`, `InfoPanel`, `PillBadge`, `VerdictGlyph`, `TrafficCapsule`, `AllowDenyChip`, `SettingsRow`, `SectionBar`, `glassPanel` | Tokens plus shared components | SwiftUI | Mixed: components are good, the token set is too small |

## 3. Responsibility maps of the major types

### 3.1 `MonitorWindowView` ([`MonitorView.swift:8-563`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L8), 492 code lines, 12 `@State` fields)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Layout of three columns and the centre switch (`Centre` derived from `showLog` and `geo.visible`) | [`:46-97`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L46) | `showInspector`, `showChart` | `MonitorModel.showLog`, `GeoMapModel.visible` |
| First-open policy: force the map once per process | [`:49-50`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L49), [`:86-87`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L86) | static `FirstOpen.done` | writes persisted `showLog` |
| Test and screenshot hooks from the environment | [`:17`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L17), [`:87`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L87), [`:91-94`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L91) | `pendingSelect` | `ProcessInfo` |
| Tree flattening with "N more" limits, expansion and selection | [`:130-153`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L130), [`:75-84`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L75) | `expanded`, `showAll`, `collapsed`, `selection`, `seeded` | `MonitorRow` |
| Chart window maths: zoom by halving, paging back, span text | [`:243-302`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L243) | `zoom`, `pageBack` | `ChartPoint`, `DateComponentsFormatter` |
| Connection log grouped by day | [`:325-374`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L325) | none | `MonitorModel.logEntries` |
| Three inspectors: summary, place, row (with rules and signature sections) | [`:387-562`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L387) | none | `RuleStore`, `CodeSignatureInfo`, `GeoMapModel` |
| Verdict actions and "Show Rules" navigation | [`:225-238`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L225), [`:560`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L560) | none | `VerdictController`, `NotificationCenter`, `NSPasteboard` |

**Verdict.** At least five reasons to change: list behaviour, chart behaviour, inspector content, log content and window
layout. Split by responsibility into a list-state model (flatten, expand, select, limits), a chart-window value type (zoom,
page, span), three inspector views, a log pane and the window shell. The shell then reads one model per pane.

### 3.2 `GeoMapView.swift` ([`GeoMapView.swift:1-624`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L1), 526 code lines)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Time zone and region to city tables, offset fallback | [`:7-55`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L7) | static tables | `MyLocationProvider` (a Models type) |
| Great-circle arcs with antimeridian split | [`:58-88`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L58) | none | MapKit coordinates |
| Which markers are focused, strong, labelled, and the two change keys | [`:145-165`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L145) | none | `GeoMapModel.placed`, `selection` |
| Arc selection (150 thin, up to 40 strong) | [`:166-180`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L166) | none | `GeoArc` |
| Camera framing and zoom | [`:300-373`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L300) | `position`, `zoomedByHand`, `size`, `sized`, `camera`, `flat` | MapKit |
| Hanging pill layout and drawing | [`:209-260`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L209), [`:566-624`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L566) | `Camera` observable | `MapProxy` |
| Map, pins, plot and controls | [`:262-299`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L262), [`:375-491`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L375) | `look`, `searchingPlace` | `GeoMapModel.radius` |
| Place search through Apple Maps | [`:530-563`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L530) | `query`, `results`, `problem` | `MKLocalSearch` |
| Places list | [`:494-527`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L494) | `showAll` | `GeoMapModel` |
| One-time network following | [`:140`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L140), [`:201`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L201) | static `Located.once` | `MyLocationProvider` |

**Verdict.** The file is not one concept. `MyLocation` is data used by a model, `GeoArc` and the framing statics are pure
geometry, `PlaceSearchSheet` is a platform service wrapped in a sheet, and `GeoMapView` is the map. Moving the first three
to their own files (and `MyLocation` into `Models`) needs no behaviour change and makes the geometry a package-testable unit.
The `GeoMapView` type itself (331 code lines) stays one concept once `fit()` and the dock maths are values that return
a rect and positions.

### 3.3 `MenuBarLabel` and `MenuBarContent` ([`MenuBarView.swift:6-52`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L6), [`:106-458`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L106), 317 code lines for the panel)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Menu bar symbol choice and flash policy | [`:13-19`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L13) | none | `AppSettings.ControlCenter`, `AlertCoordinator` |
| Alert window open and close as alerts come and go | [`:34-41`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L34) | none | `openWindow`, `dismissWindow` |
| Window opener registration and hotkey registration | [`:37-41`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L37) | none | `AppModel.windowOpener`, `applyHotKeys` |
| Rate maths, log levels and the rendered menu bar image | [`:55-88`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L55) | none | `ImageRenderer`, `NSScreen` |
| Control Center pages: home, mode picker, profile picker | [`:117-153`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L117), [`:424-454`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L424) | `page` | `OperationMode`, `ProfileController` |
| Quick controls and tiles | [`:165-257`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L165) | none | `BuiltInBlocklists`, `RuleStore` |
| Activity chart and top applications | [`:263-338`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L263) | none | `MonitorModel.recent`, `IconCache` |
| Temporary verdicts and recently denied | [`:342-402`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L342) | `now`, `editingWidgets` | `VerdictController` |
| Footer and window navigation | [`:406-422`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L406) | none | `openWindow`, `NSApplication` |

**Verdict.** The panel reads as one screen, so its sections (activity, temporary verdicts, recently denied, footer) are
views of their own, not one 317-line type. `MenuBarLabel` is the real problem: it is the only owner of two lifecycle
jobs (alert window, shortcuts), see BUG-ACT-01.

### 3.4 `DestinationsView` ([`DestinationsView.swift:7-373`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L7), 329 code lines, 12 `@State` fields)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Row building, filtering, search and sort keys | [`:11-30`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L11), [`:50-68`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L50) | `search`, `statusFilter`, `programFilter`, `countryFilter`, `sortOrder` | `DestinationLog`, `DestinationStatus` |
| Status evaluation scheduling (10 s sleep loop, detached task) | [`:70-79`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L70), [`:130-135`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L130) | `statuses`, `statusesReady` | `RuleStore.configuration` |
| Header text and place formatting | [`:83-104`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L83) | none | `Locale` |
| Table, empty state, inspector, context menu | [`:178-237`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L178), [`:290-372`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L290) | `selection`, `showInspector` | `InfoPanel`, `RuleFactsGrid` |
| Export through `NSSavePanel` and Finder reveal | [`:249-259`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L249) | `notice`, `error` | `AppKit`, `DestinationLog.export` |
| Block and allow actions with their result sentences | [`:263-283`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L263) | `notice`, `error` | `RuleStore`, `Simulation` |
| Icon lookup cache | [`:376-394`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L376) | static `cache` | `FileManager`, `NSWorkspace` |

**Verdict.** Filtering, status scheduling and the actions form a screen model that can be tested without SwiftUI. The
view then renders rows and forwards intents. The model already exists in part (`DestinationLog`, `DestinationActions`),
which makes this a small move.

### 3.5 `AlertCardView` ([`AlertViews.swift:31-304`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L31))

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Warnings text from request fields | [`:42-49`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L42) | none | `AlertRequest` |
| Auto-confirmation verdict word and countdown | [`:74-91`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L74) | none | `AlertCoordinator`, `AppSettings.Alert` |
| Header, origin and details tabs | [`:95-178`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L95) | `tab` | `CodeSignatureInfo`, VirusTotal lookup |
| Reply panel: lifetime, profile scope, tokens, buttons | [`:182-234`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L182) | `showDetails` | `AlertRuleBuilder`, `AlertCoordinator.choice` |
| Keyboard shortcut table (9 invisible buttons) | [`:236-249`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L236) | none | `AlertCoordinator.keyboardConfirm` |
| Identity-change panels (service and local) | [`:254-303`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L254) | `confirmDisableIdentity` | `IdentityChange`, `IdentityText` |

**Verdict.** The decisions (what a click does, what a timeout does, what a key does) belong to `AlertCoordinator`, which is
tested ([`AlertCoordinatorTests.swift`](../../../app/Tests/OpenConnectionKitTests/AlertCoordinatorTests.swift),
[`SpecAlertTests.swift`](../../../app/Tests/OpenConnectionKitTests/SpecAlertTests.swift)). The card should render the
coordinator's answers and send intents. The two places where it decides for itself are findings below.

## 4. Findings

### 4.1 Single responsibility

#### SRP-ACT-01 `MonitorWindowView` owns list state, chart maths, three inspectors, the log and a first-open policy
- **Severity:** Medium
- **Rules:** FR-02, FR-03, FR-08, FR-41
- **Where:** [`MonitorView.swift:8-563`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L8), `rowInspector` [`:484-541`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L484), `body` [`:52-97`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L52)
- **Evidence:** 492 code lines in one type, 12 `@State` fields, `rowInspector` is 57 lines and nests to depth 8. The chart
  zoom rule is inline arithmetic in button closures:
  ```swift
  if zoom > 0 { zoom -= 1; pageBack = min(pageBack, max(0, all.count - min(all.count, max(Self.minWindow, all.count >> zoom)))) }
  else if let longer { monitor.range = longer }
  ```
- **Why it matters:** the monitor is where the owner reviews what the firewall did. Every change to the tree, the chart or an
  inspector edits this one type and none of its rules can be tested without SwiftUI (TST-ACT-01).
- **Fix direction:** a list-state model (flatten, expand, limits, selection), a chart-window value type (`zoom`, `pageBack`,
  `visible(of:)`, `span`), one view per inspector, one log pane view and a thin window shell.

#### SRP-ACT-02 `MonitorView.swift` is not one concept: 14 types, an icon cache and a demo seeder
- **Severity:** Medium
- **Rules:** FR-11, FR-36
- **Where:** [`MonitorView.swift:566-862`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L566), `IconCache` [`:668-679`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L668), `DemoHistory` [`:839-862`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L839)
- **Evidence:** the file declares `Fact`, `ProcessFacts`, `CodeSignatureFacts`, `FilterBar`, `EntityIcon`, `IconCache`,
  `ActivityStrip`, `ConnectionListRow`, `HiddenRow`, `PaneHeader`, `LogRow`, `TrafficChart` and `DemoHistory`. `Fact` is used by
  `AlertViews.swift` through `CodeSignatureFacts`, `IconCache` by `MenuBarView.swift`.
- **Why it matters:** shared components hide inside the monitor's file, so the menu bar and the alert both depend on the
  monitor file to compile, and the seeder that opens a real `ConnectionHistoryStore` sits next to row views.
- **Fix direction:** one file per concept (row views, chart, signature facts, icon source). `DemoHistory` leaves the
  production target (DIP-ACT-05).

#### SRP-ACT-03 `GeoMapView.swift` mixes data tables, geometry, a platform search and the view
- **Severity:** Medium
- **Rules:** FR-11, FR-32, FR-34
- **Where:** `MyLocation` [`GeoMapView.swift:7-55`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L7), `GeoArc` [`:58-84`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L58), `PlaceSearchSheet` [`:530-563`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L530)
- **Evidence:** 526 code lines, 7 types. `MyLocation.zones` is a 50-entry city table and `regions` a 40-entry table at lines 22 to
  54. `GeoMapView.fit()` ([`:322-343`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L322)) chooses marker sets, minimum
  distances in metres (5,000 or 40,000) and animation timing inside the view.
- **Why it matters:** the data and the maths change for different reasons than the drawing. The framing rules are testable
  only because two of them happen to be `static`, and `fit()` itself is not.
- **Fix direction:** `MyLocation` and its tables move to `Models` beside `MyLocationProvider`. `GeoArc` and the framing
  functions become a `MapFraming` value in their own file. `PlaceSearchSheet` takes a place-search port.

#### SRP-ACT-04 `MenuBarContent` is one 317-line type for six panel sections
- **Severity:** Low
- **Rules:** FR-02, FR-41
- **Where:** [`MenuBarView.swift:106-458`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L106)
- **Evidence:** `activityCard`, `temporaryVerdicts`, `recentlyDenied`, `quickControls`, `footer` and `picker` are computed
  properties of the same struct. `chart` is a `@ViewBuilder` property of 36 lines that mixes a rate label, peak maths and a
  slot loop ([`:299-334`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L299)).
- **Why it matters:** each section changes on its own schedule (a new tile, a new list) but they conflict in one file.
- **Fix direction:** a view per section, named for what it shows, each taking only what it reads.

#### SRP-ACT-05 Views run application startup and window lifecycle
- **Severity:** High
- **Rules:** FR-01, FR-08, FR-30
- **Where:** [`Scenes.swift:23-27`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L23), [`MenuBarView.swift:34-41`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L34)
- **Evidence:** the main window's `.onAppear` is one line holding seven statements:
  ```swift
  MainWindowView(model: model, start: start).onAppear { model.startBackgroundTasks(); model.connectToInstalledService();
      if ServiceConnection.signingTeam() == nil { model.installBuiltInBlocklistsOnce() }; Task {
          await model.activation.refreshFromSystem()
  ```
  `MenuBarLabel.task` sets `model.windowOpener`, calls `model.applyHotKeys()` and opens the alert window, and its
  `.onChange` closes and opens that window as alerts come and go.
- **Why it matters:** the firewall's service connection, its one-second ticker, its alert window and its shortcuts depend on
  two views being instantiated. That is the cause of BUG-ACT-01 and BUG-ACT-02 and it makes the start sequence untestable.
- **Fix direction:** an `AppLifecycle` object built by the composition root starts the service connection, the ticker and the
  shortcuts at launch, and exposes `windowOpener` through the environment. A small `AlertWindowController` opens and closes
  the alert window from `alerts.nextKind`, owned outside any view.
- **Status:** wave 6 part A. The delegate builds the graph and `AppGraph.launch` runs `AppLifecycle`. The scene hands over its window actions; the main window and the menu bar label only repeat that attach.

#### SRP-ACT-06 `DestinationsView` owns filtering, status scheduling, export and action composition
- **Severity:** Medium
- **Rules:** FR-02, FR-03, FR-08, FR-37
- **Where:** [`DestinationsView.swift:7-373`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L7)
- **Evidence:** 329 code lines, 12 `@State` fields. `visible(_:)` ([`:51-66`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L51)) is
  the filter and search rule, private to the view. `run(_:_:)` ([`:263-266`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L263)) turns
  any thrown error into `String(describing: error)`.
- **Why it matters:** "what counts as blocked, allowed or never decided" and "which rows a filter keeps" are policy the owner
  will want to pin with tests. They cannot be reached.
- **Fix direction:** a `DestinationsScreenModel` with the filter, rows, statuses and intents (`blockEverywhere`, `allow`,
  `export`). The view renders rows and presents its error value.

#### SRP-ACT-07 `AlertCardView` re-derives what an automatic answer will be
- **Severity:** Medium
- **Rules:** FR-04, FR-03
- **Where:** [`AlertViews.swift:74-77`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L74), [`AlertCoordinator.swift:512`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L512)
- **Evidence:**
  ```swift
  // AlertViews.swift:75
  let a = request.signatureIssue != nil ? TimeoutAction.deny : model.store.settings.alert.timeoutAction
  // AlertCoordinator.swift:512
  let action: TimeoutAction = request.signatureIssue != nil ? .deny : settings().timeoutAction
  ```
- **Why it matters:** the sentence "Automatically denied in 12 seconds" can drift from what the coordinator then does. For a
  firewall, a promised deny that becomes an allow is the worst case of a duplicated rule.
- **Fix direction:** `AlertCoordinator` exposes `automaticAction(for:)` and the card renders its answer.

#### SRP-ACT-08 `DNSDashboardView` builds and stores an allow rule
- **Severity:** Low
- **Rules:** FR-03, FR-04, FR-08
- **Where:** [`DNSViews.swift:89-92`](../../../app/Sources/OpenConnectionKit/Views/DNSViews.swift#L89)
- **Evidence:** `Rule(id: UUID().uuidString, action: .allow, destination: Destination(.host, name))` with `approved: true`,
  and a notes string, written from the view.
- **Why it matters:** `VerdictController`, `DestinationActions` and `AlertRuleBuilder` already create rules. A fourth place
  that decides rule shape and approval is a second implementation of "allow this name".
- **Fix direction:** `DestinationActions.allowEverywhere(name:)` (or the existing allow path) and the view calls it.

#### SRP-ACT-09 The monitor's centre pane is two booleans with four writers
- **Severity:** Medium
- **Rules:** FR-05
- **Where:** [`MonitorView.swift:47-48`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L47), writers at [`:86-87`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L86), [`:119`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L119), [`:121`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L121)
- **Evidence:** `private var centre: Centre { monitor.geo.visible ? .map : monitor.showLog ? .log : .none }` and four sites
  that set `showLog` and `geo.visible` together so that they do not both hold.
- **Why it matters:** two flags describe one three-state choice (map, log, neither). The invalid state (both true) is
  resolved by precedence in a getter, and each writer must remember to clear the other.
- **Fix direction:** a `MonitorCentre` enum in the monitor model with `show(_:)`, persisted as one value.

### 4.2 Open/closed

#### OCP-ACT-01 Mode styling is a ternary chain over an app enum
- **Severity:** Low
- **Rules:** FR-13, FR-14
- **Where:** [`MenuBarView.swift:135-136`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L135)
- **Evidence:** `mode == .interactive ? "bell.fill" : mode == .silentAllow ? "checkmark" : "hand.raised.fill"` and the same shape for the tint.
- **Why it matters:** a fourth `OperationMode` compiles and shows the deny symbol and colour. `Common.swift` already has the
  exhaustive pattern for `Action` and `OperationMode.detail`.
- **Fix direction:** `OperationMode.symbol` and `.tint` in `Common.swift` as exhaustive switches.

#### OCP-ACT-02 One `default:` over an app enum and one hand-written all-cases list
- **Severity:** Low
- **Rules:** FR-13, FR-14
- **Where:** [`DestinationsView.swift:29`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L29), [`Common.swift:65-67`](../../../app/Sources/OpenConnectionKit/Views/Common.swift#L65)
- **Evidence:** `switch status?.kind { case .blocked?: 0; case .allowed?: 1; default: 2 }` and
  `static let editable: [DestinationKind] = [.any, .host, .domain, .ip, .cidr, .localNetwork, .multicast, .broadcast, .bonjour]`,
  which lists every case of `DestinationKind` ([`Model.swift:7`](../../../policy-core/Sources/PolicyCore/Model.swift#L7)).
- **Why it matters:** a new `DestinationStatus.Kind` sorts last without a compile error, and a new `DestinationKind` is
  missing from the rule editor's picker.
- **Fix direction:** name each status case, and make `DestinationKind` `CaseIterable` (or keep one declared list).

#### OCP-ACT-03 The alert's shortcuts are nine hand-written buttons, not a table
- **Severity:** Low
- **Rules:** FR-14
- **Where:** [`AlertViews.swift:236-249`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L236)
- **Evidence:** nine `Button("")` lines, each pairing a key with one coordinator mutation. The help text at
  [`:229-230`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L229) repeats two of them ("Deny (Esc)", "Allow (Return)").
- **Why it matters:** the key map, its help text and any documentation of it are three copies.
- **Fix direction:** an `AlertShortcut` table (key, modifiers, intent) iterated by the view and by the help text.

### 4.3 Liskov substitution

None found. These files declare no protocols and conform to none apart from `View`, `Scene` and `Commands`. Checked by
reading every type declaration in the 11 files.

### 4.4 Interface segregation

#### ISP-ACT-01 17 views take the whole `AppModel` and reach through it
- **Severity:** Medium
- **Rules:** FR-25, FR-26
- **Where:** `@Bindable var model: AppModel` in `MonitorWindowView`, `GeoMapView`, `GeoPlacesList`, `DestinationsView`,
  `DNSDashboardView`, `DNSLogView`, `MenuBarLabel`, `MenuBarContent`, `AlertCardView`, `MinimizedAlertBadge`, `GeneralAlertCard`,
  `NewNetworkAlertCard`, `AlertWindowView`, `AlertQueueView`, `DashboardView`, `ControlCenterHotKeyRow`, `MonitorHotKeyRow`.
- **Evidence:** member chains in these files: `model.store.settings` 21 times, `model.alerts.pending` 8, `model.monitor.here` 7,
  `model.windowOpener` 6, `model.filterEnabled` 6, `model.operationMode` 6. `GeoMapView` reads
  `model.monitor.geo`, `model.monitor.here.fix` and `model.store.settings.controlCenter.rateUnit` through the root.
- **Why it matters:** `GeoMapView` needs a marker model, a location fix and a unit flag. It can see rules, alerts and the
  service. Any test of it needs a whole `AppModel`.
- **Fix direction:** screens receive their model (`MonitorModel`, `DestinationsScreenModel`) or a capability value
  (`WindowOpener`, `RateUnit`) from the environment.

#### ISP-ACT-02 Navigation to rules is a notification with a string payload
- **Severity:** Medium
- **Rules:** FR-26, FR-07
- **Where:** posts at [`MonitorView.swift:229`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L229), [`:560`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L560), [`MenuBarView.swift:293`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L293), [`:398`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L398), [`AlertViews.swift:107`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L107). The only receiver is [`MainWindowView.swift:113`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L113).
- **Evidence:** `NotificationCenter.default.post(name: .openConnectionShowRules, object: row.title)` followed by
  `openWindow(id: "main")`. The model already has `navigation = NavigationRequest(target: .rules(...))` and
  `ruleSearchRequest`, which `DashboardView.swift:98` uses.
- **Why it matters:** two navigation mechanisms exist for one intent, and the notification one drops the request when the
  main window is closed (BUG-ACT-04).
- **Fix direction:** one `NavigationRequest` case carrying the search text, written to the model before the window opens.
  Views receive an action value, not a notification name.

### 4.5 Dependency inversion

#### DIP-ACT-01 A Models type depends on a type declared in a View file
- **Severity:** Medium
- **Rules:** FR-34, FR-32
- **Where:** [`MyLocationProvider.swift:30`](../../../app/Sources/OpenConnectionKit/Models/MyLocationProvider.swift#L30), [`:47`](../../../app/Sources/OpenConnectionKit/Models/MyLocationProvider.swift#L47), declaration [`GeoMapView.swift:7-20`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L7)
- **Evidence:** `let zone = MyLocation.current()` in the provider, while `MyLocation` and its 90 table entries live in the map view's file.
  `MyLocation.title` also builds user text with `tr(...)` at [`:12`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L12).
- **Why it matters:** the direction should be views depend on models. Here, deleting or moving the map file breaks the
  model. The module has no compiler boundary between the two, so only review catches it.
- **Fix direction:** move `MyLocation` (data and lookup, no `title`) to `Models`, keep `title` as a view-side extension.

#### DIP-ACT-02 View files call platform APIs directly
- **Severity:** Medium
- **Rules:** FR-08, FR-32
- **Where:** icon lookup [`MonitorView.swift:668-679`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L668), [`DestinationsView.swift:376-386`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L376), [`AlertViews.swift:8-26`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L8). Save panel [`DestinationsView.swift:252`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L252). Maps search [`GeoMapView.swift:554-555`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L554). Key monitor [`HotKeyViews.swift:34-41`](../../../app/Sources/OpenConnectionKit/Views/HotKeyViews.swift#L34). Signature loading [`MonitorView.swift:590`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L590), [`:607`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L607), [`AlertViews.swift:157`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L157). History store [`MonitorView.swift:843`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L843).
- **Evidence:** `FileManager` appears in `MonitorView.swift` and `DestinationsView.swift`, `NSWorkspace` in 3 files, pasteboard
  writes at 6 sites (`MonitorView.swift:230`, `:340`, `MenuBarView.swift:456`, `AlertViews.swift:104`, `DestinationsView.swift:286`, `DNSViews.swift:259`).
  `Task.detached` runs `DestinationStatus.evaluate` from the view ([`DestinationsView.swift:77`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L77)).
- **Why it matters:** the same lookup is written three times with two behaviours (a cache in two, none in `ProcessIcon`), and
  none can be faked in a test.
- **Fix direction:** an `AppIconSource`, a `Pasteboard`, a `PlaceSearch` and a `FileExporter` port in `Models`, live
  implementations in one platform file, injected through the environment.

#### DIP-ACT-03 The composition point builds concrete adapters and runs in a scene initialiser with global side effects
- **Severity:** Medium
- **Rules:** FR-30, FR-31
- **Where:** [`Scenes.swift:10-19`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L10), static state at [`MonitorView.swift:50`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L50), [`:669`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L669), [`DestinationsView.swift:377`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L377), [`GeoMapView.swift:140`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L140)
- **Evidence:** `AppModel(persistence: AppModel.defaultPersistence(), updater: PackageUpdater.make(), destinationLogURL: DestinationLog.defaultURL)`,
  `RegistrableDomain.loadBundledIfAvailable()` (a static load) and four static mutable members: `FirstOpen.done`, two icon
  caches and `Located.once`.
- **Why it matters:** `OpenConnectionScenes` is the right place for the graph, which is good, but it also reads environment
  variables, loads global tables and starts work (SRP-ACT-05). Static flags make "first open" and "located once" survive
  across tests and windows.
- **Fix direction:** a `AppGraph.live()` function for the adapters, one `AppLifecycle`, and per-instance state for the
  flags and caches.

#### DIP-ACT-04 Wall time is read in view code and its default arguments
- **Severity:** Low
- **Rules:** FR-33
- **Where:** [`MenuBarView.swift:58`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L58), [`:111`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L111), [`MonitorView.swift:844`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L844)
- **Evidence:** `static func current(_ points: [ChartPoint], now: Date = Date())` and `@State private var now = Date()`. The
  other time reads already use `model.store.now`, so the model has a clock and the views bypass it twice.
- **Why it matters:** `MenuBarRatesTests` passes `now` explicitly, which is good, but production callers
  ([`:24`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L24), [`:49`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L49),
  [`:303`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L303)) rely on the default.
- **Fix direction:** remove the default value and pass `model.store.now`.

#### DIP-ACT-05 Demo data and environment-variable test hooks ship in production
- **Severity:** Medium
- **Rules:** FR-36
- **Where:** `Demo` [`Scenes.swift:58-68`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L58), `DemoHistory` [`MonitorView.swift:839-862`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L839), `DemoData` ([`DemoData.swift`](../../../app/Sources/OpenConnectionKit/Models/DemoData.swift)), environment reads at [`Scenes.swift:12`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L12), [`:18`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L18), [`:26-27`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L26), [`MonitorView.swift:17`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L17), [`:87`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L87), [`GeoMapView.swift:110`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L110)
- **Evidence:** `OPENCONNECTION_DEMO`, `OPENCONNECTION_ACTIVATE` (activates system extensions), `OPENCONNECTION_START_SECTION`,
  `OPENCONNECTION_SETTINGS_PANE`, `OPENCONNECTION_MONITOR_SELECT`, `OPENCONNECTION_SHOW_MAP`, `OPENCONNECTION_MAP_STYLE`.
  The monitor even shows a "Show Demonstration History" button in its empty state ([`MonitorView.swift:165`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L165)).
- **Why it matters:** a user-visible button fills the firewall's monitor with invented connections, and one variable can
  activate system extensions. Test hooks belong in a debug composition, not in the shipped scene code.
- **Fix direction:** a fake composition in the test or screenshot target. The empty state offers no demo button in release.

### 4.6 Clean code

#### CC-ACT-01 239 lines over the 160-character limit, written as dense one-line functions
- **Severity:** Medium
- **Rules:** FR-41
- **Where:** lines over 160 characters per file: `MonitorView` 49 (longest 361), `GeoMapView` 51 (250), `AlertViews` 46 (361), `MenuBarView` 30 (306), `DNSViews` 23 (338), `DestinationsView` 22 (366), `DashboardView` 8 (215), `HotKeyViews` 5 (231), `Scenes` 3 (232), `Common` 2 (172), `Theme` 0 (longest 159). Over 120 characters: 634.
- **Evidence:** the worst: [`AlertViews.swift:269`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L269) (361),
  [`MonitorView.swift:852`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L852) (361, a `ConnectionDescriptor` built on one line),
  [`DestinationsView.swift:231`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L231) (366). `DestinationsView.swift:330`
  holds a four-statement `if` and `Scenes.swift:23-27` has seven statements on one line.
- **Why it matters:** review cannot read a decision (such as which rule to apply) that sits at column 300.
- **Fix direction:** let the formatter wrap, and give a named view or function to anything with a name of its own.

#### CC-ACT-02 Design tokens are too small to be used, and views bypass them
- **Severity:** Medium
- **Rules:** FR-44, FR-04
- **Where:** [`Theme.swift:6-21`](../../../app/Sources/OpenConnectionKit/Views/Theme.swift#L6), duplicates at [`Common.swift:7`](../../../app/Sources/OpenConnectionKit/Views/Common.swift#L7), [`MenuBarView.swift:65`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L65), [`GeoMapView.swift:143`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L143)
- **Evidence:** `Theme` holds `allow`, `deny`, `ask`, `sent`, `received`, `cardCorner`, `panelBackground` and `rowSpacing`
  (never used: 0 references). Counts in the other ten files: 110 padding modifiers with number literals, 31 `cornerRadius: N` literals
  against 17 uses of `Theme.cardCorner`, 8 `Color(red:)` or `Color(white:)` literals, 19 `.font(.system(size:))` calls.
  `Action.tint` repeats `.green`, `.red`, `.orange` instead of `Theme.allow`, `.deny`, `.ask`. `MenuBarRates.sent` and
  `.received` are second purple and blue values. The map is forced to dark with `.environment(\.colorScheme, .dark)`
  ([`GeoMapView.swift:195`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L195)).
- **Why it matters:** verdict colours decide how a block or an allow reads. They exist in at least three places, and no
  contrast test checks any of them against the glass and material backgrounds.
- **Fix direction:** grow `Theme` into spacing, radius, font and colour tokens with one verdict palette, point `Action.tint`
  at it, and add a contrast test for each colour token.

#### CC-ACT-03 Derived values are recomputed many times per `body`
- **Severity:** Medium
- **Rules:** FR-06, FR-09
- **Where:** `MonitorWindowView` [`MonitorView.swift:53`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L53), [`:312`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L312), [`:326`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L326), [`:388`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L388), [`:393`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L393), [`:485`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L485). `GeoMapView` [`:145-165`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L145), [`:177-180`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L177). `DestinationsView` [`:71-74`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L71). `MenuBarLabel` [`:24-25`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L24).
- **Evidence:** `MonitorModel.records` ([`MonitorModel.swift:286-292`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L286)) runs
  `MonitorAggregator.visible` over up to 1,000 connections with the current search text and reads `clock()`. `rows`, `totals`,
  `records(for:)`, `logEntries` and `privateRelayCount` each call it again, so one pass of the monitor body calls it 5 to 6 times.
  `GeoMapModel.placed` maps, filters and sorts `markers` on every access
  ([`Geo.swift:40-56`](../../../app/Sources/OpenConnectionKit/Models/Geo.swift#L40)) and `GeoMapView` reads it in `highlightedMarkers`, `selectedMarkers`,
  `focus`, `strongTargets`, `arcs`, `placesKey` and `mapContent`. `arcs` also recomputes up to 190 great-circle curves.
  `DestinationsView.token` builds a string over all groups. `MenuBarRates.image` renders an `NSImage` through `ImageRenderer` in the label body.
- **Why it matters:** the menu bar label and the monitor update every few seconds on a busy Mac, so the work is repeated at
  the app's constant cost. The clock read inside the getter also makes `body` non-deterministic.
- **Fix direction:** the models publish a projection (`MonitorSnapshot` with records, rows and totals) when their inputs or
  the injected clock tick change, and the views read it once. The rendered menu bar image is cached by its inputs.

#### CC-ACT-04 Two views invalidate themselves with dummy reads
- **Severity:** Low
- **Rules:** FR-06, FR-39
- **Where:** [`MenuBarView.swift:111`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L111), [`:132`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L132), [`GeoMapView.swift:580`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L580)
- **Evidence:** `@State private var now = Date()` is written every second by `Timer.publish(every: 1...)` and never read.
  The countdown text reads `model.store.now`, which is `clock()` ([`RuleStore.swift:168`](../../../app/Sources/OpenConnectionKit/Models/RuleStore.swift#L168)),
  so the state only forces a redraw. `HangingPills` has `let _ = camera.tick`.
- **Why it matters:** correctness of the temporary-verdict countdown depends on a hidden tick that nothing documents.
- **Fix direction:** `TimelineView(.periodic(...))` around the countdown, and an explicit observed camera value.

#### CC-ACT-05 A sleep loop drives status refresh
- **Severity:** Medium
- **Rules:** FR-39, FR-38
- **Where:** [`DestinationsView.swift:130-135`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L130)
- **Evidence:**
  ```swift
  .task(id: token) {
      while !Task.isCancelled {
          await refreshStatuses()
          try? await Task.sleep(for: .seconds(10))
      }
  }
  ```
- **Why it matters:** the loop re-evaluates every record against the rules every 10 seconds for as long as the view is
  visible, plus on every token change. `run(_:_:)` also starts an unowned `Task { await refreshStatuses() }`
  ([`:264`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L264)).
- **Fix direction:** the screen model recomputes statuses when its inputs (rules, records) change, with one owned task.

#### CC-ACT-06 Debug text reaches the user
- **Severity:** Medium
- **Rules:** FR-37
- **Where:** [`DestinationsView.swift:257`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L257), [`:265`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L265), [`DNSViews.swift:91`](../../../app/Sources/OpenConnectionKit/Views/DNSViews.swift#L91), [`AlertViews.swift:377`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L377), [`:391`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L391), [`HotKeyViews.swift:27`](../../../app/Sources/OpenConnectionKit/Views/HotKeyViews.swift#L27), [`MonitorView.swift:860`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L860)
- **Evidence:** `catch { self.error = String(describing: error) }` at 5 sites, and
  `model.notice = "Demonstration history failed: \(error)"` at the sixth.
- **Why it matters:** a failed rule write shows a Swift error dump ("invalid(...)") in an alert. There is no typed error
  and no presenter.
- **Fix direction:** one `ErrorPresenter` turns `StoreError` and friends into sentences and logs the detail.

#### CC-ACT-07 Logic compares display text, and user text is built by concatenation
- **Severity:** Medium
- **Rules:** FR-46, FR-10
- **Where:** [`MonitorView.swift:170`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L170), [`:183`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L183), [`:405-408`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L405), [`AlertViews.swift:42-49`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L42), [`:431`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L431), [`DNSViews.swift:119-130`](../../../app/Sources/OpenConnectionKit/Views/DNSViews.swift#L119)
- **Evidence:** `if !monitor.status.hasPrefix("Statistics from the policy service")` decides whether to show a status line
  by comparing an English sentence. Counts are built as `"\(t.denied) " + tr("denied")` and
  `"\(n) " + tr(n == 1 ? "pending connection" : "pending connections")`. Chart series names `"Average"`, `"Slowest"`,
  `"Succeeded"` and `"Failed"` are both the data keys and the legend text, and are not localised. Warning sentences are
  interpolated into a `String` and then passed through `tr`, which cannot find them in a catalogue.
- **Why it matters:** a rewording of the status text changes the monitor's behaviour. Plural and word order break in
  other languages.
- **Fix direction:** `MonitorModel.status` becomes an enum with a presenter, counts use pluralised catalogue entries, and
  chart series are typed values with display names.

#### CC-ACT-08 Magic numbers in logic
- **Severity:** Medium
- **Rules:** FR-43
- **Where:** see list
- **Evidence:**
  - flash after a denial: `< 10` seconds ([`MenuBarView.swift:19`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L19))
  - list limits `childLimit = 4`, `topLimit = 200`, `minWindow = 6` and `rows.count <= 40` ([`MonitorView.swift:25`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L25), [`:83`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L83))
  - `span > 36 * 3600` for the chart's axis format ([`MonitorView.swift:831`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L831))
  - status refresh every 10 seconds ([`DestinationsView.swift:133`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L133))
  - framing: nine tenths of the bytes, at most eight places, 5,000 and 40,000 metres, 150 thin arcs, 40 strong arcs ([`GeoMapView.swift:310-343`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L310), [`:177`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L177))
  - a width estimate for localised pill text: `title.count * 8.2 + count * 7 + 40 or 58` ([`GeoMapView.swift:255-257`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L255))
  - menu bar level range 100 B/s to 10 MB/s ([`MenuBarView.swift:66-70`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L66)) and a loop bound `0..<6` that repeats `cells: Int = 6` ([`:86`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L86))
  - the text "response time of 200ms" for the secondary resolver ([`DNSViews.swift:151`](../../../app/Sources/OpenConnectionKit/Views/DNSViews.swift#L151)), which restates the resolver's threshold
  - key codes 53, 51 and 117 in the recorder ([`HotKeyViews.swift:35-36`](../../../app/Sources/OpenConnectionKit/Views/HotKeyViews.swift#L35))
- **Why it matters:** the pill width estimate clips a long German or French title, and the "200ms" sentence silently goes
  wrong when the resolver's threshold changes.
- **Fix direction:** named constants on `MonitorTuning`, `MapTuning` and `MenuBarTuning` policy types. Measure the pill
  with `ViewThatFits` or a preference key. The 200 ms text reads the resolver's own constant.

#### CC-ACT-09 One behaviour written several times
- **Severity:** Medium
- **Rules:** FR-04
- **Where:** see list
- **Evidence:**
  - Icon for an executable: `IconCache` ([`MonitorView.swift:668`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L668)), `DestinationIconCache` ([`DestinationsView.swift:376`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L376)) and `ProcessIcon` ([`AlertViews.swift:8`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L8)), the first two byte-for-byte equal. `RuleProcessIcon` in `RuleEditorView.swift` is a fourth.
  - "Show Rules" post and open: 5 sites (ISP-ACT-02).
  - Copy to pasteboard: 6 sites (DIP-ACT-02).
  - `model.store.settings.controlCenter.rateUnit == .bits`: [`MonitorView.swift:24`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L24), [`GeoMapView.swift:102`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L102), [`:521`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L521), [`MenuBarView.swift:25`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L25), [`:115`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L115), [`DashboardView.swift:10`](../../../app/Sources/OpenConnectionKit/Views/DashboardView.swift#L10).
  - The Allow and Deny duration menus: [`MonitorView.swift:226-227`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L226) and [`:558-559`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L558).
  - The selectable radio row: [`AlertViews.swift:206-213`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L206) and [`:396-406`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L396).
  - The accent capsule chip: [`MonitorView.swift:187`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L187) and [`:198`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L198).
  - `ControlCenterHotKeyRow` and `MonitorHotKeyRow` ([`HotKeyViews.swift:49-64`](../../../app/Sources/OpenConnectionKit/Views/HotKeyViews.swift#L49)) differ only by action and key path.
  - Widget row packing: `DashboardView.rows` ([`DashboardView.swift:51-59`](../../../app/Sources/OpenConnectionKit/Views/DashboardView.swift#L51)) repeats the "large fills a row, small ones pair" rule of `DashboardLayout.pages`, which has tests.
- **Why it matters:** the two icon caches differ from the third in behaviour (cache or none), and a rule change in
  `DashboardLayout` leaves the view's own packing behind.
- **Fix direction:** one `AppIconView`, one `RuleNavigation` action, one `Pasteboard` port, a `RateUnit` environment value, and
  `DashboardLayout.rows` beside `pages`.

#### CC-ACT-10 Dead, stale and placeholder code
- **Severity:** Low
- **Rules:** FR-47
- **Where:** [`GeoMapView.swift:366`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L366), [`Theme.swift:15`](../../../app/Sources/OpenConnectionKit/Views/Theme.swift#L15), [`AlertViews.swift:36`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L36), [`:61`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L61), [`:298`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L298), [`DashboardView.swift:136-138`](../../../app/Sources/OpenConnectionKit/Views/DashboardView.swift#L136)
- **Evidence:** `GeoMapView.region(fitting:)` has no caller (`grep` finds only the declaration). `Theme.rowSpacing` has no
  reference. `@State private var notes` in `AlertCardView` is set to `""` on appear and never read (the notes field binds to
  `alerts.choice.notes`). `Button("Accept Modification") {}.disabled(true)` is a permanent no-op. The `dnsLookups` widget
  shows "Not available" (BUG-ACT-07).
- **Why it matters:** each is a place where a reader looks for behaviour that is not there.
- **Fix direction:** delete the first four, finish or remove the widget. Done by 30 December 2026.

#### CC-ACT-11 Comments narrate fixed bugs in the past tense
- **Severity:** Low
- **Rules:** FR-45
- **Where:** [`MonitorView.swift:220`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L220), [`GeoMapView.swift:121`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L121), [`:340`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L340), [`:407`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L407), [`Theme.swift:50-51`](../../../app/Sources/OpenConnectionKit/Views/Theme.swift#L50), [`Scenes.swift:38`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L38)
- **Evidence:** "animated rows were drawn on top of each other", "(which made pinching and scrolling stutter)", "(a region was
  clipped at the sides)", "(with a server next door it was hidden under the pin)", "became the whole window's minimum height".
- **Why it matters:** these explain a bug that no longer exists, in place of the rule that is in force.
- **Fix direction:** keep the rule in the present tense and name the regression test that pins it.

#### CC-ACT-12 Function size, nesting and parameter count
- **Severity:** Low
- **Rules:** FR-41
- **Where:** see appendix. Functions over 40 code lines: `rowInspector` 57, `DNSLogView.body` 51, `replyPanel` 48, `MonitorWindowView.body` 41. Brace depth peaks at 9 in `MonitorView.swift` (near [`:341`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L341)) and `MenuBarView.swift` (near [`:441`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L441)), 8 in `AlertViews.swift`, counting the type's own brace.
- **Evidence:** `ConnectionListRow` takes 8 values (`row`, `depth`, `expanded`, `peak`, `bits`, `onMap`, `toggle`, `verdict`),
  `DockItem` 9 and `ActivityStrip` 6. Body sections with a name of their own (the table columns in `DNSLogView`, the
  lifetime and profile pickers in `replyPanel`) are inline.
- **Why it matters:** the alert reply panel is where a decision is made and it is one 48-line expression.
- **Fix direction:** named subviews per section. Group row values into one `ConnectionRowModel`.

#### CC-ACT-13 One name for one concept, one spelling
- **Severity:** Low
- **Rules:** FR-42, FR-46
- **Where:** [`DashboardView.swift:5`](../../../app/Sources/OpenConnectionKit/Views/DashboardView.swift#L5), [`DNSViews.swift:7`](../../../app/Sources/OpenConnectionKit/Views/DNSViews.swift#L7), [`MonitorView.swift:47`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L47), [`Scenes.swift:35`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L35)
- **Evidence:** `DashboardView` is the Control Center widget grid while `DNSDashboardView` is the DNS dashboard and
  `Window("Control Center")` is the title of the panel. The code says `centre` and the label says "Control Center". The
  string "Set My Location to the Map Centre" uses British spelling next to American "Control Center".
- **Why it matters:** three things share the word Dashboard. Searching the code for a user-facing word misses.
- **Fix direction:** rename `DashboardView` to `ControlCenterWidgetsView`, pick one spelling and record it in the glossary.

#### CC-ACT-14 The monitor overwrites a persisted preference on first open
- **Severity:** Low
- **Rules:** FR-40
- **Where:** [`MonitorView.swift:86-87`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L86)
- **Evidence:** `if !FirstOpen.done { FirstOpen.done = true; monitor.showLog = false; monitor.geo.visible = true }`. `showLog` is
  stored in `AppSettings.Monitor` ([`MonitorModel.swift:262`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L262)).
- **Why it matters:** a person who chose the log layout loses that choice on the first monitor open of every run, and the
  saved value is overwritten, so the setting is not the owner of the fact.
- **Fix direction:** decide whether the layout is a setting or a per-run default, and store it in one place.

### 4.7 Tests

#### TST-ACT-01 None of the interesting view logic is tested
- **Severity:** High
- **Rules:** FR-49, FR-04, T 9, T 15
- **Where:** all 11 files. Test references to these types: `GeoMapView.framed` and `.rect` ([`MapFramingTests.swift:15-40`](../../../app/Tests/OpenConnectionKitTests/MapFramingTests.swift#L15)), `MenuBarRates` ([`MenuBarRatesTests.swift:6-20`](../../../app/Tests/OpenConnectionKitTests/MenuBarRatesTests.swift#L6)), `DashboardLayout` ([`ThirdPassTests.swift:116-147`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L116)).
- **Evidence:** a search of `app/Tests` for `MonitorWindowView`, `DestinationsView`, `DNSLogView`, `DNSDashboardView`,
  `MenuBarContent`, `MenuBarLabel`, `AlertCardView`, `HotKeyRecorder`, `OpenConnectionScenes`, `IconCache`, `DemoHistory`, `GeoArc`
  and `MyLocation.current` returns nothing. Untested rules inside these views: chart zoom and paging, tree
  flattening and "N more", `DestinationsView.visible`, status ranking, `byDay`, `GeoArc.segments` (antimeridian split),
  `MyLocation.current`, `AlertCardView.warnings`, `autoWord`, the shortcut map, `DashboardView.rows`, the menu bar symbol and flash
  choice.
- **Why it matters:** these include the user-facing statements about security decisions (what a timeout will do, which
  warnings show). Nothing fails when they change.
- **Fix direction:** extract each rule into a model or value type and pin it first with a characterization test
  (section 7 steps 1 to 3). Views get snapshot-free tests through those types.

#### TST-ACT-02 Test files are bundles of unrelated suites and use XCTest
- **Severity:** Low
- **Rules:** FR-11, FR-49, T 1
- **Where:** [`MapFramingTests.swift:45-48`](../../../app/Tests/OpenConnectionKitTests/MapFramingTests.swift#L45), [`MenuBarRatesTests.swift:25-57`](../../../app/Tests/OpenConnectionKitTests/MenuBarRatesTests.swift#L25), [`ThirdPassTests.swift:116`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L116)
- **Evidence:** `MapFramingTests` ends with `testCodeSignatureOfASystemProgramIsApple`. `MenuBarRatesTests.swift` holds
  `DNSBlockingSettingTests` and `LightPollingTests` after the menu bar suite. `DashboardLayoutTests` lives in the file named
  after a round. All use `XCTestCase`.
- **Why it matters:** the file name does not say where a pin on `MonitorModel` polling or on `DNSSettings` lives.
- **Fix direction:** one suite per production type, named for it (`GeoMapFramingTests`, `MenuBarRatesTests`,
  `DashboardLayoutTests`, `MonitorModelPollingTests`), moved when the types move.

#### TST-ACT-03 No presentation-table or contrast tests
- **Severity:** Low
- **Rules:** FR-10, FR-44
- **Where:** [`Common.swift:4-36`](../../../app/Sources/OpenConnectionKit/Views/Common.swift#L4), [`Theme.swift:6-15`](../../../app/Sources/OpenConnectionKit/Views/Theme.swift#L6)
- **Evidence:** `Action`, `OperationMode`, `Direction`, `Transport`, `DestinationKind` and `LifetimeKind` each have a title
  table and there is no test that every case has an entry. No test reads a colour.
- **Why it matters:** the tables are exhaustive switches today, so the compiler protects them, but tests would protect the
  catalogue entries and the contrast of the verdict colours.
- **Fix direction:** parameterised tests over `allCases` for each table, and a contrast check per colour token.

### 4.8 Defects

#### BUG-ACT-01 With the menu bar item hidden, connection alerts never open a window and shortcuts are never registered
- **Verdict:** Plausible
- **Severity:** High
- **Rules:** FR-08, FR-06
- **Where:** [`MenuBarView.swift:34-41`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L34), [`Scenes.swift:37-43`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L37), setting [`SettingsView.swift:168`](../../../app/Sources/OpenConnectionKit/Views/SettingsView.swift#L168)
- **Trace:** the Settings checkbox "Show status in menu bar" writes `showMenuBarExtra`. `MenuBarExtra(isInserted:)` removes the
  item when it is false. `MenuBarLabel` is that item's label. The only `openWindow(id: "alert")` calls are in the label
  (its `.onChange` of `alerts.nextKind` and its `.task`) and in the panel's pending strip. `applyHotKeys()` has callers
  only in the label's `.task` and in the two shortcut recorders. With the item hidden the label is not built, so its
  `.task` and `.onChange` do not run.
- **Not settled from code:** whether SwiftUI builds the label of a `MenuBarExtra` whose `isInserted` is false. If it does
  not (the usual behaviour), the result is that a pending alert opens no window. The user sees it only through a system
  notification (`AlertCoordinator.swift:300`, sent only when the app is not frontmost and notifications are allowed) or the
  Connection Alerts section. Saved shortcuts are not registered until one is edited.
- **Fix:** SRP-ACT-05.

#### BUG-ACT-02 The service connection and the one-second ticker start only when the main window appears
- **Verdict:** Plausible
- **Severity:** High
- **Rules:** FR-08, FR-06
- **Where:** [`Scenes.swift:23`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L23), [`AppModel.swift:163-167`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L163), [`:176-190`](../../../app/Sources/OpenConnectionKit/Models/AppModel.swift#L176)
- **Trace:** `startBackgroundTasks()` (alert countdown `alerts.tick()`, update check, `removeExpiredRules`,
  `destinations.saveIfNeeded`) and `connectToInstalledService()` are called from the main window's `.onAppear` and from
  nowhere else in the app target. `Window("OpenConnection", id: "main")` is a window scene. If the app launches without it
  on screen (a login item start, or a restored session in which the person had closed it), these calls do not run until it is opened.
- **Not settled from code:** whether macOS restores a closed `Window` scene at launch. Without the window, the policy service
  is not connected by the app, alerts are never counted down, time-limited rules are not removed from the app side and
  recorded destinations are not saved.
- **Fix:** SRP-ACT-05.

#### BUG-ACT-03 Unmodified letter shortcuts on the alert may fire while typing in the Notes field
- **Verdict:** Plausible
- **Severity:** High
- **Rules:** FR-05
- **Where:** [`AlertViews.swift:236-249`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L236), notes field [`:131`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L131)
- **Trace:** the card installs invisible buttons with `keyboardShortcut("f", modifiers: [])`, `"o"`, `"0"`, `"q"`, `"l"`,
  `"r"`, `"p"` and, with the strict setting, `.return` and `.escape` without modifiers. The Notes tab shows a multi-line
  `TextField(... axis: .vertical)`. Typing the letters `f`, `o`, `l` or `r` in a note would select a lifetime. With
  `confirmWithReturnAndEscape` on, Return in the field would call `keyboardConfirm(.allow)`.
- **Not settled from code:** whether macOS delivers a plain-key shortcut to the button before the focused text field.
  The behaviour is a known SwiftUI hazard. If it happens, a note typed on an alert can change a rule's lifetime to
  Forever or answer Allow, which is the wrong outcome on a firewall prompt.
- **Fix:** disable the single-key table while a text field has focus, or give those keys a modifier.

#### BUG-ACT-04 "Show Rules" is lost when the main window is not open
- **Verdict:** Plausible
- **Severity:** Medium
- **Rules:** FR-07
- **Where:** [`MonitorView.swift:229`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L229), [`MenuBarView.swift:293`](../../../app/Sources/OpenConnectionKit/Views/MenuBarView.swift#L293), [`AlertViews.swift:107`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L107), receiver [`MainWindowView.swift:113`](../../../app/Sources/OpenConnectionKit/Views/MainWindowView.swift#L113)
- **Trace:** each site posts the notification and then opens the main window. The receiver is a modifier of `MainWindowView`.
  `NotificationCenter` delivers synchronously, so a window that does not exist yet misses the post.
- **Not settled from code:** whether a closed `Window` scene's content is still alive. If it is torn down, the command opens
  the window with no filter.
- **Fix:** ISP-ACT-02.

#### BUG-ACT-05 The DNS log "Now" button probably does nothing
- **Verdict:** Plausible
- **Severity:** Low
- **Rules:** FR-49
- **Where:** [`DNSViews.swift:202`](../../../app/Sources/OpenConnectionKit/Views/DNSViews.swift#L202), [`:220`](../../../app/Sources/OpenConnectionKit/Views/DNSViews.swift#L220)
- **Trace:** `proxy.scrollTo(last.sequence, anchor: .bottom)` targets rows of a `Table`. `ScrollViewReader` does not scroll a
  macOS `Table`, and the rows carry no `.id`.
- **Fix:** scroll the table through a binding or use a `List`.

#### BUG-ACT-06 `localPanel` force unwraps `signatureIssue`
- **Verdict:** Latent
- **Severity:** Low
- **Rules:** FR-37
- **Where:** [`AlertViews.swift:290`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L290)
- **Trace:** `request.signatureIssue!` is safe only because the caller (`identityPanel`, reached when
  `identityPanelVisible` is true, which tests `signatureIssue != nil` at [`AlertCoordinator.swift:503`](../../../app/Sources/OpenConnectionKit/Models/AlertCoordinator.swift#L503)).
  No current caller passes a request without an issue.
- **Fix:** pass the issue as a parameter.

#### BUG-ACT-07 The "DNS Lookups" widget never shows a value
- **Verdict:** Confirmed
- **Severity:** Low
- **Rules:** FR-47
- **Where:** [`DashboardView.swift:136-138`](../../../app/Sources/OpenConnectionKit/Views/DashboardView.swift#L136), [`Dashboard.swift:26`](../../../app/Sources/OpenConnectionKit/Models/Dashboard.swift#L26), offered by [`DashboardView.swift:32`](../../../app/Sources/OpenConnectionKit/Views/DashboardView.swift#L32) and [`:37`](../../../app/Sources/OpenConnectionKit/Views/DashboardView.swift#L37)
- **Trace:** `WidgetKind.allCases` is the Add Widget menu. The `dnsLookups` case renders the fixed text "Not available" and
  "The DNS proxy does not report lookup counts yet", while its help says "Encrypted DNS lookups in the last 24 hours". The DNS
  summary already carries `queryCount` ([`DNSViews.swift:56`](../../../app/Sources/OpenConnectionKit/Views/DNSViews.swift#L56)).
- **Fix:** show `dns.summary?.queryCount` or drop the case from `allCases`.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Exhaustive presentation tables, no `default:` over app enums | A new case fails to compile at the one table | [`Common.swift:4-36`](../../../app/Sources/OpenConnectionKit/Views/Common.swift#L4) |
| `DashboardLayout` as a pure tested type | Paging and editing rules need no SwiftUI | [`Dashboard.swift:48-73`](../../../app/Sources/OpenConnectionKit/Models/Dashboard.swift#L48), [`ThirdPassTests.swift:116-147`](../../../app/Tests/OpenConnectionKitTests/ThirdPassTests.swift#L116) |
| `MenuBarRates.current(_:now:)` takes the time | Test pins the bucket choice without the clock | [`MenuBarRatesTests.swift:6-13`](../../../app/Tests/OpenConnectionKitTests/MenuBarRatesTests.swift#L6) |
| Camera framing as `static` pure functions with tests | The only view geometry that is reachable and pinned | [`GeoMapView.swift:310-372`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L310), [`MapFramingTests.swift:14-47`](../../../app/Tests/OpenConnectionKitTests/MapFramingTests.swift#L14) |
| The `HangingPills` split of the camera into its own observable | Keeps pinch and scroll from redrawing hundreds of pins (see its doc comment) | [`GeoMapView.swift:120-125`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L120), [`:566-624`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L566) |
| Accessibility labels and traits on controls, and denial told by dash as well as colour | Real attention to non-visual use of a security UI | [`GeoMapView.swift:407-410`](../../../app/Sources/OpenConnectionKit/Views/GeoMapView.swift#L407), [`MonitorView.swift:737-740`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L737) |
| The coordinator owns the answer, the card sends intents (`submit`, `keyboardConfirm`, `cancel`) | The alert decision is already testable outside the view | [`AlertViews.swift:229-230`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L229), [`AlertCoordinatorTests.swift`](../../../app/Tests/OpenConnectionKitTests/AlertCoordinatorTests.swift) |
| Light polling while no view watches | The 24/7 cost of the monitor is bounded and tested | [`MonitorModel.swift:346-347`](../../../app/Sources/OpenConnectionKit/Models/MonitorModel.swift#L346), [`MenuBarRatesTests.swift:42-57`](../../../app/Tests/OpenConnectionKitTests/MenuBarRatesTests.swift#L42) |
| The confirmation dialog before destructive monitor actions | "Hide identifying details" states what is lost | [`MonitorView.swift:71-74`](../../../app/Sources/OpenConnectionKit/Views/MonitorView.swift#L71) |
| Shared components in `Theme.swift` and `Common.swift` | Pill, capsule, glyph and chip are used across windows | [`Theme.swift:24-159`](../../../app/Sources/OpenConnectionKit/Views/Theme.swift#L24) |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | Open | Views start the service, ticker, alert window and shortcuts (SRP-ACT-05), and `Scenes.swift` mixes graph and startup |
| FR-02 | Partial | `MonitorWindowView` 12 `@State`, `DestinationsView` 12, several 300+ line types |
| FR-03 | Open | Filters, status scheduling, zoom maths and rule creation are decided and executed in views (SRP-ACT-01, 06, 08) |
| FR-04 | Open | Timeout verdict twice (SRP-ACT-07), icon lookup three times, `rateUnit` six times, widget packing twice (CC-ACT-09) |
| FR-05 | Open | Centre pane as two booleans (SRP-ACT-09), alert choice as a string (`NewNetworkAlertCard.choice`, [`AlertViews.swift:361`](../../../app/Sources/OpenConnectionKit/Views/AlertViews.swift#L361)) |
| FR-06 | Open | Dummy-read invalidation (CC-ACT-04), per-body recomputation (CC-ACT-03) |
| FR-07 | Partial | Outcomes are values, but the Show Rules post and the notification receiver share an implicit channel (ISP-ACT-02) |
| FR-08 | Open | `FileManager`, `Task.sleep`, `NSSavePanel`, `MKLocalSearch`, `NSEvent`, history store in view files (DIP-ACT-02, CC-ACT-05) |
| FR-09 | Open | `MenuBarRates.image` renders in the label body, getters with clock reads (CC-ACT-03) |
| FR-10 | Partial | Tables are in `Common.swift` with exhaustive switches, but there is no per-case test (TST-ACT-03) and `MyLocation.title` lives in a data type |
| FR-11 | Open | `MonitorView.swift` 14 types, `GeoMapView.swift` 7, round-named test files (SRP-ACT-02, 03, TST-ACT-02) |
| FR-12 | Partial | Windows are declared in one list in [`Scenes.swift:22-44`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L22) and window ids are strings repeated at call sites |
| FR-13 | Partial | No `default:` over app enums in tables, but one at [`DestinationsView.swift:29`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L29) and ternary chains (OCP-ACT-01, 02) |
| FR-14 | Partial | `WidgetKind.allCases` drives the widget menu, but `DestinationKind.editable` and the shortcut buttons are lists (OCP-ACT-02, 03) |
| FR-15 | N/A | No vocabulary shared with JavaScript or a server in these files |
| FR-16 | N/A | No data sources registered here |
| FR-17 | N/A | No cross-cutting opt-in duties here |
| FR-18 | Partial | Shared components exist, duplicates remain (CC-ACT-09) |
| FR-19 | N/A | No protocol with more than one implementation is declared here |
| FR-20 | Partial | `DestinationsView.run` shows partial failure of a multi-server block as one error, the "Clear" confirm states its scope ([`:125-128`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L125)) |
| FR-21 | N/A | No protocol extension defaults here |
| FR-22 | Supported | `Row.id` is `record.key`, `DockItem` and `GeoMarker` use stable ids |
| FR-23 | N/A | No persisted type is declared here |
| FR-24 | Supported | 0 `@unchecked Sendable` or `nonisolated(unsafe)` in the 11 files |
| FR-25 | Open | 17 views take `AppModel`, 21 `model.store.settings` reaches (ISP-ACT-01) |
| FR-26 | Open | Show Rules navigates by notification, not an action value (ISP-ACT-02) |
| FR-27 | N/A | No observable service declared here (the `Camera` class is view-local) |
| FR-28 | Supported | 0 `[String: Any]` in these files |
| FR-29 | Partial | Views take domain values (`MonitorRow`, `GeoMarker`), `MenuBarRates` takes `ChartPoint`, but `MKMapItem` leaks into `PlaceSearchSheet` |
| FR-30 | Partial | `OpenConnectionScenes` is the one place that builds the model, with side effects around it (DIP-ACT-03) |
| FR-31 | Open | `FirstOpen.done`, two icon caches, `Located.once`, `RegistrableDomain.loadBundledIfAvailable()` (DIP-ACT-03) |
| FR-32 | Open | AppKit and MapKit in view files, `MyLocation` in a view file used by a model (DIP-ACT-01, 02) |
| FR-33 | Partial | `model.store.now` is used for most reads, but `Date()` defaults and `@State now` remain (DIP-ACT-04) |
| FR-34 | Open | A Models type depends on a View file (DIP-ACT-01) |
| FR-35 | N/A | No remote provider is reached here (the geo search goes to Apple Maps, covered by FR-32) |
| FR-36 | Open | `Demo`, `DemoHistory` and 7 environment hooks (DIP-ACT-05) |
| FR-37 | Open | `String(describing: error)` at 7 sites (CC-ACT-06) |
| FR-38 | Partial | 4 `try?` in the scope: the sleep at [`DestinationsView.swift:133`](../../../app/Sources/OpenConnectionKit/Views/DestinationsView.swift#L133) followed by a loop check (allowed), 3 `try?` in `Demo` at [`Scenes.swift:61-62`](../../../app/Sources/OpenConnectionKit/Views/Scenes.swift#L61) without a comment |
| FR-39 | Open | Sleep loop (CC-ACT-05), 32 unowned `Task {}` (14 in `AlertViews.swift`) and one `Task.detached`, all one-shot actions except the refresh |
| FR-40 | Partial | Window ids and shortcut codes are literals, monitor layout is overwritten (CC-ACT-14) |
| FR-41 | Open | 239 lines over 160, 4 functions over 40, depth 9, an 8-value row (CC-ACT-01, 12) |
| FR-42 | Partial | Dashboard names three things, "Centre" and "Center" both appear (CC-ACT-13) |
| FR-43 | Open | See CC-ACT-08 |
| FR-44 | Open | 110 padding literals, 31 radius literals, 8 colour literals, no contrast test (CC-ACT-02) |
| FR-45 | Partial | Doc comments are on declarations and use the present tense, with exceptions (CC-ACT-11) |
| FR-46 | Partial | Most text goes through `tr` or `String(localized:)`, but concatenation and text comparison remain (CC-ACT-07) |
| FR-47 | Partial | Dead members (CC-ACT-10), no dead-code scan |
| FR-48 | N/A | No page scripts |
| FR-49 | Open | XCTest, 0 of about 45 view types tested, round-named files (TST-ACT-01, 02) |

## 7. Proposed fix order for this area

1. **Characterization tests for the pure rules that are already reachable** (no behaviour change). Rename and split the
   test files so each suite is named for the type it pins, and move the `CodeSignature`, DNS and polling suites out of the
   map and menu bar files. Closes TST-ACT-02.
2. **Extract the testable rules, then pin them.** Move `MyLocation` to `Models`, `GeoArc` and `framed/rect` to a `MapFraming`
   file, the chart zoom and page maths to a `ChartWindow` value, tree flattening to a list-state type, the alert warnings and
   `automaticAction(for:)` to the coordinator, `DashboardView.rows` beside `DashboardLayout.pages`. Add a test for each and
   a per-case test for the presentation tables. Closes DIP-ACT-01, SRP-ACT-07, parts of SRP-ACT-01 and TST-ACT-01, TST-ACT-03.
3. **Fix the lifecycle defects.** Add `AppLifecycle` and `AlertWindowController` owned by the composition root, remove the
   `.onAppear` and label `.task` startup calls, and add tests that start them with no view. Settle BUG-ACT-01 and
   BUG-ACT-02 on a real build first (the behaviour of `MenuBarExtra` and a closed `Window`). Closes SRP-ACT-05, BUG-ACT-01, BUG-ACT-02, DIP-ACT-03.
4. **Make the alert card safe by construction.** Replace the nine shortcut buttons with an `AlertShortcut` table, disable
   single-key shortcuts while a text field is focused, and have the card render `automaticAction(for:)`. Closes OCP-ACT-03,
   BUG-ACT-03, BUG-ACT-06.
5. **One navigation path.** Replace the notification with a `NavigationRequest` case that carries the search text, and pass
   an action value to the views that navigate. Closes ISP-ACT-02, BUG-ACT-04.
6. **Introduce ports for the platform calls.** `AppIconSource`, `Pasteboard`, `PlaceSearch`, `FileExporter`, live versions in
   one file, one `AppIconView` replacing the four icon copies. Closes DIP-ACT-02, CC-ACT-09 (icons, pasteboard).
7. **Move filtering and actions out of `DestinationsView`** into a screen model with an error presenter. Closes SRP-ACT-06,
   SRP-ACT-08, CC-ACT-05, CC-ACT-06.
8. **Publish projections instead of recomputing getters.** `MonitorSnapshot` and a cached `GeoMapModel.placed`. Replace the
   dummy-read invalidations. Closes CC-ACT-03, CC-ACT-04, DIP-ACT-04.
9. **Split the big views by responsibility** once their logic is out: monitor panes and inspectors, `MenuBarContent` sections,
   `GeoMapView.swift` files, `AlertViews.swift` identity panel. Replace the two centre booleans with an enum. Closes SRP-ACT-01 to
   SRP-ACT-04, SRP-ACT-09, CC-ACT-12.
10. **Tokens.** Grow `Theme`, point `Action.tint` and `MenuBarRates` at it, replace literals, add contrast tests. Closes CC-ACT-02, OCP-ACT-01.
11. **Names, constants, text and dead code.** Policy constants, enum status text and pluralised strings, glossary entries
    (Dashboard, Centre), delete dead members, fix the DNS lookups widget and the DNS log scroll. Closes CC-ACT-07, CC-ACT-08,
    CC-ACT-10, CC-ACT-11, CC-ACT-13, CC-ACT-14, BUG-ACT-05, BUG-ACT-07, OCP-ACT-02.
12. **Take demo data and environment hooks out of the shipped target.** A fake composition for screenshots and tests. Closes
    DIP-ACT-05.
13. **Wrap lines to 160** as each file is touched, never as a mass reformat. Closes CC-ACT-01.

## Appendix: size review

Code lines exclude blanks and comments. Items under 400 lines (file), 300 (type) and 40 (function) are not listed.

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `MonitorView.swift` | file | 761 | split planned | Row views and chart to their own files, signature facts and icon source to a shared `Components` file, `DemoHistory` out of production, window shell stays (SRP-ACT-02) |
| `MonitorView.swift` | `MonitorWindowView` | 492 | split planned | List state, chart window, three inspectors, log pane and shell are different reasons to change (SRP-ACT-01) |
| `MonitorView.swift` | `MonitorWindowView.rowInspector` (line 484) | 57 | split planned | Process, server, rules, signature, details and geographic sections become named views |
| `MonitorView.swift` | `MonitorWindowView.body` (line 52) | 41 | one concept | The body only lays out three columns and attaches modifiers. It shrinks once the first-open policy and the `onChange` blocks move into models |
| `GeoMapView.swift` | file | 526 | split planned | `MyLocation` to `Models`, `GeoArc` and framing to `MapFraming`, `PlaceSearchSheet` and `GeoPlacesList` to their own files (SRP-ACT-03) |
| `GeoMapView.swift` | `GeoMapView` | 331 | one concept | After the data, maths and sheet leave, the type is the map screen: it derives focus, draws pins and arcs and moves the camera. `fit()` becomes a call to `MapFraming` |
| `MenuBarView.swift` | file | 433 | split planned | `MenuBarRates` to its own file, `MenuBarLabel` and its lifecycle to `AppLifecycle`, the panel sections to their own views |
| `MenuBarView.swift` | `MenuBarContent` | 317 | split planned | Six panel sections that change independently, each a view of its own (SRP-ACT-04) |
| `AlertViews.swift` | file | 428 | split planned | `AlertCardView` with its identity panels apart from `GeneralAlertCard`, `NewNetworkAlertCard`, `AlertQueueView` and the `ProcessIcon` |
| `DestinationsView.swift` | `DestinationsView` | 329 | split planned | Filter, status and actions to a `DestinationsScreenModel`, the table and inspector stay (SRP-ACT-06) |
| `DNSViews.swift` | `DNSLogView.body` (line 185) | 51 | split planned | Header and toolbar, table columns and footer become subviews, the "Blocked by" text moves to a formatter |
| `AlertViews.swift` | `AlertCardView.replyPanel` (line 187) | 48 | split planned | Lifetime and profile pickers, token list and the answer buttons are separate views, which also isolates the answer buttons for tests |
