--[[
Library and Concordance (see library.lua). When Concordance is installed,
it tells us what other devices know about catalog books (status, rating,
last read: shown for cloud books), and we tell it which files here are
which catalog book. See Concordance's IDENTITY.md and
concordance/identity.lua.
]]

local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local Virtual = require("athenaeum/zenos/virtual")
local ZenSource = require("athenaeum/zenos/zenos_source")
local Library = require("athenaeum/library")

local notify, catalogIdForFile = Library.notify, Library.catalogIdForFile

local identity_listening = false

--- Concordance's identity module, once Concordance has set it up, else nil.
function Library.identity()
    local Identity = package.loaded["concordance/identity"]
    if type(Identity) ~= "table" or type(Identity.available) ~= "function" or not Identity.available() then
        return nil
    end
    if not identity_listening and type(Identity.onChanged) == "function" then
        identity_listening = true
        Identity.onChanged("athenaeum", function() UIManager:nextTick(Library.redrawStates) end)
    end
    return Identity
end

--- Book states changed: redraw what's shown (the badges and the details
-- are drawn from them; nothing is laid out again).
function Library.redrawStates()
    if not next(Virtual.by_path) then return end
    -- ZenOS shows the statuses itself too (in its badges, filters, Home).
    ZenSource.statesChanged()
    for _i, w in ipairs(UIManager._window_stack or {}) do
        if w.widget then UIManager:setDirty(w.widget, "ui") end
    end
end

--- A cloud book's state from Concordance: { status, status_at, rating,
-- last_read, last_device, progress }, or nil. progress (0 to 1, the latest
-- reading progress from any device) comes only with a status.
function Library.bookState(id)
    local Identity = type(id) == "string" and Library.identity()
    if not Identity or type(Identity.bookState) ~= "function" then return nil end
    return Identity.bookState({ id })
end

--- Whether the catalog has been read since KOReader started (it isn't when
-- KOReader starts in a book): until then localFiles() and links() are
-- empty, which doesn't mean the files are gone.
function Library.isLoaded()
    return Library.loaded_key ~= nil
end

