--[[
Library's background jobs (see library.lua): quick and full syncs, folder
checks and cover downloads, each in a subprocess, and when they run on
their own: a quick sync when the file browser opens, on wake-up and when
Wi-Fi connects; a full sync daily or weekly (later, see deferFullSync).
]]

local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local Covers = require("athenaeum/catalog/covers")
local Guard = require("athenaeum/support/guard")
local Matcher = require("athenaeum/folder/matcher")
local Store = require("athenaeum/catalog/store")
local Subprocess = require("athenaeum/support/subprocess")
local Timing = require("athenaeum/support/timing")
local Virtual = require("athenaeum/zenos/virtual")
local Library = require("athenaeum/library")

local notify, withStore, loadKey = Library.notify, Library.withStore, Library.loadKey

-- Automatic quick and full syncs (settings quick_sync, full_sync); a quick
-- sync that finds the book count changed runs a full sync anyway.
local HOUR = 60 * 60
local FULL_INTERVALS = { daily = 24 * HOUR, weekly = 7 * 24 * HOUR }
local PREFETCH_COVERS = 300          -- covers a batch after each sync, newest first (all, in batches, on a first sync)
local PREFETCH_SECONDS = 180        -- (a batch, also for "Download missing covers")
local MAX_CRASHES = 3               -- cover jobs dying in a row before giving up
local CHECK_DELAY = 3                -- s after the file browser opens: let it draw first
local QUICKSTART_DELAY = 4           -- s: after the plugins (Concordance's steps) are set up
local FULL_SYNC_DELAY = 120         -- s before an automatic full sync that's only due by time (see deferFullSync)
local FULL_SYNC_RETRY = 30          -- s to wait when another job is still running then

-- Syncing ----------------------------------------------------------------------

--- Whether quick syncs run automatically (when the file browser opens, on
-- wake-up and when Wi-Fi connects): on unless set to "never".
function Library.quickSyncOn()
    local s = Library.settings()
    return s.quick_sync ~= "never" and s.quick_sync ~= false
end

function Library.setQuickSync(on)
    Library.save("quick_sync", (not on) and "never" or nil)
end

--- "daily", "weekly" (the default) or "never".
function Library.fullSyncMode()
    local mode = Library.settings().full_sync
    if FULL_INTERVALS[mode] or mode == "never" then return mode end
    return "weekly"
end

-- The kinds of job (see Library.sync), and what each is called: in messages
-- (name), when it's started by hand (started; the folder check says
-- nothing), on the Status page while it runs (running) and in Timings
-- (timing).
Library.JOB_MODES = {
    quick = { name = _("quick sync"), started = _("Athenæum: quick sync…"),
        running = _("Quick sync running…"), timing = "sync (quick)" },
    full = { name = _("full sync"), started = _("Athenæum: full sync…"),
        running = _("Full sync running…"), timing = "sync (full)" },
    scan = { name = _("folder check"), running = _("Checking the folder…"), timing = "folder check" },
    covers = { name = _("cover download"), started = _("Athenæum: downloading covers…"),
        running = _("Downloading covers…"), timing = "covers (all)" },
    prefetch = { name = _("cover download"), started = _("Athenæum: downloading covers…"),
        running = _("Downloading covers…"), timing = "covers (prefetch)" },
}
local JOB_MODES = Library.JOB_MODES

-- escalated: a quick sync that became a full one.
local function jobName(mode, escalated)
    return JOB_MODES[escalated and "full" or mode].name
end
Library.jobName = jobName -- for the Status page (menu.lua)

