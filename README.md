<div align="center">
  <img src="docs/images/icon.png" width="144" alt="OpenConnection icon: a red octopus that is also a padlock">

  # OpenConnection

  **See what your Mac talks to. Decide once.**

  A free, native firewall for macOS that shows every connection your apps make, blocks the ones you don't want,
  and stops ads and trackers as soon as their names are looked up.

  ```bash
  brew install --cask bahey-shalash/tap/openconnection
  ```

  ![macOS 15.4+](https://img.shields.io/badge/macOS-15.4%2B-1B3056)
  ![Apple silicon](https://img.shields.io/badge/Apple%20silicon-arm64-1B3056)
  ![Swift 6](https://img.shields.io/badge/Swift-6-E3242B)
  ![No third-party packages](https://img.shields.io/badge/third--party%20packages-0-E3242B)
  ![GPLv3 licence](https://img.shields.io/badge/licence-GPLv3-1B3056)

  [What it does](#what-it-does) · [Memory](#made-to-run-all-day) · [Install](#install) · [How it works](#how-it-works) · [Privacy](#what-leaves-your-mac) · [Know the limits](#know-the-limits)
</div>

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/home-dark.webp">
    <img src="docs/images/home-light.webp" alt="The home page: your Mac is protected, a map of where it connects, what was blocked lately and which apps are active">
  </picture>
  <p><sub>The apps, sites and numbers in these pictures are made up.</sub></p>
</div>

Your apps talk to far more places than you would guess: analytics, crash reporters, ad networks, update servers. OpenConnection
puts all of it on a map, says it in plain words, and gives you one simple choice per app: **Ask, Allow or Block**.

It works in the background. Set it up once, close the window, and the octopus in your menu bar tells you by its face how things are.

- **No account, no telemetry, no servers of ours.** Everything stays on your Mac.
- **Nothing to pay, nothing locked.** Every feature is in this repository, free and open source under the GPLv3.
- **Native through and through.** SwiftUI and Apple's own frameworks, with no third-party packages at all.
- **English and German**, light and dark, with VoiceOver and full keyboard use in mind.

> [!NOTE]
> OpenConnection is young: this is its first release. Please read [Know the limits](#know-the-limits) before you rely on it.

## One app for everything your Mac sends

A firewall, a network monitor and an ad blocker are usually three programs. Here they are one, with one set of rules.

| You want to | OpenConnection |
| --- | --- |
| Decide which app may go online | Ask, Allow or Block, per app, site, port or network |
| See who your Mac talks to | Live map, traffic per app, full history |
| Get rid of ads and trackers | In every app at once, not only in the browser |
| Stop apps from reporting on you | Built-in telemetry lists, on from the start |
| Keep your lookups private | Encrypted DNS, one switch |
| Cut everything off | Block Everything, one click |

It looks after your network privacy. It does not scan files for viruses, so keep macOS's own protections on.

### One app, two conversations

Most apps talk to more than one place at once. One connection does what you asked for. Another may report on you: what you tap, how long you stay,
which Mac you have. That second kind is called **telemetry**, and you rarely see it. Apple's Weather app is a good example:

<img alt="The Weather app opens two connections. The one to weatherkit.apple.com fetches the forecast and is allowed. The one to weather-analytics-events.apple.com reports how the app is used and is blocked, so it is never sent." src="docs/images/two-conversations.svg" width="900">

If a firewall can only switch the whole app off, you lose the forecast too. OpenConnection stops just the second conversation. The app keeps
working, and the report stays on your Mac.

## What it does

### See

- **A live world map** of where your Mac connects, with arcs, places and a traffic chart. Go from the last five minutes to all time,
  zoom into the chart, or click a place to see who talks to it.
- **Every app and every site**, with how much it sent and received, when it was first and last seen, and what was blocked.
- **"Why?" beside a connection.** It names the rule or list that decides, says what would happen without it, and takes you there.
- **Unusual Today** points out apps that suddenly talk to places they never used before. **New Since the Last Update** shows what changed
  after an app updated itself.
- **Helpers unmasked.** "Safari via com.apple.WebKit.Networking" instead of a mystery process.

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/map-dark.webp">
    <img src="docs/images/map-light.webp" alt="The map page: apps with their connections and traffic on the left, arcs to the places they reach, and the details of one app">
  </picture>
</div>

### The octopus in your menu bar

Most days this is all you see of OpenConnection. Its face tells you how things are, and it blinks when that changes.

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-bar-click-dark.webp">
    <img src="docs/images/menu-bar-click-light.webp" width="560" alt="Moving picture: a click on the octopus turns protection off, and a message offers to turn it on again or keep it off for a while. Another click turns it on. A dot shows that an app asks something, and the eyes squint when something was blocked">
  </picture>
</div>

| | |
| --- | --- |
| **Click** | Turns protection off, and on again. A message says so right away, with *Turn On* beside it, in case you slipped |
| **Click with two fingers** | Opens the panel: who is talking right now, what was just blocked, Ask, Allow or Block, Block Everything |
| **Pause** | 15 minutes, 1 hour or until morning. Protection comes back by itself |
| **Watch its face** | Awake: protected. Squinting: just blocked something. Wide eyes and a dot: a question waits. Flat eyes: everything is blocked. Crosses and an open lock: off |

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/octopus-faces-dark.webp">
    <img src="docs/images/octopus-faces-light.webp" width="846" alt="The nine faces of the octopus: protected, just blocked, question, blocks all, allows new, blocks new, partly on, off and broken">
  </picture>
</div>

Prefer the panel on a plain click? That is one setting. The traffic speed can stand beside the octopus too.

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/menu-bar-panel-moving-dark.webp">
    <img src="docs/images/menu-bar-panel-moving-light.webp" width="372" alt="Moving picture: the panel under the octopus opens with the protection switch, Ask, Allow or Block, traffic and what was blocked. Block Everything stops every connection and is undone again">
  </picture>
</div>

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

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/question-dark.webp">
    <img src="docs/images/question-light.webp" width="420" alt="A question: Marble Chess wants to connect to scores.marblechess.example. Block or Allow, for how long, and how much">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/apps-dark.webp">
    <img src="docs/images/apps-light.webp" alt="The Apps page: one app with its Ask, Allow or Block choice, new sites since its last update, and every site it talks to">
  </picture>
</div>

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/rules-dark.webp">
    <img src="docs/images/rules-light.webp" alt="The Rules page: every rule in a plain sentence, grouped by app, and the details of one rule on the right">
  </picture>
</div>

### Block ads, trackers and telemetry

Pick a list, switch it on, done. It counts for **every app**, not only for your browser: games, mail, news apps and the system itself.

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/add-list-sheet-dark.webp">
    <img src="docs/images/add-list-sheet-light.webp" width="520" alt="Add a List: ad and tracker lists first, then lists against malware and scams, each with an Add button, and a field for a web address">
  </picture>
</div>

| Lists you can switch on | What they stop |
| --- | --- |
| **StevenBlack**, **OISD Small**, **HaGeZi Multi**, **Peter Lowe** | Ads and trackers, from about 3,500 to 200,000 sites |
| **Phishing Army**, **HaGeZi Threats**, **HaGeZi Fake Shops** | Password thieves, malware, scams |
| **HaGeZi** for Apple, Microsoft and Amazon | What devices and programs report to their makers |
| **HaGeZi Encrypted DNS** | Apps that look names up on their own to get around your lists. Stops iCloud Private Relay too |
| **Seven built-in lists** | Analytics, crash reports, and telemetry of Microsoft, Google, Adobe, Apple and others |
| **Your own** | Any list by web address or file, or a single site you type in |

A site you need is blocked? *Why?* names the list that did it, and *Allow* lets that one site through.

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/why-dark.webp">
    <img src="docs/images/why-light.webp" alt="The Blocking page with its lists and switches. Why? is open beside a blocked site and names the list and the entry that block it">
  </picture>
</div>

#### The same lists Pi-hole uses, and your own

[Pi-hole](https://pi-hole.net) made blocklists popular: plain text files with one site per line. The same files work here, without a second
computer in your network. There are three ways to block what you choose:

- **Paste sites.** Copy several into *Sites You Blocked*, all at once. Spaces, commas and new lines are all fine.
- **Use a text file.** Write your own, or take someone else's.
- **Follow a web address.** The list then updates itself.

```text
# my-list.txt
ads.example.com
tracker.example.net      # blocks everything under it too
0.0.0.0 old-style.example.org
```

#### What makes it thorough

- **Stopped twice:** once when a name is looked up, like Pi-hole does it, and again when the connection is made. Trackers hiding behind an innocent-looking
  alias are caught too.
- **Exceptions that stay small:** one site, for certain lists or one profile, with an end date if you like.
- **Block Everything** cuts the Mac off with one switch, including connections that are already open.
- **Drag and drop** an app or a site onto *Blocking* and it is blocked.

### Look names up privately

- **Encrypted DNS** over HTTPS, TLS or QUIC, with Cloudflare, Quad9, AdGuard, Google, Mullvad or your own server. You switch it on; it is off at first.
- **A backup server** steps in when the first one fails or takes longer than 200 ms.
- **A live log and dashboard** show which app looked up what, what was blocked and how fast the servers answer.

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/dns-dashboard-dark.webp">
    <img src="docs/images/dns-dashboard-light.webp" width="640" alt="The DNS dashboard: lookups, blocked, failed and average time, with the sites blocked most">
  </picture>
</div>

### Live with it

- **Profiles for home, work and travel** that follow your Wi-Fi, router or VPN, or a macOS Focus. A Focus can also hold back questions until you are done.
- **Coming from Little Snitch?** Restore a `.lsbackup` file: you see first what will change and what has no counterpart here, and can go back afterwards.
  Lists and rule groups in the `.lsrules` format work too, by their web address.
- **Backups you can trust.** Save everything to one file, look at a restore before it happens, undo it if you don't like it.
- **Leaves cleanly.** Uninstalling keeps your data or erases everything, as you choose.

<div align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/profiles-dark.webp">
    <img src="docs/images/profiles-light.webp" width="720" alt="The Profiles page: Always, Café Wi-Fi, Home and Work, each with its own rules and its own answer for new apps">
  </picture>
</div>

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

## Made to run all day

A firewall never stops, so it has to be small. Everything that is only there to look at, the map above all, goes away with the window.

| | App | Service | Filter | Together |
| --- | ---: | ---: | ---: | ---: |
| **Only the menu bar** (the normal case) | 16 MB | 9 MB | 6 MB | **32 MB** |
| Window open, Apps page | 47 MB | 9 MB | 6 MB | 63 MB |
| Window open, Home with its small map | 58 MB | 9 MB | 6 MB | 74 MB |
| Window open, the big live map | 217 MB | 9 MB | 6 MB | 232 MB |

Close the window and most of what it used is given back within ten seconds. In 30 quiet minutes, all three parts together used 1.5 seconds of processor time.

<sub>Measured on 1 January 2027 in a virtual Mac with macOS 27.3 and an ad list of about 85,000 sites switched on. It is the figure
Activity Monitor shows as Memory. Every number is rounded, so a row can seem 1 MB off.
Right after it starts, the service takes up to 23 MB for a short while. After many connections the filter goes up to about 12 MB for a while
(18 MB after 12,000 connections made as fast as possible), then comes down by itself.</sub>

### Does it slow my internet down?

**No. Your downloads don't pass through OpenConnection**, on Wi-Fi or on a cable. Think of someone at the door, not of a checkpoint on the road. When
an app wants to open a connection, OpenConnection answers one question: may it? After a yes, macOS moves the data itself.

- **No detour.** Your traffic isn't sent through another server. OpenConnection is not a VPN.
- **The cost is that first question**, once for each new connection, and a check of each name that is looked up. In our test, opening a
  connection took 1.4 thousandths of a second, question included.
- **Pages can even load less**, because blocked ads and trackers are never downloaded.

In *Ask* mode, a new app waits until you have answered. That is the question waiting for you, not a slow connection.

<sub>Measured on 31 December 2026 in a virtual Mac, with a list of about 85,000 sites switched on. The connections went to a router one step away.
During 200 MB of downloads, at about 3 MB per second, the filter used 0.02 seconds of processor time and the service 0.09.</sub>

## Built not to fail

A firewall that breaks either cuts you off or leaves you open. So OpenConnection expects things to go wrong and has an answer ready. We broke it
on purpose to check:

| What we did | What happened |
| --- | --- |
| Killed the service while connections kept coming | A new one was started within 0.1 seconds. None of the 21 connections made after that failed; the slowest took 1.2 seconds |
| Froze the service | It was noticed and replaced after 18 seconds. New connections wait that long |
| Damaged the file with the rules | The exact copy beside it took over. No rule was lost, ads stayed blocked |
| Crashed it three times in a row with Block Everything on | The Mac stayed closed the whole time |

And when it is worse than that:

- **It still protects you when the app is closed or has crashed.** The window is only the window. The filter and the service do the work.
- **It gets out of a crash loop.** If the service keeps crashing, it goes back to the rules from before your last change, then starts without the long
  lists, and tells you so.
- **It never saves half a file.** Rules are replaced in one step, with an exact copy and earlier versions beside them.
- **A broken list does no harm.** If a download fails or is damaged, the last good version stays on.
- **There is a way out.** One switch in System Settings turns the filter off, even if nothing else works.

More than 4,000 automatic tests stand behind this, many of them with damaged files and broken network data. What it does *not* cover, such as the
moments when connections go through unchecked, is in [Know the limits](#know-the-limits).

## Install

You need macOS 15.4 or later on a Mac with Apple silicon. With [Homebrew](https://brew.sh):

```bash
brew install --cask bahey-shalash/tap/openconnection
```

Without Homebrew, take the zip from the [latest release](https://github.com/Bahey-shalash/OpenConnection/releases/latest) and move the app to your
Applications folder. Both are the same app, signed and checked by Apple (notarised).

To update, run `brew upgrade --cask openconnection`. Your rules and what you allowed in macOS stay as they are. Without
Homebrew, download the new zip and replace the app.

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

Then run `brew uninstall --cask openconnection`, or move the app to the Trash if you installed it without Homebrew. The step in the app comes first
because macOS only lets an app remove its own network filter. If the app is already gone, an administrator can clean up from this repository:

```bash
sudo deployment/uninstall-local.sh
```

It shows what it will delete and asks first. The app's own files in `~/Library/Application Support/OpenConnection` stay.
</details>

## Build it yourself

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

## How it works

<img alt="How a connection is decided. An app looks up a name, and the DNS proxy asks the background service whether it is blocked. The app then opens a connection, and the network filter asks the service who the program is and which rule fits. If no rule fits, the service asks you. Rules and history are stored encrypted on disk." src="docs/images/how-it-works.svg" width="900">

Say Chess wants to go online. It looks up a name **(1)**, and the **DNS proxy** asks whether that name is blocked **(2)**. Then Chess opens the connection **(3)**.
macOS hands it to the **network filter**, which holds it for a moment and asks the **background service** **(4)**. The service works out which program it really is
from the system's own process tokens and code signature, not from a name the program claims. It then applies your rules, and asks you if none fits and you want to be asked **(5)**.
Protection does not depend on the app being open.

| Part | What we care about |
| --- | --- |
| **Rules engine** | One engine for connections and names, so the two cannot disagree. A 150,000-name list takes about 6 MB, and deciding a name takes about 2 millionths of a second (measured on the engine alone) |
| **Identity** | Signed programs are recognised by developer and signature, so an update keeps its rules and a look-alike does not inherit them |
| **Service** | Accepts only its own signed app, tool and filter. Rules and history are encrypted with AES-256-GCM, the key is in the System keychain |
| **Recovery** | Notices when it hangs, starts again after a crash, and steps back from a change that keeps crashing it |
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
| [`app-updater/`](app-updater/) | Signed updates inside the app; switched off, Homebrew does the updates |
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

- **It is new.** Installing, updating, blocking and removing were checked on macOS 27 with all of macOS's protections on, in a virtual Mac. Earlier
  versions of macOS have not been tried.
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

## Credits and licence

Copyright © 2026-2027 Bahey Shalash. OpenConnection is free and open source under the [GNU General Public License, version 3](LICENSE) only
(GPL-3.0-only).

- You may use it for anything, study it, change it and pass it on. If you pass it on, changed or not, the people who get it must get the source
  code too, under the same licence.
- Want to use the code in a closed product? Ask for a separate licence by opening an
  [issue](https://github.com/Bahey-shalash/OpenConnection/issues/new/choose).

Not everything you see is ours:

- The map in the pictures and in the app belongs to Apple and its data providers. It is not covered by OpenConnection's licence.
- Locations: [IP Geolocation by DB-IP](https://db-ip.com), CC BY 4.0.
- Domain endings: the [Public Suffix List](https://publicsuffix.org), MPL 2.0.
- The online lists belong to their authors and are downloaded from them, never copied into this project.

Details: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

OpenConnection stands on the shoulders of [Little Snitch](https://www.obdev.at/products/littlesnitch/), [LuLu](https://objective-see.org/products/lulu.html) and
[Pi-hole](https://pi-hole.net), which showed how this should feel. The rule order and the backup format follow Little Snitch's, so that rules brought from there act
the same here as far as possible. It is an independent project, not affiliated with or endorsed by them or by any other company named here. Names and
trademarks belong to their owners.
