--[[
Athenaeum: every book in your OPDS library (Calibre-Web / Calibre-Web
Automated) is listed in your library folder, downloaded or not. Runs under
ZenOS only (4.5.0 or later, for its book sources).

Tools → Athenaeum: choose the catalog (one of the OPDS plugin's
catalogs), the folder, and sync.

For tests: settings/athenaeum/fixture.lua, if present, replaces the
catalog with a fixed list of books and no syncing.
]]

local DataStorage = require("datastorage")
local Dispatcher = require("dispatcher")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")
local Virtual = require("athenaeum/zenos/virtual")
local Library = require("athenaeum/library")
local Updater = require("athenaeum/support/updater")

local Athenaeum = WidgetContainer:extend{
    name = "athenaeum",
    is_doc_only = false,
}

local function fixturePath()
    local path = DataStorage:getSettingsDir() .. "/athenaeum/fixture.lua"
    local lfs = require("libs/libkoreader-lfs")
    return lfs.attributes(path, "mode") == "file" and path or nil
end

local function loadFixture()
    local path = fixturePath()
    if not path then return end
    local ok, data = pcall(dofile, path)
    if ok and type(data) == "table" then return data end
    logger.warn("Athenaeum: can't load test catalog", path, data)
end

function Athenaeum:onDispatcherRegisterActions()
    Dispatcher:registerAction("athenaeum_sync", {
        category = "none", event = "AthenaeumSync", title = _("Athenæum: quick sync"),
        general = true,
    })
end

-- Whether the library runs: not without ZenOS (or with an old one), after
-- another failed startup check, or once an error turned it off. Then the
-- plugin is only its menu (Status, updates) and Concordance's setup wizard.
local function libraryOn()
    return require("athenaeum/support/guard").ok("library")
end

function Athenaeum:init()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    local first = not Virtual.installed
    if first then
        Virtual.details = Library.bookDetails
        if not Virtual.install() then
            local Guard = require("athenaeum/support/guard")
            if Guard.zenos_missing then
                local UIManager = require("ui/uimanager")
                UIManager:nextTick(function()
                    UIManager:show(require("ui/widget/infomessage"):new{
                        text = require("ffi/util").template(
                            _("Athenæum needs ZenOS %1 or later. It's turned off."), Guard.ZENOS_VERSION),
                    })
                end)
            end
        end
        if libraryOn() then
            Library.installDeleteHooks()
            Library.installCatalogMetadataHook()
            Library.installHistory()
        end
    end
    -- Not in tests: an update prompt would get in their way.
    if not fixturePath() then Updater.scheduleCheck(self) end
    if self.ui.document then return end -- reader: menu only
    local fixture = loadFixture()
    if fixture then
        if not libraryOn() then return end
        Virtual.details = nil
        Library.fixture = true -- the catalog never changes
        Virtual.setCatalog(fixture.library_dir or G_reader_settings:readSetting("home_dir"),
            fixture.books)
        return
    end
    if not libraryOn() then
        -- Concordance leaves the wizard to us whenever Athenæum is loaded.
        Library.scheduleQuickstart()
        return
    end
    require("athenaeum/support/guard").call("jobs", Library.onFileManagerReady)
end

function Athenaeum:addToMainMenu(menu_items)
    menu_items.athenaeum = Library.menuItems(self)
end

function Athenaeum:onNetworkConnected()
    if not self.ui.document and libraryOn() then
        require("athenaeum/support/guard").call("jobs", Library.onNetworkConnected)
    end
end

function Athenaeum:onResume()
    if not self.ui.document and libraryOn() then
        require("athenaeum/support/guard").call("jobs", Library.onResume)
    end
end

function Athenaeum:onAthenaeumSync()
    if libraryOn() then
        require("athenaeum/support/guard").call("jobs", Library.sync, "quick")
    else
        Library.notifyOff()
    end
    return true
end

return Athenaeum
