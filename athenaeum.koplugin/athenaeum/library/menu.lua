--[[
Library's menus (see library.lua): Tools → Athenæum, its Status page, and
the buttons of a cloud book's details sheet.
]]

local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template
local logger = require("logger")

local Downloads = require("athenaeum/folder/downloads")
local Guard = require("athenaeum/support/guard")
local Timing = require("athenaeum/support/timing")
local Library = require("athenaeum/library")

local openStore, showCatalog, jobName = Library.openStore, Library.showCatalog, Library.jobName

local FULL_SYNC_MODES = { "daily", "weekly", "never" }

-- The badges' menu items (Library.BADGES), under "Show on covers": text
-- and help.
local BADGE_TEXT = {
    badge_cloud = { _("Cloud books"),
        _("A cloud on the cover of books that are only in your online library.") },
    badge_downloaded = { _("Books on this device"),
        _("A check mark on the cover of downloaded books that are in your online library.") },
    badge_noncloud = { _("Books not in the catalog"),
        _("A crossed-out cloud on the cover of books in the library folder that aren't in your online library. Books in other folders aren't checked.") },
}

local function fullSyncText(mode)
    return ({ daily = _("daily"), weekly = _("weekly"), never = _("never") })[mode]
end

-- With Concordance: the details sheet's "Read status" row, as in ZenOS's
-- book menu: it closes the sheet (close) and opens the status menu. Nil
-- without Concordance.
local function statusRow(id, full, close)
    local Identity = Library.identity()
    if not (Identity and type(Identity.setBookState) == "function") then return nil end
    local Details = require("athenaeum/zenos/details")
    local arrow = Details.icon("arrow_right")
    return {{
        text = Details.label("read_status", _("Read status")) .. (arrow and "  " .. arrow or ""),
        align = "left",
        callback = function()
            close()
            local menu
            local rows = Library.statusRows(id, full, function() UIManager:close(menu) end)
            if rows then menu = Details.menu(_("Read status"), Guard.wrapCallbacks(rows)) end
        end,
    }}
end

--- The rows of a cloud book's "Download" menu, drawn like ZenOS's submenus:
-- one format per row, the preferred first (Downloads.choices). Choosing one
-- closes the menu (close_menu) and downloads that format.
function Library.formatRows(id, choices, close_menu)
    local Details = require("athenaeum/zenos/details")
    local busy = Downloads.isQueued(id)
    local rows = {}
    for _i, c in ipairs(choices) do
        rows[#rows + 1] = {{
            text = Details.label("download", c.ext:upper()),
            align = "left",
            enabled = not busy,
            callback = function()
                if close_menu then close_menu() end
                Library.download(id, { ext = c.ext })
            end,
        }}
    end
    return rows
end

--- The details sheet's buttons. close(): closes the sheet. A book in more
-- than one format has a "Download ›" row opening a menu of them, as ZenOS
-- puts choices behind a row; "Download & read" takes the preferred one.
function Library.detailsButtons(id, full, close)
    local Details = require("athenaeum/zenos/details")
    local choices = Downloads.choices(full and full.formats)
    local busy = Downloads.isQueued(id)
    local first = choices[1]
    local download
    if #choices > 1 then
        local arrow = Details.icon("arrow_right")
        download = {
            text = Details.label("download", _("Download")) .. (arrow and "  " .. arrow or ""),
            align = "left",
            enabled = not busy,
            callback = function()
                close()
                local menu
                local rows = Library.formatRows(id, choices, function() UIManager:close(menu) end)
                menu = Details.menu(_("Download"), Guard.wrapCallbacks(rows))
            end,
        }
    else
        download = {
            text = Details.label("download", _("Download")),
            align = "left",
            enabled = first ~= nil and not busy,
            callback = function()
                close()
                Library.download(id, { ext = first and first.ext })
            end,
        }
    end
    local rows = {
        { download },
        {{
            text = Details.label("reading", _("Download & read")),
            align = "left",
            enabled = first ~= nil and not busy,
            callback = function()
                close()
                Library.download(id, { ext = first and first.ext, open = true })
            end,
        }},
    }
    local status = statusRow(id, full, close)
    if status then table.insert(rows, status) end
    return rows
end

-- Menu -------------------------------------------------------------------------

local function ago(t)
    t = tonumber(t)
    if not t then return _("never") end
    local d = os.time() - t
    if d < 90 then return _("just now") end
    if d < 90 * 60 then return T(_("%1 min ago"), math.floor(d / 60)) end
    if d < 36 * 3600 then return T(_("%1 h ago"), math.floor(d / 3600)) end
    return T(_("%1 days ago"), math.floor(d / 86400))
end

