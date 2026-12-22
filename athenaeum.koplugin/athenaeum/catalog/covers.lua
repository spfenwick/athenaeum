--[[
Cover images for cloud books, downloaded from the catalog and kept in a
folder next to the catalog database (the server's own files, mostly small
WebP thumbnails). Files go in subfolders named after the first two
characters of the book's UUID ("0f/0f3c….webp"): on FAT32 (Kobo and Kindle
user storage) one folder holds only about 13,000 files with names this long.

Covers.download(fetch, root, store, dir, books, opts)
    blocking: downloads covers for books ({ id, href }), records them in the
    store. Runs in a subprocess (on-demand jobs here, or the sync job).
Covers.request(books)
    asks for covers in the background (ZenOS asks through the book source's
    fetchCovers, see virtual.lua's Virtual.fetchCovers). Several requests
    while a download runs are batched into the next one.
Covers.busy()
    true while downloading, so file browsers keep polling for covers.
Covers.downloadSleepCover(fetch, root, dir, book) / Covers.requestSleepCover(book, done)
    one book's full-size cover, for the sleep screen (zenos/sleep_cover.lua),
    kept in the "sleep" subfolder: only the newest one is kept.
]]

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local Covers = {
    config = nil,   -- { server, db_path, dir, wal }
    job = nil,      -- { pid, fd, books }
    pending = {},   -- id -> book, asked for while a job runs
    pending_count = 0,
    sleep_job = nil, -- { pid, fd, id, done }: a full-size cover for the sleep screen
    on_arrived = nil, -- function(books) whose cover state a job changed
    current = nil,  -- function(book) -> the catalog's table for that book now, or nil
}

local RETRY_AFTER = 24 * 60 * 60 -- covers the server couldn't provide
local RETRY_SOON = 2 * 60        -- covers not attempted (network lost)
-- Store key naming the cover a background job is on: if the job dies (a
-- crash decoding an image, or killed), that cover is skipped afterwards.
Covers.PROGRESS_KEY = "cover_in_progress"

--- File extension from an image's first bytes.
function Covers.imageType(data)
    if type(data) ~= "string" or #data < 12 then return nil end
    if data:sub(1, 4) == "RIFF" and data:sub(9, 12) == "WEBP" then return "webp" end
    if data:sub(1, 3) == "\255\216\255" then return "jpg" end
    if data:sub(1, 8) == "\137PNG\r\n\26\n" then return "png" end
    if data:sub(1, 4) == "GIF8" then return "gif" end
    return nil
end

local function imageSize(data)
    local RenderImage = require("ui/renderimage")
    local ok, bb = pcall(RenderImage.renderImageData, RenderImage, data, #data, false)
    if not ok or not bb then return nil end
    local w, h = bb:getWidth(), bb:getHeight()
    bb:free()
    return w, h
end

-- An id that can be a file name as it is: a UUID, usually. Another catalog's
-- ids can be anything (a URL, "../x").
local function safeId(id)
    return type(id) == "string" and id:match("^[%w%-]+$") ~= nil
end

--- Cover file name for a book, relative to the covers folder: in a
-- subfolder named after the first two characters of its id. An id that
-- isn't safe as a file name is replaced by "_" and its MD5 (no safe id
-- starts with "_"), in the subfolder named after the MD5.
function Covers.fileFor(id, ext)
    if not safeId(id) then
        local hash = require("ffi/sha2").md5(tostring(id))
        return hash:sub(1, 2) .. "/_" .. hash .. "." .. ext
    end
    local bucket = id:sub(1, 2):lower()
    if not bucket:match("^%w%w$") then bucket = "_" end
    return bucket .. "/" .. id .. "." .. ext
end

-- Writes data to path whole or not at all: to a file of this process's own
-- first (two jobs can be downloading the same cover), then renamed.
local function saveFile(path, data)
    require("ffi/posix_h")
    local tmp = string.format("%s.%d.part", path, require("ffi").C.getpid())
    local f = io.open(tmp, "wb")
    local written = f and f:write(data)
    if f then written = f:close() and written end
    if written and os.rename(tmp, path) then return true end
    os.remove(tmp)
    return false
end

-- Full-size covers for the sleep screen --------------------------------------------

-- Subfolder of the covers folder (book covers' subfolders are two
-- characters, or "_"). Holds one file, "<id>.<ext>": the cover of the newest
-- cloud book in the history.
Covers.SLEEP_DIR = "sleep"

local SLEEP_EXTS = { "jpg", "png", "webp", "gif" }

