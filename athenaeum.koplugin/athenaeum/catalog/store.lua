--[[
The catalog cache: one SQLite database per library (server and account).

books        one row per catalog entry, keyed by the entry's UUID
meta         key/value: server key, sync times and results
local_files  what's known about files in the library folder (see matcher),
             with the file's partial MD5 (KOReader's book ID, for Concordance)

Lists are stored as text joined with "\n" (authors, tags), as CoverBrowser
does. formats is "type\tsize\thref" lines. match_title and match_author
are the title and first author normalised for matching (see matcher.lua),
so loading doesn't redo it for every book. file_stem and file_ext are the
book's file name in the library folder, without and with its suffix (see
names.lua): kept when the catalog's title changes.
]]

local SQ3 = require("lua-ljsqlite3/init")
local logger = require("logger")

local SCHEMA_VERSION = 10

local SCHEMA = [[
CREATE TABLE IF NOT EXISTS books (
    uuid TEXT PRIMARY KEY,
    calibre_id INTEGER,
    title TEXT,
    authors TEXT,
    tags TEXT,
    language TEXT,
    publisher TEXT,
    published INTEGER,
    added INTEGER,
    pages INTEGER,
    summary TEXT,
    formats TEXT,
    cover TEXT,
    size INTEGER,
    series TEXT,
    series_index REAL,
    seen INTEGER,
    series_seen INTEGER,
    cover_file TEXT,
    cover_w INTEGER,
    cover_h INTEGER,
    cover_failed INTEGER,
    match_title TEXT,
    match_author TEXT,
    cover_stale INTEGER,
    cover_etag TEXT,
    cover_modified TEXT,
    cover_checked INTEGER,
    file_stem TEXT,
    file_ext TEXT,
    cover_full TEXT
);
CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT
);
CREATE TABLE IF NOT EXISTS local_files (
    path TEXT PRIMARY KEY,
    mtime INTEGER,
    size INTEGER,
    uuids TEXT,
    title TEXT,
    authors TEXT,
    md5 TEXT
);
]]

local Store = {}
Store.__index = Store

local function num(v)
    return v ~= nil and tonumber(v) or nil
end

local function join(list)
    if type(list) ~= "table" or #list == 0 then return nil end
    return table.concat(list, "\n")
end

local function split(s)
    local out = {}
    if type(s) ~= "string" then return out end
    for line in s:gmatch("[^\n]+") do table.insert(out, line) end
    return out
end

-- Runs fn(stmt) with a prepared statement, closed even when fn fails: one
-- left open keeps later transactions from being committed until it's
-- collected (conn:exec and conn:rowexec leave theirs open then). Returns
-- fn's first result.
local function withStatement(conn, sql, fn)
    local stmt = conn:prepare(sql)
    local ok, res = pcall(fn, stmt)
    stmt:close()
    if not ok then error(res, 0) end
    return res
end

local function execClosed(conn, sql)
    withStatement(conn, sql, function(stmt) stmt:step() end)
end

-- Creates or upgrades the database's tables.
local function prepareDatabase(conn, wal)
    conn:set_busy_timeout(5000)
    conn:exec(wal and "PRAGMA journal_mode=WAL;" or "PRAGMA journal_mode=TRUNCATE;")
    local version = tonumber(conn:rowexec("PRAGMA user_version;")) or 0
    if version == 9 then
        -- 10 only adds the full-size cover link: kept, so the covers
        -- downloaded aren't fetched again. Books get the link at the next
        -- full sync.
        conn:exec("ALTER TABLE books ADD COLUMN cover_full TEXT; PRAGMA user_version=" .. SCHEMA_VERSION .. ";")
        version = SCHEMA_VERSION
    end
    if version ~= 0 and version ~= SCHEMA_VERSION then
        -- A cache: start again rather than migrate (a full sync refills it).
        logger.info("Athenaeum: catalog schema", version, "-> rebuilding")
        conn:exec("DROP TABLE IF EXISTS books; DROP TABLE IF EXISTS meta; DROP TABLE IF EXISTS local_files;")
    end
    -- Up to date: nothing to write (a write here is a disk sync on e-readers).
    if version ~= SCHEMA_VERSION then
        conn:exec(SCHEMA)
        conn:exec("PRAGMA user_version=" .. SCHEMA_VERSION .. ";")
    end
end

