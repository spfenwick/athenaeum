--[[
Tests for athenaeum.koplugin. This file sets up KOReader, a fake ZenOS
and the shared helpers (a fake Calibre-Web server, test books and EPUBs),
checks every module loads, then runs the tests in test_catalog.lua,
test_folder.lua, test_support.lua, test_zenos.lua and test_library.lua (one
per folder of the plugin). Runs in KOReader's own LuaJIT (for SQLite,
libarchive, luxl):

    tests/athenaeum/run_tests.sh
]]

local REPO, TMP = arg[1], arg[2]
assert(REPO and TMP, "usage: test_athenaeum.lua <repo> <tmpdir>")

require("setupkoenv")
G_defaults = require("luadefaults"):open()
G_reader_settings = require("luasettings"):open(TMP .. "/settings.reader.lua")
-- As reader.lua does at startup (needed to draw icons).
require("document/canvascontext"):init(require("device"))
package.path = REPO .. "/athenaeum.koplugin/?.lua;" .. package.path

-- ZenOS's book sources (common/book_sources.lua), which the plugin needs:
-- records what the plugin registers and reports.
local ZenOS = { sources = {}, changes = {}, history_changes = {}, moves = {}, integrated = 0, home_on_top = false }
package.loaded["common/book_sources"] = {
    register = function(id, source) ZenOS.sources[id] = source return true end,
    changed = function(paths) table.insert(ZenOS.changes, paths or false) end,
    historyChanged = function(paths) table.insert(ZenOS.history_changes, paths or false) end,
    moved = function(old, new) table.insert(ZenOS.moves, { old, new }) return true end,
    isHomeOnTop = function() return ZenOS.home_on_top end,
    bookInfo = function() end,
    listingKey = function() end,
    badge = function() end,
    installMetadataIntegration = function() ZenOS.integrated = ZenOS.integrated + 1 return true end,
    booksWithoutFile = function() return {} end,
    isLibraryBook = function() return false end,
    searchResults = function(_searcher, _root, _text, _found) return {} end,
}

-- Its folder, where the plugin reads its version.
function ZenOS.setVersion(version)
    local f = assert(io.open(TMP .. "/zenos.koplugin/_meta.lua", "w"))
    f:write(version and string.format("return { version = %q }\n", version) or "return {}\n")
    f:close()
end
package.loaded["common/plugin_root"] = TMP .. "/zenos.koplugin"

local lfs = require("libs/libkoreader-lfs")
assert(lfs.mkdir(TMP .. "/zenos.koplugin"))
ZenOS.setVersion("4.5.0")
local Feed = require("athenaeum/catalog/feed")
local Store = require("athenaeum/catalog/store")
local Sync = require("athenaeum/catalog/sync")
local Matcher = require("athenaeum/folder/matcher")
local Virtual = require("athenaeum/zenos/virtual")
local Covers = require("athenaeum/catalog/covers")
local Downloads = require("athenaeum/folder/downloads")

local failures, checks = 0, 0
local function check(cond, msg)
    checks = checks + 1
    if not cond then
        failures = failures + 1
        io.stderr:write("FAIL: " .. msg .. "\n")
    end
    return cond
end

local function eq(a, b, msg)
    return check(a == b, msg .. ": expected " .. tostring(b) .. ", got " .. tostring(a))
end

local function esc(s)
    return (s:gsub("[&<>\"]", { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }))
end

-- Every module loads (catches mistakes in code that only runs at load time) ------------

do
    -- library first: its parts (library/…) are loaded by it, never on their own.
    for _i, name in ipairs({ "library", "library/jobs", "library/concordance", "library/metadata", "library/menu",
            "library/quickstart",
            "catalog/covers", "catalog/feed", "catalog/http", "catalog/store", "catalog/sync",
            "folder/downloads", "folder/matcher", "folder/names",
            "zenos/badge", "zenos/details", "zenos/history", "zenos/sleep_cover", "zenos/virtual", "zenos/zenos_source",
            "support/guard", "support/quickstartcore", "support/settings", "support/subprocess", "support/timing", "support/updater",
            "support/updatecore" }) do
        local ok, err = pcall(require, "athenaeum/" .. name)
        check(ok, "module " .. name .. " loads: " .. tostring(err))
    end
    local chunk, err = loadfile(REPO .. "/athenaeum.koplugin/main.lua")
    check(chunk ~= nil, "main.lua parses: " .. tostring(err))
    local ok, plugin = pcall(chunk)
    check(ok and type(plugin) == "table" and plugin.name == "athenaeum", "main.lua loads: " .. tostring(plugin))
