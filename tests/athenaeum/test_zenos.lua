--[[
Tests for athenaeum/zenos/: badges, the reading history, virtual entries, the listing, ZenOS book sources.
Run by test_athenaeum.lua, which passes its shared helpers (T).
]]

local T = ...
local TMP, ZenOS, lfs, Store, Virtual, Covers = T.TMP, T.ZenOS, T.lfs, T.Store, T.Virtual, T.Covers
local check, eq, rmrf, mkdir = T.check, T.eq, T.rmrf, T.mkdir

-- Badge ----------------------------------------------------------------------------------

do
    local Badge = require("athenaeum/zenos/badge")
    -- The library's (set when it's loaded), put back at the end.
    local real_downloaded, real_cloud, real_non_cloud = Badge.isDownloaded, Badge.isCloud, Badge.isNonCloud
    Badge.isDownloaded = function(path) return path == "/lib/local.epub" end
    Badge.isCloud = function(path) return path == "/lib/cloud-x.epub" end
    check(Badge.cloud_enabled and not Badge.downloaded_enabled, "defaults: cloud badge on, downloaded badge off")

    -- Kinds, and their icons (ZenOS paints them on covers).
    check(Badge.kind("/lib/cloud-x.epub") == "cloud" and Badge.kind("/lib/local.epub") == nil, "badge kinds")
    Badge.downloaded_enabled = true
    check(Badge.kind("/lib/local.epub") == "downloaded", "downloaded badge kind")
    Badge.downloaded_enabled = false
    for _i, kind in ipairs({ "cloud", "downloaded", "noncloud" }) do
        local icon = Badge.icon(kind)
        check(icon:match("%.svg$") and lfs.attributes(icon, "mode") == "file", "icon file for " .. kind)
    end
    check(Badge.icon("cloud") ~= Badge.icon("downloaded"), "own icon for each kind")
    Badge.cloud_enabled = false
    check(Badge.kind("/lib/cloud-x.epub") == nil, "cloud badge can be turned off")
    Badge.cloud_enabled = true

    -- Not-in-catalog badge: off by default.
    check(not Badge.noncloud_enabled, "default: not-in-catalog badge off")
    Badge.isNonCloud = function(path) return path == "/lib/mine.epub" end
    check(Badge.kind("/lib/mine.epub") == nil, "no not-in-catalog badge while off")
    Badge.noncloud_enabled = true
    check(Badge.kind("/lib/mine.epub") == "noncloud", "not-in-catalog badge kind")
    Badge.noncloud_enabled = false

    -- The cloud badge shows only that the book is in the cloud, whatever
    -- its reading status.
    check(Badge.cloudState == nil, "no reading status for the cloud badge")
    check(Badge.icon(Badge.kind("/lib/cloud-x.epub")) == Badge.icon("cloud"), "plain cloud icon")

    Badge.noncloud_enabled, Badge.downloaded_enabled, Badge.cloud_enabled = false, false, true
    Badge.isDownloaded, Badge.isCloud, Badge.isNonCloud = real_downloaded, real_cloud, real_non_cloud
end

-- Cloud books in the reading history --------------------------------------------------