--- Opens (and creates or upgrades) the database at path.
-- wal: use WAL journaling (KOReader's Device:canUseWAL()).
function Store.open(path, wal)
    local conn = SQ3.open(path)
    local ok, err = pcall(prepareDatabase, conn, wal)
    if not ok then
        conn:close()
        error(err, 0)
    end
    return setmetatable({ conn = conn, path = path }, Store)
end

--- Runs fn(store) with the database at path open, and closes it even when
-- fn fails. Returns what fn does (up to three values).
function Store.with(path, wal, fn)
    local store = Store.open(path, wal)
    local ok, a, b, c = pcall(fn, store)
    store:close()
    if not ok then error(a, 0) end
    return a, b, c
end

function Store:close()
    if self.conn then
        self.conn:close()
        self.conn = nil
    end
end

--- Runs one statement with these values bound. Returns its first row, if
-- any.
function Store:run(sql, ...)
    local values = { n = select("#", ...), ... }
    return withStatement(self.conn, sql, function(stmt)
        return stmt:bind(unpack(values, 1, values.n)):step()
    end)
end

function Store:begin() execClosed(self.conn, "BEGIN;") end
function Store:commit() execClosed(self.conn, "COMMIT;") end
function Store:rollback() pcall(execClosed, self.conn, "ROLLBACK;") end

--- Runs fn holding the database's write lock, so nothing another process
-- does under it comes in between (waits for the lock up to the busy
-- timeout). An error undoes what fn wrote to the database and is passed on.
function Store:exclusive(fn)
    execClosed(self.conn, "BEGIN IMMEDIATE;")
    local ok, err = pcall(fn)
    if ok then ok, err = pcall(execClosed, self.conn, "COMMIT;") end
    if not ok then
        self:rollback()
        error(err, 0)
    end
end

--- Puts what's in the database's -wal file into the database itself.
-- Returns true, false when another process is using the database, or nil
-- and an error when it can't be read.
function Store.checkpoint(path)
    local ok, busy = pcall(function()
        local conn = SQ3.open(path)
        local done, res = pcall(function()
            conn:set_busy_timeout(1000)
            return conn:rowexec("PRAGMA wal_checkpoint(TRUNCATE);")
        end)
        conn:close()
        if not done then error(res, 0) end
        return res
    end)
    if not ok then return nil, tostring(busy) end
    return tonumber(busy) ~= 1
end

function Store:getMeta(key)
    local row = self:run("SELECT value FROM meta WHERE key = ?;", key)
    local value = row and row[1]
    return value ~= nil and tostring(value) or nil
end

function Store:setMeta(key, value)
    self:run("INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?);", key, value ~= nil and tostring(value) or nil)
end

-- Books whose authors, tags or series the catalog no longer has, until the
-- copies on the device are read again (Library.refreshCatalogMetadata): a
-- meta row each, this and the book's ID.
local CLEARED = "metadata_cleared:"

--- { [uuid] = true } of those books.
function Store:clearedMetadata()
    local out = {}
    withStatement(self.conn, "SELECT substr(key, ?) FROM meta WHERE substr(key, 1, ?) = ?;", function(stmt)
        stmt:bind(#CLEARED + 1, #CLEARED, CLEARED)
        local row = {}
        while stmt:step(row) do out[row[1]] = true end
    end)
    return out
end

--- Forgets those books ({ [uuid] = true }), once they're dealt with.
function Store:forgetClearedMetadata(ids)
    self:exclusive(function()
        withStatement(self.conn, "DELETE FROM meta WHERE key = ?;", function(stmt)
            for id in pairs(ids) do stmt:reset():bind(CLEARED .. id):step() end
        end)
    end)
end

local UPSERT = [[
INSERT INTO books (uuid, calibre_id, title, authors, tags, language, publisher,
    published, added, pages, summary, formats, cover, size, seen, match_title, match_author, cover_full)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT(uuid) DO UPDATE SET
    calibre_id = excluded.calibre_id, title = excluded.title,
    authors = excluded.authors, tags = excluded.tags, language = excluded.language,
    publisher = excluded.publisher, published = excluded.published,
    added = excluded.added, pages = excluded.pages, summary = excluded.summary,
    formats = excluded.formats, cover = excluded.cover, size = excluded.size,
    seen = excluded.seen, match_title = excluded.match_title, match_author = excluded.match_author,
    cover_full = excluded.cover_full,
    -- A new cover link means a new cover: forget the downloaded one.
    cover_file = CASE WHEN cover IS excluded.cover THEN cover_file END,
    cover_w = CASE WHEN cover IS excluded.cover THEN cover_w END,
    cover_h = CASE WHEN cover IS excluded.cover THEN cover_h END,
    -- Calibre-Web's cover links never change (/opds/cover/<id>), but a new
    -- cover rewrites the book file, so its size changes: download the cover
    -- again, showing the old one until then. (SET reads the old row, so
    -- size and cover here are the stored values.)
    cover_failed = CASE WHEN cover IS NOT excluded.cover THEN NULL
        WHEN cover_file IS NOT NULL AND size IS NOT excluded.size THEN NULL
        ELSE cover_failed END,
    cover_stale = CASE WHEN cover IS NOT excluded.cover THEN NULL
        WHEN cover_file IS NOT NULL AND size IS NOT excluded.size THEN 1
        ELSE cover_stale END;
]]

local function formatsText(formats)
    local lines = {}
    for _i, f in ipairs(formats or {}) do
        table.insert(lines, table.concat({ f.type or "", tostring(f.size or ""), f.href or "" }, "\t"))
    end
    return join(lines)
end

--- Inserts or updates parsed feed books (see feed.lua). Returns how many
-- weren't in the store before.
function Store:upsertBooks(books, seen)
    local normalize = require("athenaeum/folder/matcher").normalize
    local added = 0
    withStatement(self.conn, "SELECT authors, tags FROM books WHERE uuid = ?;", function(old)
        withStatement(self.conn, UPSERT, function(stmt)
            for _i, b in ipairs(books) do
                if b.uuid and b.uuid ~= "" then
                    local authors, tags = join(b.authors), join(b.tags)
                    local had = old:reset():bind(b.uuid):step()
                    if not had then
                        added = added + 1
                    elseif (had[1] and not authors) or (had[2] and not tags) then
                        self:setMeta(CLEARED .. b.uuid, "1")
                    end
                    old:clearbind()
                    local size = 0
                    for _j, f in ipairs(b.formats or {}) do size = math.max(size, f.size or 0) end
                    local pages = b.custom and tonumber(b.custom.Pages or b.custom.pages)
                    stmt:reset():bind(b.uuid, b.calibre_id, b.title, authors, tags,
                        b.languages and b.languages[1], b.publisher, b.published, b.added, pages,
                        b.summary, formatsText(b.formats), b.cover, size, seen,
                        normalize(b.title), normalize(b.authors and b.authors[1]), b.cover_full):step()
                    stmt:clearbind()
                end
            end
        end)
    end)
    return added
end

--- Deletes books not seen by the full crawl stamped `seen`. Returns the count.
function Store:deleteUnseen(seen)
    local before = self:count()
    self:run("DELETE FROM books WHERE seen IS NULL OR seen <> ?;", seen)
    return before - self:count()
end

function Store:setSeries(uuid, name, index, seen)
    self:run("UPDATE books SET series = ?, series_index = ?, series_seen = ? WHERE uuid = ?;",
        name, index, seen, uuid)
end

function Store:clearSeriesNotSeen(seen)
    self:exclusive(function()
        self:run([[INSERT OR REPLACE INTO meta (key, value) SELECT ? || uuid, '1' FROM books
            WHERE series IS NOT NULL AND (series_seen IS NULL OR series_seen <> ?);]], CLEARED, seen)
        self:run("UPDATE books SET series = NULL, series_index = NULL WHERE series_seen IS NULL OR series_seen <> ?;",
            seen)
    end)
end

function Store:count()
    return tonumber(self:run("SELECT COUNT(*) FROM books;")[1]) or 0
end

function Store:has(uuid)
    return self:run("SELECT 1 FROM books WHERE uuid = ?;", uuid) ~= nil
end

-- Listing rows split their authors and tags only when they're used.
local LIST_FIELDS = { authors = 3, tags = 4 }
local ListingRow = {
    __index = function(book, key)
        local raw = LIST_FIELDS[key] and rawget(book, "_" .. key)
        if raw == nil then return nil end
        local list = split(raw ~= false and raw or nil)
        rawset(book, key, list)
        return list
    end,
}

--- What the file browser needs for every book (no summaries), and the
-- cover counts: { with a cover on the server, downloaded, failed }.
-- Numbers are read as REAL: integers would come back as boxed 64-bit
-- values, slow to make and convert for thousands of rows.
function Store:listing()
    local out = {}
    local with_cover, downloaded, failed = 0, 0, 0
    withStatement(self.conn, [[SELECT uuid, title, authors, tags, language,
        CAST(added AS REAL), CAST(size AS REAL), series, series_index, CAST(pages AS REAL),
        cover, cover_file, CAST(cover_w AS REAL), CAST(cover_h AS REAL), CAST(cover_failed AS REAL),
        match_title, match_author, cover_stale, file_stem, file_ext, cover_full FROM books;]], function(stmt)
        local row = {}
        while stmt:step(row) do
            local book = setmetatable({
                id = row[1], title = row[2], _authors = row[3] or false, _tags = row[4] or false,
                language = row[5], added = row[6], size = row[7],
                series = row[8], series_index = row[9], pages = row[10],
                cover_href = row[11], cover_file = row[12], cover_w = row[13],
                cover_h = row[14], cover_failed = row[15],
                match_title = row[16], match_author = row[17], cover_stale = row[18] ~= nil or nil,
                file_stem = row[19], file_ext = row[20], cover_full_href = row[21],
            }, ListingRow)
            out[#out + 1] = book
            if row[11] ~= nil then with_cover = with_cover + 1 end
            if row[12] ~= nil then downloaded = downloaded + 1
            elseif row[15] ~= nil then failed = failed + 1 end
        end
    end)
    return out, { with_cover = with_cover, downloaded = downloaded, failed = failed }
end

local function parseFormats(text)
    local out = {}
    for _i, line in ipairs(split(text)) do
        local t, size, href = line:match("^([^\t]*)\t([^\t]*)\t(.*)$")
        if t then table.insert(out, { type = t, size = tonumber(size), href = href }) end
    end
    return out
end

--- { [uuid] = formats } of the books without a file name yet (see
-- names.lua: their suffix is that of the format downloaded by default).
function Store:unnamedFormats()
    local out = {}
    withStatement(self.conn, "SELECT uuid, formats FROM books WHERE file_stem IS NULL;", function(stmt)
        for row in stmt:rows() do out[row[1]] = parseFormats(row[2]) end
    end)
    return out
end

--- Stores books' file names: { { id, stem, ext }, … } (Names.assign), in
-- one transaction.
function Store:setFileNames(changes)
    if #changes == 0 then return end
    self:exclusive(function()
        withStatement(self.conn, "UPDATE books SET file_stem = ?, file_ext = ? WHERE uuid = ?;", function(stmt)
            for _i, c in ipairs(changes) do
                stmt:reset():bind(c.stem, c.ext, c.id):step()
                stmt:clearbind()
            end
        end)
    end)
end

--- One book with everything, for the details sheet.
function Store:getBook(uuid)
    local row = self:run([[SELECT uuid, calibre_id, title, authors, tags,
        language, publisher, published, added, pages, summary, formats, cover, size,
        series, series_index FROM books WHERE uuid = ?;]], uuid)
    local book
    if row then
        book = {
            id = row[1], calibre_id = num(row[2]), title = row[3], authors = split(row[4]),
            tags = split(row[5]), language = row[6], publisher = row[7],
            published = num(row[8]), added = num(row[9]), pages = num(row[10]),
            summary = row[11], cover_href = row[13], size = num(row[14]),
            series = row[15], series_index = num(row[16]),
        }
        book.formats = parseFormats(row[12])
    end
    return book
end

-- Covers ------------------------------------------------------------------------

--- Records a downloaded cover (file path relative to the covers folder,
-- image size). v: { etag, modified, checked } from the response, or nil.
function Store:setCover(uuid, file, w, h, v)
    v = v or {}
    self:run([[UPDATE books SET cover_file = ?, cover_w = ?, cover_h = ?,
        cover_failed = NULL, cover_stale = NULL, cover_etag = ?, cover_modified = ?, cover_checked = ?
        WHERE uuid = ?;]], file, w, h, v.etag, v.modified, v.checked, uuid)
end

--- The server said the cover kept is still current (304).
function Store:setCoverUnchanged(uuid, when)
    self:run("UPDATE books SET cover_stale = NULL, cover_failed = NULL, cover_checked = ? WHERE uuid = ?;",
        when, uuid)
end

function Store:setCoverFailed(uuid, when)
    self:run("UPDATE books SET cover_failed = ? WHERE uuid = ?;", when, uuid)
end

--- The ETag and Last-Modified of the cover kept for a book, and its file's
-- name, to ask the server for it only if it changed; nil without one.
function Store:coverValidators(uuid)
    local row = self:run([[SELECT cover_etag, cover_modified, cover_file FROM books
        WHERE uuid = ? AND cover_file IS NOT NULL;]], uuid)
    if row then return row[1], row[2], row[3] end
end

--- Books with a cover on the server but not here (or out of date, see
-- markCoversStale), newest first. Failed downloads are retried once they're
-- older than retry_before.
function Store:missingCovers(limit, retry_before)
    local out = {}
    withStatement(self.conn, [[SELECT uuid, cover, cover_file, cover_etag, cover_modified FROM books
        WHERE cover IS NOT NULL AND (cover_file IS NULL OR cover_stale IS NOT NULL)
          AND (cover_failed IS NULL OR cover_failed < ?)
        ORDER BY added DESC LIMIT ?;]], function(stmt)
        stmt:bind(retry_before or 0, limit or -1)
        for row in stmt:rows() do
            -- A stale cover is asked for conditionally: unchanged ones cost little.
            local have = row[3] ~= nil
            table.insert(out, { id = row[1], href = row[2],
                etag = have and row[4] or nil, modified = have and row[5] or nil })
        end
    end)
    return out
end

--- Marks downloaded covers to be downloaded again (the old file stays in
-- use until then): these books (list of ids), or all of them. Returns how
-- many were marked.
function Store:markCoversStale(ids)
    if not ids then
        execClosed(self.conn, "UPDATE books SET cover_stale = 1, cover_failed = NULL WHERE cover_file IS NOT NULL;")
        return tonumber(self.conn:rowexec("SELECT changes();")) or 0
    end
    local n = 0
    for _i, id in ipairs(ids) do
        self:run("UPDATE books SET cover_stale = 1, cover_failed = NULL WHERE uuid = ? AND cover_file IS NOT NULL;", id)
        n = n + (tonumber(self.conn:rowexec("SELECT changes();")) or 0)
    end
    return n
end

function Store:coverCounts()
    local row = self:run([[SELECT
        COUNT(CASE WHEN cover IS NOT NULL THEN 1 END),
        COUNT(cover_file),
        COUNT(CASE WHEN cover_file IS NULL AND cover_failed IS NOT NULL THEN 1 END) FROM books;]])
    return tonumber(row[1]) or 0, tonumber(row[2]) or 0, tonumber(row[3]) or 0
end

--- Cover file names in use.
function Store:coverFiles()
    local out = {}
    withStatement(self.conn, "SELECT cover_file FROM books WHERE cover_file IS NOT NULL;", function(stmt)
        for row in stmt:rows() do out[row[1]] = true end
    end)
    return out
end

-- Local files ------------------------------------------------------------------

function Store:localFiles()
    local out = {}
    withStatement(self.conn, "SELECT path, mtime, size, uuids, title, authors, md5 FROM local_files;", function(stmt)
        for row in stmt:rows() do
            out[row[1]] = {
                mtime = num(row[2]), size = num(row[3]), uuids = split(row[4]),
                title = row[5], authors = split(row[6]), md5 = row[7],
            }
        end
    end)
    return out
end

--- Saves files' details ({ [path] = info }) and forgets the files in
-- removed (a list of paths), in one transaction: one disk sync.
function Store:updateLocalFiles(files, removed)
    if not next(files) and #removed == 0 then return end
    self:exclusive(function()
        withStatement(self.conn, [[INSERT OR REPLACE INTO local_files
            (path, mtime, size, uuids, title, authors, md5) VALUES (?, ?, ?, ?, ?, ?, ?);]], function(stmt)
            for path, info in pairs(files) do
                stmt:reset():bind(path, info.mtime, info.size, join(info.uuids), info.title,
                    join(info.authors), info.md5):step()
                stmt:clearbind()
            end
        end)
        withStatement(self.conn, "DELETE FROM local_files WHERE path = ?;", function(stmt)
            for _i, path in ipairs(removed) do stmt:reset():bind(path):step() end
        end)
    end)
end

function Store:setLocalFile(path, info)
    self:updateLocalFiles({ [path] = info }, {})
end

return Store
