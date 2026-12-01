-- luacheck configuration (scripts/test.sh runs it on the plugin and tests).
std = "luajit"
-- KOReader's globals.
globals = { "G_reader_settings", "G_defaults" }
max_line_length = false
ignore = {
    "21[123]/_.*",  -- unused variables named with a leading underscore are deliberate
    "212/self",     -- methods and stubs whose signature KOReader fixes
}
-- Tests reuse names (t, f, books, UIManager...) in their own blocks.
files["tests"] = { ignore = { "4[123]." } }