--- The Status page's text: headed sections, laid out as Concordance's.
function Library.statusText()
    local on = Guard.ok("library")
    local server = on and Library.server() or nil
    local lines = {}
    -- A heading, then its lines indented under it.
    local function section(heading, items)
        if #lines > 0 then table.insert(lines, "") end
        table.insert(lines, heading)
        for _i, line in ipairs(items) do table.insert(lines, "   " .. line) end
    end
    local problems = {}
    local guard_text = Guard.statusText()
    for line in guard_text:gmatch("[^\n]+") do table.insert(problems, "• " .. line) end

    local overview = {}
    if server then
        local store = openStore(server)
        local last, last_full = store:getMeta("last_quick_sync"), store:getMeta("last_full_sync")
        store:close()
        table.insert(overview, T(_("Quick sync: last %1 (automatic %2)"), ago(last),
            Library.quickSyncOn() and _("on") or _("off")))
        table.insert(overview, T(_("Full sync: last %1 (%2)"), ago(last_full), fullSyncText(Library.fullSyncMode())))
        local r = Library.last_result
        table.insert(overview, T(_("Last error: %1"), r and r.error
            and T("%1 (%2)", r.error, jobName(r.mode, r.sync and r.sync.escalated)) or _("none")))
        if Library.job then
            table.insert(overview, ({ quick = _("Quick sync running…"), full = _("Full sync running…"),
                scan = _("Checking the folder…") })[Library.job.mode] or _("Downloading covers…"))
        end
    else
        table.insert(overview, on and _("No catalog chosen.") or _("Athenæum is turned off."))
    end
    if #problems == 0 then table.insert(overview, _("Problems since KOReader started: none")) end
    section(_("Overview"), overview)
    if #problems > 0 then
        section(_("Problems since KOReader started (often from a KOReader or ZenOS update)"), problems)
    end
    if not server then return table.concat(lines, "\n") end

    section(_("Catalog"), {
        T(_("Catalog: %1"), server.title or server.url),
        T(_("Folder: %1"), Library.folder() or "?"),
    })
    local st = Library.stats or {}
    if st.catalog then
        section(_("Books"), {
            T(_("In the catalog: %1"), st.catalog),
            T(_("On this device: %1"), st.on_device),
            T(_("Shown as cloud books: %1"), st.cloud),
            T(_("Files in the folder not in the catalog: %1"), st.unmatched_files),
        })
        local covers = { T(_("Downloaded: %1 of %2"), st.covers, st.covers_available) }
        if (st.covers_failed or 0) > 0 then
            table.insert(covers, T(_("The server couldn't provide: %1 (tried again daily)"), st.covers_failed))
        end
        section(_("Covers"), covers)
    end
    return table.concat(lines, "\n")
end

function Library.menuItems(plugin)
    return Guard.wrapCallbacks({ Library.menuEntry(plugin) })[1]
end

--- The Status row's text: when the catalog was last synced, or what's
-- wrong. Reads the catalog database (a quick lookup).
function Library.statusSummary()
    if not Guard.ok("library") then return _("Status: turned off") end
    local server = Library.server()
    if not server then
        if Library.settings().server then return _("Status: catalog not found") end
        return _("Status: no catalog chosen")
    end
    if Library.job then return _("Status: syncing…") end
    local r = Library.last_result
    if r and r.error then return _("Status: sync failed") end
    local store = openStore(server)
    local last = store:getMeta("last_sync")
    store:close()
    if not last then return _("Status: not synced yet") end
    return T(_("Status: synced %1"), ago(last))
end

--- The Status page, with the syncs that can be run by hand.
function Library.showStatus()
    local TextViewer = require("ui/widget/textviewer")
    local viewer
    local has_server = Guard.ok("library") and Library.server() ~= nil
    local function run(mode)
        return Guard.task("jobs", function()
            UIManager:close(viewer)
            Library.sync(mode)
        end)
    end
    viewer = TextViewer:new{
        title = _("Athenæum status"),
        text = Library.statusText(),
        justified = false,
        buttons_table = {{
            { text = _("Sync now"), enabled = has_server, callback = run("quick") },
            { text = _("Full sync"), enabled = has_server, callback = run("full") },
            { text = _("Close"), callback = function() UIManager:close(viewer) end },
        }},
    }
    UIManager:show(viewer)
end

