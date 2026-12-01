"""Covers end to end, at a Kobo Forma's screen size (1440x1920, 300 dpi):
the plugin syncs a real catalog, covers of the books on screen download on
demand, a background job prefetches more, and after a restart covers come
from disk.

    CL_URL=… CL_USER=… CL_PASS=… python3 tests/athenaeum/e2e_covers.py \
        --koreader <emulator>/koreader --zenos ~/Documents/GitHub/zen_os.koplugin --out /tmp/e2e-covers
"""

from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402

FORMA = {"EMULATE_READER_W": "1440", "EMULATE_READER_H": "1920", "EMULATE_READER_DPI": "300"}

EXTRA = """
    if kind == "athenaeum_timings" then
        local Timing = package.loaded["athenaeum/support/timing"]
        local text = Timing.text()
        if params.show then
            UIManager:show(require("ui/widget/textviewer"):new{
                title = "Athenaeum timings", text = text, monospace_font = false })
        end
        return { ok = true, text = text }
    end
    if kind == "athenaeum_visible" then
        local Virtual = package.loaded["athenaeum/zenos/virtual"]
        local Covers = package.loaded["athenaeum/catalog/covers"]
        local Library = package.loaded["athenaeum/library"]
        local FileManager = require("apps/filemanager/filemanager")
        local fc = FileManager.instance and FileManager.instance.file_chooser
        local items, seen = {}, {}
        local function walk(w, depth)
            if type(w) ~= "table" or seen[w] or depth > 40 then return end
            seen[w] = true
            local e = w.entry
            if type(e) == "table" and e.path and type(w.dimen) == "table" and w.dimen.x then
                local b = Virtual.by_path[e.path]
                -- A downloaded cover is in cover_file (b.cover is false when
                -- it couldn't be decoded).
                items[#items + 1] = { path = e.path, virtual = b ~= nil,
                    cover = b and b.cover_file ~= nil and b.cover ~= false or false,
                    failed = b and b.cover_failed ~= nil or false }
            end
            for _i, c in ipairs(w) do walk(c, depth + 1) end
        end
        if fc then walk(fc.item_group or fc, 0) end
        local job = Library.job
        return { ok = true, page = fc and fc.page, items = items, covers_busy = Covers.busy(),
            library_job = job and job.mode or false, stats = Library.stats,
            last_result = Library.last_result, lua_kb = math.floor(collectgarbage("count")) }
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

    s = harness.Session(args, zd, fx, "covers")
    report: dict = {}

    def visible() -> dict:
        return s.cmd("athenaeum_visible")

    def wait_covers(label: str, timeout: float = 120) -> dict:
        started = time.monotonic()
        def done():
            v = visible()
            cloud = [i for i in v.get("items", []) if i["virtual"]]
            if cloud and all(i["cover"] or i["failed"] for i in cloud):
                return v
            return None
        try:
            v = harness.wait_for(done, timeout, label)
            finished = True
        except TimeoutError:
            v = visible()
            finished = False
        cloud = [i for i in v.get("items", []) if i["virtual"]]
        return {
            "done": finished,
            "seconds": round(time.monotonic() - started, 1),
            "cloud_on_screen": len(cloud),
            "with_cover": sum(1 for i in cloud if i["cover"]),
            "failed": sum(1 for i in cloud if i["failed"]),
            "local_on_screen": sum(1 for i in v.get("items", []) if not i["virtual"]),
            "page": v.get("page"),
        }

    try:
        harness.write_server_settings(s, harness.server_from_env())
        s.start(initialize_settings=False, env_overrides=FORMA)

        started = time.monotonic()
        def synced():
            v = visible()
            r = v.get("last_result") or {}
            return v if r.get("sync") or r.get("error") else None
        v = harness.wait_for(synced, 300, "first sync")
        report["first_sync_seconds"] = round(time.monotonic() - started, 1)
        report["first_sync"] = (v.get("last_result") or {}).get("sync")

        s.cmd("set_library_display_mode", mode="mosaic_image")
        report["grid_page1"] = wait_covers("covers on page 1")
        report["grid_page1"]["screenshot"] = s.shot("grid-page1")
        report["grid_page1"]["rss_mb"] = s.rss_mb()

        s.cmd("file_chooser_next_page")
        report["grid_page2"] = wait_covers("covers on page 2")
        report["grid_page2"]["screenshot"] = s.shot("grid-page2")

        s.cmd("set_library_display_mode", mode="list_image_meta")
        report["list_page1"] = wait_covers("covers in list view")
        report["list_page1"]["screenshot"] = s.shot("list-page1")

        # The prefetch job that follows a sync.
        started = time.monotonic()
        def prefetch_done():
            v = visible()
            r = v.get("last_result") or {}
            return v if not v.get("library_job") and r.get("mode") == "prefetch" else None
        try:
            v = harness.wait_for(prefetch_done, 300, "cover prefetch")
            report["prefetch"] = {"seconds_after_list": round(time.monotonic() - started, 1),
                                  "result": (v.get("last_result") or {}).get("covers"),
                                  "stats": v.get("stats")}
        except TimeoutError as exc:
            report["prefetch"] = {"error": str(exc), "state": visible().get("library_job")}
        report["rss_mb_before_quit"] = s.rss_mb()
        report["timings_text"] = s.cmd("athenaeum_timings", show=True).get("text")
        time.sleep(1)
        report["timings_screenshot"] = s.shot("timings")
        s.cmd("athenaeum_close_top")
        report["quit"] = s.quit()

        # Restart: covers come from disk.
        s.start(env_overrides=FORMA)
        time.sleep(2)
        s.cmd("set_library_display_mode", mode="mosaic_image")
        report["restart_page1"] = wait_covers("covers after restart", 30)
        v = visible()
        report["restart_page1"]["covers_busy"] = v.get("covers_busy")
        report["restart_page1"]["screenshot"] = s.shot("restart-grid")
        report["restart_rss_mb"] = s.rss_mb()
        report["restart_timings_text"] = s.cmd("athenaeum_timings").get("text")
    finally:
        s.close()
    checks = {
        "first_sync": bool(report.get("first_sync")),
        "grid_page1_covers": report.get("grid_page1", {}).get("done") is True,
        "grid_page2_covers": report.get("grid_page2", {}).get("done") is True,
        "list_covers": report.get("list_page1", {}).get("done") is True,
        "prefetch_finished": "error" not in report.get("prefetch", {"error": "not reached"}),
        "covers_from_disk_after_restart": report.get("restart_page1", {}).get("done") is True,
    }
    report["checks"] = checks
    report["all_passed"] = all(checks.values())
    (args.out / "report.json").write_text(json.dumps(report, indent=2))
    print(json.dumps(report, indent=2))
    return 0 if report["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
