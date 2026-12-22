# Athenæum Code Review

Reviewed 2026-12-22 at commit `5a1b6920` (`v0.90.3`).

Findings 1–5 were fixed in 0.90.4 (`b9aeeff`). Findings 6–16 and the tests and documentation notes were assessed on 2026-12-22 against 0.90.4: each has an **Assessment** and a **Plan** (or the reason for no change). Findings 17 and 18 were found while doing so. Finding 17 was fixed in 0.90.5, findings 6, 9, 12 and 18 in 0.90.6, findings 7, 8, 10, 11, 14 and 15 in 0.90.7, and finding 16 and the user guide in 0.90.8. Finding 13 was fixed after 0.90.8. The CI job and one comment in `quickstartcore.lua` are still to do. Line numbers in the original findings refer to 0.90.3.

"Reproduced" means shown by a throwaway test in the KOReader emulator on a PC; "by reading" means the code was read but the case wasn't run. Nothing was run on an e-reader.

## Assessment Summary

| # | Finding | Verdict | Planned change |
|---|---|---|---|
| 17 | Moved catalog syncs from the old address (new) | Valid | **Fixed** in 0.90.5 |
| 18 | Login sent to links on another host (new) | Valid | **Fixed** in 0.90.6 |
| 9 | Download queue | Valid | **Fixed** in 0.90.6 |
| 6 | Write lock held during HTTP | Valid | **Fixed** in 0.90.6 |
| 12 | Summary truncation, format labels | Partly valid | **Fixed** in 0.90.6 |
| 14 | One bug turns everything off | Valid (design choice) | **Fixed** in 0.90.7 |
| 8 | `sleep` missing from Guard's lists | Half valid (status text only) | **Fixed** in 0.90.7 |
| 11 | Symlinked library folder | Valid, wider than described | **Fixed** in 0.90.7 |
| 10 | Handles and close errors | Mostly fixed in 0.90.4 | **Fixed** in 0.90.7 |
| 13 | Performance | Mixed | **Fixed** after 0.90.8 |
| 7 | Stale flags after 304 | Partly valid | **Fixed** in 0.90.7 |
| 15 | `Sync.resolve` | Valid, low | **Fixed** in 0.90.7 |
| 16 | Minor edge cases | Mixed, see each | **Fixed** in 0.90.8 (those worth fixing) |
| – | Tests, CI, documentation | Valid | Guide and module list **fixed** in 0.90.8; CI job and a comment to do |

Still to do: the CI job, and the comment in `quickstartcore.lua`.

## Overall Assessment

Clean, well-structured KOReader plugin with clear module boundaries (`catalog/`, `folder/`, `library/`, `zenos/`, `support/`), thoughtful failure isolation (`Guard`), strong attention to e-reader constraints (single-core CPU, FAT32 directory limits, e-ink repaints, flash fsyncs, LuaJIT 64-bit integer boxing), and unusually thorough unit and end-to-end test suites.

Baseline checks (`scripts/test.sh`):
- Syntax check & `luacheck`: 0 warnings / 0 errors across 39 files
- `tests/test_updatecore.lua`: 43 checks, 0 failures
- `tests/test_athenaeum_settings.lua`: 20 checks, 0 failures

---

## High Priority

