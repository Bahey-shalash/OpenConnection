# OpenConnection design review and direction

28 October 2026. Reviewed against Apple's Human Interface Guidelines (pages pulled June to September 2026) with the
apple-design skill. Platform: macOS 26/27, SwiftUI. The Figma frames in `figma/` are the target for the next build.

## Design review

### Summary

Needs work. Every feature is there, but it is spread over six windows (main, Network Monitor, DNS Dashboard, DNS Log,
Control Center, Settings), and the main sidebar is three levels deep. The product's thesis, "see what your Mac talks to
and decide", is not the first thing the app shows. The map is the one thing people remember, and it lives in a second
window.

### Critical

- **What**: the map's docked pills are cut off at the window edge when My Location is near it (the "Local Network"
  pill loses its leading half), and the line no longer meets the pill.
  **Why**: `layout.md › Best practices`: "Align elements to make them easier to scan". A clipped control is also a
  smaller hit target (`accessibility.md › Offer sufficiently sized controls`).
  **Fix**: clamp each pill by its own width (leading edge at least 12 pt inside the open map area), and draw the line
  to the pill's top centre.
- **What**: verdicts are told by colour alone in several places (green or red arcs, ring colours on pins, the red
  count in Recently Denied).
  **Why**: `color.md › Inclusive color`: "Avoid relying solely on color to differentiate between objects, indicate
  interactivity, or communicate essential information."
  **Fix**: denied arcs are dashed, denied pins carry an ✕ glyph, and counts read "3 denied", not a bare red 3.

### Improvements

- **High: one window, not six.** `designing-for-macos.md › Best practices`: "present more content in fewer nested levels
  and with less need for modality". The Network Monitor becomes the main window's **Activity** section. The DNS
  dashboard and log become the **DNS** section. Destinations becomes a section. Separate windows stay available from
  View › Open in New Window for people who want them.
- **High: two sidebar levels at most.** `sidebars.md › Best practices`: "In general, show no more than two levels of
  hierarchy in a sidebar." Rule categories (Active, Denied, Recently Used, Unapproved…) move into a scope bar above the
  Rules table. Individual blocklists and rule groups stop being sidebar rows: they are rows in their own sections.
- **High: global state lives in the toolbar.** The filter switch, the mode and the profile are app-wide and change
  often, so they belong in the toolbar of every section, not in the sidebar's header or the Overview page.
  `toolbars.md`: frequently used commands belong in the toolbar. The mode gets plain names:
  "Ask", "Allow", "Block" for connections no rule covers.
- **High: the menu bar item uses colour.** `the-menu-bar.md › Menu bar extras`: icons "use black and clear colors to
  define their shapes; the system can apply other colors". Keep the rate meters (that is the point of the item) but
  offer a template symbol style and use it automatically when the menu bar is in a tinted or high-contrast state.
- **Medium: alerts teach.** The connection alert shows what LuLu shows: the program's signer, its parent processes,
  and a VirusTotal lookup that opens the browser (nothing is uploaded). Buttons say what happens: "Allow" and "Deny",
  with the scope (host, domain, any) and the duration (once, until quit, always) as pop-up buttons, not radio lists.
  `alerts.md › Create succinct, logical button titles`.
- **Medium: settings shrink.** `settings.md › Minimize the number of settings you offer`. Nine panes become six
  (General, Monitor, Alerts, DNS, Security, Advanced). Task-specific options (map style, columns, time range) stay in
  their view, as `settings.md` asks.
- **Medium: nothing critical at the bottom.** `windows.md`: "Avoid putting critical information or actions in a bottom
  bar". The monitor's status line and the map attribution stay at the bottom; the traffic chart moves into the
  inspector's Summary.

### Craft notes

- **Point of view.** The design is remembered by one thing: the map with its arcs from this Mac, joined to the pills
  for places that have no coordinates. Everything else is quiet system chrome so the map can carry the identity.
- **Colour has one meaning each.** Purple is always "sent", blue always "received", green "allowed", red "denied",
  orange "waiting for you". The accent colour is the system's.
- **Typography.** SF Pro text styles only; SF Mono for addresses, ports and rates so columns line up.

### What works

- The ✕/✓ verdict chip on every row: one click to decide, readable at a glance. Keep it.
- The floating glass inspector over the map, with the camera framing places in the uncovered part.
- Rows that read "Safari via com.apple.WebKit.Networking", and the activity strip per row.

## Direction

**Thesis**: a quiet window onto what your Mac talks to, where every row is a decision you can make in one click.

**Tokens** (dark values; light values are the system's semantic colours):

| Role | Light | Dark | On surface |
| --- | --- | --- | --- |
| Sent | #8E4FE0 | #B98AFF | 4.83:1 on #FFFFFF, 6.45:1 on #1E1E20 (computed) |
| Received | #1F6FE0 | #66A8FF | 4.76:1 on #FFFFFF, 6.82:1 on #1E1E20 (computed) |
| Allowed | system green | system green | always with ✓ |
| Denied | system red | system red | always with ✕ or a dashed line |
| Waiting | system orange | system orange | always with a bell |

**Layout** (main window, regular width):

```
┌ toolbar: [sidebar] Activity   [● Filter on] [Ask|Allow|Block] [Profile ▾]   [Block All]  [Search] ┐
├────────────┬──────────────────────┬──────────────────────────────────────────────┬─────────────┤
│ Monitor    │ All Allowed Denied ⇄  │                                              │  Inspector  │
│  Activity  │ ▾ VSCodium      ▂▅ ✕✓ │            map with arcs and pins            │  (glass,    │
│  Destin.   │   ▾ via ssh     ▂  ✕✓ │                     ◉ My Location            │  floating)  │
│ Protection │      example.edu    ▂  ✕✓ │                     │                        │             │
│  Rules     │ ▸ Safari        ▅▇ ✕✓ │              [Local Network 253]             │             │
│  Blocklists│ ▸ macOS         ▂▂ ✕✓ │              [Private Relay 1]               │             │
│  DNS       │                       │                                              │             │
│ Setup      │                       │                                              │             │
│  Profiles  │                       │                                              │             │
│  Status ●  │                       │                                              │             │
└────────────┴──────────────────────┴──────────────────────────────────────────────┴─────────────┘
```

At compact widths the sidebar collapses (`sidebars.md › Desktop`) and the inspector becomes a column.

**Signature**: the map. **Motion**: one moment only, the camera flying to a selected row's servers.

## Feature coverage (LuLu and Little Snitch)

| Feature | LuLu | Little Snitch | OpenConnection |
| --- | --- | --- | --- |
| Alert on new connections, per-program rules | yes | yes | yes |
| Allow Apple programs automatically | yes | yes (system rules) | being added (service) |
| Allow apps installed before setup | yes | no | being added (app) |
| Block all traffic (kill switch) | yes (block mode) | no | being added (service) |
| Passive / silent modes | yes | yes | yes |
| Process tree and signer in the alert | yes | partly | being added |
| VirusTotal lookup | yes | no | being added (opens the browser) |
| Blocklists, subscriptions | yes | yes | yes, plus built-in telemetry lists |
| DNS-level blocking (Pi-hole) | no | no | yes |
| Network Monitor, map, traffic history | no | yes | yes |
| Profiles, per-profile blocklists | no | yes | yes |
| Encrypted DNS | no | yes | yes |
| Command-line tool | no | yes | yes |
| Destinations CSV | no | no | yes |
