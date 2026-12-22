<img src="assets/logos/athenaeum.svg" width="64" alt="">

# Athenæum

> [!WARNING]  
> Do not use this. It is in development and currently needs a development build of ZenOS.

A KOReader plugin that lists every book in your Calibre-Web Automated
library in the file browser, downloaded or not. Books not yet downloaded
("cloud books") look and sort like real books, with covers, and download
when you want them.

- Cloud books appear in the library folder, in ZenOS's Authors, Series and
  Tags tabs, and in file search.
- Badges on the covers show which books are only in the cloud.
- New books on the server are picked up automatically when Wi-Fi is on.
- Delete a downloaded book and it turns back into a cloud book.

With [Concordance](https://github.com/spfenwick/concordance) installed too,
it shows what you've read on every device, including reading history, status,
annotations and stats.

See the [user guide](USER_GUIDE.md).

## Requirements

- ZenOS 4.5.0 or later
- A Calibre-Web Automated server with its OPDS catalog. Other OPDS servers are
  untested and may not work.

## Installing

Download `athenaeum.koplugin.zip` from
[Releases](https://github.com/spfenwick/athenaeum/releases), unzip it into
KOReader's `plugins/` folder and restart KOReader.

Athenæum checks for updates once a day and asks before installing them. Change
this, or check now, under Athenæum → Updates.

## Setting up

1. In KOReader's OPDS catalog plugin, add your Calibre-Web Automated catalog,
   with its username and password. Its address ends in `/opds`.
2. Open the file browser. The setup wizard asks for that catalog, checks that it
   answers, and asks for your library folder. **Finish** runs the first sync.

To run the wizard again: Athenæum → Catalog → **Set up…**. With Concordance
installed, it sets up Concordance too; see the
[user guide](USER_GUIDE.md#setting-up).

## Development

```sh
scripts/test.sh                   # quick tests: syntax, lint (luacheck), the updater, settings, startup, wizard
tests/athenaeum/run_tests.sh      # the rest (needs a KOReader emulator build)
```

End-to-end tests drive the emulator with ZenOS: `tests/athenaeum/e2e_*.py`
(each says how to run it; `harness.py` is their shared setup). Those that
need a real catalog take `--catalog`, from `tests/athenaeum/catalog_snapshot.py`.
Design notes are in [docs/](docs/).

The plugin's modules, in `athenaeum.koplugin/athenaeum/`:

| Folder | What's there |
|---|---|
| `library.lua`, `library/` | Library: ties the rest together (loading, deletes, downloads, syncs, Concordance, menus, the setup wizard's steps) |
| `catalog/` | the server side: OPDS feeds, HTTP, the catalog database, covers (mostly run in subprocesses) |
| `folder/` | the library folder: matching files to books, file names, downloads |
| `zenos/` | what KOReader and ZenOS show: cloud entries, history, the book source, badges, the details sheet |
| `support/` | shared plumbing: error guard, settings, timings, subprocesses, the setup wizard's core, the updater |

Releases: see [RELEASING.md](RELEASING.md).

## License

AGPL-3.0, the same as KOReader.
