--[[
The sleep screen for a book read on another device that isn't on this one.

Concordance puts a book read elsewhere at the top of the reading history.
If it isn't downloaded here, that entry is a cloud entry (history.lua),
which KOReader never reopens, so its lastfile stays on the newest
downloaded book and the "Book cover" sleep screen shows that one. This
wraps Screensaver:setup: when the newest history entry is a cloud book read
after lastfile was, the sleep screen shows that book's cover.

  SleepCover.cloudBook(ui, rh)  the cloud book to show, or nil
  SleepCover.update()           fetches that book's full-size cover in the
                                background (after the history is saved,
                                and after a catalog load)

The cover is the full-size image (Covers.requestSleepCover: one file, for
the newest cloud book), else the list thumbnail the catalog keeps. Going to
sleep only reads a file: nothing is downloaded then. Without either cover,
or after any error, KOReader's own choice stands.

KOReader's options are followed as for a downloaded book: the sleep screen
type (and its poweroff / reboot variants), "hide cover in file manager",
and "exclude finished / on hold books", with the status Concordance has for
the book (a cloud book has no sidecar here).
]]

local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Guard = require("athenaeum/support/guard")
local Covers = require("athenaeum/catalog/covers")
local History = require("athenaeum/zenos/history")
local Virtual = require("athenaeum/zenos/virtual")

local SleepCover = {
    installed = false,
    state = nil,     -- function(id) -> Concordance's { status, … } for a catalog book, or nil
    tried = {},      -- id -> when its full-size cover can be asked for again
    now = os.time,   -- for tests
    screen_height = nil, -- function() -> pixels; for tests
}

