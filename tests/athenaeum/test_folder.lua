--[[
Tests for athenaeum/folder/: matching local files, file names, downloads.
Run by test_athenaeum.lua, which passes its shared helpers (T).
]]

local T = ...
local TMP, lfs, Store, Matcher, Downloads, check = T.TMP, T.lfs, T.Store, T.Matcher, T.Downloads, T.check
local eq, rmrf, mkdir, writeEpub = T.eq, T.rmrf, T.mkdir, T.writeEpub

-- Matching local files -------------------------------------------------------------------

-- A scan saves in batches, without the database locked while files are read.
do
    local folder = TMP .. "/batches"
    rmrf(folder)
    mkdir(folder)
    for i = 1, 120 do
        local f = io.open(folder .. "/Ann - Book " .. i .. ".pdf", "w"); f:write("x" .. i); f:close()
    end
    local path = TMP .. "/db/batches.sqlite3"
    local store = Store.open(path, false)
    local saves, real_exclusive, inside, read_inside = 0, store.exclusive, false, false
    store.exclusive = function(self, fn)
        saves, inside = saves + 1, true
        real_exclusive(self, fn)
        inside = false
    end
    local real_md5 = Matcher.partialMD5
    Matcher.partialMD5 = function(p)
        read_inside = read_inside or inside
        return real_md5(p)
    end
    eq(Matcher.scan(folder, store), 120, "batches: every file read")
    eq(saves, 3, "batches: 120 files saved in three transactions")
    check(not read_inside, "batches: no file read while the database is locked")
    local after = store:localFiles()
    local n = 0
    for p, info in pairs(after) do
        if info.md5 and info.title == p:match("%- (.*)%.pdf$") and info.authors[1] == "Ann" then n = n + 1 end
    end
    eq(n, 120, "batches: every file's own details saved")
    saves = 0
    eq(Matcher.scan(folder, store), 0, "batches: nothing new")
    eq(saves, 0, "batches: nothing written")
    os.remove(folder .. "/Ann - Book 1.pdf")
    os.remove(folder .. "/Ann - Book 2.pdf")
    local read, removed = Matcher.scan(folder, store)
    check(read == 0 and removed == 2 and saves == 1, "batches: files gone removed in one transaction")
    -- Stopped part way: what was saved is kept.
    rmrf(folder)
    mkdir(folder)
    Matcher.scan(folder, store)
    for i = 1, 70 do
        local f = io.open(folder .. "/Bo - Book " .. i .. ".pdf", "w"); f:write("y" .. i); f:close()
    end
    local calls = 0
    Matcher.partialMD5 = function(p)
        calls = calls + 1
        if calls == 60 then error("stopped") end
        return real_md5(p)
    end
    check(not pcall(Matcher.scan, folder, store), "batches: the scan stopped")
    Matcher.partialMD5 = real_md5
    eq(Matcher.scan(folder, store), 20, "batches: only what wasn't saved is read again")
    store:close()
end

-- EPUBs written otherwise: single quotes in container.xml, other prefixes or none.
do
    local folder = TMP .. "/epubforms"
    rmrf(folder)
    mkdir(folder)
    local id = "12345678-0000-4000-8000-00000000000a"
    writeEpub(folder .. "/single.epub", "<dc:identifier>" .. id .. "</dc:identifier><dc:title>One</dc:title>",
        "<container><rootfiles><rootfile full-path='OEBPS/content.opf'/></rootfiles></container>")
    writeEpub(folder .. "/plain.epub", "<identifier>urn:uuid:" .. id .. "</identifier>\n<titles>No</titles>"
        .. "<title id='t'> Two &amp; More </title><creator>Ann</creator><creator>Bo</creator>")
    writeEpub(folder .. "/prefix.epub", "<d-c:subtitle>No</d-c:subtitle><d-c:title>Three</d-c:title><d-c:creator>Cy</d-c:creator>")
    local store = Store.open(TMP .. "/db/forms.sqlite3", false)
    Matcher.scan(folder, store)
    local files = store:localFiles()
    store:close()
    local function show(name)
        local f = files[folder .. "/" .. name] or {}
        local function text(v) return type(v) == "table" and table.concat(v, ",") or tostring(v or "") end
        return text(f.uuids) .. "|" .. text(f.title) .. "|" .. text(f.authors)
    end
    eq(show("single.epub"), id .. "|One|", "single-quoted full-path read")
    eq(show("plain.epub"), id .. "|Two & More|Ann,Bo", "elements without a prefix read")
    eq(show("prefix.epub"), "|Three|Cy", "elements with another prefix read")
