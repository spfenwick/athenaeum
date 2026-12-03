"""The setup wizard in the real app (KOReader + ZenOS), from a fresh KOReader
folder, against a small Calibre-Web stand-in (served here) and a WebDAV
server (rclone serve webdav):

- Athenæum only, with only KOReader's default catalogs: the "none" screen,
  Open OPDS catalog, then Look again once the catalog is added; the check,
  the folder, Finish, and the first sync listing the catalog's book. At the
  next start (an existing user): no wizard.
- Athenæum only, with a wrong password: the check says the login was
  refused. Offline (from the menu): "Not connected", and "(not checked)"
  in the summary; Cancel saves nothing.
- Concordance only: its own wizard, the server checked, Finish, and the
  first sync reaching the server.
- Both, with the catalog and the server in place: one wizard, both saved.
- Both, with neither in place: both "none" screens, skipped; at the next
  start the wizard again, "Don't ask again"; at the one after, none.

    python3 tests/athenaeum/e2e_setup.py --koreader <emulator>/koreader \\
        --zenos ~/Documents/GitHub/zen-os --out /tmp/e2e-setup \\
        [--concordance ~/Documents/GitHub/concordance/concordance.koplugin]

Needs rclone for the WebDAV server. Exits 1 if a check fails.
"""

from __future__ import annotations

import base64
import io
import json
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness  # noqa: E402

CONCORDANCE = harness.REPO.parent / "concordance" / "concordance.koplugin"
OPDS_USER, OPDS_PASS = "reader", "secret"
DAV_USER, DAV_PASS = "dav", "davpw"
BOOK = {"id": 4242, "uuid": "5e7a1b2c-4242-4a1a-9c11-000000004242",
        "title": "Wizard Test Book", "author": "Setup Author"}
WIZARD_WAIT = 45  # s: the wizard comes 4-5 s after the file browser, later over a message

EXTRA = """
    local function qsDialog()
        for i = #UIManager._window_stack, 1, -1 do
            local w = UIManager._window_stack[i].widget
            if w and type(w.buttons) == "table" and type(w.title) == "string" then return w end
        end
    end
    if kind == "qs_screen" then
        local d = qsDialog()
        local names = {}
        for _i, window in ipairs(UIManager._window_stack) do
            local w = window.widget
            names[#names + 1] = w and (w.name or (type(w.title) == "string" and w.title:sub(1, 40)) or "?") or "?"
        end
        if not d then return { ok = true, windows = names } end
        local buttons = {}
        for _i, row in ipairs(d.buttons) do
            for _j, b in ipairs(row) do
                buttons[#buttons + 1] = { text = b.text, enabled = b.enabled ~= false }
            end
        end
        return { ok = true, title = d.title, buttons = buttons, windows = names }
    end
    if kind == "qs_tap" then
        local d = qsDialog()
        if not d then return { ok = false, error = "no wizard screen" } end
        for _i, row in ipairs(d.buttons) do
            for _j, b in ipairs(row) do
                if b.text and b.text:find(params.label, 1, true) and b.enabled ~= false then
                    UIManager:nextTick(b.callback)
                    return { ok = true, text = b.text }
                end
            end
        end
        return { ok = false, error = "no button " .. tostring(params.label) }
    end
    if kind == "qs_close_top" then
        -- What a wizard button opened (OPDS catalog, Cloud storage): closed,
        -- back to the wizard under it.
        local top = UIManager._window_stack[#UIManager._window_stack]
        local w = top and top.widget
        local FileManager = require("apps/filemanager/filemanager")
        if not w or w == FileManager.instance or (type(w.buttons) == "table" and type(w.title) == "string") then
            return { ok = false, error = "nothing over the wizard" }
        end
        if w.onClose then w:onClose() else UIManager:close(w) end
        UIManager:forceRePaint()
        return { ok = true, closed = w.name or w.title or "?" }
    end
    if kind == "qs_offline" then
        local NetworkMgr = require("ui/network/manager")
        NetworkMgr.isConnected = function() return false end
        return { ok = true }
    end
    if kind == "qs_run_from_menu" then
        local Library = package.loaded["athenaeum/library"]
        UIManager:nextTick(function() Library.runQuickstart({ from_menu = true }) end)
        return { ok = true }
    end
    if kind == "qs_state" then
        local out = { ok = true, connected = require("ui/network/manager"):isConnected() }
        local Library = package.loaded["athenaeum/library"]
        if Library then
            local s = Library.settings()
            out.athenaeum = { server = s.server, quickstart_done = s.quickstart_done == true,
                folder = Library.folder(), syncing = Library.job ~= nil }
            local Virtual = package.loaded["athenaeum/zenos/virtual"]
            local titles = {}
            for _i, b in ipairs(Virtual and Virtual.books or {}) do titles[#titles + 1] = b.title end
            out.athenaeum.books = titles
        end
        local Plugin = package.loaded["concordance/plugin"]
        if Plugin then
            local s = Plugin.settings()
            out.concordance = { server = s.server, root = s.root, sync_books = s.sync_books,
                quickstart_done = Plugin.deviceState().quickstart_done == true,
                last_success = (Plugin.deviceState().status or {}).last_success,
                last_error = (Plugin.deviceState().status or {}).last_error }
        end
        return out
    end
"""


