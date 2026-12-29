# OpenConnection design

29 December 2026. This is the design the app is built to. It replaces the review and direction of 28 October 2026, which is in the git
history together with the Figma frames in `figma/` that belonged to it.

## What the app is for

**See what your Mac talks to. Decide once.** OpenConnection works in the background. A person opens it to answer three questions, and Home
answers them in this order:

1. Am I protected?
2. Does anything need me?
3. What is my Mac talking to?

## Principles

| Principle | What it means here | Source |
| --- | --- | --- |
| Match the real world | Apps, sites, places and lists. No "flow", "destination", "operation mode" or "policy service" on a page people use every day. | Nielsen's heuristics 2; `writing.md` |
| Recognise, do not recall | An app has its name and icon, not its path. A state says what it means: "New apps have to ask you before they connect." | Nielsen's heuristics 6 |
| Show the everyday, keep the rest near | Six everyday pages. Rules, History, DNS and System sit under Advanced in the sidebar. | Nielsen's heuristics 8; `sidebars.md` |
| Stay out of the way | The calm answer to a new app is preselected on the first run. Nothing asks twice, and a warning shows only when something is wrong, because people stop reading warnings they see often. | Bravo-Lillo 2014; Vance 2019 |
| Never claim more than is true | Home says "protected" only while the filter, the DNS proxy and the service all work. Every broken state has a Fix It button beside it. | Nielsen's heuristics 1 and 9 |
| Easy to undo | "Forget This Decision", "Unblock", "End". Everything the app installs is listed under System and can be removed there. | Nielsen's heuristics 3 |

`*.md` names are pages of Apple's Human Interface Guidelines.

## Pages

| Page | The question it answers |
| --- | --- |
| **Home** | The three questions above, with the map, what was blocked and which apps are active. |
| **Questions** | Shown only while an app waits for an answer. |
| **Map** | Where do apps connect right now? |
| **Apps** | What may this app do, and where does it go? One choice per app: Ask, Allow, Block. |
| **Blocking** | What is blocked for every app: lists, own sites, and what they stopped. |
| **Profiles** | Different rules for home, work and travel. |
| Advanced: **Rules, History, DNS, System** | Every rule, every place, name lookups, and what is installed. |

The menu bar panel is Home in small. Settings has seven tabs. The welcome has three steps: what it does, turn it on, what happens with new
apps.

## Words

One word for one thing, the same on every page, in the menus and in notifications. The full list is in section 3 of
`docs/standards/glossary.md`.

- **Allow, Ask, Block** are the only verbs for a decision.
- A **question** is what an app's connection waits for.
- **Blocking a site** blocks exactly the site that is named and everything under it, never its neighbours.

## Look

- System components, SF Pro text styles, the system accent colour. The map is the one thing with a look of its own, and it is Apple's map.
- A colour has one meaning and never stands alone: green with ✓ is allowed, red with ✕ is blocked, amber with ? waits for the person. Purple
  is sent, blue is received.
- Verdict colours come in two kinds: `allow`, `deny`, `ask` for words and symbols, which follow the light and dark appearance, and `allowFill`,
  `denyFill`, `askFill` for shapes with white on them, which do not. What lies on the map has fixed colours, because the map is always dark.
- Every pair of colours meets WCAG AA (4.5:1 for text, 3:1 for symbols) in both appearances. `ThemeTests+Contrast.swift` checks it, with no
  exceptions.
- The menu bar item is a template image, so macOS draws it in the menu bar's own colour.
- Motion: the camera flies to a chosen row's places. Nothing else moves by itself.

## Adding something

Ask which of the three questions it answers. If it answers one, it belongs on that page. If it is set once, it belongs in Settings. If only
an expert needs it, it belongs under Advanced. If it fits nowhere, leave it out.