--- The catalog books' files in the library folder (for Concordance to read
-- their identity, opened or not): { path, … }, sorted.
function Library.localFiles()
    local out = {}
    for path in pairs(Library.on_device or {}) do out[#out + 1] = path end
    table.sort(out)
    return out
end

--- Files matched to a catalog book without naming its UUID themselves (by
-- title, or not an EPUB): { { path, md5, uuids = { id }, title, authors }, … }.
-- Files whose partial MD5 isn't known yet are left out until it is.
function Library.links()
    local out = {}
    for id, path in pairs(Library.matched or {}) do
        local info = Library.file_info and Library.file_info[path]
        local book = Library.catalogBook(id)
        if book and info and info.md5 and ((Library.by_title or {})[id] or not path:lower():match("%.epub$")) then
            out[#out + 1] = {
                path = path, md5 = info.md5, uuids = { id:lower() }, title = book.title,
                authors = book.authors and #book.authors > 0 and table.concat(book.authors, "\n") or nil,
            }
        end
    end
    table.sort(out, function(a, b) return a.path < b.path end)
    return out
end

--- Every book file in the library folder whose partial MD5 is known:
-- { { path, md5 }, … }, sorted. With links() and inCatalog(), it lets
-- Concordance withdraw a link for a file that's no longer matched.
function Library.folderFiles()
    local out = {}
    for path, info in pairs(Library.file_info or {}) do
        if type(info) == "table" and info.md5 then out[#out + 1] = { path = path, md5 = info.md5 } end
    end
    table.sort(out, function(a, b) return a.path < b.path end)
    return out
end

local STATUS_TEXT = { complete = _("Finished"), reading = _("Reading"), abandoned = _("On hold") }

--- A line for a cloud book's details sheet: "Reading · 42% read · ★★★★☆ ·
-- Last read 12 Oct 2026 on Kobo Forma", or nil when Concordance knows
-- nothing of it. The progress is left out of a finished book.
function Library.stateText(id)
    local st = Library.bookState(id)
    if not st then return nil end
    local parts = {}
    if st.status and STATUS_TEXT[st.status] then
        parts[#parts + 1] = STATUS_TEXT[st.status]
        local p = tonumber(st.progress)
        if st.status ~= "complete" and p and p >= 0 and p <= 1 then
            parts[#parts + 1] = T(_("%1% read"), math.floor(100 * p))
        end
    end
    local rating = tonumber(st.rating)
    if rating and rating >= 1 and rating <= 5 then
        rating = math.floor(rating)
        parts[#parts + 1] = string.rep("★", rating) .. string.rep("☆", 5 - rating)
    end
    if st.last_read then
        local when = os.date("%d %b %Y", st.last_read):gsub("^0", "")
        local Identity = Library.identity()
        if Identity and st.last_device == Identity.THIS_DEVICE then
            parts[#parts + 1] = T(_("Last read %1 on this device"), when)
        elseif type(st.last_device) == "string" then
            parts[#parts + 1] = T(_("Last read %1 on %2"), when, st.last_device)
        else
            parts[#parts + 1] = T(_("Last read %1"), when)
        end
    end
    return #parts > 0 and table.concat(parts, " · ") or nil
end

--- Library.stateText, for the details sheet (Virtual.stateText): a
-- Concordance error just leaves the line out.
function Library.cloudStateText(id)
    local ok, text = pcall(Library.stateText, id)
    if not ok then logger.warn("Athenaeum: reading the book's state from Concordance:", text) end
    return ok and text or nil
end
-- What Concordance knows of a cloud book, or of a catalog book's file in the
-- library folder. A Concordance error just leaves it out.
local function stateForPath(path)
    local book = Virtual.by_path[path]
    local id = book and book.id or catalogIdForFile(path)
    if not id then return nil end
    local ok, st = pcall(Library.bookState, id)
    if not ok then logger.warn("Athenaeum: reading the book's state from Concordance:", st) end
    return ok and type(st) == "table" and st or nil
end

--- For ZenOS (ZenSource.state): cloud books, and the library's files
-- (ZenOS asks only about books without a sidecar, so a book opened here
-- keeps its own).
function Library.zenosState(path)
    local st = stateForPath(path)
    if not st or not (st.status or st.rating) then return nil end
    -- A finished book's date counts it in ZenOS's books finished this month
    -- and year (0, not known, is left out by ZenOS).
    local finished_at = st.status == "complete" and tonumber(st.status_at) or nil
    -- The progress bar and "x% Read": only with a status (ZenOS takes a
    -- percentage without one for a book being read).
    local progress = st.status and tonumber(st.progress) or nil
    if progress and (progress < 0 or progress > 1) then progress = nil end
    return { status = st.status, rating = st.rating, finished_at = finished_at, percent_finished = progress }
end

--- For ZenOS (ZenSource.history): books read elsewhere that Concordance
-- will put into the history once nothing is open (it keeps the list, so
-- this is cheap).
function Library.pendingHistory()
    local Identity = Library.identity()
    if not Identity or type(Identity.pendingHistory) ~= "function" then return {} end
    return Identity.pendingHistory()
end

-- A cloud book's "Read status" menu. "unread": no status (KOReader's "new"); setting it clears the status, on
-- every device (Concordance 0.3.4).
-- Each with ZenOS's icon for it, as its "Read status" menu shows them.
local STATUS_ORDER = { "unread", "reading", "abandoned", "complete" }
local STATUS_ICON = { unread = "status", reading = "reading", abandoned = "on_hold", complete = "finished" }

--- The rows of a cloud book's "Read status" menu, drawn like ZenOS's (one
-- status per row, the current one ticked and not choosable). Choosing one
-- closes the menu (close_menu) and sets it in Concordance
-- (Identity.setBookState, with the book's info). Nil without Concordance.
function Library.statusRows(id, full, close_menu)
    local Identity = Library.identity()
    if not (Identity and type(Identity.setBookState) == "function") then return nil end
    local Details = require("athenaeum/zenos/details")
    local check = Details.icon("check") or "✓"
    local st = Library.bookState(id) or {}
    local info = { title = full and full.title, authors = full and full.authors }
    local function set(values)
        if close_menu then close_menu() end
        local ok, n, err = pcall(Identity.setBookState, id, values, info)
        if not ok or n == nil then
            logger.warn("Athenaeum: setting the book's status in Concordance:", ok and err or n)
            notify(_("Couldn't save the book's status."))
        end
    end
    local rows = {}
    local shown = STATUS_TEXT[st.status] and st.status or "unread"
    for _i, status in ipairs(STATUS_ORDER) do
        local current = shown == status
        local label = status == "unread" and _("Unread") or STATUS_TEXT[status]
        rows[#rows + 1] = {{
            text = Details.label(STATUS_ICON[status], label) .. (current and "  " .. check or ""),
            align = "left",
            enabled = not current,
            callback = function() set({ status = status ~= "unread" and status or false }) end,
        }}
    end
    return rows
end