# The Calibre-Web stand-in ----------------------------------------------------

def nav(title: str, href: str) -> str:
    return (f"<entry><title>{title}</title><id>{href}</id>"
            f'<link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="{href}"/></entry>')


def feed(entries: list[str]) -> str:
    return ('<?xml version="1.0" encoding="UTF-8"?>'
            '<feed xmlns="http://www.w3.org/2005/Atom" xmlns:dcterms="http://purl.org/dc/terms/">'
            "<title>Test library</title><id>test</id>" + "".join(entries) + "</feed>")


def book_entry() -> str:
    b = BOOK
    return (f"<entry><title>{b['title']}</title><id>urn:uuid:{b['uuid']}</id>"
            "<updated>2026-11-01T00:00:00+00:00</updated>"
            f"<author><name>{b['author']}</name></author>"
            "<dcterms:language>eng</dcterms:language>"
            f'<link type="image/jpeg" href="/opds/cover/{b["id"]}" rel="http://opds-spec.org/image"/>'
            f'<link type="image/jpeg" href="/opds/cover/{b["id"]}" rel="http://opds-spec.org/image/thumbnail"/>'
            f'<link rel="http://opds-spec.org/acquisition" href="/opds/download/{b["id"]}/epub/" '
            'length="1000" type="application/epub+zip"/></entry>')


def cover_jpeg() -> bytes:
    out = io.BytesIO()
    Image.new("RGB", (300, 450), (120, 40, 160)).save(out, "JPEG")
    return out.getvalue()


class Catalog(BaseHTTPRequestHandler):
    cover = b""
    log: list[str] = []

    def log_message(self, *args) -> None:  # quiet
        pass

    def do_GET(self) -> None:  # noqa: N802
        Catalog.log.append(self.path)
        expected = "Basic " + base64.b64encode(f"{OPDS_USER}:{OPDS_PASS}".encode()).decode()
        if self.headers.get("Authorization") != expected:
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="calibre-web"')
            self.end_headers()
            return
        route = self.path.split("?", 1)[0].rstrip("/") or "/"
        body, kind = None, "application/atom+xml;profile=opds-catalog"
        if route in ("/", "/opds"):
            body = feed([nav("Alphabetical Books", "/opds/books"), nav("Recently added Books", "/opds/new")])
        elif route == "/opds/books":
            body = feed([nav("All", "/opds/books/letter/00")])
        elif route in ("/opds/books/letter/00", "/opds/new"):
            body = feed([book_entry()])
        elif route == "/opds/stats":
            body, kind = '{"books": 1, "authors": 1, "categories": 0, "series": 0}', "application/json"
        elif route.startswith("/opds/cover/"):
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.send_header("Content-Length", str(len(Catalog.cover)))
            self.end_headers()
            self.wfile.write(Catalog.cover)
            return
        if body is None:
            self.send_response(404)
            self.end_headers()
            return
        data = body.encode()
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def start_catalog() -> tuple[ThreadingHTTPServer, str]:
    Catalog.cover = cover_jpeg()
    server = ThreadingHTTPServer(("127.0.0.1", free_port()), Catalog)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, f"http://127.0.0.1:{server.server_address[1]}/opds"


