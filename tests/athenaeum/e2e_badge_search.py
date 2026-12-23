"""Downloaded badge and search, end to end at a Kobo Forma's screen size.

Downloads one small book by an author with several books in the catalog,
then checks: the badge on its cover (grid and list), and file search for
that author (the local copy and the cloud books, sorted together), a search only
cloud books match (shown instead of "No results"), one nothing matches,
and tapping a cloud result (its details).

    CL_URL=… CL_USER=… CL_PASS=… python3 tests/athenaeum/e2e_badge_search.py \
        --koreader <emulator>/koreader --zenos ~/Documents/GitHub/zen_os.koplugin \
        --catalog /tmp/catalog-snapshot/catalog.json --out /tmp/e2e-badge
"""

from __future__ import annotations

import collections
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402

EXTRA = """
    if kind == "cl_show_file" then
        local fc = require("apps/filemanager/filemanager").instance.file_chooser
        for i, item in ipairs(fc.item_table or {}) do
            if item.path == params.path then
                local page = math.floor((i - 1) / fc.perpage) + 1
                fc:onGotoPage(page)
                return { ok = true, page = page, index = i }
            end
        end
        return { ok = false, error = "not listed" }
    end
    if kind == "cl_badge_state" then
        local Library = package.loaded["athenaeum/library"]
        local Badge = package.loaded["athenaeum/zenos/badge"]
        local n = 0
        for _p in pairs(Library.on_device) do n = n + 1 end
        return { ok = true, on_device = n, this = Library.on_device[params.path] == true,
            enabled = Badge.downloaded_enabled, kind = Badge.kind(params.path) or false }
    end
"""


def main() -> int:
    args, zd, fx = harness.setup(EXTRA, catalog=True)

    catalog = json.loads(args.catalog.read_text())
    by_author = collections.Counter(b["authors"][0] for b in catalog if b["authors"])
    candidates = sorted((b for b in catalog if b["authors"] and by_author[b["authors"][0]] >= 4
                         and len(b["formats"]) == 1 and "epub" in b["formats"][0]["type"]
                         and b["formats"][0]["size"] < 800_000), key=lambda b: b["formats"][0]["size"])
    book = candidates[0]
    author = book["authors"][0]
    surname = author.split()[-1]
    other = next(a for a, n in by_author.most_common() if n >= 3 and a != author
                 and surname.lower() not in a.lower())
    report: dict = {"book": book["title"], "author": author, "author_books": by_author[author],
                    "other_author": other, "other_books": by_author[other]}

    s = harness.Session(args, zd, fx, "badge")
    try:
        harness.write_server_settings(s, harness.server_from_env(), badge_downloaded=True)
        s.start(initialize_settings=False, env_overrides=harness.FORMA)
        harness.wait_for(lambda: (lambda v: v if (v.get("last_result") or {}).get("sync") else None)(
            s.cmd("athenaeum_visible")), 300, "first sync")

        # Download the book (a real EPUB, with its cover): the sheet's first
        # row, "Download" (the book has one format).
        s.cmd("cl_details_buttons", id=book["uuid"], press=True, row=1, col=1)
        st = harness.wait_for(lambda: (lambda r: r if r.get("file") and not r.get("downloading") else None)(
            s.cmd("cl_book_state", id=book["uuid"])), 120, "download")
        path = st["file"]
        report["file"] = path.rsplit("/", 1)[-1]
        report["badge_state"] = s.cmd("cl_badge_state", path=path)

        for mode in ("mosaic_image", "list_image_meta"):
            s.cmd("set_library_display_mode", mode=mode)
            time.sleep(1)
            report[mode] = s.cmd("cl_show_file", path=path)
            time.sleep(3)  # the local book's cover is extracted by CoverBrowser
            report[mode]["screenshot"] = s.shot("badge-" + mode)

        def search(query: str, label: str) -> dict:
            s.cmd("srch", query=query, path=str(s.library), zen=True)
            def shown():
                r = s.cmd("srch_results")
                return r if r.get("open") or r.get("top_text") else None
            r = harness.wait_for(shown, 30, "search " + query)
            time.sleep(3)
            r = s.cmd("srch_results")
            items = r.get("items") or []
            if not isinstance(items, list):  # an empty Lua table arrives as {}
                items = []
            local = [i for i in items if not i["cloud"]]
            cloud = [i for i in items if i["cloud"]]
            out = {"results": len(items), "local": len(local), "cloud": len(cloud),
                   "message": r.get("top_text") if not r.get("open") else None,
                   "screenshot": s.shot("search-" + label)}
            return out, items

        report["search_author"], items = search(surname, "author")
        report["search_other"], other_items = search(other.split()[-1], "other")
        cloud_item = next((i for i in other_items if i["cloud"]), None)
        if cloud_item:
            s.cmd("srch_tap", path=cloud_item["path"])
            time.sleep(1)
            report["tap_details_shown"] = s.cmd("athenaeum_state").get("last_details") == cloud_item["path"]
            report["tap_screenshot"] = s.shot("search-tap")
            s.cmd("athenaeum_close_top")
        report["search_none"], _items = search("zzqxjv", "none")
    finally:
        s.close()
    badge = report.get("badge_state") or {}
    found = report.get("search_author") or {}
    other_found = report.get("search_other") or {}
    checks = {
        "downloaded": bool(report.get("file")),
        "badge_on_the_download": badge.get("this") is True and badge.get("kind") == "downloaded",
        "shown_in_grid": (report.get("mosaic_image") or {}).get("ok") is True,
        "shown_in_list": (report.get("list_image_meta") or {}).get("ok") is True,
        "author_search_local_and_cloud": found.get("local", 0) >= 1 and found.get("cloud", 0) >= 1,
        "cloud_only_search_has_results": other_found.get("cloud", 0) >= 1 and not other_found.get("message"),
        "cloud_result_tap_shows_details": report.get("tap_details_shown") is True,
        "no_match_no_results": (report.get("search_none") or {}).get("results", 1) == 0,
    }
    return harness.finish(args, report, checks)


if __name__ == "__main__":
    raise SystemExit(main())