end

-- A fake Calibre-Web OPDS server -------------------------------------------------

local ORIGIN = "https://cwa.test"

local Server = {}
Server.__index = Server

function Server.new(books, page_size)
    return setmetatable({ books = books, page_size = page_size or 3, fail = {}, log = {} }, Server)
end

local function feedXml(self_href, entries, next_href)
    local out = { '<?xml version="1.0" encoding="UTF-8"?>',
        '<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dcterms="http://purl.org/dc/terms/">',
        '<id>urn:uuid:feed</id><title>Test</title>',
        '<link rel="self" href="' .. esc(self_href) .. '" type="application/atom+xml"/>',
        '<link rel="start" href="/opds" type="application/atom+xml"/>' }
    if next_href then
        table.insert(out, '<link rel="next" title="Next" href="' .. esc(next_href) .. '" type="application/atom+xml"/>')
    end
    for _i, e in ipairs(entries) do table.insert(out, e) end
    table.insert(out, "</feed>")
    return table.concat(out, "\n")
end

local function navEntry(title, href)
    return "<entry><title>" .. esc(title) .. "</title><id>" .. esc(href) .. "</id>"
        .. '<link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="' .. esc(href) .. '"/></entry>'
end

local function bookEntry(b)
    local parts = { "<entry>", "<title>" .. esc(b.title) .. "</title>",
        "<id>urn:uuid:" .. b.uuid .. "</id>",
        "<updated>" .. os.date("!%Y-%m-%dT%H:%M:%S+00:00", b.added) .. "</updated>" }
    for _i, a in ipairs(b.authors) do
        table.insert(parts, "<author><name>" .. esc(a) .. "</name></author>")
    end
    table.insert(parts, "<published>" .. (b.year and (b.year .. "-05-01") or "101-01-01") .. "T00:00:00+00:00</published>")
    table.insert(parts, "<dcterms:language>eng</dcterms:language>")
    for _i, t in ipairs(b.tags or {}) do
        table.insert(parts, '<category scheme="http://www.bisg.org/standards/bisac_subject/index.html" term="'
            .. esc(t) .. '" label="' .. esc(t) .. '"/>')
    end
    if b.pages then
        table.insert(parts, '<category scheme="custom_column:Pages" term="Pages" label="' .. b.pages .. '"/>')
    end
    if b.summary then table.insert(parts, "<summary>" .. esc(b.summary) .. "</summary>") end
    local cover = b.cover_href or ("/opds/cover/" .. b.id)
    table.insert(parts, '<link type="image/jpeg" href="' .. cover .. '" rel="http://opds-spec.org/image"/>')
    table.insert(parts, '<link type="image/jpeg" href="' .. cover .. '" rel="http://opds-spec.org/image/thumbnail"/>')
    table.insert(parts, '<link rel="http://opds-spec.org/acquisition" href="/opds/download/' .. b.id
        .. '/' .. (b.format or "epub") .. '/" length="' .. (b.size or 1000) .. '" type="application/'
        .. ((b.format or "epub") == "pdf" and "pdf" or "epub+zip") .. '"/>')
    table.insert(parts, "</entry>")
    return table.concat(parts)
end