-- Asked for again after the server had no usable image, or after a network
-- error (Covers' own delays).
SleepCover.RETRY_FAILED = 24 * 60 * 60
SleepCover.RETRY_NETWORK = 2 * 60

-- The sleep screen type in effect (KOReader lets poweroff and reboot have
-- their own: "poweroff_screensaver_type", …).
local function configuredType(event)
    local key = (event and event .. "_" or "") .. "screensaver_type"
    if G_reader_settings:has(key) then return G_reader_settings:readSetting(key) end
    return G_reader_settings:readSetting("screensaver_type")
end

-- Whether KOReader shows the book cover for any of them: sleep, power off
-- or reboot.
local function coverConfigured()
    return configuredType(nil) == "cover" or configuredType("poweroff") == "cover"
        or configuredType("reboot") == "cover"
end

local function entryTime(rh, file)
    local i = file and rh:getIndexByFile(file)
    return i and rh.hist[i] and rh.hist[i].time or 0
end

local function excludedByStatus(id)
    local state = SleepCover.state and SleepCover.state(id)
    local status = type(state) == "table" and state.status
    if status == "complete" then return G_reader_settings:isTrue("screensaver_exclude_finished_books") end
    if status == "abandoned" then return G_reader_settings:isTrue("screensaver_exclude_on_hold_books") end
    return false
end

--- The newest history entry's cloud book, if it was read after lastfile, or nil.
local function newestCloudBook(rh)
    local top = rh.hist and rh.hist[1]
    if not (top and History.isCloudPath(top.file)) then return nil end
    local book = Virtual.by_path[top.file]
    if not book then return nil end -- not in the catalog (any more)
    if (top.time or 0) <= entryTime(rh, G_reader_settings:readSetting("lastfile")) then return nil end
    return book
end

--- The cloud book whose cover the sleep screen shows instead of KOReader's
-- choice, or nil.
function SleepCover.cloudBook(ui, rh)
    -- A book open in the reader is lastfile: its cover is the right one.
    if ui and ui.document then return nil end
    if G_reader_settings:isTrue("screensaver_hide_cover_in_filemanager") then return nil end
    local book = newestCloudBook(rh)
    if not book or excludedByStatus(book.id) then return nil end
    return book
end

--- The book's cover files, best first.
local function coverFiles(book)
    local out = {}
    local full = Covers.sleepCoverPath(Virtual.covers_dir, book.id)
    if full then out[#out + 1] = full end
    local thumb = Virtual.coverPath(book)
    if thumb and lfs.attributes(thumb, "mode") == "file" then out[#out + 1] = thumb end
    return out
end

local function decode(path)
    local RenderImage = require("ui/renderimage")
    local ok, bb = pcall(RenderImage.renderImageFile, RenderImage, path, false)
    if ok and bb then return bb end
    logger.warn("Athenaeum: sleep screen: can't read", path)
    return nil
end

--- After KOReader's Screensaver:setup: shows the cloud book's cover.
function SleepCover.apply(screensaver, event)
    -- KOReader's setup did nothing (no UI yet).
    if not screensaver.ui then return false end
    if configuredType(event) ~= "cover" then return false end
    local book = SleepCover.cloudBook(screensaver.ui, require("readhistory"))
    if not book then return false end
    for _i, path in ipairs(coverFiles(book)) do
        local bb = decode(path)
        if bb then
            if screensaver.image and screensaver.image ~= bb then screensaver.image:free() end
            screensaver.image, screensaver.image_file = bb, nil
            -- KOReader may have fallen back to a random image (lastfile
            -- excluded, or without a cover).
            screensaver.screensaver_type = "cover"
            -- KOReader hides the message when it excludes lastfile's book:
            -- that isn't the book shown now.
            screensaver.show_message = G_reader_settings:isTrue("screensaver_show_message")
            return true
        end
    end
    return false
end

local function screenHeight()
    if SleepCover.screen_height then return SleepCover.screen_height() end
    local ok, Device = pcall(require, "device")
    return ok and Device.screen and Device.screen:getHeight() or nil
end

-- Whether the book's list cover is already as tall as the screen (some
-- servers' thumbnails are the full image).
local function thumbnailEnough(book)
    local h = screenHeight()
    return book.cover_file ~= nil and h ~= nil and (book.cover_h or 0) >= h
end

local function arrived(id, result)
    local now = SleepCover.now()
    if result.file then
        SleepCover.tried[id] = nil
    elseif result.failed then
        SleepCover.tried[id] = now + SleepCover.RETRY_FAILED
    else
        SleepCover.tried[id] = now + SleepCover.RETRY_NETWORK
    end
end

--- Fetches the full-size cover of the cloud book the sleep screen would
-- show, if it hasn't one yet. Returns true if a download was started.
function SleepCover.update()
    if not (SleepCover.installed and Guard.ok("sleep") and Guard.ok("history")) then return false end
    if not coverConfigured() then return false end
    local book = newestCloudBook(require("readhistory"))
    if not book or not book.cover_full_href then return false end
    if Covers.sleepCoverPath(Virtual.covers_dir, book.id) or thumbnailEnough(book) then return false end
    local retry_at = SleepCover.tried[book.id]
    if retry_at and retry_at > SleepCover.now() then return false end
    return Covers.requestSleepCover(book, arrived)
end

local function scheduleUpdate()
    require("ui/uimanager"):nextTick(function() Guard.call("sleep", SleepCover.update) end)
end

--- Installs the hooks. opts: state(id) (Concordance's book state).
function SleepCover.install(opts)
    if SleepCover.installed then return end
    SleepCover.installed = true
    SleepCover.state = opts and opts.state
    if not Guard.ok("sleep") then return end
    local Screensaver = require("ui/screensaver")
    Guard.hook("sleep", Screensaver, "setup", function(orig, self, event, event_message)
        local r = orig(self, event, event_message)
        if Guard.ok("history") then SleepCover.apply(self, event) end
        return r
    end, "Screensaver:setup")
    -- The history changed (Concordance added a book read elsewhere): the
    -- sleep screen's book may have too.
    Guard.hook("sleep", require("readhistory"), "_flush", function(orig, self, ...)
        local r = orig(self, ...)
        scheduleUpdate()
        return r
    end, "ReadHistory:_flush (sleep cover)")
end

return SleepCover
