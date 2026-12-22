--[[
Tests for athenaeum/library.lua and library/: deletes, moves, one path per book, Concordance.
Run by test_athenaeum.lua, which passes its shared helpers (T).
]]

local T = ...
local TMP, ZenOS, lfs, Store, Virtual = T.TMP, T.ZenOS, T.lfs, T.Store, T.Virtual
local check, eq, rmrf, mkdir = T.check, T.eq, T.rmrf, T.mkdir

-- Deleting a downloaded book makes it a cloud book again -------------------------------

do
    local Library = require("athenaeum/library")
    local UIManager = require("ui/uimanager")
    local FileManager = require("apps/filemanager/filemanager")
    local folder = TMP .. "/deleted"
    lfs.mkdir(folder)
    local server = { url = "http://test.invalid/opds", username = "u" }
    local real_server, real_tick = Library.server, UIManager.nextTick
    Library.server = function() return server end
    UIManager.nextTick = function(_self, fn) fn() end
    Library.save("folder", folder)
    eq(Library.quickSyncOn(), true, "quick syncs on by default")
    eq(Library.fullSyncMode(), "weekly", "full syncs weekly by default")
    Library.setQuickSync(false)
    Library.setQuickSync(true)
    eq(Library.quickSyncOn(), true, "quick syncs turned on again")
    eq(Library.settings().quick_sync, nil, "on: nothing saved")
    Library.save("quick_sync", "3h")
    eq(Library.quickSyncOn(), true, "an older version's interval: on")
    Library.save("full_sync", "bogus")
    eq(Library.fullSyncMode(), "weekly", "unknown full sync schedule ignored: the default")
    Library.setQuickSync(false)
    eq(Library.settings().quick_sync, "never", "off saved as never (older versions: off too)")
    eq(Library.quickSyncOn(), false, "quick syncs off")

    -- The automatic sync: a quick sync each time while on and online, a
    -- full sync only when due with quick syncs off.
    do
        local NetworkMgr = require("ui/network/manager")
        local UIManager = require("ui/uimanager")
        local real_sync, real_connected = Library.sync, NetworkMgr.isConnected
        local real_schedule, real_unschedule = UIManager.scheduleIn, UIManager.unschedule
        local started, scheduled
        Library.sync = function(mode, quiet, opts) started = { mode, quiet, opts } return true end
        UIManager.scheduleIn = function(_self, s, fn) scheduled = { s, fn } end
        UIManager.unschedule = function() scheduled = nil end
        local online = true
        NetworkMgr.isConnected = function() return online end
        local function run() started = nil Library.syncIfDue() return started and started[1] end
        Library.setQuickSync(true)
        eq(run(), "quick", "quick sync on wake-up/Wi-Fi/file browser")
        eq(started[2], true, "automatic: quiet")
        check(started[3] and started[3].defer_full == true, "automatic: a full sync due by time waits")
        eq(run(), "quick", "and again straight after: no interval")
        online = false
        eq(run(), nil, "offline: nothing")
        online = true
        Library.setQuickSync(false)
        Library.save("full_sync", "daily")
        local st = Store.open(Library.dbPath(server), false)
        st:setMeta("last_full_sync", os.time())
        st:close()
        eq(run(), nil, "quick syncs off, full sync not due: nothing")
        st = Store.open(Library.dbPath(server), false)
        st:setMeta("last_full_sync", os.time() - 2 * 24 * 3600)
        st:close()
        scheduled = nil
        eq(run(), nil, "quick syncs off, full sync due: not at once")
        check(scheduled and scheduled[1] == 120, "but in two minutes")
        Library._deferredFullSync()
        eq(started and started[1], "full", "then a full sync")
        Library.job = { mode = "prefetch" }
        started, scheduled = nil, nil
        Library._deferredFullSync()
        check(not started and scheduled and scheduled[1] == 30, "another job running: tried again soon")
        Library.job = nil
        online = false
        started, scheduled = nil, nil
        Library._deferredFullSync()
        check(not started and not scheduled, "offline by then: left for the next automatic sync")
        online = true
        Library.save("full_sync", "never")
        scheduled = nil
        eq(run(), nil, "both off: nothing")
        check(not scheduled, "both off: nothing later either")
        Library.sync, NetworkMgr.isConnected = real_sync, real_connected
        UIManager.scheduleIn, UIManager.unschedule = real_schedule, real_unschedule
    end

    -- An automatic sync that couldn't reach the server says nothing; one
    -- asked for still reports it.
    do
        local ffiutil = require("ffi/util")
        local NetworkMgr = require("ui/network/manager")
        local UIManager = require("ui/uimanager")
        local real = { ffiutil.isSubProcessDone, ffiutil.readAllFromFD, Library.syncIfDue,
            package.loaded["ui/widget/notification"], UIManager.scheduleIn, NetworkMgr.isConnected,
            Library.last_result }
        local notified = {}
        package.loaded["ui/widget/notification"] = {
            SOURCE_ALWAYS_SHOW = 1, notify = function(_self, text) notified[#notified + 1] = text end,
        }
        ffiutil.isSubProcessDone = function() return true end
        UIManager.scheduleIn = function() end
        NetworkMgr.isConnected = function() return false end
        local function finish(job, err)
            ffiutil.readAllFromFD = function() return require("dump")({ mode = job.mode, error = err }) end
            Library.job = job
            Library.poll()
        end
        finish({ mode = "quick", quiet = true, opts = {}, t0 = 0 }, "Network error: timeout")
        eq(#notified, 0, "automatic, network error: no notification")
        finish({ mode = "quick", quiet = true, opts = {}, t0 = 0 }, "The server refused the user name or password (401).")
        eq(#notified, 1, "automatic, another error: still reported")
        finish({ mode = "quick", quiet = false, opts = {}, t0 = 0 }, "Network error: timeout")
        eq(#notified, 2, "asked for: a network error reported")
        ffiutil.isSubProcessDone, ffiutil.readAllFromFD, Library.syncIfDue = real[1], real[2], real[3]
        package.loaded["ui/widget/notification"], UIManager.scheduleIn, NetworkMgr.isConnected = real[4], real[5], real[6]
        Library.job, Library.last_result = nil, real[7]
    end

    -- A quick sync that found nothing doesn't reload the listing or fetch covers.
    do
        local changed, wanted = Library._listingMayHaveChanged, Library._coversWanted
        local function quick(sync, scanned) return { mode = "quick", sync = sync, scanned = scanned } end
        eq(changed("quick", quick({ added = 0 }, 0)), false, "nothing new: no reload")
        eq(changed("quick", quick({ added = 2 }, 0)), true, "new books: reload")
        eq(changed("quick", quick({ added = 0 }, 1)), true, "changed files: reload")
        eq(changed("quick", quick({ added = 0, escalated = true, deleted = 0 }, 0)), true, "became a full sync: reload")
        eq(changed("quick", { mode = "quick", error = "x" }), true, "failed: reload")
        eq(changed("full", { mode = "full", sync = { added = 0, deleted = 0 } }), true, "full sync: reload")
        local real_stats = Library.stats
        Library.stats = { covers = 5, covers_available = 5 }
        eq(wanted(quick({ added = 0 }, 0)), false, "every cover there, nothing new: no cover download")
        eq(wanted(quick({ added = 1 }, 0)), true, "a new book: cover download")
        Library.stats = { covers = 4, covers_available = 5 }
        eq(wanted(quick({ added = 0 }, 0)), true, "a cover missing: cover download")
        Library.stats = real_stats
    end

    Library.save("quick_sync", "never")
    Library.save("full_sync", "never")
    local store = Store.open(Library.dbPath(server), false)
    store:upsertBooks({
        { uuid = "del-1", title = "Kept Book", authors = { "Ann Author" } },
        { uuid = "del-2", title = "Other Book", authors = { "Bo Writer" } },
    }, 1)
    store:close()
    local path = folder .. "/Ann Author - Kept Book.epub"
    local f = io.open(path, "w"); f:write("x"); f:close()
    -- A cloud entry is where its book's file is or would be.
    local cloud_path = path

    Library.installDeleteHooks()
    Library.load()
    check(not Virtual.isVirtual(cloud_path), "downloaded book isn't a cloud book")
    eq(#Virtual.books, 1, "one cloud book before deleting")
    do
        local st = Store.open(Library.dbPath(server), false)
        local names = {}
        for _i, b in ipairs(st:listing()) do names[b.id] = b.file_stem .. "." .. b.file_ext end
        st:close()
        eq(names["del-1"], "Ann Author - Kept Book.epub", "load: downloaded book named after its file")
        eq(names["del-2"], "Bo Writer - Other Book.epub", "load: cloud book named like a download")
    end

    -- Status: headed sections, as Concordance's.
    do
        local text = Library.statusText()
        check(text:find("^Overview\n   Quick sync: last never %(automatic off%)\n   Full sync: last [^\n]* %(never%)\n"
            .. "   Last error: none\n   Problems since KOReader started: none\n"), "status overview: " .. text)
        check(text:find("\n\nCatalog\n   Catalog: http://test.invalid/opds\n   Folder: " .. folder, 1, true),
            "status catalog section: " .. text)
        check(text:find("\n\nBooks\n   In the catalog: 2\n   On this device: 1\n   Shown as cloud books: 1\n", 1, true),
            "status book counts: " .. text)
        check(text:find("\n\nCovers\n   Downloaded: ", 1, true), "status covers: " .. text)
        local real_server = Library.server
        Library.server = function() return nil end
        check(Library.statusText():find("^Overview\n   No catalog chosen%."), "status without a catalog")
        Library.server = real_server
    end

    check(FileManager.deleteFile(FileManager, path, true), "file deleted")
    check(Virtual.isVirtual(cloud_path), "deleted book is a cloud book again")
    eq(#Virtual.books, 2, "two cloud books after deleting")

    -- The cloud entry is back as soon as the delete returns (the caller
    -- redraws then), before the reload; the reload then changes nothing.
    f = io.open(path, "w"); f:write("x"); f:close()
    Library.load()
    check(not Virtual.isVirtual(cloud_path), "downloaded again")
    local ticks = {}
    UIManager.nextTick = function(_self, fn) table.insert(ticks, fn) end
    check(FileManager.deleteFile(FileManager, path, true), "deleted again")
    check(Virtual.isVirtual(cloud_path), "cloud entry back before the reload")
    eq(#ticks, 1, "reload still scheduled")
    local sig = Virtual.catalog_sig
    local ZenSourceDel = require("athenaeum/zenos/zenos_source")
    local was_registered_del = ZenSourceDel.registered
    ZenSourceDel.registered = true
    ZenOS.changes = {}
    local i = 1
    while ticks[i] do ticks[i]() i = i + 1 end -- runs ticks they schedule too
    eq(Virtual.catalog_sig, sig, "reload finds the same cloud books")
    -- ZenOS redraws the folder (on its next tick, after the delete's own
    -- redraw) when told of the deleted file.
    eq(#ZenOS.changes, 1, "ZenOS told once, after the reload")
    local told_del = {}
    for _j, p in ipairs(ZenOS.changes[1] or {}) do told_del[p] = true end
    check(told_del[path], "ZenOS told of the deleted file")
    ZenSourceDel.registered = was_registered_del

    -- Several at once: entries back before deleteSelectedFiles redraws;
    -- files it couldn't delete keep their own entry.
    f = io.open(path, "w"); f:write("x"); f:close()
    local stuck = folder .. "/Bo Writer - Other Book.epub"
    f = io.open(stuck, "w"); f:write("x"); f:close()
    UIManager.nextTick = function(_self, fn) fn() end
    Library.load()
    eq(#Virtual.books, 0, "both downloaded")
    -- KOReader's deleteSelectedFiles, as a stand-in: one file can't be
    -- deleted; it redraws (here: looks at the entries) after deleting.
    local saved_delete, saved_delete_file = FileManager.deleteSelectedFiles, FileManager.deleteFile
    local seen_during
    FileManager.deleteSelectedFiles = function(self)
        os.remove(path)
        self.selected_files[path] = nil
        seen_during = Virtual.isVirtual(cloud_path)
    end
    Library.installDeleteHooks()
    ticks = {}
    UIManager.nextTick = function(_self, fn) table.insert(ticks, fn) end
    FileManager.deleteSelectedFiles({ selected_files = { [path] = true, [stuck] = true } })
    check(seen_during, "deleted book's cloud entry there when the list is redrawn")
    check(not Virtual.isVirtual(stuck), "file not deleted: no cloud entry for it")
    i = 1
    while ticks[i] do ticks[i]() i = i + 1 end
    check(Virtual.isVirtual(cloud_path) and not Virtual.isVirtual(stuck),
        "reload agrees")
    FileManager.deleteSelectedFiles, FileManager.deleteFile = saved_delete, saved_delete_file
    os.remove(stuck)
    UIManager.nextTick = function(_self, fn) fn() end

    -- The library folder setting is a symlink: KOReader's delete dialog
    -- passes the file's real path, and the cloud entry still comes back.
    local link = TMP .. "/library-link"
    os.execute(string.format("ln -s '%s' '%s'", folder, link))
    Library.save("folder", link)
    f = io.open(path, "w"); f:write("x"); f:close()
    Library.load()
    local link_cloud = link .. "/Ann Author - Kept Book.epub"
    check(not Virtual.isVirtual(link_cloud), "symlinked folder: downloaded")
    local real_file = require("ffi/util").realpath(path)
    check(real_file and real_file:sub(1, #link) ~= link, "deleted by its real path")
    check(FileManager.deleteFile(FileManager, real_file, true), "deleted by real path")
    check(Virtual.isVirtual(link_cloud), "symlinked folder: cloud entry back")
    Library.save("folder", folder)
    os.remove(link)
    Library.load()

    -- Deleting a cloud entry or a file elsewhere doesn't reload.
    local loads, real_load = 0, Library.load
    Library.load = function() loads = loads + 1 end
    local other = TMP .. "/elsewhere.epub"
    f = io.open(other, "w"); f:write("x"); f:close()
    FileManager.deleteFile(FileManager, other, true)
    eq(loads, 0, "file outside the library: no reload")
    Library.load = real_load

    Library.server, UIManager.nextTick = real_server, real_tick
    Virtual.setCatalog(nil, {})
end

-- Books moved (Library.booksMoved) ---------------------------------------------------

do
    local Library = require("athenaeum/library")
    local ReadHistory = require("readhistory")
    local ReadCollection = require("readcollection")
    local ZenSourceMod = require("athenaeum/zenos/zenos_source")
    local folder = TMP .. "/movedlib"
    rmrf(folder); mkdir(folder)
    local zen_told, real_changed = {}, ZenSourceMod.changed
    ZenSourceMod.changed = function(paths) table.insert(zen_told, table.concat(paths or {}, ">")) end
    local function moved(old, new) Library.booksMoved({ { old, new } }) end
    local function entry(path) return ReadHistory.hist[ReadHistory:getIndexByFile(path) or 0] end
    local function saved()
        local out = {}
        for _i, e in ipairs(Library.settings().history_cloud or {}) do out[e.file] = e.time end
        return out
    end
    local function touch(path) local f = io.open(path, "w"); f:write("x"); f:close() end

    -- A cloud entry moved to another cloud path (a file took its name).
    local cloud_old, cloud_new = folder .. "/Ann - Cloud.epub", folder .. "/Ann - Cloud (2).epub"
    local other = folder .. "/Other.epub"
    touch(other)
    ReadHistory.hist = {
        { time = 500, file = other, text = "Other.epub", dim = false, select_enabled = true },
        { time = 300, file = cloud_old, text = "Ann - Cloud.epub", dim = false, select_enabled = false },
    }
    ReadHistory:_flush()
    Library.save("history_cloud", { { file = cloud_old, time = 300 } })
    moved(cloud_old, cloud_new)
    check(not entry(cloud_old), "moved: no entry at the old path")
    local e = entry(cloud_new)
    check(e and e.time == 300 and not e.select_enabled, "moved: cloud entry at the new path, same time")
    eq(ReadHistory:getIndexByFile(cloud_new), 2, "moved: keeps its place by time")
    eq(saved()[cloud_new], 300, "moved: saved cloud entry follows")
    eq(saved()[cloud_old], nil, "moved: old saved entry gone")
    eq(zen_told[1], cloud_old .. ">" .. cloud_new, "moved: ZenOS told both paths changed")

    -- A cloud entry moved to a file (another format downloaded).
    local pdf = folder .. "/Ann - Cloud (2).pdf"
    touch(pdf)
    moved(cloud_new, pdf)
    e = entry(pdf)
    check(e and e.time == 300 and e.select_enabled, "to a file: opens")
    eq(saved()[pdf], nil, "to a file: no longer a saved cloud entry")
    eq(next(saved()), nil, "to a file: saved list empty")

    -- A file renamed outside KOReader, both paths in the history and the
    -- old one in a collection: one entry at the newer time, collection moved.
    local renamed = folder .. "/Bo - Renamed.epub"
    ReadHistory.hist = {
        { time = 700, file = renamed, text = "Bo - Renamed.epub", dim = false, select_enabled = true },
        { time = 600, file = other, text = "Other.epub", dim = false, select_enabled = true },
    }
    ReadHistory:_flush()
    ReadCollection:addCollection("athenaeum-test")
    ReadCollection:addItem(other, "athenaeum-test")
    ReadCollection:write({ ["athenaeum-test"] = true })
    os.rename(other, renamed)
    moved(other, renamed)
    eq(#ReadHistory.hist, 1, "renamed: one entry")
    eq(entry(renamed) and entry(renamed).time, 700, "renamed: the newer time")
    check(ReadCollection:isFileInCollection(renamed, "athenaeum-test"), "renamed: collection entry moved")
    check(not ReadCollection:isFileInCollection(other, "athenaeum-test"), "renamed: old collection entry gone")

    -- To a path without a file, collections are left alone (KOReader's
    -- collections can't hold one).
    os.remove(renamed)
    moved(renamed, folder .. "/Bo - Gone.epub")
    check(ReadCollection:isFileInCollection(renamed, "athenaeum-test"), "no file: collections untouched")
    check(entry(folder .. "/Bo - Gone.epub"), "no file: the history entry still moves")

    -- Nothing to do.
    local n = #zen_told
    moved(pdf, pdf)
    moved(nil, pdf)
    Library.booksMoved({})
    eq(#zen_told, n, "same path or no path: nothing")
    -- Several: ZenOS told once.
    n = #zen_told
    touch(pdf)
    Library.booksMoved({ { folder .. "/a.epub", folder .. "/b.epub" }, { folder .. "/c.epub", pdf } })
    eq(#zen_told - n, 1, "several moved: ZenOS told once")
    eq(zen_told[#zen_told], folder .. "/a.epub>" .. folder .. "/b.epub>" .. folder .. "/c.epub>" .. pdf,
        "several moved: every old and new path")

    ReadCollection:removeCollection("athenaeum-test")
    ReadCollection:write()
    ReadHistory.hist = {}
    ReadHistory:_flush()
    Library.save("history_cloud", nil)
    ZenSourceMod.changed = real_changed
end

-- One path per book: downloads and renames ------------------------------------------------

do
    local Library = require("athenaeum/library")
    local History = require("athenaeum/zenos/history")
    local ReadHistory = require("readhistory")
    local UIManager = require("ui/uimanager")
    local folder = TMP .. "/stablelib"
    rmrf(folder); mkdir(folder)
    local server = { url = "http://stable.invalid/opds", username = "u" }
    local real_server, real_tick = Library.server, UIManager.nextTick
    Library.server = function() return server end
    UIManager.nextTick = function(_self, fn) fn() end
    Library.save("folder", folder)
    Library.save("history_cloud", nil)
    local S1 = "bbbbbbbb-0000-4000-8000-000000000001"
    local S2 = "bbbbbbbb-0000-4000-8000-000000000002"
    local store = Store.open(Library.dbPath(server), false)
    store:upsertBooks({
        { uuid = S1, title = "Cloud", authors = { "Ann" },
          formats = { { type = "application/epub+zip", href = "/d/1/epub/" } } },
        { uuid = S2, title = "Held", authors = { "Bo" } },
    }, 1)
    store:close()
    local held = folder .. "/Bo - Held.epub"
    local f = io.open(held, "w"); f:write("x"); f:close()
    local function entry(path) return ReadHistory.hist[ReadHistory:getIndexByFile(path) or 0] end
    Library.installHistory()
    Library.load()

    -- A cloud book's entry (as Concordance puts one in) and a downloaded one's.
    local cloud = folder .. "/Ann - Cloud.epub"
    ReadHistory.hist = {
        { time = 300, file = cloud, text = "x", dim = false, select_enabled = false },
        { time = 200, file = held, text = "x", dim = false, select_enabled = true },
    }
    ReadHistory:_flush()
    local saved = {}
    for _i, se in ipairs(Library.settings().history_cloud or {}) do saved[se.file] = se end
    check(saved[cloud] and saved[cloud].id == S1 and saved[cloud].time == 300, "saved cloud entry with its ID")
    check(not saved[held], "a file isn't saved")
    -- 0.9's paths aren't known any more: an entry at one is a missing file.
    local old = folder .. "/cloud-" .. S1 .. ".epub"
    check(not History.isCloudPath(old), "a cloud-<id> path isn't a cloud entry")
    local e

    -- A cloud entry before the catalog is loaded: known by the saved list.
    Virtual.setCatalog(nil, {})
    check(History.isCloudPath(cloud), "before loading: a saved cloud entry")
    check(not History.isCloudPath(held), "a file isn't")
    check(not History.isCloudPath(folder .. "/Unknown.epub"), "an unknown path isn't")
    Library.load()

    -- Downloads go to the cloud entry's path.
    local book = { id = S1, title = "Cloud", authors = { "Ann" } }
    eq(Library.downloadName(S1, book, "epub", folder), "Ann - Cloud.epub", "download: the cloud entry's name")
    eq(Library.downloadName(S1, book, "pdf", folder), "Ann - Cloud.pdf", "another format: same stem")
    eq(Library.downloadName("nope", book, "epub", folder), "Ann - Cloud.epub", "no name: as before")

    -- A different book's file turns up with the cloud book's name: the
    -- book is renamed, and its history entry follows.
    local intruder = folder .. "/Ann - Cloud.epub"
    f = io.open(intruder, "w"); f:write("other"); f:close()
    local attr = lfs.attributes(intruder)
    store = Store.open(Library.dbPath(server), false)
    store:setLocalFile(intruder, { mtime = attr.modification, size = attr.size, uuids = {},
        title = "Something Else", authors = { "Zed" } })
    store:close()
    eq(Library.downloadName(S1, book, "epub", folder), "Ann - Cloud (2).epub", "download: the name is taken")
    Library.load()
    local bumped = folder .. "/Ann - Cloud (2).epub"
    eq(Virtual.by_id[S1] and Virtual.by_id[S1].path, bumped, "renamed past the file")
    e = entry(bumped)
    check(e and e.time == 300 and not e.select_enabled, "history entry followed")
    eq(Library.downloadName(S1, book, "epub", folder), "Ann - Cloud (2).epub", "downloads follow")

    ReadHistory.hist = {}
    ReadHistory:_flush()
    Library.save("history_cloud", nil)
    Library.server, UIManager.nextTick = real_server, real_tick
    Library.save("folder", nil)
    Virtual.setCatalog(nil, {})
end

-- Concordance: what it's told, and the state it gives back -------------------------------------

do
    local Library = require("athenaeum/library")
    local Virtual = require("athenaeum/zenos/virtual")
    local saved = { Library.catalog, Library.matched, Library.by_title, Library.file_info, Library.on_device }
    local A_ID, B_ID, C_ID = "AAAAAAAA-0000-4000-8000-0000000000a1", "00000000-0000-4000-8000-0000000000b2",
        "00000000-0000-4000-8000-0000000000c3"
    Library.catalog = {
        { id = A_ID, title = "By UUID", authors = { "Ann" } },
        { id = B_ID, title = "By Title", authors = { "Bo", "Cy" } },
        { id = C_ID, title = "A PDF", authors = {} },
    }
    Library.matched = { [A_ID] = "/lib/a.epub", [B_ID] = "/lib/b.epub", [C_ID] = "/lib/c.pdf" }
    Library.by_title = { [B_ID] = true }
    Library.file_info = { ["/lib/a.epub"] = { md5 = "ma" }, ["/lib/b.epub"] = { md5 = "mb" }, ["/lib/c.pdf"] = { md5 = "mc" } }
    Library.on_device = { ["/lib/b.epub"] = true, ["/lib/a.epub"] = true, ["/lib/c.pdf"] = true }
    eq(table.concat(Library.localFiles(), ","), "/lib/a.epub,/lib/b.epub,/lib/c.pdf", "local files for Concordance")
    local links = Library.links()
    eq(#links, 2, "links: files that don't name the book's UUID")
    eq(links[1].path .. " " .. links[1].md5 .. " " .. links[1].uuids[1] .. " " .. links[1].authors,
        "/lib/b.epub mb " .. B_ID .. " Bo\nCy", "link: matched by title")
    eq(links[2].path .. " " .. links[2].uuids[1], "/lib/c.pdf " .. C_ID, "link: a PDF")
    Library.file_info["/lib/c.pdf"].md5 = nil
    eq(#Library.links(), 1, "links: not until the file's MD5 is known")

    -- Without Concordance: no state.
    package.loaded["concordance/identity"] = nil
    eq(Library.stateText(A_ID), nil, "no Concordance: no state")
    local ZenSource_history = require("athenaeum/zenos/zenos_source").history
    eq(#ZenSource_history(), 0, "no Concordance: no books waiting for the history")
    local listener
    local states = {}
    local THIS = {}
    package.loaded["concordance/identity"] = {
        THIS_DEVICE = THIS,
        available = function() return true end,
        bookState = function(uuids) return states[uuids[1]] end,
        onChanged = function(key, fn) listener = { key, fn } end,
    }
    eq(Library.stateText(A_ID), nil, "Concordance knows nothing: no state")
    eq(#ZenSource_history(), 0, "older Concordance: no books waiting for the history")
    package.loaded["concordance/identity"].pendingHistory = function()
        return { { file = "/lib/cloud-a.epub", time = 1700000000 } }
    end
    eq(ZenSource_history()[1].file, "/lib/cloud-a.epub", "books waiting for the history, from Concordance")
    package.loaded["concordance/identity"].pendingHistory = nil
    check(listener and listener[1] == "athenaeum", "listens for Concordance's changes")
    local t = os.time{ year = 2026, month = 10, day = 5, hour = 12 }
    states[A_ID] = { status = "complete", rating = 4, last_read = t, last_device = "Kobo Forma" }
    eq(Library.stateText(A_ID), "Finished · ★★★★☆ · Last read 5 Oct 2026 on Kobo Forma", "state line")
    states[A_ID] = { status = "abandoned", last_read = t, last_device = THIS }
    eq(Library.stateText(A_ID), "On hold · Last read 5 Oct 2026 on this device", "on hold, on this device")
    states[A_ID] = { status = "reading", last_read = t }
    eq(Library.stateText(A_ID), "Reading · Last read 5 Oct 2026", "device not named")
    states[A_ID] = { status = "reading", progress = 0.426, last_read = t }
    eq(Library.stateText(A_ID), "Reading · 42% read · Last read 5 Oct 2026", "progress after the status")
    states[A_ID] = { status = "complete", progress = 1 }
    eq(Library.stateText(A_ID), "Finished", "finished: no progress")
    states[A_ID] = { rating = 9 }
    eq(Library.stateText(A_ID), nil, "nonsense rating: nothing to say")
    states[A_ID] = { status = "reading" }
    eq(Virtual.stateText(A_ID), "Reading", "the details sheet asks the library")
    local ZenSource = require("athenaeum/zenos/zenos_source")
    local Badge = require("athenaeum/zenos/badge")
    local real_by_path = Virtual.by_path
    Virtual.by_path = { ["/lib/cloud-a.epub"] = { id = A_ID } }
    eq(ZenSource.state("/lib/cloud-a.epub").status, "reading", "ZenOS gets the cloud book's state")
    eq(Badge.kind("/lib/cloud-a.epub"), "cloud", "the badge shows no state")
    eq(ZenSource.state("/lib/elsewhere.epub"), nil, "no state for books not in the catalog")
    -- The library's downloaded books (ZenOS asks only while they have no
    -- sidecar here): their catalog book's state, with the rating.
    states[A_ID] = { status = "complete", status_at = 1700000000, rating = 5 }
    local st = ZenSource.state("/lib/a.epub")
    eq(st and (st.status .. " " .. st.rating), "complete 5", "a matched file gets its book's state")
    eq(st.finished_at, 1700000000, "finished: the status's date")
    states[A_ID] = { status = "reading", status_at = 1700000000 }
    eq(ZenSource.state("/lib/a.epub").finished_at, nil, "not finished: no date")
    states[A_ID] = { status = "reading", progress = 0.42 }
    eq(ZenSource.state("/lib/a.epub").percent_finished, 0.42, "ZenOS gets the progress")
    states[A_ID] = { rating = 3, progress = 0.42 }
    eq(ZenSource.state("/lib/a.epub").percent_finished, nil, "no status: no progress (ZenOS would show it as being read)")
    states[A_ID] = { status = "reading", progress = 7 }
    eq(ZenSource.state("/lib/a.epub").percent_finished, nil, "nonsense progress left out")
    states[A_ID] = { status = "complete", rating = 5 }
    Library.copies = { ["/lib/a copy.epub"] = A_ID }
    Library.on_device["/lib/a copy.epub"] = true
    eq(ZenSource.state("/lib/a copy.epub").status, "complete", "a second copy too")
    states[A_ID] = { rating = 3 }
    eq(ZenSource.state("/lib/a.epub").rating, 3, "a rating alone")
    states[A_ID] = { last_read = t }
    eq(ZenSource.state("/lib/a.epub"), nil, "neither status nor rating: nothing")
    states[A_ID] = { status = "reading" }
    Library.unmatch({ "/lib/a.epub" })
    eq(ZenSource.state("/lib/a.epub"), nil, "unmatched (deleted): nothing")
    Library.restoreMatched({ ["/lib/a.epub"] = A_ID }) -- the file isn't really there
    eq(ZenSource.state("/lib/a.epub"), nil, "not restored without its file")
    Library.on_device["/lib/a copy.epub"], Library.copies = nil, nil
    -- A cloud book's status, set from its details (Concordance): a "Read
    -- status" row opening a menu drawn like ZenOS's.
    local full = { title = "By UUID", authors = { "Ann" } }
    local plain = #Library.detailsButtons(A_ID, full, function() end)
    local sets = {}
    package.loaded["concordance/identity"].setBookState = function(id, values, info)
        sets[#sets + 1] = { id = id, values = values, info = info }
        return 1
    end
    states[A_ID] = { status = "reading", rating = 3 }
    local closed = 0
    local rows = Library.detailsButtons(A_ID, full, function() closed = closed + 1 end)
    eq(#rows, plain + 1, "with Concordance: one Read status row (no rating row)")
    check(rows[#rows][1].text:find("Read status", 1, true) ~= nil and rows[#rows][1].align == "left",
        "the Read status row")
    local menu_closed = 0
    local function closeMenu() menu_closed = menu_closed + 1 end
    local srows = Library.statusRows(A_ID, full, closeMenu)
    local function label(i) return (srows[i][1].text:gsub("^[^%w]*%s%s", "")) end
    eq(#srows, 4, "four statuses, one per row")
    eq(label(1) .. "|" .. label(2) .. "|" .. label(3) .. "|" .. label(4),
        "Unread|Reading  ✓|On hold|Finished", "status rows, the current one ticked")
    check(srows[2][1].enabled == false and srows[4][1].enabled ~= false and srows[1][1].align == "left",
        "the current status can't be chosen again")
    srows[4][1].callback()
    eq(sets[1].id .. " " .. sets[1].values.status .. " " .. sets[1].info.title .. " " .. sets[1].info.authors[1],
        A_ID .. " complete By UUID Ann", "finished: set in Concordance, with the book's title and authors")
    eq(menu_closed, 1, "the menu closed")
    srows[1][1].callback()
    eq(sets[2].values.status, false, "unread: the status cleared")
    states[A_ID] = nil
    srows = Library.statusRows(A_ID, full, closeMenu)
    check(label(1) == "Unread  ✓" and srows[1][1].enabled == false and srows[2][1].enabled ~= false,
        "nothing known: unread")
    local notified = {}
    local real_notification = package.loaded["ui/widget/notification"]
    package.loaded["ui/widget/notification"] = {
        SOURCE_ALWAYS_SHOW = 1, notify = function(_self, text) notified[#notified + 1] = text end,
    }
    package.loaded["concordance/identity"].setBookState = function() return nil, "disk full" end
    srows[2][1].callback()
    eq(notified[1], "Couldn't save the book's status.", "a failure is reported")
    package.loaded["concordance/identity"].setBookState = function() error("Concordance bug") end
    srows[2][1].callback()
    eq(#notified, 2, "an error too")
    eq(menu_closed, 4, "the menu closed each time")
    package.loaded["ui/widget/notification"] = real_notification
    package.loaded["concordance/identity"].setBookState = nil
    -- Downloading from the details: one format, a plain row; several, a
    -- "Download" row opening a menu of them, the preferred first.
    local real_download = Library.download
    local downloads = {}
    Library.download = function(id, opts) downloads[#downloads + 1] = { id = id, ext = opts.ext, open = opts.open } end
    local one = Library.detailsButtons(A_ID, { formats = { { href = "/x/a.epub" } } }, function() end)
    check(not one[1][1].text:find("\u{E841}", 1, true) and one[1][1].text:find("Download", 1, true)
        and one[1][1].align == "left", "one format: a plain Download row")
    one[1][1].callback()
    eq(downloads[1] and downloads[1].ext, "epub", "one format: downloaded")
    local formats = { { href = "/x/a.pdf" }, { href = "/x/a.epub" }, { href = "/x/a.mobi" } }
    local several = Library.detailsButtons(A_ID, { formats = formats }, function() end)
    check(several[2][1].text:find("Download & read", 1, true) ~= nil, "Download & read second")
    several[2][1].callback()
    check(downloads[2].ext == "epub" and downloads[2].open, "Download & read: the preferred format")
    check(not several[3] or not several[3][1].text:find("Download", 1, true), "no row per format on the sheet")
    local fclosed = 0
    local frows = Library.formatRows(A_ID, require("athenaeum/folder/downloads").choices(formats),
        function() fclosed = fclosed + 1 end)
    local function flabel(i) return (frows[i][1].text:gsub("^[^%w]*%s%s", "")) end
    eq(#frows, 3, "a row per format")
    eq(flabel(1) .. "|" .. flabel(2) .. "|" .. flabel(3), "EPUB|PDF|MOBI", "the preferred first")
    check(frows[1][1].align == "left", "left-aligned, as ZenOS's menus")
    frows[2][1].callback()
    check(fclosed == 1 and downloads[3].ext == "pdf" and not downloads[3].open, "a format chosen: menu closed, downloaded")
    Library.download = real_download
    package.loaded["concordance/identity"].bookState = function() error("boom") end
    eq(Virtual.stateText(A_ID), nil, "a Concordance error leaves the line out")
    eq(ZenSource.state("/lib/cloud-a.epub"), nil, "a Concordance error leaves the status out")
    Virtual.by_path = real_by_path
    package.loaded["concordance/identity"] = nil
    -- For Concordance to withdraw links: every file with its MD5, and what's in the catalog.
    Library.file_info["/lib/stray.pdf"] = { md5 = "ms" }
    Library.file_info["/lib/unread.pdf"] = {}
    local ff = Library.folderFiles()
    eq(#ff, 3, "folder files: those with an MD5")
    eq(ff[3].path .. " " .. ff[3].md5, "/lib/stray.pdf ms", "folder files: unmatched ones too")
    check(Library.inCatalog(A_ID:lower()) and Library.inCatalog(B_ID:upper()) and not Library.inCatalog("nope")
        and not Library.inCatalog(nil), "in the catalog, whatever the case")
    Library.catalog = {}
    check(not Library.inCatalog(A_ID), "another catalog: looked up afresh")
    Library.catalog, Library.matched, Library.by_title, Library.file_info, Library.on_device = unpack(saved)
end

-- Catalog metadata for downloaded books: over the file's own, under custom
-- metadata; CoverBrowser's cached rows brought up to date.

do
    local Library = require("athenaeum/library")
    local BookInfo = require("apps/filemanager/filemanagerbookinfo")
    local real_extend = BookInfo.extendProps
    local folder = TMP .. "/catalogmeta"
    lfs.mkdir(folder)
    Library.save("folder", folder)
    local book, mine, other = folder .. "/Ann - Old.epub", folder .. "/Mine.epub", TMP .. "/elsewhere/Old.epub"
    local saved = { Library.catalog, Library.matched, Library.copies, Library.on_device }
    Library.catalog = {
        { id = "m1", title = "New Title", authors = { "Ann", "Bo" }, series = "Saga", tags = { "gothic", "classic" } },
        { id = "m2", title = "Catalog Mine", authors = { "Cy" }, series = "Other", series_index = 2 },
    }
    Library.matched = { m1 = book, m2 = mine }
    Library.copies = {}
    Library.on_device = { [book] = true, [mine] = true }
    os.execute("mkdir -p '" .. folder .. "/Mine.sdr'")
    local f = io.open(folder .. "/Mine.sdr/custom_metadata.lua", "w")
    f:write('return { custom_props = { title = "My Title" } }\n')
    f:close()

    Library.installCatalogMetadataHook()
    check(BookInfo.extendProps ~= real_extend, "extendProps hooked")
    local own = { title = "Old", authors = "Ann", series = "Saga", series_index = 3, language = "en",
                  keywords = "fiction", pages = 10 }
    local p = BookInfo.extendProps(own, book)
    eq(p.title, "New Title", "catalog title over the file's")
    eq(p.authors, "Ann\nBo", "catalog authors")
    eq(p.keywords, "gothic\nclassic", "catalog tags as keywords")
    eq(p.series_index, 3, "no series number in the catalog: the file's")
    eq(p.language, "en", "the file's language kept")
    eq(p.pages, 10, "pages kept")
    eq(own.title, "Old", "the file's props not changed")
    p = BookInfo.extendProps({ title = "Mine (file)", series_index = 7 }, mine)
    eq(p.title, "My Title", "custom metadata over the catalog")
    eq(p.authors, "Cy", "catalog authors under no override")
    eq(p.series_index, 2, "the catalog's series number")
    eq(BookInfo.extendProps({ title = "Old" }, other).title, "Old", "books outside the library: their own")
    eq(BookInfo.extendProps({ title = "Old" }).title, "Old", "no path: their own")

    -- CoverBrowser's cached rows (a stand-in: path -> row).
    local rows = {
        [book] = { title = "Old", authors = "Ann", series = "Saga", series_index = 3, keywords = "fiction" },
        [mine] = { title = "My Title", authors = "Cy", series = "Other", series_index = 2 },
        [folder .. "/Unmatched.epub"] = { title = "U", authors = "U" },
    }
    local set_calls = {}
    local bim = {
        openDbConnection = function() end,
        setBookInfoProperties = function(_self, path, props)
            set_calls[#set_calls + 1] = path
            for k, v in pairs(props) do rows[path][k] = v end
        end,
        db_conn = { prepare = function()
            local list, i, stmt = {}, 0, {}
            function stmt:bind(n, prefix)
                for path, r in pairs(rows) do
                    if path:sub(1, n) == prefix then
                        local dir, name = path:match("^(.*/)([^/]+)$")
                        list[#list + 1] = { dir, name, r.title, r.authors, r.series, r.series_index, r.keywords }
                    end
                end
                return self
            end
            function stmt:step(out)
                i = i + 1
                if not list[i] then return nil end
                for k = 1, 7 do out[k] = list[i][k] end
                return out
            end
            function stmt:close() end
            return stmt
        end },
    }
    ZenOS.changes = {}
    local updated = Library.refreshCatalogMetadata(bim)
    eq(table.concat(updated, " "), book, "only the out-of-date row updated")
    eq(rows[book].title .. "|" .. rows[book].authors .. "|" .. rows[book].keywords,
        "New Title|Ann\nBo|gothic\nclassic", "row brought up to the catalog")
    eq(rows[book].series_index, 3, "the file's series number left")
    eq(rows[mine].title, "My Title", "custom title left in the row")
    eq(rows[folder .. "/Unmatched.epub"].title, "U", "files not in the catalog left")
    check(ZenOS.changes[1] and ZenOS.changes[1][1] == book, "ZenOS told of the changed book")
    set_calls = {}
    eq(#Library.refreshCatalogMetadata(bim), 0, "up to date: nothing written")
    eq(#set_calls, 0, "no writes the second time")
    eq(#Library.refreshCatalogMetadata({}), 0, "no CoverBrowser: nothing done")

    BookInfo.extendProps = real_extend
    Library.catalog, Library.matched, Library.copies, Library.on_device = unpack(saved)
end

-- The menu: groups in order, every entry explained.

do
    local Library = require("athenaeum/library")
    local UIManager = require("ui/uimanager")
    local function labels(items)
        local out = {}
        for _i, item in ipairs(items) do
            local text = item.text or (item.text_func and item.text_func()) or "?"
            table.insert(out, (text:gsub(":.*$", "")))
            check(item.help_text ~= nil or text:find("^Check for updates") or text:find("^Automatic updates")
                or text:find("^Show timings") or text:find("^Reset timings"),
                "menu entry explained: " .. text)
        end
        return table.concat(out, " | ")
    end
    local function sub(item)
        return item.sub_item_table or item.sub_item_table_func()
    end
    local plugin = { version = "9.9.9", path = "/plugins/athenaeum.koplugin" }
    local items = Library.menuEntry(plugin).sub_item_table_func()
    eq(labels(items), "Catalog | Show on covers | Status | More | Updates (9.9.9)", "menu")
    check(items[1].separator and items[2].separator and items[3].separator, "catalog, display and status apart")
    local catalog = sub(items[1])
    eq((catalog[#catalog].text_func():gsub(":.*$", "")), "Folder", "the folder under the catalog")
    eq(labels(sub(items[2])), "Cloud books | Books on this device | Books not in the catalog", "the badges")
    local more = sub(items[4])
    eq(labels(more), "Sync | Covers | Timings", "More")
    eq(labels(sub(more[1])), "Check for new books automatically | Full sync", "More › Sync")
    eq(labels(sub(more[2])), "Download missing covers | Refresh all covers", "More › Covers")
    labels(sub(more[3]))
    eq(labels(sub(items[5])), "Check for updates (9.9.9) | Automatic updates", "Updates")

    -- Status: what the row says, and the page's sync buttons.
    local real_server, real_sync, real_show, real_close = Library.server, Library.sync, UIManager.show, UIManager.close
    local saved_choice = Library.settings().server
    Library.server = function() return nil end
    Library.save("server", nil)
    eq(Library.statusSummary(), "Status: no catalog chosen", "status: no catalog")
    Library.save("server", { url = "https://gone.example.org/opds", username = "u" })
    eq(Library.statusSummary(), "Status: catalog not found", "status: chosen catalog missing")
    local server = { url = "http://status.invalid/opds", username = "u" }
    Library.server = function() return server end
    local store = Library.openStore(server)
    store:setMeta("last_sync", tostring(os.time() - 5))
    store:close()
    eq(Library.statusSummary(), "Status: synced just now", "status: last sync")
    Library.job = { mode = "quick" }
    eq(Library.statusSummary(), "Status: syncing…", "status: syncing")
    Library.job = nil
    local shown, synced = {}, {}
    UIManager.show = function(_self, w) table.insert(shown, w) end
    UIManager.close = function() end
    Library.sync = function(mode) table.insert(synced, mode) end
    Library.showStatus()
    local row = shown[#shown].buttons_table[1]
    eq(row[1].text .. " | " .. row[2].text .. " | " .. row[3].text, "Sync now | Full sync | Close", "status page buttons")
    row[1].callback()
    row[2].callback()
    eq(table.concat(synced, ","), "quick,full", "Sync now runs a quick sync, Full sync a full one")
    os.remove(Library.dbPath(server))
    Library.server, Library.sync, UIManager.show, UIManager.close = real_server, real_sync, real_show, real_close
    Library.save("server", saved_choice)
end

-- The chosen catalog: matched by URL and username, asked about when it moved -------

do
    local Library = require("athenaeum/library")
    local DataStorage = require("datastorage")
    local LuaSettings = require("luasettings")
    local UIManager = require("ui/uimanager")
    local opds_path = DataStorage:getSettingsDir() .. "/opds.lua"
    local function catalogs(list)
        local s = LuaSettings:open(opds_path)
        s:saveSetting("servers", list)
        s:flush()
    end
    local real_sync, real_load_progress, real_show = Library.sync, Library.loadShowingProgress, UIManager.show
    local synced, shown = {}, {}
    Library.sync = function(mode) table.insert(synced, mode) end
    Library.loadShowingProgress = function() end
    UIManager.show = function(_self, w) table.insert(shown, w) end
    local saved_choice = Library.settings().server

    eq(Library.normalUrl(" HTTPS://Books.Example.COM/OPDS/ "), "https://books.example.com/OPDS",
        "URL normalized: trimmed, no trailing slash, scheme and host in lower case")

    local old = { title = "My Library", url = "https://books.example.com/opds", username = "u", password = "p" }
    catalogs({ old })
    Library.save("server", Library.serverChoice(old))
    local kept = Library.settings().server
    check(kept.title == "My Library" and kept.url == old.url and kept.username == "u" and kept.password == nil,
        "chosen catalog kept by URL, username and title, no password")
    catalogs({ { title = "Renamed", url = "https://Books.example.com/opds/", username = "u", password = "p" } })
    check(Library.server() and Library.server().title == "Renamed", "a renamed catalog is still found by its URL")
    eq(Library.movedServer(), nil, "a found catalog isn't asked about")
    catalogs({ { title = "My Library", url = old.url, username = "someone else", password = "p" } })
    eq(Library.server(), nil, "another username isn't the chosen catalog")

    -- The URL changed: asked about, and the database and covers move with it.
    local new = { title = "My Library", url = "https://library.example.org/opds", username = "u", password = "p" }
    catalogs({ new, { title = "Project Gutenberg", url = "https://m.gutenberg.org/ebooks.opds/?format=opds" } })
    eq(Library.server(), nil, "a moved catalog isn't used without asking")
    check(Library.movedServer() and Library.movedServer().url == new.url, "a moved catalog with the same title is offered")
    local db_old, covers_old = Library.dbPath(old), Library.coversDir(old)
    local f = assert(io.open(db_old, "w")) f:write("db") f:close()
    lfs.mkdir(covers_old)
    f = assert(io.open(covers_old .. "/1.jpg", "w")) f:write("jpg") f:close()
    Library.askMovedServer()
    local asked = shown[#shown]
    check(asked and asked.text:find("No OPDS catalog has the address " .. old.url, 1, true)
        and asked.text:find(new.url, 1, true), "asked about the moved catalog, naming both addresses")
    local n = #shown
    Library.askMovedServer()
    eq(#shown, n, "asked once per session")
    asked.ok_callback()
    check(Library.isChosen(new, Library.settings().server) and Library.settings().server.title == "My Library",
        "yes: the moved catalog is chosen")
    check(Library.server() and Library.server().url == new.url, "and found")
    check(lfs.attributes(Library.dbPath(new), "mode") == "file" and not lfs.attributes(db_old, "mode"),
        "the catalog database moved to the new catalog's")
    check(lfs.attributes(Library.coversDir(new) .. "/1.jpg", "mode") == "file", "the covers moved with it")
    eq(synced[#synced], "full", "a full sync after the move")

    -- Not moved over another database; not while a job runs.
    local other = { url = "https://third.example.org/opds", username = "u" }
    f = assert(io.open(Library.dbPath(other), "w")) f:write("other") f:close()
    local ok = Library.moveCatalog(new, other)
    check(not ok and lfs.attributes(Library.dbPath(new), "mode") == "file", "a database already there: nothing moved")
    Library.job = { mode = "full" }
    local fourth = { url = "https://fourth.example.org/opds" }
    check(not Library.moveCatalog(new, fourth), "not moved while a job runs")
    Library.job = nil
    local Covers = require("athenaeum/catalog/covers")
    Covers.job = {}
    check(not Library.moveCatalog(new, fourth), "not moved while covers download")
    Covers.job, Covers.sleep_job = nil, {}
    check(not Library.moveCatalog(new, fourth), "not moved while a sleep cover downloads")
    Covers.sleep_job = nil
    check(lfs.attributes(Library.dbPath(new), "mode") == "file" and not lfs.attributes(Library.dbPath(fourth)),
        "refused: nothing moved")

    -- A database with a write-ahead log: what's in the log moves too, with
    -- or without a checkpoint; all of it goes back if a part can't move.
    do
        local SQ3 = require("lua-ljsqlite3/init")
        local a, b = { url = "https://wal-a.test/opds" }, { url = "https://wal-b.test/opds" }
        local pa, pb = Library.dbPath(a), Library.dbPath(b)
        local real_rename, real_open = os.rename, SQ3.open
        local function copy(from, to)
            local i = assert(io.open(from, "rb")); local data = i:read("*a"); i:close()
            local o = assert(io.open(to, "wb")); o:write(data); o:close()
        end
        local function clear()
            for _i, s in ipairs({ a, b }) do
                for _j, ext in ipairs({ "", "-wal", "-shm", "-journal" }) do os.remove(Library.dbPath(s) .. ext) end
                rmrf(Library.coversDir(s))
            end
        end
        -- As after a crash: a log not yet in the database, and covers.
        local function crashed()
            clear()
            local tmp = TMP .. "/db/wal.sqlite3"
            for _i, ext in ipairs({ "", "-wal", "-shm" }) do os.remove(tmp .. ext) end
            local store = Store.open(tmp, true)
            store.conn:exec("PRAGMA wal_checkpoint(TRUNCATE);")
            store:setMeta("in_log", "yes")
            for _i, ext in ipairs({ "", "-wal" }) do copy(tmp .. ext, pa .. ext) end
            store:close()
            lfs.mkdir(Library.coversDir(a))
            copy(pa, Library.coversDir(a) .. "/1.jpg")
            check(lfs.attributes(pa .. "-wal", "size") > 0, "a database with a log")
        end
        local function inLog(path)
            local store = Store.open(path, true)
            local value = store:getMeta("in_log")
            store:close()
            return value
        end

        crashed()
        copy(pa .. "-wal", pb .. "-shm") -- left there by another database
        check(Library.moveCatalog(a, b), "database with a log moved")
        check(not lfs.attributes(pa) and not lfs.attributes(pa .. "-wal") and not lfs.attributes(pb .. "-shm"),
            "nothing left behind, nor another's log beside it")
        eq(inLog(pb), "yes", "with what was in its log")
        check(lfs.attributes(Library.coversDir(b) .. "/1.jpg"), "and its covers")

        crashed()
        SQ3.open = function() error("can't open") end
        local moved = Library.moveCatalog(a, b)
        SQ3.open = real_open
        check(moved and inLog(pb) == "yes", "not checkpointed: the log moved with it")

        for _i, stuck in ipairs({ "-wal", "-covers" }) do
            crashed()
            SQ3.open = function() error("can't open") end
            local failing = stuck == "-covers" and Library.coversDir(a) or pa .. stuck
            os.rename = function(from, to) -- luacheck: ignore 122
                if from == failing then return nil, "stuck" end
                return real_rename(from, to)
            end
            local done, why = Library.moveCatalog(a, b)
            os.rename, SQ3.open = real_rename, real_open -- luacheck: ignore 122
            check(not done and why == "stuck", stuck .. " can't move: refused")
            check(not lfs.attributes(pb) and not lfs.attributes(pb .. "-wal") and lfs.attributes(Library.coversDir(a)),
                stuck .. " can't move: nothing at the new address")
            eq(inLog(pa), "yes", stuck .. " can't move: all put back")
        end

        -- Covers already there without a database: not mixed up with these.
        crashed()
        lfs.mkdir(Library.coversDir(b))
        copy(pa, Library.coversDir(b) .. "/other.jpg")
        check(not Library.moveCatalog(a, b) and lfs.attributes(pa) and not lfs.attributes(pb),
            "other covers there: refused, database put back")
        clear()
    end

    -- Two catalogs with the title, or a choice without one: not asked.
    Library.save("server", { url = "https://gone.example.org/opds", username = "u", title = "My Library" })
    catalogs({ new, { title = "My Library", url = "https://b.example.org/opds", username = "u" } })
    eq(Library.movedServer(), nil, "two catalogs with the title: none offered")
    Library.save("server", { url = "https://gone.example.org/opds", username = "u" })
    catalogs({ new })
    eq(Library.movedServer(), nil, "an older choice without a title: none offered")

    -- Yes while a cover downloads: moved once it's done.
    package.loaded["athenaeum/library/menu"] = nil -- asks again
    require("athenaeum/library/menu")
    local real_schedule = UIManager.scheduleIn
    local later
    UIManager.scheduleIn = function(_self, _delay, fn) later = fn end
    local newer = { title = "My Library", url = "https://newer.example.org/opds", username = "u", password = "p" }
    catalogs({ newer })
    Library.save("server", Library.serverChoice(new))
    Library.askMovedServer()
    Covers.job = {}
    shown[#shown].ok_callback()
    check(later and Library.isChosen(new, Library.settings().server) and not lfs.attributes(Library.dbPath(newer)),
        "a cover downloading: not moved yet")
    Covers.job = nil
    later()
    check(Library.isChosen(newer, Library.settings().server) and lfs.attributes(Library.dbPath(newer))
        and not lfs.attributes(Library.dbPath(new)), "moved when it's done")
    UIManager.scheduleIn = real_schedule
    os.remove(Library.dbPath(newer))
    rmrf(Library.coversDir(newer))

    for _i, p in ipairs({ Library.dbPath(new), Library.dbPath(other) }) do os.remove(p) end
    rmrf(Library.coversDir(new))
    os.remove(opds_path)
    Library.save("server", saved_choice)
    Library.sync, Library.loadShowingProgress, UIManager.show = real_sync, real_load_progress, real_show
end

-- The setup wizard (library/quickstart.lua, support/quickstartcore.lua) ---------------

do
    local Library = require("athenaeum/library")
    local DataStorage = require("datastorage")
    local LuaSettings = require("luasettings")
    local UIManager = require("ui/uimanager")
    local NetworkMgr = require("ui/network/manager")
    local Http = require("athenaeum/catalog/http")
    local opds_path = DataStorage:getSettingsDir() .. "/opds.lua"
    local function catalogs(list)
        local s = LuaSettings:open(opds_path)
        s:saveSetting("servers", list)
        s:flush()
    end
    local shown, events, synced = {}, {}, {}
    local real = {
        show = UIManager.show, close = UIManager.close, broadcast = UIManager.broadcastEvent,
        connected = NetworkMgr.isConnected, get = Http.get, sync = Library.sync,
        load_progress = Library.loadShowingProgress, load = Library.load,
        trapper = package.loaded["ui/trapper"],
    }
    UIManager.show = function(_self, w) table.insert(shown, w) end
    UIManager.close = function() end
    UIManager.broadcastEvent = function(_self, ev) table.insert(events, ev.handler or ev.name) end
    NetworkMgr.isConnected = function() return true end
    Library.sync = function(mode) table.insert(synced, mode) end
    Library.loadShowingProgress = function() end
    Library.load = function() end
    -- The check runs in this process (Trapper runs it in a subprocess on a device).
    package.loaded["ui/trapper"] = {
        wrap = function(_self, fn) fn() end,
        dismissableRunInSubprocess = function(_self, task) return true, task() end,
    }
    -- A Calibre-Web catalog (feed.cw), or feed.body and feed.err for every URL.
    local function navFeed(title, href)
        return "<?xml version='1.0'?><feed xmlns='http://www.w3.org/2005/Atom'><entry><title>" .. title
            .. "</title><id>" .. href .. "</id><link rel='subsection' type='application/atom+xml;profile=opds-catalog' href='"
            .. href .. "'/></entry></feed>"
    end
    local feed = { cw = true }
    Http.get = function(s, url)
        feed.asked = s
        if feed.cw then
            return url:find("/opds/books", 1, true) and navFeed("All", "/opds/books/letter/00")
                or navFeed("Alphabetical Books", "/opds/books")
        end
        return feed.body, feed.err
    end
    local function dialog()
        for i = #shown, 1, -1 do if shown[i].buttons and shown[i].title then return shown[i] end end
    end
    local function tap(label)
        local d = dialog()
        for _i, row in ipairs(d.buttons) do
            for _j, b in ipairs(row) do
                if b.text:find(label, 1, true) then b.callback() return end
            end
        end
        error("no button " .. label .. " on: " .. tostring(d.title))
    end
    local saved = { server = Library.settings().server, folder = Library.settings().folder,
                    done = Library.settings().quickstart_done }
    Library.save("server", nil)
    Library.save("quickstart_done", nil)
    check(Library.quickstartNeeded(), "no catalog chosen: the wizard is needed")

    -- Only KOReader's default catalogs: where to add one.
    catalogs({ { title = "Project Gutenberg", url = "https://m.gutenberg.org/ebooks.opds/?format=opds" } })
    Library.runQuickstart()
    check(dialog().title:find("Set up Athenæum", 1, true), "welcome screen")
    tap("Set up now")
    check(dialog().title:find("Add your library's catalog in KOReader's OPDS catalog first", 1, true),
        "only default catalogs: where to add one")
    tap("Open OPDS catalog")
    check(events[#events] == "onShowOPDSCatalog" or events[#events] == "ShowOPDSCatalog", "opens the OPDS catalog")

    -- Two catalogs: the one with a username first; checked, then the folder.
    local lib = { title = "My Library", url = "https://books.example.com/opds", username = "me", password = "pw" }
    catalogs({ { title = "Open", url = "https://open.example.org/opds" }, lib,
               { title = "Project Gutenberg", url = "https://m.gutenberg.org/ebooks.opds/?format=opds" } })
    local listed = Library.quickstartCatalogs()
    check(#listed == 2 and listed[1].title == "My Library", "defaults left out, a catalog with a username first")
    tap("Look again")
    check(dialog().title:find("Choose your library's catalog", 1, true), "two catalogs: a choice")
    tap("My Library")
    check(feed.asked and feed.asked.url == lib.url, "the chosen catalog checked")
    check(dialog().title:find("Library folder", 1, true), "then the library folder")
    tap("Use this folder")
    check(dialog().title:find("Catalog: My Library", 1, true) and not dialog().title:find("not checked", 1, true),
        "summary before Finish")
    check(Library.settings().server == nil, "nothing saved before Finish")
    tap("Finish")
    check(Library.isChosen(lib, Library.settings().server) and Library.settings().server.title == "My Library"
        and Library.settings().server.password == nil, "Finish: the catalog saved, no password")
    check(Library.settings().quickstart_done == true and not Library.quickstartNeeded(), "done: not asked again")
    eq(synced[#synced], "quick", "the first sync started")

    -- From the menu: an OPDS catalog that isn't Calibre-Web's.
    feed.cw, feed.body = false, "<?xml version='1.0'?><feed xmlns='http://www.w3.org/2005/Atom'></feed>"
    Library.runQuickstart({ from_menu = true })
    tap("My Library")
    check(dialog().title:find("not a Calibre-Web or Calibre-Web Automated one", 1, true), "not Calibre-Web: said")
    check(dialog().title:find("didn't answer as expected", 1, true), "not Calibre-Web: the check failed")
    tap("Cancel")
    -- A catalog that doesn't answer as OPDS.
    feed.body = "<html>login</html>"
    Library.runQuickstart({ from_menu = true })
    check(dialog().title:find("Choose your library's catalog", 1, true), "from the menu: no welcome screen")
    tap("My Library")
    check(dialog().title:find("not with an OPDS catalog", 1, true), "not an OPDS feed: said")
    tap("Use it anyway")
    tap("Use this folder")
    check(dialog().title:find("(not checked)", 1, true), "summary says it wasn't checked")
    tap("Cancel")
    -- A refused login.
    feed.body, feed.err = nil, "The server refused the user name or password (401)."
    Library.runQuickstart({ from_menu = true })
    tap("My Library")
    check(dialog().title:find("refused the user name or password", 1, true), "a refused login is said")
    tap("Cancel")
    -- Offline.
    NetworkMgr.isConnected = function() return false end
    Library.runQuickstart({ from_menu = true })
    tap("My Library")
    check(dialog().title:find("Not connected", 1, true), "offline: asked")
    tap("Cancel")
    -- Skipping the catalog: nothing saved for it, and no sync.
    Library.save("server", nil)
    catalogs({ lib })
    local n_synced = #synced
    Library.runQuickstart({ from_menu = true })
    check(dialog().title:find("Use My Library?", 1, true), "one catalog: offered with one tap")
    tap("Skip")
    tap("Use this folder")
    tap("Finish")
    check(Library.settings().server == nil and #synced == n_synced, "catalog skipped: nothing saved, no sync")

    -- Concordance's steps after Athenæum's, when it's installed and needs them.
    local c_done, c_synced = false, false
    package.loaded["concordance/quickstart"] = {
        needed = function() return not c_done end,
        markDone = function() c_done = true end,
        steps = function()
            return {{ id = "concordance_server", show = function(W, state)
                W:screen{ heading = "Sync server", text = "", choices = {
                    { text = "Use Home", callback = function() state.server = { name = "Home" } W:next() end } } }
            end, summary = function(state) return state.server and "Sync server: Home" end }}
        end,
        afterFinish = function(state) c_synced = state.server ~= nil end,
    }
    NetworkMgr.isConnected = function() return true end
    feed.cw, feed.err = true, nil
    Library.save("quickstart_done", nil)
    Library.runQuickstart()
    check(dialog().title:find("Set up Athenæum and Concordance", 1, true), "both: one wizard")
    tap("Set up now")
    tap("Use it")
    tap("Use this folder")
    check(dialog().title:find("Sync server", 1, true), "Concordance's steps after Athenæum's")
    tap("Use Home")
    check(dialog().title:find("Sync server: Home", 1, true), "both in the summary")
    tap("Finish")
    check(c_done and c_synced and Library.settings().quickstart_done, "both marked done, Concordance's sync started")

    -- Athenæum turned off (no ZenOS): Concordance's steps only, the welcome
    -- says why, and Athenæum is asked about once it runs.
    do
        local Guard = require("athenaeum/support/guard")
        c_done, c_synced = false, false
        Library.save("server", nil)
        Library.save("quickstart_done", nil)
        Guard.unavailable.library, Guard.zenos_missing = { "needs ZenOS" }, true
        check(not Library.quickstartNeeded(), "turned off: Athenæum's own steps aren't needed")
        local n_before = #synced
        check(Library.runQuickstart(), "turned off: the wizard still runs for Concordance")
        check(dialog().title:find("Set up Concordance", 1, true) and dialog().title:find("Not Athenæum: it needs ZenOS", 1, true),
            "turned off: the welcome screen says so")
        tap("Set up now")
        check(dialog().title:find("Sync server", 1, true), "turned off: straight to Concordance's steps")
        tap("Use Home")
        tap("Finish")
        check(c_done and c_synced and #synced == n_before, "turned off: Concordance set up, no Athenæum sync")
        check(Library.settings().quickstart_done == nil, "turned off: Athenæum still to be set up")
        local n_shown = #shown
        check(not Library.runQuickstart(), "turned off: nothing more to set up")
        check(not Library.runQuickstart({ from_menu = true }), "turned off: no wizard from the menu")
        for i = n_shown + 1, #shown do check(not shown[i].buttons, "turned off: no wizard screen") end

        -- Nor does anything else run; the menu says why.
        local loaded, opened = Library.loaded_key, false
        local real_open = Store.open
        Store.open = function() opened = true error("opened") end
        Library.save("server", Library.serverChoice(lib))
        real.load()
        eq(real.sync("quick", true), false, "turned off: no sync")
        eq(Library.loaded_key, loaded, "turned off: no load")
        local items = Library.menuEntry({ version = "9.9.9", path = "/p" }).sub_item_table_func()
        local open = {}
        for _i, item in ipairs(items) do open[#open + 1] = tostring(not item.enabled_func or item.enabled_func()) end
        eq(table.concat(open, " "), "false false true true true", "turned off: Status, More and Updates can be opened")
        eq(items[3].text_func(), "Status: turned off", "turned off: the status row")
        local status = Library.statusText()
        check(status:find("Athenæum is turned off.", 1, true) and status:find("library not started: needs ZenOS", 1, true),
            "turned off: the Status page gives the reason")
        check(not opened, "turned off: the catalog database isn't opened")
        Store.open = real_open
        Library.save("server", nil)
        Guard.unavailable.library, Guard.zenos_missing = nil, false
        check(Library.quickstartNeeded(), "ZenOS back: Athenæum is asked about")
        Library.save("quickstart_done", true)
    end
    package.loaded["concordance/quickstart"] = nil

    -- Choosing the catalog in the menu: checked first.
    Library.save("server", nil)
    local n_before = #synced
    feed.cw = true
    Library.chooseServer(lib)
    check(Library.isChosen(lib, Library.settings().server) and #synced == n_before + 1,
        "menu: a Calibre-Web catalog is chosen and synced")
    Library.save("server", nil)
    feed.cw, feed.body = false, "<?xml version='1.0'?><feed xmlns='http://www.w3.org/2005/Atom'></feed>"
    Library.chooseServer(lib)
    check(dialog().title:find("can't be used as your library's catalog", 1, true)
        and dialog().title:find("not a Calibre-Web", 1, true), "menu: another OPDS catalog is an error")
    check(Library.settings().server == nil and #synced == n_before + 1, "menu: not chosen while the error is up")
    tap("Cancel")
    check(Library.settings().server == nil, "menu: Cancel keeps no catalog")
    Library.chooseServer(lib)
    tap("Use it anyway")
    check(Library.isChosen(lib, Library.settings().server), "menu: Use it anyway chooses it")
    feed.cw = true

    os.remove(opds_path)
    Library.save("server", saved.server)
    Library.save("folder", saved.folder)
    Library.save("quickstart_done", saved.done)
    UIManager.show, UIManager.close, UIManager.broadcastEvent = real.show, real.close, real.broadcast
    NetworkMgr.isConnected, Http.get, Library.sync = real.connected, real.get, real.sync
    Library.loadShowingProgress, Library.load = real.load_progress, real.load
    package.loaded["ui/trapper"] = real.trapper
end
