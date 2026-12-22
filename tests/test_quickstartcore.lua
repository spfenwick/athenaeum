-- Tests athenaeum.koplugin/athenaeum/support/quickstartcore.lua: the setup
-- wizard's moves between its screens. KOReader's modules are stubbed.

local failures, count = 0, 0
local function eq(a, b, msg)
    count = count + 1
    if a ~= b then
        failures = failures + 1
        print("FAIL: " .. msg .. ": expected " .. tostring(b) .. ", got " .. tostring(a))
    end
end

local dialog
package.preload["ui/uimanager"] = function()
    return { show = function(_self, w) dialog = w end, close = function() dialog = nil end }
end
package.preload["ui/widget/buttondialog"] = function()
    return { new = function(_self, o) return o end }
end
package.preload["gettext"] = function() return function(s) return s end end
package.path = "athenaeum.koplugin/?.lua;" .. package.path
local QuickstartCore = require("athenaeum/support/quickstartcore")

local function tap(label)
    for _i, row in ipairs(dialog.buttons) do
        for _j, b in ipairs(row) do
            if b.text == label then return b.callback() end
        end
    end
    error("no button " .. label .. " on: " .. dialog.title)
end
local function screen() return dialog and dialog.title:match("^[^\n]*") end

local function step(id, skipped)
    return {
        id = id,
        skip = function() return skipped end,
        show = function(W) W:screen{ heading = id, choices = { { text = "Next", callback = function() W:next() end } } } end,
    }
end

-- The first step is passed over: Back from the second goes to the welcome
-- screen, and "Set up now" goes forward again, each time.
local W = QuickstartCore.new{ title = "Welcome", intro = "", steps = { step("one", true), step("two"), step("three") } }
W:start()
eq(screen(), "Welcome", "the welcome screen first")
for i = 1, 2 do
    tap("Set up now")
    eq(screen(), "two", "round " .. i .. ": the first step passed over")
    tap("Back")
    eq(screen(), "Welcome", "round " .. i .. ": back to the welcome screen")
end
tap("Set up now")
tap("Next")
eq(screen(), "three", "and on to the next step")

-- A step in the middle is passed over both ways.
W = QuickstartCore.new{ title = "Welcome", intro = "", steps = { step("one"), step("two", true), step("three") } }
W:start()
tap("Set up now")
tap("Next")
eq(screen(), "three", "forward over a skipped step")
tap("Back")
eq(screen(), "one", "back over a skipped step")
tap("Back")
eq(screen(), "Welcome", "back to the welcome screen")
tap("Set up now")
eq(screen(), "one", "the first step again")

-- From a menu there's no welcome screen: Back before the first step leaves.
W = QuickstartCore.new{ title = "Welcome", intro = "", steps = { step("one", true), step("two") } }
W:start(true)
eq(screen(), "two", "from a menu: straight to the first step shown")
tap("Back")
eq(W.cancelled, true, "from a menu: Back leaves the wizard")

print(string.format("quickstartcore: %d checks, %d failures", count, failures))
os.exit(failures == 0 and 0 or 1)
