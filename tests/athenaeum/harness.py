"""The e2e scripts' harness: KOReader's emulator with ZenOS, its test driver
and athenaeum.koplugin, in a temporary home with a test catalog.

Nothing in the KOReader or ZenOS folders is changed: the runtime is staged
in a temporary folder with symlinks, and settings go to a temporary
KO_HOME. Uses ZenOS's own driver (spec/python) and test-driver plugin,
extended with the commands in DRIVER_EXTENSION (scripts add their own with
setup()).
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import socket
import sys
import tempfile
import time
from pathlib import Path

from PIL import Image, ImageDraw

REPO = Path(__file__).resolve().parents[2]
PLUGIN = REPO / "athenaeum.koplugin"

CLOUD_BOOKS = [
    {
        "id": "0b8f6c1e-1111-4a1a-9c11-000000000001",
        "title": "Cloud Atlas",
        "authors": ["David Mitchell"],
        "series": None,
        "summary": "Six nested stories.",
        "tags": ["Fiction"],
        "language": "en",
        "added": 1_717_200_000,
        "size": 1_234_567,
        "colour": (180, 60, 40),
    },
    {
        "id": "0b8f6c1e-2222-4a1a-9c11-000000000002",
        "title": "Brave Remote World",
        "authors": ["Remote Author"],
        "series": "Remote Series",
        "series_index": 2,
        "summary": "A book that only exists on the server.",
        "tags": ["Fiction", "Classics"],
        "language": "en",
        "added": 1_719_800_000,
        "size": 765_432,
        "colour": (40, 110, 70),
    },
]


def lua_string(text: str) -> str:
    """A Lua string literal: UTF-8 as is, quotes and control characters escaped."""
    out = []
    for ch in text:
        if ch in ('"', "\\"):
            out.append("\\" + ch)
        elif ord(ch) < 32 or ord(ch) == 127:
            out.append("\\%03d" % ord(ch))
        else:
            out.append(ch)
    return '"' + "".join(out) + '"'


def lua(value: object) -> str:
    """A Lua literal for a JSON-like value (None in a dict leaves the key out)."""
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return lua_string(value)
    if isinstance(value, list):
        return "{" + ", ".join(lua(v) for v in value) + "}"
    if isinstance(value, dict):
        return "{" + ", ".join(f"[{lua_string(k)}] = {lua(v)}" for k, v in value.items()
                               if v is not None) + "}"
    raise TypeError(type(value))


def make_cover(path: Path, title: str, colour: tuple[int, int, int]) -> None:
    image = Image.new("RGB", (300, 450), colour)
    draw = ImageDraw.Draw(image)
    draw.rectangle((12, 12, 287, 437), outline=(255, 255, 255), width=4)
    draw.text((30, 200), title, fill=(255, 255, 255))
    draw.text((30, 230), "(cloud)", fill=(255, 255, 255))
    image.save(path, "JPEG", quality=90)


# Driver commands every script has, in the test-driver plugin's dispatch
# (Lua). setup() adds the script's own.
DRIVER_EXTENSION = r"""
    if kind == "athenaeum_state" then
        local windows, banner = {}, false
        for _i, window in ipairs(UIManager._window_stack) do
            local w = window.widget
            if w then
                windows[#windows + 1] = w.name or w.title or tostring(w.id or "?")
                if w._zen_opening_banner then banner = true end
            end
        end
        local ReaderUI = package.loaded["apps/reader/readerui"]
        return { ok = true, last_details = rawget(_G, "__ATHENAEUM_LAST_DETAILS"),
            banner = banner, windows = windows,
            reader_open = ReaderUI ~= nil and ReaderUI.instance ~= nil }
    end
    if kind == "athenaeum_close_top" then
        local top = UIManager._window_stack[#UIManager._window_stack]
        if top and top.widget and not top.widget.covers_fullscreen then
            UIManager:close(top.widget)
            UIManager:forceRePaint()
            return { ok = true }
        end
        return { ok = false, error = "no dialog on top" }
    end
    if kind == "athenaeum_listing" then
        local FileManager = require("apps/filemanager/filemanager")
        local fc = FileManager.instance and FileManager.instance.file_chooser
        if not fc then return { ok = false, error = "file chooser unavailable" } end
        local paths = {}
        for _i, item in ipairs(fc.item_table or {}) do
            if item.is_file then paths[#paths + 1] = item.path end
        end
        return { ok = true, path = fc.path, files = paths,
            cache = fc._zen_last_item_table_cache_result,
            lua_kb = math.floor(collectgarbage("count")) }
    end
    if kind == "athenaeum_quit" then
        UIManager:nextTick(function()
            local FileManager = require("apps/filemanager/filemanager")
            if FileManager.instance then FileManager.instance:onClose() end
            UIManager:quit()
        end)
        return { ok = true }
    end
    if kind == "athenaeum_timings" then
        local Timing = package.loaded["athenaeum/support/timing"]
        local text = Timing.text()
        if params.show then
            UIManager:show(require("ui/widget/textviewer"):new{
                title = "Athenaeum timings", text = text, monospace_font = false })
        end
        return { ok = true, text = text }
    end
    -- The books on screen, the catalog's last job and its numbers.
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
    -- Tells KOReader it's offline, or online again (broadcast: Wi-Fi connected).
    if kind == "cl_set_online" then
        local NetworkMgr = require("ui/network/manager")
        if params.online then
            if NetworkMgr._cl_orig_isConnected then
                NetworkMgr.isConnected = NetworkMgr._cl_orig_isConnected
                NetworkMgr._cl_orig_isConnected = nil
            end
            if params.broadcast then
                UIManager:broadcastEvent(require("ui/event"):new("NetworkConnected"))
            end
        else
            NetworkMgr._cl_orig_isConnected = NetworkMgr._cl_orig_isConnected or NetworkMgr.isConnected
            NetworkMgr.isConnected = function() return false end
        end
        return { ok = true }
    end
    -- A cloud book's details sheet: its buttons, one of them pressed with press.
    if kind == "cl_details_buttons" then
        local Library = package.loaded["athenaeum/library"]
        local rows = Library.detailsButtons(params.id, Library.bookDetails(params.id), function() end)
        local texts = {}
        for r, row in ipairs(rows) do
            for c, b in ipairs(row) do
                table.insert(texts, { row = r, col = c, text = b.text, enabled = b.enabled ~= false })
            end
        end
        if params.press then rows[params.row][params.col].callback() end
        return { ok = true, buttons = texts }
    end
    if kind == "cl_book_state" then
        local Virtual = package.loaded["athenaeum/zenos/virtual"]
        local Library = package.loaded["athenaeum/library"]
        local Downloads = package.loaded["athenaeum/folder/downloads"]
        local file = Library.matched and Library.matched[params.id]
        local details = Library.bookDetails(params.id)
        local lfs = require("libs/libkoreader-lfs")
        local ReaderUI = package.loaded["apps/reader/readerui"]
        -- A cloud book is in Virtual.by_id; once downloaded, it's a matched
        -- file at the same path.
        return { ok = true, cloud_entry = Virtual.by_id[params.id] ~= nil, file = file or false,
            file_mtime = file and lfs.attributes(file, "modification") or false,
            added = details and details.added or false,
            downloading = Downloads.busy(),
            reader_open = ReaderUI ~= nil and ReaderUI.instance ~= nil,
            reader_file = ReaderUI and ReaderUI.instance and ReaderUI.instance.document
                and ReaderUI.instance.document.file or false }
    end
    -- File search: ZenOS's (zen, in path or several roots) or KOReader's.
    -- substring: ZenOS's setting (left as it is by default).
    if kind == "srch" then
        local fm = require("apps/filemanager/filemanager").instance
        local fs = fm.filesearcher
        local FileSearcher = require("apps/filemanager/filemanagerfilesearcher")
        if fs.booklist_menu then fs.booklist_menu.close_callback() end
        local cfg = require("config/manager").get()
        if params.substring ~= nil then
            cfg.search = cfg.search or {}
            cfg.search.substring = params.substring
        end
        cfg.features.search = params.zen
        FileSearcher.search_string = params.query
        FileSearcher.search_hash = nil
        fs.include_subfolders = true
        fs.case_sensitive = false
        fs.use_patterns = false
        fs.include_metadata = true
        if params.roots then
            fs._zen_search_paths = params.roots
            FileSearcher.search_path = params.roots[1]
        elseif params.zen then
            -- As ZenOS's search dialog sets them (its getList searches each).
            fs._zen_search_paths = { params.path }
            FileSearcher.search_path = params.path
        else
            fs._zen_search_paths = nil
            FileSearcher.search_path = params.path
        end
        require("ui/trapper"):wrap(function() fs:doSearch() end)
        return { ok = true }
    end
    if kind == "srch_results" then
        local fs = require("apps/filemanager/filemanager").instance.filesearcher
        local menu = fs.booklist_menu
        local Virtual = package.loaded["athenaeum/zenos/virtual"]
        local out = {}
        if menu then
            for _i, item in ipairs(menu.item_table or {}) do
                out[#out + 1] = { path = item.path, cloud = Virtual.isVirtual(item.path),
                    title = item.doc_props and item.doc_props.display_title or false }
            end
        end
        local Guard = package.loaded["athenaeum/support/guard"]
        local top = UIManager._window_stack[#UIManager._window_stack]
        local w = top and top.widget
        return { ok = true, open = menu ~= nil, items = out, search_ok = Guard.ok("search"),
            status = Guard.statusText(), top_text = w and (w.text or (w[1] and w[1].text)) or false }
    end
    if kind == "srch_tap" then
        local menu = require("apps/filemanager/filemanager").instance.filesearcher.booklist_menu
        for _i, item in ipairs(menu.item_table) do
            if item.path == params.path then menu:onMenuSelect(item) return { ok = true } end
        end
        return { ok = false }
    end
"""

# A Kobo Forma's screen, for Session.start's env_overrides.
FORMA = {"EMULATE_READER_W": "1440", "EMULATE_READER_H": "1920", "EMULATE_READER_DPI": "300"}


def setup(*extensions: str, catalog: bool = False):
    """An e2e script's start: parses its arguments (--koreader, --zenos, --out,
    --keep, and --catalog when asked for), makes --out, loads ZenOS's test
    driver and fixtures (its spec/python), and adds the script's driver
    commands (extensions) to DRIVER_EXTENSION. Returns args, the driver
    module and the fixtures module."""
    global DRIVER_EXTENSION
    parser = argparse.ArgumentParser()
    parser.add_argument("--koreader", type=Path, required=True,
                        help="a KOReader emulator's koreader folder")
    parser.add_argument("--zenos", type=Path, required=True, help="a ZenOS checkout")
    if catalog:
        parser.add_argument("--catalog", type=Path, required=True,
                            help="catalog.json from catalog_snapshot.py")
    parser.add_argument("--out", type=Path, required=True, help="where reports and screenshots go")
    parser.add_argument("--keep", action="store_true", help="keep the temporary KOReader home")
    args = parser.parse_args()
    args.koreader, args.zenos = args.koreader.resolve(), args.zenos.resolve()
    args.out.mkdir(parents=True, exist_ok=True)
    sys.path.insert(0, str(args.zenos / "spec/python"))
    import fixtures  # noqa: E402 (ZenOS's spec/python)
    import zen_driver  # noqa: E402
    DRIVER_EXTENSION += "".join(extensions)
    return args, zen_driver, fixtures


def stage_runtime(koreader: Path, zenos: Path, driver_plugin: Path, root: Path,
                  include_plugin: bool = True, extra_plugins: tuple[Path, ...] = ()) -> Path:
    """A KOReader runtime under root: KOReader's files linked, ZenOS and the
    test driver (with DRIVER_EXTENSION) copied, the plugin linked, and any
    extra_plugins (plugin folders, such as concordance.koplugin) linked."""
    runtime = root / "runtime"
    runtime.mkdir()
    for item in koreader.iterdir():
        if item.name != "plugins":
            (runtime / item.name).symlink_to(item)
    plugins = runtime / "plugins"
    plugins.mkdir()
    for item in (koreader / "plugins").iterdir():
        if item.name not in ("zenos.koplugin", "zen_ui.koplugin", "zen_ui_test_driver.koplugin",
                             "athenaeum.koplugin", *(p.name for p in extra_plugins)):
            (plugins / item.name).symlink_to(item)
    shutil.copytree(zenos, plugins / "zenos.koplugin",
                    ignore=shutil.ignore_patterns(".git", "spec", "dist", ".luarocks"))
    shutil.copytree(driver_plugin, plugins / "zen_ui_test_driver.koplugin")
    driver_main = plugins / "zen_ui_test_driver.koplugin" / "main.lua"
    marker = '    return { ok = false, error = "unknown command" }\n'
    source = driver_main.read_text(encoding="utf-8")
    if source.count(marker) != 1:
        raise RuntimeError("can't extend the ZenOS test driver: its command dispatch changed")
    driver_main.write_text(source.replace(marker, DRIVER_EXTENSION + marker), encoding="utf-8")
    if include_plugin:
        (plugins / "athenaeum.koplugin").symlink_to(PLUGIN)
    for extra in extra_plugins:
        (plugins / extra.name).symlink_to(extra.resolve())
    return runtime


def stage_library(root: Path, zen_fixtures) -> tuple[Path, list[Path]]:
    """A library folder with two local EPUBs (Alpha, Zulu)."""
    library = root / "library"
    library.mkdir()
    cover = root / "local-cover.png"
    Image.new("RGB", (60, 90), (32, 96, 192)).save(cover)
    cover_bytes = cover.read_bytes()
    local = []
    for index, title in enumerate(["Alpha", "Zulu"], start=1):
        path = library / f"{title}.epub"
        zen_fixtures._write_zip(path, zen_fixtures._epub_members(title, "Local Series", index,
                                                                 cover_bytes))
        local.append(path)
    return library, local


def texts(node: object, out: list[str]) -> list[str]:
    """Every text and title in a visible_ui tree."""
    if isinstance(node, dict):
        for key, value in node.items():
            if key in ("text", "title") and isinstance(value, str) and value.strip():
                out.append(value)
            else:
                texts(value, out)
    elif isinstance(node, list):
        for child in node:
            texts(child, out)
    return out


def wait_for(predicate, timeout: float, what: str):
    """predicate()'s first true value, polled until timeout."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        last = predicate()
        if last:
            return last
        time.sleep(0.25)
    raise TimeoutError(f"timed out waiting for {what}")


def small_catalog(names: list[str]) -> list[dict]:
    """Test books by title: CLOUD_BOOKS, and "Third Cloud Book"."""
    by_name = {b["title"]: b for b in CLOUD_BOOKS}
    by_name["Third Cloud Book"] = {
        "id": "0b8f6c1e-3333-4a1a-9c11-000000000003", "title": "Third Cloud Book",
        "authors": ["New Author"], "summary": "Added by a sync.", "tags": ["Fiction"],
        "language": "en", "added": 1_730_000_000, "size": 100_000, "colour": (60, 60, 160),
    }
    return [dict(by_name[n]) for n in names]


def cloud_path(library: Path, book: dict) -> str:
    """Where the plugin lists a test book: at its file name, "Author, Author
    - Title.epub" (Downloads.baseStem). Right for the test books, whose
    names hold no characters a file name can't and don't clash."""
    name = book.get("title") or book["id"]
    if book.get("authors"):
        name = ", ".join(book["authors"]) + " - " + name
    return f"{library}/{name}.epub"


def write_fixture(path: Path, library: Path, books: list[dict], covers: Path,
                  shared_cover: Path | None = None) -> list[str]:
    """Writes the test catalog (settings/athenaeum/fixture.lua), with a cover
    for each book (its colour's, or shared_cover). Returns the books' paths."""
    covers.mkdir(parents=True, exist_ok=True)
    out = []
    for book in books:
        book = dict(book)
        colour = book.pop("colour", None)
        if shared_cover is not None:
            book["cover"] = str(shared_cover)
        elif colour is not None:
            cover = covers / f"{book['id']}.jpg"
            if not cover.exists():
                make_cover(cover, book["title"], colour)
            book["cover"] = str(cover)
        if book.get("cover"):
            with Image.open(book["cover"]) as image:
                book["cover_w"], book["cover_h"] = image.size
        out.append(book)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("return " + lua({"library_dir": str(library), "books": out}) + "\n",
                    encoding="utf-8")
    return [cloud_path(library, b) for b in out]


class Session:
    """One KOReader home, which may be launched several times."""

    def __init__(self, args, zd, fx, name: str):
        self.args, self.zd, self.name = args, zd, name
        self.tmp = Path(tempfile.mkdtemp(prefix=f"athenaeum-{name}-"))
        self.ko_home = self.tmp / "home"
        self.ko_home.mkdir()
        self.library, self.local = stage_library(self.tmp, fx)
        self.fixture = self.ko_home / "settings" / "athenaeum" / "fixture.lua"
        self.covers = self.tmp / "covers"
        self.process = None
        self.launches = 0

    def set_fixture(self, books: list[dict], shared_cover: Path | None = None) -> list[str]:
        return write_fixture(self.fixture, self.library, books, self.covers, shared_cover)

    def start(self, include_plugin: bool = True, initialize_settings: bool | None = None,
              env_overrides: dict | None = None, extra_plugins: tuple[Path, ...] = ()) -> None:
        """Launches KOReader. initialize_settings: let the driver write its
        default settings (by default only at the first launch); False keeps
        those written by write_server_settings."""
        self.launches += 1
        if initialize_settings is None:
            initialize_settings = self.launches == 1
        runtime_root = self.tmp / f"rt{self.launches}"
        runtime_root.mkdir()
        self.runtime = stage_runtime(
            self.args.koreader, self.args.zenos,
            self.args.zenos / "spec/python/zen_ui_test_driver.koplugin", runtime_root,
            include_plugin=include_plugin, extra_plugins=extra_plugins)
        self.socket = self.tmp / f"driver{self.launches}.sock"
        self.started_at = time.monotonic()
        extra = {"env_overrides": env_overrides} if env_overrides else {}
        self.process = self.zd.launch(self.runtime, self.ko_home, self.socket,
                                      library_dir=self.library,
                                      initialize_settings=initialize_settings, **extra)
        self.zd.wait_for_socket(self.socket, timeout=60)
        self.driver = self.zd.ZenDriver(self.socket)

    def cmd(self, kind: str, **params) -> dict:
        # ZenOS's driver gives up after 10 s; a big listing can take longer.
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(300)
            client.connect(str(self.socket))
            client.sendall((json.dumps({"type": kind, "params": params}) + "\n").encode())
            line = client.makefile("r", encoding="utf-8").readline()
        return json.loads(line)

    def rss_mb(self) -> float | None:
        try:
            for line in Path(f"/proc/{self.process.pid}/status").read_text().splitlines():
                if line.startswith("VmRSS:"):
                    return round(int(line.split()[1]) / 1024, 1)
        except OSError:
            return None
        return None

    def listing(self) -> dict:
        return self.cmd("athenaeum_listing")

    def wait_listing(self, predicate, what: str, timeout: float = 90) -> dict:
        return wait_for(lambda: (lambda r: r if r.get("ok") and predicate(r) else None)(
            self.listing()), timeout, what)

    def shot(self, label: str) -> str:
        path = self.args.out / f"{self.name}-{label}.png"
        time.sleep(0.5)
        self.cmd("screenshot", output=str(path))
        return str(path)

    def quit(self, settle: float = 4.0) -> dict:
        time.sleep(settle)  # ZenOS saves cached listings 2 s after building them
        try:
            self.cmd("athenaeum_quit")
        except ValueError:
            pass  # the driver flushes pending UI work, so KOReader quits before replying
        try:
            self.process.wait(timeout=20)
            graceful = True
        except Exception:  # noqa: BLE001
            self.zd.stop(self.process)
            graceful = False
        return {"graceful": graceful}

    def close(self) -> None:
        if self.process and self.process.poll() is None:
            self.zd.stop(self.process)
        if not self.args.keep:
            shutil.rmtree(self.tmp, ignore_errors=True)


def server_from_env() -> dict:
    """The real catalog to sync with, from CL_URL, CL_USER and CL_PASS."""
    return {"title": "My eBooks", "url": os.environ["CL_URL"],
            "username": os.environ["CL_USER"], "password": os.environ["CL_PASS"]}


def write_server_settings(s: Session, server: dict, **shared) -> None:
    """Settings for a run against a real catalog: the server in KOReader's
    OPDS catalogs (with its password), the plugin's catalog and folder
    (settings/athenaeum/: shared.lua and settings.lua, see
    support/settings.lua), more shared settings (badges...) as keywords,
    and ZenOS's updater off. Start the session with
    initialize_settings=False to keep them."""
    settings = s.ko_home / "settings"
    (settings / "ZenOS").mkdir(parents=True, exist_ok=True)
    (settings / "ZenOS" / "config.lua").write_text("return { updater = { update_auto_check = false } }\n")
    (settings / "opds.lua").write_text("return " + lua({"servers": [server]}) + "\n")
    (settings / "athenaeum").mkdir(parents=True, exist_ok=True)
    (settings / "athenaeum" / "settings.lua").write_text(
        "return " + lua({"folder": str(s.library)}) + "\n")
    (settings / "athenaeum" / "shared.lua").write_text("return " + lua({
        "server": {"url": server["url"], "username": server["username"]}, **shared}) + "\n")
    (s.ko_home / "settings.reader.lua").write_text("return " + lua({"home_dir": str(s.library)}) + "\n")


def summary(listing: dict, expected: list[str], unexpected: list[str]) -> dict:
    """What a listing shows of the books expected, and of those that shouldn't be there."""
    files = set(listing.get("files") or [])
    return {
        "cache": (listing.get("cache") or {}).get("cache"),
        "elapsed_ms": round((listing.get("cache") or {}).get("elapsed_ms") or 0, 1),
        "has_expected": all(p in files for p in expected),
        "missing": [p.rsplit("/", 1)[-1] for p in expected if p not in files],
        "stale_present": [p.rsplit("/", 1)[-1] for p in unexpected if p in files],
        "files": len(files),
    }


def finish(args, report: dict, checks: dict, brief: bool = False) -> int:
    """An e2e script's end: adds checks to the report, writes it to
    report.json in --out and prints it (brief: only the checks). Returns the
    exit code: 0 if every check passed, and there were any."""
    report["checks"] = checks
    report["all_passed"] = bool(checks) and all(checks.values())
    (args.out / "report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    shown = {"checks": checks, "all_passed": report["all_passed"]} if brief else report
    print(json.dumps(shown, indent=2))
    return 0 if report["all_passed"] else 1