### 1. Plugin stays partially active when ZenOS is missing or too old
- **Status:** Fixed in 0.90.4.
- **Files:** `athenaeum.koplugin/main.lua` (L51–L103), `athenaeum.koplugin/athenaeum/library/quickstart.lua`, `athenaeum.koplugin/athenaeum/support/guard.lua`
- **Issue:** When `Virtual.install()` returns `false` because ZenOS is missing or `< Guard.ZENOS_VERSION`, `main.lua` notifies the user *"Athenæum needs ZenOS 4.5.0 or later. It's turned off."* (`Guard.unavailable.library` is set). However:
  - `main.lua` (L66–L67) still installs `Library.installDeleteHooks()` (`"delete"`) and `Library.installCatalogMetadataHook()` (`"metadata"`).
  - `main.lua` (L81) still calls `Library.onFileManagerReady()`, which loads the database, schedules background syncs/scans, and triggers `maybeQuickstart` (popping up Athenæum's setup wizard right after saying it is turned off).
  - `main.lua` (L88–L103) still runs `onNetworkConnected`, `onResume`, and `onAthenaeumSync`.
- **Fix:** Gate hook installation, `onFileManagerReady`, and event handlers in `main.lua` on `Guard.ok("library")`, and return `false` from `Library.quickstartNeeded()` when `not Guard.ok("library")` (preserving Concordance's own wizard behavior if Concordance is installed).

### 2. Basic Auth credentials can leak across HTTP redirects or HTTPS→HTTP downgrades
- **Status:** Fixed in 0.90.4.
- **File:** `athenaeum.koplugin/athenaeum/catalog/http.lua` (L27–L45)
- **Issue:** `request()` passes `headers["Authorization"] = Http.auth(server)` into `socket.http.request` without `redirect = false`. LuaSocket follows up to 5 redirects by default and forwards caller headers (including `Authorization: Basic ...`) even across different origins or over a downgraded `http://` redirect. (By contrast, `support/updatecore.lua` L78–L119 explicitly disables auto-redirects and blocks HTTPS→HTTP downgrades.)
- **Fix:** Set `redirect = false`, follow 301/302/303/307/308 redirects in a bounded loop, refuse HTTPS→HTTP downgrades, and strip `Authorization` on cross-origin redirects (scheme, host, or port change). Ensure both `Http.get` and streaming `Http.download` handle redirects cleanly without leaking/corrupting files.

### 3. Unsanitized `book.id` in `Covers.fileFor` allows path traversal and breaks non-UUID OPDS IDs
- **Status:** Fixed in 0.90.4.
- **Files:** `athenaeum.koplugin/athenaeum/catalog/covers.lua` (L62–L66, L77–L89), `athenaeum.koplugin/athenaeum/catalog/feed.lua` (L137)
- **Issue:** `Covers.sleepCoverPath` / `Covers.downloadSleepCover` validate `safeId(id)` (`^[%w%-]+$`), but `Covers.fileFor(id, ext)` interpolates `id` directly into `<bucket>/<id>.<ext>`. Because `feed.lua` keeps non-`urn:uuid:` `<id>` values verbatim, IDs containing `..` can write outside `covers_dir`, and URI-shaped Atom IDs containing `/` always fail to open because intermediate directories don't exist.
- **Fix:** Keep the existing filename layout for safe `^[%w%-]+$` IDs (so existing cover caches stay valid), and hash unsafe IDs (e.g., `ffi/sha2` MD5/SHA-256) in `Covers.fileFor`.

### 4. Subprocess races between on-demand covers, sync/cleanup jobs, and `Library.moveCatalog`
- **Status:** Fixed in 0.90.4.
- **Files:** `athenaeum.koplugin/athenaeum/catalog/covers.lua` (L156–L176, L279–L305, L326–L353), `athenaeum.koplugin/athenaeum/library/jobs.lua` (L72–L109), `athenaeum.koplugin/athenaeum/library.lua` (L199–L216)
- **Issues:**
  - **Shared `.part` filename:** `Covers.download` writes to a deterministic `file .. ".part"` path. Concurrent on-demand `Covers.job` and `Library.job` (`covers`/`prefetch`) downloading the same cover can clobber each other's `.part` file and fail `os.rename`.
  - **`Covers.cleanup` racing `Covers.job`:** `runJob` calls `Covers.cleanup(store, covers_dir)` after a sync while an on-demand `Covers.job` may be running. `Covers.cleanup` snapshots `store:coverFiles()` and unlinks any file not in that set — including active `.part` files and newly renamed covers whose `store:setCover` ran after the snapshot (leaving `books.cover_file` pointing to a deleted file). Additionally, `Covers.cleanup` (L293–L298) calls `os.remove` while iterating `lfs.dir(path)` directly instead of collecting filenames first.
  - **`Library.moveCatalog` ignores cover jobs and rename errors:** `library.lua` (L200) checks `Library.job` but not `Covers.busy()` or `Covers.sleep_job`, and ignores `os.rename` return values for `-wal`, `-shm`, and `covers_dir` (failing to move `-wal` alongside `.sqlite3` can lose uncheckpointed WAL transactions).
- **Fix:** Use per-process unique `.part` suffixes; ignore `.part` files in `Covers.cleanup`, collect names before deleting, and coordinate/serialize cleanup and cover downloads; refuse `Library.moveCatalog` while cover jobs are active and check/rollback (or checkpoint WAL before) DB and cover renames.

### 5. Setup wizard infinite bounce-back loop when step 1 is skipped
- **Status:** Fixed in 0.90.4. Mirrored to Concordance 0.92.1.
- **File:** `athenaeum.koplugin/athenaeum/support/quickstartcore.lua` (L122–L169)
- **Issue:** When step 1 has `step.skip(state) == true`:
  1. From the welcome screen, **Set up now** calls `self:go(1)` (`self.backward` is `nil`), skipping forward to step 2.
  2. Tapping **Back** on step 2 sets `self.backward = true`, skips backward through step 1 to `go(0)`, and returns to `self:start()` (welcome screen).
  3. Neither `self:start()` nor **Set up now** resets `self.backward = false`. Tapping **Set up now** again runs `go(1)` with `self.backward == true`, which immediately bounces back to `go(0)` → welcome screen forever.
- **Fix:** Reset `self.backward = false` in `QuickstartCore:start()` (and/or before `self:go(1)`). Mirror the fix to `../concordance/concordance.koplugin/concordance/quickstartcore.lua` since `scripts/test.sh` enforces byte equality.

---

## Medium Priority

### 6. SQLite write transaction held across HTTP requests in `Sync:syncSeries`
- **Status:** Fixed in 0.90.6, as planned. Every write in a sync now uses `Store:exclusive`, the book pages too: they read before writing, which SQLite can refuse without waiting if another process has written in between.
- **File:** `athenaeum.koplugin/athenaeum/catalog/sync.lua` (L244–L256, L209–L212, L298–L300)
- **Issue:** `store:begin()` wraps `self:eachPage(url, ...)` for an entire series. After page 1 runs `store:setSeries`, the SQLite write lock stays held across subsequent Wi-Fi HTTP requests, risking `SQLITE_BUSY` failures in UI writes and cover downloads after the 5 s busy timeout. Also, write transactions in `Sync:quick` (L298–L300) and `Sync:full`'s `deleteUnseen` (L209–L212) lack `pcall` + `store:rollback()`.
- **Fix:** Scope `store:begin()`/`store:commit()` per page inside the `eachPage` callback (matching `Sync:full`'s book upsert loop), and wrap all write transactions in `pcall` with rollback on error.
- **Assessment: valid, for series longer than one page.** Reproduced with a 5-book series and a page size of 3: another connection was refused its write during exactly one of nine requests, the one for the series' second page. `BEGIN` takes no lock until the first write, so a one-page series never holds it during a request. It matters a little more since 0.90.4, as saving a cover now takes the write lock too. The missing rollback in `quick` and `deleteUnseen` does no harm: the error reaches `runJob`, and closing the store rolls back.
- **Plan:** Not the per-page commit suggested, which could leave a series half updated. Collect all of a series' pages first, then write them in one short transaction. Use `Store:exclusive` (added in 0.90.4) for this and for the other two, which gives them the rollback as well. Test: a second connection writes during every request of a full sync.

### 7. Stale cover flags remain stuck in memory after `304 Not Modified`
- **Status:** Fixed in 0.90.7, as planned. The saved `etag` and `modified` are also only used for a book already shown with its cover: "not changed" would leave one whose cover the listing doesn't know of without it.
- **File:** `athenaeum.koplugin/athenaeum/library/jobs.lua` (L206–L216)
- **Issue:** `listingMayHaveChanged` checks `(r.covers.fetched or 0) > 0 or (r.covers.failed or 0) > 0`, omitting `(r.covers.unchanged or 0) > 0`. After **Refresh all covers** marks covers stale in memory (`b.cover_stale = true`), a batch where all covers return `304` clears `cover_stale` in SQLite but skips `Library.load()`. Scrolling then triggers on-demand `Covers.request()`, which re-downloads them unconditionally because `covers.lua` (L330) omits `etag`/`modified`.
- **Fix:** Add `or (r.covers.unchanged or 0) > 0` to `listingMayHaveChanged`.
- **Assessment: partly valid.** The flag does stay set in memory: `listingMayHaveChanged` returned false for a batch of 304s. The stated consequence is wrong, though: a book with a cover file is reported as ready even when it's stale, so scrolling doesn't ask for it again. By reading, only a request that already includes a stale book downloads it in full, which costs data but shows nothing wrong. `Covers.request` does omit `etag` and `modified`.
- **Plan:** Low priority. Count `unchanged` too, but only reload after the last batch (tracking `unchanged_total` across batches so a series of 304 batches interrupted by network loss still reloads once when `not more`), as reloading a large catalog after every batch of 304s would cost more than it saves. Pass `etag` and `modified` in on-demand requests — look them up from `store` inside the `Covers.download` subprocess rather than selecting `cover_etag`/`cover_modified` into UI memory for every row in `Store:listing()`. Test both. Only look them up for books that still have their cover file: a 304 for one without would leave it with no cover.

### 8. `Guard` omits `"sleep"` from `"library"` cascade and `Guard.statusText()`
- **Status:** Fixed in 0.90.7, as planned (`Guard.FEATURES`).
- **File:** `athenaeum.koplugin/athenaeum/support/guard.lua` (L70–L76, L314–L327)
- **Issue:** `"sleep"` is checked in `Guard.check()` and hooked in `zenos/sleep_cover.lua`, but missing from both the `"library"` failure cascade and `Guard.statusText()`. If `"sleep"` fails or is unavailable, Status reports *"Problems since KOReader started: none"*.
- **Fix:** Add `"sleep"` to both lists (ideally derived from a single feature-list constant).
- **Assessment: half valid.** The status text is wrong: it came out empty with `sleep` unavailable and again with it failed. The cascade omission is harmless, because `SleepCover` also requires `Guard.ok("history")`, which is in the cascade.
- **Plan:** One ordered feature list in `guard.lua`, used by both the cascade and `statusText`, so a new feature can't be left out of either. Test the status text for every feature in it.

### 9. Download queue stalls on fork failure; duplicate queuing while Wi-Fi connects
- **Status:** Fixed in 0.90.6, as planned. Also, a download queued by another's `on_done` now waits its turn: it used to start at once, and the next in the queue started alongside it.
- **Files:** `athenaeum.koplugin/athenaeum/folder/downloads.lua` (L172–L193), `athenaeum.koplugin/athenaeum/library.lua` (L657–L673)
- **Issue:** When `pollDownload()` pops `next_req` and `Subprocess.start` fails (`not pid`), `start()` calls `req.on_done` (without `pcall`) and returns without draining the remaining items in `Downloads.queue`, stranding them indefinitely. In `Library.download`, `Downloads.isQueued(id)` is checked before `NetworkMgr:runWhenConnected(go)`, so tapping Download twice while Wi-Fi is connecting queues duplicate downloads.
- **Fix:** Drain subsequent queued requests on `Subprocess.start` failure (wrapping `on_done` in `pcall`), and re-check `Downloads.isQueued(id)` inside `go()`.
- **Assessment: valid, both parts**, though "indefinitely" overstates it. Reproduced: after a failed start the remaining books stay queued, and tapping one says it's already downloading; the next download that does start picks the queue up again when it finishes. Two taps while Wi-Fi was connecting started the same book, to the same path, twice. By reading, the second would download everything again and then end in "A file with that name appeared meanwhile".
- **Plan:** On a failed start, call `on_done` through `pcall` and go on to the next request, in a loop rather than by recursion. Check `isQueued` again inside `go()` before `notify("Downloading …")` so a duplicate queued callback exits silently without a second toast. Tests: a failed start with several books queued, one whose `on_done` raises an error, and two taps while offline.

### 10. File handle / flush error handling in `Http.download`, `Covers`, and SQLite
- **Status:** Fixed in 0.90.7, as planned: every statement in `store.lua` that can be refused is closed on error, and `Store.with` and `Library.withStore` always close the database.
- **Files:** `athenaeum.koplugin/athenaeum/catalog/http.lua` (L78–L90), `athenaeum.koplugin/athenaeum/catalog/covers.lua` (L109–L115, L159–L162), `athenaeum.koplugin/athenaeum/catalog/store.lua` (L126–L207)
- **Issues:**
  - In `Http.download`, `ltn12.sink.file(file)` does not close `file` if `http.request` fails before reading headers, leaving `file` open when `os.remove(path)` runs.
  - `Covers.download` and `Covers.downloadSleepCover` ignore the return value of `f:close()`; on `ENOSPC`, buffered writes can fail only on close, renaming a truncated cover into place.
  - Prepared statements in `store.lua` (except `setFileNames`) and `Store` connections in `library.lua` are not closed on error paths.
- **Fix:** Close `file` before `os.remove` if `io.type(file) == "file"`; check `f:close()` return values (like `writeFile` in `updatecore.lua`); close SQLite statements/connections on error paths.
- **Assessment: mostly fixed in 0.90.4.** `Http.download` now closes its file on every path and reports write errors, and saving a cover checks `f:close()`. What remains is the SQLite part, which is valid. Reproduced: after `Store:setMeta` was refused because the database was busy, the next transaction on that connection failed with "cannot commit transaction - SQL statements in progress", because the refused statement was still open. It clears once the garbage collector runs, and most connections are short-lived, so it should be rare.
- **Plan:** Have `Store:run` and the longer prepared statements close on error, and add a `withStore(server, fn)` helper in `library.lua` that always closes the store. Test: a refused write followed by a successful transaction on the same connection.

### 11. `deleteSelectedFiles` hook doesn't normalize symlinked library paths
- **Status:** Fixed in 0.90.7. Checked in the emulator with ZenOS first: with the folder set as a symlink, no cloud book was listed at all. `Library.folder()` now gives the real path, and both delete hooks accept either path. The setting itself isn't changed. Paths saved earlier through the symlink are carried over at each load: the reading history's cloud entries, and the files' saved details until the next scan replaces them. Metadata edited in ZenOS for a cloud book under the old path isn't carried over.
- **File:** `athenaeum.koplugin/athenaeum/library.lua` (L582–L618)
- **Issue:** `FileManager:deleteFile` normalizes paths via `libraryPath(file)` to handle symlinks/`realpath`, while `FileManager:deleteSelectedFiles` (L599) checks `inLibrary(path)` directly.
- **Fix:** Normalize selected paths through `libraryPath(path)`.
- **Assessment: valid by reading, and part of something wider.** KOReader's file browser resolves the folder it opens, so selected paths are real paths; if the library folder is saved as a symlink, `inLibrary` is false for them and the hook does nothing. Choosing the folder in Athenæum's own chooser gives a real path, so this needs a default folder that is a symlink or a hand-edited setting. In that case ZenOS compares the folder by its exact text too, so cloud books may not be listed there at all.
- **Plan:** Two steps. First use `libraryPath()` in the hook, as suggested, with a test using a symlinked folder. Then check in the emulator whether cloud books appear in a symlinked folder; if not, resolve the folder once in `Library.folder()`. That changes the paths already saved for local files and history, so it needs a migration, and shouldn't be done without that check.

### 12. Details sheet UTF-8 summary truncation bug & KEPUB/CBR mislabeling
- **Status:** Fixed in 0.90.6, as planned. A format of unknown type, which can't be downloaded, is no longer listed.
- **File:** `athenaeum.koplugin/athenaeum/zenos/virtual.lua` (L397–L410)
- **Issues:**
  - L408 (`summary:sub(1, 400):gsub("[\128-\191]*$", ""):gsub("%s*%S*$", "") .. "…"`): stripping only continuation bytes leaves an orphaned UTF-8 lead byte if byte 400 cuts a multi-byte character; for summaries without ASCII spaces (e.g. CJK), `gsub("%s*%S*$", "")` deletes the entire summary, leaving only `"…"`.
  - L398–L401: `:match("epub")` labels `application/kepub+zip` as `"EPUB"` instead of `"KEPUB"`, and `:match("comicbook")` labels `application/vnd.comicbook-rar` (CBR) as `"CBZ"`.
- **Fix:** Strip incomplete UTF-8 sequences properly (including lead byte) and only trim to a word boundary when whitespace exists; reuse `Downloads.extension(f)` for format labels.
- **Assessment: partly valid.**
  - *Orphaned lead byte:* not valid. The next pattern removes the last word, and the stray byte with it; no broken text came out of the cases tried.
  - *Text without spaces:* valid, reproduced. 300 Chinese characters became just "…", and a title followed by Chinese text kept only the title.
  - *Labels:* valid by reading. KEPUB shows as EPUB and CBR as CBZ; the downloaded file itself gets the right extension. `application/octet-stream` shows as "STREAM".
- **Plan:** Cut at a character boundary (stripping any incomplete trailing UTF-8 sequence including its lead byte `[\192-\255]`, not reusing the old `gsub("[\128-\191]*$", "")` which only stayed valid because `%s*%S*$` deleted the last word), then go back to a space only if there is one near the end. Take labels from `Downloads.extension(f)`, in upper case. Tests: Chinese, mixed and plain English summaries, and one label per supported format.

### 13. E-reader performance: defeated lazy splitting, unbatched SQLite writes, UTF-8 `substr`
- **Files:** `athenaeum.koplugin/athenaeum/zenos/virtual.lua` (L93), `athenaeum.koplugin/athenaeum/zenos/zenos_source.lua` (L115–L120), `athenaeum.koplugin/athenaeum/folder/matcher.lua` (L110–L136), `athenaeum.koplugin/athenaeum/catalog/store.lua` (L376–L391), `athenaeum.koplugin/athenaeum/library/metadata.lua` (L98–L101)
- **Issues:**
  - `Store:listing()` defers splitting `_authors`/`_tags` via `ListingRow`, but `Virtual.setCatalog` → `signature()` accesses `b.authors` on every book immediately, and `ZenSource`'s `books()` splits `book.authors`/`book.tags` only to re-join them with `"\n"`. Using `rawget(b, "_authors")` / `rawget(b, "_tags")` preserves the optimization.
  - `Matcher.scan()` and `Store:markCoversStale(ids)` run individual autocommit SQLite statements (one flash fsync per file/book) without batching in transactions.
  - `library/metadata.lua` binds `#prefix` (UTF-8 byte length) to SQLite `substr(directory, 1, ?)` (UTF-8 character length), and prevents index use where `directory = ?` suffices (since `Library.on_device` only holds direct children of `folder`).
- **Assessment: mixed.** Timings are from a PC; an e-reader will be much slower, by an amount not measured.
  - *Lazy splitting:* valid but small: 6–7 ms for 5,000 books, against 0.1–0.2 ms using the raw text.
  - *`Matcher.scan`:* valid: 300 separate inserts took 10.9 ms, against 3.1 ms in one transaction. Flash storage should widen the gap.
  - *`markCoversStale(ids)`:* not valid. The only caller that passes ids passes one book.
  - *`substr`:* gives no wrong results. The byte length is never shorter than the character length, so the folder itself still matches, and only subfolders, which aren't used, can be missed. `directory = ?` is still worth having, as CoverBrowser has an index on it.
- **Plan:** Low priority; time it on a device before and after.
  - Use the raw text in `signature()` and `books()`, keeping the signature's value the same (`raw:gsub("\n", "\31")` since `_authors` is `\n`-joined while `signature()` uses `\31`), or accept that ZenOS rebuilds its listing once after the update.
  - In `Matcher.scan`, read the files first and write the results in batches. Don't wrap the whole scan in one transaction: it reads and hashes books, which would repeat finding 6.
  - Use `directory = ?` in `metadata.lua`.
- **Status:** Fixed after 0.90.8, as planned. The listing's key keeps its value, so ZenOS doesn't rebuild after the update. A scan saves 50 files at a time, so one that's stopped loses at most the last 50. On the same PC, a first scan of 300 small files went from 38 ms to 12 ms, and listing 5,000 cloud books for ZenOS from 30 ms to 18 ms. SQLite now searches CoverBrowser's index instead of reading the whole table. `markCoversStale(ids)` wasn't changed. Not timed on a device.

---

## Low Priority & Polish

### 14. Broad failure blast radius in `zenos_source.lua`
- **Status:** Fixed in 0.90.7, as planned. An error in the details sheet is also shown in Status. The statuses' feature is called `status`.
- **File:** `athenaeum.koplugin/athenaeum/zenos/zenos_source.lua` (L185–L196)
- **Issue:** `open`, `showContextMenu`, and `status` are wrapped in `protect("library", ...)`, so a bug in the details sheet UI or Concordance status lookup turns off the entire plugin instead of just `"open"` or `"zenos"`.
- **Assessment: valid, as a trade-off in the design.** Reproduced: one error in the details sheet turned off the library and the ten features that depend on it, so every cloud book disappears until KOReader restarts. Nothing in the git history says this was deliberate. Simply moving `open` to its own feature isn't enough: once off, ZenOS would try to open a file that doesn't exist.
- **Plan:** Catch errors from the details sheet inside `open` and `showContextMenu`: log them, show a message, and still return true so ZenOS doesn't try the missing file. Give `status` a feature of its own rather than `"zenos"`, which would take the Authors and Series tabs with it. Tests: an error in each leaves the cloud books listed.

### 15. `Sync.resolve` edge cases
- **Status:** Fixed in 0.90.7, with `socket.url.absolute` for a link's path only: it also tidies `//` and `..` in a query. Links that are already full URLs are left as they are. An address that isn't `http` or `https` gives a message saying so.
- **File:** `athenaeum.koplugin/athenaeum/catalog/sync.lua` (L59–L67)
- **Issue:** Query-only relative links (`?offset=20`) drop the base path segment, protocol-relative URLs (`//host/x`) are mangled, and a `base` without `scheme://host` crashes on `#origin`. Prefer `socket.url.absolute` (already used in `updatecore.lua`).
- **Assessment: valid, low priority.** All three reproduced, and `../` isn't resolved either. Calibre-Web uses links that start with `/`, which work, so this only affects other OPDS servers. An address without a scheme fails with a Lua error instead of a message.
- **Plan:** Use `socket.url.absolute`, which gave the right answer in every case tried, including the ones that already work. Report a catalog address without `http://` or `https://` clearly. Table-driven test of the link forms.

### 16. Minor edge cases
- `athenaeum.koplugin/athenaeum/zenos/history.lua` (L395–L402): `History.moved` saves `"history_cloud"` *after* `rh:_flush()` (which already runs `remember()`), risking clobbering concurrent changes; saving before `_flush` or only when `#changed == 0` is cleaner.
  - **Valid, for a different reason.** Nothing else runs at the same time, and saving after the flush is deliberate. But when one batch moves both a file that becomes a cloud book and an entry that was already one, the later save drops the first from the saved list (reproduced: two entries became one) until the next flush. **Plan:** save before the flush, or merge the two lists; test that batch.
  - **Status:** Fixed in 0.90.8 by merging the two lists, so a saved entry that isn't in the history just now is kept too.
- `athenaeum.koplugin/athenaeum/zenos/sleep_cover.lua` (L74, L159): `top.time <= ...` errors if `top.time` is `nil`; `SleepCover.update()` checks only `configuredType(nil) == "cover"`, missing `poweroff`/`reboot`-only cover configurations.
  - **`top.time`: not worth a fix of its own.** It does raise an error with no time, but KOReader itself compares these times, so an entry without one isn't realistic. Add `or 0` when next editing the file. **`poweroff`/`reboot`: valid, minor.** Reproduced: with the cover set only for power off, the full-size cover isn't fetched and the thumbnail is used. **Plan:** check all three in `update()`; test each.
  - **Status:** Both fixed in 0.90.8.
- `athenaeum.koplugin/athenaeum/support/updatecore.lua` (L173–L181, L416–L439, L575):
  - `U.scheduleCheck` is not wrapped in `Guard.task`.
    - **Valid, low.** An error in a scheduled function stops KOReader. **Plan:** wrap it with `Guard.task("jobs", …)` inside `U.scheduleCheck` (`updatecore.lua` already uses `Guard.task` in `inBackground`) or where `main.lua` schedules it.
    - **Status:** Fixed in 0.90.8, inside `U.scheduleCheck`. Concordance's own `updatecore.lua` has the same unwrapped call; not changed there.
  - `U.downloadAndInstall` writes `plugin.path .. ".new.zip"` in the subprocess, reads up to 4 MB into RAM in the parent, and `UpdateCore.install` writes the exact same `.new.zip` file to disk a second time.
    - **Valid but trivial.** The release zip is 112 KB, so 4 MB is only the limit. **Plan:** no change now; have `install` take a path if the updater is reworked.
  - `U.saveSettings` writes to `Settings.store()` without invalidating `Settings.all()`'s cached `merged` table (`support/settings.lua` L75–L87).
    - **Not a bug.** Nothing reads the updater's settings through `Settings.all()`; the updater reads the store directly. No change.
  - `UpdateCore.entryPath` does not reject NUL bytes (`\0`).
    - **Not reachable.** KOReader's archiver reads names as C strings, which end at the first NUL, and the zip's SHA-256 is checked first. No change.
- `athenaeum.koplugin/athenaeum/library/menu.lua` (L268, L317, L476): Async dialog callbacks (`PathChooser.onConfirm`, `refreshCovers` ConfirmBox, `chooseServer` ButtonDialog) are not wrapped with `Guard.task` (unlike `askMovedServer` on L441).
  - **Valid, low.** The setup wizard's screens and `checkCatalog`'s result callback have the same gap. **Plan:** wrap them with `Guard.task("jobs", …)`. For the wizard, pass the wrapper in as an option, as `quickstartcore.lua` must stay identical in Concordance.
  - **Status:** Fixed in 0.90.8. The wizard is wrapped in `library/quickstart.lua`, so the shared `quickstartcore.lua` is unchanged.
- `athenaeum.koplugin/athenaeum/folder/matcher.lua` (L66–L81): `readEpub` only matches double-quoted `full-path="..."` in `META-INF/container.xml` (not single quotes), and requires `dc:` prefix on `title`/`creator` despite accepting optional prefixes on `identifier`.
  - **Valid, low.** Reproduced: with single quotes nothing is read and the title falls back to the file name; without `dc:` the id is found but not the title or author. **Plan:** accept either quote and any or no prefix; test both. Check whether Concordance's own EPUB reader needs the same.
  - **Status:** Fixed in 0.90.8. A file already scanned is only read again when it changes. Concordance's reader (`id/scan.lua`) already accepts a prefix or none on the title and author, but still needs double quotes on `full-path`; not changed there.
- `athenaeum.koplugin/athenaeum/folder/downloads.lua` (L45–L48): `Downloads.extension` doesn't strip `[?#].*$` from `format.href` before matching extension fallbacks.
  - **Valid, low.** It only matters when the MIME type is unknown too. **Plan:** strip `[?#].*$` first; test it.
  - **Status:** Fixed in 0.90.8, as planned.
- `athenaeum.koplugin/athenaeum/library/metadata.lua` (L115–L121): Clearing a book's series or tags in the catalog doesn't clear CoverBrowser's cached `series`/`keywords` on downloaded copies (`want` is `nil`).
  - **Valid, but clearing isn't the right fix.** Reproduced: the old series and tags stay. By design the order is the reader's own change, then the catalog, then the file's own value, so an empty catalog value should bring back the file's. **Plan:** when a value that came from the catalog goes away, delete that book's CoverBrowser record so it's read again from the file; test it. **Caveat:** do not delete the CoverBrowser record statelessly whenever `have[key] ~= nil and catalog[key] == nil`, or a book whose EPUB has a series/tag that the catalog never had would be deleted and re-extracted on every `Library.load()`. Only invalidate when a catalog field actually transitions from non-empty to empty (e.g. detected during sync or tracked against the last applied catalog values).
  - **Status:** Fixed in 0.90.8, following the caveat. The sync notes a book in `meta` (`metadata_cleared:<uuid>`) when its authors, tags or series go from something to nothing. The next load with CoverBrowser running deletes those books' records, once. Values cleared before this fix aren't noticed.

---

## Found While Assessing

### 17. A moved catalog keeps syncing from the old address
- **Status:** Fixed in 0.90.5, as planned. The other saved links (books, covers, downloads) needed no change: the full sync that follows a move rewrites them.
- **Priority:** High.
- **Files:** `athenaeum.koplugin/athenaeum/catalog/sync.lua` (`Sync:endpoints`), `athenaeum.koplugin/athenaeum/library.lua` (`Library.moveCatalog`)
- **Issue:** `Sync:endpoints()` saves the catalog's full endpoint URLs in its database. When the server's address changes and the reader accepts the new one, `moveCatalog` keeps that database, and nothing clears the saved URLs. Reproduced: a full sync of a catalog moved to `https://new.test/opds` still asked `https://cwa.test/opds/…`. If the old address is gone, syncing fails; if it still answers, or now belongs to someone else, it is sent the login.
- **Plan:** Save the catalog's root address with the endpoints and look them up again whenever it differs. This also repairs catalogs that have already been moved, which clearing them in `moveCatalog` alone would not. Check whether other saved links (covers, downloads, series) are absolute and need the same. Tests: a sync after a move only asks the new address, and a database saved by 0.90.4 is repaired.

### 18. The login is sent to links on another host
- **Status:** Fixed in 0.90.6. The login is only sent to the catalog's own scheme, host and port. The one exception to strict matching: an `http` link to the host of an `https` catalog, whatever its port, is asked for at the catalog's own scheme, host **and port**, with the login. That covers the ports mentioned in the plan (a catalog on `:8443` whose proxy writes `http://host/…`, or an internal port), and the login still only goes to the catalog's address. `https` links to another port on the host count as another server. Redirects follow the same rule: one to `http` on the catalog's own host is asked for at the catalog's address, and any other from `https` to `http` is still refused.
- **Priority:** Medium.
- **File:** `athenaeum.koplugin/athenaeum/catalog/http.lua`
- **Issue:** 0.90.4 stopped the login following a redirect to another origin, but the first request always carries it, wherever its URL points. Reproduced: a link to `https://other.test/cover.jpg` in a catalog at `https://books.test/opds` was requested with the login.
- **Plan:** Send the login only when the URL's scheme, host and port match the catalog's, using the check already written for redirects (and reusing `refused(code, moved_to)` if another origin rejects the request). A server behind a reverse proxy may write links with another scheme or host, which would then be refused, so decide how to handle that first — note that silently rewriting same-host `http://` links to `https://` can still break non-standard ports (e.g. catalog on `:8443`, proxy emitting `http://host` on `:80` or an internal port), and Calibre-Web / CWA feeds emit relative `/opds/…` paths anyway, so strict origin matching is safer unless real-world proxies need rewriting. Tests: same origin, another host, another port, and `http` links in an `https` catalog.

---

## Tests, CI & Documentation

- **CI coverage:** `.github/workflows/ci.yml` only runs `scripts/test.sh` (luacheck + updater + settings), leaving `tests/athenaeum/test_athenaeum.lua` manual-only before releases. Also, `tests/athenaeum/test_athenaeum.lua` (L81–L86) omits `library/quickstart`, `zenos/sleep_cover`, and `support/quickstartcore` from its explicit module-load smoke list.
  - **Assessment:** Both true. Leaving the emulator tests to a manual step is documented in `RELEASING.md`, so it's a known gap rather than an oversight. The three modules are loaded through `library.lua` anyway, so the smoke list misses nothing in practice.
  - **Plan:** Try a CI job that runs `tests/athenaeum/run_tests.sh` on a KOReader Linux release; whether that works hasn't been checked. Keep the manual step until it does. Add the three modules to the list.
  - **Status:** The three modules were added in 0.90.8. The CI job is still to do.
- **Documentation drift:**
  - `USER_GUIDE.md` (L41–L42) still states that the cloud badge carries check/play/pause marks and that changing status requires downloading the book first, whereas `zenos/badge.lua` delegates status badges to ZenOS and `library/concordance.lua` (L190–L218) allows changing a cloud book's status from the details sheet.
  - `USER_GUIDE.md` (L51) mentions a *"Download EPUB / PDF…"* button rather than the `Download ›` format submenu (`library/menu.lua` L85–L97).
  - `athenaeum.koplugin/athenaeum/support/quickstartcore.lua` (L5) comment points to `athenaeum/support/quickstart.lua` instead of `athenaeum/library/quickstart.lua`.
  - (Fixed in 0.90.6.) `docs/DATABASE_SCHEMA.md` (L178) still described `meta.endpoints` as four lines rather than five (after 0.90.5 added the root URL).
  - **Assessment:** All four valid.
  - **Plan:** Rewrite those lines of the guide to match the current badge, the details sheet's "Read status" row (with Concordance) and the `Download ›` menu. Correct the comment in `quickstartcore.lua` here and in Concordance together, as `scripts/test.sh` requires the two files to be identical.
  - **Status:** The guide was corrected in 0.90.8. The `quickstartcore.lua` comment is still to do, as it needs the same change in Concordance.