def start_webdav(root: Path) -> tuple[subprocess.Popen, str]:
    port = free_port()
    process = subprocess.Popen(
        ["rclone", "serve", "webdav", str(root), "--addr", f"127.0.0.1:{port}",
         "--user", DAV_USER, "--pass", DAV_PASS],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    harness.wait_for(lambda: _port_open(port), 20, "the WebDAV server")
    return process, f"http://127.0.0.1:{port}/"


def _port_open(port: int) -> bool:
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.5):
            return True
    except OSError:
        return False


# KOReader's own lists ------------------------------------------------------------

GUTENBERG = {"title": "Project Gutenberg", "url": "https://m.gutenberg.org/ebooks.opds/?format=opds"}


def write_opds(s: harness.Session, servers: list[dict]) -> None:
    path = s.ko_home / "settings" / "opds.lua"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("return " + harness.lua({"servers": servers}) + "\n", encoding="utf-8")


def write_cloud(s: harness.Session, servers: list[dict]) -> None:
    path = s.ko_home / "settings" / "cloudstorage.lua"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("return " + harness.lua({"cs_servers": servers}) + "\n", encoding="utf-8")


def library_entry(url: str, password: str = OPDS_PASS) -> dict:
    return {"title": "My Library", "url": url, "username": OPDS_USER, "password": password}


def dav_entry(url: str) -> dict:
    return {"name": "Home", "type": "webdav", "address": url, "username": DAV_USER,
            "password": DAV_PASS, "url": "/"}


DROPBOX = {"name": "Box", "type": "dropbox", "password": "x", "address": "k:s", "url": "/"}


# Driving the wizard ------------------------------------------------------------

class Wizard:
    def __init__(self, s: harness.Session, log: list):
        self.s, self.log = s, log

    def screen(self) -> dict:
        return self.s.cmd("qs_screen")

    def wait(self, text: str, timeout: float = 30) -> dict:
        """The wizard's screen once its text holds text."""
        try:
            r = harness.wait_for(lambda: (lambda r: r if text in (r.get("title") or "") else None)(
                self.screen()), timeout, f"a wizard screen with {text!r}")
        except TimeoutError:
            r = self.screen()
            self.log.append({"waited_for": text, "got": r.get("title"), "windows": r.get("windows")})
            return {}
        self.log.append({"screen": (r.get("title") or "")[:160],
                         "buttons": [b["text"] for b in r.get("buttons") or []]})
        return r

    def tap(self, label: str) -> bool:
        r = self.s.cmd("qs_tap", label=label)
        self.log.append({"tap": label, "ok": r.get("ok"), "error": r.get("error")})
        time.sleep(0.5)
        return bool(r.get("ok"))

    def none_within(self, seconds: float) -> bool:
        """True if no wizard screen comes up within seconds."""
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            if self.screen().get("title"):
                return False
            time.sleep(0.5)
        return True

    def state(self) -> dict:
        return self.s.cmd("qs_state")


def has_button(r: dict, label: str) -> bool:
    return any(label in b["text"] for b in r.get("buttons") or [])


def wait_state(w: Wizard, predicate, timeout: float, what: str) -> dict:
    try:
        return harness.wait_for(lambda: (lambda r: r if predicate(r) else None)(w.state()), timeout, what)
    except TimeoutError:
        return w.state()


