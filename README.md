<img src="assets/logos/athenaeum.svg" width="64" alt="">

# Athenæum

A KOReader plugin that lists every book in your Calibre-Web Automated
library in the file browser, downloaded or not. Books not yet downloaded
("cloud books") look and sort like real books, with covers, and download
when you want them. Needs ZenOS. Formerly Cloud library.

With [Concordance](https://github.com/spfenwick/concordance) installed too,
it knows what you've read on every device.

See the [user guide](USER_GUIDE.md).

## Installing

Download `athenaeum.koplugin.zip` from
[Releases](https://github.com/spfenwick/athenaeum/releases), unzip it into
KOReader's `plugins/` folder and restart KOReader. After that it updates
itself: Athenæum → Check for updates, or Automatic updates (once a day,
asking first by default).

## Development

```sh
scripts/test.sh                   # quick tests: syntax, the updater, settings
tests/athenaeum/run_tests.sh      # the rest (needs a KOReader emulator build)
```

Releases: see [RELEASING.md](RELEASING.md).

Athenæum moved here from
[spfenwick/koreader-stuff](https://github.com/spfenwick/koreader-stuff),
with its history; releases up to then are there.

## License

AGPL-3.0, the same as KOReader.
