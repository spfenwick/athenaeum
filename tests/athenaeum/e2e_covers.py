"""Covers end to end, at a Kobo Forma's screen size (1440x1920, 300 dpi):
the plugin syncs a real catalog, covers of the books on screen download on
demand, a background job prefetches more, and after a restart covers come
from disk.

    CL_URL=… CL_USER=… CL_PASS=… python3 tests/athenaeum/e2e_covers.py \
        --koreader <emulator>/koreader --zenos ~/Documents/GitHub/zen_os.koplugin --out /tmp/e2e-covers
"""

from __future__ import annotations

import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402


def main() -> int:
    args, zd, fx = harness.setup()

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
        s.start(initialize_settings=False, env_overrides=harness.FORMA)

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
        s.start(env_overrides=harness.FORMA)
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
    return harness.finish(args, report, checks)


if __name__ == "__main__":
    raise SystemExit(main())