# Scenarios ---------------------------------------------------------------------

def athenaeum_only(args, zd, fx, catalog_url: str, report: dict, checks: dict) -> None:
    s = harness.Session(args, zd, fx, "setup-athenaeum")
    log: list = []
    report["athenaeum_only"] = {"log": log}
    w = Wizard(s, log)
    try:
        write_opds(s, [GUTENBERG])
        s.start()
        welcome = w.wait("Set up", WIZARD_WAIT)
        checks["a_wizard_at_first_start"] = "Set up Athenæum" in (welcome.get("title") or "") \
            and "Concordance" not in welcome.get("title", "")
        checks["a_welcome_has_dont_ask"] = has_button(welcome, "Don't ask again")
        w.tap("Set up now")
        none = w.wait("Add your library's catalog")
        checks["a_none_screen"] = bool(none) and has_button(none, "Open OPDS catalog") and has_button(none, "Skip")
        w.tap("Open OPDS catalog")
        opened = harness.wait_for(lambda: (lambda r: r if len(r.get("windows") or []) > len(
            none.get("windows") or []) else None)(w.screen()), 15, "the OPDS catalog")
        report["athenaeum_only"]["opds_opened"] = opened.get("windows")
        report["athenaeum_only"]["opds_shot"] = s.shot("opds-opened")
        checks["a_opds_catalog_opens"] = True
        s.cmd("qs_close_top")
        time.sleep(1)
        # The user adds the library's catalog, comes back and looks again.
        write_opds(s, [GUTENBERG, library_entry(catalog_url)])
        w.tap("Look again")
        one = w.wait("Use My Library?")
        checks["a_one_catalog_offered"] = bool(one) and "secret" not in one.get("title", "")
        report["athenaeum_only"]["one_shot"] = s.shot("one-catalog")
        w.tap("Use it")
        folder = w.wait("Library folder", 40)
        checks["a_checked_then_folder"] = bool(folder)
        w.tap("Use this folder")
        ready = w.wait("Ready")
        checks["a_summary"] = "Catalog: My Library" in ready.get("title", "") \
            and "not checked" not in ready.get("title", "")
        report["athenaeum_only"]["ready_shot"] = s.shot("ready")
        w.tap("Finish")
        st = wait_state(w, lambda r: BOOK["title"] in ((r.get("athenaeum") or {}).get("books") or [])
                        and not r["athenaeum"]["syncing"], 90, "the catalog's book listed")
        report["athenaeum_only"]["state"] = st
        a = st.get("athenaeum") or {}
        checks["a_catalog_saved"] = (a.get("server") or {}).get("url") == catalog_url \
            and (a.get("server") or {}).get("username") == OPDS_USER \
            and "password" not in (a.get("server") or {})
        checks["a_done_saved"] = a.get("quickstart_done") is True
        checks["a_first_sync_lists_book"] = BOOK["title"] in (a.get("books") or [])
        report["athenaeum_only"]["listed_shot"] = s.shot("listed")
        report["athenaeum_only"]["quit1"] = s.quit()
        shared = (s.ko_home / "settings" / "athenaeum" / "shared.lua").read_text(encoding="utf-8")
        checks["a_saved_in_shared_lua"] = catalog_url in shared and OPDS_PASS not in shared

        # An existing user: no wizard.
        s.start()
        s.wait_listing(lambda r: True, "the file browser")
        checks["a_existing_user_no_wizard"] = w.none_within(15)
        st = w.state()
        checks["a_book_still_listed"] = BOOK["title"] in ((st.get("athenaeum") or {}).get("books") or [])
        report["athenaeum_only"]["quit2"] = s.quit()
    finally:
        s.close()


