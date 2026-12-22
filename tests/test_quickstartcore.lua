-- Tests the setup wizard's moves between screens
-- (athenaeum.koplugin/athenaeum/support/quickstartcore.lua), with KOReader's
-- modules stubbed.

local failures, count = 0, 0
local function eq(a, b, msg)
    count = count + 1
    if a ~= b then
        failures = failures + 1
        print("FAIL: " .. msg .. ": expected " .. tostring(b) .. ", got " .. tostring(a))
    end
end

package.loaded["gettext"] = setmetatable({}, { __call = function(_, s) return s end })
local dialog
package.loaded["ui/uimanager"] = {
    show = function(_, w) dialog = w end,
    close = function(_, w) if dialog == w then dialog = nil end end,
}
package.loaded["ui/widget/buttondialog"] = { new = function(_, o) return o end }

local QuickstartCore = dofile("athenaeum.koplugin/athenaeum/support/quickstartcore.lua")

local function screen() return dialog and dialog.title:match("^[^\n]*") or "none" end
local function tap(label)
    for _i, row in ipairs(dialog.buttons) do
        for _j, b in ipairs(row) do
            if b.text == label then return b.callback() end
        end
    end
    error("no button " .. label .. " on " .. screen())
end
local function step(id, skip)
    return { id = id, skip = skip and function() return true end or nil,
        show = function(W) W:screen{ heading = id, choices = {{ text = "Next", callback = function() W:next() end }} } end }
end

-- The first step passed over: back to the welcome screen, then on again.
local W = QuickstartCore.new{ title = "Welcome", intro = "", steps = { step("one", true), step("two"), step("three") } }
W:start()
eq(screen(), "Welcome", "starts at the welcome screen")
for i = 1, 2 do
    tap("Set up now")
    eq(screen(), "two", "set up now, time " .. i .. ": past the first step")
    eq(W:wasSkipped("one"), true, "the first step is left unset")
    tap("Back")
    eq(screen(), "Welcome", "back from the second step, time " .. i)
end
tap("Set up now")
tap("Next")
eq(screen(), "three", "next")
tap("Next")
eq(screen(), "Ready", "after the last step")

-- A step passed over in the middle is passed over both ways.
W = QuickstartCore.new{ title = "Welcome", intro = "", steps = { step("one"), step("two", true), step("three") } }
W:start()
tap("Set up now")
tap("Next")
eq(screen(), "three", "forward past the middle step")
tap("Back")
eq(screen(), "one", "back past the middle step")
tap("Next")
eq(screen(), "three", "and forward again")

-- From a menu there's no welcome screen: back from the first step shown leaves.
W = QuickstartCore.new{ title = "Welcome", intro = "", steps = { step("one", true), step("two") } }
W:start(true)
eq(screen(), "two", "from a menu: the first step not passed over")
tap("Back")
eq(W.cancelled, true, "from a menu: back leaves the wizard")

print(string.format("quickstartcore: %d checks, %d failures", count, failures))
os.exit(failures == 0 and 0 or 1)