--- The catalog row's submenu: the OPDS catalogs to choose from, then the
-- library folder.
function Library.catalogMenu()
    local items = {{
        text = _("Set up…"),
        help_text = _("Choose the catalog and the library folder, step by step, checking the catalog answers."),
        callback = function(touchmenu_instance)
            if touchmenu_instance then touchmenu_instance:closeMenu() end
            Library.runQuickstart({ from_menu = true })
        end,
        separator = true,
    }}
    for _i, item in ipairs(Library.serverMenu()) do table.insert(items, item) end
    items[#items].separator = true
    table.insert(items, {
        text_func = function() return T(_("Folder: %1"), Library.folder() or "?") end,
        help_text = _("Where cloud books are listed and downloaded to. Books already in this folder (not its subfolders) are recognised as catalog books, so they aren't listed twice."),
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            local PathChooser = require("ui/widget/pathchooser")
            UIManager:show(PathChooser:new{
                select_directory = true,
                select_file = false,
                path = Library.folder() or "/",
                onConfirm = function(path)
                    local old = Library.folder()
                    showCatalog(old, {})
                    Library.save("folder", path)
                    Library.load()
                    Library.sync("scan", true)
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
            })
        end,
    })
    return items
end

--- More: what's rarely needed. The syncs' schedule, the covers, timings.
local function moreMenu()
    local has_server = function() return Guard.ok("library") and Library.server() ~= nil end
    local modes = {}
    for _i, mode in ipairs(FULL_SYNC_MODES) do
        table.insert(modes, {
            text = fullSyncText(mode),
            checked_func = function() return Library.fullSyncMode() == mode end,
            radio = true,
            callback = function() Library.save("full_sync", mode) end,
        })
    end
    return {
        {
            text = _("Sync"),
            help_text = _("When Athenæum syncs with the catalog on its own."),
            sub_item_table = {
                {
                    text = _("Check for new books automatically"),
                    help_text = _("Looks for new books when the file browser opens, on wake-up and when Wi-Fi connects (Wi-Fi isn't turned on for it)."),
                    checked_func = function() return Library.quickSyncOn() end,
                    callback = function() Library.setQuickSync(not Library.quickSyncOn()) end,
                },
                {
                    text_func = function()
                        return T(_("Full sync: %1"), fullSyncText(Library.fullSyncMode()))
                    end,
                    help_text = _("How often a full sync rereads the whole catalog, picking up books edited on the server (titles, series, covers). A quick sync that finds the number of books changed runs a full sync anyway."),
                    sub_item_table = modes,
                },
            },
        },
        {
            text = _("Covers"),
            help_text = _("Covers download as you browse, and some after each sync. These fetch them all at once."),
            sub_item_table = {
                {
                    text = _("Download missing covers"),
                    help_text = _("Downloads every cover not on this device yet, in the background, including covers found changed on the server. Covers are otherwise downloaded as you browse, and some after each quick or full sync."),
                    enabled_func = has_server,
                    callback = function() Library.sync("covers") end,
                },
                {
                    text = _("Refresh all covers"),
                    help_text = _("Checks every cover with the server now and downloads the ones that changed (the first time, every cover is downloaded again). Use it if some cloud books show an old cover. The old covers stay until their new ones arrive."),
                    enabled_func = has_server,
                    callback = function() Library.refreshCovers() end,
                },
            },
        },
        {
            text = _("Timings"),
            help_text = _("How long each step took on this device, for tracking down slowness."),
            sub_item_table = {
                {
                    text = _("Show timings"),
                    keep_menu_open = true,
                    callback = function()
                        local TextViewer = require("ui/widget/textviewer")
                        UIManager:show(TextViewer:new{
                            title = _("Athenæum timings"),
                            text = Timing.text(),
                            monospace_font = false,
                        })
                    end,
                },
                {
                    text = _("Reset timings"),
                    keep_menu_open = true,
                    callback = function() Timing.reset() end,
                },
            },
        },
    }
end

--- Tools → Athenæum: where the library is, how its books are shown, how
-- it's doing (and Sync now, on the Status page), then the rest. Syncs run
-- on their own, so running one is on the Status page, not here.
-- While Athenæum is turned off, only Status, More and Updates can be opened.
function Library.menuEntry(plugin)
    local function on() return Guard.ok("library") end
    return {
        text = _("Athenæum"),
        sorting_hint = "tools",
        sub_item_table_func = function()
            local items = {
                {
                    text_func = function()
                        local s = Library.server()
                        if s then return T(_("Catalog: %1"), s.title or s.url) end
                        local chosen = Library.settings().server
                        if chosen then
                            return T(_("Catalog: %1 (not in OPDS catalogs)"), chosen.title or chosen.url or "?")
                        end
                        return _("Catalog: none")
                    end,
                    help_text = _("Your library's catalog, from those added in KOReader's OPDS catalog plugin, and the folder its books are listed and downloaded in. Choosing a catalog runs a full sync."),
                    enabled_func = on,
                    sub_item_table_func = Library.catalogMenu,
                    separator = true,
                },
                {
                    text = _("Show on covers"),
                    help_text = _("Badges on the covers in the library folder, showing where each book is."),
                    enabled_func = on,
                    sub_item_table_func = function()
                        local badges = {}
                        for _i, badge in ipairs(Library.BADGES) do
                            local text = BADGE_TEXT[badge.key]
                            table.insert(badges, {
                                text = text[1],
                                help_text = text[2],
                                checked_func = function() return Library.badgeOn(badge) end,
                                callback = function()
                                    Library.save(badge.key, not Library.badgeOn(badge))
                                    Library.applyBadges()
                                    Library.repaint()
                                end,
                            })
                        end
                        return badges
                    end,
                    separator = true,
                },
                {
                    text_func = Library.statusSummary,
                    help_text = _("Catalog, folder, book and cover counts, last quick and full syncs, and any problems. Sync now and Full sync are there, for when you don't want to wait for the automatic syncs."),
                    keep_menu_open = true,
                    callback = Library.showStatus,
                    separator = true,
                },
                {
                    text = _("More"),
                    help_text = _("When Athenæum syncs, covers and timings."),
                    sub_item_table = moreMenu(),
                },
            }
            if plugin then table.insert(items, require("athenaeum/support/updater").menuEntry(plugin)) end
            return items
        end,
    }
end

local MOVE_WAIT, MOVE_TRIES = 2, 150 -- s, times: for a sync or cover download to finish

-- Yes to askMovedServer: chosen's database and covers go to s, once no
-- background job is using them (starting afresh instead would download
-- every cover again).
local function useMovedServer(chosen, s, tries)
    if not Library.isChosen(chosen, Library.settings().server) then return end -- another chosen meanwhile
    if Library.catalogInUse() and tries < MOVE_TRIES then
        if tries == 0 then Library.notify(_("Athenæum: waiting for a download to finish…")) end
        UIManager:scheduleIn(MOVE_WAIT, Guard.task("jobs", function() useMovedServer(chosen, s, tries + 1) end))
        return
    end
    local ok, why = Library.moveCatalog(chosen, s)
    if not ok then
        logger.warn("Athenaeum: kept a new catalog database for the moved catalog:", why)
    end
    Library.save("server", Library.serverChoice(s))
    Library.loadShowingProgress()
    Library.sync("full")
end

local asked_moved -- once per KOReader session

--- The chosen catalog isn't among the OPDS catalogs, but one there has its
-- title (Library.movedServer): asks whether to use it. Yes moves the
-- catalog database and covers to it (Library.moveCatalog), loads and runs
-- a full sync, which also replaces links to the old address. The question
-- names both addresses, as either could be the newer one (the choice may
-- have come from another device by settings sync).
function Library.askMovedServer()
    if asked_moved then return end
    local s = Library.movedServer()
    if not s then return end
    asked_moved = true
    local chosen = Library.settings().server
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = T(_("No OPDS catalog has the address %1.\n\nUse %2 (%3)?"),
            chosen.url or "?", s.title or s.url, s.url),
        ok_text = _("Use it"),
        ok_callback = Guard.task("jobs", function() useMovedServer(chosen, s, 0) end),
    })