def athenaeum_wrong_password(args, zd, fx, catalog_url: str, report: dict, checks: dict) -> None:
    s = harness.Session(args, zd, fx, "setup-password")
    log: list = []
    report["wrong_password"] = {"log": log}
    w = Wizard(s, log)
    try:
        write_opds(s, [library_entry(catalog_url, password="wrong")])
        s.start()
        w.wait("Set up Athenæum", WIZARD_WAIT)
        w.tap("Set up now")
        w.wait("Use My Library?")
        w.tap("Use it")
        failed = w.wait("didn't answer as expected", 40)
        checks["p_refused_said"] = "refused" in failed.get("title", "") or "401" in failed.get("title", "")
        checks["p_failed_offers"] = all(has_button(failed, b) for b in ("Try again", "Open OPDS catalog", "Use it anyway"))
        report["wrong_password"]["shot"] = s.shot("refused")
        w.tap("Cancel")
        checks["p_cancel_saves_nothing"] = not (w.state().get("athenaeum") or {}).get("server")

        # Offline, from the menu.
        s.cmd("qs_offline")
        s.cmd("qs_run_from_menu")
        one = w.wait("Use My Library?")
        checks["o_from_menu_no_welcome"] = bool(one)
        w.tap("Use it")
        offline = w.wait("Not connected")
        checks["o_offline_asked"] = has_button(offline, "Connect and check") and has_button(offline, "Use it without checking")
        report["wrong_password"]["offline_shot"] = s.shot("offline")
        w.tap("Use it without checking")
        w.wait("Library folder")
        w.tap("Use this folder")
        ready = w.wait("Ready")
        checks["o_summary_not_checked"] = "(not checked)" in ready.get("title", "")
        w.tap("Cancel")
        time.sleep(1)
        checks["o_cancel_saves_nothing"] = not (w.state().get("athenaeum") or {}).get("server") \
            and not w.screen().get("title")
    finally:
        s.close()


def walk_concordance(w: Wizard, checks: dict, prefix: str) -> None:
    """From "Use Home?" through Concordance's steps to the Ready screen."""
    w.tap("Use it")
    folder = w.wait("Folder on the server", 40)
    checks[f"{prefix}_server_checked_then_folder"] = bool(folder)
    w.tap("Use this folder")
    what = w.wait("What to sync")
    # Ticked: all but reading position, which is off until turned on.
    ticks = {b["text"][2:]: b["text"].startswith("☑") for b in what.get("buttons") or []
             if b["text"][:1] in "☑☐"}
    checks[f"{prefix}_what_to_sync_defaults"] = ticks == {
        "Reading statistics": True, "Highlights, notes and bookmarks": True,
        "Book status, collections and history": True, "Reading position": False}
    w.tap("Next")


def concordance_only(args, zd, fx, dav_url: str, dav_root: Path, report: dict, checks: dict) -> None:
    s = harness.Session(args, zd, fx, "setup-concordance")
    log: list = []
    report["concordance_only"] = {"log": log}
    w = Wizard(s, log)
    try:
        write_cloud(s, [DROPBOX, dav_entry(dav_url)])
        s.start(include_plugin=False, extra_plugins=(args.concordance,))
        welcome = w.wait("Set up", WIZARD_WAIT)
        checks["c_own_wizard"] = "Set up Concordance" in welcome.get("title", "") \
            and "Athenæum" not in welcome.get("title", "").split("\n")[0]
        # Past Concordance's start-up sync (20 s): with no server chosen yet,
        # nothing went to the server in Cloud storage.
        time.sleep(max(0.0, 30 - (time.monotonic() - s.started_at)))
        checks["c_no_sync_before_chosen"] = not any(dav_root.rglob("*"))
        w.tap("Set up now")
        one = w.wait("Use Home?")
        checks["c_dropbox_left_out"] = bool(one)
        walk_concordance(w, checks, "c")
        ready = w.wait("Ready")
        checks["c_summary"] = "Sync server: Home" in ready.get("title", "")
        report["concordance_only"]["ready_shot"] = s.shot("ready")
        w.tap("Finish")
        st = wait_state(w, lambda r: (r.get("concordance") or {}).get("last_success")
                        or (r.get("concordance") or {}).get("last_error"), 60, "the first sync")
        report["concordance_only"]["state"] = st
        c = st.get("concordance") or {}
        checks["c_server_saved"] = (c.get("server") or {}).get("type") == "webdav" \
            and (c.get("server") or {}).get("username") == DAV_USER \
            and "password" not in (c.get("server") or {})
        checks["c_done_saved"] = c.get("quickstart_done") is True
        checks["c_first_sync_reached_server"] = (dav_root / "KOReader").is_dir()
        report["concordance_only"]["server_files"] = sorted(
            str(p.relative_to(dav_root)) for p in dav_root.rglob("*"))[:30]
        report["concordance_only"]["quit"] = s.quit()
    finally:
        s.close()


