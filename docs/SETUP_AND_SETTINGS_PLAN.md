# Plan: setup and settings (Athenæum and Concordance)

Written 2026-12-03.

- Step 00 done 2026-12-03 (Concordance, branch `server-by-address`): a
  WebDAV server is kept as `{ type, address, username, name }`, the
  address normalized (`Plugin.normalAddress`) so every device writes the
  same file and settings sync sees no conflict; an old `{ name, type }` is
  filled in at start-up (`Plugin.completeServerChoice`); a server whose
  address changed is asked about once per session in the file browser
  (`Plugin.movedServer`, `Concordance:askMovedServer`). Dropbox stays by
  name: its address is the app's key, not a place. Plugin test: 17 new
  checks.
- Step 01 done 2026-12-03 (Athenæum, branch `catalog-moved`):
  `Library.isChosen` (`Library.normalUrl`), `Library.movedServer`,
  `Library.moveCatalog` (database, `-wal`/`-shm` and covers; not over
  another database, not while a job runs), `Library.askMovedServer` from
  `onFileManagerReady`. The URL is saved as the catalog has it, not
  normalized: the database and covers are named from it. 18 new checks.
  **Changed from the plan:** an older choice's title isn't filled in.
  `shared.lua` is synced, and devices whose catalogs have different
  titles would each write a different one: a settings sync conflict. An
  older choice gets a title when it's chosen again (menu or wizard).
- Step 0a done 2026-12-03 (Athenæum `47fce7f`): Catalog (catalogs, then
  Folder) | Show on covers | Status: synced … (page with Sync now, Full
  sync, Close) | More (Sync, Covers, Timings) | Updates (version).
  `updatecore.lua` gains `U.menuEntry` in both plugins.