local function paged(self, path, items, render)
    local offset = tonumber(path:match("offset=(%d+)")) or 0
    local base = path:gsub("%?.*$", "")
    local entries = {}
    for i = offset + 1, math.min(offset + self.page_size, #items) do
        table.insert(entries, render(items[i]))
    end
    local next_href = offset + self.page_size < #items
        and (base .. "?offset=" .. (offset + self.page_size)) or nil
    return feedXml(path, entries, next_href)
end

function Server:sorted(by)
    local list = {}
    for _i, b in ipairs(self.books) do table.insert(list, b) end
    if by == "title" then
        table.sort(list, function(a, b) return a.title < b.title end)
    else
        table.sort(list, function(a, b) return a.added > b.added end)
    end
    return list
end

function Server:seriesList()
    local names, members = {}, {}
    for _i, b in ipairs(self.books) do
        if b.series then
            if not members[b.series] then
                members[b.series] = {}
                table.insert(names, b.series)
            end
            table.insert(members[b.series], b)
        end
    end
    table.sort(names)
    for _i, name in ipairs(names) do
        table.sort(members[name], function(a, b) return a.series_index < b.series_index end)
    end
    return names, members
end

function Server:handle(url)
    table.insert(self.log, url)
    local path = url:sub(#ORIGIN + 1)
    if path == "" then path = "/" end
    for pattern in pairs(self.fail) do
        if path:find(pattern, 1, true) then return nil, "fake failure: " .. path end
    end
    local route = path:gsub("%?.*$", "")
    if route == "/" or route == "/opds" then
        return feedXml("/opds", {
            navEntry("Alphabetical Books", "/opds/books"),
            navEntry("Recently added Books", "/opds/new"),
            navEntry("Authors", "/opds/author"),
            navEntry("Series", "/opds/series"),
        })
    elseif route == "/opds/books" then
        return feedXml("/opds/books?", { navEntry("All", "/opds/books/letter/00"), navEntry("A", "/opds/books/letter/A") })
    elseif route == "/opds/books/letter/00" then
        return paged(self, path, self:sorted("title"), bookEntry)
    elseif route == "/opds/new" then
        return paged(self, path, self:sorted("added"), bookEntry)
    elseif route == "/opds/series" then
        return feedXml("/opds/series?", { navEntry("All", "/opds/series/letter/00"), navEntry("B", "/opds/series/letter/B") })
    elseif route == "/opds/series/letter/00" then
        local names = self:seriesList()
        local ids = {}
        for i, name in ipairs(names) do ids[i] = { name = name, id = i } end
        self.series_ids = ids
        return paged(self, path, ids, function(s) return navEntry(s.name, "/opds/series/" .. s.id) end)
    elseif route:match("^/opds/series/%d+$") then
        local n = tonumber(route:match("(%d+)$"))
        local _names, members = self:seriesList()
        local s = self.series_ids and self.series_ids[n]
        return paged(self, path, s and members[s.name] or {}, bookEntry)
    elseif route == "/opds/stats" then
        return string.format('{"books": %d, "authors": 1, "categories": 1, "series": 1}', #self.books)
    end
    return nil, "404 " .. path
end

local function books_uuid(i) return string.format("00000000-0000-4000-8000-%012d", i) end

local function makeBooks(n)
    local books = {}
    for i = 1, n do
        books[i] = {
            id = 1000 + i,
            uuid = string.format("00000000-0000-4000-8000-%012d", i),
            title = string.format("Book %02d", i),
            authors = { "Author " .. (i % 3) },
            added = 1700000000 + i * 3600,
            year = 2000 + i,
            tags = { "Fiction" },
            pages = 100 + i,
            summary = "Summary " .. i,
        }
    end
    return books
end

local function newSync(store, server, now)
    return Sync.new{
        store = store, root = ORIGIN .. "/",
        fetch = function(url) return server:handle(url) end,
        now = now and function() return now end,
    }
end

local function rmrf(path) os.execute("rm -rf '" .. path .. "'") end
local function mkdir(path) os.execute("mkdir -p '" .. path .. "'") end

-- container: the container.xml, if not the usual one.
local function writeEpub(path, opf_metadata, container)
    local Archiver = require("ffi/archiver")
    local w = Archiver.Writer:new()
    assert(w:open(path, "epub"), "can't write epub")
    w:addFileFromMemory("mimetype", "application/epub+zip")
    w:addFileFromMemory("META-INF/container.xml", container or [[<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>]])
    w:addFileFromMemory("OEBPS/content.opf", [[<?xml version="1.0"?>
<package version="2.0" xmlns="http://www.idpf.org/2007/opf" unique-identifier="uuid_id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
]] .. opf_metadata .. [[
</metadata></package>]])
    w:close()
end

rmrf(TMP .. "/db")
mkdir(TMP .. "/db")

-- The tests, by the plugin's folders. They share this KOReader session and
-- its modules' state, so they run in this order. ------------------------------

local T = {
    REPO = REPO, TMP = TMP, ZenOS = ZenOS, lfs = lfs, Feed = Feed, Store = Store, Sync = Sync,
    Matcher = Matcher, Virtual = Virtual, Covers = Covers, Downloads = Downloads,
    check = check, eq = eq, esc = esc, ORIGIN = ORIGIN, Server = Server, makeBooks = makeBooks,
    newSync = newSync, books_uuid = books_uuid, rmrf = rmrf, mkdir = mkdir, writeEpub = writeEpub,
}
for _i, part in ipairs({ "catalog", "folder", "support", "zenos", "library" }) do
    local chunk = assert(loadfile(REPO .. "/tests/athenaeum/test_" .. part .. ".lua"))
    chunk(T)
end

io.stdout:write(string.format("athenaeum: %d checks, %d failures\n", checks, failures))
os.exit(failures == 0 and 0 or 1)
