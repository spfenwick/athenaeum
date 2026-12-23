--[[
Tests for athenaeum/support/: timings, the guard, settings.
Run by test_athenaeum.lua, which passes its shared helpers (T).
]]

local T = ...
local REPO, TMP, ZenOS, lfs, Store = T.REPO, T.TMP, T.ZenOS, T.lfs, T.Store
local Virtual, Covers, check, eq, ORIGIN, Server = T.Virtual, T.Covers, T.check, T.eq, T.ORIGIN, T.Server
local makeBooks, newSync = T.makeBooks, T.newSync

-- Timings ------------------------------------------------------------------------------

do
    local Timing = require("athenaeum/support/timing")
    Timing.reset()
    check(Timing.text():find("No timings yet", 1, true), "empty timings")
    Timing.record("catalog: load", 120, "2154 books")
    Timing.record("catalog: load", 80)
    Timing.record("sync (full): network", 30500, "157 requests")
    local st = Timing.stats["catalog: load"]
    eq(st.count, 2, "timing count")
    eq(st.total, 200, "timing total")
    eq(st.max, 120, "timing max")
    eq(st.last, 80, "timing last")
    local text = Timing.text()
    check(text:find("CATALOG", 1, true) and text:find("SYNC (FULL)", 1, true), "grouped by step")
    check(text:find("load: 80.0 ms  (avg 100 ms, max 120 ms, 2×)", 1, true), "summary line: " .. text)
    check(text:find("network: 30.5 s", 1, true), "seconds for long steps")
    Timing.recordAll({ total = { ms = 5, note = "x" }, bad = "no" }, "covers (all): ")
    check(Timing.stats["covers (all): total"] and not Timing.stats["covers (all): bad"], "recordAll")
    local t0 = Timing.start()
    check(Timing.since(t0) >= 0, "clock runs forward")
    Timing.reset()

    -- Sync and cover results carry their timings.
    local store = Store.open(TMP .. "/db/timing.sqlite3", false)
    local server = Server.new(makeBooks(4), 2)
    local r = newSync(store, server):full()
    local t = r.timing
    check(t and t.total and t.network and t.parsing and t.database and t["books list"] and t.series,
        "full sync timings")
    check(t.total.note:find("requests", 1, true), "requests in the note")
    check(t.network.ms >= 0 and t.total.ms >= t.network.ms, "network time within the total")
    local q = newSync(store, server):quick()
    check(q.timing and q.timing.total, "quick sync timings")
    local png = io.open(TMP .. "/sample.png", "rb"):read("*a")
    local cr = Covers.download(function() return png end, ORIGIN .. "/", store, TMP .. "/covers",
        store:missingCovers(2, 0))
    check(cr.timing and cr.timing.network and cr.timing["reading images"] and cr.timing.saving,
        "cover download timings")
    check(cr.timing.total.note:find("2 covers", 1, true), "cover count in the note")
    store:close()
end

-- Guard -------------------------------------------------------------------------------------

