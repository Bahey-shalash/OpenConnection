# Deployment (build tooling, extension entry points, activation)

> Part of the [OpenConnection standards audit](../README.md). Code snapshot: commit `1464e3b` (branch `main`),
> audited 28 October 2026. Line numbers refer to that commit.

> **Status on 2 November 2026** (commit `4373dbb`, after waves 0 to 7): of the 32 findings below, 7 are closed,
> 25 are open and 0 are superseded. The status of each is in [finding-status.md](../finding-status.md#dep). The findings, line
> numbers and verdicts below are the audit's record at `1464e3b` and are not changed.

**Scope:** `deployment/` (`generate.py`, `build.py`, `verify.py`, `install-local.sh`, `uninstall-local.sh`, `checkpoint.json`, `Package.swift`, `Sources/*.swift`, `Tests/DNSSettingsConversionTests`, `README.md`, `WORKLOG.md`), plus `deployment/size-report.py` (untracked, added by the lead) and `design/make_frames.py`. 18 files, 2,308 lines (1,618 code in Swift, Python and shell, 138 tests, 552 README, WORKLOG and checkpoint data). Not audited line by line: the generated `project.json` (872 lines, git-ignored), `Config/*` (generated, git-ignored), `OpenConnection.xcodeproj` (generated, tracked), and the 302 files under `Verification/` (git-ignored logs). The scripts were read, not run.

| Principle | Verdict | One-line reason |
|---|---|---|
| S Single responsibility | Weak | `generate.py` does seven jobs in 165 lines, `verify.py` is a flat list of about 60 assertions, and `DeploymentController` manages four components with 19 stored properties. |
| O Open/closed | Weak | A new module or target is edited into six hand-kept lists in `generate.py` and into a module-name regex in `verify.py`. |
| L Liskov substitution | Good | Nothing found. The only protocol conformance is `SystemExtensionActivating`, owned by the app. |
| I Interface segregation | Mixed | The activator reaches into the controller's published steps and two settable members. |
| D Dependency inversion | Weak | Controller calls `NEFilterManager.shared()`, `SMAppService`, `OSSystemExtensionManager` directly with no port. The conversion target depends on the UI package. |
| Clean code | Weak | Code-golfed Python (29 lines over 160 characters in `generate.py`, longest 1,797), single-letter names, trust identifiers retyped 64 times, dead and overwritten generator code, sleep-based waits. |
| Tests | Weak | One well-written suite for the DNS conversion (11 tests). Nothing at all for the controller, the activator, the generator or the scripts. |

## 1. Summary

- **`generate.py` is the least reviewable file in the repository.** 165 lines carry seven jobs (argument checks, Info.plists, entitlements and the launchd plist, the daemon settings template, the whole XcodeGen target graph, a regex rewrite of `project.pbxproj`, workspace output). 29 lines exceed 160 characters, the worst at 1,797 ([`generate.py:61`](../../../deployment/generate.py#L61)), and the names are `p`, `a`, `spec`, `base`. It writes the entitlements and the trust pins for a firewall (SRP-DEP-01, CC-DEP-01).
- **`verify.py` is also golfed and mixes concerns.** 173 lines, 15 over 160 characters (worst 622), names `ai`, `ei`, `si`, `es`, and about 60 `assert` statements added feature by feature (DNS proxy, Endpoint Security, geo, German). Under `python -O` every assertion disappears (SRP-DEP-02, CC-DEP-05).
- **verify.py says it launched nothing, and it launches the daemon.** The docstring and the recorded `limitations` state "No executable was launched", while line 156 runs the built daemon with `--validate-settings`. The recorded evidence is wrong (BUG-DEP-01).
- **Trust identifiers have no single owner.** Bundle IDs, three Mach service names, the launchd plist name, the keychain service and account, the settings path, the Info.plist keys and the team ID format are written out in `generate.py` (36 occurrences of `local.openconnection.*`), `verify.py` (19), the two scripts (4) and `DeploymentController.swift` (5), plus six more in other modules. They agree today because `verify.py` re-types them, not because they share a source (CC-DEP-02).
- **The Team ID `XXXXXXXXXX` is hard-coded in `install-local.sh`** and appears 22 times in the tracked `project.pbxproj`, which is generated but committed while its sibling outputs (`project.json`, `Config/`) are git-ignored ([`.gitignore:7-8`](../../../.gitignore#L7), [`:15`](../../../.gitignore#L15)).
- **`DeploymentController` has no seam.** It calls `NEFilterManager.shared()`, `NEDNSProxyManager.shared()`, `OSSystemExtensionManager.shared`, `SMAppService.daemon(...)` and `Bundle.main` directly, owns 19 stored properties, and multiplexes four kinds of system-extension request through `if` chains. It has no test, so the activation order and the "never leave connections blocked" uninstall order are unpinned (DIP-DEP-02, SRP-DEP-03).
- **Waits are timed, not awaited.** `uninstallAll` sleeps 3 seconds before unregistering the daemon, and the activator polls every 250 ms against a `Date()` deadline. Eight unowned `Task {}` bridge callbacks, two of which can reorder successive settings publications (CC-DEP-07, BUG-DEP-04).
- **The DNS conversion target depends on the UI package.** `Package.swift` makes `DNSSettingsConversion` depend on `OpenConnectionKit` for four plain value types (`DNSSettings`, `DNSException`, `DNSResolverChoice`, `DNSPresets`) that live in `app/.../AppSettings.swift` ([`Package.swift:9-12`](../../../deployment/Package.swift#L9)). The conversion is also compiled into the app target as a loose source file (DIP-DEP-01).
- **Small honest-evidence defects.** `DeploymentActivator` reports Endpoint Security as "unavailable in this build" even when the build includes it, and `activateEndpointSecurity` has no caller (BUG-DEP-03). `registerPolicyDaemon` marks the daemon step completed right after `register()` although macOS may still require approval (BUG-DEP-05). `build.py` stamps a dotted `CFBundleVersion` that the updater cannot read (BUG-DEP-02).
- **What works well:** the extension entry points are 10 and 18 lines and do nothing but start. The DNS conversion rejects bad input instead of dropping it, with tests. `verify.py` cross-checks the daemon settings template against the plists, the launchd job and the built daemon's own validator. The activation requests are explicit user actions and replacement is limited to the app's own extensions.

## 2. File inventory

| File | Code lines | Types | Responsibilities | Key dependencies | Verdict |
|---|---|---|---|---|---|
| `generate.py` | 144 | functions `plist`, `package`, `native`, `stable`, `reference`, `attach` | CLI, Info.plists, entitlements, launchd plist, settings template, XcodeGen spec, pbxproj patch, workspace | `xcodegen`, `plistlib` | Weak: seven jobs, golfed. SRP-DEP-01. |
| `verify.py` | 144 | none (flat script) | Layout, identities, Mach services, entitlements, linkage, symbols, daemon validation, resources, signing | `nm`, `otool`, `codesign`, `file`, built daemon | Weak: SRP-DEP-02. |
| `build.py` | 36 | none (flat script) | Argument rules, build orchestration, evidence record | `xcodebuild`, `generate.py`, `verify.py` | Mixed: golfed, three concerns. Low. |
| `install-local.sh` | 30 | none | One-time root setup: signature check, settings, key, first configuration | `codesign`, `security`, built daemon | Mixed: CC-DEP-06. |
| `uninstall-local.sh` | 6 | none | Remove daemon folder and key | `launchctl`, `security` | One concept. Destructive without scope (CC-DEP-06). |
| `checkpoint.json` | n/a | data | Hash manifest of an earlier tree | none | Stale, no reader (CC-DEP-13). |
| `Package.swift` | 14 | package | Test-only package for the DNS conversion | `app`, `platform`, `resolver` | Weak: FR-34 (DIP-DEP-01). |
| `Sources/DeploymentController.swift` | 247 | `DeploymentStep`, `DeploymentController` | Extension, DNS proxy, Endpoint Security, daemon, refresh, uninstall | NetworkExtension, SystemExtensions, ServiceManagement | Weak: SRP-DEP-03. |
| `Sources/DeploymentActivator.swift` | 76 | `DeploymentActivator` | Adapter to the app protocol, proxy publishing, wait loop | controller, `DNSProxySettings`, `OpenConnectionKit` | Mixed: SRP-DEP-04. |
| `Sources/DNSSettingsConversion.swift` | 56 | `DNSSettingsConversionError`, `DNSProxySettings.init(appSettings:)` | App DNS settings to proxy settings | `OpenConnectionKit`, `DNSResolver`, `FilterPlatform` | One concept. Wrong module (DIP-DEP-01). |
| `Sources/FilterMain.swift` | 9 | `OpenConnectionFilterMain` | Start the NetworkExtension provider process | `NetworkExtension` | Good: entry point only. |
| `Sources/EndpointSecurityMain.swift` | 14 | `OpenConnectionEndpointSecurityMain` | Start the ES runtime, exit non-zero on failure | `EndpointSecurityRuntime` | Good: entry point with a loud failure. |
| `Sources/TrafficStatsBundleShim.swift` | 4 | `Bundle.module` shim | Supply the accessor the Xcode build lacks | none | Good, one concept. |
| `Tests/DNSSettingsConversionTests` | 122 | `DNSSettingsConversionTests` | 11 behaviour tests | `FilterPlatform`, `OpenConnectionKit` | Good (TST-DEP-03). |
| `README.md`, `WORKLOG.md` | n/a | docs | History and evidence | none | Several stale statements (CC-DEP-09). |
| `size-report.py` | 183 | functions | Repo-wide size report (lead's tool) | none | Clean. Placed in `deployment/` though it covers the whole repository. |
| `design/make_frames.py` | 413 | class `S`, 6 frame functions | Draw SVG design frames | none | Resource script (FR-11). Low (CC-DEP-12). |

## 3. Responsibility maps of the major types

### 3.1 `generate.py` ([`generate.py:1-165`](../../../deployment/generate.py#L1), 165 lines, 144 code lines)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Argument parsing and validation | [`6-18`](../../../deployment/generate.py#L6) | `a`, `team`, `with_es` | `argparse` |
| Info.plists (app, filter, ES, daemon, CLI) | [`19-28`](../../../deployment/generate.py#L19) | writes `Config/*.plist` | `plistlib` |
| Daemon settings template (pins, Mach services, paths) | [`29-39`](../../../deployment/generate.py#L29) | writes `Config/DaemonSettings.template.json` | none |
| Entitlements and launchd plist | [`40-48`](../../../deployment/generate.py#L40) | writes `Config/*.entitlements`, policy plist | none |
| XcodeGen spec: first draft with Swift packages | [`49-65`](../../../deployment/generate.py#L49) | `spec` | none |
| Module list and static framework targets | [`66-97`](../../../deployment/generate.py#L66) | `modules`, `spec` | package folders |
| Rewrite of the draft (pops, new dependency lists, ES target) | [`98-125`](../../../deployment/generate.py#L98) | `spec` | none |
| Signing overrides | [`126-135`](../../../deployment/generate.py#L126) | `spec` | none |
| Write `project.json`, run `xcodegen` | [`136-137`](../../../deployment/generate.py#L136) | `project.json` | `xcodegen` |
| Regex rewrite of `project.pbxproj` for copy phases | [`138-162`](../../../deployment/generate.py#L138) | `text` | `hashlib`, `re` |
| Workspace file and final message | [`163-165`](../../../deployment/generate.py#L163) | none | none |

**Verdict.** Seven responsibilities with different reasons to change (a trust pin, a new module, an Xcode format quirk, a signing mode). It is not one concept. Split by responsibility into modules or at least functions: `bundle_identity`, `info_plists`, `entitlements`, `daemon_settings_template`, `target_graph`, `xcode_project_patch`. No size-driven split is proposed.

### 3.2 `DeploymentController` ([`DeploymentController.swift:18-290`](../../../deployment/Sources/DeploymentController.swift#L18), 19 stored properties)

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Discover what is already installed after a relaunch | [`46-69`](../../../deployment/Sources/DeploymentController.swift#L46) | `extensionStep`, `filterConfigurationStep`, `dnsProxyConfigurationStep`, `daemonStep` | `NEFilterManager`, `NEDNSProxyManager`, `SMAppService`, properties request |
| Properties lookups bridged to async | [`70-86`](../../../deployment/Sources/DeploymentController.swift#L70) | `propertyLookups` | `OSSystemExtensionRequest` |
| Daemon registration | [`88-93`](../../../deployment/Sources/DeploymentController.swift#L88) | `daemonStep`, `status` | `SMAppService` |
| Filter extension activation | [`94-102`](../../../deployment/Sources/DeploymentController.swift#L94) | `activation`, `extensionStep`, `status` | `OSSystemExtensionManager` |
| Endpoint Security activation (no caller) | [`103-112`](../../../deployment/Sources/DeploymentController.swift#L103) | `endpointSecurityActivation`, `endpointSecurityStep`, `endpointSecurityStatus` | `OSSystemExtensionManager` |
| Signing metadata gate | [`113-118`](../../../deployment/Sources/DeploymentController.swift#L113) | none | `Bundle.main` |
| Delegate callbacks for four request kinds | [`119-158`](../../../deployment/Sources/DeploymentController.swift#L119) | `deactivations`, `propertyLookups`, steps | `OSSystemExtensionRequest` |
| Filter configuration after activation | [`160-181`](../../../deployment/Sources/DeploymentController.swift#L160) | `filterConfigurationStep` | `NEFilterManager` |
| DNS proxy configure, profile change, disable | [`183-223`](../../../deployment/Sources/DeploymentController.swift#L183), [`273-289`](../../../deployment/Sources/DeploymentController.swift#L273) | `dnsProxySettings`, `dnsProxyConfigurationStep`, `dnsProxyStatus`, `onProxySettings` | `NEDNSProxyManager` |
| Uninstall in a safe order | [`225-271`](../../../deployment/Sources/DeploymentController.swift#L225) | `uninstallStatus` | both managers, `SMAppService`, `Task.sleep` |

**Verdict.** Four components (filter, DNS proxy, Endpoint Security, daemon) and one orchestration (uninstall) in one `@MainActor ObservableObject`. The step enum is a good start (FR-05). Each component gets its own small type behind a port, and a request registry replaces the `if` chains in the delegate. Not a size split: the file is 247 code lines.

### 3.3 `DeploymentActivator` ([`DeploymentActivator.swift:12-100`](../../../deployment/Sources/DeploymentActivator.swift#L12))

| Responsibility | Lines | State | Collaborators |
|---|---|---|---|
| Protocol adapter (`state`, `activate`, `deactivate`, `refreshState`, `uninstallAll`) | [`42-89`](../../../deployment/Sources/DeploymentActivator.swift#L42) | none | controller |
| Convert settings and publish proxy JSON | [`25-35`](../../../deployment/Sources/DeploymentActivator.swift#L25), [`57-63`](../../../deployment/Sources/DeploymentActivator.swift#L57) | `controller.dnsProxySettings` | `DNSProxySettings`, `publishProxySettings` |
| Wait for the step to leave `requested` | [`69-76`](../../../deployment/Sources/DeploymentActivator.swift#L69) | none | `Date`, `Task.sleep` |
| Step to state mapping | [`91-99`](../../../deployment/Sources/DeploymentActivator.swift#L91) | none | `ActivationState` |

**Verdict.** A thin adapter, one concept. The wait loop and the double publication are the issues (CC-DEP-07).

## 4. Findings

### 4.1 Single responsibility

#### SRP-DEP-01 `generate.py` does seven jobs in one golfed file
- **Severity:** High
- **Rules:** FR-11, FR-41, FR-42
- **Where:** [`generate.py:6-164`](../../../deployment/generate.py#L6), worst lines [`:61`](../../../deployment/generate.py#L61) (1,797 characters), [`:62`](../../../deployment/generate.py#L62) (984), [`:24`](../../../deployment/generate.py#L24) (768), [`:148`](../../../deployment/generate.py#L148) (723)
- **Evidence:** section 3.1 lists the jobs. The same script defines the Info.plist trust keys (`OpenConnectionPolicyTeamIdentifier`, `OpenConnectionPolicyBundleIdentifier`), the entitlements, the launchd plist and the pin template, so a one-character slip changes who the daemon trusts. It has no tests and no function longer than the six helpers.
- **Why it matters:** this file decides what the shipped firewall trusts, and no reviewer can read line 61 (the whole app target, 20 sources, 4 dependencies, a post-build script) in one pass.
- **Fix direction:** split by responsibility into small modules: one owner of identities (see CC-DEP-02), one function per generated file kind, one for the target graph, one for the pbxproj patch. Pure functions return data, one `write` step writes it, and a golden test pins each output.

#### SRP-DEP-02 `verify.py` is one flat script that grows by feature
- **Severity:** Medium
- **Rules:** FR-11, FR-41, FR-42
- **Where:** [`verify.py:3-173`](../../../deployment/verify.py#L3), [`:42`](../../../deployment/verify.py#L42) (622 characters), [`:118`](../../../deployment/verify.py#L118) (399), [`:80`](../../../deployment/verify.py#L80) (332)
- **Evidence:** about 60 `assert` statements in one namespace, with `ai`, `ei`, `si` for the three Info.plists, `es` for the Endpoint Security path, `a` for the arguments, `here` defined twice ([`:92`](../../../deployment/verify.py#L92), [`:110`](../../../deployment/verify.py#L110)) and an `import` in the middle of the file ([`:152`](../../../deployment/verify.py#L152)). `nm -a` of the filter binary runs four times ([`:58`](../../../deployment/verify.py#L58), [`:71`](../../../deployment/verify.py#L71), [`:74`](../../../deployment/verify.py#L74), [`:123`](../../../deployment/verify.py#L123)). Blocks appear in the order features were added: DNS proxy, ES, geo, German.
- **Why it matters:** the checks change for different reasons (identity, Mach roles, entitlements, linkage, resources, signing) and a failure is a traceback at an anonymous line.
- **Fix direction:** named checks grouped by concern over one `BuiltApp` value (paths, plists, symbols read once), run from a single registered list that prints each name and result.

#### SRP-DEP-03 `DeploymentController` manages four components with 19 stored properties
- **Severity:** Medium
- **Rules:** FR-01, FR-02, FR-05
- **Where:** [`DeploymentController.swift:18-41`](../../../deployment/Sources/DeploymentController.swift#L18), [`:119-158`](../../../deployment/Sources/DeploymentController.swift#L119)
- **Evidence:** 19 stored properties (nine `@Published`). Three of the published strings (`status`, `dnsProxyStatus`, `endpointSecurityStatus`) are never read by any code in the repository. The delegate callbacks route four request kinds (activation, Endpoint Security activation, deactivation, properties lookup) through `if let index = ...firstIndex` chains and `isEndpointSecurity` tests, for example:
  ```swift
  if let index = propertyLookups.firstIndex(where: { $0.request === request }) { ... return }
  if let index = deactivations.firstIndex(where: { $0 === request }) { ... return }
  if isEndpointSecurity(request) { ... return }
  ```
- **Why it matters:** exceeds the 15-property limit without a recorded exception, and adding a component means touching every delegate method. Parallel state (`*Step` enums and `*Status` strings) describes one flow twice.
- **Fix direction:** a `PendingRequest` enum (`activation(Component)`, `deactivation(Component)`, `properties(continuation)`) in one registry, one small controller per component (filter, DNS proxy, Endpoint Security, daemon registration), and an `UninstallPlan` that awaits them in order. Status text moves to the presenter.

#### SRP-DEP-04 `DeploymentActivator.activate` mixes conversion, publication, activation and waiting
- **Severity:** Low
- **Rules:** FR-03, FR-41
- **Where:** [`DeploymentActivator.swift:51-77`](../../../deployment/Sources/DeploymentActivator.swift#L51)
- **Evidence:** 26 lines: component switch, settings conversion and publication, controller calls, then a polling loop.
- **Why it matters:** low. The function is short but not one level of abstraction.
- **Fix direction:** `prepareProxySettings()` (decide) and `awaitState(of:)` (do) as named steps.

### 4.2 Open/closed

#### OCP-DEP-01 A new module or target is edited into six lists in `generate.py` and a regex in `verify.py`
- **Severity:** Medium
- **Rules:** FR-14, FR-40
- **Where:** [`generate.py:69-84`](../../../deployment/generate.py#L69) (`modules`), [`:101-104`](../../../deployment/generate.py#L101) (`app_modules`, `cli_modules`, `filter_modules`, `daemon_modules`), [`:119`](../../../deployment/generate.py#L119) (`es_modules`), [`:148-149`](../../../deployment/generate.py#L148) (`copy_specs`), [`verify.py:48`](../../../deployment/verify.py#L48)
- **Evidence:** `modules` restates the dependency edges that every `Package.swift` already declares, and the four product lists restate the transitive closure by hand. `verify.py:48` names ten modules in a regular expression. The Swift 5 language mode is repeated for three modules ([`generate.py:96`](../../../deployment/generate.py#L96)) although each package sets it in its own manifest.
- **Why it matters:** forgetting one list is a link error at best and a missing module in the daemon or extension at worst. `verify.py` catches some of it afterwards.
- **Fix direction:** one declaration per module (name, path, dependencies, language mode, SDK links), every product list derived by walking it.

#### OCP-DEP-02 Sources are listed file by file, so a new file silently misses a target
- **Severity:** Medium
- **Rules:** FR-14
- **Where:** [`generate.py:61`](../../../deployment/generate.py#L61), [`:62`](../../../deployment/generate.py#L62), [`:118`](../../../deployment/generate.py#L118)
- **Evidence:** the filter extension lists ten files from `filter-platform/` one by one, the Endpoint Security extension lists six from `endpoint-security/`, and the app target lists four loose files from `filter-platform/` and `deployment/Sources`. Both extensions compile `filter-platform/*.swift` by source inclusion, not as a module.
- **Why it matters:** a new `filter-platform/DNSProxy*.swift` file compiles in the SwiftPM package and is absent from the extension until someone edits two strings. The only net is `verify.py`'s symbol list after a full build.
- **Fix direction:** make the extension sources a module with a manifest, or list directories instead of files and fail on an unlisted file.

#### OCP-DEP-03 `deactivate` switches over `ActivationComponent` with a `default:`
- **Severity:** Low
- **Rules:** FR-13
- **Where:** [`DeploymentActivator.swift:79-84`](../../../deployment/Sources/DeploymentActivator.swift#L79)
- **Evidence:** `case .dnsProxy: ...` and `default: return .unavailable("remove components with Uninstall OpenConnection, ...")` over the app-owned enum `ActivationComponent`.
- **Why it matters:** a future component is silently "unavailable" for deactivation instead of a compile error.
- **Fix direction:** list the other cases explicitly.

### 4.3 Liskov substitution

None found. Checked: `DeploymentActivator` is the production conformer of the app's `SystemExtensionActivating` (the app also has `StubSystemExtensionActivator` and `NotYetRequestedActivator`, so three conformers exist and none shares a contract suite, which is tracked under TST-DEP-03), and the OS delegate conformance of `DeploymentController`.

### 4.4 Interface segregation

#### ISP-DEP-01 The activator reaches through the controller's published state and settable members
- **Severity:** Medium
- **Rules:** FR-25, FR-27
- **Where:** [`DeploymentActivator.swift:25`](../../../deployment/Sources/DeploymentActivator.swift#L25), [`:44-46`](../../../deployment/Sources/DeploymentActivator.swift#L44), [`:59`](../../../deployment/Sources/DeploymentActivator.swift#L59), [`:62-65`](../../../deployment/Sources/DeploymentActivator.swift#L62)
- **Evidence:** the activator installs `controller.onProxySettings`, assigns `controller.dnsProxySettings`, and reads `controller.extensionStep`, `filterConfigurationStep`, `dnsProxyConfigurationStep` and `daemonStep`. The controller's `dnsProxySettings` and `onProxySettings` are plain settable `var`s with no intent method.
- **Why it matters:** the settings are written by two owners (the activator sets them, `configureDNSProxy` sets them again and re-publishes through the callback, so the JSON is published twice).
- **Fix direction:** one `configureDNSProxy(_:)` intent that stores and publishes once, and a `state(of:)` method on the controller instead of public steps.

### 4.5 Dependency inversion

#### DIP-DEP-01 The DNS conversion depends on the UI package for plain values
- **Severity:** Medium
- **Rules:** FR-34, FR-29, FR-11
- **Where:** [`Package.swift:9-12`](../../../deployment/Package.swift#L9), [`DNSSettingsConversion.swift:3-6`](../../../deployment/Sources/DNSSettingsConversion.swift#L3), types in [`AppSettings.swift:45`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L45), [`:315`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L315), [`:367-395`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L367)
- **Evidence:** target `DNSSettingsConversion` depends on the product `OpenConnectionKit`, the SwiftUI package, to read `DNSSettings`, `DNSException`, `DNSResolverChoice` and `DNSPresets`. The file also carries `#if SWIFT_PACKAGE @testable import FilterPlatform #endif` in production code so the package can reach the internal `DNSProxySettings`.
- **Why it matters:** the policy "what do the user's DNS settings mean for the proxy" is built on a UI module, so a test needs the whole UI graph, and the dependency points upward. The conversion belongs next to `DNSProxySettings`, not in a build-tooling folder.
- **Fix direction:** move the four value types to a model module below both the app and the conversion, put the conversion with `DNSProxySettings` in `platform`, and expose `DNSProxySettings` through the module instead of `@testable`.

#### DIP-DEP-02 The controller calls the platform directly and has no test seam
- **Severity:** High
- **Rules:** FR-32, FR-49, FR-35
- **Where:** [`DeploymentController.swift:38-39`](../../../deployment/Sources/DeploymentController.swift#L38), [`:63`](../../../deployment/Sources/DeploymentController.swift#L63), [`:75-77`](../../../deployment/Sources/DeploymentController.swift#L75), [`:90`](../../../deployment/Sources/DeploymentController.swift#L90), [`:97-101`](../../../deployment/Sources/DeploymentController.swift#L97), [`:114`](../../../deployment/Sources/DeploymentController.swift#L114), [`:241`](../../../deployment/Sources/DeploymentController.swift#L241)
- **Evidence:** `NEFilterManager.shared()`, `NEDNSProxyManager.shared()`, `OSSystemExtensionManager.shared`, `SMAppService.daemon(plistName:)`, `Bundle.main`. There is no protocol, no fake and no test. The class doc says it is the activation path, and the uninstall doc promises an order "that can never leave connections blocked".
- **Why it matters:** the activation order, the replacement guard ([`:133-136`](../../../deployment/Sources/DeploymentController.swift#L133)), the uninstall order and the failure reporting for a firewall are security-relevant and cannot be exercised without a signed build on a real Mac.
- **Fix direction:** ports owned by this layer (`SystemExtensionService`, `FilterConfigurationStore`, `DNSProxyConfigurationStore`, `DaemonRegistration`) with real adapters in one platform file and in-memory fakes for tests.

#### DIP-DEP-03 The production graph is chosen by a build-configuration `#if`, and the deployment files have no module
- **Severity:** Medium
- **Rules:** FR-30, FR-36, FR-34
- **Where:** [`app/Sources/OpenConnectionApp/main.swift:3-21`](../../../app/Sources/OpenConnectionApp/main.swift#L3), [`generate.py:61`](../../../deployment/generate.py#L61)
- **Evidence:** `#if canImport(DNSResolver)` builds `DeploymentActivator(controller: DeploymentController(), ...)` in the closure, otherwise the factory is `nil`. `DeploymentController.swift`, `DeploymentActivator.swift` and `DNSSettingsConversion.swift` are compiled into the app target as loose files, next to `filter-platform/DNSProxySettings.swift` and `DNSProxyRoutingModel.swift`. `FilterMain.swift` and `EndpointSecurityMain.swift` are correctly thin (10 and 18 lines). The real composition happens inside the providers (`XPCDecisionBridge`, `DNSProxyProvider`, `XPCLifecycleSender` read the Info.plist keys themselves).
- **Why it matters:** SwiftPM and Xcode build different graphs from the same `main.swift`, so the tested graph is not the shipped one. There is no single composition root per process.
- **Fix direction:** put the controller and activator in a module the Xcode and SwiftPM builds both link, and build the graph in one `live()` function in the app target, without a compile-time fork.

### 4.6 Clean code

#### CC-DEP-01 `generate.py`, `verify.py` and `build.py` are code-golfed
- **Severity:** Medium
- **Rules:** FR-41, FR-42, FR-11
- **Where:** `generate.py` (29 lines over 160, longest 1,797), `verify.py` (15 over 160, longest 622), `build.py` (6 over 160, longest 391 at [`:22`](../../../deployment/build.py#L22)), semicolon counts 38, 15 and 16
- **Evidence:** several statements per line and single-letter names, for example [`build.py:7`](../../../deployment/build.py#L7) (`p=argparse.ArgumentParser();mode=p.add_mutually_exclusive_group(required=True);mode.add_argument(...)` on one 235-character line) and [`generate.py:6`](../../../deployment/generate.py#L6) (five options on one line). One-space indentation is used throughout. `generate.py` is 23 KB, which would be about 600 lines in house style.
- **Why it matters:** line width, naming, one statement per line and one concept per file all fail together. A reviewer cannot diff these files line by line, which matters because they build the trust configuration.
- **Fix direction:** reformat with one statement per line, descriptive names (`arguments`, `bundle_info`, `app_info`), and 160 columns, as part of the SRP-DEP-01 and SRP-DEP-02 splits. Do not reformat first and split later.

#### CC-DEP-02 Trust identifiers are retyped in many files
- **Severity:** Medium
- **Rules:** FR-40, FR-04
- **Where:** see the table.
- **Evidence:**

| Fact | `generate.py` | `verify.py` | scripts | Swift | Other |
|---|---|---|---|---|---|
| App bundle ID `local.openconnection.app` | 2 | 2 | 0 | 0 | `app/build.sh:17` |
| Filter bundle ID `local.openconnection.filter` | 5 | 2 | 0 | [`DeploymentController.swift:40`](../../../deployment/Sources/DeploymentController.swift#L40) | template JSON |
| Endpoint Security bundle ID | 4 | 2 | 0 | [`DeploymentController.swift:41`](../../../deployment/Sources/DeploymentController.swift#L41) | template JSON |
| Daemon bundle ID `local.openconnection.daemon` | 4 | 3 | 0 | [`ServiceConnection.swift:42`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L42), [`Environment.swift:66`](../../../cli/Sources/OpenConnectionCLI/Environment.swift#L66) | template JSON |
| CLI bundle ID | 3 | 2 | 0 | 0 | template JSON |
| Mach service `policy.agent` | 2 | 1 | 0 | `ServiceConnection.swift:42`, `Environment.swift:66` | launchd plist |
| Mach service `policy.provider` | 3 | 2 | 0 | 0 (read from Info.plist) | launchd plist |
| Mach service `policy.lifecycle` | 3 | 2 | 0 | 0 (read from Info.plist) | launchd plist |
| launchd plist name `local.openconnection.policy.plist` | 5 | 1 | 0 | [`DeploymentController.swift:63`](../../../deployment/Sources/DeploymentController.swift#L63), [`:90`](../../../deployment/Sources/DeploymentController.swift#L90), [`:241`](../../../deployment/Sources/DeploymentController.swift#L241) | n/a |
| Keychain service `local.openconnection.daemon.configuration` | 0 | 0 | 3 (`install-local.sh:6`, `:14`, `uninstall-local.sh:7`) | [`KeychainKeyProvider.swift:21`](../../../daemon-host/Sources/DaemonHost/KeychainKeyProvider.swift#L21) | daemon help text |
| Keychain account `master-v1` | 1 | 0 | 3 | read from settings | template JSON |
| Settings and data paths `/Library/Application Support/OpenConnection/...` | 5 | 1 | 3 | 0 | template JSON |
| Info.plist keys `OpenConnectionPolicy*`, `OpenConnectionLifecycleServiceName`, `OpenConnectionSigningTeam` | 7 | 10 | 0 | [`XPCDecisionBridge.swift:282-284`](../../../filter-platform/XPCDecisionBridge.swift#L282), [`DNSProxyProvider.swift:282-284`](../../../filter-platform/DNSProxyProvider.swift#L282), [`XPCLifecycleSender.swift:31-33`](../../../endpoint-security/XPCLifecycleSender.swift#L31), [`ServiceConnection.swift:48`](../../../app/Sources/OpenConnectionKit/Models/ServiceConnection.swift#L48), [`DeploymentController.swift:114`](../../../deployment/Sources/DeploymentController.swift#L114) | n/a |
| Team ID format `[A-Z0-9]{10}` | [`:17`](../../../deployment/generate.py#L17) | [`:52`](../../../deployment/verify.py#L52) | 0 | [`DeploymentController.swift:115`](../../../deployment/Sources/DeploymentController.swift#L115) | daemon `PeerCodePin` |
| Team ID value `XXXXXXXXXX` | 0 | 0 | [`install-local.sh:16`](../../../deployment/install-local.sh#L16) | 0 | `project.pbxproj` 22 times |
| App Group `$(TeamIdentifierPrefix)local.openconnection` | [`:44`](../../../deployment/generate.py#L44) | asserted at [`:17-20`](../../../deployment/verify.py#L17) | 0 | 0 | the mach service literal at [`generate.py:24`](../../../deployment/generate.py#L24) restates its prefix |
| Provider class names | 2 | 6 | 0 | `@objc(...)` in `XPCDecisionBridge.swift:279`, `DNSProxyProvider.swift:151` | n/a |

  The daemon settings JSON keys are declared a second time: once in `DaemonSettings` (Swift `Codable`) and once as a dictionary in [`generate.py:32-39`](../../../deployment/generate.py#L32).
- **Why it matters:** a pin that differs between the template, the Info.plists and the launchd job makes the daemon refuse every peer (fail-closed) or, worse, pin the wrong identity. `verify.py` checks several of these pairs, but it checks them by re-typing the literals, so a mistake made in both places passes.
- **Fix direction:** one `Identities` declaration (a small data file or Swift/Python pair generated from one source) that the generator, the verifier, the scripts and the Swift readers use. Keep the verifier's cross-checks, now against the shared source and the built bundle.

#### CC-DEP-03 Generator code is built and then discarded
- **Severity:** Medium
- **Rules:** FR-47, FR-14
- **Where:** [`generate.py:49-50`](../../../deployment/generate.py#L49) (`packages`, `package()`), [`:52-59`](../../../deployment/generate.py#L52) (`copy` script), [`:61-64`](../../../deployment/generate.py#L61) (first dependency lists and `postBuildScripts`), [`:98`](../../../deployment/generate.py#L98), [`:100`](../../../deployment/generate.py#L100), [`:105-110`](../../../deployment/generate.py#L105)
- **Evidence:** the first spec draft depends on Swift packages (`package('Agent','AgentClient')`). Later lines do `spec.pop('packages')`, `spec['targets']['OpenConnection'].pop('postBuildScripts')` and overwrite every `dependencies` list. The comment at [`:66-68`](../../../deployment/generate.py#L66) explains that the package route failed in the Xcode resolver, and the dead route was left in. `SWIFT_VERSION` `5.0` is set in three places ([`:62`](../../../deployment/generate.py#L62), [`:96`](../../../deployment/generate.py#L96), [`:121`](../../../deployment/generate.py#L121)).
- **Why it matters:** two descriptions of one target graph live in one file, and a reader must simulate the later lines to know which one applies.
- **Fix direction:** delete the package-based draft, the unused `copy` script and the pops, and write the final graph once (SRP-DEP-01).

#### CC-DEP-04 The generated Xcode project is patched by regex and committed, with the team ID inside
- **Severity:** Medium
- **Rules:** FR-40, FR-47
- **Where:** [`generate.py:138-162`](../../../deployment/generate.py#L138), [`.gitignore:7-8`](../../../.gitignore#L7), [`.gitignore:15`](../../../.gitignore#L15), `deployment/OpenConnection.xcodeproj/project.pbxproj` (lines 3949, 3966, 4067, 4091 and others)
- **Evidence:** the script splits `project.pbxproj` text on section markers and a multi-line regex, inserts copy phases with hash-derived IDs, and fails only if the target pattern matches other than once. `.gitignore` marks `deployment/project.json` ("Generated by deployment/generate.py ... regenerate instead of editing") and `deployment/Config/` as generated, but `OpenConnection.xcodeproj` is tracked and contains `DEVELOPMENT_TEAM = XXXXXXXXXX` and `OPENCONNECTION_TEAM_ID = XXXXXXXXXX` (22 occurrences of the team ID in total).
- **Why it matters:** a generated artefact that is committed drifts from the generator, and a different developer's `generate.py --team` run produces a large diff of someone else's team ID. The format rewrite depends on Xcode's text layout.
- **Fix direction:** ignore the generated project like its siblings, or generate it in CI only. Move the copy phases into the XcodeGen spec (its own `copyFiles` build phases) and delete the text surgery.

#### CC-DEP-05 `verify.py` uses `assert` for verification, and does not read the signed entitlements
- **Severity:** Medium
- **Rules:** FR-37, FR-03
- **Where:** [`verify.py:11-172`](../../../deployment/verify.py#L11), [`:90-96`](../../../deployment/verify.py#L90), [`:114-117`](../../../deployment/verify.py#L114), [`:51-57`](../../../deployment/verify.py#L51)
- **Evidence:** every check is `assert cond, 'text'`. Running `python3 -O verify.py` skips all of them and still prints the JSON result. The entitlement checks read the source files under `Config/` (the comment at lines 90-91 says "not applied in an unsigned build"), and the signed branch checks the team, the identifier, the absence of an ad-hoc signature and `codesign --verify`, but never `codesign -d --entitlements` on the built binaries.
- **Why it matters:** a build whose embedded entitlements drifted from `Config/` passes. The tool that is meant to give evidence can be silently turned off.
- **Fix direction:** explicit checks that raise a typed error and exit non-zero, and in signed mode a read of the entitlements embedded in each binary.

#### CC-DEP-06 `install-local.sh` trusts the settings template and a hard-coded team, and `uninstall-local.sh` removes without scope
- **Severity:** Medium
- **Rules:** FR-20, FR-40, FR-04
- **Where:** [`install-local.sh:16`](../../../deployment/install-local.sh#L16), [`:19-20`](../../../deployment/install-local.sh#L19), [`:24`](../../../deployment/install-local.sh#L24), [`:27`](../../../deployment/install-local.sh#L27), [`:42`](../../../deployment/install-local.sh#L42), [`uninstall-local.sh:7-8`](../../../deployment/uninstall-local.sh#L7)
- **Evidence:** as root, the script verifies the daemon binary's code signature and `TeamIdentifier=XXXXXXXXXX`, then copies `DaemonSettings.template.json` from inside `/Applications/OpenConnection.app` into `/Library/Application Support/OpenConnection/settings.json` and runs the daemon from that path. The template names the team, bundle IDs and Mach services the root daemon will accept (the peer pins). Only the daemon file is verified, not the app bundle's sealed resources and not the template. The script does not check that the template's team equals `TEAM`. `uninstall-local.sh` ends with `rm -rf "/Library/Application Support/OpenConnection"` and suppresses errors with `|| true`.
- **Why it matters:** `/Applications` is group-writable for admin users, so a modified template changes who may control a root firewall daemon. A path-based signature check followed by execution leaves a gap between check and use. The uninstall deletes the encrypted configuration and history without a confirmation or a stated scope.
- **Fix direction:** `codesign --verify --deep --strict` on the app, compare the template team with `TEAM`, take the team from one place, and make uninstall name what it removes and ask before deleting history and configuration.

#### CC-DEP-07 Waits are timed, and background tasks have no owner
- **Severity:** Medium
- **Rules:** FR-39, FR-33, FR-38
- **Where:** [`DeploymentController.swift:239`](../../../deployment/Sources/DeploymentController.swift#L239), [`DeploymentActivator.swift:70-75`](../../../deployment/Sources/DeploymentActivator.swift#L70), `Task {` at [`DeploymentController.swift:163`](../../../deployment/Sources/DeploymentController.swift#L163), [`:174`](../../../deployment/Sources/DeploymentController.swift#L174), [`:195`](../../../deployment/Sources/DeploymentController.swift#L195), [`:205`](../../../deployment/Sources/DeploymentController.swift#L205), [`:277`](../../../deployment/Sources/DeploymentController.swift#L277), [`:282`](../../../deployment/Sources/DeploymentController.swift#L282), [`DeploymentActivator.swift:27`](../../../deployment/Sources/DeploymentActivator.swift#L27), [`:29`](../../../deployment/Sources/DeploymentActivator.swift#L29)
- **Evidence:**
  ```swift
  try? await Task.sleep(nanoseconds: 3_000_000_000)
  ...
  let deadline = Date().addingTimeInterval(waitLimit)
  while Date() < deadline { try? await Task.sleep(nanoseconds: 250_000_000); ... }
  ```
  The first is a hand-off timed with a sleep, the second polls another object's published state and ignores cancellation (it checks the clock, not `Task.isCancelled`). The 8 `Task {}` blocks are fire-and-forget. The two in the activator publish proxy settings and can run out of order: `publishProxySettings(nil)` and `publishProxySettings(json)` have no ordering between them.
- **Why it matters:** see BUG-DEP-04. A cancelled activation keeps polling for up to 20 seconds, and a late publication can restore settings the user just cleared.
- **Fix direction:** complete a continuation from the `OSSystemExtensionRequest` delegate callbacks and await it, publish settings through one serial queue or an `AsyncStream` with "latest wins", and give each task an owner that cancels it.

#### CC-DEP-08 Error and status text is built in the controller
- **Severity:** Low
- **Rules:** FR-37, FR-46, FR-10
- **Where:** [`DeploymentController.swift:116`](../../../deployment/Sources/DeploymentController.swift#L116), [`:121`](../../../deployment/Sources/DeploymentController.swift#L121), [`:128`](../../../deployment/Sources/DeploymentController.swift#L128), [`DeploymentActivator.swift:60`](../../../deployment/Sources/DeploymentActivator.swift#L60), [`:82`](../../../deployment/Sources/DeploymentActivator.swift#L82)
- **Evidence:** more than 25 English sentences are assigned to `status`, `dnsProxyStatus`, `endpointSecurityStatus`, `uninstallStatus` and `DeploymentStep.failed(String)`. The signing gate throws `NSError(domain: "OpenConnection.Deployment", code: 1, userInfo: ...)`. The activator formats a typed error into user text with `"\(error)"`, which prints the enum case syntax (`invalidResolver("Cloudflare")`).
- **Why it matters:** untyped, unlocalised, and the one case that reaches the UI shows Swift syntax.
- **Fix direction:** a typed `DeploymentError`, failure cases carrying values, and one presenter in the app.

#### CC-DEP-09 Dead code and stale documentation
- **Severity:** Low
- **Rules:** FR-47, FR-45
- **Where:** [`DeploymentController.swift:104-112`](../../../deployment/Sources/DeploymentController.swift#L104), [`:11`](../../../deployment/Sources/DeploymentController.swift#L11), [`DNSSettingsConversion.swift:8`](../../../deployment/Sources/DNSSettingsConversion.swift#L8), [`FilterMain.swift:3`](../../../deployment/Sources/FilterMain.swift#L3), [`README.md:12`](../../../deployment/README.md#L12), [`:48`](../../../deployment/README.md#L48), [`:68`](../../../deployment/README.md#L68), [`:70`](../../../deployment/README.md#L70)
- **Evidence:** `activateEndpointSecurity` has no caller. `status`, `dnsProxyStatus` and `endpointSecurityStatus` are written and never read. `DeploymentStep.isPending` has no user. `DNSSettingsConversionError.disabled` is never thrown. `import Darwin` in `FilterMain.swift` is unused. The README says the controller is "not yet wired into the existing app UI" (`main.swift:13` wires it), that "nothing" calls `activeProfileDidChange` (`AppModel.swift:100` does), that there are "7 tests" (there are 11), and that the verification launched no executable (BUG-DEP-01).
- **Why it matters:** statements that are false teach the wrong picture of a security tool.
- **Fix direction:** delete the unused members, correct or remove the stale README statements, and keep the README to what is true now.

#### CC-DEP-10 Small points in `DNSSettingsConversion`
- **Severity:** Low
- **Rules:** FR-38, FR-20, FR-41
- **Where:** [`DNSSettingsConversion.swift:60-61`](../../../deployment/Sources/DNSSettingsConversion.swift#L60), [`:71`](../../../deployment/Sources/DNSSettingsConversion.swift#L71), [`AppSettings.swift:333-336`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L333)
- **Evidence:** `let pin = pinText.isEmpty ? nil : Data(base64Encoded: pinText)` silently drops a non-empty but invalid pin. `DNSResolverChoice.validate()` catches this for custom resolvers, but returns early for a preset ([`AppSettings.swift:333-336`](../../../app/Sources/OpenConnectionKit/Models/AppSettings.swift#L333)), so a stale pin typed before switching to a preset is dropped without an error. Line 71 converts `url?.port` with `UInt16($0)`, which traps on a value above 65535. I could not show that `URL(string:)` lets such a port through, so this is a risk and not a defect.
- **Why it matters:** the file's own rule is "rejected, not dropped". A dropped pin is a weaker connection than the user configured.
- **Fix direction:** throw `invalidResolver` for a non-empty pin that does not decode, and use `UInt16(exactly:)`.

#### CC-DEP-11 Evidence files and tool placement
- **Severity:** Low
- **Rules:** FR-47, FR-45
- **Where:** [`checkpoint.json`](../../../deployment/checkpoint.json#L1), [`WORKLOG.md`](../../../deployment/WORKLOG.md#L1), [`size-report.py`](../../../deployment/size-report.py#L1)
- **Evidence:** `checkpoint.json` was saved on 2026-10-27T11:25:54+01:00. It lists 43 file hashes, including `.DS_Store` and a `DeploymentController.swift` of 4,101 bytes (now 20,232), and no code reads it. `WORKLOG.md` holds 70 generated build-index bullets in the same shape `build.py` writes to `Verification/builds.md`, mixed into the narrative. `size-report.py` is clean and in house style, but it scans the whole repository and sits in `deployment/` (untracked).
- **Why it matters:** a stale hash manifest looks like evidence and is not.
- **Fix direction:** delete `checkpoint.json` or regenerate it from the build, keep the build index only in `Verification/`, and move the report tool to a repository-level `tools/` folder.

#### CC-DEP-12 `design/make_frames.py` is dense but is a resource script
- **Severity:** Low
- **Rules:** FR-41, FR-44, FR-40
- **Where:** [`make_frames.py:12-14`](../../../design/make_frames.py#L12), [`:133-244`](../../../design/make_frames.py#L133) (`activity`, 112 lines), [`:286`](../../../design/make_frames.py#L286), [`:369`](../../../design/make_frames.py#L369)
- **Evidence:** 29 lines over 160 characters (83 over 120), one function of 112 lines, and a palette dictionary `C` of 20 hex values that is also written in `DESIGN.md` (a table with contrast ratios) and in the app's `Theme.swift`.
- **Why it matters:** FR-11 treats scripts in other languages as resource files, so the weight is low. The palette now has three owners.
- **Fix direction:** make the script read the tokens from the design document or the other way round, and break `activity()` into the named regions it already draws.

#### CC-DEP-13 `build.py` details
- **Severity:** Low
- **Rules:** FR-33, FR-43, FR-38
- **Where:** [`build.py:17`](../../../deployment/build.py#L17), [`:33-37`](../../../deployment/build.py#L33)
- **Evidence:** the time zone `Europe/Zurich` is hard-coded for the build stamp. The record file keeps `status: running` and a `builds.md` line says "running" when the failure is anything other than `CalledProcessError` (for example `xcodegen` or `xcodebuild` not found).
- **Why it matters:** the evidence log misreports a failed run.
- **Fix direction:** catch any exception, record `failed`, and take the time zone from the clock.

### 4.7 Tests

#### TST-DEP-01 Only the DNS conversion has tests
- **Severity:** Medium
- **Rules:** FR-49, FR-19
- **Where:** [`DNSSettingsConversionTests.swift`](../../../deployment/Tests/DNSSettingsConversionTests/DNSSettingsConversionTests.swift#L8)
- **Evidence:** 11 tests with behaviour-sentence names, typed assertions and no sleeps. Nothing covers `DeploymentController`, `DeploymentActivator`, `generate.py`, `verify.py`, `build.py` or the shell scripts. The three conformers of `SystemExtensionActivating` (this activator and two app types) share no contract suite.
- **Why it matters:** the activation and uninstall logic and the trust configuration have only an after-the-fact layout check that needs a 5 to 10 minute Xcode build.
- **Fix direction:** fakes behind the new ports for controller tests, pure-function tests for the generator, and a shared contract suite for activators.

#### TST-DEP-02 The generator's output is not pinned
- **Severity:** Medium
- **Rules:** FR-23, FR-49
- **Where:** [`generate.py:19-48`](../../../deployment/generate.py#L19)
- **Evidence:** the Info.plists, entitlements, launchd plist and settings template are written straight to `Config/` with no golden file. `verify.py` checks selected keys of the built result, not the full generated content.
- **Why it matters:** a changed pin, entitlement or Mach service shows up only if `verify.py` happens to assert that exact key.
- **Fix direction:** return each generated document as a value and compare it with a checked-in golden file in a test that does not need Xcode.

#### TST-DEP-03 The conversion is tested in a different compile context than it ships in
- **Severity:** Low
- **Rules:** FR-04, FR-49
- **Where:** [`Package.swift:8-12`](../../../deployment/Package.swift#L8), [`DNSSettingsConversion.swift:4-6`](../../../deployment/Sources/DNSSettingsConversion.swift#L4)
- **Evidence:** the tests import a SwiftPM module with `@testable import FilterPlatform` under `#if SWIFT_PACKAGE`. The shipped build compiles the same source file loose into the app target next to `DNSProxySettings.swift`. The `exclude` list and the `sources:` list in the manifest overlap. All tests use XCTest.
- **Why it matters:** the same lines run, but in a different module configuration, so a visibility or ordering difference would not show in the tests.
- **Fix direction:** one module for both builds (DIP-DEP-01), and Swift Testing.

### 4.8 Defects

#### BUG-DEP-01 `verify.py` records that no executable was launched, but it runs the built daemon
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-45, FR-37
- **Where:** [`verify.py:2`](../../../deployment/verify.py#L2), [`:42`](../../../deployment/verify.py#L42), [`:156-157`](../../../deployment/verify.py#L156), [`README.md:12`](../../../deployment/README.md#L12)
- **Trace:** the docstring says "without running them" and the result carries `'limitations': ['No executable was launched.', ...]`. Line 156 runs `subprocess.run([str(binaries['daemon']), '--validate-settings', str(settings_copy)], ...)`. The daemon only parses and validates (no Keychain, no listener), and the copy is in a temporary directory with mode 0600, so the run is safe.
- **Outcome:** the saved verification JSON and the README overstate what was not done.
- **Fix direction:** state the one allowed execution in the docstring and in `limitations`, or replace the run with a documented, separate step.

#### BUG-DEP-02 The build number written by `build.py` cannot be read by the updater
- **Verdict:** Latent. **Severity:** Medium
- **Rules:** FR-40
- **Where:** [`build.py:19`](../../../deployment/build.py#L19), [`generate.py:14`](../../../deployment/generate.py#L14), [`generate.py:21`](../../../deployment/generate.py#L21), consumer [`BundleSecurity.swift:17`](../../../app-updater/Sources/OpenConnectionUpdater/BundleSecurity.swift#L17)
- **Trace:** `build.py` builds `--build-number` from the stamp as `20261028.1238` (the regex at `generate.py:14` allows up to three dotted numbers). `generate.py` writes it as `CFBundleVersion`. The updater reads `CFBundleVersion` as `Int` or an integer string, so a dotted value is unreadable and the controller cannot be configured (BUG-UPD-04).
- **Outcome:** every app produced by `build.py` is permanently "not updatable". It is latent because the shipped feed URL is empty.
- **Fix direction:** define the build-number format once (an integer the updater compares and the OS accepts for extension replacement) and test both sides.

#### BUG-DEP-03 The activator reports Endpoint Security as unavailable in every build, and nothing can activate it
- **Verdict:** Confirmed. **Severity:** Low
- **Rules:** FR-04, FR-47
- **Where:** [`DeploymentActivator.swift:47`](../../../deployment/Sources/DeploymentActivator.swift#L47), [`:55`](../../../deployment/Sources/DeploymentActivator.swift#L55), [`DeploymentController.swift:104`](../../../deployment/Sources/DeploymentController.swift#L104), [`generate.py:11`](../../../deployment/generate.py#L11), [`:120-123`](../../../deployment/generate.py#L120)
- **Trace:** `generate.py` includes the Endpoint Security extension unless `--no-endpoint-security` is passed. `state(of: .endpointSecurity)` always returns `.unavailable("this build has no Endpoint Security extension.")`, and `activate(.endpointSecurity)` returns that state without calling the controller. `activateEndpointSecurity()` has no caller.
- **Outcome:** a build with the extension shows it as unavailable and the user has no way to start it. The message is false for such a build.
- **Fix direction:** derive availability from the bundle (does it contain the extension) and call the controller, or delete both paths until the entitlement exists.

#### BUG-DEP-04 `uninstallAll` unregisters the daemon after a fixed 3 seconds, whether or not the extensions have stopped
- **Verdict:** Plausible. **Severity:** Medium
- **Rules:** FR-39
- **Where:** [`DeploymentController.swift:225-246`](../../../deployment/Sources/DeploymentController.swift#L225), [`:233-239`](../../../deployment/Sources/DeploymentController.swift#L233)
- **Trace:** the doc comment promises an order "that can never leave connections blocked", with the daemon last "so no running filter is ever left without its service". The function submits the deactivation requests, which macOS may hold for user approval, then sleeps 3 seconds and unregisters the daemon. The requests complete later through the delegate.
- **Outcome:** if approval takes longer than 3 seconds (the normal case, since the user must click), the daemon goes away while the filter extension is still active. What the filter then does depends on its fail-open or fail-closed behaviour, which I did not trace here. The code comment itself says "the filter fails open either way".
- **Fix direction:** unregister the daemon only after every deactivation request has completed or failed, by awaiting the delegate callbacks.

#### BUG-DEP-05 The daemon step is marked completed right after `register()`, before approval
- **Verdict:** Plausible. **Severity:** Low
- **Rules:** FR-05, FR-06
- **Where:** [`DeploymentController.swift:88-93`](../../../deployment/Sources/DeploymentController.swift#L88), [`:62-67`](../../../deployment/Sources/DeploymentController.swift#L62)
- **Trace:** `registerPolicyDaemon` calls `try SMAppService.daemon(...).register()`, sets `daemonStep = .completed` and then writes a status saying "macOS may require approval". `refreshInstalledState` maps `.requiresApproval` to `.awaitingApproval`, but only when `daemonStep == .idle`, which it no longer is.
- **Outcome:** if `register()` returns without throwing while approval is pending (which depends on `SMAppService` behaviour I could not check), the UI shows the daemon as active until the app restarts.
- **Fix direction:** set the step from `SMAppService.status` after `register()`.

## 5. What is good and must be kept

| Keep | Why | Evidence |
|---|---|---|
| Thin extension entry points that only start the process | No logic in the entry points, and the ES one fails loudly. | [`FilterMain.swift`](../../../deployment/Sources/FilterMain.swift#L1), [`EndpointSecurityMain.swift:9-17`](../../../deployment/Sources/EndpointSecurityMain.swift#L9) |
| Explicit user-action entry points, none run at launch | No silent activation of a system extension. | [`DeploymentController.swift:14-15`](../../../deployment/Sources/DeploymentController.swift#L14) |
| Replacement limited to the app's own two extensions | A newer extension from another source cannot replace ours. | [`DeploymentController.swift:133-137`](../../../deployment/Sources/DeploymentController.swift#L133) |
| Signing-metadata gate before any activation | An unsigned build refuses to try. | [`DeploymentController.swift:113-118`](../../../deployment/Sources/DeploymentController.swift#L113) |
| Uninstall removes configurations before extensions and reports every problem | The intended order and an honest summary. (The timing needs fixing.) | [`DeploymentController.swift:225-246`](../../../deployment/Sources/DeploymentController.swift#L225) |
| DNS conversion rejects bad input instead of dropping it, with tests | A dropped private-name exception would send the name to a public resolver. | [`DNSSettingsConversion.swift:27-39`](../../../deployment/Sources/DNSSettingsConversion.swift#L27), [`DNSSettingsConversionTests.swift:44-52`](../../../deployment/Tests/DNSSettingsConversionTests/DNSSettingsConversionTests.swift#L44) |
| `verify.py` cross-checks the settings template, plists, launchd job and runs the daemon's own validator | One owner (the daemon) for the settings rules, plus a layout check against it. | [`verify.py:140-158`](../../../deployment/verify.py#L140) |
| Least-privilege assertions (ES not in the filter or host, observe-only events) | Guards an architectural promise cheaply. | [`verify.py:97-118`](../../../deployment/verify.py#L97) |
| Key never appears in a process argument list | `security -i` reads the command from stdin. | [`install-local.sh:32-35`](../../../deployment/install-local.sh#L32) |
| Re-runnable install, exit on first error, root check | Safe repeat runs. | [`install-local.sh:9-10`](../../../deployment/install-local.sh#L9), [`:18`](../../../deployment/install-local.sh#L18) |
| Test-only package isolating the one testable piece | The conversion is unit-tested without Xcode. | [`Package.swift:3-6`](../../../deployment/Package.swift#L3) |
| Stable hash-derived IDs for generated copy phases | Reproducible project output. | [`generate.py:142`](../../../deployment/generate.py#L142) |

## 6. Rule verdicts for this area

| Rule | Status | Evidence |
|---|---|---|
| FR-01 | Partial | `DeploymentController` owns state for four components (SRP-DEP-03). |
| FR-02 | Open | 19 stored properties, no recorded exception. |
| FR-03 | Partial | The conversion is pure. `activate` and `generate.py` mix decide and do (SRP-DEP-04, SRP-DEP-01). |
| FR-04 | Partial | Trust identifiers retyped in many files (CC-DEP-02), proxy settings published twice (ISP-DEP-01). |
| FR-05 | Partial | `DeploymentStep` is an enum. `*Status` strings run parallel to it (SRP-DEP-03). |
| FR-06 | Partial | Daemon step set before approval (BUG-DEP-05). |
| FR-07 | Partial | Settings travel through a callback property and a settable variable (ISP-DEP-01). |
| FR-08 | N/A | No views in this folder. |
| FR-09 | Supported | No getter writes state. |
| FR-10 | Supported | No domain types here. |
| FR-11 | Open | `generate.py` seven jobs, `verify.py` flat checklist, `DeploymentController` four components (SRP-DEP-01 to SRP-DEP-03). |
| FR-12 | N/A | No screens. |
| FR-13 | Partial | One `default:` over the app enum `ActivationComponent` ([`DeploymentActivator.swift:82`](../../../deployment/Sources/DeploymentActivator.swift#L82)). The other `default:` is over `SMAppService.Status`, a framework enum. |
| FR-14 | Open | Six hand-kept module lists and per-file source lists (OCP-DEP-01, OCP-DEP-02). |
| FR-15 | N/A | No JavaScript vocabulary. |
| FR-16 | N/A | Not a data source. |
| FR-17 | N/A | No cross-cutting duties. |
| FR-18 | N/A | No reusable components. |
| FR-19 | Open | Three conformers of `SystemExtensionActivating`, no contract suite (TST-DEP-01). |
| FR-20 | Partial | Uninstall removes configuration and history without scope or confirmation (CC-DEP-06). |
| FR-21 | Supported | No protocol extension in this folder. |
| FR-22 | N/A | No identity types. |
| FR-23 | Open | Generated plists, entitlements and settings template are persisted formats with no golden tests (TST-DEP-02). |
| FR-24 | Supported | 0 `@unchecked Sendable` and no `nonisolated(unsafe)`. `@preconcurrency` on the delegate conformance only. |
| FR-25 | Partial | The activator reads controller internals (ISP-DEP-01). |
| FR-26 | Supported | No protocol of its own. |
| FR-27 | Open | Settable `dnsProxySettings` and `onProxySettings` with no intent method (ISP-DEP-01). |
| FR-28 | Partial | Typed values. `public` is not used. The conversion is loose source, not a module (DIP-DEP-03). |
| FR-29 | Open | The conversion takes UI-package values and is built into the UI target (DIP-DEP-01). |
| FR-30 | Partial | Entry points are thin. The graph is built in provider initializers and a `#if` closure (DIP-DEP-03). |
| FR-31 | Supported | No globals. `Bundle.module` shim is a computed accessor. |
| FR-32 | Open | Platform managers called directly (DIP-DEP-02). |
| FR-33 | Open | `Date()` on two lines, `Task.sleep` for timing (CC-DEP-07). |
| FR-34 | Open | `DNSSettingsConversion` depends on `OpenConnectionKit` (DIP-DEP-01). |
| FR-35 | Open | No ports for the platform providers (DIP-DEP-02). |
| FR-36 | Partial | Conditional compilation forks the production graph (DIP-DEP-03). No sample modes. |
| FR-37 | Open | `NSError` code 1, `"\(error)"` in UI text, `String` failures (CC-DEP-08). |
| FR-38 | Partial | 3 `try?`: one with a comment ([`DeploymentActivator.swift:34`](../../../deployment/Sources/DeploymentActivator.swift#L34)), two sleeps without a cancellation check. |
| FR-39 | Open | Timed sleep hand-off, polling loop, 8 unowned `Task {}` (CC-DEP-07, BUG-DEP-04). |
| FR-40 | Open | Identifiers, paths, keys and the team ID have no registry (CC-DEP-02). |
| FR-41 | Open | Python: 29, 15 and 6 lines over 160, the worst 1,797. Swift: 16 lines over 160 in the controller, 1 in the conversion. |
| FR-42 | Open | Single-letter names in the three Python tools (CC-DEP-01). |
| FR-43 | Partial | `3_000_000_000`, `250_000_000`, `20` are literals ([`DeploymentController.swift:239`](../../../deployment/Sources/DeploymentController.swift#L239), [`DeploymentActivator.swift:22`](../../../deployment/Sources/DeploymentActivator.swift#L22)). |
| FR-44 | N/A | No views. |
| FR-45 | Partial | Many good "why" comments. Several README statements are false (CC-DEP-09). |
| FR-46 | Open | More than 25 English strings in the controller (CC-DEP-08). |
| FR-47 | Open | Dead generator code, `activateEndpointSecurity`, write-only status strings, stale `checkpoint.json` (CC-DEP-03, CC-DEP-09, CC-DEP-11). |
| FR-48 | N/A | No page scripts. |
| FR-49 | Open | One suite of 11 tests for the whole folder, XCTest only (TST-DEP-01 to TST-DEP-03). |

## 7. Proposed fix order for this area

1. **Characterization tests first.** Golden files for every document `generate.py` writes (TST-DEP-02), after turning each into a returned value. Fakes for the controller after the ports exist (TST-DEP-01).
2. **Correct the false evidence statements** (BUG-DEP-01, CC-DEP-09): the `verify.py` limitations and docstring, and the stale README lines. This is text only.
3. **Make `verify.py` fail loudly** (CC-DEP-05): explicit checks instead of `assert`, and in signed mode read the embedded entitlements.
4. **One declaration of identities** (CC-DEP-02): the file `generate.py`, `verify.py`, the scripts and the Swift readers consume. Add the cross-checks against it.
5. **Agree the build-number format with the updater** (BUG-DEP-02, BUG-UPD-04).
6. **Split `generate.py` by responsibility and reformat it** while splitting (SRP-DEP-01, CC-DEP-01, CC-DEP-03, OCP-DEP-01, OCP-DEP-02), and delete the dead package draft. Then do the same for `verify.py` (SRP-DEP-02).
7. **Stop committing the generated Xcode project** or move the copy phases into the XcodeGen spec (CC-DEP-04).
8. **Ports for the platform providers, then split `DeploymentController`** by component with a request registry (DIP-DEP-02, SRP-DEP-03, ISP-DEP-01, BUG-DEP-05).
9. **Replace the sleeps with awaited callbacks** and give tasks owners (CC-DEP-07, BUG-DEP-04).
10. **Move the DNS value types and the conversion** below the UI package (DIP-DEP-01, DIP-DEP-03, TST-DEP-03, CC-DEP-10).
11. **Harden the scripts** (CC-DEP-06) and **fix the Endpoint Security wiring** (BUG-DEP-03, OCP-DEP-03).
12. **Tidy**: error and status text, `build.py`, `make_frames.py`, evidence files (CC-DEP-08, CC-DEP-11, CC-DEP-12, CC-DEP-13).

## Appendix: size review

| File | Declaration | Code lines | Verdict | Reason |
|---|---|---|---|---|
| `generate.py` | whole file | 144 (about 600 in house style) | split planned | Seven responsibilities. Split by responsibility, not by size (SRP-DEP-01). |
| `verify.py` | whole file | 144 | split planned | Checks grouped by concern over one built-app value (SRP-DEP-02). |
| `DeploymentController.swift` | `DeploymentController` | 247 | split planned | Under the 300-line type trigger, but four components and 19 stored properties. One small type per component, a request registry (SRP-DEP-03). |
| `DeploymentActivator.swift` | `DeploymentActivator` | 76 | one concept | One adapter. Only the wait loop changes (CC-DEP-07). |
| `DNSSettingsConversion.swift` | `DNSProxySettings.init(appSettings:)` | 18 | one concept | One conversion, the module moves (DIP-DEP-01). |
| `design/make_frames.py` | `activity()` | 112 | one concept | One drawn frame. Resource script under FR-11. Named regions are optional (CC-DEP-12). |
| `install-local.sh` | whole file | 30 | one concept | A fixed sequence of setup steps. Verification gaps only (CC-DEP-06). |
