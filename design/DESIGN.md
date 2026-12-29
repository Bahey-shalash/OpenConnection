# OpenConnection design

30 December 2026. This is the design the app is built to. It replaces the review and direction of 28 October 2026, which is in the git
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

**Other programs.** Settings > Security says what programs other than the app may do, until when, and what they did. A rule that a program
suggested waits under Rules > Suggested, shown only when there is one, and Home counts it. It never notifies, because it changes nothing until
the person uses it. The row shows the program's full path, since the name and the maker are only claimed.

The menu bar panel is Home in small. Settings has seven tabs. The welcome has three steps: what it does, turn it on, what happens with new
apps.

## Words

One word for one thing, the same on every page, in the menus and in notifications. The full list is in section 3 of
`docs/standards/glossary.md`.

- **Allow, Ask, Block** are the only verbs for a decision.
- A **question** is what an app's connection waits for.
- A part of macOS has the name of what it does ("Name Lookup, part of macOS"), with its file name one click away. A program that only borrows such
  a file name keeps the file name.
- A technical word shows only where an expert looks for it, and then with a sentence that explains it.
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
- Three page widths: 1040 pt for cards side by side (Home, Blocking), 760 pt for one column, 560 pt for one question or message.
- Every sheet is one `SheetPage`: a title, one sentence that says what it is for, the fields as rows of a card, the problem if there is one,
  and the buttons at the bottom right. Return does what the sheet is for, Escape leaves it.
- A row or a place shows its details in a panel on the right. On the map the panel opens by itself only while at least 420 pt of map stay
  free, or when something is chosen.
- Names on the map stand on a free side of their pin and never cover another name or pin. The most important places keep theirs.
- The app icon is `app/Resources/AppIcon.icon`: a shield with a connection running through it, drawn for this app. macOS makes the light, dark
  and tinted versions from its layers. The welcome draws the same shapes.

## Movement

Movement shows where something came from or went to. It is never decoration, and nothing repeats or moves by itself.

| What | How | Speed |
| --- | --- | --- |
| A fold opens, a choice is ticked, a figure changes | in place, figures roll | quick, 0.15 s |
| A card, a line or a notice comes or goes | fades in and the rest makes room | standard, 0.25 s |
| A warning strip under the toolbar | slides down from the toolbar and back | standard |
| A panel at the side or the bottom | slides in from its own edge | standard |
| A step of the welcome or of restoring a backup | from the right going on, from the left going back | standard |
| The map goes to other places | the camera flies | 0.8 s |

- Changing the page in the sidebar or a tab is instant, as in Apple's own apps: people do it all the time, and an effect there only makes them
  wait. Windows, sheets and menus move the way macOS moves them.
- With Reduce Motion switched on in macOS, nothing moves: every change simply shows.
- `Motion.swift` is the only file that says how things move, and `MotionTests` checks that no other file does.

## Adding something

Ask which of the three questions it answers. If it answers one, it belongs on that page. If it is set once, it belongs in Settings. If only
an expert needs it, it belongs under Advanced. If it fits nowhere, leave it out.
