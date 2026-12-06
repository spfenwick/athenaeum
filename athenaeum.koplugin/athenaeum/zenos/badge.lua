--[[
Cover badges, in a circle on the bottom-right corner of the cover:
- cloud: a cloud on books that are only in the online library (default on);
  it shows only that the book is in the cloud, not its reading status (ZenOS
  shows that in its own status badge);
- downloaded: a check mark on downloaded books that are in the catalog
  (default off);
- noncloud: a crossed-out cloud on books in the library folder that aren't
  in the catalog (default off).

ZenOS paints them: the book source's badge(path) (see
athenaeum/zenos/zenos_source.lua) gives Badge.icon(Badge.kind(path)), and ZenOS
draws that icon in its badge colours wherever it draws the book's cover.
Views ZenOS doesn't draw (KOReader's plain list, its own lists) show no
badge.

An icon pack can replace a badge's icon: ZenOS draws a pack's
"athenaeum.badge.<kind>.svg" (or .png) instead, the kind being the badge's
name above.
]]

local Badge = {
    downloaded_enabled = false,
    cloud_enabled = true,
    noncloud_enabled = false,
    isDownloaded = nil, -- function(path) -> true for downloaded books in the catalog
    isCloud = nil,    -- function(path) -> true for cloud-only books
    isNonCloud = nil, -- function(path) -> true for local books not in the catalog
}

-- The plugin's own cloud icons (KOReader has none), in the plugin's folder:
-- the one above athenaeum/ (this file is in athenaeum/zenos/).
local ICONS = (debug.getinfo(1, "S").source:match("^@(.*)/athenaeum/[^/]+/[^/]*$") or ".") .. "/icons/"
local CLOUD_ICON = ICONS .. "cloud.svg"
local KIND_ICONS = {
    cloud = CLOUD_ICON,
    downloaded = ICONS .. "check.svg",
    noncloud = ICONS .. "cloud-off.svg",
}

--- Which badge a path gets: "cloud", "downloaded", "noncloud" or nil.
function Badge.kind(path)
    if Badge.cloud_enabled and Badge.isCloud and Badge.isCloud(path) then return "cloud" end
    if Badge.downloaded_enabled and Badge.isDownloaded and Badge.isDownloaded(path) then return "downloaded" end
    if Badge.noncloud_enabled and Badge.isNonCloud and Badge.isNonCloud(path) then return "noncloud" end
end

--- The SVG file for a badge kind (from Badge.kind).
function Badge.icon(kind)
    return KIND_ICONS[kind] or CLOUD_ICON
end

return Badge
