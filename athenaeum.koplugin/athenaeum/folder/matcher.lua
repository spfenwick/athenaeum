--[[
Links files in the library folder to catalog books, so a book that's on the
device isn't also listed as a cloud book.

Matcher.scan(folder, store)     reads what it needs from new or changed
                                files (EPUB metadata) into the store's
                                local_files table. Slow the first time; run
                                it in a subprocess.
Matcher.match(folder, files, books)
                                cheap: uses scanned info, or the file name
                                for files not scanned yet. Returns
                                { [uuid] = path }, a list of local files
                                that matched nothing, { [uuid] = true }
                                for books matched by title (2 and 3 below),
                                { [path] = uuid } for further files of
                                a book already matched (a second copy), and
                                the names of all the book files in the
                                folder.

How a file matches a book, in order:
1. a UUID in the EPUB's identifiers equals the book's ID (Calibre writes
   its book UUID into the EPUB; Calibre-Web uses it as the OPDS entry ID);
2. title and first author (from the EPUB, or from KOReader's OPDS file name
   "Author - Title.ext");
3. title alone, if exactly one catalog book has that title, and the file
   doesn't name another author: it names none, or the book's first author
   is somewhere in what it names ("A, B - Title" for a book by B).
Each catalog book matches at most one file; another copy of it is a
catalog book's file all the same, not one missing from the catalog.
Only files directly in the folder are considered.
]]

local lfs = require("libs/libkoreader-lfs")
local Feed = require("athenaeum/catalog/feed")
local Names = require("athenaeum/folder/names")

local Matcher = {}

local BOOK_EXTENSIONS = {
    epub = true, kepub = true, pdf = true, cbz = true, cbr = true, mobi = true,
    azw = true, azw3 = true, fb2 = true, djvu = true, txt = true, docx = true,
}

--- Lowercase, ASCII punctuation to spaces, single spaces.
function Matcher.normalize(s)
    if type(s) ~= "string" then return "" end
    s = s:lower():gsub("[%p%c]", " "):gsub("%s+", " ")
    return (s:gsub("^ ", ""):gsub(" $", ""))
end
local normalize = Matcher.normalize

-- "epub", "kepub" (for ".kepub.epub" too), "pdf"…; "" for none.
local function extension(name)
    local _stem, suffix = Names.split(name)
    suffix = suffix:lower()
    return suffix == "kepub.epub" and "kepub" or suffix
end

local UUID = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"