do
    local Guard = require("athenaeum/support/guard")
    local function reset()
        Guard.failed, Guard.unavailable, Guard.on_failure, Guard.notified = {}, {}, {}, false
    end
    reset()

    -- A working hook, keeping nils in its results.
    local target = { f = function(_self, a) return nil, a, nil end }
    Guard.hook("search", target, "f", function(orig, self, a) return orig(self, a .. "!") end)
    local r1, r2, r3 = target:f("x")
    check(r1 == nil and r2 == "x!" and r3 == nil, "hook result kept")
    check(select("#", target:f("x")) == 3, "hook keeps every return value")

    -- The plugin's code fails: the original runs, the feature turns off once.
    local turned_off = 0
    Guard.on_failure.search = function() turned_off = turned_off + 1 end
    local calls = 0
    local t2 = { f = function(_self, a) calls = calls + 1; return "orig " .. a end }
    Guard.hook("search", t2, "f", function(_orig, _self, _a) error("plugin bug") end)
    eq(t2:f("a"), "orig a", "original used after a plugin error")
    check(Guard.failed.search ~= nil and Guard.failed.search:find("plugin bug", 1, true), "error recorded")
    check(not Guard.ok("search"), "feature off")
    eq(turned_off, 1, "turned off once")
    eq(t2:f("b"), "orig b", "later calls go straight to the original")
    eq(calls, 2, "original not called twice for one call afterwards")
    check(Guard.ok("badge"), "other features unaffected")

    -- The plugin's code fails after the original ran: the original isn't
    -- run again (a delete, or opening a book, would happen twice).
    reset()
    local ran = 0
    local t5 = { f = function(_self, a) ran = ran + 1; return nil, "done " .. a end }
    Guard.hook("search", t5, "f", function(orig, self, a) orig(self, a); error("late plugin bug") end)
    local l1, l2 = t5:f("a")
    check(l1 == nil and l2 == "done a", "original's results kept after a late plugin error")
    eq(ran, 1, "original run once")
    check(not Guard.ok("search"), "feature off after a late plugin error")

    -- The original fails: its error passes through, nothing turns off.
    reset()
    local t3 = { f = function() error("koreader bug") end }
    Guard.hook("badge", t3, "f", function(orig, self) return orig(self) end)
    local ok3, err3 = pcall(t3.f, t3)
    check(not ok3 and tostring(err3):find("koreader bug", 1, true), "original's error passed through")
    check(Guard.ok("badge"), "not blamed on the plugin")

    -- Missing function: reported, nothing hooked.
    reset()
    check(Guard.hook("badge", {}, "nope", function() end) == nil, "nothing to hook")
    check(Guard.unavailable.badge ~= nil, "missing function reported")

    -- Library failure turns everything off; setCatalog then shows nothing.
    reset()
    local t4 = { f = function() return 1 end }
    Guard.hook("library", t4, "f", function() error("boom") end)
    t4:f()
    check(not Guard.ok("library") and not Guard.ok("search") and not Guard.ok("badge")
        and not Guard.ok("listing"), "library failure turns off search, badge and listing too")
    Virtual.setCatalog("/lib", { { id = "a", title = "A" } })
    eq(#Virtual.books, 0, "no cloud books once the library is off")

    -- A listing extra failing (the "Rebuilding library…" message, the
    -- shortcuts) leaves the library on.
    reset()
    local t6 = { f = function() return 1 end }
    Guard.hook("listing", t6, "f", function() error("message bug") end)
    eq(t6:f(), 1, "listing extra fails: KOReader's original runs")
    check(not Guard.ok("listing") and Guard.ok("library"), "only the listing extras turn off")
    -- A fallback runs instead of the original while the feature is off.
    reset()
    local t7 = { f = function(_self, list) return "orig:" .. table.concat(list, ",") end }
    local function keepOut(orig, self, list)
        local out = {}
        for _i, v in ipairs(list) do if v ~= "secret" then out[#out + 1] = v end end
        return orig(self, out)
    end
    Guard.hook("covers", t7, "f", function() error("cover bug") end, "f", keepOut)
    eq(t7:f({ "a", "secret" }), "orig:a", "plugin fails: the fallback runs, not the original")
    eq(t7:f({ "secret", "b" }), "orig:b", "feature off: the fallback still runs")
    check(Guard.ok("library"), "covers failing leaves the library on")
    reset()
    local t8 = { f = function() return "orig" end }
    Guard.hook("covers", t8, "f", function() error("cover bug") end, "f", function() error("fallback bug") end)
    eq(t8:f(), "orig", "fallback fails too: the original runs")
    -- So do opening and delete handling.
    for _i, feature in ipairs({ "open", "delete" }) do
        reset()
        local t = { f = function() return "orig" end }
        Guard.hook(feature, t, "f", function() error(feature .. " bug") end)
        eq(t:f(), "orig", feature .. " fails: KOReader's original runs")
        check(not Guard.ok(feature) and Guard.ok("library"), feature .. " fails: the library stays")
    end

    -- Background tasks: errors reported, tasks keep running.
    reset()
    eq(Guard.call("jobs", function(a, b) return a + b end, 2, 3), 5, "protected call result")
    eq(Guard.call("jobs", function() error("job bug") end), nil, "protected call error")
    check(Guard.failed.jobs ~= nil, "job error recorded")
    eq(Guard.call("jobs", function() return "again" end), "again", "jobs still run after an error")
    check(Guard.ok("library"), "a job error doesn't turn the library off")
    check(Guard.statusText():find("jobs error", 1, true), "job error in status")

    -- Menu and button callbacks, nested.
    reset()
    local ran = {}
    local menu = Guard.wrapCallbacks({ {
        text = "top",
        sub_item_table_func = function()
            return { { text = "inner", callback = function() ran.inner = true; error("menu bug") end } }
        end,
    }, { text = "plain", callback = function() ran.plain = true end } })
    menu[2].callback()
    local sub = menu[1].sub_item_table_func()
    local okm = pcall(sub[1].callback)
    check(ran.plain and ran.inner and okm, "menu callbacks run, errors contained")
    local rows = Guard.wrapCallbacks({ { { text = "b", callback = function() error("button bug") end } } })
    check(pcall(rows[1][1].callback), "button callback errors contained")

    -- Startup check against this KOReader.
    reset()
    check(Guard.check(), "startup check passes: " .. Guard.statusText())
    eq(Guard.statusText(), "", "no problems on this KOReader")
    -- The settings guard changed: the library doesn't start.
    local DocSettings = require("docsettings")
    local real_flush = DocSettings.flush
    DocSettings.flush = function() end
    check(not Guard.check(), "startup check notices a changed function")
    check(Guard.statusText():find("flush takes 0 parameters, expected 1", 1, true),
        "problem described: " .. Guard.statusText())
    DocSettings.flush = real_flush
    -- Opening changed: the library starts, opening outside ZenOS doesn't.
    local ReaderUI = require("apps/reader/readerui")
    local real = ReaderUI.showReader
    ReaderUI.showReader = function(_self) end
    check(Guard.check(), "a changed showReader doesn't stop the library")
    check(Guard.unavailable.open ~= nil and Guard.statusText():find("open not started", 1, true),
        "opening reported as not started: " .. Guard.statusText())
    ReaderUI.showReader = real
    -- CoverBrowser's extraction changed: the library starts, cover
    -- downloads on request don't.
    local real_bim = package.loaded["bookinfomanager"]
    package.loaded["bookinfomanager"] = {
        getBookInfo = function(_self, _path, _get_cover) return { cover_fetched = "Y" } end,
        isCachedCoverInvalid = function(_info, _specs) return false end,
        extractInBackground = function(_self) end, -- lost its files parameter
        isExtractingInBackground = function(_self) return false end,
    }
    check(Guard.check(), "a changed extractInBackground doesn't stop the library: " .. Guard.statusText())
    check(Guard.unavailable.covers ~= nil and Guard.statusText():find("covers not started", 1, true),
        "covers reported as not started: " .. Guard.statusText())
    package.loaded["bookinfomanager"] = real_bim
    -- No subprocesses: the library starts, syncs and downloads don't.
    local ffiutil = require("ffi/util")
    local real_sub = ffiutil.runInSubProcess
    ffiutil.runInSubProcess = nil
    check(Guard.check(), "no runInSubProcess doesn't stop the library")
    check(not Guard.ok("sync") and Guard.statusText():find("sync not started", 1, true),
        "sync reported as not started: " .. Guard.statusText())
    local Library = require("athenaeum/library")
    local real_server_fn = Library.server
    Library.server = function() return { url = "http://sync.invalid/opds", username = "u" } end
    eq(Library.sync("quick", true), false, "sync off: no sync started")
    eq(Library.download("x"), false, "sync off: no download started")
    eq(require("athenaeum/catalog/covers").canFetch(), false, "sync off: no cover downloads")
    Library.server = real_server_fn
    ffiutil.runInSubProcess = real_sub
    local zen = package.loaded["common/book_sources"]
    local real_bwf = zen.booksWithoutFile
    zen.booksWithoutFile = nil
    check(not Guard.check() and Guard.statusText():find("booksWithoutFile is missing", 1, true),
        "needs a ZenOS that lists the cloud books: " .. Guard.statusText())
    zen.booksWithoutFile = real_bwf
    local real_lib = zen.isLibraryBook
    zen.isLibraryBook = nil
    check(not Guard.check() and Guard.statusText():find("isLibraryBook is missing", 1, true),
        "needs a ZenOS that reads the library flag: " .. Guard.statusText())
    zen.isLibraryBook = real_lib
    local real_search = zen.searchResults
    zen.searchResults = nil
    check(Guard.check(), "a ZenOS without cloud books in search doesn't stop the library")
    check(Guard.unavailable.search ~= nil and not Guard.ok("search"), "search reported as not started")
    zen.searchResults = real_search
    local BookList = require("ui/widget/booklist")
    local real_opened = BookList.hasBookBeenOpened
    BookList.hasBookBeenOpened = nil
    check(Guard.check(), "a KOReader without hasBookBeenOpened doesn't stop the library")
    check(Guard.unavailable.listing ~= nil and Guard.statusText():find("listing not started", 1, true),
        "listing extras reported as not started: " .. Guard.statusText())
    BookList.hasBookBeenOpened = real_opened
    local zen = package.loaded["common/book_sources"]
    local zen_root = package.loaded["common/plugin_root"]
    package.loaded["common/book_sources"] = nil
    package.loaded["common/plugin_root"] = nil
    local real_path = package.path
    package.path = REPO .. "/athenaeum.koplugin/?.lua"
    check(not Guard.check() and Guard.zenos_missing, "no ZenOS: library not started")
    check(Guard.statusText():find("needs ZenOS", 1, true), "missing ZenOS described: " .. Guard.statusText())
    package.path = real_path
    package.loaded["common/book_sources"] = zen
    package.loaded["common/plugin_root"] = zen_root
    check(Guard.check() and not Guard.zenos_missing, "ZenOS back")
    for _i, version in ipairs({ "4.5.0", "v4.5.0", "4.5.0-beta1", "4.5.1", "4.10.0", "5.0.0" }) do
        ZenOS.setVersion(version)
        check(Guard.check() and not Guard.zenos_missing, "ZenOS " .. version .. " is new enough")
    end
    for _i, version in ipairs({ "4.4.2", "4.4.10", "3.9.9", "4.4.2-alpha25", "unknown", false }) do
        ZenOS.setVersion(version)
        check(not Guard.check() and Guard.zenos_missing, "ZenOS " .. tostring(version) .. " is refused")
    end
    ZenOS.setVersion("4.4.2")
    Guard.check()
    check(Guard.statusText():find("needs ZenOS 4.5.0 or later (installed: 4.4.2)", 1, true),
        "old ZenOS described: " .. Guard.statusText())
    ZenOS.setVersion("4.5.0")
    check(Guard.check(), "ZenOS updated")

    reset()
end

-- Every feature is in Status, and turned off with the library.
do
    local Guard = require("athenaeum/support/guard")
    local saved = { Guard.failed, Guard.unavailable, Guard.on_failure, Guard.notified }
    Guard.on_failure, Guard.notified = {}, true
    local source = io.open(REPO .. "/athenaeum.koplugin/athenaeum/support/guard.lua"):read("*a")
    local listed = {}
    for _i, feature in ipairs(Guard.FEATURES) do
        listed[feature] = true
        Guard.failed, Guard.unavailable = {}, { [feature] = { "missing" } }
        eq(Guard.statusText(), feature .. " not started: missing", feature .. ": not started, in Status")
        Guard.failed, Guard.unavailable = { [feature] = "bug" }, {}
        check(Guard.statusText():find("^" .. feature .. ".*: bug$"), feature .. ": failed, in Status")
    end
    for feature in source:match("\nFeatures:(\n.-)\n%]%]"):gmatch("\n  (%l+) ") do
        check(listed[feature], feature .. ": documented, so listed")
    end
    for feature in source:gmatch('requires%("(%l+)"') do check(listed[feature], feature .. ": checked, so listed") end
    Guard.failed, Guard.unavailable = {}, {}
    Guard.fail("library", "test", "boom")
    for _i, feature in ipairs(Guard.FEATURES) do
        eq(Guard.ok(feature), feature == "jobs", feature .. " after the library fails")
    end
    Guard.failed, Guard.unavailable, Guard.on_failure, Guard.notified = saved[1], saved[2], saved[3], saved[4]
end

-- Background jobs, in real subprocesses ---------------------------------------------

do
    local Subprocess = require("athenaeum/support/subprocess")
    local Guard = require("athenaeum/support/guard")
    local UIManager = require("ui/uimanager")
    local ffiutil = require("ffi/util")
    local real_schedule, real_start = UIManager.scheduleIn, Subprocess.start
    local poll, intervals = nil, {}
    UIManager.scheduleIn = function(_self, s, fn) intervals[#intervals + 1] = s; poll = fn end
    -- Runs fn to its end: how often on_done was called, and with what.
    local function run(fn)
        local calls, result = 0, nil
        poll, intervals = nil, {}
        local started = Subprocess.run(fn, { name = "test", interval = 7,
            on_done = function(r) calls, result = calls + 1, r end })
        check(started == true and calls == 0, "started, not done yet")
        for _i = 1, 500 do
            if not poll then break end
            local p = poll
            poll = nil
            p()
            if poll then ffiutil.usleep(10000) end
        end
        return calls, result
    end
    local calls, result = run(function() ffiutil.usleep(50000) return { n = 3, list = { "a" } } end)
    check(calls == 1 and result.n == 3 and result.list[1] == "a", "the table fn returned, once")
    check(#intervals > 1 and intervals[1] == 7 and intervals[2] == 7, "checked again every interval until it's done")
    calls, result = run(function() error("simulated", 0) end)
    check(calls == 1 and result.error == "simulated", "an error in fn")
    calls, result = run(function() require("ffi").C._exit(1) end)
    check(calls == 1 and result == nil, "died: no result")

    Subprocess.start = function() return false, "no fork" end
    poll = nil
    local started, err = Subprocess.run(function() end, { name = "test", interval = 1,
        on_done = function() error("called") end })
    check(started == nil and err == "no fork" and poll == nil, "can't start: said, nothing scheduled")

    -- An error in on_done turns "jobs" off, not KOReader.
    local saved = { Guard.failed, Guard.notified }
    Guard.failed, Guard.notified = {}, true
    Subprocess.start = real_start
    Subprocess.run(function() return {} end, { name = "test", interval = 1, on_done = function() error("simulated") end })
    for _i = 1, 500 do
        if Guard.failed.jobs then break end
        ffiutil.usleep(10000)
        poll()
    end
    check(Guard.failed.jobs ~= nil, "on_done runs guarded")
    Guard.failed, Guard.notified = saved[1], saved[2]
    UIManager.scheduleIn = real_schedule
end

-- Settings: their own file ----------------------------------------------------------

do
    local Settings = require("athenaeum/support/settings")
    local Library = require("athenaeum/library")
    local Updater = require("athenaeum/support/updater")
    os.remove(Settings.path())
    os.remove(Settings.sharedPath())
    Settings.reset()
    Library.save("folder", "/books")
    Library.save("badge_downloaded", true)
    Updater.setMode("off")
    check(lfs.attributes(Settings.path(), "mode") == "file", "settings file written: " .. Settings.path())
    Settings.reset()
    eq(Library.settings().badge_downloaded, true, "saved setting read back from the file")
    eq(Library.settings().folder, "/books", "folder read back from the file")
    eq(Updater.getMode(), "off", "updater mode read back from the file")

    os.remove(Settings.path())
    os.remove(Settings.sharedPath())
    Settings.reset()
end