local function runJob(server, folder, mode, db_path, wal, covers_dir, opts)
    local Sync = require("athenaeum/catalog/sync")
    local Http = require("athenaeum/catalog/http")
    local result = { mode = mode }
    local store = Store.open(db_path, wal)
    local ok, err = pcall(function()
        if mode == "covers" or mode == "prefetch" then
            util.makePath(covers_dir)
            -- In batches: if a job dies, only its batch is cut short.
            local batch = { limit = PREFETCH_COVERS, deadline = os.time() + PREFETCH_SECONDS, track = true }
            if mode == "prefetch" then
                result.covers = Covers.prefetch(Http.fetcher(server), server.url, store, covers_dir, batch)
            else
                -- "Download missing covers": also retry covers that failed
                -- before it started.
                batch.retry_before = opts.retry_before
                result.covers = Covers.downloadMissing(Http.fetcher(server), server.url, store, covers_dir, batch)
            end
            result.covers.results = nil
            return
        end
        if mode ~= "scan" then
            local sync = Sync.new{ store = store, root = server.url, fetch = Http.retrying(Http.fetcher(server)) }
            local r, serr
            if mode == "full" then
                r, serr = sync:full()
            else
                r, serr = sync:quick()
                local last_full = tonumber(store:getMeta("last_full_sync")) or 0
                local interval = FULL_INTERVALS[Library.fullSyncMode()]
                local due = interval and os.time() - last_full > interval
                if r and not r.needs_full and due and opts.defer_full then
                    -- Only due by time: an automatic sync leaves it for later
                    -- (see Library.deferFullSync).
                    r.full_due = true
                elseif r and (r.needs_full or due) then
                    r, serr = sync:full()
                    if r then r.escalated = true end
                end
            end
            result.sync, result.error = r, serr
            -- Removed books, and covers replaced by a new link.
            if r then Covers.cleanup(store, covers_dir) end
        end
        if folder then
            local t0 = Timing.start()
            result.scanned, result.removed = Matcher.scan(folder, store)
            result.scan_ms = Timing.since(t0)
        end
    end)
    store:close()
    if not ok then result.error = tostring(err) end
    return result
end


local function describeResult(r)
    if r.error then
        return T(_("Athenæum: %1 failed: %2"), jobName(r.mode, r.sync and r.sync.escalated), r.error)
    end
    if r.mode == "covers" and r.covers then
        local n = r.covers.fetched_total or r.covers.fetched
        local same = r.covers.unchanged_total or r.covers.unchanged or 0
        if r.covers.network_error then
            return T(_("Athenæum: %1 covers downloaded, then the network was lost."), n)
        end
        if same > 0 then
            return T(_("Athenæum: %1 covers downloaded, %2 unchanged."), n, same)
        end
        return T(_("Athenæum: %1 covers downloaded."), n)
    end
    local s = r.sync
    if not s then return _("Athenæum: device books checked.") end
    if s.deleted ~= nil then
        return T(_("Athenæum: %1 books (%2 new, %3 removed)."), s.total, s.added, s.deleted)
    end
    if s.added > 0 then return T(_("Athenæum: %1 new books."), s.added) end
    return _("Athenæum is up to date.")
end

