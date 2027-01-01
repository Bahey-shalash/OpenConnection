# Deployment: project generation, builds, checks and release

This folder turns the Swift packages of the repository into the Xcode project `OpenConnection.xcodeproj` and an app bundle, and
holds the review gate (`check.py`) and the release script. Nothing here installs, registers a daemon or activates a filter:
`build.py` and `verify.py` only build and inspect: they launch nothing except the built daemon, which `verify.py` runs once with
`--validate-settings` (it parses its settings and stops).

## Files

| File | Purpose |
| --- | --- |
| `generate.py` | Writes `project.json` (XcodeGen spec) and `Config/`, runs XcodeGen. Options: `--signing none\|development\|developer-id`, `--team`, `--identity`, `--app-profile`, `--filter-profile`, `--endpoint-security-profile`, `--no-endpoint-security`, `--build-number`. |
| `build.py` | Generates, builds with `xcodebuild` (arm64, macOS), then runs `verify.py`. Modes: `--unsigned`, `--development`, `--signed`. Writes its logs to `Verification/` (ignored by git). |
| `verify.py` | Checks a built `OpenConnection.app`: bundle identifiers, Mach-O format, provider classes, launchd job, forbidden frameworks, identities. `--signed-team` also checks signatures and the developer team, and that an app signed with Developer ID has no developer switches. |
| `check.py` | The review gate: line length, formatter, identities, size report, dead code, Swift Testing only, integration tags, wall-clock use, layering, catalogue, glossary, checklist, tests. |
| `release.py` | Release build with Developer ID, notarisation and stapling, then the disk image and the update zip. |
| `uninstall-local.sh` | Removes the daemon's data folder, its System keychain keys and an older version's `destinations.csv` (see the main README). |
| `identities.json` | The one source of the names the firewall trusts (bundle identifiers, Mach services, launchd label, keychain items, data folder). |
| `review-checklist.json`, `review_checklist.py` | The rule register checked by `check.py --checklist`. |
| `dead-code.py`, `dead-code-allow.txt`, `size-report.py`, `source_rules.py`, `test-census.py` | Helpers used by `check.py`. |
| `Package.swift`, `Sources/`, `Tests/` | A SwiftPM package for the DNS settings conversion and the deployment controller. Its tests run with `swift test --package-path deployment`. |

## Build

```bash
python3 deployment/generate.py --signing development --team <TEAM ID> --no-endpoint-security
python3 deployment/build.py --development --team <TEAM ID> --no-endpoint-security --derived-data <folder outside iCloud>
python3 deployment/build.py --unsigned
```

- `--development` signs with the Apple Development certificate and lets Xcode create the profiles
  (`-allowProvisioningUpdates`). Only for local testing.
- `--signed` (Developer ID) needs `--team`, `--identity`, `--app-profile` and `--filter-profile`. It is not used for
  the builds in this repository yet.
- `--no-endpoint-security` leaves out the Endpoint Security extension. Its entitlement must be granted by Apple, so
  without it the extension cannot run.
- Derived data must be outside an iCloud-synced folder: extended attributes there make code signing fail.

## Developer switches and demonstration content

The app's `OPENCONNECTION_*` environment variables (`../app/README.md`) and its demonstration content are compiled only under the Swift condition
`OPENCONNECTION_DEVELOPMENT`. The daemon goes by it too: without it `--settings` and `--initialize-configuration` take only
`/Library/Application Support/OpenConnection/settings.json`. `generate.py` sets it for every Debug configuration, and with `--signing development`
for Release too, so `build.py --development --configuration Release` keeps them. A distribution build (`build.py --signed --configuration Release`,
which `release.py` runs) does not have it. SwiftPM builds of `app/` and `daemon-host/` always have it; they never ship. The committed
`project.pbxproj` is the development one, without the Endpoint Security extension: make a release with `build.py` or `release.py`, which generate the
project again, never by archiving the committed project.

The generated `deployment/Config/` and `deployment/project.json` are ignored by git; `project.pbxproj` is generated and
committed. Regenerate after adding or moving source files; do not edit it by hand.

## What the bundle contains

- `Contents/MacOS/OpenConnection`: the app (`OpenConnectionKit`, `AgentClient`).
- `Contents/Helpers/openconnection`: the command-line tool, with its own bundle identifier.
- `Contents/Library/SystemExtensions/OpenConnectionFilter.systemextension`: the network filter and DNS proxy. It declares
  two providers (`filter-data` and `dns-proxy`).
- `Contents/Library/SystemExtensions/OpenConnectionEndpointSecurity.systemextension`: only when Endpoint Security is
  included.
- `Contents/Library/LaunchServices/openconnection-daemon`: the daemon that hosts the policy service.
- `Contents/Library/LaunchDaemons/local.openconnection.policy.plist`: the daemon's launchd registration.

The app compiles the packages from their own folders (`policy-core/`, `process-identity/`, `policy-service/`,
`traffic-stats/`, `app/`, `daemon-host/`, `dns-resolver/`, `geo-lookup/`, `app-updater/`, `subscription-updater/`) as
static modules, and the filter extension compiles `filter-platform/`. Their SwiftPM manifests stay the reference for the tests.

## Activation

The app installs and removes its parts only on the user's request. `ActivationModel` asks for the real controller
(`DeploymentController`, through `DeploymentActivator`) on the first install, activate or remove request, never at launch.
macOS asks the user to approve the daemon and each extension. Removing (`uninstallAll`) turns off the filter and the DNS
proxy first, then removes the extensions, and removes the daemon registration last, so connections are never left
without their service.

The daemon writes its own settings on first start (see `daemon-host/README.md`). The app ships no settings file.

## Checks and tests

```bash
python3 deployment/check.py --skip-tests                     # static checks only, no scratch folder needed
python3 deployment/check.py --scratch <folder outside iCloud> # all checks and every package's tests
python3 deployment/check.py --checklist                      # which step enforces each rule
```

Options: `--only identity,geo` (tests of those packages), `--quiet` (summary table), `--unit-only` and
`--integration-only` (skip or run only the `...IntegrationTests` suites). The script refuses to run tests in a folder
inside the repository or in the home folder.

## Release

`release.py` makes the files of a release: a Release build signed with Developer ID (checked by `verify.py`), notarised
and stapled, then a disk image and a zip for the updater. It needs a Developer ID certificate and profiles, notary
credentials stored with `xcrun notarytool store-credentials`, and, for updates, an update key kept outside the repository.
`--rehearse --app <built app> --output <folder>` packs an existing build without signing or uploading. Uploading the
finished files is a separate step done by hand.

```bash
python3 release.py --team TEAM --identity 'Developer ID Application: NAME (TEAM)' --app-profile APP --filter-profile FILTER \
  --notary-profile PROFILE --derived-data <folder> --output <folder> --update-key <key file> \
  --download-base https://HOST/PATH --release-notes https://HOST/NOTES
```

Where the Developer ID certificate is one Apple keeps (Xcode signed in as the team's Account Holder), no certificate, profile or notary
password is needed. This archives with `generate.py --signing development --distribution`, lets `xcodebuild -exportArchive` sign again and
notarise, checks the app with `verify.py` and makes the zip:

```bash
python3 release.py --xcode --team TEAM --derived-data <folder outside iCloud> --output <folder>
```

Release 0.1.0 was made with `--xcode`.

## App icon

`generate.py` adds `app/Resources/AppIcon.icon` (Icon Composer format) to the app as a resource. Xcode builds `Assets.car`
and `AppIcon.icns` from it, and `verify.py` checks that both are in the built app.
