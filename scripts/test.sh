#!/bin/sh
# Athenæum's quick tests: syntax, lint (luacheck, when installed), the
# updater, the settings files.
# The rest need a KOReader emulator build: tests/athenaeum/run_tests.sh
set -eu

repo_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
lua_bin=${LUA:-}
if [ -z "$lua_bin" ]; then
    lua_bin=$(command -v luajit || command -v lua || true)
fi
if [ -z "$lua_bin" ]; then
    echo "Lua 5.1 or LuaJIT is required (or set LUA=/path/to/interpreter)." >&2
    exit 1
fi

cd "$repo_dir"
"$lua_bin" tests/check_lua_syntax.lua \
    athenaeum.koplugin/_meta.lua \
    athenaeum.koplugin/main.lua \
    athenaeum.koplugin/athenaeum/*.lua \
    athenaeum.koplugin/athenaeum/*/*.lua
if command -v luacheck >/dev/null 2>&1; then
    luacheck --quiet .
else
    echo "luacheck isn't installed: lint skipped (CI runs it)." >&2
fi
"$lua_bin" tests/test_updatecore.lua
"$lua_bin" tests/test_athenaeum_settings.lua