--- The book's full-size cover in dir (the covers folder), or nil.
function Covers.sleepCoverPath(dir, id)
    if not (dir and safeId(id)) then return nil end
    for _i, ext in ipairs(SLEEP_EXTS) do
        local p = dir .. "/" .. Covers.SLEEP_DIR .. "/" .. id .. "." .. ext
        if lfs.attributes(p, "mode") == "file" then return p end
    end
    return nil
end

--- Blocking: downloads one book's full-size cover ({ id, href }) into the
-- sleep folder, removing the one there before (it's for an older book).
-- opts.image_size as for Covers.download. Returns { file = path, w, h },
-- { failed = true } (the server had no usable image) or { network_error }.
function Covers.downloadSleepCover(fetch, root, dir, book, opts)
    opts = opts or {}
    local measure = opts.image_size or imageSize
    if not (safeId(book.id) and book.href) then return { failed = true } end
    local data, err, kind = fetch(require("athenaeum/catalog/sync").resolve(root, book.href))
    if data == nil and kind ~= "http" then return { network_error = err or "network error" } end
    local ext = Covers.imageType(data)
    local w, h
    if ext then w, h = measure(data) end
    if not (w and h) then return { failed = true } end
    local sleep_dir = dir .. "/" .. Covers.SLEEP_DIR
    lfs.mkdir(sleep_dir) -- fails harmlessly if it exists
    local path = sleep_dir .. "/" .. book.id .. "." .. ext
    if not saveFile(path, data) then
        return { network_error = "couldn't save the cover" }
    end
    -- Only the newest is kept.
    local ok, iter, d = pcall(lfs.dir, sleep_dir)
    if ok then
        local old = {}
        for name in iter, d do
            if name ~= "." and name ~= ".." and sleep_dir .. "/" .. name ~= path then old[#old + 1] = name end
        end
        for _i, name in ipairs(old) do os.remove(sleep_dir .. "/" .. name) end
    end
    return { file = path, w = w, h = h }
end

--- Downloads covers, writing each file atomically and recording it in the
-- store. books: { id, href, etag, modified }; with etag or modified (the
-- cover kept here), it's asked for only if it changed. opts: { now =
-- os.time, deadline = unix time to stop at, image_size = function(data) ->
-- w, h, track = true to record the cover being worked on under
-- PROGRESS_KEY }. Returns { fetched, failed, unchanged, results = { [id] =
-- { file, w, h }, { unchanged = true } or false } }.
function Covers.download(fetch, root, store, dir, books, opts)
    opts = opts or {}
    local now = opts.now or os.time
    local measure = opts.image_size or imageSize
    local resolve = require("athenaeum/catalog/sync").resolve
    local clock = require("athenaeum/support/timing").clock
    local result = { fetched = 0, failed = 0, unchanged = 0, results = {} }
    local t_start = clock()
    local spent = { network = 0, reading = 0, saving = 0, bytes = 0 }
    -- Keeps a downloaded image, or marks the cover failed.
    local function save(book, data, headers)
        spent.bytes = spent.bytes + (type(data) == "string" and #data or 0)
        local ext = Covers.imageType(data)
        local w, h, t0
        if ext then
            t0 = clock()
            w, h = measure(data)
            spent.reading = spent.reading + (clock() - t0)
        end
        if w and h then
            t0 = clock()
            local file = Covers.fileFor(book.id, ext)
            lfs.mkdir(dir .. "/" .. file:match("^[^/]+")) -- fails harmlessly if it exists
            local saved
            -- The file and its record together, under the database's write
            -- lock: Covers.cleanup, in another process, sees both or neither.
            store:exclusive(function()
                saved = saveFile(dir .. "/" .. file, data)
                if saved then
                    headers = type(headers) == "table" and headers or {}
                    store:setCover(book.id, file, w, h,
                        { etag = headers["etag"], modified = headers["last-modified"], checked = now() })
                end
            end)
            spent.saving = spent.saving + (clock() - t0)
            if saved then
                result.fetched = result.fetched + 1
                result.results[book.id] = { file = file, w = w, h = h }
            else
                w = nil
            end
        end
        if not w then
            store:setCoverFailed(book.id, now())
            result.failed = result.failed + 1
            result.results[book.id] = false
        end
    end
    for _i, book in ipairs(books) do
        if opts.deadline and now() >= opts.deadline then break end
        if opts.track then store:setMeta(Covers.PROGRESS_KEY, book.id) end
        local t0 = clock()
        local conditional
        if book.etag or book.modified then
            conditional = { ["If-None-Match"] = book.etag, ["If-Modified-Since"] = book.modified }
        end
        local data, err, kind, headers = fetch(resolve(root, book.href), conditional)
        spent.network = spent.network + (clock() - t0)
        if kind == "not_modified" then
            store:setCoverUnchanged(book.id, now())
            result.unchanged = result.unchanged + 1
            result.results[book.id] = { unchanged = true }
        elseif data == nil and kind ~= "http" then
            -- Not reached (Wi-Fi off, device asleep...): stop here, and don't
            -- count it against the covers.
            result.network_error = err or "network error"
            break
        else
            save(book, data, headers)
        end
    end
    if opts.track then store:setMeta(Covers.PROGRESS_KEY, nil) end
    local n = result.fetched + result.failed + result.unchanged
    if n > 0 then
        result.timing = {
            total = { ms = clock() - t_start, note = string.format("%d covers, %.1f MB, %.0f ms a cover",
                n, spent.bytes / 1048576, (clock() - t_start) / n) },
            network = { ms = spent.network },
            ["reading images"] = { ms = spent.reading },
            saving = { ms = spent.saving },
        }
    end
    return result
end

--- Gives books (for Covers.download) the etag and modified of the covers
-- kept here, so those are fetched only if they changed. Only for books shown
-- with theirs (shown), and whose file is there: "not changed" would leave
-- another with no cover.
function Covers.addValidators(store, dir, books)
    for _i, book in ipairs(books) do
        local etag, modified, file
        if book.shown then etag, modified, file = store:coverValidators(book.id) end
        if file and (lfs.attributes(dir .. "/" .. file, "size") or 0) > 0 then
            book.etag, book.modified = etag, modified
        end
    end
end

--- Downloads missing covers, newest books first. opts as above, plus
-- limit (a batch: result.more then says whether to start another) and
-- retry_before (also retry covers that failed before this time; by default
-- those that failed more than a day ago; retry_all: all of them).
function Covers.downloadMissing(fetch, root, store, dir, opts)
    opts = opts or {}
    local clock = opts.now or os.time
    local function retryBefore()
        if opts.retry_before then return opts.retry_before end
        return opts.retry_all and clock() + 1 or clock() - RETRY_AFTER
    end
    local books = store:missingCovers(opts.limit, retryBefore())
    local result = Covers.download(fetch, root, store, dir, books, opts)
    if opts.limit and not result.network_error then
        result.left = #store:missingCovers(1, retryBefore()) > 0
        result.more = result.left and result.fetched + result.failed + result.unchanged > 0
    end
    return result
end

--- After a job died: marks the cover it was on as failed (retried like any
-- failed cover). Returns that book's id, or nil.
function Covers.recoverCrash(store, now)
    local id = store:getMeta(Covers.PROGRESS_KEY)
    if not id then return nil end
    store:setCoverFailed(id, now or os.time())
    store:setMeta(Covers.PROGRESS_KEY, nil)
    return id
end

--- The download after each sync: a batch of missing covers (opts as for
-- downloadMissing, with limit). When most covers are missing (a first sync),
-- it switches to backfilling, kept in the store until every cover is done:
-- result.more says to start the next batch at once, result.backfill_done
-- that the last one was fetched. A lost network leaves backfilling on, so
-- the next sync carries on.
function Covers.prefetch(fetch, root, store, dir, opts)
    opts = opts or {}
    local backfill = store:getMeta("covers_backfill") == "1"
    if not backfill then
        local with_cover, downloaded, failed = store:coverCounts()
        if with_cover - downloaded - failed > with_cover / 2 then
            backfill = true
            store:setMeta("covers_backfill", "1")
        end
    end
    local result = Covers.downloadMissing(fetch, root, store, dir, opts)
    result.backfill = backfill
    if not backfill then
        result.more = nil
    elseif result.left == false then
        store:setMeta("covers_backfill", nil)
        result.backfill_done = true
    end
    return result
end

-- The names in a folder, read before anything in it is removed; nil if it
-- can't be read.
local function namesIn(dir)
    local ok, iter, d = pcall(lfs.dir, dir)
    if not ok then return nil end
    local names = {}
    for name in iter, d do
        if name ~= "." and name ~= ".." then names[#names + 1] = name end
    end
    return names
end

local CLEANUP_BATCH = 100 -- files removed at a time, letting others write in between

--- Removes cover files no book uses (books gone from the catalog), and
-- what's left of downloads that died (.part files). Returns how many were
-- removed. A cover download may be running in another process: files are
-- removed under the database's write lock, checked again there. Covers are
-- written and recorded under it too (Covers.download), so a .part file
-- still there then is nobody's.
function Covers.cleanup(store, dir)
    local files = {}
    for _i, name in ipairs(namesIn(dir) or {}) do
        if name == Covers.SLEEP_DIR then -- luacheck: ignore 542
            -- Not a book's list cover (see downloadSleepCover): kept.
        elseif lfs.attributes(dir .. "/" .. name, "mode") == "directory" then
            for _j, sub in ipairs(namesIn(dir .. "/" .. name) or {}) do files[#files + 1] = name .. "/" .. sub end
        else
            files[#files + 1] = name
        end
    end
    local used = store:coverFiles()
    local unused = {}
    for _i, file in ipairs(files) do
        if not used[file] then unused[#unused + 1] = file end
    end
    local removed = 0
    for first = 1, #unused, CLEANUP_BATCH do
        local ok, err = pcall(store.exclusive, store, function()
            local used_now = store:coverFiles()
            for i = first, math.min(first + CLEANUP_BATCH - 1, #unused) do
                if not used_now[unused[i]] and os.remove(dir .. "/" .. unused[i]) then removed = removed + 1 end
            end
        end)
        if not ok then
            -- The next sync cleans up: not a reason for this one to fail.
            logger.warn("Athenaeum: cleaning up covers:", err)
            break
        end
    end
    return removed
end

-- In the UI process -----------------------------------------------------------------

function Covers.configure(config)
    Covers.config = config
    if config and config.dir then require("util").makePath(config.dir) end
end

function Covers.canFetch()
    if not (Covers.config and Covers.config.server) then return false end
    -- Guard's "sync": KOReader's subprocess and network functions.
    if not require("athenaeum/support/guard").ok("sync") then return false end
    local NetworkMgr = require("ui/network/manager")
    return NetworkMgr:isConnected() and true or false
end

function Covers.busy()
    return Covers.job ~= nil
end

local function start(books)
    local cfg = Covers.config
    if not cfg or #books == 0 then return false end
    local list = {}
    for _i, b in ipairs(books) do
        table.insert(list, { id = b.id, href = b.cover_href, shown = b.cover_file ~= nil })
    end
    local pid, fd = require("athenaeum/support/subprocess").start(function()
        local Store = require("athenaeum/catalog/store")
        local Http = require("athenaeum/catalog/http")
        local result
        local ok, err = pcall(function()
            Store.with(cfg.db_path, cfg.wal, function(store)
                Covers.addValidators(store, cfg.dir, list)
                result = Covers.download(Http.fetcher(cfg.server), cfg.server.url, store, cfg.dir, list)
            end)
        end)
        if not ok then result = { error = tostring(err), results = {} } end
        return result
    end)
    if not pid then
        logger.warn("Athenaeum: can't start cover download", fd)
        return false
    end
    local ids = {}
    for _i, b in ipairs(books) do ids[b.id] = true end
    Covers.job = { pid = pid, fd = fd, books = books, ids = ids, started = require("athenaeum/support/timing").start() }
    local UIManager = require("ui/uimanager")
    UIManager:scheduleIn(0.5, Covers.poll)
    return true
end

--- Asks for covers of these books (Virtual book tables with id and
-- cover_href). Returns true if they'll be fetched.
function Covers.request(books)
    if not Covers.canFetch() then return false end
    local fresh = {}
    for _i, b in ipairs(books) do
        if b.cover_href and (not b.cover_file or b.cover_stale) and not b.cover_failed
                and not (b.cover_retry_at and b.cover_retry_at > os.time()) then
            if Covers.job then
                -- Asked again while its download runs (ZenOS repeats a
                -- page's request until the covers arrive): not queued twice.
                if not Covers.pending[b.id] and not (Covers.job.ids and Covers.job.ids[b.id]) then
                    Covers.pending[b.id] = b
                    Covers.pending_count = Covers.pending_count + 1
                end
            else
                table.insert(fresh, b)
            end
        end
    end
    if Covers.job then return true end
    return start(fresh) or #fresh == 0
end

-- The catalog's current table for a book, when a reload replaced the one
-- a job was given; nil otherwise.
local function live(b)
    local cur = Covers.current and Covers.current(b)
    if type(cur) == "table" and cur ~= b then return cur end
end

local function pollCovers()
    local job = Covers.job
    if not job then return end
    local done, result = require("athenaeum/support/subprocess").collect(job, "covers result")
    if not done then
        require("ui/uimanager"):scheduleIn(0.5, Covers.poll)
        return
    end
    -- Not busy any more, whatever happens below.
    Covers.job = nil
    result = result or { error = "the cover download stopped unexpectedly", results = {} }
    if result.error then logger.warn("Athenaeum: covers:", result.error) end
    local Timing = require("athenaeum/support/timing")
    Timing.recordAll(result.timing, "covers on demand: ")
    Timing.record("covers on demand: wait", Timing.since(job.started),
        string.format("%d covers, from asking to having them", #job.books))
    local now = os.time()
    local results = type(result.results) == "table" and result.results or {}
    local function apply(b, r)
        if r and r.unchanged then
            b.cover_stale = nil
        elseif r then
            b.cover_file, b.cover_w, b.cover_h = r.file, r.w, r.h
            b.cover = nil -- covers_dir/cover_file (Virtual.coverPath), a decode failure forgotten
            b.cover_failed, b.cover_retry_at, b.cover_stale = nil, nil, nil
        elseif r == false then
            -- The server had no usable cover: the store retries it in a day.
            b.cover_failed = now
        else
            -- Not attempted (network lost, or the job died): try again soon,
            -- or when Wi-Fi reconnects.
            b.cover_retry_at = now + RETRY_SOON
        end
    end
    local reported = {}
    for _i, b in ipairs(job.books) do
        local r = results[b.id]
        apply(b, r)
        -- The catalog may have been reloaded during the job (a folder check,
        -- a sync): its new table for the book gets the result too, or the
        -- cover would be asked for, and downloaded, again.
        local cur = live(b)
        if cur then apply(cur, r) end
        reported[#reported + 1] = cur or b
    end
    -- Start the next batch before reporting, so busy() stays true for it.
    local next_books = {}
    for _id, b in pairs(Covers.pending) do
        local cur = live(b) or b
        if not cur.cover_file or cur.cover_stale then table.insert(next_books, cur) end
    end
    Covers.pending, Covers.pending_count = {}, 0
    if #next_books > 0 and not start(next_books) then
        -- Couldn't start: reported too (redrawn without a cover), to try
        -- again soon.
        for _i, b in ipairs(next_books) do
            b.cover_retry_at = now + RETRY_SOON
            reported[#reported + 1] = b
        end
    end
    -- Every book asked for changed state (cover, none, or retry later).
    if Covers.on_arrived and #reported > 0 then
        local ok, err = pcall(Covers.on_arrived, reported)
        if not ok then logger.warn("Athenaeum: covers: on_arrived:", err) end
    end
end

function Covers.poll()
    return require("athenaeum/support/guard").call("jobs", pollCovers)
end

local function pollSleepCover()
    local job = Covers.sleep_job
    if not job then return end
    local done, result = require("athenaeum/support/subprocess").collect(job, "sleep cover result")
    if not done then
        require("ui/uimanager"):scheduleIn(1, Covers.pollSleepCover)
        return
    end
    Covers.sleep_job = nil
    if type(result) ~= "table" then result = { network_error = "the cover download stopped unexpectedly" } end
    if result.network_error then logger.info("Athenaeum: sleep cover:", result.network_error) end
    if job.done then job.done(job.id, result) end
end

function Covers.pollSleepCover()
    return require("athenaeum/support/guard").call("jobs", pollSleepCover)
end

--- Downloads a book's full-size cover in the background (book: { id,
-- cover_full_href }); done(id, result) gets downloadSleepCover's result.
-- Returns true if it was started (false: no network or server, or one is
-- downloading already).
function Covers.requestSleepCover(book, done)
    if Covers.sleep_job or not book.cover_full_href or not Covers.canFetch() then return false end
    local cfg = Covers.config
    local item = { id = book.id, href = book.cover_full_href }
    local pid, fd = require("athenaeum/support/subprocess").start(function()
        local Http = require("athenaeum/catalog/http")
        local ok, result = pcall(Covers.downloadSleepCover,
            Http.retrying(Http.fetcher(cfg.server)), cfg.server.url, cfg.dir, item)
        return ok and result or { network_error = tostring(result) }
    end)
    if not pid then
        logger.warn("Athenaeum: can't start sleep cover download", fd)
        return false
    end
    Covers.sleep_job = { pid = pid, fd = fd, id = book.id, done = done }
    require("ui/uimanager"):scheduleIn(1, Covers.pollSleepCover)
    return true
end

return Covers
