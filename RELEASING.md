# Releasing Athenæum

Releases are tagged `vX.Y.Z`, with `version` in `athenaeum.koplugin/_meta.lua`.
Installed copies update themselves from them with the plugin's updater
(`athenaeum/support/updatecore.lua`): once a day when online (off / notify /
install, in Athenæum's menu), or on "Check for updates".

## Publishing a release

1. Run `tests/athenaeum/run_tests.sh` (needs a KOReader emulator build; CI
   only runs `scripts/test.sh`).
2. Set `version` in `athenaeum.koplugin/_meta.lua` (semantic versioning: the
   updater only installs a higher version).
3. Commit and push to main. A push to main whose version has no `vX.Y.Z`
   release yet releases it, tagging the commit pushed.

To release without a push to main (or again after a failed run): push the
tag `vX.Y.Z` yourself, or run Actions → "Release" → Run workflow on main.

The workflow (`.github/workflows/release.yml`) checks the tag matches
`_meta.lua`, runs the tests (`.github/workflows/ci.yml`), zips
`athenaeum.koplugin`, publishes it with a `plugin.json` (version, URL,
SHA-256) on the release, and then copies `plugin.json` to the rolling
release `athenaeum` (`releases/download/athenaeum/plugin.json`). The updater
only reads that file, so a release is visible to devices only once its zip
is up.

## The updater

`athenaeum/support/updatecore.lua` started as the updater shared by the plugins in
spfenwick/koreader-stuff; Athenæum now keeps its own copy, and Concordance
its own. Its module name stays Athenæum's own, since plugins share Lua's
module cache.

## On devices

- Copies installed from spfenwick/koreader-stuff look for updates there, so
  the first release from this repository is installed by hand.
- Don't list this plugin's folder in Concordance's settings sync
  (`sync.txt`): the sync and the updater would both write it. (Concordance
  skips its own folder and Knuth–Plass's even when listed, but not this
  one.)