do
    local Library = require("athenaeum/library")
    local History = require("athenaeum/zenos/history")
    local Guard = require("athenaeum/support/guard")
    local ReadHistory = require("readhistory")
    local UIManager = require("ui/uimanager")
    local FileManager = require("apps/filemanager/filemanager")
    local folder = TMP .. "/histlib"
    lfs.mkdir(folder)
    local server = { url = "http://hist.invalid/opds", username = "u" }
    local real_server, real_tick = Library.server, UIManager.nextTick
    Library.server = function() return server end
    UIManager.nextTick = function(_self, fn) fn() end
    Library.save("folder", folder)
    local U1 = "aaaaaaaa-0000-4000-8000-000000000001"
    local U2 = "aaaaaaaa-0000-4000-8000-000000000002"
    local store = Store.open(Library.dbPath(server), false)
    store:upsertBooks({
        { uuid = U1, title = "Up", authors = { "Bo Writer" } },
        { uuid = U2, title = "Down", authors = { "Ann Author" } },
    }, 1)
    store:close()
    local down = folder .. "/Ann Author - Down.epub"
    local f = io.open(down, "w"); f:write("x"); f:close()
    -- Where the book's file would be.
    local cloud1 = folder .. "/Bo Writer - Up.epub"

    eq(Library.pathForUuids({ U1 }), nil, "before installing: nothing")
    Library.installHistory()
    Library.load()
    eq(Library.pathForUuids({ U1:upper() }), cloud1, "a cloud book: its cloud entry (any case)")
    eq(Library.pathForUuids({ "11111111-0000-4000-8000-000000000000", U2 }), down, "a downloaded book: its file")
    eq(Library.pathForUuids({ "11111111-0000-4000-8000-000000000000" }), nil, "not in the catalog")

    -- A cloud entry, as Concordance puts one in.
    ReadHistory.hist = {
        { time = 200, file = down, text = "Ann Author - Down.epub", dim = false, select_enabled = true },
        { time = 100, file = cloud1, text = "cloud.epub", dim = false, select_enabled = false },
    }
    ReadHistory:_flush()
    local saved = Library.settings().history_cloud
    check(type(saved) == "table" and #saved == 1 and saved[1].file == cloud1 and saved[1].time == 100,
        "cloud entries remembered on save")
    ReadHistory:reload(true)
    local e = ReadHistory.hist[ReadHistory:getIndexByFile(cloud1) or 0]
    check(e and not e.dim and not e.select_enabled, "read back: shown, never reopened")
    eq(e and e.text, "Bo Writer - Up.epub", "read back: named like the book in the library folder")
    ReadHistory.hist[1].time = 50 -- the cloud entry newest
    table.sort(ReadHistory.hist, function(a, b) return a.time > b.time end)
    ReadHistory:ensureLastFile()
    eq(G_reader_settings:readSetting("lastfile"), down, "startup book: never a cloud entry")

    -- Auto-remove on: kept, and put back after KOReader dropped it at startup.
    G_reader_settings:saveSetting("autoremove_deleted_items_from_history", true)
    ReadHistory:clearMissing()
    check(ReadHistory:getIndexByFile(cloud1), "auto-remove keeps cloud entries")
    Guard.failed.history = "as before the plugin loads"
    ReadHistory:clearMissing() -- KOReader's own
    Guard.failed.history = nil
    check(not ReadHistory:getIndexByFile(cloud1), "KOReader alone drops it")
    History.restore(ReadHistory)
    e = ReadHistory.hist[ReadHistory:getIndexByFile(cloud1) or 0]
    check(e and e.time == 100, "put back at startup, at its time")
    G_reader_settings:delSetting("autoremove_deleted_items_from_history")
    History.restore(ReadHistory) -- auto-remove off: a missing entry was removed by hand
    ReadHistory:removeItemByPath(cloud1)
    History.restore(ReadHistory)
    check(not ReadHistory:getIndexByFile(cloud1), "removed by hand: stays removed")
    ReadHistory.hist = {
        { time = 100, file = cloud1, text = "cloud.epub", dim = false, select_enabled = false },
    }
    ReadHistory:_flush()

    ReadHistory:reload(true)
    eq(ReadHistory.hist[1].text, "Bo Writer - Up.epub", "a cloud entry put in by hand is named too")

    -- Long-pressing it in the History view shows its details with "Remove
    -- from history"; a tap is left to ZenOS's openFile (open()).
    local shown, shown_opts, real_show = {}, {}, Virtual.showDetails
    Virtual.showDetails = function(path, opts) table.insert(shown, path); table.insert(shown_opts, opts or false) end
    local refreshed = 0
    local manager = { booklist_menu = {
        onMenuSelect = function() return "opened" end, onMenuHold = function() return "held" end,
    }, updateItemTable = function() refreshed = refreshed + 1 end }
    History.wrapHistoryMenu(manager)
    eq(manager.booklist_menu:onMenuSelect({ file = cloud1 }), "opened", "tap: not hooked")
    check(#shown == 0, "tap: no details from the hook")
    check(manager.booklist_menu:onMenuHold({ file = cloud1 }) == true and shown[1] == cloud1, "long-press: details")
    local closed = 0
    local rows = type(shown_opts[1]) == "table" and shown_opts[1].extra_rows(function() closed = closed + 1 end) or {}
    local remove = rows[1] and rows[1][1]
    check(remove and remove.text:find("Remove from history", 1, true), "long-press: Remove from history row")
    eq(manager.booklist_menu:onMenuHold({ file = down }), "held", "a file long-presses as usual")
    Virtual.showDetails = real_show
    if remove then remove.callback() end
    check(closed == 1 and refreshed == 1 and not ReadHistory:getIndexByFile(cloud1),
        "Remove from history: closes the details, removes the entry, redraws the list")
    check(#(Library.settings().history_cloud or {}) == 0, "and it isn't put back at startup")
    ReadHistory.hist = {
        { time = 100, file = cloud1, text = "cloud.epub", dim = false, select_enabled = false },
    }
    ReadHistory:_flush()

    -- Downloaded: the file is at the cloud entry's path, and the entry opens it.
    local up = cloud1
    f = io.open(up, "w"); f:write("y"); f:close()
    Library.load()
    e = ReadHistory.hist[ReadHistory:getIndexByFile(up) or 0]
    check(e and e.select_enabled and not e.dim, "downloaded: the same entry opens the file")
    eq(e and e.time, 100, "at the same time")
    eq(#ReadHistory.hist, 1, "no second entry")
    eq(Library.pathForUuids({ U1 }), up, "and Concordance gets the file")

    -- Deleted: back to the cloud entry, before the caller redraws (the
    -- reload after it hasn't run), with the entry in the middle of the
    -- history and a new first entry (ZenOS's "last read" sort rebuilds its
    -- index only when the length or first or last entry changes).
    table.insert(ReadHistory.hist, 1, { time = 300, file = down, text = "Ann Author - Down.epub",
        dim = false, select_enabled = true })
    table.insert(ReadHistory.hist, { time = 10, file = folder .. "/old.epub", text = "old.epub",
        dim = true, select_enabled = false })
    local len = #ReadHistory.hist
    Library.installDeleteHooks()
    local ticks = {}
    UIManager.nextTick = function(_self, fn) table.insert(ticks, fn) end
    -- ZenOS's open views are told the book changed (it's at the same path).
    local ZenSourceMod = require("athenaeum/zenos/zenos_source")
    local was_registered = ZenSourceMod.registered
    ZenSourceMod.registered = true
    ZenOS.moves, ZenOS.changes, ZenOS.history_changes = {}, {}, {}
    check(FileManager.deleteFile(FileManager, up, true), "file deleted")
    local told_now = {}
    for _i, paths in ipairs(ZenOS.changes) do
        for _j, p in ipairs(paths or {}) do told_now[p] = true end
    end
    check(#ZenOS.moves == 0 and told_now[up], "ZenOS told the book changed, before the caller redraws")
    check(#ticks > 0, "the reload waits for the caller's redraw")
    eq(ReadHistory:getIndexByFile(cloud1), 2, "deleted: the cloud entry, in the same place")
    check(not ReadHistory.hist[2].dim and not ReadHistory.hist[2].select_enabled,
        "the cloud entry is a cloud entry again")
    check(ReadHistory.hist[1].file == down and ReadHistory.hist[1].time == 300 and #ReadHistory.hist == len,
        "the other entries as they were")
    -- ZenOS's "last read" index can't see the entry changed in the middle:
    -- it's told the history changed, before the caller redraws.
    local hist_told = {}
    for _i, paths in ipairs(ZenOS.history_changes) do
        for _j, p in ipairs(paths or {}) do hist_told[p] = true end
    end
    check(hist_told[cloud1], "ZenOS told the history changed, before the caller redraws")
    -- ZenOS is told the file and the cloud entry changed (Home forgets them).
    ZenOS.changes = {}
    UIManager.nextTick = function(_self, fn) fn() end
    for _i, fn in ipairs(ticks) do fn() end
    local told = {}
    for _i, paths in ipairs(ZenOS.changes) do
        for _j, p in ipairs(paths or {}) do told[p] = true end
    end
    check(told[up], "ZenOS told of the deleted book after the reload")
    ZenSourceMod.registered = was_registered
    e = ReadHistory.hist[ReadHistory:getIndexByFile(cloud1) or 0]
    check(e and not e.dim, "shown as a cloud book")
    eq(e and e.time, 100, "at its read time")

    -- Every way KOReader deletes: the entry stays, as a cloud entry at its
    -- time. (KOReader greys it out, or removes it with auto-remove on.)
    local function saved_has(path)
        for _i, s in ipairs(Library.settings().history_cloud or {}) do
            if s.file == path and s.time == 100 then return true end
        end
        return false
    end
    local selecting = { onToggleSelectMode = function() end }
    local ways = {
        { "one file", false, function() return FileManager.deleteFile(FileManager, up, true) end },
        { "one file, auto-remove on", true, function() return FileManager.deleteFile(FileManager, up, true) end },
        { "selected files", false, function()
            selecting.selected_files = { [up] = true }
            FileManager.deleteSelectedFiles(selecting)
            return true
        end },
        { "selected files, auto-remove on", true, function()
            selecting.selected_files = { [up] = true }
            FileManager.deleteSelectedFiles(selecting)
            return true
        end },
    }
    for _i, way in ipairs(ways) do
        local name, autoremove, delete = way[1], way[2], way[3]
        f = io.open(up, "w"); f:write("y"); f:close()
        Library.load()
        e = ReadHistory.hist[ReadHistory:getIndexByFile(up) or 0]
        check(e and e.select_enabled and e.time == 100, name .. ": downloaded, the entry opens it")
        G_reader_settings:saveSetting("autoremove_deleted_items_from_history", autoremove)
        check(delete(), name .. ": deleted")
        check(not lfs.attributes(up), name .. ": no file")
        e = ReadHistory.hist[ReadHistory:getIndexByFile(up) or 0]
        check(e and not e.dim and not e.select_enabled and e.time == 100,
            name .. ": kept as a cloud entry at its time")
        eq(ReadHistory:getIndexByFile(down), 1, name .. ": in its place")
        check(saved_has(up), name .. ": remembered as a cloud entry (put back at startup)")
        ReadHistory:reload(true)
        e = ReadHistory.hist[ReadHistory:getIndexByFile(up) or 0]
        check(e and not e.dim and not e.select_enabled, name .. ": the same read back")
        G_reader_settings:delSetting("autoremove_deleted_items_from_history")
    end

    -- A file that isn't a catalog book's: as KOReader does.
    local stranger = folder .. "/stranger.epub"
    for _i, autoremove in ipairs({ false, true }) do
        f = io.open(stranger, "w"); f:write("z"); f:close()
        table.insert(ReadHistory.hist, { time = 5, file = stranger, text = "stranger.epub",
            dim = false, select_enabled = true })
        ReadHistory:_flush()
        Library.load()
        G_reader_settings:saveSetting("autoremove_deleted_items_from_history", autoremove)
        check(FileManager.deleteFile(FileManager, stranger, true), "a file not in the catalog: deleted")
        e = ReadHistory.hist[ReadHistory:getIndexByFile(stranger) or 0]
        if autoremove then
            check(not e, "not in the catalog, auto-remove on: removed")
        else
            check(e and e.dim, "not in the catalog: greyed out")
            ReadHistory:removeItemByPath(stranger)
        end
        G_reader_settings:delSetting("autoremove_deleted_items_from_history")
    end

    -- Deleted outside KOReader (over USB): KOReader greys the entry out at
    -- startup; once the catalog is loaded it's a cloud entry again.
    f = io.open(up, "w"); f:write("y"); f:close()
    Library.load()
    os.remove(up)
    e = ReadHistory.hist[ReadHistory:getIndexByFile(up) or 0]
    e.dim, e.select_enabled = true, false
    Library.load()
    e = ReadHistory.hist[ReadHistory:getIndexByFile(up) or 0]
    check(e and not e.dim and not e.select_enabled and e.time == 100,
        "deleted outside KOReader: a cloud entry after the load")

    -- Gone from the catalog: greyed out.
    store = Store.open(Library.dbPath(server), false)
    store:upsertBooks({ { uuid = U2, title = "Down", authors = { "Ann Author" } } }, 2)
    store:deleteUnseen(2)
    store:close()
    Library.load()
    e = ReadHistory.hist[ReadHistory:getIndexByFile(cloud1) or 0]
    check(e and e.dim, "book gone from the catalog: greyed out")

    ReadHistory.hist = {}
    ReadHistory:_flush()
    Library.server, UIManager.nextTick = real_server, real_tick
    Library.save("folder", nil)
    Virtual.setCatalog(nil, {})
end

-- The sleep screen shows a cloud book read on another device ----------------------------

do
    local Library = require("athenaeum/library")
    local SleepCover = require("athenaeum/zenos/sleep_cover")
    local Guard = require("athenaeum/support/guard")
    local ReadHistory = require("readhistory")
    local UIManager = require("ui/uimanager")
    local Screensaver = require("ui/screensaver")
    local FileManager = require("apps/filemanager/filemanager")
    local Blitbuffer = require("ffi/blitbuffer")
    check(SleepCover.installed, "sleep cover: installed with the history")

    local folder = TMP .. "/sleeplib"
    rmrf(folder); mkdir(folder)
    local server = { url = "http://sleep.invalid/opds", username = "u" }
    local real_server, real_tick = Library.server, UIManager.nextTick
    Library.server = function() return server end
    UIManager.nextTick = function(_self, fn) fn() end
    Library.save("folder", folder)
    local FAR = "bbbbbbbb-0000-4000-8000-000000000001"  -- read elsewhere, not downloaded
    local NEAR = "bbbbbbbb-0000-4000-8000-000000000002" -- downloaded here
    local dir = Library.coversDir(server)
    rmrf(dir); mkdir(dir .. "/bb")
    local function png(path, w, h)
        local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_GRAY)
        bb:writePNG(path)
        bb:free()
    end
    png(dir .. "/bb/" .. FAR .. ".png", 30, 45) -- the list thumbnail
    local store = Store.open(Library.dbPath(server), false)
    store:upsertBooks({
        { uuid = FAR, title = "Far", authors = { "Bo Writer" }, cover = "/thumb/1", cover_full = "/cover/1" },
        { uuid = NEAR, title = "Near", authors = { "Ann Author" } },
    }, 1)
    store:setCover(FAR, "bb/" .. FAR .. ".png", 30, 45, {})
    store:close()
    local near = folder .. "/Ann Author - Near.epub"
    local f = io.open(near, "w"); f:write("x"); f:close()
    local far = folder .. "/Bo Writer - Far.epub" -- its cloud entry
    Library.load()
    eq(Virtual.by_path[far] and Virtual.by_path[far].cover_full_href, "/cover/1", "sleep cover: catalog has the link")

    local function history(far_time, near_time)
        ReadHistory.hist = {
            { time = far_time, file = far, text = "far", dim = false, select_enabled = false },
            { time = near_time, file = near, text = "near", dim = false, select_enabled = true },
        }
        table.sort(ReadHistory.hist, function(a, b) return a.time > b.time end)
        G_reader_settings:saveSetting("lastfile", near)
    end
    local saved_type = G_reader_settings:readSetting("screensaver_type")
    G_reader_settings:saveSetting("screensaver_type", "cover")
    G_reader_settings:makeTrue("screensaver_show_message")

    -- A screensaver as KOReader's setup leaves it (a random image after
    -- excluding lastfile's book, which also hides the message).
    local function saver(ui)
        return { ui = ui or {}, screensaver_type = "random_image", image_file = "resources/koreader.png",
            show_message = false }
    end
    local function shown(s)
        return s.image and s.image:getWidth() or nil
    end

    -- Read on another device after the downloaded book: its cover.
    history(300, 200)
    local s = saver()
    check(SleepCover.apply(s, nil), "sleep cover: cloud book shown")
    eq(shown(s), 30, "sleep cover: the thumbnail without a full-size cover")
    eq(s.image_file, nil, "sleep cover: KOReader's image dropped")
    eq(s.screensaver_type, "cover", "sleep cover: a cover again, not a random image")
    eq(s.show_message, true, "sleep cover: the message as set")
    s.image:free()

    -- The full-size cover, once there, is preferred.
    mkdir(dir .. "/sleep")
    png(dir .. "/sleep/" .. FAR .. ".png", 60, 90)
    s = saver()
    SleepCover.apply(s, nil)
    eq(shown(s), 60, "sleep cover: full-size cover preferred")
    s.image:free()

    -- An image KOReader decoded (lastfile's cover) is freed when replaced.
    s = saver()
    local freed = false
    s.image = { free = function() freed = true end }
    SleepCover.apply(s, nil)
    check(freed, "sleep cover: KOReader's decoded cover freed")
    s.image:free()

    -- When KOReader's choice stands.
    history(100, 200)
    s = saver()
    check(not SleepCover.apply(s, nil) and s.image_file == "resources/koreader.png",
        "sleep cover: downloaded book read later: KOReader's choice")
    history(200, 200)
    check(not SleepCover.apply(saver(), nil), "sleep cover: same time: the downloaded book")
    history(300, 200)
    check(not SleepCover.apply(saver({ document = {} }), nil), "sleep cover: a book open: its own cover")
    check(not SleepCover.apply({ screensaver_type = "random_image" }, nil), "sleep cover: no UI: nothing")
    G_reader_settings:makeTrue("screensaver_hide_cover_in_filemanager")
    check(not SleepCover.apply(saver(), nil), "sleep cover: hide cover in file manager followed")
    G_reader_settings:delSetting("screensaver_hide_cover_in_filemanager")
    G_reader_settings:saveSetting("screensaver_type", "random_image")
    check(not SleepCover.apply(saver(), nil), "sleep cover: another sleep screen type")
    G_reader_settings:saveSetting("poweroff_screensaver_type", "cover")
    s = saver()
    check(SleepCover.apply(s, "poweroff"), "sleep cover: poweroff's own type followed")
    s.image:free()
    G_reader_settings:delSetting("poweroff_screensaver_type")
    G_reader_settings:saveSetting("screensaver_type", "cover")

    -- Finished and on-hold books, with Concordance's status.
    local real_state = SleepCover.state
    local status
    SleepCover.state = function(id) return id == FAR and status and { status = status } or nil end
    status = "complete"
    s = saver()
    check(SleepCover.apply(s, nil), "sleep cover: finished book shown without the option")
    s.image:free()
    G_reader_settings:makeTrue("screensaver_exclude_finished_books")
    check(not SleepCover.apply(saver(), nil), "sleep cover: finished book excluded")
    status = "abandoned"
    check(SleepCover.apply(saver(), nil), "sleep cover: on hold isn't finished")
    G_reader_settings:makeTrue("screensaver_exclude_on_hold_books")
    check(not SleepCover.apply(saver(), nil), "sleep cover: on-hold book excluded")
    G_reader_settings:delSetting("screensaver_exclude_finished_books")
    G_reader_settings:delSetting("screensaver_exclude_on_hold_books")
    status = nil

    -- No cover at all: KOReader's choice.
    os.remove(dir .. "/sleep/" .. FAR .. ".png")
    os.rename(dir .. "/bb/" .. FAR .. ".png", dir .. "/bb/away.png")
    s = saver()
    check(not SleepCover.apply(s, nil) and s.image_file == "resources/koreader.png",
        "sleep cover: no cover file: KOReader's choice")
    os.rename(dir .. "/bb/away.png", dir .. "/bb/" .. FAR .. ".png")

    -- Through KOReader's own Screensaver:setup.
    local real_instance = FileManager.instance
    FileManager.instance = { bookinfo = { getCoverImage = function() return nil end } }
    Screensaver:setup()
    eq(Screensaver.screensaver_type, "cover", "sleep cover: KOReader's setup, then the cloud book")
    eq(Screensaver.image and Screensaver.image:getWidth(), 30, "sleep cover: through setup: its cover")
    if Screensaver.image then Screensaver.image:free() end
    Screensaver.image = nil
    -- An error turns the feature off, leaving KOReader's choice.
    SleepCover.state = function() error("state bug") end
    Screensaver:setup()
    check(Screensaver.image == nil and Screensaver.screensaver_type == "random_image",
        "sleep cover: an error leaves KOReader's choice")
    check(not Guard.ok("sleep"), "sleep cover: turned off after an error")
    Guard.failed.sleep = nil
    SleepCover.state = real_state
    FileManager.instance = real_instance

    -- The full-size cover is asked for when the book reaches the top.
    local real_request, requests = Covers.requestSleepCover, {}
    local real_now, now = SleepCover.now, 1000
    SleepCover.now = function() return now end
    Covers.requestSleepCover = function(book, done)
        requests[#requests + 1] = { id = book.id, done = done }
        return true
    end
    SleepCover.tried = {}
    history(300, 200)
    check(SleepCover.update() and requests[1] and requests[1].id == FAR, "sleep cover: full size asked for")
    requests[1].done(FAR, { failed = true })
    check(not SleepCover.update(), "sleep cover: failed: not asked again at once")
    now = now + SleepCover.RETRY_FAILED + 1
    check(SleepCover.update(), "sleep cover: failed: asked again a day later")
    requests[#requests].done(FAR, { network_error = "timeout" })
    now = now + SleepCover.RETRY_NETWORK + 1
    check(SleepCover.update(), "sleep cover: network error: asked again soon")
    requests[#requests].done(FAR, { file = "x" })
    eq(SleepCover.tried[FAR], nil, "sleep cover: downloaded: forgotten")
    png(dir .. "/sleep/" .. FAR .. ".png", 60, 90)
    check(not SleepCover.update(), "sleep cover: already downloaded")
    os.remove(dir .. "/sleep/" .. FAR .. ".png")
    SleepCover.screen_height = function() return 40 end
    check(not SleepCover.update(), "sleep cover: thumbnail as tall as the screen: enough")
    SleepCover.screen_height = function() return 1000 end
    history(100, 200)
    check(not SleepCover.update(), "sleep cover: not the newest: not asked for")
    history(100, 200)
    table.insert(ReadHistory.hist, 1, { file = far, text = "far" })
    local ok_time, asked = pcall(SleepCover.update)
    check(ok_time and not asked, "sleep cover: an entry without a time: no error")
    history(300, 200)
    G_reader_settings:saveSetting("screensaver_type", "random_image")
    check(not SleepCover.update(), "sleep cover: another sleep screen type: not asked for")
    for _i, event in ipairs({ "poweroff", "reboot" }) do
        G_reader_settings:saveSetting(event .. "_screensaver_type", "cover")
        SleepCover.tried = {}
        check(SleepCover.update(), "sleep cover: only shown at " .. event .. ": asked for")
        G_reader_settings:delSetting(event .. "_screensaver_type")
    end
    SleepCover.tried = {}
    G_reader_settings:saveSetting("screensaver_type", "cover")
    Virtual.by_path[far].cover_full_href = nil
    check(not SleepCover.update(), "sleep cover: no full-size link: not asked for")
    Virtual.by_path[far].cover_full_href = "/cover/1"
    -- Saving the history asks (Concordance adding a book read elsewhere).
    local before = #requests
    ReadHistory:_flush()
    eq(#requests, before + 1, "sleep cover: asked for after the history is saved")
    Covers.requestSleepCover, SleepCover.now, SleepCover.screen_height = real_request, real_now, nil
    SleepCover.tried = {}

    G_reader_settings:saveSetting("screensaver_type", saved_type)
    G_reader_settings:delSetting("screensaver_show_message")
    G_reader_settings:delSetting("lastfile")
    ReadHistory.hist = {}
    ReadHistory:_flush()
    Library.server, UIManager.nextTick = real_server, real_tick
    Library.save("folder", nil)
    Virtual.setCatalog(nil, {})
end

-- History safeguards: KOReader's clearMissing, sharp drops ------------------------

do
    local Library = require("athenaeum/library")
    local History = require("athenaeum/zenos/history")
    local ReadHistory = require("readhistory")
    local folder = TMP .. "/guardhist"
    rmrf(folder); mkdir(folder)
    local books = {}
    for i = 1, 12 do books[i] = { id = "g" .. i, title = "Book " .. i } end
    Virtual.setCatalog(folder, books)
    local local_file, gone = folder .. "/Local.epub", folder .. "/Gone.epub"
    local f = io.open(local_file, "w"); f:write("x"); f:close()
    local function fresh()
        ReadHistory.hist = { { time = 1000, file = local_file, text = "Local.epub", dim = false,
            select_enabled = true } }
        for i, b in ipairs(Virtual.books) do
            table.insert(ReadHistory.hist, { time = 900 - i, file = b.path, text = b.filename, dim = false,
                select_enabled = false })
        end
        table.insert(ReadHistory.hist, { time = 10, file = gone, text = "Gone.epub", dim = true,
            select_enabled = false })
        Library.save("history_cloud_set_aside", nil)
        ReadHistory:_flush()
    end
    local function cloudCount()
        local n = 0
        for _i, e in ipairs(ReadHistory.hist) do if Virtual.by_path[e.file] then n = n + 1 end end
        return n
    end
    local function inOrder()
        for i = 2, #ReadHistory.hist do
            if ReadHistory.hist[i - 1].time < ReadHistory.hist[i].time then return false end
        end
        return true
    end

    -- KOReader's own clearMissing runs, without the cloud entries.
    fresh()
    eq(#(Library.settings().history_cloud or {}), 12, "cloud entries saved")
    local removed, real_remove = {}, ReadHistory.removeItem
    ReadHistory.removeItem = function(self, item, ...)
        removed[#removed + 1] = item.file
        return real_remove(self, item, ...)
    end
    ReadHistory:clearMissing()
    ReadHistory.removeItem = real_remove
    eq(table.concat(removed, "|"), gone, "KOReader's clearMissing removed only the missing file")
    check(cloudCount() == 12 and #ReadHistory.hist == 13 and inOrder(), "cloud entries put back, in order")
    eq(#(Library.settings().history_cloud or {}), 12, "the saved list keeps them")
    eq(Library.settings().history_cloud_set_aside, nil, "not a sharp drop")

    -- Something else drops them all at once (a KOReader change): kept aside,
    -- put back at the next startup.
    fresh()
    for i = #ReadHistory.hist, 1, -1 do
        if Virtual.by_path[ReadHistory.hist[i].file] then table.remove(ReadHistory.hist, i) end
    end
    ReadHistory:_flush()
    eq(#(Library.settings().history_cloud_set_aside or {}), 12, "sharp drop: kept aside")
    History.restore(ReadHistory)
    check(cloudCount() == 12 and inOrder(), "put back at startup, in order")
    eq(Library.settings().history_cloud_set_aside, nil, "put back once")
    eq(#(Library.settings().history_cloud or {}), 12, "saved again, for later startups")

    -- One removed by hand: not a sharp drop.
    fresh()
    ReadHistory:removeItemByPath(Virtual.books[1].path)
    eq(Library.settings().history_cloud_set_aside, nil, "one removed: not kept aside")
    eq(#(Library.settings().history_cloud or {}), 11, "one removed: saved list follows")

    -- Athenaeum moving them (Library.booksMoved): not a sharp drop.
    fresh()
    local moves = {}
    for i, b in ipairs(Virtual.books) do moves[i] = { b.path, folder .. "/Moved " .. i .. ".epub" } end
    History.moved(moves)
    eq(Library.settings().history_cloud_set_aside, nil, "moved: not kept aside")

    -- Moved at once: a file to a cloud book's path, and a saved cloud entry.
    local c1, c2 = Virtual.books[1].path, Virtual.books[2].path
    local old_cloud = folder .. "/Old cloud.epub"
    ReadHistory.hist = {
        { time = 50, file = local_file, text = "Local.epub", dim = false, select_enabled = true },
        { time = 40, file = old_cloud, text = "Old cloud.epub", dim = false, select_enabled = false },
    }
    Library.save("history_cloud", { { file = old_cloud, time = 40, id = "g2" } })
    History.moved({ { local_file, c1 }, { old_cloud, c2 } })
    local saved = {}
    for _i, e in ipairs(Library.settings().history_cloud or {}) do saved[#saved + 1] = e.file .. "=" .. e.time end
    table.sort(saved)
    local want = { c1 .. "=50", c2 .. "=40" }
    table.sort(want)
    eq(table.concat(saved, "|"), table.concat(want, "|"), "moved together: both saved, once each")

    ReadHistory.hist = {}
    ReadHistory:_flush()
    Library.save("history_cloud", nil)
    Library.save("history_cloud_set_aside", nil)
    Virtual.setCatalog(nil, {})
    rmrf(folder)
end

-- Virtual entries ---------------------------------------------------------------------

do
    Virtual.setCatalog("/lib/", {
        { id = "x1", title = "One" }, { id = "x1", title = "One again" }, { id = "x2", title = "Two" },
        { title = "no id" },
    })
    eq(#Virtual.books, 2, "one entry per catalog book")
    eq(Virtual.folder, "/lib", "folder normalised")
    check(Virtual.isVirtual("/lib/Two.epub"), "virtual path: named like a download")

    -- The names the catalog gave (Library.nameBooks); two books with one
    -- name (shouldn't happen) still get an entry each.
    Virtual.setCatalog("/lib", {
        { id = "n1", title = "T", file_stem = "Ann - T", file_ext = "pdf" },
        { id = "n2", title = "U", file_stem = "Ann - T", file_ext = "pdf" },
    })
    eq(Virtual.by_id.n1.path, "/lib/Ann - T.pdf", "path from the stored name")
    eq(Virtual.by_id.n2.path, "/lib/U.pdf", "a clashing name: renamed (from its title), suffix kept")
    Virtual.setCatalog("/lib/", {
        { id = "x1", title = "One" }, { id = "x1", title = "One again" }, { id = "x2", title = "Two" },
        { title = "no id" },
    })

end

-- The details sheet: its summary is cut between characters, and names the formats --------

do
    local Details = require("athenaeum/zenos/details")
    local real_show, real_details, real_by_path = Details.show, Virtual.details, Virtual.by_path
    local sheet, full
    Details.show = function(o) sheet = o return {} end
    Virtual.by_path = { ["/l/s"] = { id = "s", path = "/l/s", title = "S" } }
    Virtual.details = function() return full end
    local function summary(text)
        full = { title = "S", summary = text }
        Virtual.showDetails("/l/s")
        return sheet.summary
    end
    local han = "\u{6F22}"
    eq(summary("Short  and\nplain."), "Short and plain.", "short: whole")
    eq(summary(han:rep(300)), han:rep(133) .. "…", "Chinese: kept, cut between characters")
    eq(summary("Title " .. han:rep(300)), "Title " .. han:rep(131) .. "…", "a title, then Chinese: both kept")
    for pad = 0, 4 do -- every place a four-byte character can be cut at
        local s = summary(("a"):rep(pad) .. ("\u{1F4DA}"):rep(200))
        eq(s, ("a"):rep(pad) .. ("\u{1F4DA}"):rep(math.floor((400 - pad) / 4)) .. "…", "four bytes, after " .. pad)
    end
    eq(summary(("word "):rep(100)), ("word "):rep(79) .. "word…", "English: ends after a word")
    eq(summary(("a"):rep(390) .. " " .. ("b"):rep(50)), ("a"):rep(390) .. "…", "not inside one")
    eq(summary(("a"):rep(400)), ("a"):rep(400), "exactly as long as allowed: whole")
    eq(summary(nil), nil, "no summary")

    full = { title = "S", formats = {} }
    for _i, t in ipairs({ "epub+zip", "kepub+zip", "pdf", "vnd.comicbook+zip", "vnd.comicbook-rar", "x-mobi8-ebook",
        "x-mobipocket-ebook" }) do
        table.insert(full.formats, { type = "application/" .. t, href = "/x" })
    end
    table.insert(full.formats, { type = "application/octet-stream", href = "/opds/download/7/fb2/" })
    table.insert(full.formats, { type = "application/octet-stream", href = "/x" })
    Virtual.showDetails("/l/s")
    eq(sheet.facts, "EPUB, KEPUB, PDF, CBZ, CBR, AZW3, MOBI, FB2", "formats by the names their files get")
    Details.show, Virtual.details, Virtual.by_path = real_show, real_details, real_by_path
end

-- The listing hook: only "Rebuilding library…" (ZenOS lists the books) ----------

do
    Virtual.setCatalog("/lib", { { id = "c1", title = "One" } })
    local real_rebuilding = Virtual.listingRebuilding
    local shown = 0
    Virtual.listingRebuilding = function() shown = shown + 1 end
    local fc = { name = "filemanager", path = "/lib" }
    local function orig(_self, _path, _collate, dirs, files)
        if dirs then table.insert(files, { path = "/lib/local.epub" }) end
        return true, "extra"
    end
    local files = {}
    local r = { n = select("#", Virtual._messageOnly(orig, fc, "/lib", {}, {}, files)),
        Virtual._messageOnly(orig, fc, "/lib", {}, {}, {}) }
    check(r.n == 2 and r[1] == true and r[2] == "extra" and #files == 1, "nothing added, every value returned")
    eq(shown, 2, "message shown for a listing of the library")
    Virtual._messageOnly(orig, fc, "/lib")
    Virtual._messageOnly(orig, fc, "/elsewhere", {})
    fc.path = "/"
    Virtual._messageOnly(orig, fc, "/lib", {})
    eq(shown, 2, "no message for a count, another folder, or a flat view from above")
    Virtual._messageOnly(orig, { name = "pathchooser" }, "/lib", {})
    eq(shown, 2, "no message for other file choosers")
    Virtual.listingRebuilding = real_rebuilding
    Virtual.setCatalog(nil, {})
end

-- Cloud books skip the opened (sidecar) and collection (realpath) checks ----------

do
    local Guard = require("athenaeum/support/guard")
    local BookList = require("ui/widget/booklist")
    local ReadCollection = require("readcollection")
    local real_opened, real_in = BookList.hasBookBeenOpened, ReadCollection.isFileInCollections
    local real_coll = ReadCollection.coll
    local asked = {}
    BookList.hasBookBeenOpened = function(file) asked[#asked + 1] = file return true end
    ReadCollection.isFileInCollections = function(_self, file) asked[#asked + 1] = file return true end
    Virtual.setCatalog("/lib/", { { id = "c1", title = "Cloud" } })
    local cloud = Virtual.books[1].path
    Virtual._installCloudShortcuts()
    asked = {} -- the collections check at install asks once
    check(Guard.ok("library"), "library on")
    eq(BookList.hasBookBeenOpened(cloud), false, "cloud book: never opened")
    eq(BookList.hasBookBeenOpened("/lib/local.epub"), true, "local file: asked as before")
    ReadCollection.coll = { favorites = { [cloud] = { file = cloud } }, other = {} }
    eq(ReadCollection:isFileInCollections(cloud, true), true, "cloud book in a collection")
    ReadCollection.coll = { favorites = {} }
    eq(ReadCollection:isFileInCollections(cloud, true), false, "cloud book in none")
    eq(ReadCollection:isFileInCollections("/lib/local.epub", true), true, "local file: asked as before")
    eq(#asked, 2, "only local files reach KOReader's checks")
    BookList.hasBookBeenOpened, ReadCollection.isFileInCollections = real_opened, real_in
    ReadCollection.coll = real_coll

    -- Collections as the shortcut expects on this KOReader (checked with
    -- KOReader's own functions, on a real file).
    eq(Virtual._checkCollections(ReadCollection, real_in), nil, "collections keyed by file path")
    check(next(ReadCollection.coll or {}) == nil or ReadCollection.coll["athenaeum-check"] == nil,
        "the check leaves the real collections alone")
    -- KOReader keeping them another way: the shortcut isn't installed.
    local real_add = ReadCollection.addItem
    ReadCollection.addItem = function(self, file, name) self.coll[name][#self.coll[name] + 1] = file end
    eq(Virtual._checkCollections(ReadCollection, real_in), "collections aren't tables keyed by file path",
        "changed shape noticed")
    local before = ReadCollection.isFileInCollections
    Virtual.collections_problem = nil
    Virtual._installCloudShortcuts()
    check(ReadCollection.isFileInCollections == before and Virtual.collections_problem ~= nil,
        "changed shape: KOReader's own check kept")
    check(Guard.ok("library"), "changed shape: library still on")
    ReadCollection.addItem = real_add
    eq(Virtual._checkCollections(ReadCollection, function() return false end),
        "isFileInCollections doesn't find a file added to a collection", "lookup change noticed")
    BookList.hasBookBeenOpened, ReadCollection.isFileInCollections = real_opened, real_in
    Virtual.collections_problem = nil
end

-- "Rebuilding library…" while the listing is rebuilt after a catalog change ---------------

do
    local UIManager = require("ui/uimanager")
    local FileManager = require("apps/filemanager/filemanager")
    local saved = { show = UIManager.show, close = UIManager.close,
        forceRePaint = UIManager.forceRePaint, nextTick = UIManager.nextTick }
    local shown, closed, ticks = {}, {}, {}
    UIManager.show = function(_self, w) table.insert(shown, w) end
    UIManager.close = function(_self, w) table.insert(closed, w) end
    UIManager.forceRePaint = function() end
    UIManager.nextTick = function(_self, fn) table.insert(ticks, fn) end
    local real_fm = FileManager.instance
    FileManager.instance = {}

    Virtual.setCatalog("/lib", { { id = "r1", title = "One" } })
    Virtual.listingRebuilding() -- whatever earlier tests changed
    shown, closed, ticks = {}, {}, {}
    Virtual.setCatalog("/lib", { { id = "r1", title = "One" } })
    check(not Virtual.listingRebuilding(), "same cloud books: no message")
    Virtual.setCatalog("/lib", { { id = "r1", title = "One" }, { id = "r2", title = "Two" } })
    check(Virtual.listingRebuilding(), "cloud books changed: message")
    eq(#shown, 1, "one message")
    eq(shown[1] and shown[1].text, "Rebuilding library…", "message text")
    eq(#closed, 0, "up while the listing is built")
    for _i, fn in ipairs(ticks) do fn() end
    check(closed[1] ~= nil and closed[1] == shown[1], "closed on the next tick, before the repaint")
    check(not Virtual.listingRebuilding(), "once per change")

    -- ZenOS's Home on top, or the file browser hidden behind it: the
    -- listing is rebuilt out of sight, with no message, and that counts.
    ZenOS.home_on_top = true
    Virtual.setCatalog("/lib", { { id = "r1", title = "One" } })
    check(not Virtual.listingRebuilding(), "Home on top: no message")
    check(not Virtual.listingRebuilding(), "the hidden rebuild counts as the rebuild")
    ZenOS.home_on_top = false
    Virtual.setCatalog("/lib", { { id = "r3", title = "Three" } })
    check(Virtual.listingRebuilding(), "Home not on top: message")
    eq(#shown, 2, "two messages in all")

    -- Loading from the catalog menu: its "Loading cloud books…" stays up
    -- through ZenOS's redraw (a task the load scheduled, so it runs before
    -- the close), with no second message drawn where the first just was.
    local Library = require("athenaeum/library")
    local real_load = Library.load
    shown, closed, ticks = {}, {}, {}
    Library.load = function()
        Virtual.setCatalog("/lib", { { id = "r4", title = "Four" } })
        UIManager:nextTick(function() Virtual.listingRebuilding() end) -- ZenOS's refreshPath
    end
    Library.loadShowingProgress()
    eq(#shown, 1, "progress: one message")
    eq(shown[1] and shown[1].text, "Loading cloud books…", "progress: the loading message")
    eq(#closed, 0, "progress: up after the load")
    for _i, fn in ipairs(ticks) do fn() end
    eq(#shown, 1, "progress: no rebuilding message over it")
    check(closed[1] == shown[1], "progress: closed after the redraw's task")
    check(not Virtual.progress_shown, "progress: flag cleared")
    check(not Virtual.listingRebuilding(), "progress: counts as the rebuild")
    -- A failed load closes it at once.
    shown, closed, ticks = {}, {}, {}
    Library.load = function() error("boom") end
    check(not pcall(Library.loadShowingProgress), "progress: error passed on")
    check(closed[1] == shown[1] and #ticks == 0, "progress: closed at once on error")
    check(not Virtual.progress_shown, "progress: flag cleared on error")
    Library.load = real_load

    FileManager.instance = real_fm
    for k, fn in pairs(saved) do UIManager[k] = fn end
    Virtual.setCatalog(nil, {})
end

-- ZenOS book sources -----------------------------------------------------------------------

do
    local ZenSource = require("athenaeum/zenos/zenos_source")
    local db = { getGroupedByTags = function() return {} end }
    local orig_tags = db.getGroupedByTags
    package.loaded["common/db_bookinfo"] = db
    Virtual.setCatalog("/lib", {
        { id = "c1", title = "Cloud One", authors = { "Ann", "Bo" }, series = "Saga", series_index = "2",
          tags = { "x" }, language = "en", added = 1700000000, size = 4321 },
    })
    local fmu = require("apps/filemanager/filemanagerutil")
    local real_openFile = fmu.openFile
    check(ZenSource.install(Virtual), "registers with ZenOS")
    local source = ZenOS.sources.athenaeum
    check(source ~= nil, "source registered as athenaeum")
    eq(ZenOS.integrated, 1, "ZenOS's metadata integration installed")
    check(ZenSource.install(Virtual) and ZenOS.integrated == 1, "registers once")

    check(source.library == true, "a library source: ZenOS may list its books in folders")
    local books = source.books()
    eq(#books, 1, "cloud books listed")
    eq(books[1].file, "/lib/Ann, Bo - Cloud One.epub", "book path")
    local info = books[1].info
    eq(info.authors, "Ann\nBo", "authors joined as in bookinfo")
    eq(info.series_index, 2, "series number")
    eq(info.keywords, "x", "tags as keywords")
    eq(info.language, "en", "language")
    local attr = books[1].attr
    check(attr and attr.mode == "file" and attr.size == 4321 and attr.modification == 1700000000,
        "attr: size and date added, for ZenOS's flat view sorts")
    check(source.books() == books, "books cached while the catalog is unchanged")

    check(source.owns("/lib/Ann, Bo - Cloud One.epub") and not source.owns("/lib/a.epub"), "owns cloud books only")

    -- Covers: cloud books are never extracted by CoverBrowser; their
    -- covers are downloaded, and it waits while they are.
    check(source.fetchCovers == nil, "covers aren't ZenOS's to ask for")
    do
        local bim = package.loaded["bookinfomanager"]
        local stub = {}
        stub.extractInBackground = function(self, files) self.extracted = files return "started" end
        stub.isExtractingInBackground = function() return false end
        package.loaded["bookinfomanager"] = stub
        local real_request, real_busy = Virtual.requestCovers, Virtual.coversBusy
        local requested, busy
        Virtual.requestCovers = function(list) requested = list return true end
        Virtual.coversBusy = function() return busy end
        check(Virtual._installBookInfo(), "extraction hooks installed")
        eq(stub:extractInBackground({ { filepath = "/lib/Ann, Bo - Cloud One.epub" }, "/lib/a.epub" }),
            "started", "other paths still extracted")
        check(requested and #requested == 1 and requested[1].path == "/lib/Ann, Bo - Cloud One.epub",
            "the cloud book's cover requested")
        check(#stub.extracted == 1 and stub.extracted[1] == "/lib/a.epub", "only the other path extracted")
        stub.extracted = nil
        check(stub:extractInBackground({ "/lib/Ann, Bo - Cloud One.epub" }) == true and stub.extracted == nil,
            "only cloud books: success, nothing extracted")
        busy = true
        check(stub:isExtractingInBackground(), "CoverBrowser waits while covers download")
        busy = false
        check(not stub:isExtractingInBackground(), "and not after")
        -- Can't download now: shown without a cover for now, ZenOS told.
        Virtual.requestCovers = function() return false end
        ZenOS.changes = {}
        stub:extractInBackground({ "/lib/Ann, Bo - Cloud One.epub" })
        check(Virtual.by_path["/lib/Ann, Bo - Cloud One.epub"].cover_retry_at ~= nil
            and #ZenOS.changes == 1, "offline: retried later, ZenOS told")
        Virtual.by_path["/lib/Ann, Bo - Cloud One.epub"].cover_retry_at = nil

        -- The hook failing: only covers turn off, and CoverBrowser still
        -- never gets a cloud book (it would save it as unreadable).
        local Guard = require("athenaeum/support/guard")
        local real_can = Virtual.canFetchCovers
        Virtual.canFetchCovers = function() return true end
        local cloud = Virtual.by_path["/lib/Ann, Bo - Cloud One.epub"]
        local real_cover, real_href = cloud.cover, cloud.cover_href
        cloud.cover, cloud.cover_href = nil, "/opds/cover/9"
        eq(Virtual.coverState(cloud), "pending", "covers on: pending")
        Virtual.requestCovers = function() error("cover bug") end
        stub.extracted = nil
        eq(stub:extractInBackground({ "/lib/Ann, Bo - Cloud One.epub", "/lib/a.epub" }), "started",
            "cover hook fails: the other path still extracted")
        check(not Guard.ok("covers") and Guard.ok("library"), "cover hook fails: only covers turn off")
        check(#stub.extracted == 1 and stub.extracted[1] == "/lib/a.epub", "the cloud book kept from CoverBrowser")
        stub.extracted = nil
        check(stub:extractInBackground({ { filepath = "/lib/Ann, Bo - Cloud One.epub" } }) == true
            and stub.extracted == nil, "covers off: cloud books alone, nothing extracted")
        eq(Virtual.coverState(cloud), "none", "covers off: no longer pending, so not asked for")
        busy = true
        check(not stub:isExtractingInBackground(), "covers off: CoverBrowser doesn't wait for downloads")
        busy = false
        Guard.failed.covers = nil
        cloud.cover, cloud.cover_href = real_cover, real_href
        Virtual.canFetchCovers = real_can
        Virtual.requestCovers, Virtual.coversBusy = real_request, real_busy
        package.loaded["bookinfomanager"] = bim
    end

    -- Cover badges: the icon of the badge the book gets (ZenOS paints it).
    local Badge = require("athenaeum/zenos/badge")
    local real_is_cloud = Badge.isCloud
    Badge.isCloud = function(path) return path == "/lib/Ann, Bo - Cloud One.epub" end
    local given = source.badge("/lib/Ann, Bo - Cloud One.epub")
    check(type(given) == "table" and given.icon == Badge.icon("cloud"), "cloud book: cloud badge")
    eq(given.name, "cloud", "cloud badge: named by its kind for icon packs")
    eq(source.badge("/lib/a.epub"), nil, "other books: no badge")
    Badge.cloud_enabled = false
    eq(source.badge("/lib/Ann, Bo - Cloud One.epub"), nil, "badge setting off: no badge")
    Badge.cloud_enabled = true
    Badge.isCloud = real_is_cloud
    local repaints = 0
    package.loaded["common/book_sources"].statusChanged = function() repaints = repaints + 1 end
    ZenSource.badgesChanged()
    eq(repaints, 1, "badge settings changed: ZenOS repaints")
    package.loaded["common/book_sources"].statusChanged = nil
    local shown, shown_opts
    local real_show = Virtual.showDetails
    Virtual.showDetails = function(path, opts) shown, shown_opts = path, opts end
    check(source.open("/lib/Ann, Bo - Cloud One.epub") == true and shown == "/lib/Ann, Bo - Cloud One.epub", "open shows details")
    shown = nil
    check(not source.open("/lib/a.epub") and shown == nil, "other books not handled")
    check(source.showContextMenu(nil, { path = "/lib/Ann, Bo - Cloud One.epub" }) == true, "long-press shows details")
    check(shown_opts == nil, "long-press elsewhere: no history row")
    check(source.showContextMenu(nil, { path = "/lib/Ann, Bo - Cloud One.epub", _zen_is_history = true,
        _zen_history_path = "/lib/Ann, Bo - Cloud One.epub" }) == true and type(shown_opts) == "table"
        and type(shown_opts.extra_rows) == "function", "long-press on Home's Recently read: history row")
    local history_rows = shown_opts and shown_opts.extra_rows(function() end) or {}
    check(history_rows[1] and history_rows[1][1].text:find("Remove from history", 1, true),
        "Recently read: Remove from history")

    -- An error in the details sheet, or in the statuses: only that is lost.
    do
        local Guard = require("athenaeum/support/guard")
        local UIManager = require("ui/uimanager")
        local ui_show, saved = UIManager.show, { Guard.failed, Guard.notified, ZenSource.state }
        local messages = {}
        UIManager.show = function(_self, w) table.insert(messages, w.text or "") end
        Guard.failed, Guard.notified = {}, true
        local cloud = "/lib/Ann, Bo - Cloud One.epub"
        Virtual.showDetails = function() error("sheet bug") end
        check(source.open(cloud) == true, "details fail on opening: still handled, ZenOS doesn't open the file")
        check(source.showContextMenu(nil, { path = cloud }) == true, "and on a long-press")
        eq(#messages, 2, "a message each time")
        check(messages[1]:find("couldn't show", 1, true), "saying so")
        check(Guard.ok("library") and Guard.ok("open") and Guard.ok("zenos"), "nothing turned off")
        check(Guard.statusText():find("sheet bug", 1, true), "in Status: " .. Guard.statusText())
        check(source.owns(cloud) and #source.books() == 1, "the cloud books stay")
        Virtual.showDetails = function(path) shown = path end
        shown = nil
        check(source.open(cloud) and shown == cloud, "tried again the next time")

        local told = 0
        package.loaded["common/book_sources"].statusChanged = function() told = told + 1 end
        ZenSource.state = function() error("status bug") end
        eq(source.status(cloud), nil, "a status that fails: none")
        check(not Guard.ok("status") and Guard.ok("library") and Guard.ok("zenos"), "only statuses turn off")
        eq(told, 1, "ZenOS reads them again")
        check(source.owns(cloud) and #source.books() == 1, "the cloud books stay")
        package.loaded["common/book_sources"].statusChanged = nil
        UIManager.show, Guard.failed, Guard.notified, ZenSource.state = ui_show, saved[1], saved[2], saved[3]
    end

    Virtual.showDetails = real_show
    -- ZenOS asks the source wherever a book is opened or long-pressed:
    -- Athenaeum doesn't hook either itself.
    check(fmu.openFile == real_openFile, "openFile not hooked")

    local bi = source.bookInfo("/lib/Ann, Bo - Cloud One.epub", false)
    check(bi and bi.title == "Cloud One" and bi.cover_fetched == "Y", "bookInfo for a cloud book")
    check(source.bookInfo("/lib/a.epub", false) == nil, "bookInfo: nil for other books")

    local key = source.listingKey("/lib")
    check(type(key) == "string" and key ~= "", "listing key for the library folder")
    eq(source.listingKey("/lib/"), key, "trailing slash")
    eq(source.listingKey("/"), key, "parent folders count the books")
    check(source.listingKey("/libx") == nil and source.listingKey("/lib/sub") == nil, "no key for other folders")

    -- Reading status and rating from other devices (Concordance), as the
    -- library gives them (ZenSource.state, tested with Concordance below).
    local real_state = ZenSource.state
    ZenSource.state = function(path)
        return path == "/lib/Ann, Bo - Cloud One.epub" and { status = "complete", rating = 4, finished_at = 1700000000 } or nil
    end
    local st = source.status("/lib/Ann, Bo - Cloud One.epub")
    eq(st.status .. " " .. st.rating, "complete 4", "status and rating of a cloud book")
    eq(st.finished_at, 1700000000, "when it was finished")
    eq(source.status("/lib/a.epub"), nil, "nothing known: nothing given")
    -- Books read elsewhere waiting to go into the history (Concordance).
    local real_history = ZenSource.history
    ZenSource.history = function() return { { file = "/lib/Ann, Bo - Cloud One.epub", time = 1700000000 } } end
    local waiting = source.history()
    eq(#waiting .. " " .. waiting[1].file .. " " .. waiting[1].time, "1 /lib/Ann, Bo - Cloud One.epub 1700000000",
        "history: the books waiting")
    ZenSource.history = function() return nil end
    eq(#source.history(), 0, "history: none known, an empty list")
    ZenSource.history = real_history
    ZenSource.state = function() return nil end
    eq(source.status("/lib/Ann, Bo - Cloud One.epub"), nil, "no state: no status")
    ZenSource.state = real_state
    ZenOS.changes = {}
    local status_changes = 0
    package.loaded["common/book_sources"].statusChanged = function() status_changes = status_changes + 1 end
    local cached_books = source.books()
    ZenSource.statesChanged()
    eq(status_changes, 1, "new states: ZenOS reads the statuses again")
    eq(#ZenOS.changes, 0, "groupings kept")
    check(source.books() == cached_books, "cloud books list kept")
    package.loaded["common/book_sources"].statusChanged = nil

    ZenOS.changes = {}
    Virtual.setCatalog("/lib", { { id = "c2", title = "Cloud Two" } })
    check(source.listingKey("/lib") ~= key, "key changes with the catalog")
    local paths = ZenOS.changes[#ZenOS.changes]
    check(type(paths) == "table" and table.concat(paths, " ") == "/lib/Ann, Bo - Cloud One.epub /lib/Cloud Two.epub",
        "ZenOS told of old and new books")
    eq(source.books()[1].file, "/lib/Cloud Two.epub", "books rebuilt after a catalog change")
    local key2 = source.listingKey("/lib")
    ZenOS.changes = {}
    Virtual.setCatalog("/lib", { { id = "c2", title = "Cloud Two" } })
    eq(source.listingKey("/lib"), key2, "same catalog, same key (stable across restarts)")
    eq(#ZenOS.changes, 0, "same catalog: ZenOS not told (nothing to redraw)")
    Virtual.setCatalog("/lib", { { id = "c2", title = "Cloud Two", language = "fr" },
        { id = "c3", title = "Cloud Three" } })
    paths = ZenOS.changes[#ZenOS.changes]
    check(#ZenOS.changes == 1 and type(paths) == "table"
        and table.concat(paths, " ") == "/lib/Cloud Two.epub /lib/Cloud Three.epub",
        "ZenOS told of a book whose metadata changed (not in the signature) and a new one")
    -- A stored row's lists are split when first read (tags when the book
    -- is drawn): that isn't a change.
    local row_mt = { __index = function(book, key)
        if key == "tags" then
            local list = { rawget(book, "_tags") }
            rawset(book, key, list)
            return list
        end
    end }
    local function rows()
        return { setmetatable({ id = "c2", title = "Cloud Two", _tags = "Fantasy" }, row_mt) }
    end
    Virtual.setCatalog("/lib", rows())
    local _tags = Virtual.books[1].tags
    ZenOS.changes = {}
    Virtual.setCatalog("/lib", rows())
    eq(#ZenOS.changes, 0, "tags read on the old row: no change")
    Virtual.setCatalog("/lib", { { id = "c2", title = "Cloud Two" } })

    -- The catalog's rows: ZenOS's key and list are made without splitting
    -- their lists, and are as they'd be from the lists.
    do
        local path = TMP .. "/db/listtext.sqlite3"
        os.remove(path)
        local list = {
            { uuid = "l1", title = "Many", authors = { "Ann", "Bo" }, tags = { "x", "y" }, languages = { "en" } },
            { uuid = "l2", title = "None" },
        }
        local store = Store.open(path, false)
        store:upsertBooks(list, 1)
        local stored = store:listing()
        store:close()
        table.sort(stored, function(a, b) return a.id < b.id end)
        for i, b in ipairs(stored) do b.file_stem, b.file_ext = "F" .. i, "epub" end
        Virtual.setCatalog("/lib", stored)
        local row_key = source.listingKey("/lib")
        local infos = source.books()
        check(rawget(stored[1], "authors") == nil and rawget(stored[1], "tags") == nil, "rows' lists not split")
        eq(infos[1].info.authors, "Ann\nBo", "row: authors")
        eq(infos[1].info.keywords, "x\ny", "row: tags")
        check(infos[2].info.authors == nil and infos[2].info.keywords == nil, "row: no authors or tags")
        Virtual.setCatalog("/lib", {
            { id = "l1", title = "Many", authors = { "Ann", "Bo" }, file_stem = "F1", file_ext = "epub" },
            { id = "l2", title = "None", authors = {}, file_stem = "F2", file_ext = "epub" },
        })
        eq(source.listingKey("/lib"), row_key, "the same key from lists as from rows")
        eq(source.listingKey("/lib") ~= nil and Virtual.catalog_sig, require("ffi/sha2").md5(
            "/lib\nl1\tF1.epub\tMany\tAnn\31Bo\t\t\nl2\tF2.epub\tNone\t\t\t"),
            "the key is made as in earlier versions (no rebuild after an update)")
        os.remove(path)
        Virtual.setCatalog("/lib", { { id = "c2", title = "Cloud Two" } })
    end

    -- Covers arriving: ZenOS drops its cached covers.
    ZenOS.changes = {}
    Covers.on_arrived({ Virtual.books[1] })
    check(ZenOS.changes[1] and ZenOS.changes[1][1] == "/lib/Cloud Two.epub", "cover arrival reported")

    -- ZenOS waits for every book it asked covers for: books queued behind a
    -- batch whose download can't start are reported too, retried soon.
    do
        local ffiutil = require("ffi/util")
        local UIManager = require("ui/uimanager")
        local real = { ffiutil.isSubProcessDone, ffiutil.readAllFromFD, ffiutil.runInSubProcess,
            UIManager.scheduleIn, Covers.on_arrived, Covers.config, Virtual.covers_dir }
        ffiutil.isSubProcessDone = function() return true end
        ffiutil.readAllFromFD = function()
            return require("dump")({ results = { a = { file = "a/a.webp", w = 10, h = 15 } } })
        end
        ffiutil.runInSubProcess = function() return nil, "no fork" end
        UIManager.scheduleIn = function() end
        Covers.config, Virtual.covers_dir = { dir = "/covers" }, "/covers"
        local done = { id = "a", path = "/lib/A.epub", cover = false } -- a decode failure, forgotten
        local queued = { id = "b", path = "/lib/B.epub" }
        local reported
        Covers.on_arrived = function(books) reported = books end
        Covers.job = { pid = 1, fd = 1, books = { done }, started = require("athenaeum/support/timing").start() }
        Covers.pending, Covers.pending_count = { b = queued }, 1
        Covers.poll()
        check(reported and #reported == 2 and reported[1] == done and reported[2] == queued,
            "unstarted batch reported with the finished one")
        check(Virtual.coverPath(done) == "/covers/a/a.webp" and queued.cover_retry_at ~= nil and not Covers.busy(),
            "finished cover kept, queued one retried soon, not busy")
        ffiutil.isSubProcessDone, ffiutil.readAllFromFD, ffiutil.runInSubProcess = real[1], real[2], real[3]
        UIManager.scheduleIn, Covers.on_arrived, Covers.config, Virtual.covers_dir = real[4], real[5], real[6], real[7]
        Covers.pending, Covers.pending_count = {}, 0
    end

    -- A book asked for again while its download runs isn't queued again:
    -- ZenOS repeats a page's request until its covers arrive.
    do
        local real_config, real_canFetch = Covers.config, Covers.canFetch
        Covers.canFetch = function() return true end
        local running = { id = "r", cover_href = "/cover/r" }
        local other = { id = "o", cover_href = "/cover/o" }
        Covers.job = { pid = 1, fd = 1, books = { running }, ids = { r = true } }
        Covers.pending, Covers.pending_count = {}, 0
        check(Covers.request({ running, other }) == true, "asked while busy: will be fetched")
        check(Covers.pending.r == nil and Covers.pending.o == other and Covers.pending_count == 1,
            "only the book not being downloaded is queued")
        Covers.request({ running, other })
        eq(Covers.pending_count, 1, "asked again: still queued once")
        Covers.job, Covers.pending, Covers.pending_count = nil, {}, 0
        Covers.config, Covers.canFetch = real_config, real_canFetch
    end

    -- The catalog reloaded during a job (a folder check, a sync): the new
    -- tables get the results, so the covers aren't downloaded again.
    do
        local ffiutil = require("ffi/util")
        local UIManager = require("ui/uimanager")
        local real = { ffiutil.isSubProcessDone, ffiutil.readAllFromFD, ffiutil.runInSubProcess,
            UIManager.scheduleIn, Covers.on_arrived, Covers.current }
        ffiutil.isSubProcessDone = function() return true end
        ffiutil.readAllFromFD = function()
            return require("dump")({ results = { a = { file = "a/a.webp", w = 10, h = 15 } } })
        end
        local started
        ffiutil.runInSubProcess = function() started = true; return nil, "no fork" end
        UIManager.scheduleIn = function() end
        local old_a, new_a = { id = "a", path = "/lib/A.epub" }, { id = "a", path = "/lib/A.epub" }
        local old_b = { id = "b", path = "/lib/B.epub" }
        local new_b = { id = "b", path = "/lib/B.epub", cover_file = "b/b.webp" } -- saved before the reload
        local live = { a = new_a, b = new_b }
        Covers.current = function(book) return live[book.id] end
        local reported
        Covers.on_arrived = function(books) reported = books end
        Covers.job = { pid = 1, fd = 1, books = { old_a }, ids = { a = true },
            started = require("athenaeum/support/timing").start() }
        Covers.pending, Covers.pending_count = { b = old_b }, 1
        Covers.poll()
        check(new_a.cover_file == "a/a.webp" and old_a.cover_file == "a/a.webp", "result on the reloaded table too")
        check(reported and #reported == 1 and reported[1] == new_a, "the reloaded table reported")
        check(not started, "a queued book whose reloaded table has its cover isn't downloaded")
        ffiutil.isSubProcessDone, ffiutil.readAllFromFD, ffiutil.runInSubProcess = real[1], real[2], real[3]
        UIManager.scheduleIn, Covers.on_arrived, Covers.current = real[4], real[5], real[6]
        Covers.pending, Covers.pending_count = {}, 0
    end

    -- ZenOS's tag groups are left alone.
    check(db.getGroupedByTags == orig_tags, "tags not hooked")

    check(ZenSource.moved == nil, "ZenOS's moved() isn't used")

    package.loaded["common/db_bookinfo"] = nil
    Virtual.setCatalog(nil, {})
end
