# Built-in telemetry blocklists

Plain-text domain lists that OpenConnection ships and installs as blocklists effective in every profile (a profile can switch one off, for example to let a work tool report). One domain per line; `#` starts a comment. A domain also covers its subdomains. Edit freely: the app re-reads a list when you choose "Reload from file".

| File | Default | What it blocks |
|---|---|---|
| analytics.txt | on | Product analytics and attribution SDKs used by apps and websites |
| crash-reporting.txt | on | Crash and error reporting services (apps send stack traces and device details) |
| microsoft.txt | on | Microsoft Office, Teams, Edge and Visual Studio Code telemetry |
| google.txt | on | Google Analytics, Firebase logging and Crashlytics |
| adobe.txt | on | Adobe analytics and Creative Cloud usage reporting |
| apps.txt | on | Usage data of other common apps and engines, such as Claude, Cursor, GitHub, Spotify, Dropbox, Zoom, Firefox and Slack |
| apple.txt | on | Apple analytics and ad attribution. Switch it off if an Apple feature misses something |

Lists are curated by hand from public documentation and well-known blocklists. They aim at telemetry only, not ads or content: blocking them should not break an app. If something does break, switch the list off in that profile or remove the one entry, and please say so in the list's comments.

Ads are the work of larger public lists. The welcome offers the one Pi-hole starts with (StevenBlack), and the Blocking page offers more, sorted by what they stop.