end


do
    local folder = TMP .. "/library"
    rmrf(folder)
    mkdir(folder)
    local catalog = {
        { id = "AAAAAAAA-0000-4000-8000-000000000001", title = "The First Book", authors = { "Jane Doe" } },
        { id = "00000000-0000-4000-8000-000000000002", title = "Second: A Story", authors = { "John Roe", "Ann Poe" } },
        { id = "00000000-0000-4000-8000-000000000003", title = "Unique Title", authors = { "Zed" } },
        { id = "00000000-0000-4000-8000-000000000004", title = "Twin", authors = { "One" } },
        { id = "00000000-0000-4000-8000-000000000005", title = "Twin", authors = { "Two" } },
        { id = "00000000-0000-4000-8000-000000000006", title = "Not Here", authors = { "Nobody" } },
        { id = "333d496c-3946-448d-bb64-de3905aaaf83", title = "Rewritten", authors = { "Nagel" } },
    }
    -- 1: by UUID, though the EPUB's title differs.
    writeEpub(folder .. "/renamed.epub", [[
<dc:identifier opf:scheme="calibre" id="calibre_id">7</dc:identifier>
<dc:identifier opf:scheme="uuid" id="uuid_id">aaaaaaaa-0000-4000-8000-000000000001</dc:identifier>
<dc:title>Something Else</dc:title><dc:creator>X</dc:creator>]])
    -- 7: by UUID as Calibre 9 writes it ("uuid:..."), next to the package's
    -- own UUID; the EPUB's title differs.
    writeEpub(folder .. "/calibre9.epub", [[
<dc:identifier>calibre:4644</dc:identifier>
<dc:identifier>uuid:333D496C-3946-448D-BB64-DE3905AAAF83</dc:identifier>
<dc:identifier id="uuid_id">uuid:dd15c660-aec5-41ff-af25-8a01b8b592eb</dc:identifier>
<dc:title>Edited Elsewhere</dc:title><dc:creator>X</dc:creator>]])
    -- 2: KOReader's OPDS file name, several authors, punctuation changed.
    local f = io.open(folder .. "/John Roe, Ann Poe - Second_ A Story.pdf", "w"); f:write("x"); f:close()
    -- 3: EPUB without UUID: title and author.
    writeEpub(folder .. "/u.epub", [[<dc:title>Unique Title</dc:title><dc:creator opf:role="aut">Zed</dc:creator>]])
    -- 4: "Twin" by author Two.
    f = io.open(folder .. "/Two - Twin.cbz", "w"); f:write("x"); f:close()
    -- Not in the catalog; and an ambiguous title with no author.
    f = io.open(folder .. "/Stranger.pdf", "w"); f:write("x"); f:close()
    f = io.open(folder .. "/Twin.pdf", "w"); f:write("x"); f:close()
    -- Not a book; hidden.
    f = io.open(folder .. "/notes.xyz", "w"); f:write("x"); f:close()
    f = io.open(folder .. "/.hidden.epub", "w"); f:write("x"); f:close()

    local store = Store.open(TMP .. "/db/m.sqlite3", false)
    eq(Matcher.scan(folder, store), 7, "scan reads every book file")
    eq(Matcher.scan(folder, store), 0, "unchanged files aren't read again")
    local matched, unmatched, by_title = Matcher.match(folder, store:localFiles(), catalog)
    local scanned = store:localFiles()
    check(scanned[folder .. "/u.epub"].md5 and #scanned[folder .. "/u.epub"].md5 == 32
        and scanned[folder .. "/Stranger.pdf"].md5, "each file's partial MD5 kept")
    check(not by_title[catalog[1].id] and not by_title[catalog[7].id] and by_title[catalog[2].id]
        and by_title[catalog[3].id] and by_title[catalog[5].id], "which books matched by title")
    eq(matched[catalog[1].id], folder .. "/renamed.epub", "matched by UUID")
    eq(matched[catalog[7].id], folder .. "/calibre9.epub", "matched by uuid:-prefixed UUID")
    eq(matched[catalog[2].id], folder .. "/John Roe, Ann Poe - Second_ A Story.pdf", "matched by file name")
    eq(matched[catalog[3].id], folder .. "/u.epub", "matched by EPUB title and author")
    eq(matched[catalog[5].id], folder .. "/Two - Twin.cbz", "same title, right author")
    eq(matched[catalog[4].id], nil, "ambiguous title alone doesn't match")
    eq(matched[catalog[6].id], nil, "missing book not matched")
    eq(#unmatched, 2, "files not in the catalog")

    -- Title alone, only when the file doesn't name someone else.
    do
        local tf = TMP .. "/titles"
        os.execute("mkdir -p '" .. tf .. "'")
        local cat = {
            { id = "00000000-0000-4000-8000-0000000000d1", title = "Dune", authors = { "Frank Herbert" } },
            { id = "00000000-0000-4000-8000-0000000000d2", title = "Emma", authors = { "Jane Austen" } },
            { id = "00000000-0000-4000-8000-0000000000d3", title = "Ulysses", authors = { "James Joyce" } },
            { id = "00000000-0000-4000-8000-0000000000d4", title = "Nameless", authors = {} },
        }
        for _i, name in ipairs({ "Some Other Writer - Dune.pdf", "Emma.pdf", "Ann Editor, James Joyce - Ulysses.pdf",
                                 "Whoever - Nameless.pdf" }) do
            local tfile = io.open(tf .. "/" .. name, "w"); tfile:write("x"); tfile:close()
        end
        local tm, tun, tby = Matcher.match(tf, {}, cat)
        eq(tm[cat[1].id], nil, "title alone: not when the file names another author")
        eq(tm[cat[2].id], tf .. "/Emma.pdf", "title alone: a file naming no author")
        eq(tm[cat[3].id], tf .. "/Ann Editor, James Joyce - Ulysses.pdf", "title alone: the book's author among those named")
        eq(tm[cat[4].id], tf .. "/Whoever - Nameless.pdf", "title alone: a catalog book without an author")
        eq(#tun, 1, "the other author's file is left unmatched")
        check(tby[cat[2].id] and tby[cat[3].id], "matched by title")
    end
    -- Identifiers without the dc: prefix are read too.
    do
        local pf = TMP .. "/prefix"
        os.execute("mkdir -p '" .. pf .. "'")
        writeEpub(pf .. "/plain.epub", [[<identifier>urn:uuid:00000000-0000-4000-8000-0000000000e1</identifier>
<dc:title>Whatever</dc:title>]])
        local pstore = Store.open(TMP .. "/db/prefix.sqlite3", false)
        Matcher.scan(pf, pstore)
        local pm, _pu, pby = Matcher.match(pf, pstore:localFiles(),
            { { id = "00000000-0000-4000-8000-0000000000e1", title = "Catalog Title", authors = { "X" } } })
        check(pm["00000000-0000-4000-8000-0000000000e1"] == pf .. "/plain.epub"
            and not pby["00000000-0000-4000-8000-0000000000e1"], "an identifier without the dc: prefix matches by UUID")
        pstore:close()
    end

    -- A second copy of a matched book isn't a file missing from the catalog.
    do
        local cf = TMP .. "/copies"
        os.execute("mkdir -p '" .. cf .. "'")
        for _i, name in ipairs({ "Zed - Unique Title.pdf", "Zed - Unique Title.cbz", "Nobody - Nothing.pdf" }) do
            local cfile = io.open(cf .. "/" .. name, "w"); cfile:write("x"); cfile:close()
        end
        local cm, cun, _cby, ccopies = Matcher.match(cf, {}, catalog)
        local first = cm[catalog[3].id]
        local second = first == cf .. "/Zed - Unique Title.pdf" and cf .. "/Zed - Unique Title.cbz" or cf .. "/Zed - Unique Title.pdf"
        check(first ~= nil and ccopies[second] == catalog[3].id, "a second copy is known as the book's")
        eq(#cun, 1, "only the stranger is unmatched")
        eq(cun[1], cf .. "/Nobody - Nothing.pdf", "the stranger")
    end

    -- Unscanned files still match by name.
    local m2 = Matcher.match(folder, {}, catalog)
    eq(m2[catalog[2].id] ~= nil, true, "file name match without a scan")

    -- Changed and removed files.
    os.remove(folder .. "/Stranger.pdf")
    lfs.touch(folder .. "/u.epub", os.time() + 10, os.time() + 10)
    local read, removed = Matcher.scan(folder, store)
    eq(read, 1, "changed file read again")
    eq(removed, 1, "removed file counted")
    local files = store:localFiles()
    check(files[folder .. "/Stranger.pdf"] == nil, "removed file forgotten")
    store:close()
end

-- A file not scanned yet goes by its name: ".kepub.epub" in any case is one
-- suffix, and dots in the name aren't one.
do
    local function parsed(name)
        local info = Matcher.fromFilename(name)
        return (info.authors[1] or "") .. "|" .. info.title
    end
    eq(parsed("Ann - T.epub"), "Ann|T", "name: author and title")
    eq(parsed("Just a Title.pdf"), "|Just a Title", "name: a title alone")
    eq(parsed("J.R.R. Tolkien - The Hobbit.kepub.epub"), "J.R.R. Tolkien|The Hobbit", "name: kepub, dots in the author")
    eq(parsed("Ann - Vol. 2.Kepub.EPUB"), "Ann|Vol. 2", "name: kepub in capitals, a dot in the title")

    local folder = TMP .. "/kepubs"
    rmrf(folder)
    mkdir(folder)
    for _i, name in ipairs({ "J.R.R. Tolkien - The Hobbit.kepub.epub", "Ann - T.KEPUB", "Ann - T.DOCX", "notes.xyz", "README" }) do
        local f = io.open(folder .. "/" .. name, "w"); f:write("x"); f:close()
    end
    local matched, unmatched = Matcher.match(folder, {},
        { { id = "h", title = "The Hobbit", authors = { "J.R.R. Tolkien" } } })
    eq(matched.h, folder .. "/J.R.R. Tolkien - The Hobbit.kepub.epub", "matched by its name before it's scanned")
    eq(#unmatched, 2, "other book files, in any case; not other files")
end

-- File names -------------------------------------------------------------------------

do
    local Names = require("athenaeum/folder/names")
    local function split(name) return table.concat({ Names.split(name) }, "|") end
    eq(split("A - T.epub"), "A - T|epub", "split: epub")
    eq(split("A - T.kepub.epub"), "A - T|kepub.epub", "split: kepub")
    eq(split("A - T.KEPUB.EPUB"), "A - T|KEPUB.EPUB", "split: suffix case kept")
    eq(split("A. B - T.pdf"), "A. B - T|pdf", "split: dots in the stem")
    eq(split("noext"), "noext|", "split: no suffix")
    eq(Names.join("A - T", "pdf"), "A - T.pdf", "join")

    local function base(b) return Downloads.baseStem(b) end
    local function suffix(b) return b.pdf_only and "pdf" or "epub" end
    local opts = { base = base, suffix = suffix }
    local books = {
        { id = "a", title = "Same", authors = { "Ann" } },
        { id = "b", title = "Same", authors = { "Ann" } },             -- same author and title
        { id = "c", title = "Taken", authors = { "Ann" } },            -- an unrelated file has the name
        { id = "d", title = "Here", authors = { "Bo" } },              -- on the device as a PDF
        { id = "e", title = "Paper", authors = { "Cy" }, pdf_only = true },
        { id = "f", title = "Case", authors = { "Di" } },              -- a file differs only in case
    }
    local matched = { d = "/lib/Bo - Here.pdf" }
    local files = { "Ann - Taken.epub", "Bo - Here.pdf", "di - case.EPUB" }
    local changes = Names.assign(books, matched, files, opts)
    eq(#changes, 6, "every book named")
    eq(Names.join(books[1].file_stem, books[1].file_ext), "Ann - Same.epub", "named like a download")
    eq(books[2].file_stem, "Ann - Same (2)", "same name: numbered")
    eq(books[3].file_stem, "Ann - Taken (2)", "a file's name: numbered")
    eq(Names.join(books[4].file_stem, books[4].file_ext), "Bo - Here.pdf", "on the device: the file's name")
    eq(Names.join(books[5].file_stem, books[5].file_ext), "Cy - Paper.pdf", "PDF-only: pdf")
    eq(books[6].file_stem, "Di - Case (2)", "clashes ignore case (FAT)")
    eq(changes[1].old_stem, nil, "new name: no old one")

    -- Loaded again: nothing changes.
    eq(#Names.assign(books, matched, files, opts), 0, "names kept")
    -- A new title keeps the name.
    books[1].title = "Different"
    eq(#Names.assign(books, matched, files, opts), 0, "title change keeps the name")
    eq(books[1].file_stem, "Ann - Same", "old stem kept")
    -- A stored suffix is kept (it follows the format downloaded).
    books[5].file_ext = "epub"
    eq(#Names.assign(books, matched, files, opts), 0, "stored suffix kept")
    books[5].file_ext = "pdf"

    -- Downloaded under another name (renamed, or from before names): the
    -- book takes the file's name; its old stem is free again.
    local moved = Names.assign(books, { d = "/lib/Bo - Here.pdf", a = "/lib/Mine.kepub.epub" },
        { "Ann - Taken.epub", "Bo - Here.pdf", "di - case.EPUB", "Mine.kepub.epub" }, opts)
    eq(#moved, 1, "one book renamed")
    eq(moved[1].id, "a", "the downloaded book")
    eq(moved[1].old_stem, "Ann - Same", "old stem reported")
    eq(Names.join(books[1].file_stem, books[1].file_ext), "Mine.kepub.epub", "file's name taken")

    -- A file turns up with a cloud book's name: the book is renamed.
    local bumped = Names.assign(books, { d = "/lib/Bo - Here.pdf", a = "/lib/Mine.kepub.epub" },
        { "Ann - Taken.epub", "Bo - Here.pdf", "di - case.EPUB", "Mine.kepub.epub", "Cy - Paper.epub" }, opts)
    eq(#bumped, 1, "one book bumped")
    eq(Names.join(books[5].file_stem, books[5].file_ext), "Cy - Paper (2).pdf", "bumped, suffix kept")

    -- Two books stored with the same stem (an older catalog): the first keeps it.
    local twins = { { id = "x", file_stem = "Z", file_ext = "epub" }, { id = "y", title = "Z", file_stem = "Z", file_ext = "epub" } }
    Names.assign(twins, {}, {}, opts)
    eq(twins[1].file_stem, "Z", "first keeps a shared stem")
    eq(twins[2].file_stem, "Z (2)", "second renamed")

    -- Matcher.match reports the book files it saw.
    local nf = TMP .. "/names"
    rmrf(nf); mkdir(nf)
    for _i, name in ipairs({ "A - T.epub", "notes.txt.bak", "B.pdf" }) do
        local f = io.open(nf .. "/" .. name, "w"); f:write("x"); f:close()
    end
    local names = select(5, Matcher.match(nf, {}, {}))
    table.sort(names)
    eq(table.concat(names, "|"), "A - T.epub|B.pdf", "book files' names")
end

-- Downloads -----------------------------------------------------------------------------

do
    eq(Downloads.extension({ type = "application/epub+zip" }), "epub", "epub type")
    eq(Downloads.extension({ type = "application/pdf; charset=binary" }), "pdf", "type with parameters")
    eq(Downloads.extension({ type = "application/vnd.comicbook+zip" }), "cbz", "comic type")
    eq(Downloads.extension({ type = "application/x-mobi8-ebook" }), "azw3", "azw3 type")
    eq(Downloads.extension({ type = "application/octet-stream", href = "/opds/download/7/fb2/" }), "fb2",
        "format from a Calibre-Web link")
    eq(Downloads.extension({ href = "/files/book.DJVU" }), "djvu", "format from a file name")
    eq(Downloads.extension({ href = "/files/book.epub?token=a.b" }), "epub", "file name before a query")
    eq(Downloads.extension({ href = "/opds/download/7/pdf/?x=1#top" }), "pdf", "download link before a query and fragment")
    eq(Downloads.extension({ type = "application/x-unknown" }), nil, "unknown format")
    local choices = Downloads.choices({
        { type = "application/pdf", href = "/d/1/pdf/" },
        { type = "application/x-weird", href = "/opds/download/1/weird/" },
        { type = "application/epub+zip", href = "/d/1/epub/" },
        { type = "application/x-nothing" },
    })
    eq(#choices, 3, "formats with an extension")
    eq(choices[1].ext, "epub", "EPUB preferred")
    eq(choices[2].ext, "pdf", "then PDF")
    eq(choices[3].ext, "weird", "unknown formats last")

    local folder = TMP .. "/downloads"
    rmrf(folder); mkdir(folder)
    local book = { id = "d1", title = "Why: A \"Question\"?", authors = { "Ann One", "Bob Two" }, added = 1600000000 }
    local name = Downloads.fileName(book, "epub", folder)
    eq(name, "Ann One, Bob Two - Why_ A _Question__.epub", "KOReader-style name, unsafe characters replaced")
    local f = io.open(folder .. "/" .. name, "w"); f:write("x"); f:close()
    eq(Downloads.fileName(book, "epub", folder), "Ann One, Bob Two - Why_ A _Question__ (2).epub",
        "existing file not overwritten")
    eq(Downloads.fileName({ id = "x", title = "T" }, "pdf", folder), "T.pdf", "no author")
    -- A KEPUB gets a name KOReader opens.
    eq(Downloads.fileName({ id = "x", title = "K" }, "kepub", folder), "K.kepub.epub", "kepub name")
    local kf = io.open(folder .. "/K.kepub.epub", "w"); kf:write("x"); kf:close()
    eq(Downloads.fileName({ id = "x", title = "K" }, "kepub", folder), "K (2).kepub.epub", "second kepub name")
    os.remove(folder .. "/K.kepub.epub")

    -- Stems and suffixes for books' file names.
    eq(Downloads.baseStem(book), "Ann One, Bob Two - Why_ A _Question__", "stem: as a download's name")
    eq(Downloads.baseStem({ id = "x" }), "x", "stem: no title")
    eq(Downloads.baseStem({ id = "x", title = "Dots..." }), "Dots", "stem: no trailing dots")
    local long = Downloads.baseStem({ id = "x", title = string.rep("\u{6F22}", 200) })
    check(#long <= 240, "stem: long titles shortened (" .. #long .. " bytes)")
    check(require("util").fixUtf8(long, "?") == long, "stem: shortened on a character boundary")
    eq(Downloads.suffix("kepub"), "kepub.epub", "kepub suffix")
    eq(Downloads.defaultSuffix({ { type = "application/pdf", href = "/d/1/pdf/" } }), "pdf", "PDF-only book: pdf")
    eq(Downloads.defaultSuffix({ { type = "application/pdf", href = "/d/1/pdf/" },
        { type = "application/epub+zip", href = "/d/1/epub/" } }), "epub", "EPUB preferred")
    eq(Downloads.defaultSuffix(nil), "epub", "no formats: epub")
    do
        local Http = require("athenaeum/catalog/http")
        eq(Http.auth({ username = "ann", password = "p%41ss" }), "Basic " .. require("mime").b64("ann:p%41ss"),
            "password with % sent as typed")
        eq(Http.auth({ username = "" }), nil, "no header without a user name")
        -- A network error is tried again once per job, after a pause.
        local answers, calls, slept = {}, 0, {}
        local function fetch()
            calls = calls + 1
            local a = table.remove(answers, 1)
            return a[1], a[2], a[3]
        end
        local function sleep(s) slept[#slept + 1] = s end
        local f = Http.retrying(fetch, 5, sleep)
        answers = { { nil, "Network error: timeout", "network" }, { "body" } }
        eq(f("u"), "body", "network error, then the server answers: the body")
        check(calls == 2 and slept[1] == 5, "tried again after 5 seconds")
        answers = { { nil, "Network error: timeout", "network" } }
        local body, _err, kind = f("u")
        check(body == nil and kind == "network" and calls == 3 and #slept == 1,
            "only once per job: the next network error is returned at once")
        f = Http.retrying(fetch, 5, sleep)
        answers = { { nil, "Request failed: 500", "http" } }
        kind = select(3, f("u"))
        check(kind == "http" and calls == 4 and #slept == 1, "a server error isn't tried again")
        answers = { { nil, "not modified", "not_modified" } }
        kind = select(3, f("u"))
        check(kind == "not_modified" and calls == 5 and #slept == 1, "nor a 304")
    end

    local path = folder .. "/ok.epub"
    local r = Downloads.fetch(function(_url, part)
        local out = io.open(part, "wb"); out:write("book bytes"); out:close(); return true
    end, "https://x/1", path)
    check(r and r.path == path and r.size == 10, "downloaded and renamed")
    check(lfs.attributes(path .. ".part") == nil, "no partial file left")
    local r2, err2 = Downloads.fetch(function(_url, part)
        local out = io.open(part, "wb"); out:write("half"); out:close(); return nil, "timeout"
    end, "https://x/2", folder .. "/bad.epub")
    check(r2 == nil and err2 == "timeout", "failure reported")
    check(lfs.attributes(folder .. "/bad.epub") == nil and lfs.attributes(folder .. "/bad.epub.part") == nil,
        "failed download leaves nothing")
    local r3, err3 = Downloads.fetch(function(_url, part)
        io.open(part, "wb"):close(); return true
    end, "https://x/3", folder .. "/empty.epub")
    check(r3 == nil and err3:find("empty", 1, true), "empty file rejected")
    local r4 = Downloads.fetch(function(_url, part)
        local out = io.open(part, "wb"); out:write("y"); out:close(); return true
    end, "https://x/4", path)
    check(r4 == nil, "won't replace a file that appeared meanwhile")

    local attr = Downloads.finish(path, book)
    eq(attr.modification, 1600000000, "file dated when the book was added")
end

-- The download queue: one that can't be started doesn't hold up the others ------------------

do
    local Subprocess, UIManager = require("athenaeum/support/subprocess"), require("ui/uimanager")
    local real = { start = Subprocess.start, collect = Subprocess.collect, schedule = UIManager.scheduleIn }
    local startable, poll, done = {}, nil, {}
    local attempts = 0
    Subprocess.start = function()
        attempts = attempts + 1
        if startable[attempts] then return 1, 1 end
        return nil, "no memory"
    end
    Subprocess.collect = function() return true, { path = "/x", size = 1 } end
    UIManager.scheduleIn = function(_self, _s, fn) poll = fn end
    local function queue(id, on_done)
        Downloads.start{ server = {}, url = "u", path = "/" .. id, book = { id = id }, on_done = function(r)
            table.insert(done, id .. (r.error and " failed" or " ok"))
            if on_done then on_done() end
        end }
    end

    startable = { [1] = true, [4] = true }
    queue("a")
    queue("b", function() error("simulated") end)
    queue("c")
    queue("d")
    check(Downloads.isQueued("d") and #Downloads.queue == 3, "one runs, three wait")
    poll()
    eq(table.concat(done, ", "), "a ok, b failed, c failed", "failed starts reported, also after an error in on_done")
    check(Downloads.job and Downloads.job.req.book.id == "d" and #Downloads.queue == 0, "the next that can start does")
    poll()
    eq(done[4], "d ok", "and finishes")
    check(not Downloads.busy() and not Downloads.isQueued("b"), "nothing left waiting")

    -- None can start: all reported, nothing stuck.
    startable, attempts, done = { [1] = true }, 0, {}
    queue("a") queue("b") queue("c")
    poll()
    check(#done == 3 and not Downloads.busy() and #Downloads.queue == 0, "none can start: queue emptied")

    -- on_done queues another: it waits its turn, and none runs alongside.
    startable, attempts, done = { true, true, true }, 0, {}
    queue("a", function() queue("z") end)
    queue("b")
    poll()
    eq(attempts, 2, "only one started")
    eq(Downloads.job.req.book.id, "b", "in the order queued")
    poll() poll()
    eq(table.concat(done, ", "), "a ok, b ok, z ok", "all done")
    Subprocess.start, Subprocess.collect, UIManager.scheduleIn = real.start, real.collect, real.schedule
end
