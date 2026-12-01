--[[--
Updates the plugin from its GitHub releases (spfenwick/athenaeum), with
athenaeum/support/updatecore.lua.
--]]

local _ = require("gettext")

return require("athenaeum/support/updatecore").new{
    name = "athenaeum",
    title = _("Athenæum"),
    -- In settings/athenaeum/settings.lua, with the plugin's settings.
    settings_key = require("athenaeum/support/settings").UPDATES_KEY,
    settings = function() return require("athenaeum/support/settings").store() end,
    log_prefix = "Athenaeum:",
    repo = "spfenwick/athenaeum",
}
