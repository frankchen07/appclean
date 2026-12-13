# Orphan (leftover) detection gotchas

**Date**: 2026-10-12

## The problem
Finding leftovers of apps that are already deleted means proving a negative: no installed thing owns this folder. A naive version ("reverse-DNS name with no installed bundle ID") flagged 54 entries on a real Mac, and most were in active use.

## The solution / decision
- Build an `OwnershipIndex` from many sources and block on any hit:
  - Spotlight bundle IDs
  - helpers embedded inside apps
  - a same-vendor app being installed
  - the developer team ID
  - app groups declared in signatures, including those of `/System/Applications`
  - Homebrew Cellar
  - loaded launchd labels
  - running apps
  - LaunchServices
- If any source fails or looks too thin, record it in `degraded`. That demotes every leftover to review, and removal refuses while it's set.
- Tiers:
  - **ready** (checked by default): only for app-only roots (Containers, Saved Application State, Application Scripts).
  - **review** (unchecked): roots that command-line tools also write to, group folders, LaunchAgents.

## Why it wasn't obvious
- The `group.com.facebook.family` folders looked like Messenger leftovers, but WhatsApp's signature claims that group. Group folders can be shared across vendors, and only entitlements reveal it.
- Apple's Shortcuts uses `group.is.workflow.*`, which is not a `com.apple` name. You only find that by reading the app-group entitlements of `/System/Applications`.
- Spotlight doesn't index bundles nested inside apps (helpers, XPC services, extensions). Docker's helper is `com.electron.dockerdesktop`.
- Homebrew Python's `Python.app` (`org.python.python`) is unknown to both LaunchServices and Spotlight. Only the Cellar formula name catches it.
- A Homebrew service label is `homebrew.mxcl.postgresql@18` while the formula is `postgresql`, so the `@version` has to be stripped on both sides.
- `~/Library/Containers` is privacy-protected: `trashItem` fails without Full Disk Access, even for a folder the same process just created.
- For a LaunchAgent, "program missing" is only proof when `lstat` fails with ENOENT on an absolute path. Bare names are resolved through PATH, and EACCES just means a privacy-protected folder.
- Without a timeout, `mdfind` can hang while Spotlight reindexes. Drain the pipe concurrently, or large output deadlocks the child.
- **Recognizing a deleted app is harder than it looks.**
  - `~/.Trash` is privacy-protected: listing it without Full Disk Access gives "Operation not permitted".
  - Spotlight doesn't index it either: `mdfind` returned nothing for a freshly trashed app, though `mdls` on the exact path works.
  - `NSWorkspace.urlsForApplications` also returns nothing for a trashed app.
  - So appclean remembers every app it sees installed in `known-apps.json`, and treats one that disappears as "no longer installed".
- **Remembered is not proof.** A remembered app may have moved to a drive that isn't plugged in. Only Trash or appclean-history evidence is "confirmed" and can make a mixed-root item (Caches, Preferences…) Ready. Memory only adds the app's name to a Review item.
- **Plain-named folders** like `Application Support/Throwaway` are listed only when they match a deleted app's name. They stay Review and are blocked when:
  - an installed app or a Homebrew formula has the same name
  - the app's vendor is still installed
  - the folder is appclean's own data folder
- **Half of Review was in use by things no index knew about** (2026-10-24 comparison):
  - npm global CLIs write reverse-DNS folders (`com.vercel.cli`), so global `node_modules` (Homebrew, /usr/local, nvm) count as owners like the Cellar. Volta, fnm, asdf, pnpm and custom npm prefixes aren't read yet.
  - Updaters can write under a different ID than the app: Discord.app is `com.hnc.Discord`, but its ShipIt plist is `com.discord.discord.*`. An installed app named like the vendor part blocks.
  - SDKs embedded in apps write under the SDK's own ID: Spotify's Branch SDK writes `io.branch*`. Only recent writes reveal it. A folder's own date doesn't change when files inside it are written (`io.branch`'s said April 2025, its files Oct 20), so look at the newest file inside.
  - The recent-write check turns Review into Blocked and never touches Ready. Key it on the outcome (tier == review), not on app facts like "confirmed": a confirmed app's plain-name or descendant entries still land in Review. The question is "written after the app was gone?", so the cutoff is the app's `goneSince` and "the last 7 days" is only the fallback when no date is known.
  - `goneSince` is when appclean first noticed the app missing (`known-apps.json`), or the exact time it uninstalled the app (history wins). Use "first noticed missing", not "last seen installed": with "last seen", a scan Monday, the app used Tuesday and deleted Wednesday blocks the app's own files forever.
  - `goneSince` is only an upper bound: on its own it would switch the check off for any app first noticed missing today, however long ago it left (every app already missing on upgrade, too). So it is trusted only when a scan saw the app installed (`lastSeen`) within 7 days before; otherwise the 7-day rule applies. The writes it lets pass then never span more than the 7-day rule's own blind spot. An uninstall record older than the last sighting is stale and ignored.
  - With that bound, a late scan simply falls back to the 7-day rule. Planned fix: an opt-in launchd `WatchPaths` job on /Applications that records the date when an app vanishes. An always-running login item is the other way to do it.
  - Apps Spotlight still finds outside the scanned folders get no `goneSince`; otherwise moving an app would start the clock.
  - **When `goneSince` isn't trusted, the app's own files give the date** (2026-11-29, Cursor). appclean last saw Cursor a month before it noticed it gone, so the 7-day rule hid every item Cursor had written 7 days earlier. Entries only the app writes (high-confidence matches: exact ID, `.plist`/`.ShipIt`/ByHost files, embedded helpers) all stopped at its last run. Their newest write + 10 min (never past `noticedGone`) is the cutoff (`DeletedApp.lastActive`, `inUseCutoff`). Trade-off: a shared folder another tool wrote *before* the app's last run now passes into Review. It's ignored when that write comes after the app was noticed missing (still running from somewhere). It's computed in `OwnershipIndex.current`, not the scan, because removal re-evaluates each target against a fresh index.
- **Hidden home folders** (`~/.cursor`, 1.37 GB) only count when the name without its dot matches a deleted app. They never go above Review, and these are blocked: non-hidden entries, shell/shared/login folders (`.Trash .ssh .gnupg .config .local .cache .aws .kube .docker .zsh* .bash*`), and any name with a real command in a bin folder (Homebrew, `/usr/local`, MacPorts, `~/.local`, `~/bin`, cargo, go, bun; broken links don't count, and Cursor leaves two; an unreadable bin folder marks the index degraded). Not covered: nix/mise shims, `~/.claude/local`. The command check guards `~/.claude` if Claude.app is ever deleted.
- **`~/Library/Application Support/com.apple.sharedfilelist`** (per-app recent-documents `.sfl3` lists) is privacy-protected like Cookies: it's listed only with Full Disk Access.
- **E2E fixtures need a vendor namespace with no installed app.** Spotlight indexes `build/appclean.app` (`dev.frank.appclean`), which correctly blocks every `dev.frank.appclean.*` fixture as "installed bundle owns it". Use `org.appcleanorphan.*` instead.

## Pointers
- `Sources/AppCleanCore/Leftovers.swift`, `OwnershipIndex.swift` (`DeletedApp`, `trashedApps`), `KnownApps.swift`, `Subprocess.swift`, `Remover.removeLeftovers`
- `Tests/AppCleanCoreTests/LeftoverTests.swift` (one fixture per real false positive)
- `appclean leftovers --show-blocked` lists every block reason
