# Athenæum — User Guide

<img src="assets/logos/athenaeum.svg" width="48" alt="">

Every book in your catalog appears in your library folder, whether it's on the device or not. Books not yet downloaded are "cloud books": they look and sort like real books, with covers, and download when you want them.

Downloaded books show the catalog's current title, authors, series and tags, so an edit made in Calibre-Web Automated reaches books already on the device at the next sync, without changing their files. Metadata you edit on the device (KOReader's Book information, or ZenOS's editor) still comes first. Language and description stay the file's own.

| | |
| --- | --- |
| Needs | ZenOS 4.5.0 or later and a Calibre-Web Automated OPDS catalog in KOReader's OPDS plugin. Tested only with Calibre-Web Automated and may rely on its features; other OPDS servers may not work |
| Menu | Athenæum |
| Settings files | `settings/athenaeum/settings.lua` (this device), `settings/athenaeum/shared.lua` (can be synced) |

## Setting up

1. Add your library's catalog in KOReader's OPDS catalog plugin (with its username and password). With Concordance, add its WebDAV server in Cloud storage too.
2. Open the file browser: the setup wizard asks for the catalog (checking that it answers as a Calibre-Web or Calibre-Web Automated catalog, and saying what's wrong if not) and the library folder, then, with Concordance installed, Concordance's server and what to sync. Nothing is saved until **Finish**, which runs the first sync. Run it again from Athenæum → Catalog → **Set up…**. Choosing a catalog directly in that menu checks it the same way when Wi-Fi is on.

Setting up another device: copying KOReader's `settings/opds.lua` and `settings/cloudstorage.lua` from a device that's set up (over USB, before the new one's first start) brings the catalog and the server with their passwords, so the wizard has nothing to type.

Without the wizard:

1. Athenæum → **Catalog**: choose it. This runs a full sync.
2. Athenæum → Catalog → **Folder**: where cloud books are listed and downloaded to. It defaults to KOReader's download folder. Books already in this folder (not its subfolders) are recognised as catalog books, so they aren't listed twice.

## Same settings on every device

Athenæum keeps the settings that can be the same everywhere in `settings/athenaeum/shared.lua`: the catalog, badges and the sync schedule. The library folder and the updater stay in `settings/athenaeum/settings.lua`, one per device. To share them with Concordance's settings sync, add this line to `settings/concordance/sync.txt`:

```
/settings/athenaeum/shared.lua
```

Sync first from the device whose settings you want to keep. The catalog is shared by its URL and username, so add it to every device's OPDS catalogs with the same URL and username (each device keeps its own password). A device whose OPDS catalog has a different URL or username shows no cloud books: correct it in KOReader's OPDS catalog rather than choosing the catalog again in Athenæum, which would change it on every device. The catalog's name can differ. If the catalog's address changes (edited in KOReader's OPDS catalog), Athenæum asks whether the catalog with the old name is the one to use, naming both addresses; yes keeps the books and covers already downloaded and runs a full sync. (A catalog chosen with an older version of Athenæum is asked about only once it has been chosen again: those choices didn't keep its name.)

## Browsing cloud books

- **In the library folder**: cloud books sit beside downloaded ones, in list or mosaic view, sorted the same way.
- **Covers** download as you browse, plus a batch after each sync. A full sync notices a changed cover when the book's file changed with it; for others, use Refresh all covers.
- **Badges** on the cover show where a book is: a cloud for cloud-only books; with Concordance, the cloud carries a check, play or pause mark when the book is finished, being read or on hold on another device. A ZenOS icon pack can replace the badge icons (with a ZenOS that supports it): name them `athenaeum.badge.cloud.svg` (cloud books), `athenaeum.badge.downloaded.svg` (books on this device) and `athenaeum.badge.noncloud.svg` (books not in the catalog). A `.png` works too.
- **Reading status**: with Concordance, ZenOS also shows a cloud book's status from your other devices, as it does for a downloaded book: its status badge, the status filters, Home and To Be Read. A book being read or on hold also shows how far you've read on the other devices (with Concordance 0.4.2 or later). Changing the status of a cloud book needs the book downloaded; once it is, the status on this device is the one shown.
- **Sleep screen**: with the sleep screen set to show the book cover, a cloud book you read more recently on another device shows its cover here too (with Concordance, which puts it in this device's reading history). Athenæum downloads that book's full-size cover in the background when it reaches the top of the history, if the server offers one; until then, or offline, the smaller list cover is shown. KOReader's sleep screen options apply as they do to a downloaded book, including leaving out finished or on-hold books. Books already on the server get the full-size cover link at the next full sync.
- **ZenOS tabs**: cloud books appear in Authors, Series and Tags, on Home, and in the reading history. Books in a series are numbered in the order the server lists them, so a gap or a number such as 2.5 shows as the next whole number.
- **File search** finds cloud books as it finds files when ZenOS's Search is on: by file name and, with metadata search on, by title, author, series and tags. They're sorted with the files found. ZenOS does this itself, so it needs a ZenOS version that includes it; KOReader's own search (ZenOS's Search off) finds files only.

## Downloading

Tap a cloud book to see its details: title, authors, series, year, pages, formats, a summary, and (with Concordance) its status, how far you've read, its rating and when it was last read. From there:

- **Download** saves it to the library folder, in the best format (EPUB first, then KEPUB, PDF, CBZ…). A **Download EPUB / PDF…** button appears when there's a choice.
- **Download & read** opens it as soon as it arrives.

Downloads run in the background, one at a time. Files are named like KOReader's OPDS downloads ("Author - Title.epub") and dated when the book was added to the library, so they stay in place when sorted by date. Delete a downloaded book and it turns back into a cloud book.

## Keeping up to date

| Sync | What it does | Runs (default) |
| --- | --- | --- |
| Quick sync | Adds books new to the catalog. Becomes a full sync if the number of books changed | When the file browser opens (at start-up and after closing a book), on wake-up and when Wi-Fi connects |
| Full sync | Rereads the whole catalog: edited and removed books, series, titles. A catalog that comes back empty removes nothing | Weekly (by default), two minutes after the automatic sync that finds it due, so it doesn't slow start-up or wake-up |

Automatic quick syncs can be turned off (More → Sync → **Check for new books automatically**); full sync can be daily, weekly or never. Neither turns Wi-Fi on. You rarely need to run one, but **Sync now** and **Full sync** are on the Status page, and **Athenæum: quick sync** can be assigned to a gesture.

## Menu

| Item | What it does |
| --- | --- |
| Catalog: *name* | **Set up…** (the setup wizard), the catalog from KOReader's OPDS catalogs, and the library **Folder** |
| Show on covers | **Cloud books**: cloud badge on cloud-only books (on). **Books on this device**: check mark on downloaded catalog books (off). **Books not in the catalog**: crossed-out cloud on folder books missing from the catalog (off) |
| Status: synced … | When it last synced, or what's wrong. Opens the Status page (catalog, folder, book and cover counts, last syncs, any problems) with **Sync now** and **Full sync** |
| More → Sync | **Check for new books automatically**, and how often a **Full sync** runs |
| More → Covers | **Download missing covers** (every cover not on the device yet, in the background) and **Refresh all covers** (check every cover with the server and fetch the changed ones) |
| More → Timings | How long each step took, for tracking down slowness |
| Updates (*version*) | **Check for updates** and **Automatic updates**: Athenæum's own updates, from its GitHub releases |

If a KOReader or ZenOS update breaks part of Athenæum, it turns that part off and says so; your books and the file browser keep working.

## With Concordance

[Concordance](https://github.com/spfenwick/concordance) keeps your reading the same on every device. With both installed, Athenæum shows what you've read on every device (status, rating and history, on cloud books too), and a book counts as one book however many times its file has changed. See Concordance's user guide: [Using them together](https://github.com/spfenwick/concordance/blob/main/docs/USER_GUIDE.md#using-them-together).

## Tips and troubleshooting

| Problem | What to do |
| --- | --- |
| A cloud book shows an old cover | Athenæum → More → Covers → Refresh all covers |
| New books on the server don't appear | Athenæum → Status → Sync now; for edited or removed books, Full sync |
| Athenæum says it's turned off | It needs ZenOS 4.5.0 or later, or an update changed something it relies on: Athenæum → Status gives the reason. Until then only Status, More and Updates can be opened |
| "The server redirected to …, where the user name and password aren't sent" | The catalog's address leads to another one (often `http://` to `https://`). The login is only sent to the address in KOReader's OPDS catalog: correct it there |
| Athenæum says part of it was turned off | Usually after a KOReader or ZenOS update. Check Athenæum → Status and `crash.log`, then update the plugin |

Don't copy Athenæum between devices with Concordance's settings sync; it updates itself.

Log lines start with `Athenaeum:` in KOReader's `crash.log`.
