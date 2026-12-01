"""Phase 1 end to end: the plugin syncs a real catalog by itself and lists it
next to local books under ZenOS, with no book listed twice.

    CL_URL=… CL_USER=… CL_PASS=… python3 tests/athenaeum/e2e_phase1.py \
        --koreader <emulator>/koreader --zenos ~/Documents/GitHub/zen_os.koplugin \
        --catalog /tmp/catalog-snapshot/catalog.json --out /tmp/e2e

--catalog (from catalog_snapshot.py) is used to pick two real books to place in the
folder: an EPUB carrying one book's UUID, and a PDF named like a KOReader
OPDS download of another. The credentials go into a temporary KOReader
home, deleted afterwards (unless --keep).
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402

EXTRA = """
    if kind == "athenaeum_library_state" then
        local Virtual = package.loaded["athenaeum/zenos/virtual"]
        local Library = package.loaded["athenaeum/library"]
        local FileManager = require("apps/filemanager/filemanager")
        local fc = FileManager.instance and FileManager.instance.file_chooser
        -- For each catalog ID asked about: a cloud book, or a matched file.
        local cloud, matched = {}, {}
        for _i, id in ipairs(params.ids or {}) do
            cloud[id] = Virtual.by_id[id] ~= nil
            matched[id] = Library.matched and Library.matched[id] or false
        end
        local files, first_cloud = {}, false
        for _i, item in ipairs(fc and fc.item_table or {}) do
            if item.is_file then
                files[#files + 1] = item.path
                if not first_cloud and Virtual.by_path[item.path] then first_cloud = item.path end
            end
        end
        return { ok = true, cloud = #Virtual.books, stats = Library.stats,
            syncing = Library.job ~= nil, last_result = Library.last_result,
            is_cloud = cloud, matched = matched, files = files, first_cloud = first_cloud,
            items = fc and #(fc.item_table or {}) or 0,
            cache = fc and fc._zen_last_item_table_cache_result,
            last_details = rawget(_G, "__ATHENAEUM_LAST_DETAILS") }
    end
"""


def write_epub(path: Path, uuid: str, title: str, author: str) -> None:
    opf = f"""<?xml version="1.0"?>
<package version="2.0" xmlns="http://www.idpf.org/2007/opf" unique-identifier="uuid_id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
<dc:identifier opf:scheme="uuid" id="uuid_id">{uuid}</dc:identifier>
<dc:title>{title}</dc:title><dc:creator>{author}</dc:creator><dc:language>en</dc:language>
</metadata><manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest>
<spine><itemref idref="c"/></spine></package>"""
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("mimetype", "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""")
        z.writestr("content.opf", opf)
        z.writestr("c.xhtml", "<html xmlns='http://www.w3.org/1999/xhtml'><body><p>x</p></body></html>")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--koreader", type=Path, required=True)
    parser.add_argument("--zenos", type=Path, required=True)
    parser.add_argument("--catalog", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()
    args.koreader, args.zenos = args.koreader.resolve(), args.zenos.resolve()
    args.out.mkdir(parents=True, exist_ok=True)
    sys.path.insert(0, str(args.zenos / "spec/python"))
    import fixtures as fx  # noqa: E402
    import zen_driver as zd  # noqa: E402
    harness.DRIVER_EXTENSION += harness.EXTRA_COMMANDS + EXTRA

    catalog = json.loads(args.catalog.read_text())
    epub_book = next(b for b in catalog if any("epub" in f["type"] for f in b["formats"]))
    pdf_book = next(b for b in catalog if any("pdf" in f["type"] for f in b["formats"])
                    and b["uuid"] != epub_book["uuid"])

    s = harness.Session(args, zd, fx, "e2e")
    report: dict = {"epub_book": epub_book["title"], "pdf_book": pdf_book["title"]}
    try:
        lib = s.library
        write_epub(lib / "my copy.epub", epub_book["uuid"], "A Different Title", "Someone")
        pdf_name = f"{', '.join(pdf_book['authors'])} - {pdf_book['title']}.pdf"
        for ch in '/\\:*?"<>|':
            pdf_name = pdf_name.replace(ch, "_")
        (lib / pdf_name).write_bytes(b"%PDF-1.4\n")
        harness.write_server_settings(s, harness.server_from_env())
        s.start(initialize_settings=False)  # keep the settings written above

        ids = [epub_book["uuid"], pdf_book["uuid"], catalog[0]["uuid"], catalog[-1]["uuid"]]

        def state():
            return s.cmd("athenaeum_library_state", ids=ids)

        st = state()
        report["at_start"] = {k: st.get(k) for k in ("cloud", "syncing", "stats")}
        started = time.monotonic()
        def synced(r):
            result = r.get("last_result") or {}
            done = not r.get("syncing") and (result.get("sync") or result.get("error"))
            return r if done else None
        st = harness.wait_for(lambda: synced(state()), 300, "automatic sync")
        report["sync_seconds"] = round(time.monotonic() - started, 1)
        report["after_sync"] = {k: st.get(k) for k in ("cloud", "stats", "last_result", "is_cloud", "matched",
                                                        "items", "cache")}
        files = st.get("files") or []
        report["after_sync"]["files"] = len(files)
        report["after_sync"]["distinct_files"] = len(set(files))
        s.cmd("set_library_display_mode", mode="list_image_meta")
        time.sleep(1)
        report["list_screenshot"] = s.shot("list")
        # The details sheet for a cloud book on the first page.
        first_cloud = state().get("first_cloud")
        report["first_cloud"] = first_cloud
        if first_cloud:
            s.cmd("tap_file_chooser_item", path=first_cloud)
            time.sleep(1)
            report["details_for"] = state().get("last_details")
            report["details_screenshot"] = s.shot("details")
            s.cmd("athenaeum_close_top")
        report["quit"] = s.quit()
        # Restart: no new sync needed, listing from ZenOS's saved copy.
        s.start()
        time.sleep(3)
        st = harness.wait_for(lambda: (lambda r: r if r.get("cloud") and not r.get("syncing") else None)(state()),
                              120, "reload after restart")
        report["after_restart"] = {k: st.get(k) for k in ("cloud", "stats", "last_result", "cache")}
    finally:
        s.close()
    after = report.get("after_sync") or {}
    result = after.get("last_result") or {}
    is_cloud, matched = after.get("is_cloud") or {}, after.get("matched") or {}
    local_files = 4  # Alpha, Zulu, "my copy.epub" and the PDF
    checks = {
        "synced_by_itself": bool(result.get("sync")) and not result.get("error"),
        "epub_matched_by_uuid": bool(matched.get(epub_book["uuid"])) and not is_cloud.get(epub_book["uuid"]),
        "pdf_matched_by_name": bool(matched.get(pdf_book["uuid"])) and not is_cloud.get(pdf_book["uuid"]),
        "other_books_are_cloud_books": all(is_cloud.get(b["uuid"]) for b in (catalog[0], catalog[-1])
                                           if b["uuid"] not in (epub_book["uuid"], pdf_book["uuid"])),
        "no_book_listed_twice": after.get("files") == after.get("distinct_files")
        and after.get("files") == (after.get("cloud") or 0) + local_files,
        "details_for_a_cloud_book": bool(report.get("first_cloud"))
        and report.get("details_for") == report.get("first_cloud"),
        "same_books_after_restart": (report.get("after_restart") or {}).get("cloud") == after.get("cloud"),
    }
    report["checks"] = checks
    report["all_passed"] = all(checks.values())
    (args.out / "report.json").write_text(json.dumps(report, indent=2))
    print(json.dumps(report, indent=2))
    return 0 if report["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
