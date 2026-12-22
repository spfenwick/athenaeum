-- Tests athenaeum.koplugin/main.lua: what's installed and run with ZenOS, and
-- that nothing is without it (or after another failed startup check). The
-- plugin's modules but the guard, and KOReader's, are stubbed.

local failures, count = 0, 0
local function eq(a, b, msg)
    count = count + 1
    if a ~= b then
        failures = failures + 1
        print("FAIL: " .. msg .. ": expected " .. tostring(b) .. ", got " .. tostring(a))
    end
end

package.path = "athenaeum.koplugin/?.lua;" .. package.path
local function stub(name, value) package.loaded[name] = value end
local nop = function() end
stub("gettext", setmetatable({}, { __call = function(_, s) return s end }))
stub("logger", { info = nop, warn = nop, err = nop, dbg = nop })
stub("datastorage", { getSettingsDir = function() return "/nowhere" end })
stub("dispatcher", { registerAction = nop })
stub("ffi/util", { template = function(s, a) return (s:gsub("%%1", a)) end })
local shown
stub("ui/uimanager", { nextTick = function(_, fn) fn() end, show = function(_, w) shown[#shown + 1] = w.text end })
stub("ui/widget/infomessage", { new = function(_, o) return o end })
stub("ui/widget/container/widgetcontainer", {
    extend = function(_, class)
        class.__index = class
        return class
    end,
})
local fixture -- the test catalog's file is there
stub("libs/libkoreader-lfs", { attributes = function() return fixture and "file" or nil end })
local real_dofile = dofile
dofile = function(path) -- luacheck: ignore 121
    if path:find("fixture", 1, true) then return { library_dir = "/lib", books = {} } end
    return real_dofile(path)
end

-- Every call to the library is recorded, by name.
local called
local Library = setmetatable({}, { __index = function(_, name)
    return function() called[#called + 1] = name end
end })
stub("athenaeum/library", Library)
stub("athenaeum/support/updater", { scheduleCheck = function() called[#called + 1] = "updates" end })

-- KOReader starts, in the file browser or (in_reader) a book. problem: why
-- the library can't run. Returns the plugin.
local Guard
local function start(problem, zenos_missing, in_reader)
    called, shown = {}, {}
    package.loaded["athenaeum/support/guard"] = nil
    Guard = require("athenaeum/support/guard")
    local Virtual = { installed = false, setCatalog = function() called[#called + 1] = "setCatalog" end }
    function Virtual.install()
        Virtual.installed = true
        Guard.zenos_missing = zenos_missing
        if problem then Guard.problem("library", problem) end
        return Guard.ok("library")
    end
    stub("athenaeum/zenos/virtual", Virtual)
    local class = real_dofile("athenaeum.koplugin/main.lua")
    local plugin = setmetatable({ ui = { document = in_reader, menu = { registerToMainMenu = nop } } }, class)
    plugin:init()
    return plugin
end
local function calls(fn)
    called = {}
    fn()
    return table.concat(called, " ")
end
local function events(plugin)
    return calls(function() plugin:onNetworkConnected() plugin:onResume() plugin:onAthenaeumSync() end)
end

local plugin = start()
eq(table.concat(called, " "), "installDeleteHooks installCatalogMetadataHook installHistory updates onFileManagerReady",
    "with ZenOS: hooks, the updater, and the library loaded")
eq(events(plugin), "onNetworkConnected onResume sync", "with ZenOS: events handled")
eq(calls(function() plugin:init() end), "updates onFileManagerReady", "the file browser again: hooks installed once")
eq(#shown, 0, "with ZenOS: no message")
plugin = start(nil, false, true)
eq(calls(function() plugin:onNetworkConnected() plugin:onResume() end), "", "in a book: nothing on waking up or connecting")

plugin = start("needs ZenOS", true)
eq(table.concat(called, " "), "updates scheduleQuickstart", "without ZenOS: only the updater and Concordance's wizard")
eq(events(plugin), "notifyOff", "without ZenOS: no work on events, a sync asked for says why")
eq(calls(function() plugin:init() end), "updates scheduleQuickstart", "without ZenOS: the file browser again")
eq(#shown, 1, "without ZenOS: said once")
eq(calls(function() plugin:addToMainMenu({}) end), "menuItems", "without ZenOS: the menu is there")

plugin = start("CoverBrowser changed", false)
eq(table.concat(called, " "), "updates scheduleQuickstart", "another failed check: the same")
eq(events(plugin), "notifyOff", "another failed check: no work on events")

start("needs ZenOS", true, true)
eq(table.concat(called, " "), "updates", "without ZenOS, in a book: only the updater")

plugin = start()
Guard.fail("library", "test", "boom")
eq(calls(function() plugin:init() end), "updates scheduleQuickstart", "turned off by an error since: not loaded again")
eq(events(plugin), "notifyOff", "turned off by an error since: no work on events")

fixture = true
start()
eq(called[#called], "setCatalog", "test catalog shown")
start("needs ZenOS", true)
eq(table.concat(called, " "), "", "without ZenOS: no test catalog")

print(string.format("main: %d checks, %d failures", count, failures))
os.exit(failures == 0 and 0 or 1)
