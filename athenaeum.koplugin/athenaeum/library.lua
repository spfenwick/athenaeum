--[[
Ties the pieces together: settings, the catalog store, matching local
files, the virtual entries shown in the file browser, deletes and
downloads. The rest of Library is in library/, each file adding its
functions to this table (and loaded by this one, never on its own):
  jobs.lua         syncs, folder checks and cover downloads, in the
                   background, and when they run on their own
  concordance.lua  what Concordance knows of the books (status, rating,
                   last read), and what it's told of this device's files
  metadata.lua     downloaded books shown with the catalog's metadata
  menu.lua         the Tools menu, the Status page, the details sheet's
                   buttons
  quickstart.lua   the setup wizard's steps, and when it runs
Concordance finds this module as package.loaded["athenaeum/library"]: keep
its name.

Settings (settings/athenaeum/settings.lua for the folder, shared.lua for
the rest; see support/settings.lua):
  server     { url, username, title } of one of KOReader's OPDS catalogs:
             found by its URL (Library.normalUrl) and username; the title
             is for showing, and for asking about a catalog whose URL
             changed (Library.movedServer). Older choices have no title.
  folder     library folder (default: KOReader's download folder, else home)
  quick_sync  automatic quick sync, when the file browser opens, on wake-up
             and when Wi-Fi connects (only while Wi-Fi is on): "never" turns
             it off; anything else (older versions' "1h"... too) is on
  full_sync  scheduled full sync: "daily", "weekly" (default) or "never"; a
             quick sync that finds the book count changed runs one anyway
  badge_cloud  cloud badge on cloud-only books (default true)
  badge_downloaded  badge on downloaded catalog books (default false; was
             badge_local, renamed when the settings are opened)
  badge_noncloud  badge on books in the folder not in the catalog (default false)

The password stays in KOReader's OPDS settings and is read from there.
]]

local DataStorage = require("datastorage")
local Device = require("device")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = ffiutil.template

local Badge = require("athenaeum/zenos/badge")
local Covers = require("athenaeum/catalog/covers")
local Downloads = require("athenaeum/folder/downloads")
local ZenSource = require("athenaeum/zenos/zenos_source")
local Guard = require("athenaeum/support/guard")
local History = require("athenaeum/zenos/history")
local SleepCover = require("athenaeum/zenos/sleep_cover")
local Matcher = require("athenaeum/folder/matcher")
local Names = require("athenaeum/folder/names")
local Settings = require("athenaeum/support/settings")
local Store = require("athenaeum/catalog/store")
local Timing = require("athenaeum/support/timing")
local Virtual = require("athenaeum/zenos/virtual")

local Library = {
    job = nil,          -- running sync: { pid, fd, mode, started }
    last_result = nil,  -- last job's result table
    stats = {},         -- counts from the last load
    on_device = {},     -- path -> true: local files that are catalog books
    not_in_catalog = {}, -- path -> true: local files in the folder that aren't catalog books
}
-- The other files (required at the end) add to this table: they find it
-- here while it loads.
package.loaded["athenaeum/library"] = Library

--- Whether the whole library is off: the startup check failed (no ZenOS, or
-- one too old), or an error turned it off. Nothing is then loaded, synced or
-- set up; the menu, Status and updates still work.
function Library.isOff()
    return not Guard.ok("library")
end

--- Why, for a message.
function Library.offReason()
    if Guard.zenos_missing then
        return T(_("Athenæum needs ZenOS %1 or later. It's turned off."), Guard.ZENOS_VERSION)
    end
    return _("Athenæum is turned off after a KOReader or ZenOS change. See Athenæum → Status.")
end

-- Settings ----------------------------------------------------------------------

-- In settings/athenaeum/settings.lua and shared.lua (see support/settings.lua).
Library.settings, Library.save = Settings.all, Settings.save

-- The cover badges (zenos/badge.lua): each one's setting, its switch in
-- Badge, and whether it's on without a setting. The menu's items for them
-- are in library/menu.lua.
Library.BADGES = {
    { key = "badge_cloud", switch = "cloud_enabled", default = true },
    { key = "badge_downloaded", switch = "downloaded_enabled", default = false },
    { key = "badge_noncloud", switch = "noncloud_enabled", default = false },
}

--- Whether a badge (one of Library.BADGES) is on.
function Library.badgeOn(badge)
    local value = Library.settings()[badge.key]
    if badge.default then return value ~= false end
    return value == true
end

--- Turns Badge's switches on or off as the settings say.
function Library.applyBadges()
    for _i, badge in ipairs(Library.BADGES) do Badge[badge.switch] = Library.badgeOn(badge) end
end

--- Redraws the file browser after a badge setting changed (ZenOS repaints
-- its covers' badges).
function Library.repaint()
    ZenSource.badgesChanged()
    local FileManager = require("apps/filemanager/filemanager")
    if FileManager.instance then UIManager:setDirty(FileManager.instance, "ui") end
end

function Library.opdsServers()
    local path = DataStorage:getSettingsDir() .. "/opds.lua"
    local servers = LuaSettings:open(path):readSetting("servers") or {}
    local out = {}
    for _i, s in ipairs(servers) do
        if type(s) == "table" and type(s.url) == "string" and s.url ~= "" then
            table.insert(out, s)
        end
    end
    return out
end

--- A URL as compared: trimmed, without trailing slashes, its scheme and
-- host in lower case. Nil for one that isn't a string. (Concordance's
-- Plugin.normalAddress does the same for its WebDAV server.)
function Library.normalUrl(url)
    if type(url) ~= "string" then return nil end
    local u = url:gsub("^%s+", ""):gsub("%s+$", ""):gsub("/+$", "")
    local scheme, host, rest = u:match("^(%a[%w+.-]*://)([^/]*)(.*)$")
    if scheme then
        local userinfo, h = host:match("^(.*@)(.*)$")
        u = scheme:lower() .. (userinfo and userinfo .. h:lower() or host:lower()) .. rest
    end
    return u
end

--- Whether an OPDS catalog is the chosen one (a saved choice): the same URL
-- (Library.normalUrl) and username.
function Library.isChosen(s, chosen)
    return type(chosen) == "table" and Library.normalUrl(s.url) == Library.normalUrl(chosen.url)
        and (s.username or "") == (chosen.username or "")
end

--- What's saved for a chosen OPDS catalog: its URL as the catalog has it
-- (the catalog database and covers are named from it), username and title.
-- Never the password.
function Library.serverChoice(s)
    return { url = s.url, username = s.username, title = s.title }
end

--- The chosen OPDS catalog, with its password, or nil.
function Library.server()
    local chosen = Library.settings().server
    if type(chosen) ~= "table" then return nil end
    for _i, s in ipairs(Library.opdsServers()) do
        if Library.isChosen(s, chosen) then return s end
    end
end

--- When no OPDS catalog has the chosen one's URL and username, but exactly
-- one has its title: that catalog, to ask whether it's the same one at a
-- new address. Never used without asking. Nil for a choice without a title
-- (saved by an older version, until it's chosen again).
function Library.movedServer()
    local chosen = Library.settings().server
    if type(chosen) ~= "table" or type(chosen.title) ~= "string" or Library.server() then return nil end
    local found
    for _i, s in ipairs(Library.opdsServers()) do
        if s.title == chosen.title then
            if found then return nil end
            found = s
        end
    end
    return found
end

-- The library folder as it's set.
local function folderSetting()
    local folder = Library.settings().folder
        or G_reader_settings:readSetting("download_dir")
        or G_reader_settings:readSetting("home_dir")
    return folder and (folder:gsub("/+$", ""))
end

--- The library folder: its real path, as KOReader's file browser lists it
-- (through a symlink, such as Android's /sdcard, the cloud books would be in
-- a folder that's never shown). As it's set while it isn't there.
function Library.folder()
    local folder = folderSetting()
    return folder and ffiutil.realpath(folder) or folder
end

local function serverKey(server)
    return require("ffi/sha2").md5((server.url or "") .. "\0" .. (server.username or ""))
end

function Library.dbPath(server)
    local dir = DataStorage:getSettingsDir() .. "/athenaeum"
    util.makePath(dir)
    return dir .. "/" .. serverKey(server) .. ".sqlite3"
end

function Library.coversDir(server)
    return DataStorage:getSettingsDir() .. "/athenaeum/" .. serverKey(server) .. "-covers"
end

--- Why the catalog's database and covers can't be moved now: a job has
-- them open (a sync, or a cover download). Nil when they can.
function Library.catalogBusy()
    if Library.job then return "a sync is running" end
    if Covers.busy() or Covers.sleep_job then return "covers are being downloaded" end
end

-- Renames each { from, to } in order; if one fails, those done are put back.
-- Returns true, or false and an error.
local function renameAll(moves)
    for i, move in ipairs(moves) do
        local ok, err = os.rename(move[1], move[2])
        if not ok then
            for j = i - 1, 1, -1 do
                local back, berr = os.rename(moves[j][2], moves[j][1])
                if not back then logger.err("Athenaeum: couldn't put back", moves[j][1], berr) end
            end
            return false, tostring(err)
        end
    end
    return true
end

--- Moves the catalog database and covers kept for one catalog (a saved
-- choice, old) to another's (new: its URL changed), so the same library at
-- a new address keeps its books and covers. Not while a job runs (see
-- catalogBusy). Returns true, or false and why, with everything where it
-- was; a database already there for new is left alone (nothing is moved).
function Library.moveCatalog(old, new)
    local busy = Library.catalogBusy()
    if busy then return false, busy end
    local from, to = Library.dbPath(old), Library.dbPath(new)
    if from == to then return true end
    if lfs.attributes(to, "mode") then return false, "a catalog database is already there" end
    local moves = {}
    local covers_from, covers_to = Library.coversDir(old), Library.coversDir(new)
    if lfs.attributes(covers_from, "mode") == "directory" then
        lfs.rmdir(covers_to) -- only if it's there and empty
        if lfs.attributes(covers_to, "mode") then
            logger.warn("Athenaeum: covers already at", covers_to, "- not moved")
        else
            table.insert(moves, { covers_from, covers_to })
        end
    end
    if lfs.attributes(from, "mode") then
        -- Everything into the database file itself, so that nothing is lost
        -- without its -wal. One SQLite can't read is moved as it is.
        local done, err = Store.checkpoint(from)
        if done == false then return false, "the catalog database is in use" end
        if done == nil then logger.warn("Athenaeum: moving a catalog database that can't be read:", err) end
        for _i, ext in ipairs({ "-wal", "-shm", "-journal" }) do
            os.remove(to .. ext) -- a leftover would be applied to the moved database
            if lfs.attributes(from .. ext, "mode") then table.insert(moves, { from .. ext, to .. ext }) end
        end
        -- Last: cut short before this, the move can be done again.
        table.insert(moves, { from, to })
    end
    return renameAll(moves)
end

local function openStore(server)
    return Store.open(Library.dbPath(server), Device:canUseWAL())
end

-- Runs fn(store) with a catalog's database, closed even when fn fails.
local function withStore(server, fn)
    return Store.with(Library.dbPath(server), Device:canUseWAL(), fn)
end

-- Loading into the file browser --------------------------------------------------

-- ZenOS redraws the folder only when cloud books shown in it changed
-- (Virtual.notifyChanged tells it which).
local function showCatalog(folder, cloud)
    Virtual.setCatalog(folder, cloud)
    -- A refetched cover keeps its file name: don't show the old image.
    Virtual.forgetDecodedCovers()
end

--- Library.load() with a message up, for when it's slow (many cloud books
-- to list): closes the menu first, so the screen doesn't look stuck.
-- The message stays up through ZenOS's redraw of the library (on the next
-- tick, scheduled during the load, so it runs before the close), which
-- then shows no "Rebuilding library…" of its own: closing one message and
-- drawing another in the same place straight away races the e-ink
-- controller, which may still be reading that part of the screen.
function Library.loadShowingProgress(touchmenu_instance)
    if touchmenu_instance then touchmenu_instance:closeMenu() end
    if Library.isOff() then return end
    local InfoMessage = require("ui/widget/infomessage")
    local msg = InfoMessage:new{ text = _("Loading cloud books…"), dismissable = false }
    UIManager:show(msg)
    UIManager:forceRePaint()
    UIManager:yieldToEPDC()
    Virtual.progress_shown = true
    local ok, err = pcall(Library.load)
    if not ok then
        Virtual.progress_shown = false
        UIManager:close(msg)
        error(err, 0)
    end
    UIManager:nextTick(function()
        Virtual.progress_shown = false
        UIManager:close(msg)
    end)
end

-- path -> catalog ID for the library's files of catalog books (matched files
-- and second copies), built when first needed from the matches it names;
-- nil after they change in place (unmatch, restoreMatched).
-- Lookups over the loaded catalog, built when first needed and again
-- once Library.catalog, matched or copies is a new table (each load makes
-- new ones). unmatch() and restoreMatched() change matched in place, so
-- they drop it (lookups = nil).
--   book      id -> catalog book
--   lower     lowercase id -> true
--   file      path -> id: matched files and second copies
--   matched   path -> id: matched files only
local lookups, lookups_of = nil, {}
local function lookup()
    if lookups and lookups_of[1] == Library.catalog and lookups_of[2] == Library.matched
            and lookups_of[3] == Library.copies then
        return lookups
    end
    local l = { book = {}, lower = {}, file = {}, matched = {} }
    for _i, b in ipairs(Library.catalog or {}) do
        l.book[b.id] = b
        l.lower[b.id:lower()] = true
    end
    for path, id in pairs(Library.copies or {}) do l.file[path] = id end
    for id, path in pairs(Library.matched or {}) do
        l.file[path] = id
        l.matched[path] = id
    end
    lookups, lookups_of = l, { Library.catalog, Library.matched, Library.copies }
    return l
end

--- The catalog book with this ID (as last loaded), or nil.
function Library.catalogBook(id)
    return lookup().book[id]
end

--- Whether the catalog (as last read) has a book with this ID, in any case.
function Library.inCatalog(id)
    return type(id) == "string" and lookup().lower[id:lower()] == true
end

--- The catalog ID of a file in the library folder (a matched file or a
-- second copy), or nil.
local function catalogIdForFile(path)
    if not (Library.on_device and Library.on_device[path]) then return nil end
    return lookup().file[path]
end

--- The catalog books not on the device (shown as cloud books).
local function cloudBooks(books, matched)
    local cloud = {}
    for _i, b in ipairs(books or {}) do
        if not matched[b.id] then cloud[#cloud + 1] = b end
    end
    return cloud
end

-- What a load depends on, besides the catalog and the folder's files.
local function loadKey(server, folder)
    return table.concat({ server and server.url or "", server and server.username or "",
        folder or "" }, "\0")
end

-- Up to 0.90.6 a library folder set as a symlink wasn't resolved: what was
-- saved then has paths through it. The path in the folder's real path, or
-- nil for any other path.
local function throughLink(path, folder)
    local set = folderSetting()
    if set ~= folder and type(path) == "string" and path:sub(1, #set + 1) == set .. "/" then
        return folder .. path:sub(#set + 1)
    end
end

-- The files' details (Store:localFiles) by their real paths; the next scan
-- saves them so.
local function resolveFiles(files, folder)
    if folderSetting() == folder then return files end
    local out = {}
    for path, info in pairs(files) do
        local real = throughLink(path, folder)
        if not real then out[path] = info elseif not files[real] then out[real] = info end
    end
    return out
end

-- The history's entries for cloud books move to their real paths.
local function resolveHistory(folder)
    if folderSetting() == folder then return end
    local moves, seen = {}, {}
    local function add(entries)
        for _i, e in ipairs(entries or {}) do
            local real = type(e) == "table" and not seen[e.file] and throughLink(e.file, folder)
            if real then
                seen[e.file] = true
                moves[#moves + 1] = { e.file, real }
            end
        end
    end
    add(Library.settings().history_cloud)
    add(require("readhistory").hist)
    Library.booksMoved(moves)
end

--- Reads the catalog, matches local files, and updates the cloud books shown.
-- Does nothing while the library is off.
function Library.load()
    if Library.isOff() then return end
    local server, folder = Library.server(), Library.folder()
    Library.loaded_key = nil -- set once loaded
    Library.applyBadges()
    if not server or not folder then
        Library.stats = {}
        Library.catalog = {}
        Library.matched, Library.on_device, Library.not_in_catalog = {}, {}, {}
        Library.copies = {}
        Library.by_title, Library.file_info = {}, {}
        Covers.configure(nil)
        Virtual.covers_dir = nil
        showCatalog(folder, {})
        Guard.call("history", History.reconcile)
        Library.loaded_key = loadKey(server, folder)
        return
    end
    local t_load = Timing.start()
    local covers_dir = Library.coversDir(server)
    Covers.configure{ server = server, db_path = Library.dbPath(server), dir = covers_dir,
        wal = Device:canUseWAL() }
    local t0 = Timing.start()
    local books, counts, files, unnamed, cleared
    withStore(server, function(store)
        books, counts = store:listing()
        files = resolveFiles(store:localFiles(), folder)
        unnamed = store:unnamedFormats()
        cleared = store:clearedMetadata()
    end)
    Virtual.covers_dir = covers_dir -- covers are covers_dir/cover_file (Virtual.coverPath)
    Timing.record("catalog: read database", Timing.since(t0), #books .. " books")
    t0 = Timing.start()
    local matched, unmatched, by_title, copies, file_names = Matcher.match(folder, files, books)
    Timing.record("catalog: match local files", Timing.since(t0))
    local renamed = Library.nameBooks(server, books, matched, file_names, unnamed)
    local cloud = cloudBooks(books, matched)
    Library.catalog = books -- every catalog book, in the database's order
    Library.matched = matched
    Library.copies = copies or {}
    Library.by_title = by_title
    Library.file_info = files
    Library.on_device = {}
    for _id, path in pairs(matched) do Library.on_device[path] = true end
    -- A second copy of a catalog book is a catalog book's file too.
    for path in pairs(copies or {}) do Library.on_device[path] = true end
    Library.not_in_catalog = {}
    for _i, path in ipairs(unmatched) do Library.not_in_catalog[path] = true end
    Library.stats = {
        catalog = #books, cloud = #cloud, on_device = #books - #cloud,
        unmatched_files = #unmatched,
        covers = counts.downloaded, covers_available = counts.with_cover, covers_failed = counts.failed,
    }
    logger.info("Athenaeum: loaded", Library.stats)
    t0 = Timing.start()
    showCatalog(folder, cloud)
    Guard.call("history", resolveHistory, folder)
    Library.followRenames(folder, renamed)
    Guard.call("history", History.reconcile)
    -- The catalog's books (and their full-size cover links) are known now.
    Guard.call("sleep", SleepCover.update)
    Timing.record("catalog: show in folder", Timing.since(t0))
    Timing.record("catalog: load", Timing.since(t_load),
        string.format("%d cloud books, %d on this device", #cloud, #books - #cloud))
    Library.loaded_key = loadKey(server, folder)
    -- Downloaded books shown with the catalog's metadata (cached rows made
    -- before it was loaded, or before it changed).
    if not Library.fixture then Guard.call("metadata", Library.refreshCatalogMetadata, nil, cleared) end
end

--- Gives catalog books their file names (names.lua) and stores the ones
-- that changed: new books, books on the device under another name, and
-- books whose name a file took. unnamed: { [id] = formats } of the books
-- without one. Returns the changes.
function Library.nameBooks(server, books, matched, file_names, unnamed)
    local t0 = Timing.start()
    local changes = Names.assign(books, matched, file_names, {
        base = Downloads.baseStem,
        suffix = function(book) return Downloads.defaultSuffix(unnamed[book.id]) end,
    })
    if #changes > 0 then
        local ok, err = pcall(withStore, server, function(store) store:setFileNames(changes) end)
        if not ok then logger.warn("Athenaeum: storing file names:", err) end
        logger.info("Athenaeum: named", #changes, "books")
    end
    Timing.record("catalog: name books", Timing.since(t0), #changes .. " changed")
    return changes
end

--- Catalog books' paths changed (docs/STABLE_PATHS_PLAN.md: another format
-- downloaded, a file renamed outside KOReader, one of two copies deleted,
-- a file taking a cloud book's name): { { old, new }, … }. Their history
-- and collection entries follow them, and ZenOS is told both paths
-- changed (its open views are rebuilt). Collections move only to a file:
-- KOReader's collections can't hold a path without one (they drop it when
-- read).
function Library.booksMoved(moves)
    if type(moves) ~= "table" or #moves == 0 then return end
    Guard.call("history", History.moved, moves)
    local ReadCollection = require("readcollection")
    local paths = {}
    for _i, m in ipairs(moves) do
        local old, new = m[1], m[2]
        if type(old) == "string" and type(new) == "string" and old ~= new then
            if lfs.attributes(new, "mode") == "file" then
                local ok, err = pcall(ReadCollection.updateItem, ReadCollection, old, new)
                if not ok then logger.warn("Athenaeum: moving collection entries:", err) end
            end
            paths[#paths + 1] = old
            paths[#paths + 1] = new
        end
    end
    if #paths > 0 then ZenSource.changed(paths) end
end

--- The books nameBooks() gave another name (a file took a cloud book's
-- name, or a book's file has a new one): their entries follow them.
function Library.followRenames(folder, changes)
    local moves = {}
    for _i, c in ipairs(changes or {}) do
        if c.old_stem and c.old_ext then
            local old = folder .. "/" .. Names.join(c.old_stem, c.old_ext)
            local new = Library.matched[c.id] or folder .. "/" .. Names.join(c.stem, c.ext)
            if old ~= new then moves[#moves + 1] = { old, new } end
        end
    end
    Library.booksMoved(moves)
end

-- Deleting a downloaded book makes it a cloud book again. KOReader sends no
-- event for deletions, so its two delete functions are wrapped; the catalog
-- is reloaded (matching looks at the files actually in the folder) after
-- KOReader's own refresh.
local function under(path, folder)
    return path == folder or path:sub(1, #folder + 1) == folder .. "/"
end

local function inLibrary(path)
    local folder = Library.folder()
    return type(path) == "string" and folder ~= nil and under(path, folder)
end

-- The path as the library has it (Library.folder() is a real path, as are
-- those KOReader's deletes pass), also when it's given through the symlink
-- the folder is set as; nil when it isn't in the library folder.
local function libraryPath(path)
    if type(path) ~= "string" then return nil end
    if inLibrary(path) then return path end
    local set = folderSetting()
    if set and under(path, set) then return Library.folder() .. path:sub(#set + 1) end
end

-- After a delete, ZenOS is told of the deleted files once the catalog is
-- reloaded. It redraws the library folder once more, after the redraw of
-- whoever deleted the file (scheduled before this runs): on a Kobo that
-- one could still show the folder without the book's cloud entry, which
-- only came back on leaving and reopening the folder. Home forgets them
-- too: its rows show the deleted file until then.
local reload_scheduled = false
local deleted_paths = {}
local function reloadSoon(after_delete, paths)
    if Library.fixture then return end
    for _i, path in ipairs(paths or {}) do deleted_paths[#deleted_paths + 1] = path end
    if reload_scheduled then return end
    reload_scheduled = true
    UIManager:nextTick(function()
        reload_scheduled = false
        Guard.call("jobs", Library.load)
        if after_delete then
            local home_paths = deleted_paths
            deleted_paths = {}
            ZenSource.changed(home_paths)
        end
    end)
end

-- After a delete: ZenOS's open views (Home, Authors, Series, ...) show the
-- deleted files' books as cloud books, at the same paths. Told before the
-- caller redraws: ZenOS takes a deleted file out of its open group views
-- otherwise, until it next rebuilds them.
local function tellDeleted(changed)
    local paths = {}
    for path in pairs(changed) do paths[#paths + 1] = path end
    if #paths == 0 then return paths end
    ZenSource.changed(paths)
    return paths
end

--- The catalog ID of a downloaded book's file, or nil.
local function idForPath(path)
    return lookup().matched[path]
end

--- Shows these deleted files' catalog books as cloud books straight away,
-- before the file browser lists the folder again, so they don't vanish
-- until the reload after the delete puts them back. The listing isn't
-- redrawn here: whoever deleted the files does that. Returns the
-- { path = id } changed, for undoing with restoreMatched().
function Library.unmatch(paths)
    local changed = {}
    for _i, path in ipairs(paths) do
        local id = idForPath(path)
        if id then
            Library.matched[id] = nil
            Library.on_device[path] = nil
            changed[path] = id
        end
    end
    lookups = nil
    if next(changed) == nil or not Library.catalog then return changed end
    -- As Library.load() builds it, so the reload finds nothing new to show.
    Virtual.setCatalog(Library.folder(), cloudBooks(Library.catalog, Library.matched))
    return changed
end

--- Undoes unmatch() for files that weren't deleted after all.
function Library.restoreMatched(changed)
    local any = false
    for path, id in pairs(changed) do
        if require("libs/libkoreader-lfs").attributes(path, "mode") == "file" then
            Library.matched[id] = path
            Library.on_device[path] = true
            any = true
        end
    end
    lookups = nil
    if any then Virtual.setCatalog(Library.folder(), cloudBooks(Library.catalog, Library.matched)) end
end

--- Where this device has the catalog book with one of these UUIDs (its
-- file, or its cloud entry), or nil. Used by Concordance for the history.
function Library.pathForUuids(uuids)
    return History.pathForUuids(uuids)
end

-- For the other files.
Library.openStore, Library.withStore, Library.showCatalog = openStore, withStore, showCatalog
Library.catalogIdForFile, Library.loadKey = catalogIdForFile, loadKey

function Library.installHistory()
    History.install{
        matched = function() return Library.matched end,
        save = Library.save,
        saved = function() return Library.settings().history_cloud end,
        set_aside = function() return Library.settings().history_cloud_set_aside end,
    }
    Guard.call("sleep", SleepCover.install, {
        state = function(id) return Library.bookState and Library.bookState(id) end,
    })
end

function Library.installDeleteHooks()
    local FileManager = require("apps/filemanager/filemanager")
    -- The caller redraws the listing after deleteFile() returns: the book's
    -- cloud entry is back by then.
    -- The book keeps its history entry: it's a cloud entry again at the
    -- same path (History.keep, afterDelete), before the caller redraws, so a
    -- "last read" sort keeps the book in its place.
    Guard.hook("delete", FileManager, "deleteFile", function(orig, self, file, ...)
        local path = libraryPath(file)
        local kept = path and idForPath(path) and History.keep({ path }) or {}
        local ok = orig(self, file, ...)
        if ok and path and not Virtual.isVirtual(path) then
            local changed = Library.unmatch({ path })
            Guard.call("history", History.afterDelete, kept)
            tellDeleted(changed)
            reloadSoon(true, { path })
        end
        return ok
    end, "FileManager:deleteFile")
    -- deleteSelectedFiles() redraws the listing itself, so the cloud entries
    -- go back first; those for files it couldn't delete are taken out again.
    Guard.hook("delete", FileManager, "deleteSelectedFiles", function(orig, self, ...)
        local paths = {}
        for path in pairs(self.selected_files or {}) do
            paths[#paths + 1] = libraryPath(path)
        end
        local books = {}
        for _i, path in ipairs(paths) do
            if idForPath(path) then books[#books + 1] = path end
        end
        local kept = History.keep(books)
        local changed = #paths > 0 and Library.unmatch(paths) or {}
        local r = orig(self, ...)
        Library.restoreMatched(changed)
        if #paths > 0 then
            local gone = {}
            for path, id in pairs(changed) do
                if not Library.matched[id] then gone[path] = id end
            end
            Guard.call("history", History.afterDelete, kept)
            reloadSoon(true, tellDeleted(gone))
        end
        return r
    end, "FileManager:deleteSelectedFiles")
end

--- Full details for the details sheet (summary, formats...).
function Library.bookDetails(id)
    local server = Library.server()
    if not server then return nil end
    return withStore(server, function(store) return store:getBook(id) end)
end

--- A notification (shown even with KOReader's notifications off).
function Library.notify(text)
    local Notification = require("ui/widget/notification")
    Notification:notify(text, Notification.SOURCE_ALWAYS_SHOW)
end
local notify = Library.notify

-- Downloading --------------------------------------------------------------------

--- Downloads a cloud book into the library folder. opts: { ext = format to
-- use (default: the best one), open = open it when done }.
function Library.download(id, opts)
    if Library.syncOff(false) then return false end
    opts = opts or {}
    local server, folder = Library.server(), Library.folder()
    local book = server and Library.bookDetails(id)
    if not (book and folder) then return false end
    local choices = Downloads.choices(book.formats)
    local format = choices[1]
    for _i, c in ipairs(choices) do
        if c.ext == opts.ext then format = c end
    end
    if not format then
        notify(T(_("Athenæum: no downloadable format for %1."), book.title or id))
        return false
    end
    if Downloads.isQueued(id) then
        notify(T(_("Athenæum: already downloading %1."), book.title or id))
        return false
    end
    local url = require("athenaeum/catalog/sync").resolve(server.url, format.href)
    local function go()
        -- Tapped again while Wi-Fi was connecting: each tap ends up here.
        if Downloads.isQueued(id) then return end
        local name = Library.downloadName(id, book, format.ext, folder)
        local path = folder .. "/" .. name
        notify(T(_("Downloading %1…"), book.title or name))
        Downloads.start{
            server = server, url = url, path = path, book = book,
            on_done = function(result) Library.downloaded(book, result, opts) end,
        }
    end
    local NetworkMgr = require("ui/network/manager")
    NetworkMgr:runWhenConnected(go)
    return true
end

--- Where a download goes: the cloud entry's path, with the format's suffix
-- if it isn't the one the book's name has; else (a file there meanwhile,
-- or no name) a new name, as KOReader's OPDS downloads are named.
function Library.downloadName(id, book, ext, folder)
    local named = Virtual.by_id[id]
    if named and named.file_stem then
        local suffix = Downloads.suffix(ext)
        if named.file_ext and named.file_ext:lower() == suffix then suffix = named.file_ext end
        local name = Names.join(named.file_stem, suffix)
        if not require("libs/libkoreader-lfs").attributes(folder .. "/" .. name) then return name end
    end
    return Downloads.fileName(book, ext, folder)
end

function Library.downloaded(book, result, opts)
    if result.error then
        Timing.record("download: failed", result.ms or 0, book.title)
        UIManager:show(require("ui/widget/infomessage"):new{
            text = T(_("Couldn't download %1:\n%2"), book.title or book.id, result.error),
        })
        return
    end
    local attr = Downloads.finish(result.path, book)
    Timing.record("download: book", result.ms or 0,
        string.format("%.1f MB, %s", (result.size or 0) / 1048576, result.path:match("[^/]+$")))
    -- Link the file to the catalog book now, rather than when the folder is
    -- next checked, so its cloud entry goes away at once.
    local server = Library.server()
    if server and attr then
        withStore(server, function(store)
            store:setLocalFile(result.path, {
                mtime = attr.modification, size = attr.size, uuids = { book.id:lower() },
                title = book.title, authors = book.authors, md5 = Matcher.partialMD5(result.path),
            })
            -- The file has the server's current cover; the cover kept for the
            -- cloud entry (shown again if the book is deleted) may be older.
            store:markCoversStale({ book.id })
        end)
    end
    local entry = Virtual.by_id[book.id]
    local cloud_path = entry and entry.path
    Library.load() -- redraws the library folder if it's shown
    local loaded = Library.catalogBook(book.id)
    if loaded and loaded.cover_stale then Covers.request({ loaded }) end
    if cloud_path == result.path then
        -- Other views listing the book (Home, Authors, Series, ...) show the
        -- file. (At another path, when a file had the book's name: the load
        -- gave the book the file's name, and booksMoved told them.)
        ZenSource.changed({ cloud_path })
    end
    -- Concordance reads the new file's identity before it's first opened, so
    -- other versions' highlights, status... apply at once.
    local Identity = Library.identity()
    if Identity and type(Identity.fileAdded) == "function" then
        local t0 = Timing.start()
        Identity.fileAdded(result.path)
        Timing.record("download: book identity", Timing.since(t0), result.path:match("[^/]+$"))
    end
    notify(T(_("Downloaded %1."), book.title or book.id))
    if opts.open then
        local FileManager = require("apps/filemanager/filemanager")
        if FileManager.instance then
            require("apps/filemanager/filemanagerutil").openFile(FileManager.instance, result.path)
        else
            require("apps/reader/readerui"):showReader(result.path)
        end
    end
end

-- The rest of Library.
require("athenaeum/library/jobs")
require("athenaeum/library/concordance")
require("athenaeum/library/metadata")
require("athenaeum/library/menu")
require("athenaeum/library/quickstart")

-- How the other modules reach the library: they're given these hooks
-- rather than requiring it.
Virtual.canFetchCovers = Covers.canFetch
Virtual.requestCovers = Covers.request
Virtual.coversBusy = Covers.busy
Virtual.stateText = Library.cloudStateText
Virtual.detailsButtons = function(...)
    return Guard.wrapCallbacks(Library.detailsButtons(...))
end
Covers.current = function(book) return Virtual.by_id[book.id] end
-- ZenOS's cached covers for these books are stale once theirs arrive.
Covers.on_arrived = function(books)
    local paths = {}
    for _i, b in ipairs(books) do
        if b.path then paths[#paths + 1] = b.path end
    end
    if #paths > 0 then ZenSource.changed(paths) end
end
Badge.isDownloaded = function(path) return Library.on_device[path] == true end
Badge.isNonCloud = function(path) return Library.not_in_catalog[path] == true end
Badge.isCloud = function(path) return Virtual.by_path[path] ~= nil end
ZenSource.state = Library.zenosState
ZenSource.history = Library.pendingHistory

return Library
