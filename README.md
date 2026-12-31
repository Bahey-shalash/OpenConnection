<div align="center">
  <img src="docs/images/icon.png" width="144" alt="OpenConnection icon: a red octopus that is also a padlock">

  # OpenConnection

  **See what your Mac talks to. Decide once.**

  A free, native firewall for macOS that shows every connection your apps make, blocks the ones you don't want,
  and stops ads and trackers as soon as their names are looked up.

  ![macOS 15.4+](https://img.shields.io/badge/macOS-15.4%2B-1B3056)
  ![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-1B3056)
  ![Swift 6](https://img.shields.io/badge/Swift-6-E3242B)
  ![No third-party packages](https://img.shields.io/badge/third--party%20packages-0-E3242B)
  ![MIT licence](https://img.shields.io/badge/licence-MIT-1B3056)

  [What it does](#what-it-does) · [Get it running](#get-it-running) · [How it works](#how-it-works) · [Privacy](#what-leaves-your-mac) · [Know the limits](#know-the-limits)
</div>

Your apps talk to far more places than you would guess: analytics, crash reporters, ad networks, update servers. OpenConnection
puts all of it on a map, says it in plain words, and gives you one simple choice per app: **Ask, Allow or Block**.

It works in the background. Set it up once, close the window, and the octopus in your menu bar tells you by its face how things are.

- **No account, no telemetry, no servers of ours.** Everything stays on your Mac.
- **Nothing to pay, nothing locked.** Every feature is in this repository, under the MIT licence.
- **Native through and through.** SwiftUI and Apple's own frameworks, with no third-party packages at all.
- **English and German**, light and dark, with VoiceOver and full keyboard use in mind.

> [!NOTE]
> OpenConnection is young. There is no ready-made download yet, so for now you build it yourself, and it has only been run
> in a virtual test Mac. Please read [Know the limits](#know-the-limits) before you rely on it.

## What it does

### See

- **A live world map** of where your Mac connects, with arcs, places and a traffic chart. Go from the last five minutes to all time,
  zoom into the chart, or click a place to see who talks to it.
- **Every app and every site**, with how much it sent and received, when it was first and last seen, and what was blocked.
- **"Why?" beside a connection.** It names the rule or list that decides, says what would happen without it, and takes you there.
- **Unusual Today** points out apps that suddenly talk to places they never used before. **New Since the Last Update** shows what changed
  after an app updated itself.
- **Helpers unmasked.** "Safari via com.apple.WebKit.Networking" instead of a mystery process.

### Decide

- **Two ways to start.** *Balanced* asks nothing and blocks only what is on your lists. *Strict* lets through only what you allowed, plus Apple's own apps.
- **Questions you can actually answer:** who is asking, who made it, where it wants to go. Allow or block for this site, the whole domain, one port or
  everything; for a minute, until the app quits, or forever.
- **Hard to answer by accident.** Keys do nothing until you turn to the question, held keys are ignored, and another program
  cannot simply click *Allow* for itself.
- **Changed your mind?** Undo, change or forget an answer right after giving it. Too late to answer? It still counts from the next try.
- **Notices a swapped app.** If a signed program you allowed in a question comes back with a different signature, you see before and after, side by side.
- **Full rules when you want them:** app, helper, user, direction, sites, domains, IP ranges, ports, protocol, priority, end date, profile and
  group. Each rule also reads as a plain sentence, and clean-up views find rules that are unused, repeated or left over from deleted apps.
- **Try Your Rules** tests a made-up connection without sending anything.

### Block

- **Ads, trackers and telemetry, for every app at once.** Seven small built-in telemetry lists, plus eleven well-known public lists one click away
  (StevenBlack, OISD, HaGeZi, Peter Lowe, Phishing Army and more), or any list you have an address or a file for.
- **Stopped twice:** once when a name is looked up, like Pi-hole does it, and again when the connection is made. Trackers hiding behind an innocent-looking
  alias are caught too.
- **Exceptions that stay small:** one site, for certain lists or one profile, with an end date if you like.
- **Block Everything** cuts the Mac off with one switch, including connections that are already open.
- **Drag and drop** an app or a site onto *Blocking* and it is blocked.

### Look names up privately

- **Encrypted DNS** over HTTPS, TLS or QUIC, with Cloudflare, Quad9, AdGuard, Google, Mullvad or your own server. You switch it on; it is off at first.
- **A backup server** steps in when the first one fails or takes longer than 200 ms.
- **A live log and dashboard** show which app looked up what, what was blocked and how fast the servers answer.

### Live with it

- **An octopus with moods.** It is awake, has crossed eyes when protection is off, squints when it just blocked something and raises a dot when a question waits. One click
  switches protection off and on again; a two-finger click opens the panel.
- **Pauses that end by themselves:** 15 minutes, an hour, or until morning.
- **Profiles for home, work and travel** that follow your Wi-Fi, router or VPN, or a macOS Focus. A Focus can also hold back questions until you are done.
- **Light when it matters.** With no window open and an 85,000-site list on, we measured about 25 MB for the app, 16 to 25 MB for the service and
  6 to 7 MB for the filter. Open windows need more, the map most of all (about 260 MB).
- **Coming from Little Snitch?** Restore a `.lsbackup` file: you see first what will change and what has no counterpart here, and can go back afterwards.
  Lists and rule groups in the `.lsrules` format work too, by their web address.
- **Backups you can trust.** Save everything to one file, look at a restore before it happens, undo it if you don't like it.
- **Leaves cleanly.** Uninstalling keeps your data or erases everything, as you choose.

### For the terminal

The app contains `openconnection`, a complete command-line tool:

```bash
openconnection status
openconnection explain ads.example.com --app /Applications/Safari.app
openconnection rule add deny ads.example.com --subdomains
openconnection log-traffic --top process
openconnection policy-file lists/policy.json --diff
```

- Keep your lists in a folder under version control, look at the exact difference, then apply it.
- Scripts can read and *suggest* rules. Changing anything needs your fingerprint or password, runs out after the time you choose, and is logged.

All commands: [cli/README.md](cli/README.md).

## Get it running

You need a Mac with Apple silicon, Xcode 27 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen) and Python 3.

```bash
git clone https://github.com/Bahey-shalash/OpenConnection.git
cd OpenConnection
python3 deployment/build.py --development --team <TEAM ID> --no-endpoint-security --derived-data <folder outside iCloud>
```

The result is a signed development build in `<that folder>/Build/Products/Debug`. **Running the network filter needs a paid Apple developer account**, because macOS
loads a filter only when it is signed with one. Without an account you can still build everything unsigned and run all tests:

```bash
python3 deployment/build.py --unsigned
swift test --package-path policy-core
```

<details>
<summary><b>The location database for the map</b></summary>

The map places servers with the free DB-IP City Lite database. It is too big for the repository, so a fresh build has no places until you
add it. Download the current "IP to City Lite" CSV from [db-ip.com](https://db-ip.com/db/download/ip-to-city-lite), then:

```bash
cd geo-lookup
swift run -c release geo-build --input dbip-city-lite-<YYYY-MM>.csv.gz --month <YYYY-MM> --output Data/geoip.ocgeo
```

Build the app again afterwards. More in [geo-lookup/README.md](geo-lookup/README.md).
</details>

<details>
<summary><b>Working in Xcode</b></summary>

Generate the project first, then open `OpenConnection.xcworkspace`. Run it again after adding or moving source files:

```bash
python3 deployment/generate.py --signing development --team <TEAM ID> --no-endpoint-security
```

`--no-endpoint-security` leaves out an optional, unused extension whose permission Apple grants separately.
</details>

### First start

Open the app and follow the three steps of the welcome. macOS then asks you to approve two things:

1. **The background service**, which holds your rules and history.
2. **The network filter and DNS proxy**, under System Settings > General > Login Items & Extensions. Until you allow it, nothing is filtered.

**If something goes wrong:** switch the filter off in System Settings > Network > Filters. That alone brings your connections back.

<details>
<summary><b>Removing it completely</b></summary>

In the app, open **System** and choose **Uninstall OpenConnection**. macOS asks you to approve each removal.

- *Uninstall* keeps your rules, settings, history and backups for later.
- *Uninstall and Erase Everything* deletes those too, with the service's folder and its keys.

Then move the app to the Trash. If the app is already gone, an administrator can clean up from this repository:

```bash
sudo deployment/uninstall-local.sh
```

It shows what it will delete and asks first. The app's own files in `~/Library/Application Support/OpenConnection` stay.
</details>

## How it works

```mermaid
flowchart LR
  P([Any app]) -->|new connection| F[Network filter]
  P -->|name lookup| D[DNS proxy]
  F <-->|may it?| S[Background service<br/>who is it, which rule]
  D <-->|is it blocked?| S
  S <-->|questions, rules, history| A[App and command line]
  S --- K[(Encrypted rules<br/>and history)]
  D -->|DoH, DoT, DoQ or system DNS| R([DNS server])
```

macOS hands every new connection to the **filter**, which holds it for a moment and asks the **background service**. The service works out which program it really is
from the system's own process tokens and code signature, not from a name the program claims. It then applies your rules, and asks you if none fits and you want to be asked. Protection does not depend on the app being open.

| Part | What we care about |
| --- | --- |
| **Rules engine** | One engine for connections and names, so the two cannot disagree. A 150,000-name list takes about 6 MB, and deciding a name takes about 2 millionths of a second (measured on the engine alone) |
| **Identity** | Signed programs are recognised by developer and signature, so an update keeps its rules and a look-alike does not inherit them |
| **Service** | Accepts only its own signed app, tool and filter. Rules and history are encrypted with AES-256-GCM, the key is in the System keychain |
| **Recovery** | Notices when it hangs, starts again after a crash, and steps back from a change that keeps crashing it, without ever opening what you closed |
| **DNS** | Our own DoH (HTTP/2), DoT and DoQ client, with certificate pinning if you want it |
| **Tests** | More than 4,000, about as much test code as product code, including damaged-input tests for whatever reads files and network data |

The behaviour everything is tested against is written down in [invariants.md](docs/standards/invariants.md), and the design in [DESIGN.md](design/DESIGN.md).

<details>
<summary><b>Find your way around the repository</b></summary>

| Folder | What is in it |
| --- | --- |
| [`app/`](app/) | The SwiftUI app |
| [`policy-core/`](policy-core/) | The rule engine and its file formats |
| [`policy-service/`](policy-service/) | The service that decides, asks and remembers |
| [`policy-wire/`](policy-wire/) | How the app, the tool and the filter talk to the service |
| [`daemon-host/`](daemon-host/) | The background program that runs the service |
| [`filter-platform/`](filter-platform/) | The network filter and DNS proxy extension |
| [`dns-resolver/`](dns-resolver/) | DNS over UDP, TCP, TLS, HTTPS and QUIC |
| [`process-identity/`](process-identity/) | Which program is this, and who signed it |
| [`traffic-stats/`](traffic-stats/) | Traffic charts and connection history |
| [`geo-lookup/`](geo-lookup/) | Where an address is, looked up on your Mac |
| [`subscription-updater/`](subscription-updater/), [`blocklists/`](blocklists/) | Online lists and the built-in ones |
| [`cli/`](cli/) | The `openconnection` command |
| [`app-updater/`](app-updater/) | Signed updates; switched off until there are releases |
| [`endpoint-security/`](endpoint-security/) | An optional extension that is not used yet |
| [`ports/`](ports/) | Clock, files and network behind small interfaces, so tests can replace them |
| [`deployment/`](deployment/) | Building, checking, packaging and removing |
| [`design/`](design/), [`docs/`](docs/) | The design, the rules the code follows, and what is still open |
</details>

## What leaves your Mac

No telemetry, no analytics, no account. Nothing about your apps or rules is sent to us; there is no server to send it to. What does go out:

- **Name lookups**, to the DNS server you already use or the one you choose.
- **Blocklist downloads**, from the lists you pick.
- **Map pictures**, from Apple, while a map is on screen. The *Plot* style needs none.
- **Whatever you click yourself:** a place search, a VirusTotal lookup (a fingerprint, never the file), a web link.

Who gets what, when, and how to switch it off, together with where everything is stored: **[docs/privacy.md](docs/privacy.md)**.

## Know the limits

A firewall is only useful if you know what it does not do. The important ones:

- **It has not been tried on an ordinary Mac yet.** It was tested in a virtual machine on macOS 27 with some of macOS's own protections switched off. A signed, notarised release comes after that check.
- **Fresh out of the box it allows everything that is not on a list.** Choose *Strict* or *Ask* if you want more.
- **If the background service is away, connections go through** unless you changed that in Settings > Security, or are in Block mode or Block Everything. DNS blocking lets names
  through too in that case. This keeps a fault from cutting you off. An update of the filter itself is such a moment: about 22 seconds in our test.
- **An app with its own encrypted DNS** can slip past rules that go by a site's name.
- **Unanswered questions block** after half a minute at most, because macOS does not wait longer.
- **It protects this Mac**, not your whole network, and it cannot stop someone with administrator rights from switching it off.

The full list, with how each thing was checked: [docs/coverage.md](docs/coverage.md) and [open-items.md](docs/standards/open-items.md).

## Taking part

Ideas, bug reports and pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md). If you found a way *past* the firewall, please report it
[privately](SECURITY.md).

**Next up:** a check on a normally protected Mac, a signed download, and `brew install`.

## Credits and licence

OpenConnection is released under the [MIT licence](LICENSE).

- Locations: [IP Geolocation by DB-IP](https://db-ip.com), CC BY 4.0.
- Domain endings: the [Public Suffix List](https://publicsuffix.org), MPL 2.0.
- The online lists belong to their authors and are downloaded from them, never copied into this project.

Details: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

OpenConnection stands on the shoulders of [Little Snitch](https://www.obdev.at/products/littlesnitch/), [LuLu](https://objective-see.org/products/lulu.html) and
[Pi-hole](https://pi-hole.net), which showed how this should feel. The rule order and the backup format follow Little Snitch's, worked out by studying that program, so that rules brought from there act
the same here as far as possible. It is an independent project, not affiliated with or endorsed by them or by any other company named here. Names and
trademarks belong to their owners.