def both(args, zd, fx, catalog_url: str, dav_url: str, dav_root: Path, report: dict, checks: dict) -> None:
    s = harness.Session(args, zd, fx, "setup-both")
    log: list = []
    report["both"] = {"log": log}
    w = Wizard(s, log)
    try:
        write_opds(s, [GUTENBERG, library_entry(catalog_url)])
        write_cloud(s, [dav_entry(dav_url)])
        s.start(extra_plugins=(args.concordance,))
        welcome = w.wait("Set up", WIZARD_WAIT)
        checks["b_one_wizard"] = "Set up Athenæum and Concordance" in welcome.get("title", "")
        report["both"]["welcome_shot"] = s.shot("welcome")
        w.tap("Set up now")
        w.wait("Use My Library?")
        w.tap("Use it")
        w.wait("Library folder", 40)
        w.tap("Use this folder")
        one = w.wait("Use Home?")
        checks["b_concordance_after_athenaeum"] = bool(one)
        walk_concordance(w, checks, "b")
        ready = w.wait("Ready")
        title = ready.get("title", "")
        checks["b_summary_both"] = "Catalog: My Library" in title and "Sync server: Home" in title \
            and "other devices have synced" not in title
        report["both"]["ready_shot"] = s.shot("ready")
        w.tap("Finish")
        st = wait_state(w, lambda r: BOOK["title"] in ((r.get("athenaeum") or {}).get("books") or [])
                        and ((r.get("concordance") or {}).get("last_success")
                             or (r.get("concordance") or {}).get("last_error")), 90, "both first syncs")
        report["both"]["state"] = st
        a, c = st.get("athenaeum") or {}, st.get("concordance") or {}
        checks["b_both_saved"] = (a.get("server") or {}).get("url") == catalog_url \
            and (c.get("server") or {}).get("username") == DAV_USER
        checks["b_both_done"] = a.get("quickstart_done") is True and c.get("quickstart_done") is True
        checks["b_book_listed"] = BOOK["title"] in (a.get("books") or [])
        report["both"]["quit"] = s.quit()
    finally:
        s.close()


