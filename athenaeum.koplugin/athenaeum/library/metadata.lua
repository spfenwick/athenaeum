--[[
Library: downloaded books shown with the catalog's metadata (see
library.lua).

A book edited in the catalog (CWA) keeps its old metadata in the copy
already downloaded. Rather than rewrite the file (its MD5 would change,
unjoining it from its sidecar and other versions), the library's books
are shown with the catalog's title, authors, series and tags under any
override made on a device (custom metadata, which Concordance syncs):
override, then catalog, then the file's own. Not the language (the
reader picks hyphenation by it, and the catalog may spell it otherwise),
nor the description (the listing has none). A series number only when
the catalog has one (Calibre-Web's feed has none): else the file's.

KOReader merges a book's custom metadata over its own in one place,
FileManagerBookInfo.extendProps(): the reader, CoverBrowser's cache (and
so ZenOS's groupings), history and search all go through it. The catalog
goes in there, under the custom metadata. CoverBrowser's cached rows,
extracted before the catalog was loaded or before it changed, are
brought up to date after each load (Library.refreshCatalogMetadata).
]]

local logger = require("logger")

local Guard = require("athenaeum/support/guard")
local ZenSource = require("athenaeum/zenos/zenos_source")
local Library = require("athenaeum/library")

local catalogIdForFile = Library.catalogIdForFile

local CATALOG_FIELDS = { "title", "authors", "series", "series_index", "keywords" }

local function joined(list)
    return type(list) == "table" and #list > 0 and table.concat(list, "\n") or nil
end

--- The catalog's metadata for a book file in the library folder, as
-- KOReader's book props: { title, authors, series, series_index, keywords },
-- only those the catalog has; nil for other files.
function Library.catalogProps(path)
    local id = type(path) == "string" and catalogIdForFile(path)
    local book = id and Library.catalogBook(id)
    if not book then return nil end
    local props = {}
    local function set(key, value)
        if value ~= nil and value ~= "" then props[key] = value end
    end
    set("title", book.title)
    set("authors", joined(book.authors))
    set("series", book.series)
    if book.series then set("series_index", tonumber(book.series_index)) end
    set("keywords", joined(book.tags))
    return next(props) and props or nil
end

function Library.installCatalogMetadataHook()
    if not Guard.ok("metadata") then return end
    local ok, BookInfo = pcall(require, "apps/filemanager/filemanagerbookinfo")
    if not ok or type(BookInfo) ~= "table" then return end
    Guard.hook("metadata", BookInfo, "extendProps", function(orig, original_props, filepath, ...)
        local catalog = Library.catalogProps(filepath)
        if not catalog then return orig(original_props, filepath, ...) end
        local props = {}
        for k, v in pairs(original_props or {}) do props[k] = v end
        for k, v in pairs(catalog) do props[k] = v end
        return orig(props, filepath, ...)
    end, "FileManagerBookInfo.extendProps")
end

-- A book's custom props (its overrides), or {}.
local function customProps(path)
    local DocSettings = require("docsettings")
    local file = DocSettings.findCustomMetadataFile and DocSettings:findCustomMetadataFile(path)
    if not file then return {} end
    local custom = DocSettings.openSettingsFile(file):readSetting("custom_props")
    return type(custom) == "table" and custom or {}
end

local function same(a, b)
    if type(a) == "number" or type(b) == "number" then return tonumber(a) == tonumber(b) end
    return a == b
end

--- Brings CoverBrowser's cached metadata of the library's books up to date
-- with the catalog (rows made before it was loaded, or before it changed),
-- and tells ZenOS of the books that changed. bim: BookInfoManager (tests).
-- cleared: the books the catalog has since dropped a value of
-- (Store:clearedMetadata), forgotten once done. The file's own value is
-- wanted again then, so CoverBrowser's row is deleted, and the file read
-- again. Only for those: a value the catalog never had is the file's own.
-- Returns the paths updated.
function Library.refreshCatalogMetadata(bim, cleared)
    cleared = cleared or {}
    if not Guard.ok("metadata") then return {} end
    local folder = Library.folder()
    if not folder or not next(Library.on_device or {}) then return {} end
    -- CoverBrowser's, once it's loaded (it isn't loaded for us).
    bim = bim or package.loaded["bookinfomanager"]
    if type(bim) ~= "table" or type(bim.setBookInfoProperties) ~= "function" then return {} end
    bim:openDbConnection()
    -- One query for the folder, rather than one per book. The library's
    -- books are all directly in it, and CoverBrowser has an index on directory.
    local rows = {}
    local stmt = bim.db_conn:prepare([[SELECT directory, filename, title, authors, series,
        series_index, keywords FROM bookinfo WHERE directory = ? AND in_progress = 0;]])
    stmt:bind((folder:gsub("/*$", "/")))
    local row = {}
    while stmt:step(row) do
        rows[row[1] .. row[2]] = { title = row[3], authors = row[4], series = row[5],
            series_index = row[6], keywords = row[7] }
    end
    stmt:close()
    local updated = {}
    for path in pairs(Library.on_device) do
        local have = rows[path]
        local catalog = have and Library.catalogProps(path)
        if catalog then
            local custom = customProps(path)
            local set, dropped
            local was_cleared = cleared[catalogIdForFile(path)]
            for _i, key in ipairs(CATALOG_FIELDS) do
                local want = custom[key] or catalog[key]
                if want ~= nil and not same(have[key], want) then
                    set = set or {}
                    set[key] = want
                end
                dropped = dropped or (was_cleared and want == nil and have[key] ~= nil)
            end
            if dropped then
                bim:deleteBookInfo(path)
                updated[#updated + 1] = path
            elseif set then
                bim:setBookInfoProperties(path, set)
                updated[#updated + 1] = path
            end
        end
    end
    if next(cleared) then
        -- Not possible just now (the database is in use): done again at the
        -- next load, which does no harm.
        local ok, err = pcall(Library.withStore, Library.server(),
            function(store) store:forgetClearedMetadata(cleared) end)
        if not ok then logger.warn("Athenaeum: forgetting cleared metadata:", err) end
    end
    if #updated > 0 then
        table.sort(updated)
        logger.info("Athenaeum: catalog metadata applied to", #updated, "downloaded books")
        ZenSource.changed(updated)
    end
    return updated
end
