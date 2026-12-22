--[[
Tests for athenaeum/catalog/: feeds, syncing against a fake Calibre-Web server, the store, covers.
Run by test_athenaeum.lua, which passes its shared helpers (T).
]]

local T = ...
local TMP, lfs, Feed, Store, Sync, Virtual = T.TMP, T.lfs, T.Feed, T.Store, T.Sync, T.Virtual
local Covers, check, eq, ORIGIN, Server, makeBooks = T.Covers, T.check, T.eq, T.ORIGIN, T.Server, T.makeBooks
local newSync, books_uuid, rmrf, mkdir = T.newSync, T.books_uuid, T.rmrf, T.mkdir

-- Feed ---------------------------------------------------------------------------

do
    local xml = [[<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dcterms="http://purl.org/dc/terms/">
  <!-- a comment -->
  <link rel="next" title="Next" href="/opds/books/letter/00?offset=60" type="application/atom+xml"/>
  <entry>
    <title>Smith &amp; Wesson&#8217;s &#x201C;Book&#x201D;</title>
    <id>urn:uuid:b8a79349-b2f7-406d-bd6b-1daa4ef57361</id>
    <updated>2025-04-23T11:28:40+02:00</updated>
    <author><name>Ann One</name></author>
    <author><name>Bob Two</name></author>
    <publisher><name>Pub</name></publisher>
    <published>101-01-01T00:00:00+00:00</published>
    <dcterms:language>eng</dcterms:language>
    <dcterms:language>fra</dcterms:language>
    <category scheme="http://www.bisg.org/standards/bisac_subject/index.html" term="Technology" label="Technology"/>
    <category scheme="custom_column:Pages" term="Pages" label="120"/>
    <summary>Line one &lt;b&gt;bold&lt;/b&gt;</summary>
    <link type="image/jpeg" href="/opds/cover/3506" rel="http://opds-spec.org/image"/>
    <link type="image/jpeg" href="/opds/thumb/3506" rel="http://opds-spec.org/image/thumbnail"/>
    <link rel="http://opds-spec.org/acquisition" href="/opds/download/3506/epub/"
          length="646372" mtime="2025-04-23T11:28:40+00:00" type="application/epub+zip"/>
    <link rel="http://opds-spec.org/acquisition" href="/opds/download/3506/pdf/" length="9" type="application/pdf"/>
  </entry>
  <entry>
    <title>Second</title>
    <id>urn:uuid:22222222-2222-4222-8222-222222222222</id>
    <updated>2024-01-01T00:00:00+00:00</updated>
    <published>1999-03-04T00:00:00+00:00</published>
    <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Para<br/>graph</p></div></content>
    <link rel="http://opds-spec.org/acquisition/open-access" href="/get/2" type="application/epub+zip"/>
  </entry>
  <entry>
    <title>All</title>
    <id>/opds/books/letter/00</id>
    <link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="/opds/books/letter/00"/>
  </entry>
</feed>]]
    local feed = Feed.parse(xml)
    check(feed ~= nil, "feed parses")
    eq(feed.next, "/opds/books/letter/00?offset=60", "next link")
    eq(#feed.books, 2, "book entries")
    eq(#feed.sections, 1, "navigation entries")
    eq(feed.sections[1].title, "All", "section title")
    local b = feed.books[1]
    eq(b.title, "Smith & Wesson\u{2019}s \u{201C}Book\u{201D}", "entities decoded")
    eq(b.uuid, "b8a79349-b2f7-406d-bd6b-1daa4ef57361", "uuid from urn")
    eq(#b.authors, 2, "both authors kept")
    eq(b.authors[2], "Bob Two", "second author")
    eq(#b.languages, 2, "both languages kept")
    eq(b.publisher, "Pub", "publisher")
    eq(b.published, nil, "Calibre's year 101 is unknown")
    eq(b.added, 1745400520, "time with +02:00 offset")
    eq(b.tags[1], "Technology", "tag")
    eq(#b.tags, 1, "custom column isn't a tag")
    eq(b.custom.Pages, "120", "custom column")
    eq(b.summary, "Line one <b>bold</b>", "summary text")
    eq(b.cover, "/opds/thumb/3506", "thumbnail preferred")
    eq(b.calibre_id, 3506, "calibre id from download link")
    eq(#b.formats, 2, "both formats")
    eq(b.formats[1].size, 646372, "format size")
    local b2 = feed.books[2]
    eq(b2.published, 1999, "year")
    check(b2.summary and b2.summary:find("Para", 1, true), "xhtml content kept as text")
    eq(#b2.formats, 1, "acquisition sub-relation counts")
    eq(Feed.parseTime("2024-02-29T23:59:59Z"), 1709251199, "leap day")
    eq(Feed.parseTime("1970-01-01T00:00:00+00:00"), 0, "epoch")
    check(Feed.parse("<html><body>no</body></html>") == nil, "non-feed rejected")
end

-- Errors keep their message through the timing wrappers ------------------------------------

do
    os.execute("mkdir -p '" .. TMP .. "/db'")
    local store = Store.open(TMP .. "/db/err.sqlite3", false)
    local s = Sync.new{ store = store, root = ORIGIN .. "/",
        fetch = function() return nil, "Network error: host not found", "network" end }
    local r, err = s:full()
    check(r == nil and err == "Network error: host not found", "sync error message kept: " .. tostring(err))
    store:close()
end

-- Checking a catalog before it's chosen ---------------------------------------------------

do
    local server = Server.new(makeBooks(2))
    local fetch = function(url) return server:handle(url) end
    local ok, err = Sync.check(ORIGIN .. "/opds", fetch)
    check(ok == true, "a Calibre-Web catalog passes the check: " .. tostring(err))

    local kind
    ok, err, kind = Sync.check(ORIGIN .. "/opds", function() return nil, "Network error: timeout", "network" end)
    check(ok == nil and kind == "network" and err == "Network error: timeout", "unreachable: " .. tostring(kind))

    ok, err, kind = Sync.check(ORIGIN .. "/", function() return "<html><body>login</body></html>" end)
    check(ok == nil and kind == "not_opds" and err, "a web page isn't an OPDS catalog: " .. tostring(kind))

    -- Another OPDS catalog (KOReader's defaults, calibre's content server…).
    local other = [[<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><entry><title>Popular</title>
<id>p</id><link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="/ebooks/popular"/></entry></feed>]]
    ok, err, kind = Sync.check("https://other.test/opds", function() return other end)
    check(ok == nil and kind == "not_calibre_web", "another OPDS catalog isn't Calibre-Web: " .. tostring(err))

    -- An "Alphabetical Books" section whose index has no "All" entry.
    local s2 = Server.new(makeBooks(1))
    ok, err, kind = Sync.check(ORIGIN .. "/opds", function(url)
        if url:find("/opds/books", 1, true) then
            return [[<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"></feed>]]
        end
        return s2:handle(url)
    end)
    check(ok == nil and kind == "not_calibre_web", "no \"All\" index: " .. tostring(err))
end

-- Resolving links --------------------------------------------------------------------

do
    eq(Sync.resolve("https://h.test/opds", "/opds/new"), "https://h.test/opds/new", "absolute path")
    eq(Sync.resolve("https://h.test/", "opds/new"), "https://h.test/opds/new", "relative to root")
    eq(Sync.resolve("https://h.test/a/b?x=1", "c"), "https://h.test/a/c", "relative to file")
    eq(Sync.resolve("https://h.test/a", "https://o.test/x"), "https://o.test/x", "full URL")
    eq(Sync.resolve("https://h.test", "x"), "https://h.test/x", "origin without slash")
    local page = "https://h.test:8443/opds/books?offset=10&q=a/b"
    for href, want in pairs({
        ["?offset=20"] = "https://h.test:8443/opds/books?offset=20",
        ["//cdn.test/x"] = "https://cdn.test/x",
        ["../y"] = "https://h.test:8443/y",
        ["./y"] = "https://h.test:8443/opds/y",
        ["y/z?p=//a/../b"] = "https://h.test:8443/opds/y/z?p=//a/../b",
        ["/opds/a%20b;v=1?x=1"] = "https://h.test:8443/opds/a%20b;v=1?x=1",
        [""] = page,
        ["http://o.test/a/../b//c"] = "http://o.test/a/../b//c",
    }) do eq(Sync.resolve(page, href), want, "link " .. href) end
    eq(Sync.resolve("https://h.test", "?x=1"), "https://h.test/?x=1", "a query on an origin without slash")
    eq(Sync.resolve(page, nil), nil, "no link")
    check(pcall(Sync.resolve, "h.test/opds", "/x"), "a catalog address without a scheme: no error here")
end

-- Full sync -----------------------------------------------------------------------------


do
    local books = makeBooks(10)
    books[2].series, books[2].series_index = "Saga", 2
    books[5].series, books[5].series_index = "Saga", 1
    books[7].series, books[7].series_index = "Trilogy", 1
    local server = Server.new(books, 3)
    local store = Store.open(TMP .. "/db/a.sqlite3", false)

    local quick = newSync(store, server):quick()
    check(quick and quick.needs_full, "quick sync before any full sync asks for one")

    local r, err = newSync(store, server, 1000):full()
    check(r ~= nil, "full sync: " .. tostring(err))
    eq(r.total, 10, "all books stored")
    eq(r.added, 10, "all new")
    eq(r.deleted, 0, "nothing deleted")
    eq(r.in_series, 3, "series members")
    eq(store:count(), 10, "count")
    local b5 = store:getBook(books[5].uuid)
    eq(b5.series, "Saga", "series name")
    eq(b5.series_index, 1, "series position")
    eq(store:getBook(books[2].uuid).series_index, 2, "series order")
    eq(b5.pages, 105, "pages column")
    eq(b5.summary, "Summary 5", "summary stored")
    eq(b5.formats[1].href, "/opds/download/1005/epub/", "format href")
    eq(b5.calibre_id, 1005, "calibre id")
    eq(b5.published, 2005, "year")
    eq(#store:listing(), 10, "listing")
    check(store:listing()[1].summary == nil, "listing leaves summaries out")

    -- Endpoints are found once and remembered.
    local log_before = #server.log
    newSync(store, server, 1001):full()
    local root_hits = 0
    for i = log_before + 1, #server.log do
        if server.log[i] == ORIGIN .. "/" then root_hits = root_hits + 1 end
    end
    eq(root_hits, 0, "root feed not read again")

    -- Remove one, edit one, change series membership.
    table.remove(books, 3)
    books[1].title = "Book 01 (revised)"
    books[2].series = nil
    local r2 = newSync(store, server, 2000):full()
    eq(r2.deleted, 1, "removed book deleted")
    eq(r2.total, 9, "count after removal")
    eq(store:getBook(books[1].uuid).title, "Book 01 (revised)", "edit picked up")
    eq(store:getBook(books[2].uuid).series, nil, "series cleared")
    eq(store:getBook(books[4].uuid).series_index, 1, "remaining series member")

    -- A list with no books (an expired login, a restricted view) deletes nothing.
    do
        local kept = books
        server.books = {}
        local r_empty, err_empty = newSync(store, server, 2500):full()
        check(r_empty and r_empty.deleted == 0, "empty list: nothing deleted " .. tostring(err_empty))
        eq(store:count(), 9, "empty list: books kept")
        server.books = kept
    end

    -- A failure part-way deletes nothing.
    table.remove(books, 1)
    server.fail["offset=6"] = true
    local r3, err3 = newSync(store, server, 3000):full()
    check(r3 == nil and err3, "failed crawl reports an error")
    eq(store:count(), 9, "failed crawl deletes nothing")
    server.fail = {}

    -- Quick sync: nothing new costs two requests (the count, the newest page).
    newSync(store, server, 4000):full()
    local s = newSync(store, server)
    local q = s:quick()
    eq(q.added, 0, "quick: nothing new")
    check(not q.needs_full, "quick: no full sync needed")
    eq(s.requests, 2, "quick when counts match: count and newest page")

    -- One added and one removed: the count is unchanged, the newest page
    -- still shows the new book, and a full sync is asked for (the removal).
    local swap = makeBooks(20)[20]
    swap.added = 1750000000 -- newer than the books so far, older than ones added later
    local removed = table.remove(books, 1)
    table.insert(books, swap)
    local qs = newSync(store, server):quick()
    eq(qs.added, 1, "quick: new book found though the count is unchanged")
    check(store:has(swap.uuid), "new book stored")
    check(qs.needs_full, "quick: asks for a full sync to find the removal")
    local fs = newSync(store, server, 4500):full()
    eq(fs.deleted, 1, "full sync removes the other book")
    check(not store:has(removed.uuid), "removed book gone")

    -- New books arrive.
    local extra = makeBooks(14)
    for i = 11, 14 do
        extra[i].added = 1800000000 + i
        table.insert(books, extra[i])
    end
    local q2 = newSync(store, server):quick()
    eq(q2.added, 4, "quick: new books added")
    check(not q2.needs_full, "quick: counts match afterwards")
    check(store:has(extra[14].uuid), "newest book stored")

    -- A removal can't be seen by a quick sync.
    table.remove(books, 1)
    local q3 = newSync(store, server):quick()
    check(q3.needs_full, "quick: count mismatch asks for a full sync")
    store:close()

    -- Reopen.
    local again = Store.open(TMP .. "/db/a.sqlite3", false)
    eq(again:count(), #books + 1, "data persists")
    again:close()
end

-- The database isn't locked during any request: another connection (the UI, a
-- cover download) can write. A series is written whole, or not at all.
for _i, wal in ipairs({ true, false }) do
    local books = makeBooks(5)
    for i, b in ipairs(books) do b.series, b.series_index = "Saga", i end
    local server = Server.new(books, 2)
    local path = TMP .. "/db/lock" .. (wal and "wal" or "") .. ".sqlite3"
    local store, other = Store.open(path, wal), Store.open(path, wal)
    other.conn:set_busy_timeout(0)
    local refused = {}
    local function sync(now)
        return Sync.new{ store = store, root = ORIGIN .. "/", now = function() return now end, fetch = function(url)
            local ok = pcall(other.exclusive, other, function() other:setMeta("other", url) end)
            if not ok then table.insert(refused, url) end
            return server:handle(url)
        end }
    end
    local name = wal and " (WAL)" or " (TRUNCATE)"
    local r = sync(1000):full()
    check(r and r.in_series == 5, "series of three pages synced" .. name)
    eq(table.concat(refused, " "), "", "full sync: no request with the database locked" .. name)
    eq(store:getBook(books[5].uuid).series_index, 5, "position across pages" .. name)

    table.insert(books, makeBooks(6)[6])
    check(sync(1500):quick().added == 1 and #refused == 0, "quick sync: nor there" .. name)

    -- The series' second page fails: nothing of its new order is stored.
    for i = 1, 5 do books[i].series_index = 6 - i end
    server.fail["/opds/series/1?offset=2"] = true
    check(sync(2000):full() == nil, "a series page fails: an error" .. name)
    eq(store:getBook(books[5].uuid).series_index, 5, "the series as it was" .. name)
    server.fail = {}

    -- Writing fails part-way: undone, and the store still works.
    local real, calls = store.setSeries, 0
    store.setSeries = function(...)
        calls = calls + 1
        if calls == 3 then error("simulated") end
        return real(...)
    end
    check(not pcall(function() return sync(3000):full() end), "a write that fails: an error" .. name)
    store.setSeries = nil
    eq(store:getBook(books[5].uuid).series_index, 5, "undone" .. name)
    check(sync(4000):full(), "synced again" .. name)
    eq(store:getBook(books[5].uuid).series_index, 1, "the new order" .. name)
    other:close()
    store:close()
end

-- A catalog whose address changed: its store is kept, but only the new
-- address is asked, also when the endpoints were saved by 0.90.4 (no root).
do
    local NEW = "https://new.test"
    local server = Server.new(makeBooks(3))
    local store = Store.open(TMP .. "/db/movedroot.sqlite3", false)
    local asked
    local function sync(root)
        asked = {}
        return Sync.new{ store = store, root = root .. "/opds", fetch = function(url)
            table.insert(asked, url)
            return server:handle((url:gsub("^https?://[^/]+", ORIGIN)))
        end }
    end
    local function elsewhere(origin)
        for _i, url in ipairs(asked) do
            if url:sub(1, #origin + 1) ~= origin .. "/" then return url end
        end
    end
    local function rootAsked()
        for _i, url in ipairs(asked) do if url:match("/opds$") then return true end end
        return false
    end

    check(sync(ORIGIN):full(), "synced at the old address")
    check(sync(ORIGIN):quick() and not rootAsked(), "same address: endpoints not looked up again")
    check(sync(NEW):quick(), "quick sync after the move")
    eq(elsewhere(NEW), nil, "quick sync: only the new address asked")
    check(sync(NEW):full() and not rootAsked(), "the new endpoints are kept")
    eq(elsewhere(NEW), nil, "full sync: only the new address asked")

    store:setMeta("endpoints", table.concat({ ORIGIN .. "/opds/books/letter/00", ORIGIN .. "/opds/new",
        ORIGIN .. "/opds/series/letter/00", ORIGIN .. "/opds/stats" }, "\n"))
    check(sync(NEW):full(), "full sync with endpoints saved by 0.90.4")
    eq(elsewhere(NEW), nil, "saved by 0.90.4: only the new address asked")
    store:close()
end

-- Store: a refused or failed statement is closed, so the connection still works ------------

for _i, wal in ipairs({ true, false }) do
    local name = wal and " (WAL)" or " (TRUNCATE)"
    local path = TMP .. "/db/refused" .. (wal and "wal" or "") .. ".sqlite3"
    local store, other = Store.open(path, wal), Store.open(path, wal)
    store:upsertBooks({ { uuid = "u1", title = "T", authors = { "A" }, cover = "/c" } }, 1)
    store:setCover("u1", "u/u1.jpg", 1, 1)
    store.conn:set_busy_timeout(0)
    collectgarbage("stop") -- which would close them, sooner or later
    for what, write in pairs({
        setMeta = function() store:setMeta("k", "1") end,
        upsertBooks = function() store:upsertBooks({ { uuid = "u2", title = "U" } }, 1) end,
        setFileNames = function() store:setFileNames({ { id = "u1", stem = "s", ext = "epub" } }) end,
        stale = function() store:markCoversStale({ "u1" }) end,
        ["all stale"] = function() store:markCoversStale() end,
        setLocalFile = function() store:setLocalFile("/x", {}) end,
    }) do
        other:exclusive(function()
            other:setMeta("other", "1")
            check(not pcall(write), what .. ": refused while another writes" .. name)
        end)
        local ok, err = pcall(function()
            store:begin()
            store:setMeta("after", what)
            store:commit()
        end)
        check(ok, what .. ": the next transaction works" .. name .. ": " .. tostring(err))
        if not ok then store:rollback() end
    end
    -- An error in the middle of a list of books.
    check(not pcall(store.upsertBooks, store, { { uuid = "u3", title = "V", formats = 5 } }, 1), "a bad book: an error")
    check(pcall(store.exclusive, store, function() store:setMeta("k", "2") end), "and the store still works" .. name)
    collectgarbage("restart")
    other:close()
    store:close()

    local opened
    local ok, err = pcall(Store.with, path, wal, function(s) opened = s; error("simulated", 0) end)
    check(not ok and err == "simulated" and opened.conn == nil, "Store.with: closed after an error, which is passed on")
    local a, b = Store.with(path, wal, function(s) return s:getMeta("k"), s:count() end)
    check(a == "2" and b >= 1, "Store.with: returns what's read")
end

-- Store: an older schema is rebuilt (it's a cache) ---------------------------------------

do
    local SQ3 = require("lua-ljsqlite3/init")
    local path = TMP .. "/db/v8.sqlite3"
    os.remove(path)
    local conn = SQ3.open(path)
    conn:exec([[CREATE TABLE books (uuid TEXT PRIMARY KEY, title TEXT);
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO books (uuid, title) VALUES ('old-1', 'Old');
        INSERT INTO meta VALUES ('last_full_sync', '123');
        PRAGMA user_version=8;]])
    conn:close()
    local store = Store.open(path, false)
    eq(store:count(), 0, "old schema: books dropped")
    eq(store:getMeta("last_full_sync"), nil, "old schema: sync state dropped (a full sync is due)")
    store:upsertBooks({ { uuid = "new-1", title = "New" } }, 1)
    eq(store:listing()[1].file_stem, nil, "rebuilt with the current columns")
    store:close()
end

-- Store: match keys, cover versions, MD5s and file names ---------------------------------

do
    local path = TMP .. "/db/columns.sqlite3"
    os.remove(path)
    local store = Store.open(path, false)
    store:upsertBooks({ { uuid = "old-1", title = "The  Kept!", authors = { "Ann  Author", "Bob" },
        cover = "/opds/cover/1", formats = { { type = "application/pdf", size = 5, href = "/d/1/pdf/" } } } }, 1)
    local row = store:listing()[1]
    eq(row.match_title, "the kept", "match title normalised")
    eq(row.match_author, "ann author", "match author normalised")
    eq(#row.authors, 2, "authors split when used")
    eq(row.authors[2], "Bob", "second author")
    eq(#row.tags, 0, "no tags: empty list")

    store:setCover("old-1", "ol/old-1.webp", 1, 1, { etag = '"e"', checked = 0 })
    eq(store:markCoversStale({ "old-1" }), 1, "downloaded cover marked stale")
    eq(store:missingCovers(nil, 0)[1].etag, '"e"', "a stale cover is asked for with its ETag")

    store:setLocalFile("/k.epub", { mtime = 1, size = 2, uuids = { "u" }, md5 = "abc" })
    eq(store:localFiles()["/k.epub"].md5, "abc", "local file's MD5 stored")

    local unnamed = store:unnamedFormats()
    eq(unnamed["old-1"] and unnamed["old-1"][1].type, "application/pdf", "unnamed books with their formats")
    store:setFileNames({ { id = "old-1", stem = "A - Kept", ext = "pdf" } })
    local named = store:listing()[1]
    eq(named.file_stem, "A - Kept", "file stem stored")
    eq(named.file_ext, "pdf", "file suffix stored")
    eq(next(store:unnamedFormats()), nil, "no unnamed books left")
    -- A new title from the catalog keeps the name.
    store:upsertBooks({ { uuid = "old-1", title = "Renamed", authors = { "A" } } }, 2)
    eq(store:listing()[1].file_stem, "A - Kept", "title change keeps the file name")
    store:close()
end

-- Covers ------------------------------------------------------------------------------

do
    eq(Covers.imageType("RIFF\0\0\0\0WEBPVP8 xx"), "webp", "webp detected")
    eq(Covers.imageType("\255\216\255\224\0\16JFIF\0\1\1"), "jpg", "jpeg detected")
    eq(Covers.imageType("\137PNG\r\n\26\n\0\0\0\13"), "png", "png detected")
    eq(Covers.imageType("<html>Not found</html>"), nil, "html isn't an image")

    local Blitbuffer = require("ffi/blitbuffer")
    local png_path = TMP .. "/sample.png"
    local bb = Blitbuffer.new(30, 45, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_GRAY)
    bb:writePNG(png_path)
    bb:free()
    local f = io.open(png_path, "rb"); local png = f:read("*a"); f:close()

    local store = Store.open(TMP .. "/db/covers.sqlite3", false)
    local books = makeBooks(5)
    local server = Server.new(books, 10)
    newSync(store, server, 100):full()
    local with_cover, downloaded = store:coverCounts()
    eq(with_cover, 5, "books with a cover on the server")
    eq(downloaded, 0, "none downloaded yet")
    local missing = store:missingCovers(nil, 0)
    eq(#missing, 5, "all covers missing")
    eq(missing[1].id, books[5].uuid, "newest book first")
    eq(missing[1].href, "/opds/cover/1005", "cover link")

    local dir = TMP .. "/covers"
    rmrf(dir); mkdir(dir)
    local asked = {}
    local fetch = function(url)
        table.insert(asked, url)
        if url:find("/1001$") then return "<html>oops</html>" end
        if url:find("/1002$") then return nil, "404", "http" end
        return png
    end
    local r = Covers.download(fetch, ORIGIN .. "/", store, dir, store:missingCovers(nil, 0),
        { now = function() return 5000 end })
    eq(r.fetched, 3, "covers downloaded")
    eq(r.failed, 2, "bad responses counted as failed")
    eq(asked[1], ORIGIN .. "/opds/cover/1005", "cover URL resolved against the catalog")
    local res = r.results[books[5].uuid]
    check(res and res.w == 30 and res.h == 45, "image size recorded")
    check(lfs.attributes(dir .. "/" .. res.file, "mode") == "file", "cover file written")
    eq(res.file, books[5].uuid:sub(1, 2):lower() .. "/" .. books[5].uuid .. ".png",
        "cover in a subfolder named after the start of the UUID")
    check(lfs.attributes(dir .. "/" .. res.file .. ".part") == nil, "no partial file left")
    eq(r.results[books[1].uuid], false, "html response failed")
    local _w, have = store:coverCounts()
    eq(have, 3, "store knows the downloaded covers")
    eq(#store:missingCovers(nil, 1000), 0, "failed covers aren't retried at once")
    eq(#store:missingCovers(nil, 6000), 2, "failed covers retried later")
    local l = {}
    for _i, b in ipairs(store:listing()) do l[b.id] = b end
    eq(l[books[5].uuid].cover_w, 30, "listing has the cover size")
    eq(l[books[1].uuid].cover_failed, 5000, "listing has the failure time")

    -- "Download missing covers" retries covers that failed recently.
    local retry = Covers.downloadMissing(fetch, ORIGIN .. "/", store, dir,
        { now = function() return 5001 end, retry_all = true })
    eq(retry.fetched + retry.failed, 2, "retry_all includes recent failures")

    -- A lost network stops the batch without marking anything failed.
    store:setCoverFailed(books[1].uuid, nil)
    store:setCoverFailed(books[2].uuid, nil)
    local calls = 0
    local offline = Covers.download(function()
        calls = calls + 1
        return nil, "Network error: timeout", "network"
    end, ORIGIN .. "/", store, dir, store:missingCovers(nil, 0), { now = function() return 7000 end })
    eq(calls, 1, "batch stops at the first network error")
    eq(offline.failed, 0, "network errors aren't failures")
    check(offline.network_error ~= nil, "network error reported")
    eq(#store:missingCovers(nil, 0), 2, "covers still wanted after a network error")

    -- A deadline stops the batch.
    local t = 0
    local r2 = Covers.download(fetch, ORIGIN .. "/", store, dir, store:missingCovers(nil, 6000),
        { now = function() t = t + 1; return t end, deadline = 2 })
    eq(r2.fetched + r2.failed, 1, "deadline respected")

    -- A new cover link makes the cover missing again; unchanged ones are kept.
    books[5].cover_href = "/opds/cover/1005?v=2"
    newSync(store, server, 150):full()
    local l2 = {}
    for _i, b in ipairs(store:listing()) do l2[b.id] = b end
    eq(l2[books[5].uuid].cover_file, nil, "changed cover link forgets the file")
    eq(l2[books[5].uuid].cover_w, nil, "changed cover link forgets the size")
    eq(l2[books[4].uuid].cover_file ~= nil, true, "unchanged cover kept")
    local again = store:missingCovers(nil, 0)
    local wanted = false
    for _i, m in ipairs(again) do
        if m.id == books[5].uuid then wanted = m.href == "/opds/cover/1005?v=2" end
    end
    check(wanted, "changed cover downloaded again, from the new link")

    -- Calibre-Web keeps the link (/opds/cover/<id>) but a new cover rewrites
    -- the book: a changed file size downloads the cover again, keeping the
    -- old file until then.
    local function row(id)
        for _i, b in ipairs(store:listing()) do
            if b.id == id then return b end
        end
    end
    local old_file = row(books[4].uuid).cover_file
    check(old_file ~= nil, "book 4 has a cover")
    eq(row(books[4].uuid).cover_stale, nil, "not stale before")
    newSync(store, server, 160):full()
    eq(row(books[4].uuid).cover_stale, nil, "same size: not stale")
    books[4].size = 2222
    newSync(store, server, 170):full()
    eq(row(books[4].uuid).cover_stale, true, "changed size: stale")
    eq(row(books[4].uuid).cover_file, old_file, "old cover kept until the new one arrives")
    local stale_wanted = false
    for _i, m in ipairs(store:missingCovers(nil, 0)) do
        if m.id == books[4].uuid then stale_wanted = true end
    end
    check(stale_wanted, "stale cover downloaded again")
    local _wc, have_before = store:coverCounts()
    newSync(store, server, 175):full()
    eq(row(books[4].uuid).cover_stale, true, "still stale on the next sync")
    Covers.download(function() return png end, ORIGIN .. "/", store, dir,
        { { id = books[4].uuid, href = "/opds/cover/1004" } }, { now = function() return 8000 end })
    eq(row(books[4].uuid).cover_stale, nil, "downloaded: not stale")
    local _wc2, have_after = store:coverCounts()
    eq(have_after, have_before, "refetch doesn't change the cover count")
    -- "Refresh all covers" and a download mark covers stale.
    eq(store:markCoversStale({ books[4].uuid, "no-such-book" }), 1, "one book marked")
    eq(row(books[4].uuid).cover_stale, true, "marked stale")
    eq(row(books[3].uuid).cover_stale, nil, "others untouched")
    check(store:markCoversStale() >= 2, "all downloaded covers marked")
    eq(row(books[5].uuid).cover_stale, nil, "books without a cover file not marked")

    -- Stale covers are asked for with their ETag / Last-Modified: a changed
    -- cover keeps its link and the catalog doesn't say it changed.
    do
        local cstore = Store.open(TMP .. "/db/check.sqlite3", false)
        local cbooks = makeBooks(3)
        newSync(cstore, Server.new(cbooks, 10), 100):full()
        local cdir = TMP .. "/covers-check"
        rmrf(cdir); mkdir(cdir)
        local etags, sent = {}, {}
        local cfetch = function(url, headers)
            local id = url:match("/(%d+)$")
            sent[id] = headers or false
            local tag = etags[id] or '"v1"'
            if headers and headers["If-None-Match"] == tag then return nil, "not modified", "not_modified" end
            return png, nil, nil, { etag = tag, ["last-modified"] = "Mon, 09 Nov 2026 03:29:15 GMT" }
        end
        local t = 1000
        local clock = function() return t end
        local first = Covers.download(cfetch, ORIGIN .. "/", cstore, cdir, cstore:missingCovers(nil, 0), { now = clock })
        eq(first.fetched, 3, "check: covers downloaded")
        eq(sent["1001"], false, "first download isn't conditional")
        eq(#cstore:missingCovers(nil, 0), 0, "downloaded: nothing missing")

        -- "Refresh all covers", with one cover changed on the server.
        etags["1002"] = '"v2"'
        eq(cstore:markCoversStale(), 3, "all marked stale")
        local stale = cstore:missingCovers(nil, 0)
        eq(#stale, 3, "stale covers wanted")
        eq(stale[1].etag, '"v1"', "stale covers carry their ETag")
        eq(stale[1].modified, "Mon, 09 Nov 2026 03:29:15 GMT", "and Last-Modified")
        t = 5000
        local rr = Covers.downloadMissing(cfetch, ORIGIN .. "/", cstore, cdir, { now = clock, limit = 10 })
        eq(sent["1001"]["If-None-Match"], '"v1"', "conditional request with the ETag")
        eq(sent["1001"]["If-Modified-Since"], "Mon, 09 Nov 2026 03:29:15 GMT", "and Last-Modified")
        eq(rr.unchanged, 2, "refresh: unchanged covers")
        eq(rr.fetched, 1, "refresh: changed cover downloaded")
        eq(rr.failed, 0, "refresh: nothing failed")
        eq(#cstore:missingCovers(nil, 0), 0, "refresh: no longer stale")
        eq(rr.more, false, "refresh: done")
        cstore:markCoversStale({ cbooks[2].uuid })
        eq(cstore:missingCovers(nil, 0)[1].etag, '"v2"', "new ETag recorded")
        local _wc, have = cstore:coverCounts()
        eq(have, 3, "covers still counted")

        -- After a sync, prefetch doesn't check kept covers.
        cstore:setCoverUnchanged(cbooks[2].uuid, t)
        sent = {}
        etags["1003"] = '"v3"'
        local p = Covers.prefetch(cfetch, ORIGIN .. "/", cstore, cdir, { now = clock, limit = 10 })
        eq(p.fetched + p.unchanged, 0, "prefetch: kept covers left alone")
        eq(next(sent), nil, "prefetch: nothing asked for")

        -- A network error stops the refresh, leaving the covers stale.
        cstore:markCoversStale()
        t = 7000
        local off = Covers.downloadMissing(function() return nil, "timeout", "network" end, ORIGIN .. "/",
            cstore, cdir, { now = clock, limit = 10 })
        check(off.network_error ~= nil, "refresh: network error reported")
        eq(#cstore:missingCovers(nil, 0), 3, "refresh: still stale after a network error")
        cstore:close()
    end

    -- Books gone from the catalog lose their cover file.
    local f2 = io.open(dir .. "/stray.webp", "w"); f2:write("x"); f2:close()
    table.remove(books, 5)
    newSync(store, server, 200):full()
    eq(Covers.cleanup(store, dir), 2, "unused cover files removed")
    check(lfs.attributes(dir .. "/" .. res.file) == nil, "removed book's cover deleted")

    -- File names: a safe id's never change (the covers kept stay valid);
    -- any other id becomes a hash.
    eq(Covers.fileFor("0F3c-1", "webp"), "0f/0F3c-1.webp", "safe id: its own name")
    eq(Covers.fileFor("7", "png"), "_/7.png", "short id: catch-all subfolder")
    local names = {}
    for _i, id in ipairs({ "..x", "../../../etc/x", "https://example.org/books/1", "a/b", "a.b", "", "x\0y" }) do
        local name = Covers.fileFor(id, "png")
        check(name:match("^%x%x/_%x+%.png$") ~= nil and not names[name], "unsafe id hashed: " .. name)
        eq(Covers.fileFor(id, "png"), name, "unsafe id: the same name each time")
        names[name] = true
    end
    do
        local ids = { "../../escaped", "https://example.org/books/1" }
        store:upsertBooks({ { uuid = ids[1], title = "E", cover = "/c/e" }, { uuid = ids[2], title = "U", cover = "/c/u" } }, 300)
        local odd = Covers.download(function() return png end, ORIGIN .. "/", store, dir,
            { { id = ids[1], href = "/c/e" }, { id = ids[2], href = "/c/u" } })
        eq(odd.fetched, 2, "unsafe ids: covers saved")
        check(not lfs.attributes(TMP .. "/escaped.png"), "unsafe ids: nothing outside the covers folder")
        for _i, id in ipairs(ids) do
            eq(lfs.attributes(dir .. "/" .. odd.results[id].file, "mode"), "file", "unsafe id: cover in the folder")
            eq(row(id).cover_file, odd.results[id].file, "unsafe id: cover recorded")
        end
        eq(Covers.cleanup(store, dir), 0, "unsafe ids: covers kept by cleanup")
    end

    -- Two processes at once. Each writes to a .part file of its own, and a
    -- cover saved while cleanup is looking at the folder isn't removed.
    do
        local id = books[3].uuid
        local final = dir .. "/" .. Covers.fileFor(id, "png")
        local real_rename, tmp_name = os.rename, nil
        os.rename = function(a, b) -- luacheck: ignore 122
            if b == final then tmp_name = a end
            return real_rename(a, b)
        end
        Covers.download(function() return png end, ORIGIN .. "/", store, dir, { { id = id, href = "/c" } })
        os.rename = real_rename -- luacheck: ignore 122
        eq(tmp_name, final .. "." .. require("ffi").C.getpid() .. ".part", "the .part file is this process's own")
        check(not lfs.attributes(tmp_name), "and gone afterwards")

        store:setCover(id, nil, nil, nil)
        local stale_part = final .. ".99999.part"
        local pf = io.open(stale_part, "w"); pf:write("x"); pf:close()
        local other = Store.open(store.path, false)
        local real_files, calls = Store.coverFiles, 0
        store.coverFiles = function(self)
            local used = real_files(self)
            calls = calls + 1
            -- Another process saves the cover right after cleanup read what's used.
            if calls == 1 then
                Covers.download(function() return png end, ORIGIN .. "/", other, dir, { { id = id, href = "/c" } })
            end
            return used
        end
        eq(Covers.cleanup(store, dir), 1, "cleanup: only the dead download's .part file removed")
        store.coverFiles = nil
        eq(calls, 2, "cleanup: checked again before removing")
        eq(lfs.attributes(final, "mode"), "file", "cleanup: a cover saved meanwhile is kept")
        check(not lfs.attributes(stale_part), "cleanup: .part file gone")
        eq(row(id).cover_file, Covers.fileFor(id, "png"), "cleanup: and still recorded")

        -- While another process is saving a cover (it has the write lock),
        -- nothing is removed.
        pf = io.open(stale_part, "w"); pf:write("x"); pf:close()
        store.conn:set_busy_timeout(50)
        other:exclusive(function()
            eq(Covers.cleanup(store, dir), 0, "cleanup: nothing removed during another's save")
        end)
        eq(lfs.attributes(stale_part, "mode"), "file", "cleanup: its .part file left alone")
        store.conn:set_busy_timeout(5000)
        eq(Covers.cleanup(store, dir), 1, "cleanup: removed by the next one")

        -- An error under the lock undoes what was written and lets go of it.
        local ok = pcall(store.exclusive, store, function() store:setMeta("undone", "1") error("x") end)
        check(not ok and store:getMeta("undone") == nil, "exclusive: an error is passed on, and undone")
        other:setMeta("after", "1")
        eq(store:getMeta("after"), "1", "exclusive: the lock is let go")
        other:close()
    end
    store:close()

    -- A first sync backfills every cover, a batch at a time.
    local bstore = Store.open(TMP .. "/db/backfill.sqlite3", false)
    newSync(bstore, Server.new(makeBooks(7), 10), 100):full()
    local bdir = TMP .. "/covers-backfill"
    rmrf(bdir); mkdir(bdir)
    local good = function() return png end
    local clock = function() return 9000 end
    local b1 = Covers.prefetch(good, ORIGIN .. "/", bstore, bdir, { limit = 3, now = clock })
    check(b1.backfill and b1.more, "first prefetch backfills and asks for more")
    eq(b1.fetched, 3, "first batch")
    local lost = Covers.prefetch(function() return nil, "timeout", "network" end,
        ORIGIN .. "/", bstore, bdir, { limit = 3, now = clock })
    check(lost.backfill and not lost.more, "lost network stops the chain")
    eq(bstore:getMeta("covers_backfill"), "1", "backfilling resumes after the next sync")
    local b2 = Covers.prefetch(good, ORIGIN .. "/", bstore, bdir, { limit = 3, now = clock })
    check(b2.backfill and b2.more, "resumed with most covers already downloaded")
    local b3 = Covers.prefetch(good, ORIGIN .. "/", bstore, bdir, { limit = 3, now = clock })
    eq(b3.fetched, 1, "last batch")
    check(b3.backfill_done and not b3.more, "backfill finished")
    eq(bstore:getMeta("covers_backfill"), nil, "backfill flag cleared")
    -- Later syncs: a few new books get one batch, no backfill.
    newSync(bstore, Server.new(makeBooks(9), 10), 200):full()
    local later = Covers.prefetch(good, ORIGIN .. "/", bstore, bdir, { limit = 3, now = clock })
    check(not later.backfill and not later.more, "no backfill when most covers are here")
    eq(later.fetched, 2, "new books' covers fetched")

    -- A job that dies leaves the cover it was on; it's then skipped.
    newSync(bstore, Server.new(makeBooks(12), 10), 300):full()
    local died = pcall(Covers.downloadMissing, function(url)
        if url:find("/1011$") then error("decoder crash") end
        return png
    end, ORIGIN .. "/", bstore, bdir, { limit = 3, now = clock, track = true })
    check(not died, "simulated crash")
    eq(bstore:getMeta(Covers.PROGRESS_KEY), books_uuid(11), "cover being worked on recorded")
    eq(Covers.recoverCrash(bstore, 9500), books_uuid(11), "crashed cover found")
    eq(bstore:getMeta(Covers.PROGRESS_KEY), nil, "progress cleared")
    -- "Download missing covers" batches skip covers that failed during it
    -- (books 12 done, 11 crashed, 10 left).
    local m1 = Covers.downloadMissing(good, ORIGIN .. "/", bstore, bdir,
        { limit = 1, now = clock, retry_before = 9400, track = true })
    check(m1.fetched == 1 and not m1.more, "crashed cover left out of the run")
    bstore:setCover(books_uuid(10), nil, nil, nil)
    local m2 = Covers.downloadMissing(good, ORIGIN .. "/", bstore, bdir,
        { limit = 1, now = clock, retry_before = 9400, track = true })
    check(m2.fetched == 1 and not m2.left, "batch then finds nothing left")
    local m3 = Covers.downloadMissing(good, ORIGIN .. "/", bstore, bdir,
        { limit = 1, now = clock, retry_before = 9600, track = true })
    eq(m3.fetched, 1, "a later run retries the crashed cover")
    eq(bstore:getMeta(Covers.PROGRESS_KEY), nil, "finished batch leaves no progress mark")
    bstore:close()

    -- Cover states.
    local can = true
    Virtual.canFetchCovers = function() return can end
    local ready = { id = "r", cover = png_path, cover_w = 30, cover_h = 45 }
    eq(Virtual.coverState(ready), "ready", "downloaded cover is ready")
    local unsized = { id = "u", cover = png_path }
    eq(Virtual.coverState(unsized), "ready", "cover size found by decoding")
    eq(unsized.cover_w, 30, "decoded size kept")
    local pending = { id = "p", cover_href = "/opds/cover/1" }
    eq(Virtual.coverState(pending), "pending", "cover can be downloaded")
    can = false
    eq(Virtual.coverState(pending), "none", "offline: no cover for now")
    can = true
    pending.cover_failed = 1
    eq(Virtual.coverState(pending), "none", "failed cover isn't asked for again")
    eq(Virtual.coverState({ id = "n" }), "none", "no cover on the server")

    -- A stored cover's path is made when it's needed, from covers_dir.
    local dir_before = Virtual.covers_dir
    local png_dir, png_name = png_path:match("^(.*)/([^/]+)$")
    Virtual.covers_dir = png_dir
    local stored = { id = "s", cover_file = png_name, cover_w = 30, cover_h = 45, cover_href = "/opds/cover/2" }
    eq(Virtual.coverPath(stored), png_path, "stored cover: path from covers_dir and cover_file")
    eq(Virtual.coverState(stored), "ready", "stored cover is ready")
    stored.cover = false -- couldn't be decoded
    eq(Virtual.coverPath(stored), nil, "a cover that couldn't be decoded has no path")
    eq(Virtual.coverState(stored), "pending", "and is downloaded again")
    eq(Virtual.coverPath({ id = "own", cover = "/x.png", cover_file = "y.png" }), "/x.png", "a book's own cover comes first")
    Virtual.covers_dir = nil
    eq(Virtual.coverPath({ id = "nd", cover_file = png_name }), nil, "no covers folder: no path")
    Virtual.covers_dir = dir_before
    Virtual.canFetchCovers = nil
end

-- On-demand covers: one kept here is asked for only if it changed -------------------------

do
    local dir = TMP .. "/validators"
    os.execute("mkdir -p '" .. dir .. "/u'")
    local store = Store.open(TMP .. "/db/validators.sqlite3", false)
    local list = {}
    for _i, id in ipairs({ "kept", "nofile", "empty", "notshown", "none" }) do
        store:upsertBooks({ { uuid = id, title = id, cover = "/c/" .. id } }, 1)
        if id ~= "none" then store:setCover(id, "u/" .. id .. ".png", 1, 1, { etag = '"' .. id .. '"', modified = "Mon" }) end
        table.insert(list, { id = id, href = "/c/" .. id, shown = id ~= "notshown" and id ~= "none" })
    end
    for _i, id in ipairs({ "kept", "notshown", "empty" }) do
        local f = io.open(dir .. "/u/" .. id .. ".png", "w")
        if id ~= "empty" then f:write("x") end
        f:close()
    end
    store:markCoversStale()
    Covers.addValidators(store, dir, list)
    local sent = {}
    local png = io.open(TMP .. "/sample.png", "rb"):read("*a")
    local r = Covers.download(function(url, headers)
        sent[url:match("[^/]+$")] = headers and headers["If-None-Match"] or "all"
        if headers then return nil, "not modified", "not_modified" end
        return png, nil, nil, {}
    end, ORIGIN .. "/", store, dir, list)
    eq(sent.kept, '"kept"', "a stale cover: only if it changed")
    for _i, id in ipairs({ "nofile", "empty", "notshown", "none" }) do eq(sent[id], "all", id .. ": fetched whole") end
    check(r.unchanged == 1 and r.fetched == 4, "one unchanged, the rest fetched")
    eq(#store:missingCovers(), 0, "none stale or missing afterwards")
    store:close()
end

-- Full-size covers for the sleep screen ---------------------------------------------------

do
    -- The feed keeps the full image's link when the thumbnail is another one.
    local function entry(links)
        return Feed.parse([[<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom"><entry><title>X</title>
<id>urn:uuid:33333333-3333-4333-8333-333333333333</id>
<link rel="http://opds-spec.org/acquisition" href="/opds/download/7/epub/" type="application/epub+zip"/>
]] .. links .. [[</entry></feed>]]).books[1]
    end
    local both = entry([[<link href="/opds/cover/7" rel="http://opds-spec.org/image"/>
<link href="/opds/thumb/7" rel="http://opds-spec.org/image/thumbnail"/>]])
    eq(both.cover, "/opds/thumb/7", "sleep cover: list cover is the thumbnail")
    eq(both.cover_full, "/opds/cover/7", "sleep cover: full image kept")
    local same = entry([[<link href="/opds/cover/7" rel="http://opds-spec.org/image"/>
<link href="/opds/cover/7" rel="http://opds-spec.org/image/thumbnail"/>]])
    eq(same.cover_full, nil, "sleep cover: same link twice: no full image")
    local only = entry([[<link href="/opds/cover/7" rel="http://opds-spec.org/image"/>]])
    eq(only.cover, "/opds/cover/7", "sleep cover: image alone is the list cover")
    eq(only.cover_full, nil, "sleep cover: image alone: no full image")

    -- Stored, and given with the listing.
    local SQ3 = require("lua-ljsqlite3/init")
    local path = TMP .. "/db/sleep.sqlite3"
    os.remove(path)
    local store = Store.open(path, false)
    store:upsertBooks({ { uuid = "s-1", title = "S", cover = "/t/1", cover_full = "/c/1" },
        { uuid = "s-2", title = "T", cover = "/t/2" } }, 1)
    local rows = {}
    for _i, b in ipairs(store:listing()) do rows[b.id] = b end
    eq(rows["s-1"].cover_full_href, "/c/1", "sleep cover: link in the listing")
    eq(rows["s-2"].cover_full_href, nil, "sleep cover: none without one")
    store:upsertBooks({ { uuid = "s-1", title = "S", cover = "/t/1" } }, 2)
    eq(store:listing()[1].cover_full_href, nil, "sleep cover: a sync without it clears it")
    store:close()

    -- Schema 9 is upgraded in place: books and downloaded covers kept.
    path = TMP .. "/db/v9.sqlite3"
    os.remove(path)
    local conn = SQ3.open(path)
    conn:exec([[CREATE TABLE books (uuid TEXT PRIMARY KEY, calibre_id INTEGER, title TEXT, authors TEXT,
        tags TEXT, language TEXT, publisher TEXT, published INTEGER, added INTEGER, pages INTEGER,
        summary TEXT, formats TEXT, cover TEXT, size INTEGER, series TEXT, series_index REAL, seen INTEGER,
        series_seen INTEGER, cover_file TEXT, cover_w INTEGER, cover_h INTEGER, cover_failed INTEGER,
        match_title TEXT, match_author TEXT, cover_stale INTEGER, cover_etag TEXT, cover_modified TEXT,
        cover_checked INTEGER, file_stem TEXT, file_ext TEXT);
        CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE local_files (path TEXT PRIMARY KEY, mtime INTEGER, size INTEGER, uuids TEXT,
            title TEXT, authors TEXT, md5 TEXT);
        INSERT INTO books (uuid, title, cover, cover_file) VALUES ('v9-1', 'Kept', '/t/9', 'v9/v9-1.png');
        INSERT INTO meta VALUES ('last_full_sync', '123');
        PRAGMA user_version=9;]])
    conn:close()
    store = Store.open(path, false)
    eq(store:count(), 1, "schema 9: books kept")
    eq(store:getMeta("last_full_sync"), "123", "schema 9: sync state kept")
    eq(store:listing()[1].cover_file, "v9/v9-1.png", "schema 9: downloaded cover kept")
    store:upsertBooks({ { uuid = "v9-1", title = "Kept", cover = "/t/9", cover_full = "/c/9" } }, 2)
    eq(store:listing()[1].cover_full_href, "/c/9", "schema 9: full image link stored after upgrade")
    eq(store:listing()[1].cover_file, "v9/v9-1.png", "schema 9: same list cover still downloaded")
    store:close()
    store = Store.open(path, false)
    eq(store:count(), 1, "schema 10: opened again unchanged")
    store:close()

    -- Downloading one: kept alone in the sleep folder.
    local Blitbuffer = require("ffi/blitbuffer")
    local png_path = TMP .. "/sleep-sample.png"
    local bb = Blitbuffer.new(60, 90, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_GRAY)
    bb:writePNG(png_path)
    bb:free()
    local f = io.open(png_path, "rb"); local png = f:read("*a"); f:close()
    local dir = TMP .. "/covers-sleep"
    rmrf(dir); mkdir(dir)
    local asked
    local fetch = function(url) asked = url; return png end
    local A = "aaaaaaaa-1111-4000-8000-000000000001"
    local B = "aaaaaaaa-1111-4000-8000-000000000002"
    eq(Covers.sleepCoverPath(dir, A), nil, "sleep cover: none yet")
    local r = Covers.downloadSleepCover(fetch, ORIGIN .. "/opds", dir, { id = A, href = "/opds/cover/1" })
    eq(asked, ORIGIN .. "/opds/cover/1", "sleep cover: link resolved against the server")
    eq(r.file, dir .. "/sleep/" .. A .. ".png", "sleep cover: saved by id")
    eq(r.w, 60, "sleep cover: measured")
    eq(Covers.sleepCoverPath(dir, A), r.file, "sleep cover: found")
    r = Covers.downloadSleepCover(fetch, ORIGIN .. "/opds", dir, { id = B, href = "/opds/cover/2" })
    eq(Covers.sleepCoverPath(dir, B), r.file, "sleep cover: newer one saved")
    eq(Covers.sleepCoverPath(dir, A), nil, "sleep cover: older one removed")

    r = Covers.downloadSleepCover(function() return "<html>no</html>" end, ORIGIN, dir, { id = A, href = "/x" })
    check(r.failed and not r.file, "sleep cover: not an image: failed")
    r = Covers.downloadSleepCover(function() return nil, "404", "http" end, ORIGIN, dir, { id = A, href = "/x" })
    check(r.failed, "sleep cover: HTTP error: failed")
    r = Covers.downloadSleepCover(function() return nil, "timeout", "network" end, ORIGIN, dir, { id = A, href = "/x" })
    eq(r.network_error, "timeout", "sleep cover: network error reported")
    check(Covers.downloadSleepCover(fetch, ORIGIN, dir, { id = "../evil", href = "/x" }).failed,
        "sleep cover: odd ids refused")
    eq(Covers.sleepCoverPath(dir, "../evil"), nil, "sleep cover: odd ids never looked up")
    eq(Covers.sleepCoverPath(dir, B), dir .. "/sleep/" .. B .. ".png", "sleep cover: failures keep the one there")

    -- Cleaning up the list covers leaves it alone.
    store = Store.open(TMP .. "/db/sleep.sqlite3", false)
    Covers.cleanup(store, dir)
    store:close()
    eq(Covers.sleepCoverPath(dir, B), dir .. "/sleep/" .. B .. ".png", "sleep cover: kept by cleanup")
end

-- HTTP: redirects, and where the login goes ------------------------------------------

do
    local Http = require("athenaeum/catalog/http")
    local http = require("socket.http")
    local real_request = http.request
    local account = { url = "https://books.test/opds", username = "ann", password = "pw" }
    local auth = Http.auth(account)
    -- pages: url -> { code, headers, body }. As LuaSocket does, a page's body
    -- goes to the sink in pieces, closed by a nil.
    local pages, asked
    http.request = function(r)
        asked[#asked + 1] = { url = r.url, auth = r.headers["Authorization"], etag = r.headers["If-None-Match"] }
        eq(r.redirect, false, "LuaSocket never follows redirects itself")
        local p = pages[r.url]
        if not p then return nil, "connection refused" end
        if p[3] then
            for i = 1, #p[3], 4 do
                local ok, err = r.sink(p[3]:sub(i, i + 3))
                if not ok then return nil, err end
            end
            if p.cut then return nil, "closed" end
            r.sink(nil)
        end
        return 1, p[1], p[2] or {}, "HTTP/1.1 " .. p[1]
    end
    local function get(p, url, headers)
        pages, asked = p, {}
        return Http.get(account, url or "https://books.test/a", headers)
    end

    local body, headers, err, kind, _
    body, _, _, headers = get({
        ["https://books.test/a"] = { 302, { location = "/b?x=1" }, "moved page" },
        ["https://books.test/b?x=1"] = { 308, { location = "HTTPS://Books.test:443/c" }, "moved again" },
        ["https://Books.test:443/c"] = { 200, { etag = '"v1"' }, "the feed" },
    })
    -- (LuaSocket's url.absolute keeps the Location's spelling, but for the scheme.)
    eq(body, "the feed", "same origin: only the last page's body")
    eq(headers and headers.etag, '"v1"', "same origin: the last page's headers")
    eq(#asked, 3, "same origin: followed")
    check(asked[1].auth == auth and asked[2].auth == auth and asked[3].auth == auth, "same origin: login kept")

    for name, target in pairs({ host = "https://evil.test/x", port = "https://books.test:8443/x" }) do
        body = get({ ["https://books.test/a"] = { 302, { location = target } }, [target] = { 200, nil, "ok" } })
        eq(body, "ok", "another " .. name .. ": followed")
        check(asked[1].auth == auth and asked[2].auth == nil, "another " .. name .. ": login not sent")
    end
    account.url = "http://books.test/opds"
    body = get({ ["http://books.test/a"] = { 301, { location = "https://books.test/a" } },
        ["https://books.test/a"] = { 200, nil, "ok" } }, "http://books.test/a")
    check(body == "ok" and asked[1].auth == auth and asked[2].auth == nil, "another scheme: login not sent")
    account.url = "https://books.test/opds"
    get({ ["https://books.test/a"] = { 302, { location = "//evil.test/x" } },
        ["https://evil.test/x"] = { 302, { location = "https://books.test/b" } },
        ["https://books.test/b"] = { 200, nil, "ok" } })
    check(#asked == 3 and asked[2].auth == nil and asked[3].auth == nil, "sent back by another host: still no login")
    body, err, kind = get({ ["https://books.test/a"] = { 302, { location = "https://login.test/x" } },
        ["https://login.test/x"] = { 401 } })
    check(body == nil and kind == "http" and err:find("https://login.test:443", 1, true),
        "a login wanted elsewhere: says where: " .. tostring(err))

    -- The first request: a link in the catalog may lead anywhere too.
    local function link(catalog, url, expected, with_login, name)
        account.url = catalog
        body = get({ [expected] = { 200, nil, "ok" } }, url)
        eq(body, "ok", name .. ": asked for " .. tostring(asked[1].url))
        eq(asked[1].auth, with_login and auth or nil, name .. (with_login and ": login sent" or ": login not sent"))
    end
    local HTTPS, HTTP = "https://books.test/opds", "http://books.test/opds"
    link(HTTPS, "HTTPS://Books.test:443/c", "https://Books.test:443/c", true, "same origin, spelt differently")
    link(HTTP, "http://books.test/c", "http://books.test/c", true, "an http catalog")
    link(HTTPS, "https://other.test/c", "https://other.test/c", false, "link to another host")
    link(HTTPS, "http://other.test/c", "http://other.test/c", false, "http link to another host")
    link(HTTPS, "https://books.test.evil.test/c", "https://books.test.evil.test/c", false, "a host that starts alike")
    link(HTTPS, "https://books.test@evil.test/c", "https://books.test@evil.test/c", false, "the host as a user name")
    link(HTTPS, "https://books.test:8443/c", "https://books.test:8443/c", false, "link to another https port")
    link(HTTP, "http://books.test:8083/c", "http://books.test:8083/c", false, "http catalog, another port")
    link(HTTP, "https://books.test/c", "https://books.test/c", false, "http catalog, https link")
    -- As from behind a reverse proxy: asked at the catalog's own address.
    link(HTTPS, "http://books.test/c;p?x=1&y=%20", "https://books.test/c;p?x=1&y=%20", true, "http link")
    link(HTTPS, "http://Books.test:8083/c", "https://books.test/c", true, "http link to an internal port")
    link("https://books.test:8443/opds", "http://books.test/c", "https://books.test:8443/c", true,
        "http link, catalog on its own port")
    link("https://[::1]:8443/opds", "http://[::1]/c", "https://[::1]:8443/c", true, "http link, IPv6")
    account.url = HTTPS
    body, err, kind = get({ ["https://other.test/c"] = { 401 } }, "https://other.test/c")
    check(body == nil and kind == "http" and err:find("https://other.test:443", 1, true),
        "link to a host that wants a login: says where: " .. tostring(err))
    get({ ["https://other.test/c"] = { 302, { location = "https://books.test/b" } },
        ["https://books.test/b"] = { 200, nil, "ok" } }, "https://other.test/c")
    check(#asked == 2 and asked[1].auth == nil and asked[2].auth == nil, "another host leads back: still no login")
    pages, asked = { ["https://cdn.test/book"] = { 200, nil, "bytes" } }, {}
    check(Http.download(account, "https://cdn.test/book", TMP .. "/linked.epub") == true and asked[1].auth == nil,
        "download link to another host: login not sent")
    os.remove(TMP .. "/linked.epub")

    body, err, kind = get({ ["https://books.test/a"] = { 302, { location = "http://other.test/b" }, "x" },
        ["http://other.test/b"] = { 200, nil, "plain" } })
    check(body == nil and kind == "http" and #asked == 1 and err:find("https to http", 1, true), "https to http: refused")
    -- To http on the catalog's own host (a reverse proxy): as for links.
    for name, location in pairs({ ["default port"] = "http://books.test/b", ["internal port"] = "http://books.test:8083/b" }) do
        body = get({ ["https://books.test/a"] = { 302, { location = location }, "x" },
            ["https://books.test/b"] = { 200, nil, "ok" } })
        check(body == "ok" and #asked == 2 and asked[2].auth == auth,
            "http redirect on the catalog's host, " .. name .. ": asked at its own address, with the login")
    end
    account.url = "https://books.test:8443/opds"
    body = get({ ["https://books.test:8443/a"] = { 302, { location = "http://books.test/b" } },
        ["https://books.test:8443/b"] = { 200, nil, "ok" } }, "https://books.test:8443/a")
    check(body == "ok" and asked[2].auth == auth, "http redirect, catalog on its own port")
    account.url = "https://books.test/opds"
    body = get({ ["https://books.test/a"] = { 302, { location = "https://other.test/x" } },
        ["https://other.test/x"] = { 302, { location = "http://books.test/b" } },
        ["https://books.test/b"] = { 200, nil, "ok" } })
    check(body == "ok" and asked[2].auth == nil and asked[3].auth == nil, "by way of another host: login stays dropped")
    body, err, kind = get({ ["https://books.test/a"] = { 302, { location = "http://books.test/a" } } })
    check(body == nil and kind == "http" and #asked == 6 and err:find("Too many redirects", 1, true),
        "a page redirected to its own http address: ends")
    body, _, kind = get({ ["https://books.test/a"] = { 302, { location = "file:///etc/passwd" } } })
    check(body == nil and kind == "http" and #asked == 1, "neither http nor https: refused")
    body, err, kind = get({ ["https://books.test/a"] = { 302, { location = "/a" } } })
    check(body == nil and kind == "http" and err:find("Too many redirects", 1, true), "a redirect loop ends")
    eq(#asked, 6, "after five redirects")
    body, err, kind = get({ ["https://books.test/a"] = { 302 } })
    check(body == nil and kind == "http" and err:find("302", 1, true), "a redirect to nowhere is an error")

    body, _, kind = get({ ["https://books.test/a"] = { 304 } }, nil, { ["If-None-Match"] = '"v1"' })
    check(body == nil and kind == "not_modified" and asked[1].etag == '"v1"', "304")
    body, _, kind = get({ ["https://books.test/a"] = { 302, { location = "/b" }, "moved" },
        ["https://books.test/b"] = { 304 } }, nil, { ["If-None-Match"] = '"v1"' })
    check(body == nil and kind == "not_modified" and asked[2].etag == '"v1"', "304 after a redirect")
    _, err, kind = get({ ["https://books.test/a"] = { 401 } })
    check(kind == "http" and err:find("refused the user name", 1, true), "a refused login")
    _, _, kind = get({ ["https://books.test/a"] = { 302, { location = "/gone" } } })
    eq(kind, "network", "not reached after a redirect: a network error")

    -- An address that isn't http or https is refused, with a message.
    for _i, url in ipairs({ "books.test/opds", "books.test:8083/opds", "ftp://books.test/opds" }) do
        account.url = url
        body, err, kind = get({}, url)
        check(body == nil and kind == "http" and #asked == 0 and err:find("http:// or https://", 1, true),
            url .. ": says what's wrong: " .. tostring(err))
        local ok, _err, why = Sync.check(url, Http.fetcher(account))
        check(not ok and tostring(_err):find("http:// or https://", 1, true), "so does the catalog check " .. tostring(why))
    end
    account.url = "https://books.test/opds"

    -- Downloads: only the last page is in the file; on failure there's none.
    local path = TMP .. "/redirected.epub"
    local function download(p, to)
        pages, asked = p, {}
        return Http.download(account, "https://books.test/a", to or path)
    end
    local moved = { 302, { location = "https://cdn.test/book" }, "a long page saying the book is somewhere else" }
    check(download({ ["https://books.test/a"] = moved, ["https://cdn.test/book"] = { 200, nil, "book bytes" } }) == true,
        "download: redirect followed")
    local f = io.open(path, "rb")
    eq(f and f:read("*a"), "book bytes", "download: nothing of the redirect's page in the file")
    if f then f:close() end
    check(asked[1].auth == auth and asked[2].auth == nil, "download: login not sent to another host")
    for name, p in pairs({
        ["server error"] = { 500, nil, "error page" }, ["cut short"] = { 200, nil, "book by", cut = true },
        ["refused redirect"] = { 302, { location = "http://cdn.test/book" }, "moved" }, ["no body"] = { 404 },
    }) do
        local ok, derr = download({ ["https://books.test/a"] = p })
        check(not ok and type(derr) == "string", "download, " .. name .. ": " .. tostring(derr))
        check(not lfs.attributes(path), "download, " .. name .. ": no file left")
    end
    local ok, derr = download({}, TMP .. "/no-such-folder/x")
    check(not ok and derr:find("Can't write", 1, true) and #asked == 0, "download: a file that can't be written")
    if lfs.attributes("/dev/full") then
        local real_remove = os.remove
        os.remove = function() end -- luacheck: ignore 122 (it's a device)
        ok, derr = download({ ["https://books.test/a"] = { 200, nil, "book bytes" } }, "/dev/full")
        os.remove = real_remove -- luacheck: ignore 122
        check(not ok and derr:find("Can't write", 1, true), "download: a full disk is an error: " .. tostring(derr))
    end
    http.request = real_request
end