end

--- Chooses s as the catalog from the menu: first checks it's a catalog
-- Athenæum can sync (Library.checkCatalog), and if it isn't, says why and
-- asks before using it. Offline, it's chosen without the check (the first
-- sync reports a catalog it can't read). on_chosen() once it's saved.
function Library.chooseServer(s, touchmenu_instance, on_chosen)
    local function use()
        Library.save("server", Library.serverChoice(s))
        if on_chosen then on_chosen() end
        Library.loadShowingProgress(touchmenu_instance)
        Library.sync("quick")
    end
    if not require("ui/network/manager"):isConnected() then return use() end
    Library.checkCatalog(s, function(result)
        if result == "ok" then return use() end
        if result == nil then return end -- cancelled
        local ButtonDialog = require("ui/widget/buttondialog")
        local dialog
        dialog = ButtonDialog:new{
            title = T(_("%1 can't be used as your library's catalog"), s.title or s.url)
                .. "\n\n" .. result
                .. "\n\n" .. _("A wrong address, username or password is corrected in KOReader's OPDS catalog."),
            title_align = "left",
            buttons = {
                {{ text = _("Use it anyway"), callback = function() UIManager:close(dialog) use() end }},
                {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
            },
        }
        UIManager:show(dialog)
    end)
end

function Library.serverMenu()
    local items = {}
    local chosen = Library.settings().server
    for _i, s in ipairs(Library.opdsServers()) do
        table.insert(items, {
            text = s.title or s.url,
            checked_func = function() return Library.isChosen(s, chosen) end,
            check_callback_closes_menu = true,
            callback = function(touchmenu_instance)
                Library.chooseServer(s, touchmenu_instance, function()
                    chosen = Library.settings().server
                end)
            end,
        })
    end
    if #items == 0 then
        table.insert(items, {
            text = _("Add your catalog in the OPDS catalog plugin first."),
            enabled = false,
        })
    end
    return items
end
