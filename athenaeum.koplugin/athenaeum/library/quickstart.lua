--[[
The setup wizard's Athenæum steps (see support/quickstartcore.lua): choose
the catalog from KOReader's OPDS catalogs (and check it answers), confirm
the library folder. Athenæum runs the wizard, with Concordance's steps
too when Concordance is installed (concordance/quickstart.lua, found as
package.loaded["concordance/quickstart"]): at the first file browser start
while no catalog is chosen, and from the menu (Catalog → Set up…).

The first version only reads KOReader's OPDS catalogs: with none, it says
where to add one. Settings: quickstart_done (this device's settings.lua)
once the wizard was finished or "Don't ask again" chosen.
]]

local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template

local Guard = require("athenaeum/support/guard")
local Library = require("athenaeum/library")
local QuickstartCore = require("athenaeum/support/quickstartcore")

local DEFAULTS = {}
for _i, url in ipairs(QuickstartCore.DEFAULT_OPDS) do DEFAULTS[Library.normalUrl(url)] = true end

--- The OPDS catalogs to offer: KOReader's own defaults left out, those with
-- a username first (a Calibre-Web Automated catalog has one).
function Library.quickstartCatalogs()
    local with, without = {}, {}
    for _i, s in ipairs(Library.opdsServers()) do
        if not DEFAULTS[Library.normalUrl(s.url)] then
            table.insert((s.username and s.username ~= "") and with or without, s)
        end
    end
    for _i, s in ipairs(without) do table.insert(with, s) end
    return with
end

local function catalogName(s) return s.title or s.url end

--- In a subprocess: whether the catalog answers as Calibre-Web (or
-- Calibre-Web Automated) does, with the alphabetical index of every book a
-- sync reads. A string: "ok", or what went wrong.
function Library.checkCatalogTask(s)
    return function()
        local Http = require("athenaeum/catalog/http")
        local Sync = require("athenaeum/catalog/sync")
        local ok, res, err, kind = pcall(Sync.check, s.url, Http.fetcher(s))
        if not ok then return tostring(res) end
        if res then return "ok" end
        if kind == "not_opds" then
            return _("It answered, but not with an OPDS catalog. Check the catalog's address (for Calibre-Web Automated it ends in /opds).")
        elseif kind == "not_calibre_web" then
            return _("It's an OPDS catalog, but not a Calibre-Web or Calibre-Web Automated one: Athenæum needs their catalog, with its alphabetical list of all books. Check the catalog's address (for Calibre-Web Automated it ends in /opds).")
        end
        return tostring(err)
    end
end
local checkCatalog = Library.checkCatalogTask

--- Checks s (Library.checkCatalogTask) with a message up, tapping it
-- cancels; then on_result("ok", what went wrong, or nil if cancelled).
function Library.checkCatalog(s, on_result)
    QuickstartCore.test(nil, _("Checking the catalog…"), checkCatalog(s),
        Guard.task("jobs", on_result))
end

-- An error in the wizard's own screens and buttons is reported, rather than
-- stopping KOReader. Done here, as quickstartcore.lua is shared with
-- Concordance and doesn't know Guard.
local function guarded(W)
    function W:screen(opts)
        for _i, list in ipairs({ opts.choices or {}, opts.nav or {} }) do Guard.wrapCallbacks(list) end
        return QuickstartCore.screen(self, opts)
    end
    function W:test(message, task, on_result)
        return QuickstartCore.test(self, message, task, Guard.task("jobs", on_result))
    end
    -- Back's button calls it without going through the lists above.
    W.back = Guard.task("jobs", QuickstartCore.back)
    return W
end

local function openOpds()
    local Event = require("ui/event")
    UIManager:broadcastEvent(Event:new("ShowOPDSCatalog"))
end

local function catalogStep()
    local step = { id = "athenaeum_catalog" }

    -- Checks s, then on to the next step; asks what to do if it can't.
    local function use(W, state, s)
        local function checked(result)
            if result == "ok" then
                state.catalog, state.catalog_unchecked = s, nil
                return W:next()
            end
            W:screen{
                heading = T(_("%1 didn't answer as expected"), catalogName(s)),
                text = (result or _("The check was cancelled."))
                    .. "\n\n" .. _("A wrong address, username or password is corrected in KOReader's OPDS catalog."),
                choices = {
                    { text = _("Try again"), callback = function() use(W, state, s) end },
                    { text = _("Open OPDS catalog"), keep_open = true, callback = openOpds },
                    { text = _("Use it anyway"), callback = function()
                        state.catalog, state.catalog_unchecked = s, true
                        W:next()
                    end },
                },
            }
        end
        local NetworkMgr = require("ui/network/manager")
        if not NetworkMgr:isConnected() then
            return W:screen{
                heading = _("Not connected"),
                text = T(_("Checking %1 needs Wi-Fi."), catalogName(s)),
                choices = {
                    { text = _("Connect and check"), keep_open = true, callback = function()
                        NetworkMgr:runWhenOnline(Guard.task("jobs", function()
                            W:closeDialog()
                            W:test(_("Checking the catalog…"), checkCatalog(s), checked)
                        end))
                    end },
                    { text = _("Use it without checking"), callback = function()
                        state.catalog, state.catalog_unchecked = s, true
                        W:next()
                    end },
                },
            }
        end
        W:test(_("Checking the catalog…"), checkCatalog(s), checked)
    end

    function step.show(W, state)
        local list = Library.quickstartCatalogs()
        local heading = _("Your library's catalog")
        if #list == 0 then
            return W:screen{
                heading = heading,
                text = _("Add your library's catalog in KOReader's OPDS catalog first (with its username and password), then come back here and tap Look again."),
                choices = {
                    { text = _("Open OPDS catalog"), keep_open = true, callback = openOpds },
                    { text = _("Look again"), callback = function() step.show(W, state) end },
                },
                nav = {{ text = _("Skip"), callback = function() state.catalog = nil W:skipStep() end }},
            }
        end
        if #list == 1 then
            local s = list[1]
            return W:screen{
                heading = heading,
                text = T(_("Use %1?\n%2"), catalogName(s), s.url),
                choices = {
                    { text = _("Use it"), callback = function() use(W, state, s) end },
                },
                nav = {{ text = _("Skip"), callback = function() state.catalog = nil W:skipStep() end }},
            }
        end
        local choices = {}
        local chosen = Library.settings().server
        for _i, s in ipairs(list) do
            table.insert(choices, {
                text = catalogName(s) .. (Library.isChosen(s, chosen) and "  ✓" or ""),
                callback = function() use(W, state, s) end,
            })
        end
        W:screen{
            heading = heading,
            text = _("Choose your library's catalog, from those in KOReader's OPDS catalog."),
            choices = choices,
            nav = {{ text = _("Skip"), callback = function() state.catalog = nil W:skipStep() end }},
        }
    end

    function step.summary(state)
        if not state.catalog then return nil end
        return T(_("Catalog: %1"), catalogName(state.catalog))
            .. (state.catalog_unchecked and (" " .. _("(not checked)")) or "")
    end

    function step.finish(state)
        if not state.catalog then return end
        Library.save("server", Library.serverChoice(state.catalog))
    end
    return step
end

local function folderStep()
    local step = { id = "athenaeum_folder" }
    function step.show(W, state)
        local folder = state.folder or Library.folder() or "/"
        W:screen{
            heading = _("Library folder"),
            text = T(_("Cloud books are listed, and downloaded to:\n%1\n\nBooks already in this folder (not its subfolders) are matched to the catalog, so they aren't listed twice."), folder),
            choices = {
                { text = _("Use this folder"), callback = function()
                    state.folder = folder
                    W:next()
                end },
                { text = _("Choose another…"), keep_open = true, callback = function()
                    local PathChooser = require("ui/widget/pathchooser")
                    UIManager:show(PathChooser:new{
                        select_directory = true,
                        select_file = false,
                        path = folder,
                        onConfirm = Guard.task("jobs", function(path)
                            state.folder = path
                            step.show(W, state)
                        end),
                    })
                end },
            },
        }
    end
    function step.summary(state)
        return state.folder and T(_("Library folder: %1"), state.folder) or nil
    end
    function step.finish(state)
        if state.folder and state.folder ~= Library.folder() then
            Library.save("folder", state.folder)
        end
    end
    return step
end

--- Athenæum's steps.
function Library.quickstartSteps()
    return { catalogStep(), folderStep() }
end

--- Whether Athenæum needs setting up: no catalog chosen, and the wizard
-- neither finished nor declined on this device. Never while the library is
-- off (no ZenOS): there's nothing to set up.
function Library.quickstartNeeded()
    if Library.isOff() then return false end
    return Library.settings().server == nil and not Library.settings().quickstart_done
end

local function concordanceSteps()
    local C = package.loaded["concordance/quickstart"]
    if type(C) == "table" and type(C.steps) == "function" then return C end
end

--- Runs the wizard. opts.from_menu: Athenæum's steps only, without the
-- welcome screen. Otherwise Athenæum's steps if needed, and Concordance's
-- if it's installed and needs them. While the library is off, only
-- Concordance's (it leaves its wizard to Athenæum whenever that's
-- installed), and the welcome screen says why Athenæum's are left out.
function Library.runQuickstart(opts)
    opts = opts or {}
    if opts.from_menu and Library.isOff() then
        QuickstartCore.notify(Library.offReason())
        return false
    end
    local C = not opts.from_menu and concordanceSteps() or nil
    local with_a = opts.from_menu or Library.quickstartNeeded()
    local with_c = C and C.needed() or false
    if not with_a and not with_c then return false end
    local steps, lines = {}, {}
    if with_a then
        for _i, s in ipairs(Library.quickstartSteps()) do table.insert(steps, s) end
        table.insert(lines, _("• Athenæum: your library's catalog, from KOReader's OPDS catalog, and the folder its books are listed in."))
    end
    if with_c then
        for _i, s in ipairs(C.steps()) do table.insert(steps, s) end
        table.insert(lines, _("• Concordance: the WebDAV server from Cloud storage that keeps your devices the same, and what to sync."))
    end
    local title = (with_a and with_c) and _("Set up Athenæum and Concordance")
        or with_a and _("Set up Athenæum") or _("Set up Concordance")
    local W = guarded(QuickstartCore.new{
        title = title,
        intro = _("This sets up:") .. "\n" .. table.concat(lines, "\n")
            .. (Library.isOff() and ("\n\n" .. Library.offReason()) or "")
            .. "\n\n" .. _("Nothing is saved until you tap Finish. Set up again later from each plugin's menu."),
        steps = steps,
        onDontAsk = function()
            if with_a then Library.save("quickstart_done", true) end
            if with_c then C.markDone() end
        end,
        onDone = function(state, skipped)
            if with_a then Library.save("quickstart_done", true) end
            if with_c then C.markDone() end
            if with_a and state.catalog and not skipped.athenaeum_catalog then
                Library.loadShowingProgress()
                Library.sync("quick")
            elseif with_a and state.folder then
                Library.load()
                if Library.server() then Library.sync("scan", true) end
            end
            if with_c and C.afterFinish then C.afterFinish(state, skipped) end
        end,
    })
    Library.quickstart = W
    return W:start(opts.from_menu)
end

local asked -- once per KOReader session
local RETRY_DELAY, RETRIES = 5, 6 -- s, times: while a message or question is up

--- At the file browser's start: the wizard, if something needs setting up.
-- Not over a message or question (a modal widget): then a little later.
function Library.maybeQuickstart(tries)
    if asked then return end
    local C = concordanceSteps()
    if not (Library.quickstartNeeded() or (C and C.needed())) then return end
    local FileManager = require("apps/filemanager/filemanager")
    if not FileManager.instance then return end
    local top = UIManager.getTopmostVisibleWidget and UIManager:getTopmostVisibleWidget()
    if top and top ~= FileManager.instance and top.modal then
        tries = (tries or 0) + 1
        if tries <= RETRIES then
            UIManager:scheduleIn(RETRY_DELAY, function()
                Guard.call("jobs", Library.maybeQuickstart, tries)
            end)
        end
        return
    end
    asked = true
    Library.runQuickstart()
end
