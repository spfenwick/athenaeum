<img src="assets/logos/athenaeum.svg" width="64" alt="">

> [!WARNING]  
> Do not use this. It is in development and currently needs a development build of ZenOS.

# Athenæum

A KOReader plugin that lists every book in your Calibre-Web Automated
library in the file browser, downloaded or not. Books not yet downloaded
("cloud books") look and sort like real books, with covers, and download
when you want them. Needs ZenOS.

With [Concordance](https://github.com/spfenwick/concordance) installed too,
it knows what you've read on every device.

See the [user guide](USER_GUIDE.md).

## Installing

Download `athenaeum.koplugin.zip` from
[Releases](https://github.com/spfenwick/athenaeum/releases), unzip it into
KOReader's `plugins/` folder and restart KOReader. After that it updates
itself: Athenæum → Updates → Check for updates, or Automatic updates (once a day,
asking first by default).

## Development

```sh
scripts/test.sh                   # quick tests: syntax, lint (luacheck), the updater, settings
tests/athenaeum/run_tests.sh      # the rest (needs a KOReader emulator build)
```

End-to-end tests drive the emulator with ZenOS: `tests/athenaeum/e2e_*.py`
(each says how to run it; `harness.py` is their shared setup). Those that
need a real catalog take `--catalog`, from `tests/athenaeum/catalog_snapshot.py`.
Design notes are in [docs/](docs/).

The plugin's modules, in `athenaeum.koplugin/athenaeum/`:

| Folder | What's there |
|---|---|
| `library.lua`, `library/` | Library: ties the rest together (loading, deletes, downloads, syncs, Concordance, menus) |
| `catalog/` | the server side: OPDS feeds, HTTP, the catalog database, covers (mostly run in subprocesses) |
| `folder/` | the library folder: matching files to books, file names, downloads |
| `zenos/` | what KOReader and ZenOS show: cloud entries, history, the book source, badges, the details sheet |
| `support/` | shared plumbing: error guard, settings, timings, subprocesses, the updater |

Releases: see [RELEASING.md](RELEASING.md).

## License

AGPL-3.0, the same as KOReader.
