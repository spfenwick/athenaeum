# Athenæum database schema

Athenæum keeps a **catalog cache**: one SQLite database for each library,
meaning each server URL and username pair. It is defined and accessed
only in `athenaeum.koplugin/athenaeum/catalog/store.lua`, and it is opened
through `lua-ljsqlite3`, which ships with KOReader.

This is a **cache**. Everything in it can be rebuilt by a full sync from
the Calibre-Web OPDS catalog and a rescan of the library folder. The only
loss is downloaded covers, which are fetched again.

## Location

| What | Path |
|---|---|
| Database | `<KOReader settings dir>/athenaeum/<key>.sqlite3` |
| Cover images | `<KOReader settings dir>/athenaeum/<key>-covers/` |

`<key>` is `md5(server.url .. "\0" .. server.username)` (`Library.dbPath`,
`Library.coversDir` in `library.lua`). Each account on a server therefore
gets its own database.

## Connection settings

- `busy_timeout` is 5000 ms. The cover downloader (`catalog/covers.lua`)
  opens its own connection to the same file.
- The journal mode is `WAL` when `Device:canUseWAL()` allows it, and
  `TRUNCATE` otherwise.
- The schema version is stored in `PRAGMA user_version`. The current
  version is **10**.

## Entity-relationship diagram

The schema declares **no foreign keys**. The relationships below are
logical: they are worked out in Lua code, not enforced by SQLite.

```mermaid
erDiagram
    books {
        TEXT    uuid PK "Calibre book UUID"
        INTEGER calibre_id
        TEXT    title
        TEXT    authors "newline-joined list"
        TEXT    tags "newline-joined list"
        TEXT    language
        TEXT    publisher
        INTEGER published "year"
        INTEGER added "unix time"
        INTEGER pages
        TEXT    summary
        TEXT    formats "type TAB size TAB href lines"
        TEXT    cover "thumbnail href"
        TEXT    cover_full "full-size cover href"
        INTEGER size "largest format, bytes"
        TEXT    series
        REAL    series_index
        INTEGER seen "full-sync stamp"
        INTEGER series_seen "series-sync stamp"
        TEXT    cover_file "relative to covers dir"
        INTEGER cover_w
        INTEGER cover_h
        INTEGER cover_failed "unix time of last failure"
        INTEGER cover_stale "1 = re-download"
        TEXT    cover_etag
        TEXT    cover_modified
        INTEGER cover_checked "unix time"
        TEXT    match_title "normalised title"
        TEXT    match_author "normalised first author"
        TEXT    file_stem
        TEXT    file_ext
    }
    local_files {
        TEXT    path PK "absolute path in library folder"
        INTEGER mtime
        INTEGER size
        TEXT    uuids "newline-joined, from EPUB metadata"
        TEXT    title
        TEXT    authors "newline-joined list"
        TEXT    md5 "KOReader partial MD5"
    }
    meta {
        TEXT key PK
        TEXT value
    }
    cover_image_file {
        TEXT name "file in the covers folder"
    }

    books ||--o| local_files : "matched by uuid, title+author or title (matcher.lua)"
    books ||--o| cover_image_file : "cover_file"
    meta  }o--o| books : "cover_in_progress = uuid"
```

`books` to `local_files` is at most one-to-one for each book. When a second
copy of a book is on the device, it is reported as a *copy* and not linked
(`Matcher.match`). A local file that matches no catalog book is
"unmatched".

## Tables

### `books`

There is one row for each catalog entry, keyed by the entry's UUID. Rows
are written by `Store:upsertBooks` during sync (`catalog/sync.lua`).

| Column | Type | Meaning |
|---|---|---|
| `uuid` | TEXT PK | Calibre book UUID (OPDS `<id>`). An `<id>` that isn't a `urn:uuid:` is kept as it is, so it can hold any characters. |
| `calibre_id` | INTEGER | Calibre's numeric book ID. |
| `title` | TEXT | Title as given by the catalog. |
| `authors` | TEXT | Authors, joined with `\n`. |
| `tags` | TEXT | Tags, joined with `\n`. |
| `language` | TEXT | First language code. |
| `publisher` | TEXT | |
| `published` | INTEGER | Publication year (≥ 1000), or NULL. |
| `added` | INTEGER | Unix time, from the entry's `<updated>`. Used for "newest first". |
| `pages` | INTEGER | From the Calibre custom column `Pages`/`pages`, if there is one. |
| `summary` | TEXT | Description. Only read by `getBook` (the details sheet). |
| `formats` | TEXT | One line per format: `mime-type \t size \t href`. |
| `cover` | TEXT | Cover thumbnail link. NULL if the book has no cover. |
| `cover_full` | TEXT | Full-size cover link, used for the sleep screen. Added in v10. |
| `size` | INTEGER | Size in bytes of the largest format. A change in size flags the cover as stale. |
| `series` | TEXT | Series name, filled by the series pass of a full sync. |
| `series_index` | REAL | The book's position in that series feed. |
| `seen` | INTEGER | Stamp (unix time) of the last full sync that listed this book. |
| `series_seen` | INTEGER | Stamp of the last series pass that listed this book in a series. |
| `cover_file` | TEXT | Downloaded cover's file name, relative to the covers folder: `<first two characters>/<uuid>.<ext>`, or `_/<MD5 of the id>.<ext>` for an id with anything but letters, digits and hyphens (`Covers.fileFor`). |
| `cover_w`, `cover_h` | INTEGER | Downloaded cover's pixel size. |
| `cover_failed` | INTEGER | Unix time of the last failed download. The download is retried once this is older than the retry window. |
| `cover_stale` | INTEGER | `1` means the kept cover must be downloaded again. The old file is shown until then. |
| `cover_etag`, `cover_modified` | TEXT | HTTP `ETag` / `Last-Modified`, for conditional re-download. |
| `cover_checked` | INTEGER | Unix time the cover was last fetched or confirmed (304). |
| `match_title` | TEXT | Normalised title (`Matcher.normalize`). Stored so it is not recomputed on every load. |
| `match_author` | TEXT | Normalised first author. |
| `file_stem` | TEXT | The book's file name in the library folder, without its suffix (`folder/names.lua`). It is assigned once and does **not** follow later title changes. |
| `file_ext` | TEXT | The suffix, e.g. `epub`, `pdf`, `kepub.epub`. |

