# Athenæum Code Review

Reviewed 2026-12-22 at commit `5a1b6920` (`v0.90.3`).

## Overall Assessment

Clean, well-structured KOReader plugin with clear module boundaries (`catalog/`, `folder/`, `library/`, `zenos/`, `support/`), thoughtful failure isolation (`Guard`), strong attention to e-reader constraints (single-core CPU, FAT32 directory limits, e-ink repaints, flash fsyncs, LuaJIT 64-bit integer boxing), and unusually thorough unit and end-to-end test suites.

Baseline checks (`scripts/test.sh`):
- Syntax check & `luacheck`: 0 warnings / 0 errors across 39 files
- `tests/test_updatecore.lua`: 43 checks, 0 failures
- `tests/test_athenaeum_settings.lua`: 20 checks, 0 failures

---

## High Priority

### 1. Plugin stays partially active when ZenOS is missing or too old
- **Files:** `athenaeum.koplugin/main.lua` (L51–L103), `athenaeum.koplugin/athenaeum/library/quickstart.lua`, `athenaeum.koplugin/athenaeum/support/guard.lua`
- **Issue:** When `Virtual.install()` returns `false` because ZenOS is missing or `< Guard.ZENOS_VERSION`, `main.lua` notifies the user *"Athenæum needs ZenOS 4.5.0 or later. It's turned off."* (`Guard.unavailable.library` is set). However:
  - `main.lua` (L66–L67) still installs `Library.installDeleteHooks()` (`"delete"`) and `Library.installCatalogMetadataHook()` (`"metadata"`).
  - `main.lua` (L81) still calls `Library.onFileManagerReady()`, which loads the database, schedules background syncs/scans, and triggers `maybeQuickstart` (popping up Athenæum's setup wizard right after saying it is turned off).
  - `main.lua` (L88–L103) still runs `onNetworkConnected`, `onResume`, and `onAthenaeumSync`.
- **Fix:** Gate hook installation, `onFileManagerReady`, and event handlers in `main.lua` on `Guard.ok("library")`, and return `false` from `Library.quickstartNeeded()` when `not Guard.ok("library")` (preserving Concordance's own wizard behavior if Concordance is installed).

### 2. Basic Auth credentials can leak across HTTP redirects or HTTPS→HTTP downgrades
- **File:** `athenaeum.koplugin/athenaeum/catalog/http.lua` (L27–L45)
- **Issue:** `request()` passes `headers["Authorization"] = Http.auth(server)` into `socket.http.request` without `redirect = false`. LuaSocket follows up to 5 redirects by default and forwards caller headers (including `Authorization: Basic ...`) even across different origins or over a downgraded `http://` redirect. (By contrast, `support/updatecore.lua` L78–L119 explicitly disables auto-redirects and blocks HTTPS→HTTP downgrades.)
- **Fix:** Set `redirect = false`, follow 301/302/303/307/308 redirects in a bounded loop, refuse HTTPS→HTTP downgrades, and strip `Authorization` on cross-origin redirects (scheme, host, or port change). Ensure both `Http.get` and streaming `Http.download` handle redirects cleanly without leaking/corrupting files.

### 3. Unsanitized `book.id` in `Covers.fileFor` allows path traversal and breaks non-UUID OPDS IDs
- **Files:** `athenaeum.koplugin/athenaeum/catalog/covers.lua` (L62–L66, L77–L89), `athenaeum.koplugin/athenaeum/catalog/feed.lua` (L137)
- **Issue:** `Covers.sleepCoverPath` / `Covers.downloadSleepCover` validate `safeId(id)` (`^[%w%-]+$`), but `Covers.fileFor(id, ext)` interpolates `id` directly into `<bucket>/<id>.<ext>`. Because `feed.lua` keeps non-`urn:uuid:` `<id>` values verbatim, IDs containing `..` can write outside `covers_dir`, and URI-shaped Atom IDs containing `/` always fail to open because intermediate directories don't exist.
- **Fix:** Keep the existing filename layout for safe `^[%w%-]+$` IDs (so existing cover caches stay valid), and hash unsafe IDs (e.g., `ffi/sha2` MD5/SHA-256) in `Covers.fileFor`.

### 4. Subprocess races between on-demand covers, sync/cleanup jobs, and `Library.moveCatalog`
- **Files:** `athenaeum.koplugin/athenaeum/catalog/covers.lua` (L156–L176, L279–L305, L326–L353), `athenaeum.koplugin/athenaeum/library/jobs.lua` (L72–L109), `athenaeum.koplugin/athenaeum/library.lua` (L199–L216)
- **Issues:**
  - **Shared `.part` filename:** `Covers.download` writes to a deterministic `file .. ".part"` path. Concurrent on-demand `Covers.job` and `Library.job` (`covers`/`prefetch`) downloading the same cover can clobber each other's `.part` file and fail `os.rename`.
  - **`Covers.cleanup` racing `Covers.job`:** `runJob` calls `Covers.cleanup(store, covers_dir)` after a sync while an on-demand `Covers.job` may be running. `Covers.cleanup` snapshots `store:coverFiles()` and unlinks any file not in that set — including active `.part` files and newly renamed covers whose `store:setCover` ran after the snapshot (leaving `books.cover_file` pointing to a deleted file). Additionally, `Covers.cleanup` (L293–L298) calls `os.remove` while iterating `lfs.dir(path)` directly instead of collecting filenames first.
  - **`Library.moveCatalog` ignores cover jobs and rename errors:** `library.lua` (L200) checks `Library.job` but not `Covers.busy()` or `Covers.sleep_job`, and ignores `os.rename` return values for `-wal`, `-shm`, and `covers_dir` (failing to move `-wal` alongside `.sqlite3` can lose uncheckpointed WAL transactions).
- **Fix:** Use per-process unique `.part` suffixes; ignore `.part` files in `Covers.cleanup`, collect names before deleting, and coordinate/serialize cleanup and cover downloads; refuse `Library.moveCatalog` while cover jobs are active and check/rollback (or checkpoint WAL before) DB and cover renames.

### 5. Setup wizard infinite bounce-back loop when step 1 is skipped
- **File:** `athenaeum.koplugin/athenaeum/support/quickstartcore.lua` (L122–L169)
- **Issue:** When step 1 has `step.skip(state) == true`:
  1. From the welcome screen, **Set up now** calls `self:go(1)` (`self.backward` is `nil`), skipping forward to step 2.
  2. Tapping **Back** on step 2 sets `self.backward = true`, skips backward through step 1 to `go(0)`, and returns to `self:start()` (welcome screen).
  3. Neither `self:start()` nor **Set up now** resets `self.backward = false`. Tapping **Set up now** again runs `go(1)` with `self.backward == true`, which immediately bounces back to `go(0)` → welcome screen forever.
- **Fix:** Reset `self.backward = false` in `QuickstartCore:start()` (and/or before `self:go(1)`). Mirror the fix to `../concordance/concordance.koplugin/concordance/quickstartcore.lua` since `scripts/test.sh` enforces byte equality.

---

## Medium Priority

### 6. SQLite write transaction held across HTTP requests in `Sync:syncSeries`
- **File:** `athenaeum.koplugin/athenaeum/catalog/sync.lua` (L244–L256, L209–L212, L298–L300)
- **Issue:** `store:begin()` wraps `self:eachPage(url, ...)` for an entire series. After page 1 runs `store:setSeries`, the SQLite write lock stays held across subsequent Wi-Fi HTTP requests, risking `SQLITE_BUSY` failures in UI writes and cover downloads after the 5 s busy timeout. Also, write transactions in `Sync:quick` (L298–L300) and `Sync:full`'s `deleteUnseen` (L209–L212) lack `pcall` + `store:rollback()`.
- **Fix:** Scope `store:begin()`/`store:commit()` per page inside the `eachPage` callback (matching `Sync:full`'s book upsert loop), and wrap all write transactions in `pcall` with rollback on error.

### 7. Stale cover flags remain stuck in memory after `304 Not Modified`
- **File:** `athenaeum.koplugin/athenaeum/library/jobs.lua` (L206–L216)
- **Issue:** `listingMayHaveChanged` checks `(r.covers.fetched or 0) > 0 or (r.covers.failed or 0) > 0`, omitting `(r.covers.unchanged or 0) > 0`. After **Refresh all covers** marks covers stale in memory (`b.cover_stale = true`), a batch where all covers return `304` clears `cover_stale` in SQLite but skips `Library.load()`. Scrolling then triggers on-demand `Covers.request()`, which re-downloads them unconditionally because `covers.lua` (L330) omits `etag`/`modified`.
- **Fix:** Add `or (r.covers.unchanged or 0) > 0` to `listingMayHaveChanged`.

### 8. `Guard` omits `"sleep"` from `"library"` cascade and `Guard.statusText()`
- **File:** `athenaeum.koplugin/athenaeum/support/guard.lua` (L70–L76, L314–L327)
- **Issue:** `"sleep"` is checked in `Guard.check()` and hooked in `zenos/sleep_cover.lua`, but missing from both the `"library"` failure cascade and `Guard.statusText()`. If `"sleep"` fails or is unavailable, Status reports *"Problems since KOReader started: none"*.
- **Fix:** Add `"sleep"` to both lists (ideally derived from a single feature-list constant).

### 9. Download queue stalls on fork failure; duplicate queuing while Wi-Fi connects
- **Files:** `athenaeum.koplugin/athenaeum/folder/downloads.lua` (L172–L193), `athenaeum.koplugin/athenaeum/library.lua` (L657–L673)
- **Issue:** When `pollDownload()` pops `next_req` and `Subprocess.start` fails (`not pid`), `start()` calls `req.on_done` (without `pcall`) and returns without draining the remaining items in `Downloads.queue`, stranding them indefinitely. In `Library.download`, `Downloads.isQueued(id)` is checked before `NetworkMgr:runWhenConnected(go)`, so tapping Download twice while Wi-Fi is connecting queues duplicate downloads.
- **Fix:** Drain subsequent queued requests on `Subprocess.start` failure (wrapping `on_done` in `pcall`), and re-check `Downloads.isQueued(id)` inside `go()`.

### 10. File handle / flush error handling in `Http.download`, `Covers`, and SQLite
- **Files:** `athenaeum.koplugin/athenaeum/catalog/http.lua` (L78–L90), `athenaeum.koplugin/athenaeum/catalog/covers.lua` (L109–L115, L159–L162), `athenaeum.koplugin/athenaeum/catalog/store.lua` (L126–L207)
- **Issues:**
  - In `Http.download`, `ltn12.sink.file(file)` does not close `file` if `http.request` fails before reading headers, leaving `file` open when `os.remove(path)` runs.
  - `Covers.download` and `Covers.downloadSleepCover` ignore the return value of `f:close()`; on `ENOSPC`, buffered writes can fail only on close, renaming a truncated cover into place.
  - Prepared statements in `store.lua` (except `setFileNames`) and `Store` connections in `library.lua` are not closed on error paths.
- **Fix:** Close `file` before `os.remove` if `io.type(file) == "file"`; check `f:close()` return values (like `writeFile` in `updatecore.lua`); close SQLite statements/connections on error paths.

### 11. `deleteSelectedFiles` hook doesn't normalize symlinked library paths
- **File:** `athenaeum.koplugin/athenaeum/library.lua` (L582–L618)
- **Issue:** `FileManager:deleteFile` normalizes paths via `libraryPath(file)` to handle symlinks/`realpath`, while `FileManager:deleteSelectedFiles` (L599) checks `inLibrary(path)` directly.
- **Fix:** Normalize selected paths through `libraryPath(path)`.

### 12. Details sheet UTF-8 summary truncation bug & KEPUB/CBR mislabeling
- **File:** `athenaeum.koplugin/athenaeum/zenos/virtual.lua` (L397–L410)
- **Issues:**
  - L408 (`summary:sub(1, 400):gsub("[\128-\191]*$", ""):gsub("%s*%S*$", "") .. "…"`): stripping only continuation bytes leaves an orphaned UTF-8 lead byte if byte 400 cuts a multi-byte character; for summaries without ASCII spaces (e.g. CJK), `gsub("%s*%S*$", "")` deletes the entire summary, leaving only `"…"`.
  - L398–L401: `:match("epub")` labels `application/kepub+zip` as `"EPUB"` instead of `"KEPUB"`, and `:match("comicbook")` labels `application/vnd.comicbook-rar` (CBR) as `"CBZ"`.
- **Fix:** Strip incomplete UTF-8 sequences properly (including lead byte) and only trim to a word boundary when whitespace exists; reuse `Downloads.extension(f)` for format labels.

### 13. E-reader performance: defeated lazy splitting, unbatched SQLite writes, UTF-8 `substr`
- **Files:** `athenaeum.koplugin/athenaeum/zenos/virtual.lua` (L93), `athenaeum.koplugin/athenaeum/zenos/zenos_source.lua` (L115–L120), `athenaeum.koplugin/athenaeum/folder/matcher.lua` (L110–L136), `athenaeum.koplugin/athenaeum/catalog/store.lua` (L376–L391), `athenaeum.koplugin/athenaeum/library/metadata.lua` (L98–L101)
- **Issues:**
  - `Store:listing()` defers splitting `_authors`/`_tags` via `ListingRow`, but `Virtual.setCatalog` → `signature()` accesses `b.authors` on every book immediately, and `ZenSource`'s `books()` splits `book.authors`/`book.tags` only to re-join them with `"\n"`. Using `rawget(b, "_authors")` / `rawget(b, "_tags")` preserves the optimization.
  - `Matcher.scan()` and `Store:markCoversStale(ids)` run individual autocommit SQLite statements (one flash fsync per file/book) without batching in transactions.
  - `library/metadata.lua` binds `#prefix` (UTF-8 byte length) to SQLite `substr(directory, 1, ?)` (UTF-8 character length), and prevents index use where `directory = ?` suffices (since `Library.on_device` only holds direct children of `folder`).

---

## Low Priority & Polish

### 14. Broad failure blast radius in `zenos_source.lua`
- **File:** `athenaeum.koplugin/athenaeum/zenos/zenos_source.lua` (L185–L196)
- **Issue:** `open`, `showContextMenu`, and `status` are wrapped in `protect("library", ...)`, so a bug in the details sheet UI or Concordance status lookup turns off the entire plugin instead of just `"open"` or `"zenos"`.

### 15. `Sync.resolve` edge cases
- **File:** `athenaeum.koplugin/athenaeum/catalog/sync.lua` (L59–L67)
- **Issue:** Query-only relative links (`?offset=20`) drop the base path segment, protocol-relative URLs (`//host/x`) are mangled, and a `base` without `scheme://host` crashes on `#origin`. Prefer `socket.url.absolute` (already used in `updatecore.lua`).

### 16. Minor edge cases
- `athenaeum.koplugin/athenaeum/zenos/history.lua` (L395–L402): `History.moved` saves `"history_cloud"` *after* `rh:_flush()` (which already runs `remember()`), risking clobbering concurrent changes; saving before `_flush` or only when `#changed == 0` is cleaner.
- `athenaeum.koplugin/athenaeum/zenos/sleep_cover.lua` (L74, L159): `top.time <= ...` errors if `top.time` is `nil`; `SleepCover.update()` checks only `configuredType(nil) == "cover"`, missing `poweroff`/`reboot`-only cover configurations.
- `athenaeum.koplugin/athenaeum/support/updatecore.lua` (L173–L181, L416–L439, L575):
  - `U.scheduleCheck` is not wrapped in `Guard.task`.
  - `U.downloadAndInstall` writes `plugin.path .. ".new.zip"` in the subprocess, reads up to 4 MB into RAM in the parent, and `UpdateCore.install` writes the exact same `.new.zip` file to disk a second time.
  - `U.saveSettings` writes to `Settings.store()` without invalidating `Settings.all()`'s cached `merged` table (`support/settings.lua` L75–L87).
  - `UpdateCore.entryPath` does not reject NUL bytes (`\0`).
- `athenaeum.koplugin/athenaeum/library/menu.lua` (L268, L317, L476): Async dialog callbacks (`PathChooser.onConfirm`, `refreshCovers` ConfirmBox, `chooseServer` ButtonDialog) are not wrapped with `Guard.task` (unlike `askMovedServer` on L441).
- `athenaeum.koplugin/athenaeum/folder/matcher.lua` (L66–L81): `readEpub` only matches double-quoted `full-path="..."` in `META-INF/container.xml` (not single quotes), and requires `dc:` prefix on `title`/`creator` despite accepting optional prefixes on `identifier`.
- `athenaeum.koplugin/athenaeum/folder/downloads.lua` (L45–L48): `Downloads.extension` doesn't strip `[?#].*$` from `format.href` before matching extension fallbacks.
- `athenaeum.koplugin/athenaeum/library/metadata.lua` (L115–L121): Clearing a book's series or tags in the catalog doesn't clear CoverBrowser's cached `series`/`keywords` on downloaded copies (`want` is `nil`).

---

## Tests, CI & Documentation

- **CI coverage:** `.github/workflows/ci.yml` only runs `scripts/test.sh` (luacheck + updater + settings), leaving `tests/athenaeum/test_athenaeum.lua` manual-only before releases. Also, `tests/athenaeum/test_athenaeum.lua` (L81–L86) omits `library/quickstart`, `zenos/sleep_cover`, and `support/quickstartcore` from its explicit module-load smoke list.
- **Documentation drift:**
  - `USER_GUIDE.md` (L41–L42) still states that the cloud badge carries check/play/pause marks and that changing status requires downloading the book first, whereas `zenos/badge.lua` delegates status badges to ZenOS and `library/concordance.lua` (L190–L218) allows changing a cloud book's status from the details sheet.
  - `USER_GUIDE.md` (L51) mentions a *"Download EPUB / PDF…"* button rather than the `Download ›` format submenu (`library/menu.lua` L85–L97).
  - `athenaeum.koplugin/athenaeum/support/quickstartcore.lua` (L5) comment points to `athenaeum/support/quickstart.lua` instead of `athenaeum/library/quickstart.lua`.