def both_none(args, zd, fx, report: dict, checks: dict) -> None:
    s = harness.Session(args, zd, fx, "setup-none")
    log: list = []
    report["both_none"] = {"log": log}
    w = Wizard(s, log)
    try:
        write_opds(s, [GUTENBERG])
        write_cloud(s, [DROPBOX])
        s.start(extra_plugins=(args.concordance,))
        w.wait("Set up Athenæum and Concordance", WIZARD_WAIT)
        w.tap("Set up now")
        w.wait("Add your library's catalog")
        w.tap("Skip")
        # Without a catalog, the folder can still be chosen.
        w.wait("Library folder")
        w.tap("Use this folder")
        none = w.wait("Add your WebDAV server")
        checks["n_server_none_screen"] = "Dropbox works for settings sync only" in none.get("title", "") \
            and has_button(none, "Open Cloud storage")
        report["both_none"]["shot"] = s.shot("no-server")
        w.tap("Open Cloud storage")
        try:
            harness.wait_for(lambda: (lambda r: r if len(r.get("windows") or []) > len(
                none.get("windows") or []) else None)(w.screen()), 15, "Cloud storage")
            checks["n_cloud_storage_opens"] = True
            s.cmd("qs_close_top")
            time.sleep(1)
        except TimeoutError:
            checks["n_cloud_storage_opens"] = False
        w.tap("Skip")
        ready = w.wait("Ready")
        checks["n_summary_folder_only"] = "Library folder:" in ready.get("title", "") \
            and "Catalog:" not in ready.get("title", "") and "Sync server:" not in ready.get("title", "")
        w.tap("Finish")
        time.sleep(1)
        st = w.state()
        checks["n_skipped_saves_no_server"] = not (st.get("athenaeum") or {}).get("server") \
            and not (st.get("concordance") or {}).get("server")
        report["both_none"]["quit1"] = s.quit()

        # Finished with everything skipped: done, not asked again. Undo that
        # to see "Don't ask again".
        for rel in ("athenaeum/settings.lua", "concordance/device.lua"):
            path = s.ko_home / "settings" / rel
            if path.exists():
                path.write_text(path.read_text(encoding="utf-8").replace(
                    '["quickstart_done"] = true', '["quickstart_done"] = false'), encoding="utf-8")
        s.start(extra_plugins=(args.concordance,))
        again = w.wait("Set up Athenæum and Concordance", WIZARD_WAIT)
        checks["n_asked_again_until_done"] = bool(again)
        w.tap("Don't ask again")
        time.sleep(1)
        st = w.state()
        checks["n_dont_ask_saved"] = (st.get("athenaeum") or {}).get("quickstart_done") is True \
            and (st.get("concordance") or {}).get("quickstart_done") is True
        report["both_none"]["quit2"] = s.quit()
        s.start(extra_plugins=(args.concordance,))
        s.wait_listing(lambda r: True, "the file browser")
        checks["n_not_asked_after_dont_ask"] = w.none_within(15)
        report["both_none"]["quit3"] = s.quit()
    finally:
        s.close()


def main() -> int:
    global CONCORDANCE
    if "--concordance" in sys.argv:
        i = sys.argv.index("--concordance")
        CONCORDANCE = Path(sys.argv[i + 1])
        del sys.argv[i:i + 2]
    args, zd, fx = harness.setup(harness.EXTRA_COMMANDS, EXTRA)
    args.concordance = CONCORDANCE.resolve()
    report: dict = {}
    checks: dict = {}
    catalog, catalog_url = start_catalog()
    dav_tmp = Path(tempfile.mkdtemp(prefix="athenaeum-dav-"))
    dav_proc, dav_url = None, None
    try:
        athenaeum_only(args, zd, fx, catalog_url, report, checks)
        athenaeum_wrong_password(args, zd, fx, catalog_url, report, checks)
        if shutil.which("rclone") and args.concordance.is_dir():
            dav_proc, dav_url = start_webdav(dav_tmp / "one")
            concordance_only(args, zd, fx, dav_url, dav_tmp / "one", report, checks)
            dav_proc.terminate()
            dav_proc, dav_url = start_webdav(dav_tmp / "two")
            both(args, zd, fx, catalog_url, dav_url, dav_tmp / "two", report, checks)
            both_none(args, zd, fx, report, checks)
        else:
            report["skipped"] = "Concordance scenarios: needs rclone and " + str(args.concordance)
            checks["concordance_scenarios_ran"] = False
    finally:
        catalog.shutdown()
        if dav_proc:
            dav_proc.terminate()
        shutil.rmtree(dav_tmp, ignore_errors=True)

    report["catalog_requests"] = Catalog.log[:40]
    report["checks"] = checks
    report["all_passed"] = bool(checks) and all(checks.values())
    (args.out / "report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False))
    print(json.dumps({"checks": checks, "all_passed": report["all_passed"]}, indent=2))
    return 0 if report["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
