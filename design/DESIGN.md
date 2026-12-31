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
| Recognise, do not recall | An app has its name and icon, not its path. A state says what it means: "Apps you have not decided about have to ask you before they connect." | Nielsen's heuristics 6 |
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

**The menu bar** is where the app lives. Its octopus says by its face what protection does: awake, crossed eyes and an open lock when it is
off, a dot when a question waits. A click takes the shortest way: off, on again, or to what waits. Turning protection off says so right under
the octopus and offers the way back, because a click can be a slip. A click with two fingers opens the panel, which is Home in small. Someone
who does not want the easy click turns it off in Settings.

Settings has seven tabs. The welcome has three steps: the idea in one example, Balanced or Strict, turn it on. It can be left at any step, and
Help > Welcome to OpenConnection and Settings > General bring it back.

**Explanations.** Every page has the same quiet ⓘ in the toolbar, beside its title, so it never moves. It explains the page to someone who has never
heard of the subject, in two short layers: what the word means, with an everyday comparison, and what the page does. The same button stands
beside the few hard words in Settings, sheets and questions. All of it is at most 90 words, lives in `HelpTopic.swift`, and never opens by itself.
A new page gets a topic there (the compiler asks for it). ⓘ means an explanation and nothing else: the inspector has its own symbol.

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
- The menu bar item is one solid shape in the menu bar's own colour, drawn by macOS. It is red only while protection is off by hand or does not
  work, and the face says the same without the colour.
- Three page widths: 1040 pt for cards side by side (Home, Blocking), 760 pt for one column, 560 pt for one question or message.
- Every sheet is one `SheetPage`: a title, one sentence that says what it is for, the fields as rows of a card, the problem if there is one,
  and the buttons at the bottom right. Return does what the sheet is for, Escape leaves it.
- A row or a place shows its details in a panel on the right. On the map the panel opens by itself only while at least 420 pt of map stay
  free, or when something is chosen.
- Names on the map stand on a free side of their pin and never cover another name or pin. The most important places keep theirs.
- The app icon is `app/Resources/AppIcon.icon`: a padlock that is an octopus, one lock over many connections. It is red on navy with a white
  shackle, in solid colours without gradients, glass or shine. macOS makes the light, dark and tinted versions from its layers. The welcome and the
  About window show the icon itself, so there is no second drawing of it. The menu bar item is the same octopus as a single flat shape (`Octopus.swift`).

## Hands on

How the app answers the hand. A new page follows these before it gets any looks of its own.

- **Take it back, not "Are you sure?".** A change of rules, lists, groups or profiles goes through `ChangeHistory.perform`. Command-Z takes it back,
  and the strip at the bottom of the window offers the same for eight seconds. The app asks first only when there is no way back: more than 5,000
  entries, a list the service sent only in part, the recorded history. Undo never replaces something that was changed again since. What a minus
  button or "Clear" removes in Settings is such a step too.
- **Nothing typed is lost.** A form for something new (New Rule, New Profile, New Rule Group) that is closed or left with Escape comes back as it
  was for as long as the app runs, with "Start Over" beside its buttons (`FormDraft`). Making the thing empties it.
- **Pick it up and drop it.** Sites, apps and rules can be dragged between pages and in from the Finder or a browser (`Carried`, `Dragging.swift`). A
  place lights up only for what it takes, and says what will happen. A sidebar row opens while something is held over it. Every drag has a button
  or a menu item that does the same.
- **Words move by their letters.** A word that changes because of a click keeps the letters both words share; the others leave and arrive between
  them (`MorphingText`). Numbers count. Lists and running values do not play.
- **The page is alive.** A page gives way when it is pulled past its end and springs back, also when everything fits (`.alive()`).
- **Nothing moves under the pointer.** A list keeps its order while the pointer is on it or a row is picked, and says how many entries are waiting.
  Buttons that take the place of others do not answer for half a second (`AlertCoordinator.settle`).
- **It is as you left it.** Search, filter, order, selection and open folds are still there after a look at another page. An action never touches
  rows that a search or a filter hides. What a link narrowed ("Show Rules" of an app) is put back when the page is left.
- **There is always a way back.** Back and Forward (toolbar, Command-[ and Command-]) lead through the pages as they looked (`PageTrail`). A click on
  the sidebar row that is chosen already leads to its first page. Escape goes up one level at a time, and on the map a
  click on the empty map does the same. "Reset" clears whatever narrows a page. No menu opens out of another menu.
- **Nothing takes the keyboard.** What comes by itself, a question above all, appears without taking the keys from what the person is typing.
- **One menu for one thing.** A right-click on a site offers the same everywhere, in the same order and words (`SiteMenu`).
- **The keyboard does all of it.** Arrows, Return, Space, Delete, Escape, Command-F, Command-C and Command-1 to 9.
- **A name leads there.** A text that names another page or setting has a button that opens it. A click on a notification opens what it is
  about.
- **It answers where you clicked.** The button turns into the result ("Allow" into "Allowed"), a field explains a bad entry while you type, and what
  was just added lights up.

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
