"""The plugin's safety net in the real app (KOReader + ZenOS), with the test
catalog (no server):

The book source's bookInfo (what ZenOS draws a cloud book from) starts
failing, as after a ZenOS or KOReader change. When ZenOS next draws the
library, the guard must turn the library off: the cloud books leave the
folder, the local books stay and open, a message says so, and Status gives
the reason.

(The startup check of ZenOS's functions is in test_zenos.lua.)

    python3 tests/athenaeum/e2e_guard.py --koreader <emulator>/koreader \
        --zenos ~/Documents/GitHub/zen_os.koplugin --out /tmp/e2e-guard

Exits 1 if a check fails.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402

EXTRA = """
    if kind == "cl_sabotage_bookinfo" then
        local Virtual = package.loaded["athenaeum/zenos/virtual"]
        local real = Virtual.bookInfoFor
        Virtual.bookInfoFor = function(path, ...)
            if Virtual.by_path[path] then error("simulated ZenOS change") end
            return real(path, ...)
        end
        return { ok = true }
    end
    if kind == "cl_redraw_library" then
        -- As after a sync that changed the cloud books: ZenOS drops what it
        -- cached for them and draws the folder again, asking the source.
        local Virtual = package.loaded["athenaeum/zenos/virtual"]
        local ZenSource = package.loaded["athenaeum/zenos/zenos_source"]
        local paths = {}
        for _i, book in ipairs(Virtual.books) do paths[#paths + 1] = book.path end
        ZenSource.changed(paths)
        local FileManager = require("apps/filemanager/filemanager")
        local fc = FileManager.instance and FileManager.instance.file_chooser
        if fc then fc:refreshPath() end
        UIManager:forceRePaint()
        return { ok = true, asked = #paths }
    end
    if kind == "cl_guard_state" then
        local Guard = package.loaded["athenaeum/support/guard"]
        local Virtual = package.loaded["athenaeum/zenos/virtual"]
        local texts = {}
        for _i, w in ipairs(UIManager._window_stack) do
            if w.widget and type(w.widget.text) == "string" then table.insert(texts, w.widget.text) end
        end
        return { ok = true, status = Guard.statusText(), library_ok = Guard.ok("library"),
            cloud_books = #Virtual.books, dialogs = texts }
    end
"""


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--koreader", type=Path, required=True)
    parser.add_argument("--zenos", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--keep", action="store_true")
    args = parser.parse_args()
    args.koreader, args.zenos = args.koreader.resolve(), args.zenos.resolve()
    args.out.mkdir(parents=True, exist_ok=True)
    sys.path.insert(0, str(args.zenos / "spec/python"))
    import fixtures as fx  # noqa: E402
    import zen_driver as zd  # noqa: E402
    harness.DRIVER_EXTENSION += harness.EXTRA_COMMANDS + EXTRA
    report: dict = {}
    checks: dict = {}

    s = harness.Session(args, zd, fx, "guard-runtime")
    try:
        virtual = s.set_fixture(harness.small_catalog(["Cloud Atlas", "Brave Remote World"]))
        local = [str(p) for p in s.local]
        s.start()
        s.wait_listing(lambda r: all(p in r["files"] for p in virtual + local), "cloud books listed")
        report["before"] = harness.summary(s.listing(), virtual + local, [])
        report["before_guard"] = s.cmd("cl_guard_state")
        checks["library_on_at_start"] = report["before_guard"].get("library_ok") is True

        s.cmd("cl_sabotage_bookinfo")
        report["redraw"] = s.cmd("cl_redraw_library")
        try:
            guard = harness.wait_for(lambda: (lambda r: r if r.get("library_ok") is False else None)(
                s.cmd("cl_guard_state")), 30, "the guard turning the library off")
        except TimeoutError:
            guard = s.cmd("cl_guard_state")
        report["guard"] = guard
        status = guard.get("status") or ""
        checks["library_turned_off"] = guard.get("library_ok") is False
        checks["status_gives_reason"] = "library turned off" in status and "bookInfo" in status
        checks["no_cloud_books_left"] = guard.get("cloud_books") == 0
        checks["message_shown"] = any("turned part of itself off" in t for t in guard.get("dialogs") or [])
        report["screenshot"] = s.shot("notification")
        s.cmd("athenaeum_close_top")

        s.cmd("cl_redraw_library")
        try:
            listing = s.wait_listing(lambda r: not any(p in r["files"] for p in virtual),
                                     "cloud books gone from the folder", timeout=30)
        except TimeoutError:
            listing = s.listing()
        report["after"] = harness.summary(listing, local, virtual)
        checks["cloud_books_gone_from_folder"] = not report["after"]["stale_present"]
        checks["local_books_still_listed"] = report["after"]["has_expected"]
        report["open_local"] = s.driver.open_book(s.local[0])
        checks["local_book_opens"] = bool(report["open_local"].get("ok"))
    finally:
        s.close()

    report["checks"] = checks
    report["all_passed"] = bool(checks) and all(checks.values())
    (args.out / "report.json").write_text(json.dumps(report, indent=2))
    print(json.dumps(report, indent=2))
    return 0 if report["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