-- The texts of the package file's elements with this name, with or without
-- a prefix (dc:title, title), as Concordance reads them.
local function elementTexts(opf, name)
    local out = {}
    for tag, value in opf:gmatch("<([%w_:.%-]+)[^>]*>%s*([^<]-)%s*</%1%s*>") do
        if tag:match("[^:]+$") == name then out[#out + 1] = Feed.unescape(value) end
    end
    return out
end

local function readEpub(path)
    local Archiver = require("ffi/archiver")
    local arc = Archiver.Reader:new()
    if not arc:open(path) then return nil end
    for _entry in arc:iterate() do end -- index the entries
    local container = arc:extractToMemory("META-INF/container.xml")
    local opf_path = container and select(2, container:match("full%-path%s*=%s*([\"'])(.-)%1"))
    local opf = opf_path and arc:extractToMemory(opf_path)
    arc:close()
    if not opf then return nil end
    local info = { uuids = {}, title = elementTexts(opf, "title")[1], authors = elementTexts(opf, "creator") }
    for _i, value in ipairs(elementTexts(opf, "identifier")) do
        -- Calibre 6 writes the bare UUID, Calibre 9 "uuid:...", others "urn:uuid:...".
        value = value:lower():gsub("^urn:", ""):gsub("^uuid:", "")
        if value:match(UUID) then table.insert(info.uuids, value) end
    end
    return info
end

--- "Author - Title" (KOReader's OPDS download name), or just a title.
function Matcher.fromFilename(name)
    local stem = Names.split(name)
    local author, title = stem:match("^(.-) %- (.+)$")
    if author then return { title = title, authors = { author }, uuids = {} } end
    return { title = stem, authors = {}, uuids = {} }
end

local function eachBookFile(folder, fn)
    local ok, iter, dir = pcall(lfs.dir, folder)
    if not ok then return end
    for name in iter, dir do
        if name:sub(1, 1) ~= "." then
            local ext = extension(name)
            if BOOK_EXTENSIONS[ext] then
                local path = folder .. "/" .. name
                local attr = lfs.attributes(path)
                if attr and attr.mode == "file" then fn(path, name, ext, attr) end
            end
        end
    end
end

-- Files read before their details are saved together: a disk sync each
-- would be slow, and a scan that's stopped loses only the last few.
local SCAN_BATCH = 50

--- Updates the store's local_files for the folder. Returns how many files
-- were read, and how many were gone. The database is only locked while a
-- batch is saved, not while files are read.
function Matcher.scan(folder, store)
    local known = store:localFiles()
    local present, read = {}, 0
    local batch, waiting = {}, 0
    eachBookFile(folder, function(path, name, ext, attr)
        present[path] = true
        local cached = known[path]
        if cached and cached.mtime == attr.modification and cached.size == attr.size and cached.md5 then return end
        local info
        if ext == "epub" or ext == "kepub" then
            local ok, res = pcall(readEpub, path)
            info = ok and res or nil
        end
        info = info or Matcher.fromFilename(name)
        info.mtime, info.size = attr.modification, attr.size
        info.md5 = Matcher.partialMD5(path)
        batch[path] = info
        read, waiting = read + 1, waiting + 1
        if waiting >= SCAN_BATCH then
            store:updateLocalFiles(batch, {})
            batch, waiting = {}, 0
        end
    end)
    local removed = {}
    for path in pairs(known) do
        if not present[path] then removed[#removed + 1] = path end
    end
    store:updateLocalFiles(batch, removed)
    return read, #removed
end

--- KOReader's ID for a book file (util.partialMD5: a few KB read), or nil.
function Matcher.partialMD5(path)
    local ok, md5 = pcall(function() return require("util").partialMD5(path) end)
    return ok and type(md5) == "string" and md5 or nil
end

--- Returns { [uuid] = path }, { unmatched local paths }, { [uuid] = true }
-- for those matched by title, { [path] = uuid } for second copies, and
-- { book file names }.
function Matcher.match(folder, files, books)
    local by_uuid, by_title_author, by_title, first_author = {}, {}, {}, {}
    for _i, b in ipairs(books) do
        by_uuid[b.id:lower()] = b.id
        -- Normalised when stored, if read from the store.
        local t = b.match_title or normalize(b.title)
        if t ~= "" then
            local a = b.match_author or normalize(b.authors and b.authors[1])
            first_author[b.id] = a
            by_title_author[t .. "\0" .. a] = by_title_author[t .. "\0" .. a] or b.id
            if by_title[t] == nil then by_title[t] = b.id else by_title[t] = false end
        end
    end
    local matched, unmatched, titled_ids, copies, names = {}, {}, {}, {}, {}
    eachBookFile(folder, function(path, name, _ext, attr)
        names[#names + 1] = name
        local info = files and files[path]
        if not (info and info.mtime == attr.modification and info.size == attr.size) then
            info = Matcher.fromFilename(name)
        end
        local id, titled
        for _j, u in ipairs(info.uuids or {}) do
            id = by_uuid[u:lower()]
            if id then break end
        end
        local t = normalize(info.title)
        if not id and t ~= "" then
            titled = true
            for _j, author in ipairs(info.authors or {}) do
                id = by_title_author[t .. "\0" .. normalize(author)]
                if id then break end
            end
            -- File names may hold several authors ("A, B - Title"), so fall
            -- back to the title when only one catalog book has it. Not when
            -- the file names someone else: that's another book.
            local only = not id and by_title[t] or nil
            if only then
                local want = first_author[only] or ""
                local named, agrees = false, want == ""
                for _j, author in ipairs(info.authors or {}) do
                    local a = normalize(author)
                    if a ~= "" then
                        named = true
                        if want ~= "" and (" " .. a .. " "):find(" " .. want .. " ", 1, true) then agrees = true end
                    end
                end
                if not named or agrees then id = only end
            end
        end
        if id and not matched[id] then
            matched[id] = path
            if titled then titled_ids[id] = true end
        elseif id then
            copies[path] = id
        else
            table.insert(unmatched, path)
        end
    end)
    return matched, unmatched, titled_ids, copies, names
end

return Matcher