-- Syncs, downloads and cover downloads need KOReader's subprocess and
-- network functions (Guard's "sync"). Without them the cached catalog is
-- still shown. True (and, unless quiet, a message) when they're off, or
-- the whole library is.
local function syncOff(quiet)
    if Library.isOff() then
        if not quiet then notify(Library.offReason()) end
        return true
    end
    if Guard.ok("sync") then return false end
    if not quiet then
        notify(_("Athenæum: syncing and downloads are off after a KOReader change. See Athenæum → Status."))
    end
    return true
end
Library.syncOff = syncOff -- for downloads (library.lua)

local jobDone

--- Starts a sync in a subprocess. mode: "quick", "full", "scan" (local
-- files only), "covers" (all missing covers) or "prefetch" (some). quiet: no notifications unless something changed or failed.
-- opts: carried from one cover batch to the next (see jobDone).
function Library.sync(mode, quiet, opts)
    if syncOff(quiet) then return false end
    if Library.job then
        if not quiet then
            notify(T(_("Athenæum: a %1 is already running."), jobName(Library.job.mode)))
        end
        return false
    end
    local server, folder = Library.server(), Library.folder()
    if not server then
        if not quiet then
            UIManager:show(require("ui/widget/infomessage"):new{
                text = _("Choose your library's OPDS catalog first: Athenæum → Catalog → Set up…"),
            })
        end
        return false
    end
    opts = opts or {}
    if mode == "covers" and not opts.retry_before then
        opts.retry_before, opts.manual = os.time(), not quiet
    end
    local db_path, wal, covers_dir = Library.dbPath(server), Device:canUseWAL(), Library.coversDir(server)
    local started, err = Subprocess.run(function()
        return runJob(server, folder, mode, db_path, wal, covers_dir, opts)
    end, {
        name = "sync result", interval = 1,
        on_done = function(result) jobDone(Library.job, result) end,
    })
    if not started then
        if not quiet then notify(T(_("Athenæum: %1 failed: %2"), jobName(mode), err)) end
        return false
    end
    Library.job = { mode = mode, quiet = quiet, opts = opts, db_path = db_path,
        started = os.time(), t0 = Timing.start() }
    local message = JOB_MODES[mode].started
    if message and not quiet then notify(message) end
    return true
end

-- A quick sync that found no new books, or a folder check that found no new,
-- changed or deleted files, or a cover download that got nothing, leaves the
-- listing as it is: skip reloading (quick syncs run on every wake-up).
local function listingMayHaveChanged(mode, r)
    if r.error then return true end
    if mode == "scan" then return (r.scanned or 0) > 0 or (r.removed or 0) > 0 end
    if mode == "quick" and r.sync and not r.sync.escalated then
        return (r.sync.added or 0) > 0 or (r.scanned or 0) > 0 or (r.removed or 0) > 0
    end
    if mode == "prefetch" or mode == "covers" then
        return not r.covers or (r.covers.fetched or 0) > 0 or (r.covers.failed or 0) > 0
    end
    return true
end

-- After a sync: whether a cover download might find something (new books,
-- a full sync's changes, or covers still missing or due a retry).
local function coversWanted(r)
    if r.sync.escalated or r.mode == "full" or (r.sync.added or 0) > 0 then return true end
    local st = Library.stats or {}
    if not st.covers_available then return true end
    return (st.covers or 0) < st.covers_available
end

Library._listingMayHaveChanged, Library._coversWanted = listingMayHaveChanged, coversWanted -- for tests

-- A job finished: result is what runJob returned, { error }, or nil if its
-- subprocess died.
jobDone = function(job, result)
    Library.job = nil
    local is_covers = job.mode == "covers" or job.mode == "prefetch"
    local crashes = 0
    if not result and is_covers then
        -- The job died (an image that crashes the decoder, or killed):
        -- skip the cover it was on and carry on, unless that keeps happening.
        local id, book = Store.with(job.db_path, Device:canUseWAL(), function(store)
            local on = Covers.recoverCrash(store)
            return on, on and store:getBook(on)
        end)
        crashes = (job.opts.crashes or 0) + 1
        logger.warn("Athenaeum: cover download stopped unexpectedly, on book", id, book and book.title)
        if id and crashes <= MAX_CRASHES then
            result = { covers = { fetched = 0, failed = 1, more = true } }
        else
            result = { error = _("it stopped unexpectedly") }
        end
    end
    result = result or { error = _("it stopped unexpectedly") }
    result.mode = job.mode
    result.finished = os.time()
    Library.last_result = result
    logger.info("Athenaeum: sync done", result)
    local label = JOB_MODES[result.sync and result.sync.escalated and "full" or job.mode].timing
    Timing.record(label .. ": job", Timing.since(job.t0), "in the background, from start to result (checked every second)")
    if result.sync then Timing.recordAll(result.sync.timing, label .. ": ") end
    if result.covers then Timing.recordAll(result.covers.timing, label .. ": ") end
    if result.scan_ms then
        Timing.record("folder check: scan files", result.scan_ms,
            string.format("%d files read", result.scanned or 0))
    end
    -- Cover downloads go in batches: "Download missing covers" until done,
    -- and after a sync while backfilling (most covers were missing).
    local covers = is_covers and result.covers
    local more = covers and covers.more and not result.error and Covers.canFetch()
    -- Covers the server said haven't changed (304) since the last load: only
    -- their stale marks are out of date here, so they're loaded once, after
    -- the last batch.
    local unloaded = covers and (job.opts.unloaded or 0) + (covers.unchanged or 0) or 0
    if listingMayHaveChanged(job.mode, result) or (unloaded > 0 and not more) then
        Library.load()
        unloaded = 0
    end
    if result.sync and result.sync.full_due and not result.error then Library.deferFullSync() end
    local changed = result.sync and ((result.sync.added or 0) > 0 or (result.sync.deleted or 0) > 0)
    if covers then
        covers.fetched_total = (job.opts.fetched or 0) + (covers.fetched or 0)
        covers.unchanged_total = (job.opts.unchanged or 0) + (covers.unchanged or 0)
    end
    local quiet = job.quiet and not job.opts.manual
    -- An automatic sync that couldn't reach the server (even after the
    -- retry in Http.retrying) says nothing: the next automatic one tries again.
    local offline = quiet and result.error and require("athenaeum/catalog/http").isNetworkError(result.error)
    if offline then
        logger.info("Athenaeum: automatic sync couldn't reach the server:", result.error)
    end
    if not more and not offline and (not quiet or result.error or changed) then
        if (job.mode ~= "scan" and job.mode ~= "prefetch") or result.error then
            notify(describeResult(result))
        end
    end
    if covers and covers.backfill_done then
        notify(T(_("Athenæum: all %1 covers downloaded."), Library.stats.covers or 0))
    end
    if more then
        local started = Library.sync(job.mode, true, { manual = job.opts.manual, retry_before = job.opts.retry_before,
            fetched = covers.fetched_total, unchanged = covers.unchanged_total, unloaded = unloaded, crashes = crashes })
        if not started and unloaded > 0 then Library.load() end
    elseif result.sync and not result.error and Covers.canFetch() and coversWanted(result) then
        -- After a sync, download some missing covers (newest books first).
        Library.sync("prefetch", true)
    end
end
Library._jobDone = jobDone -- for tests

--- Marks every downloaded cover out of date and downloads them all again
-- (after a confirmation).
function Library.refreshCovers()
    if syncOff(false) then return end
    local server = Library.server()
    if not server then return end
    if Library.job then
        notify(T(_("Athenæum: a %1 is already running."), jobName(Library.job.mode)))
        return
    end
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = T(_("Check all %1 covers for changes?\n\nThis runs in the background and can take a while."),
            Library.stats and Library.stats.covers or 0),
        ok_text = _("Refresh"),
        ok_callback = Guard.task("jobs", function()
            local n = withStore(server, function(store) return store:markCoversStale() end)
            logger.info("Athenaeum: refreshing", n, "covers")
            Library.load()
            Library.sync("covers")
        end),
    })
