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

-- Cover file names: any catalog id is safe ------------------------------------------------

do
    local md5 = require("ffi/sha2").md5
    local uuid = "0F3c1111-2222-4333-8444-555555555555"
    eq(Covers.fileFor(uuid, "webp"), "0f/" .. uuid .. ".webp", "a UUID's cover file name is unchanged")
    eq(Covers.fileFor("42", "jpg"), "42/42.jpg", "a short id's too")
    eq(Covers.fileFor("a-1", "jpg"), "_/a-1.jpg", "and one starting with a hyphen or single character")
    local odd = { "..x", "../../evil", "ab/../../../evil", "/etc/passwd", "https://books.test/id/7", "tag:x,2024:1",
        "a.b", "a b", "a\0b", "", string.rep("a", 300) }
    for _i, id in ipairs(odd) do
        eq(Covers.fileFor(id, "png"), "_/" .. md5(id) .. ".png", "odd id hashed: " .. id:sub(1, 30))
    end
    check(Covers.fileFor("tag:a", "png") ~= Covers.fileFor("tag:b", "png"), "different ids, different files")

    -- Downloaded, found again and cleaned up like any other.
    local dir = TMP .. "/covers-odd"
    rmrf(dir); mkdir(dir .. "/in")
    local f = io.open(TMP .. "/sample.png", "rb"); local png = f:read("*a"); f:close()
    local store = Store.open(TMP .. "/db/odd.sqlite3", false)
    store:upsertBooks({ { uuid = "https://books.test/id/7", title = "A", cover = "/c/1" },
        { uuid = "ab/../../../evil", title = "B", cover = "/c/2" } }, 1)
    local r = Covers.download(function() return png end, ORIGIN, store, dir .. "/in", store:missingCovers(nil, 0))
    eq(r.fetched, 2, "covers of books with odd ids downloaded")
    for id, res in pairs(r.results) do
        check(lfs.attributes(dir .. "/in/" .. res.file, "mode") == "file", "in the covers folder: " .. id)
    end
    local names = {}
    for name in lfs.dir(dir) do names[#names + 1] = name end
    eq(#names, 3, "nothing written outside it") -- ., .., in
    eq(Covers.cleanup(store, dir .. "/in"), 0, "kept by the cleanup")
    store:close()
end

-- Covers folder shared by several processes --------------------------------------------------

do
    local dir, db = TMP .. "/covers-race", TMP .. "/db/race.sqlite3"
    rmrf(dir); mkdir(dir .. "/aa")
    local f = io.open(TMP .. "/sample.png", "rb"); local png = f:read("*a"); f:close()
    local function write(name, data)
        local out = assert(io.open(dir .. "/" .. name, "wb")); out:write(data); out:close()
    end
    local function exists(name) return lfs.attributes(dir .. "/" .. name, "mode") == "file" end
    local store = Store.open(db, false)
    store:upsertBooks({ { uuid = "aa-1", title = "One", cover = "/c/1" }, { uuid = "aa-2", title = "Two", cover = "/c/2" } }, 1)
    local other = Store.open(db, false) -- the other process's

    -- Part files: this process's own name, so another's isn't touched.
    write("aa/aa-1.png.part", "old name")
    write("aa/aa-1.png.1.part", "another process's")
    local parts = {}
    local real_rename = os.rename
    os.rename = function(from, to) parts[#parts + 1] = from return real_rename(from, to) end -- luacheck: ignore 122
    local r = Covers.download(function() return png end, ORIGIN, store, dir, { { id = "aa-1", href = "/c/1" } })
    os.rename = real_rename -- luacheck: ignore 122
    local pid = tonumber(require("ffi").C.getpid())
    eq(r.fetched, 1, "downloaded beside others' part files")
    eq(parts[1], dir .. "/aa/aa-1.png." .. pid .. ".part", "part file named for the process")
    check(exists("aa/aa-1.png.part") and exists("aa/aa-1.png.1.part"), "others' part files untouched")

    -- The cleanup leaves part files being written, not ones left behind.
    eq(Covers.cleanup(store, dir), 0, "recent part files kept by the cleanup")
    lfs.touch(dir .. "/aa/aa-1.png.part", os.time() - 7200, os.time() - 7200)
    eq(Covers.cleanup(store, dir), 1, "a part file left behind is removed")
    check(not exists("aa/aa-1.png.part") and exists("aa/aa-1.png.1.part"), "only the old one")

    -- A cover that arrives while the cleanup runs, after it read which
    -- covers are used: it had an unused file of the same name on its list.
    write("aa/aa-2.png", "unused")
    write("aa/stray.png", "unused")
    local real_files, reads = store.coverFiles, 0
    store.coverFiles = function(self)
        local used = real_files(self)
        reads = reads + 1
        if reads == 1 then
            Covers.download(function() return png end, ORIGIN, other, dir, { { id = "aa-2", href = "/c/2" } })
        end
        return used
    end
    eq(Covers.cleanup(store, dir), 1, "only the unused cover removed")
    store.coverFiles = nil
    check(exists("aa/aa-2.png") and not exists("aa/stray.png"), "a cover downloaded meanwhile is kept")

    -- Put in place and recorded under one lock: the cleanup can't come between.
    local locked
    other.conn:set_busy_timeout(0)
    local real_set = store.setCover
    store.setCover = function(self, ...)
        locked = not pcall(other.withLock, other, function() end)
        return real_set(self, ...)
    end
    Covers.download(function() return png end, ORIGIN, store, dir, { { id = "aa-1", href = "/c/1" } })
    store.setCover = nil
    check(locked, "database locked from renaming a cover to recording it")

    -- A busy database: the cleanup gives up quietly, and a download leaves no part file.
    write("aa/stray.png", "unused")
    store.conn:set_busy_timeout(0)
    other:withLock(function()
        eq(Covers.cleanup(store, dir), 0, "cleanup: busy database, nothing removed")
        check(not pcall(Covers.download, function() return png end, ORIGIN, store, dir, { { id = "aa-1", href = "/c/1" } }),
            "download: busy database reported")
    end)
    check(exists("aa/stray.png") and not exists("aa/aa-1.png." .. pid .. ".part"), "no part file left behind")
    store:setMeta("after_busy", "yes")
    eq(other:getMeta("after_busy"), "yes", "after a busy database: writes are committed again")

    -- withLock: undone on an error, which is passed on.
    local ok, err = pcall(store.withLock, store, function() store:setMeta("x", "1") error("oops", 0) end)
    check(not ok and err == "oops" and store:getMeta("x") == nil, "withLock undone on an error")
    eq(store:withLock(function() store:setMeta("x", "2") return 7 end), 7, "withLock: the result")
    eq(other:getMeta("x"), "2", "withLock: committed")

    -- Many files: all listed before any is removed.
    for i = 1, 250 do write("aa/unused-" .. i .. ".png", "x") end
    eq(Covers.cleanup(store, dir), 251, "every unused file removed, in batches")
    store:close(); other:close()
end

-- HTTP: redirects, and who gets the login -----------------------------------------------------

do
    local Http = require("athenaeum/catalog/http")
    local http = require("socket.http")
    local real_request = http.request
    -- LuaSocket's request, answered from routes: url -> { code, headers, body }.
    local routes, sent
    http.request = function(req)
        sent[#sent + 1] = { url = req.url, auth = req.headers["Authorization"], etag = req.headers["If-None-Match"] }
        check(req.redirect == false, "LuaSocket doesn't follow redirects itself")
        local a = routes[req.url]
        if not a then return nil, "connection refused" end
        if a[3] then
            for i = 1, #a[3], 4 do assert(req.sink(a[3]:sub(i, i + 3))) end
            req.sink(nil)
        end
        return 1, a[1], a[2] or {}, "HTTP/1.1 " .. a[1]
    end
    local server = { url = "https://lib.test/opds", username = "ann", password = "secret" }
    local login = Http.auth(server)
    local function get(url, r, headers)
        routes, sent = r, {}
        return Http.get(server, url, headers)
    end
    local function to(location, code) return { code or 302, { location = location }, "<html>Moved</html>" } end

    local body, _, _, headers = get("https://lib.test/a", { ["https://lib.test/a"] = { 200, { etag = "e" }, "body" } })
    check(body == "body" and headers.etag == "e" and sent[1].auth == login, "no redirect: body, headers, login")

    for _i, code in ipairs({ 301, 302, 303, 307, 308 }) do
        body, _, _, headers = get("https://lib.test/a", { ["https://lib.test/a"] = to("/b?x=1", code),
            ["https://lib.test/b?x=1"] = { 200, { etag = "e2" }, "moved body" } })
        check(body == "moved body" and headers.etag == "e2", code .. ": the last response's body and headers only")
        check(#sent == 2 and sent[2].auth == login, code .. ": same origin keeps the login")
    end
    body = get("https://lib.test/a", { ["https://lib.test/a"] = to("HTTPS://LIB.test:443/b"),
        ["https://LIB.test:443/b"] = { 200, {}, "ok" } })
    check(body == "ok" and sent[2].auth == login, "same origin spelled otherwise (case, default port)")

    -- Another host, port or scheme: no login, also when sent back.
    for _i, target in ipairs({ "https://evil.test/b", "https://lib.test:8443/b", "//evil.test/b", "https://lib.test.evil.test/b",
            "https://lib.test@evil.test/b" }) do
        local full = target:gsub("^//", "https://")
        body = get("https://lib.test/a", { ["https://lib.test/a"] = to(target), [full] = { 200, {}, "ok" } })
        check(body == "ok" and #sent == 2 and sent[2].auth == nil, "no login sent to " .. target)
    end
    body = get("http://lib.test/a", { ["http://lib.test/a"] = to("https://lib.test/a"), ["https://lib.test/a"] = { 200, {}, "ok" } })
    check(body == "ok" and sent[1].auth == login and sent[2].auth == nil, "http to https: followed, no login")
    get("https://lib.test/a", { ["https://lib.test/a"] = to("https://evil.test/b"),
        ["https://evil.test/b"] = to("https://lib.test/c"), ["https://lib.test/c"] = { 200, {}, "ok" } })
    check(#sent == 3 and sent[3].auth == nil, "sent back by another server: still no login")
    local err, kind
    body, err, kind = get("http://lib.test/a", { ["http://lib.test/a"] = to("https://lib.test/a"),
        ["https://lib.test/a"] = { 401, {}, "no" } })
    check(body == nil and kind == "http" and err:find("redirected to https://lib.test,", 1, true),
        "login refused after such a redirect: says where to: " .. tostring(err))
    err = select(2, get("https://lib.test/a", { ["https://lib.test/a"] = { 401, {}, "no" } }))
    eq(err, "The server refused the user name or password (401).", "login refused without one")

    -- Not followed.
    body, err, kind = get("https://lib.test/a", { ["https://lib.test/a"] = to("http://lib.test/a"),
        ["http://lib.test/a"] = { 200, {}, "plain" } })
    check(body == nil and kind == "http" and #sent == 1 and err:find("https to http", 1, true), "https to http refused")
    body, err, kind = get("https://lib.test/a", { ["https://lib.test/a"] = to("file:///etc/passwd") })
    check(body == nil and kind == "http" and #sent == 1 and err:find("isn't http", 1, true), "other schemes refused")
    body, err, kind = get("https://lib.test/a", { ["https://lib.test/a"] = to("/a") })
    check(body == nil and kind == "http" and #sent == 6 and err:find("too many times", 1, true), "a loop ends after 5 redirects")
    body, err, kind = get("https://lib.test/a", { ["https://lib.test/a"] = { 302, {}, "x" } })
    check(body == nil and kind == "http" and err:find("302", 1, true), "a redirect without an address is an error")
    body, err, kind = get("https://lib.test/a", { ["https://lib.test/a"] = to("/gone") })
    check(body == nil and kind == "network" and Http.isNetworkError(err), "network lost after a redirect")

    -- Conditional requests.
    body, _, kind = get("https://lib.test/a", { ["https://lib.test/a"] = to("/b"), ["https://lib.test/b"] = { 304 } },
        { ["If-None-Match"] = "e" })
    check(body == nil and kind == "not_modified" and sent[2].etag == "e", "304 after a redirect")

    -- Downloads: only the last response in the file, no file after a failure.
    local path = TMP .. "/redirected.epub"
    local function download(r)
        routes, sent = r, {}
        os.remove(path)
        return Http.download(server, "https://lib.test/a", path)
    end
    local opened = {}
    local real_open = io.open
    io.open = function(p, mode) -- luacheck: ignore 122
        local file, ferr = real_open(p, mode)
        if p == path and file then opened[#opened + 1] = file end
        return file, ferr
    end
    local ok, err2 = download({ ["https://lib.test/a"] = to("https://files.test/b"),
        ["https://files.test/b"] = { 200, {}, "the book" } })
    local file = real_open(path, "rb"); local data = file:read("*a"); file:close()
    check(ok and data == "the book" and sent[2].auth == nil, "download: redirect's body not in the file: " .. tostring(err2))
    for _i, r in ipairs({
        { ["https://lib.test/a"] = to("http://lib.test/b") },
        { ["https://lib.test/a"] = to("/a") },
        { ["https://lib.test/a"] = to("/gone") },
        { ["https://lib.test/a"] = { 204 } },
        { ["https://lib.test/a"] = { 404, {}, "no" } },
        {},
    }) do
        ok, err = download(r)
        check(not ok and type(err) == "string" and lfs.attributes(path) == nil, "failed download leaves no file: " .. tostring(err))
    end
    local left_open = 0
    for _i, h in ipairs(opened) do if io.type(h) ~= "closed file" then left_open = left_open + 1 end end
    io.open = real_open -- luacheck: ignore 122
    eq(left_open, 0, "every file closed")
    routes, sent = {}, {}
    ok, err = Http.download(server, "https://lib.test/a", TMP .. "/no-such-folder/x")
    check(not ok and err:find("Can't write", 1, true) and #sent == 0, "can't write: said, nothing asked for")

    http.request = real_request
end