The upsert also has these side effects (see `UPSERT` in `store.lua`):

- A **changed `cover` link** clears `cover_file`, `cover_w` and `cover_h`,
  and resets `cover_failed` and `cover_stale`.
- A **changed `size`** while a cover is kept sets `cover_stale = 1`.
  Calibre-Web's cover links never change, but a new cover rewrites the
  book file, so its size changes.
- `series*`, `cover_file`, `file_stem` and `file_ext` are never
  overwritten by the upsert.

### `local_files`

This table records what Athenæum knows about book files in the library
folder. It is filled by `Matcher` (`folder/matcher.lua`) and after
downloads (`library.lua`). A row is reused only while the file's `mtime`
and `size` are unchanged; otherwise the file is read again.

| Column | Type | Meaning |
|---|---|---|
| `path` | TEXT PK | Absolute file path. |
| `mtime` | INTEGER | Modification time when the file was read. |
| `size` | INTEGER | File size when the file was read. |
| `uuids` | TEXT | UUID-shaped identifiers found in the EPUB's OPF, joined with `\n`. |
| `title` | TEXT | Title from the EPUB metadata, or parsed from the file name. |
| `authors` | TEXT | Authors from the EPUB metadata or file name, joined with `\n`. |
| `md5` | TEXT | KOReader's partial MD5 (its book ID), used by Concordance. |

Matching a file to a `books` row tries these in order:

1. Any of `uuids` equal to `books.uuid` (case-insensitive).
2. Normalised `title` plus any author equal to `match_title` plus `match_author`.
3. Normalised `title` alone, when exactly one catalog book has that title
   and the file names no conflicting author.

### `meta`

This is a key/value table (`getMeta` / `setMeta`).

| Key | Value |
|---|---|
| `endpoints` | Four lines: the "all books", "new books", "all series" and stats feed URLs, discovered from the OPDS root. Empty lines mean the feed is absent. |
| `last_full_sync` | Unix time stamp of the last full sync. It is also the `seen` stamp that sync wrote. |
| `last_quick_sync` | Unix time of the last quick sync. |
| `last_sync` | Unix time of the last sync of either kind. |
| `cover_in_progress` | `books.uuid` of the cover being downloaded. If a crash leaves it set, that cover is marked failed at the next start, so one bad image cannot crash every run. |
| `covers_backfill` | `"1"` while a backfill of all missing covers is under way. |

## Lists and encodings

- **Lists** (`authors`, `tags`, `uuids`) are joined with `\n`, as KOReader's
  CoverBrowser does. An empty list is stored as NULL.
- **`formats`** has one line per format, with tab-separated
  `type`, `size` and `href`.
- **Times** are unix seconds (`os.time()`).
- `Store:listing()` reads numeric columns as `CAST(... AS REAL)`. This
  avoids boxed 64-bit integers from LuaJIT on thousands of rows.

## Sync lifecycle

- **Full sync:** every page of the "all books" feed is upserted with
  `seen = stamp`. If at least one book was listed, rows whose `seen` is
  not `stamp` are deleted (`deleteUnseen`). An empty feed is treated as an
  expired login, so nothing is deleted. Next, every series feed is walked:
  `setSeries(..., stamp)` is called for each book, and then
  `clearSeriesNotSeen(stamp)` runs.
- **Quick sync:** the "new books" feed is read until it reaches books that
  are already known. Those pages are upserted.
- **Covers:** `missingCovers` picks books that have a `cover` but no
  `cover_file` (or a stale one), newest first, skipping recent failures.
  The results are written with `setCover`, `setCoverUnchanged` or
  `setCoverFailed`.
- **Cover files:** an on-demand cover job can run beside a sync or a batch
  of covers. A cover is written to a part file named for its process, then
  renamed into place and recorded under the database's write lock
  (`Store:withLock`). `Covers.cleanup`, after a sync, checks each unused
  file again and removes it under the same lock, and leaves part files less
  than an hour old.
- **Moving to a new address** (`Library.moveCatalog`): not while a sync or
  cover download runs. The write-ahead log is checkpointed first, and the
  database, its `-wal`, `-shm` and `-journal`, and the covers folder move
  together or not at all.

## Schema versioning and migration

`Store.open` compares `PRAGMA user_version` with `SCHEMA_VERSION` (10):

- **0** (new file): the tables are created.
- **9**: `ALTER TABLE books ADD COLUMN cover_full TEXT` keeps the downloaded
  covers. The next full sync fills in the links.
- **Anything else**: all three tables are dropped and recreated. Because
  the database is a cache, a full sync refills it.
- **Already 10**: nothing is written. On e-readers, a write here would
  force a disk sync.

To change the schema, bump `SCHEMA_VERSION`. If losing cached covers
matters, add a cheap in-place step like the v9 → v10 one.

## Other databases Athenæum reads

`library/metadata.lua` reads KOReader CoverBrowser's own `bookinfo` cache
through `BookInfoManager`: `directory`, `filename`, `title`, `authors`,
`series`, `series_index` and `keywords`. It writes changes back through
`setBookInfoProperties` so that downloaded books show the catalog's
metadata. That database belongs to KOReader and is not described here.