end

--- Called when the file browser opens: load, then sync if it's due.
-- The automatic sync to run now: "quick" (each time, when they're on), "full"
-- or nil. A quick sync also runs a full sync when one is due, so "full" only
-- when quick syncs are off.
local function syncDue()
    if Library.isOff() then return nil end
    local server = Library.server()
    if not server then return nil end
    local quick, full = Library.quickSyncOn(), FULL_INTERVALS[Library.fullSyncMode()]
    if not quick and not full then return nil end
    local NetworkMgr = require("ui/network/manager")
    if not NetworkMgr:isConnected() then return nil end
    if quick then return "quick" end
    local last_full = withStore(server, function(store) return tonumber(store:getMeta("last_full_sync")) end) or 0
    if os.time() - last_full > full then return "full" end
    return nil
end

-- An automatic full sync that's only due by time (daily or weekly) waits
-- FULL_SYNC_DELAY seconds rather than running at once. It takes a minute
-- or more of a single-core Kobo's processor and disk, which right after
-- startup or waking up is when the device is busiest (the listing being
-- built, the book being opened). One the books count calls for (books
-- removed or changed) still runs at once, and so does one asked for.
local fullSyncTask
local function deferredFullSync()
    if Library.job then
        UIManager:scheduleIn(FULL_SYNC_RETRY, fullSyncTask)
        return
    end
    if not Library.server() or not require("ui/network/manager"):isConnected() then
        return -- the next automatic sync finds it still due
    end
    Library.sync("full", true)
end
fullSyncTask = Guard.task("jobs", deferredFullSync)

--- Runs an automatic full sync in FULL_SYNC_DELAY seconds (or a little
-- later, if another job is running then).
function Library.deferFullSync()
    UIManager:unschedule(fullSyncTask)
    UIManager:scheduleIn(FULL_SYNC_DELAY, fullSyncTask)
end
Library._deferredFullSync = deferredFullSync -- for tests

-- Starts an automatic sync: one due by time, later.
local function startAutomatic(mode)
    if mode == "full" then
        Library.deferFullSync()
        return false
    end
    return Library.sync(mode, true, mode == "quick" and { defer_full = true } or nil)
end

--- Starts the automatic sync, if one is to run now (none while offline).
function Library.syncIfDue()
    if Library.job then return false end
    local mode = syncDue()
    return mode ~= nil and startAutomatic(mode)
end

-- Even without syncing, check the folder for new or changed files.
local function backgroundCheck()
    if Library.job or not Library.server() then return end
    local mode = syncDue()
    if mode then startAutomatic(mode) end
    if mode ~= "quick" then Library.sync("scan", true) end -- a quick sync checks the folder too
end
local scheduledCheck = Guard.task("jobs", backgroundCheck)

--- The setup wizard, if Athenæum or Concordance needs setting up (it checks).
function Library.scheduleQuickstart()
    UIManager:scheduleIn(QUICKSTART_DELAY, Guard.task("jobs", Library.maybeQuickstart))
end

--- The file browser opened: at startup, and again each time a book is closed.
function Library.onFileManagerReady()
    local t_start = Timing.start()
    Library.identity() -- listens for Concordance's changes, once it's there
    local server, folder = Library.server(), Library.folder()
    -- Reopened (after reading): the cloud books are still loaded. The
    -- background check below reloads them if files changed.
    local reopened = Library.loaded_key ~= nil
        and Library.loaded_key == loadKey(server, folder)
    if not reopened then Library.load() end
    if server then
        UIManager:unschedule(scheduledCheck)
        UIManager:scheduleIn(CHECK_DELAY, scheduledCheck)
    end
    -- The chosen catalog's URL changed: ask, once the browser is drawn.
    if not server then UIManager:scheduleIn(CHECK_DELAY, Guard.task("jobs", Library.askMovedServer)) end
    Library.scheduleQuickstart()
    Timing.record(reopened and "startup: plugin (reopened)" or "startup: plugin", Timing.since(t_start),
        reopened and "catalog already loaded" or "catalog load")
end

-- Network ----------------------------------------------------------------------

--- Wi-Fi connected: books drawn while offline got placeholder covers, so
-- redraw the library page (their covers are then asked for), and sync if
-- it's due.
function Library.onNetworkConnected()
    for _i, b in ipairs(Virtual.books) do b.cover_retry_at = nil end
    UIManager:scheduleIn(1, Guard.task("jobs", function()
        local FileManager = require("apps/filemanager/filemanager")
        local fm = FileManager.instance
        local fc = fm and fm.file_chooser
        if not (fc and Virtual.folder and fc.path) then return end
        if (fc.path:gsub("/+$", "")) ~= Virtual.folder then return end
        -- Only when the file browser is what's on screen (not ZenOS's Home
        -- page, a dialog's parent, or the reader).
        if UIManager:getTopmostVisibleWidget() ~= fm then return end
        Timing.record("network: redraw library", 0, "after Wi-Fi connected", true)
        fc:updateItems(1, true)
    end))
    Library.syncIfDue()
end

--- Woken up, in the file browser: sync (if Wi-Fi is still on; otherwise
-- when it connects).
function Library.onResume()
    Library.syncIfDue()
end