- Steps 0b and 0c done 2026-12-03 (Concordance `4e120ae`): Server (servers,
  then Folder on server) | What to sync: … (Reading statistics;
  Highlights, notes and bookmarks; Book status, collections and history;
  Reading position) | Status: synced … (page with Sync now) | Removed
  highlights waiting | Settings sync | More (Wi-Fi, Troubleshooting) |
  Updates. Each "what" applies to every sync. `sync_books` follows
  `auto_annotations` until set; turning highlights off or on leaves book
  data as it was (it's saved then). In the engine, each stream syncs on
  its own `enabled()`, and `run.reading` is the reading data side (it was
  `run.ann`, which now means only highlights ran). When KOReader's
  Reading statistics is off, its item says statistics won't be synced
  until it's on (no offer to turn it on).
- Step 0d done 2026-12-03 (Concordance `2831cb0`): Settings sync → "Start
  a list of what to sync…" while `sync.txt` is missing or names nothing,
  with a note to use Sync now instead when other devices already sync
  settings (a device without a list fetches theirs). **Changed from the
  plan:** the "Export annotations on book closing" warning isn't a
  `problems.lua` notice, whose text blames a KOReader or ZenOS update: it's
  its own message, once per session when a book opens, and a line in
  Status.
- Steps 1–4 and 6 done 2026-12-03, first version: the wizard core
  (`support/quickstartcore.lua` here, `concordance/quickstartcore.lua`,
  the same file; `scripts/test.sh` in each compares them when the other
  repository is beside it), Athenæum's steps (`library/quickstart.lua`:
  catalog, library folder) and Concordance's (`concordance/quickstart.lua`:
  WebDAV server, folder on it, what to sync). Catalogs and servers are only
  read: with none, the step says where to add one, with Open OPDS catalog /
  Open Cloud storage and Look again. The checks run with Trapper in a
  subprocess (an OPDS feed; a WebDAV PROPFIND of the folder: "other devices
  have synced there", or not there yet, which the first sync creates). A
  failed check offers Try again, Open…, or Use it anyway; offline, Connect
  and check or Use it without checking (marked "(not checked)"). A step can
  `skip` when reached (Concordance's folder and what to sync, without a
  server chosen). Athenæum's `onFileManagerReady` runs it 4 s after start
  if Athenæum or Concordance needs it; Concordance's own `init` 5 s after,
  only without Athenæum's module loaded. Both wait (up to 30 s) while a
  modal widget is up, rather than requiring the file browser to be on top:
  ZenOS may draw over it. "Set up…" heads Catalog's and Server's submenus
  (that plugin's steps only, no welcome screen). Tests: 24 checks in the
  emulator suite, 26 in Concordance's settings test.
- Step 5 done 2026-12-03: `tests/athenaeum/e2e_setup.py`, 43 checks, in
  the emulator with ZenOS against a Calibre-Web stand-in it serves and
  `rclone serve webdav`: Athenæum only (none screen, Open OPDS catalog,
  Look again, check, Finish, the first sync listing the book; then an
  existing user: no wizard), a wrong password, offline from the menu,
  Concordance only (its own wizard, the first sync reaching the server),
  both (one wizard, both saved), and both with neither in place (both none
  screens, Skip; asked again next start; Don't ask again). The harness
  gained `extra_plugins`. It found Concordance's start-up sync going to
  the first server in Cloud storage (Plugin.server's fallback with none
  chosen) while the wizard was still asking. Decided: the fallback is
  removed; nothing syncs until a server is chosen. An existing user who
  relied on it sees the wizard, which offers that server with one tap.
  e2e checks nothing reaches the server before Finish (44 checks).
- 2026-12-22: without ZenOS (or while Athenæum is turned off for another
  reason), Athenæum's steps are left out, as planned under "The flow", and
  nothing else of it runs: `main.lua` only schedules the wizard
  (`Library.scheduleQuickstart`), for Concordance's steps, which
  Concordance leaves to Athenæum whenever its module is loaded.

Four parts that go together:

- **One way to remember the server:** both plugins match their server by
  address and username, with the same question when it moves.
- **Simpler menus:** the same layout in both, around the server and one
  main option.
- **A setup wizard** for a new device (and, in a second version, for
  another device from the server's settings).
- **Two plugins, one product:** optional changes so the two feel like one
  to someone using both: version checks, one update prompt, installing
  the other from the menu.

The idea throughout: the **server** is the
setting that matters, each plugin has one **main option** (what
Concordance syncs, how Athenæum shows books), and everything else is
automatic or kept out of the way. Running a sync by hand is the
exception, and so is Concordance's settings sync.

## The problem

Setting up either plugin today means visiting three or four menus in the
right order, two of them in other plugins:

- **Athenæum:** add the catalog in the OPDS catalog plugin, then Athenæum →
  Catalog (which starts the first sync), then maybe Athenæum → Folder.
  Until a catalog is chosen, nothing appears and the menu items are greyed
  out. The only hint is "Choose your library's OPDS catalog first", and
  it appears only after someone tries a sync.
- **Concordance:** add a WebDAV server in Cloud storage, then Tools →
  Concordance → Server, then Folder on server. With no server chosen it
  uses the first Dropbox or WebDAV server, silently, and doesn't save the
  choice. If someone adds another Cloud storage server later, the device
  can switch to it.

The wizard asks for the few things that have no default, checks they
work, saves them where the menus would, and runs the first syncs.

## What has to be set

| | Required | Stored in | Default if unset |
|---|---|---|---|
| OPDS catalog (title, URL, username, password) | Athenæum | `settings/opds.lua` `servers` (OPDS plugin) | none |
| Catalog choice `server = {url, username}` | Athenæum | `settings/athenaeum/shared.lua` | none: no cloud books |
| Library folder `folder` | no | `settings/athenaeum/settings.lua` | `download_dir`, then `home_dir` |
| WebDAV server (name, address, username, password) | Concordance | `settings/cloudstorage.lua` `cs_servers` (Cloud storage plugin) | none |
| Server choice `server = {name, type}` (`{type, address, username, name}` after "One way to remember the server") | Concordance, in practice | Concordance's `settings.lua` | first Dropbox/WebDAV server, not saved |
| Folder on server `root` | no | Concordance's `settings.lua` | `/KOReader` |
| Reading statistics plugin enabled | Concordance's statistics sync | `plugins_disabled.statistics` | enabled |
| `sync.txt` | no | `settings/concordance/sync.txt` | settings sync does nothing |

Everything else (badges, sync schedules, automatic syncs, updates) has
defaults and stays out of the wizard.

## The flow

One wizard, shown as a series of dialogs. Each screen has **Back**,
**Skip** and **Next**.

1. **Welcome.** What will be set up, depending on which plugins are
   installed. "Set up now" / "Later" / "Don't ask again".
2. **Catalog** (Athenæum).
   - Choose one of the OPDS catalogs already added in KOReader's OPDS
     catalog plugin. Nothing is typed: the entry has the URL, username and
     password. Leave out KOReader's default catalogs (Gutenberg and the
     others, matched by URL), and list those with a username first: a CWA
     catalog has one.
   - Exactly one such catalog: skip the list and ask "Use *My Library*
     (*url*)?", one tap.
   - **None:** "Add your library's catalog in KOReader's OPDS catalog
     first (with its username and password), then come back." An **Open
     OPDS catalog** button sends `ShowOPDSCatalog`; on closing it, the
     wizard looks again. **Skip** leaves Athenæum unset, to set up later
     from its menu.
   - **Test** the chosen one: fetch the root feed (in a subprocess, as
     `catalog/` does), and say what went wrong: unreachable, wrong
     username or password (401), or not an OPDS feed. The fix is in the
     OPDS catalog's own entry (the same **Open OPDS catalog** button);
     the wizard doesn't change it.
3. **Library folder** (Athenæum). Show the default with **Use this** /
   **Choose…** (PathChooser, as the Folder menu does). Say that books
   already in the folder will be matched, not duplicated.
4. **Sync server** (Concordance).
   - Choose one of the WebDAV servers already added in Cloud storage, as
     for the catalog: nothing typed, exactly one offered with one tap.
     Leave out Dropbox and say why (it's settings only).
   - **None:** "Add your WebDAV server in Cloud storage first, then come
     back", with an **Open Cloud storage** button (`ShowCloudStorageList`)
     and **Skip**, as for the catalog.
   - A failed test (unreachable, 401) is fixed in Cloud storage's entry,
     not by the wizard.
   - Explain that the address and username have to be the same on every
     device (see "One way to remember the server").
   - **Test:** PROPFIND the address. If `<root>` doesn't exist, offer to
     create it. If it does exist and has `Reading/` or `Files/`, say so
     ("other devices have synced here").
5. **Folder on server** (Concordance). Show `/KOReader`; only "Change…"
   opens the input dialog.
5a. **What to sync** (Concordance). The same checkboxes as the menu's
   "What to sync" submenu (see "Concordance's menu" below), all ticked, so it takes
   one tap. Leave out Settings sync: it's set up later, from its own menu.
   If KOReader's Reading statistics plugin is off, the screen says so
   under "Reading statistics": "Reading statistics is turned off in
   KOReader, so statistics won't be synced until it's on." Only a message:
   the wizard doesn't offer to turn it on. The done screen repeats it.
6. **Done.** A summary of what was set. **Finish** saves Concordance's
   server choice, writes Athenæum's catalog choice and starts
   `Library.loadShowingProgress` and Athenæum's first sync, followed by
   Concordance's first sync (`trigger("start")`). Say these run in the
   background and where to find their progress (Status in each menu).

Steps 2–3 appear only if Athenæum is installed and ZenOS is found; steps
4–5 only if Concordance is installed. If Athenæum is installed but ZenOS
isn't, step 1 says so and leaves out Athenæum's steps.

In the second version's second-device flow ("A second device"),
Concordance's steps 4–5 come before Athenæum's, so the server can supply
the rest.

Nothing is saved until **Finish**, and the wizard never writes KOReader's
OPDS or Cloud storage settings: it only reads them. Cancelling partway
leaves everything as it was.

**Later version:** adding new entries from the wizard (a form for URL,
username and password, saved into `opds.lua` and `cloudstorage.lua`), and
asking for a missing or wrong password in the wizard. Those need "Saving
into other plugins' settings" and most of "Text input on e-ink".

## Where it lives

**Recommendation: Athenæum hosts the combined wizard when both are
installed; Concordance runs its own steps alone otherwise.**

- Each plugin ships its own steps in a module that doesn't depend on the
  other plugin: `athenaeum/support/quickstart.lua` (catalog, folder),
  `concordance/quickstart.lua` (server, folder on server). A step is
  `{ id, applies(), show(state, next, back) , finish(state) }`.
- A small shared runner draws the welcome and done screens and moves
  between steps. Copy it into both plugins, as `updatecore.lua` is, and
  check in tests that the two copies match.
- **Who runs it:** Athenæum, when both are installed. It finds
  Concordance's steps through `package.loaded["concordance/quickstart"]`,
  the same way `library/concordance.lua` finds `concordance/identity`.
  Concordance runs the wizard itself only when Athenæum isn't installed
  or is disabled: it already checks for that in `Plugin.pluginVersions`.
- **When:** at the first file browser start-up (`onFileManagerReady`),
  scheduled for after both plugins' `init`, so the order plugins load in
  doesn't matter. Concordance already waits `STARTUP_DELAY` for the same
  reason. Never in the reader.
- **Also from the menu:** "Set up…" at the top of each plugin's menu,
  which reruns the wizard with the current values filled in. This also
  covers anyone who chose "Later".

## When it runs on its own

It runs when all of these are true:

- No "don't ask again" flag. Keep the flag in each plugin's device-only
  `settings.lua`: in `shared.lua`, a synced flag would hide the wizard
  on a new device.
- Athenæum: no `server` in `shared.lua`. Concordance: no `server` in its
  settings.
- At least one of the plugins it would set up needs it.

Existing users who already rely on Concordance's "first server" fallback
see the wizard once. Its server step should then just confirm: "Use
*name*?" Saving that choice is worth doing anyway.

## Saving into other plugins' settings

**Later version** (adding entries from the wizard). The first version
only reads these files.

Both of KOReader's plugins keep their settings in memory, so writing their
files directly can be overwritten:

- **OPDS** (`plugins/opds.koplugin/main.lua`): `loadSettings()` is lazy,
  and `onFlushSettings` writes the in-memory copy back when `updated` is
  set. Also, an empty `opds.lua` means the OPDS plugin shows its default
  catalogs (Gutenberg and others) without writing them to the file.
  Use the instance when there is one: `ui.opds:loadSettings()`, add to
  `ui.opds.servers`, set `ui.opds.updated = true` and flush. Without one,
  use LuaSettings on the file, keeping the default list if the file is
  empty, so the user doesn't lose those catalogs.
- **Cloud storage** (`plugins/cloudstorage.koplugin/main.lua`): the
  settings are kept at class level in `Cloud.settings` once opened. Use
  them if they're loaded, otherwise LuaSettings on the file. Use the
  field names Cloud storage uses for a WebDAV server (`name`, `address`,
  `username`, `password`, `type = "webdav"`, `url` for its folder).
- Put both in small adapters (`opdsAdd`, `cloudAdd`) with tests against
  copies of real files, since these files belong to KOReader and change
  with it. Each adapter runs in `Guard` (Athenæum) or `pcall`
  (Concordance), so a KOReader change breaks only the wizard.

## A second device

**Second version.** The first version asks the same questions on every
device, and its done screen points to settings sync. What follows is for
once the first version has been used.

On a device that isn't the first, most of what the wizard asks is already
on the server: Concordance's settings sync carries `sync.txt`,
Concordance's own `settings.lua` (server, folder, what to sync) and,
when listed, Athenæum's `shared.lua` (catalog URL, username and title,
badges, sync schedule). Passwords are never synced, and Athenæum's
library folder is this device's own.

The wizard can use that. It doesn't need to ask "Is this your first
device?": the server answers it.

1. **Server first.** When Concordance is installed, its server step comes
   before the catalog: everything else can come from the server. After
   the connection test, look for `<root>/Files/manifest.tsv` (settings
   sync has run from another device) and `<root>/Reading/` (statistics
   and highlights).
2. **Nothing there:** this is the first device. Carry on with the usual
   steps.
3. **Settings there:** "Your other devices' settings are on this server.
   Copy them to this device?" **Copy** runs a settings sync that takes
   the server's version of every file that differs: what **Keep the
   server's versions** does today, without asking, since a fresh
   device's defaults aren't worth keeping. (Files only on this device are
   still uploaded, as in any first sync; on a fresh install there are few.
   The preview, as "Preview changes" shows it, comes first, so nothing
   surprising happens.) **Don't copy** carries on as for a first device.
4. **Restart.** Pulled settings files are put in place only at the next
   start (SETTINGS.md), and plugins, fonts and dictionaries need one too.
   Save where the wizard got to in a device-only file
   (`settings/concordance/device.lua`, or Athenæum's `settings.lua`) and
   ask to restart.
5. **After the restart** the wizard picks up where it left off:
   - **Catalog:** if `shared.lua` arrived with a catalog that this device's
     OPDS catalogs don't have, the form is filled in (title, URL,
     username) and only the **password** is asked. If this device does have
     it (`opds.lua` was copied, see "Text input on e-ink"), the step is
     skipped.
   - **Library folder:** asked as usual (it's per device).
   - **What to sync:** skipped; it came with Concordance's settings.
6. **Done** as usual. The first statistics and highlights sync downloads
   every other device's data, which can take a while on a large library:
   the done screen says so.

What can go wrong:

- **The sync fails partway** (Wi-Fi drops): the wizard says so and offers
  **Try again** or **Carry on without**. A partial sync is safe: a
  settings sync run again finishes the job.
- **The user doesn't list `shared.lua`** in `sync.txt`: Athenæum's step is
  asked in full, as on a first device.
- **Without Concordance**, there's nothing to copy from: every device is
  set up as a first device.
- **Settings on the server from an old setup** the user no longer wants:
  **Don't copy** in step 3 is the way out; the done screen points to
  Settings sync's "Preview changes" for later.

## Text input on e-ink

**Later version**, with adding entries from the wizard, except the
shortcut for another device (copying the two files), which the first
version's guides describe.

The worst part of the wizard is typing URLs and passwords on an on-screen
keyboard. Ways to make it easier:

- Fill in what can be guessed: `https://`, `/opds` for CWA, and for
  WebDAV the same host as the OPDS catalog when it's likely the same
  server. Offer, don't assume.
- "Same username and password as the catalog" checkbox for the WebDAV step.
- Keep what was typed when a test fails, so a retry is one fix and not
  the whole form again.
- For another device, the user guides describe copying KOReader's own
  `settings/opds.lua` and `settings/cloudstorage.lua` from a device that's
  set up, over USB, before the new one's first start. The wizard's
  "choose an existing catalog or server" then has them, passwords
  included, and nothing needs typing. (They replace the new device's own
  entries, which is fine on a fresh install.) No file format of the
  wizard's own: a `quickstart.lua` with the values filled in was
  considered and dropped (see "Decided").

## One way to remember the server

The two plugins remember their server differently:

| | Athenæum | Concordance |
|---|---|---|
| Saved choice | `server = { url, username }` in `shared.lua` | `server = { name, type }` in `settings.lua` |
| Matched against | OPDS entries with that URL and username (`library.lua` `Library.server`) | Cloud storage entries with that name and type (`plugin.lua` `Plugin.server`) |
| Password | in KOReader's OPDS entry | in KOReader's Cloud storage entry |
| Synced between devices | yes | yes |
| Depends on it | catalog database and covers, named by `md5(url, username)` | nothing |
| If the address changes | no match, no fallback | still matched by name |

Concordance's name is a label the user typed. Renaming the entry breaks
the match ("not found in Cloud storage"). Worse, two devices with
same-named entries pointing at different servers both look set up, but
they sync to different places. It also means the wizard and the guides
have to say "give it the same name on every device".

**Change Concordance to match by address and username, as Athenæum
does.** Changing Athenæum to match by title instead would gain nothing,
and its database and cover paths depend on the URL and username.

- **Saved:** `server = { type, address, username, name }`. The match is
  `type`, `address` (without trailing slashes, and the scheme and host
  in lower case) and `username`. `name` is only for display and for the
  case below. No password, as now.
- **The address changed** (LAN IP to a domain, say): name matching kept
  working here, after the Cloud storage entry was edited on each device.
  To keep that, when nothing matches the address but exactly one WebDAV
  entry has the saved name, ask (wording under "The same fallback in
  Athenæum"). Yes saves the new address. Never switch without asking, for the
  same reason `Plugin.server` doesn't fall back to another server today.
- **Existing devices:** a saved `{ name, type }` with no address is found
  by name, as now, and filled in with that entry's address and username
  the first time it's used. Nothing for the user to do. The filled-in
  choice reaches the other devices at the next settings sync. A device
  whose entry has the same name but a different address then gets the
  "address changed" question instead of syncing somewhere else silently.
- **Limit:** devices that reach the same server at different addresses
  (LAN on one, a public domain on another) no longer match, and have to
  use one address. Athenæum already has this limit; the guides say so
  for both.
- **Docs:** PLUGIN.md and Concordance's USER_GUIDE.md: "Use the same
  address and username on every device" instead of "the same name";
  `plugin.lua`'s settings comment; the server menu shows the name and
  the address.
- **Tests:** match by address (trailing slash, case of the host); the
  old `{ name, type }` is filled in; renamed entry still matches; changed
  address asks; two entries with the saved name and neither address
  matching gives "not found" and doesn't ask.

This also means the wizard's server step (step 4) saves
`{ type, address, username, name }` and doesn't need to talk about
names.

### The same fallback in Athenæum

Athenæum has no fallback today. If the catalog's URL changes in the OPDS
plugin, `Library.server()` returns nil, the cloud books disappear, and
the only fix is choosing the catalog again in Athenæum → Catalog. That
changes `shared.lua`, so it changes the choice on every device. It
should get the same fallback as Concordance, but it needs more work:

- **Save the title.** `server = { url, username, title }`, where `title`
  is the OPDS entry's title (only for display and the fallback). A saved
  `{ url, username }` gets its title when it's chosen again, not filled
  in on its own (see the note at the top: a settings sync conflict).
- **Match** by `url` (normalized the same way as Concordance's address)
  and `username`, as now. When nothing matches and exactly one OPDS
  entry has the saved title, ask. Otherwise it stays "not found".
- **Keep the local data.** The catalog database and the cover folder are
  named by `md5(url, username)` (`Library.dbPath`, the covers path), so a
  new URL would start an empty database and download every cover again.
  It's the same library at a new address, so the book IDs haven't
  changed. Accepting the new address moves (renames) the database and
  the cover folder to the new key, and saves the choice. It then runs a
  full sync, which also replaces download and cover links stored with
  the old host. If the move fails (a database already at the new key,
  say), start fresh, as choosing a catalog does today.
- **The same question in both plugins.** The confirmed choice reaches
  the other devices through settings sync, and their entries may still
  have the old address. So the question names both addresses and
  doesn't assume which is newer: "No OPDS catalog has the address *X*.
  Use *My Library* (*Y*)?" (Concordance: "No WebDAV server has the
  address *X*. Use *name* (*Y*)?"). Ask once per KOReader session, and
  show it from the file browser only, not during a sync.
- **Tests:** title filled in on an existing device; renamed entry still
  matches by URL; changed URL with one entry of that title asks; yes moves
  the database and covers and keeps the cloud books; two entries with
  the title don't ask; a failed move starts a fresh database.

In both plugins, the question should be one shared helper's text (copied
like `updatecore.lua`), so they say the same thing.

## Simpler menus

### What's there now

Both menus list everything at one level, with manual sync actions first:

- **Athenæum** (17 items, `library/menu.lua`): Quick sync now, Full sync
  now, Download missing covers, Refresh all covers, Quick sync
  automatically, Full sync: weekly │ Catalog, Folder │ three badges │
  Status, Timings │ Check for updates, Automatic updates.
- **Concordance** (14 items or more, `main.lua` `menuItems`): Sync now,
  (Removed highlights waiting), (Discard pulled settings) │ Sync Settings ›,
  Statistics › (Sync now, Sync automatically), Highlights and books ›
  (Sync now, Sync automatically) │ Server, Folder on server, Turn on Wi-Fi,
  Sync reading position │ Status, Troubleshooting › │ Check for updates,
  Automatic updates.

Six of Athenæum's first seven items are about syncing, which already
happens on its own. In Concordance, the server is in the middle, what
gets synced is behind two submenus as "Sync automatically", and settings
sync comes first.

### The shape for both

The same order in both, so learning one menu teaches the other:

```
<Plugin>
  Server row            what it's connected to; opens server and folder
  ───
  Main option           Concordance: what to sync. Athenæum: how books are shown
  ───
  Status: synced 5 min ago      the last sync, problems, and Sync now
  [Something to decide: …]      only while there is
  ───
  More ›                everything rarely needed
  Updates ›
```

- **The server row is first.** Its text says what it's connected to.
  With nothing set it says "Set up…" and opens the wizard.
- **"Sync now" moves to the Status page,** as a button at the bottom of
  its TextViewer (with Close). The Status row shows the last sync ("synced
  5 min ago", "not synced: offline", "sync failed: see Status"), so the
  menu still answers "is it working?" without opening anything. A
  sync's gestures stay as they are, for whoever does sync by hand.
- **Updates ›** groups both updater items (`updatecore.lua`'s
  `menuItems`, shared by both plugins) with the version in the row:
  "Updates (0.11.3)".
- **More ›** holds what's for troubleshooting and tuning.

### Athenæum's menu

```
Athenæum
  Catalog: My Library ›               choose catalog · Folder: /mnt/onboard/Books · Set up again…
  ───
  Show on covers ›                    ☑ Cloud books · ☐ Books on this device · ☐ Books not in the catalog
  ───
  Status: synced 12 min ago           Status page: [Sync now] [Full sync] [Close]
  ───
  More ›
    Sync ›                            ☑ Check for new books automatically · Full sync: weekly ›
    Covers ›                          Download missing covers · Refresh all covers
    Timings ›
  Updates (0.11.3) ›
```

- **Catalog and Folder** go together under the catalog row: both are
  "where the library is", and the folder is rarely changed after setup.
  Its row text has the folder too if it fits ("My Library → Books").
- **"Show on covers"** is the main option. It's only the badges for now,
  but this is where the display options belong. There's no switch to
  hide cloud books: someone using Athenæum wants to see them. (USER_GUIDE.md
  listed "ZenOS tabs" and "showing cloud books" among the shared settings;
  neither exists, and they were taken out 2026-12-03.)
- **Quick and full sync** become "Sync now" on the Status page, which
  runs a quick sync. That already turns into a full sync when needed.
  "Full sync" is next to it for when someone knows they want one.
- **"Quick sync automatically"** is renamed "Check for new books
  automatically" and goes with the full sync schedule under More › Sync.
  Turning it off is rare.
- The menu goes from 17 items at the top to 6.

### Concordance's menu

```
Concordance
  Server: Home (WebDAV) ›             choose server · Folder on server: /KOReader · Set up again…
  ───
  What to sync: all ›                ☑ Reading statistics · ☑ Highlights, notes and bookmarks ·
                                      ☑ Book status, collections and history · ☐ Reading position
  ───
  Status: synced 3 min ago            Status page: [Sync now] [Close]
  Removed highlights waiting: 3       (only while there are some)
  ───
  Settings sync ›                     Sync now · Preview changes · Log · Discard pulled settings (when there are some)
  More ›
    ☐ Turn on Wi-Fi for automatic syncs
    Troubleshooting ›                 Rebuild from server · Reset device ID
  Updates (0.4.2) ›
```

- **What to sync** is the main option: one "What to sync ›" submenu of
  four checkboxes, instead of two submenus with a "Sync automatically"
  each. Its row says what's on ("all", "statistics, books", "nothing"),
  so the menu shows it without opening it, and the top level stays at
  about 7 items. Each checkbox means "keep this in sync".
  A checkbox that's off is off for "Sync now" too, unlike today's
  "Sync automatically", which only controls the automatic syncs. Two
  settings per kind (automatic, manual) is more than anyone needs when
  syncs are automatic.
- **Split "Highlights and books" in two.** It already runs as two
  pipelines (`ann/` and `book/`, `run.ann` and `run.book` in the result
  message), with one switch (`auto_annotations`). They're different
  things to a reader, and one matters to Athenæum: status, ratings,
  collections and history are what Athenæum shows on cloud books.
  Someone who doesn't want highlights on the server shouldn't lose that.
  Needs a `book` kind in `trigger`'s `what` and its own setting
  (`sync_books`, on unless false), defaulting to the current
  `auto_annotations` value so nothing changes for existing users. If
  Athenæum is installed, its help text says Athenæum uses it.
- **Reading statistics off in KOReader:** the "Reading statistics" item's
  help text and the submenu say statistics won't be synced until it's
  turned on (the same message as the wizard). Nothing offers to turn it
  on.
- **Reading position** joins them: it's another "what". It needs "Book
  status" on (it's part of the book pipeline), so it's greyed out
  without it.
- **"Turn on Wi-Fi for automatic syncs"** goes to More: it's about how,
  not what.
- **Settings sync** gets one row near the bottom with everything it has,
  including "Discard pulled settings" (now at the top level when
  pending). With an empty or missing `sync.txt` its submenu offers to
  start one from a short list (gestures, ZenOS, Athenæum's `shared.lua`),
  instead of only being documented in SETTINGS.md.
- **The KOReader "Export annotations on book closing" warning** in the
  highlights help text becomes a check: a problem notice
  (`problems.lua`) when it's on, rather than text nobody reads.

### Settings keys

Keep the stored keys where the meaning hasn't changed, so no migration:

| Plugin | Key | Change |
|---|---|---|
| Concordance | `auto_stats` | Now also controls "Sync now". Same default (on unless false). |
| Concordance | `auto_annotations` | Highlights only, as above |
| Concordance | `sync_books` | New. Unset: follows `auto_annotations` |
| Concordance | `sync_position`, `allow_wifi`, `server`, `root` | Unchanged |
| Athenæum | `quick_sync`, `full_sync`, badges, `server`, `folder` | Unchanged; only their place in the menu moves |
| both | `quickstart_done` | New, device-only (see "When it runs on its own") |

The `auto_` names no longer describe what the keys do. Renaming them
means a migration in both plugins and in settings sync's copies, so
document them in `plugin.lua`'s comment instead.

### Gestures and docs

- Dispatcher actions stay: they're how manual syncs are run by people who
  want them.
- Both user guides' Menu sections are rewritten for the new layout, and
  the "Setting up" sections start with the wizard.

## Two plugins, one product

Athenæum and Concordance stay separate plugins. They're for different
people (Athenæum needs ZenOS and a Calibre-Web Automated catalog;
Concordance works with stock KOReader and any WebDAV server), the
two servers are needed either way, and a ZenOS break in Athenæum doesn't
stop Concordance. The cost to someone using both is in version pairs,
two updaters and finding out the other exists. Three optional changes
make the pair feel like one product. None is needed for the wizard.

### Each knows the other's version

The guides already have pairs such as "Concordance 0.4.2 or later"
(progress on cloud books) and "Athenæum 0.11.4 or later" (cloud covers
on the sleep screen). Today a too-old partner means a feature quietly
isn't there.

- Each plugin keeps a short table of what it needs from the other, and
  from which version: `{ feature = "progress on cloud books", needs =
  "concordance", version = "0.4.2" }`.
- Concordance already reads Athenæum's `_meta.lua` (`Plugin.pluginVersions`);
  Athenæum reads Concordance's the same way (from the plugins folder,
  not loaded code, so it works whatever the load order).
- When the partner is installed but older, Status says so ("Update
  Concordance to 0.4.2 or later to see reading progress on cloud
  books"), and so does a problem notice (`problems.lua`, Athenæum's
  Guard), once per KOReader session, not each time the feature is used.
- Prefer checking the feature itself (a function in the other's module
  exists) where that's possible, and use the version only for the
  message: a version table can go stale.

### One update prompt for both

Each plugin's updater checks once a day and asks on its own, so an
update to both is two prompts, possibly days apart, with a pair that
doesn't match in between.

- `updatecore.lua` is already shared (copied) and set up per plugin
  (`UpdateCore.new{ name, repo, … }`). When one plugin's check finds an
  update, it also checks the other's, using an `UpdateCore.new` for the
  other plugin, its `fetchManifest` and its settings (`updates` in the
  other's settings file, read only).
- If both have updates, one prompt: "Athenæum 0.12.0 and Concordance
  0.5.0 are ready. Install both?" **Install** installs both, then one
  restart.
- Each plugin's own **Automatic updates** setting still applies to it:
  "off" for the other means it's only mentioned ("Concordance 0.5.0 is
  also out"), not installed.
- The plugin that found the update records that it checked the other
  today, so the other doesn't ask again.
- A release that needs the partner at a version (the table above) says
  so in the prompt, and installs both or neither.

### Installing the other from the menu

Someone with only one plugin doesn't learn about the other from KOReader.

- Athenæum's menu, when Concordance isn't installed: a row
  "Reading on other devices: get Concordance…". Concordance's menu, when
  Athenæum isn't installed **and ZenOS is**: "Your Calibre library: get
  Athenæum…". Without ZenOS Concordance shows nothing: Athenæum
  wouldn't run.
- The row explains in one screen what the other adds, then installs it
  with `updatecore.lua`: `UpdateCore.new` for the other plugin, its
  manifest, and `install` into `<plugins>/<name>.koplugin`. The checksum
  and completeness checks are the same as for an update. It's loaded at
  the next restart, which the row offers.
- A disabled plugin (`plugins_disabled`) counts as installed: the row
  says it's turned off, under Plugin management, and installs nothing.
- **Hide**, in a long-press or the row's help, keeps it hidden (device
  setting).
- After the restart, the wizard runs the new plugin's steps (its
  "first load" check), so setting up the second plugin is the same as
  the first.


1. **Showing it in the wrong place.** A dialog during start-up can land
   on top of ZenOS's home screen or the "restart for pulled settings"
   prompt. Show it only when nothing else is on screen
   (`UIManager:getTopmostVisibleWidget()` is the file manager), otherwise
   wait for the next start or wake.
2. **Offline.** The tests need Wi-Fi. If offline, offer to turn it on
   (`NetworkMgr:beforeWifiAction`). Otherwise allow saving without a
   test, and mark it unchecked on the done screen.
3. **Credentials logged.** Neither the test nor the adapters may log URLs
   with credentials or passwords. Add a test that checks the log.
4. **Two wizards.** If Athenæum is installed but fails to load, both
   plugins think the other one runs the wizard, and neither does. To
   avoid that, Concordance checks for Athenæum's module
   (`package.loaded`), not only for its folder.

## Steps

The server matching and the menus come first: they're useful without
the wizard, the wizard saves Concordance's server the new way, and its
Concordance step reuses the "what to sync" items.

00. Concordance: match the server by address and username (see "One way
   to remember the server"), with the old `{ name, type }` filled in and
   the "address changed" question. Docs and tests with it.
01. Athenæum: save the catalog's title, and the same "address changed"
   question, moving the catalog database and covers to the new key (see
   "The same fallback in Athenæum").
0a. Athenæum's menu: catalog row with the folder, Show on covers, Status
   with Sync now / Full sync, More, Updates. Only the layout changes.
0b. Concordance's menu, layout only: server row, Status with Sync now,
   Settings sync row, More, Updates. The two "Sync automatically" switches
   become top-level checkboxes that also gate "Sync now".
0c. Concordance: split book data from highlights (`sync_books`, a `book`
   kind in `trigger`). Needs a test that an existing device with
   `auto_annotations = false` still syncs neither.
0d. Concordance: starter `sync.txt` from the Settings sync submenu; the
   "Export annotations on book closing" problem notice.
1. Reading the catalogs and servers: `Library.opdsServers()` and
   `Plugin.servers()` exist; add leaving out KOReader's default OPDS
   catalogs, and the "none" screens with their Open buttons.
2. Connection tests: OPDS root fetch (Athenæum's subprocess HTTP) and
   WebDAV PROPFIND/MKCOL (Concordance's `sync/webdav`).
3. The runner and each plugin's steps, with "Set up…" in both menus.
   Test from the menu first.
4. The automatic start-up trigger and "don't ask again".
5. e2e in the emulator: a fresh KOReader folder with only Athenæum, only
   Concordance and both installed, each with the OPDS and Cloud storage
   entries in place and without them (the "none" screens); an existing
   user (catalog and server already set: no wizard); a wrong password
   (the test says so); and offline.
6. Docs: the user guides' "Setting up" sections lead with the wizard; the
   manual steps stay for reference, with copying `opds.lua` and
   `cloudstorage.lua` as the shortcut for another device.

Optional, at any point (see "Two plugins, one product"):

- A. Each plugin checks the other's version against what its features
  need, with a message in Status and a problem notice.
- B. One update prompt for both, with each plugin's own Automatic
  updates setting respected.
- C. "Get Concordance…" / "Get Athenæum…" in the menus, installed with
  `updatecore.lua`, followed by the wizard's steps for it.

Later version:

- D. Adding OPDS and Cloud storage entries from the wizard, and asking for
  a missing or wrong password: the adapters for `opds.lua` and
  `cloudstorage.lua` ("Saving into other plugins' settings") with tests
  against copies of real files, and the typing aids ("Text input on
  e-ink").

Second version:

7. The second-device flow ("A second device"): look for the server's
   settings after the connection test, a settings sync that takes the
   server's versions without asking, resuming after the restart, and the
   catalog form filled in from `shared.lua`. e2e: a second device against a
   server one device has already synced to.

## Decided

- 2026-12-03: The wizard doesn't offer a starter `sync.txt`; Settings
  sync's own submenu does (step 0d).
- 2026-12-03: Concordance's "what to sync" checkboxes go in a "What to
  sync ›" submenu, its row saying what's on.
- 2026-12-03: No combined "Library" menu: each plugin keeps its own.

- 2026-12-03: Reading statistics turned off in KOReader: the wizard
  and the menu say statistics won't be synced until it's on, and don't
  offer to change it.
- 2026-12-03: The done screen doesn't mention Concordance web.
- 2026-12-03: Athenæum hosts the combined wizard; Concordance runs its
  own only without Athenæum.
- 2026-12-03: A "what to sync" checkbox that's off is off for "Sync now"
  too.
- 2026-12-03: Book data gets its own switch (`sync_books`), split from
  highlights.
- 2026-12-03: No "Show cloud books" switch: using Athenæum means wanting
  to see them. The guide's mention of it and of "ZenOS tabs" is removed.

- 2026-12-03: No `quickstart.lua`. Copying `opds.lua` and
  `cloudstorage.lua` over USB is the shortcut for another device, and the
  user guides say so.

- 2026-12-03: The second-device flow ("A second device") is for the
  second version. The first version asks the same questions on every
  device and points to settings sync on the done screen.

- 2026-12-03: The first version assumes the OPDS catalog and the WebDAV
  server are already in KOReader's OPDS catalog and Cloud storage. The
  wizard only chooses and tests them; with none, it says where to add
  them. Adding entries from the wizard comes later (step D).

## Open questions

None.
