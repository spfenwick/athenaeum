--[[
HTTP GET with Basic auth, like KOReader's OPDS plugin. Blocking: call it
from a subprocess.
]]

local Http = {}

--- The Authorization header's value for a server, or nil without a user
-- name. Made here rather than through LuaSocket's user and password
-- fields: it takes a % in them for an escape and changes the password.
function Http.auth(server)
    if type(server.username) ~= "string" or server.username == "" then return nil end
    local mime = require("mime")
    return "Basic " .. mime.b64(server.username .. ":" .. (server.password or ""))
end

local MAX_REDIRECTS = 5
local REDIRECTS = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }
local PORTS = { http = "80", https = "443" }

-- A URL's scheme (lower case), and its origin: what the login is for.
local function origin(url)
    local parsed = require("socket.url").parse(url) or {}
    local scheme = (parsed.scheme or ""):lower()
    local port = parsed.port
    port = port and port ~= "" and port ~= PORTS[scheme] and ":" .. port or ""
    return scheme, scheme .. "://" .. (parsed.host or ""):lower() .. port
end

-- The URL a redirect leads to, or nil and why it isn't followed.
local function redirectTarget(url, location)
    local target = require("socket.url").absolute(url, (location:gsub("%s", "")))
    local from, to = origin(url), origin(target)
    if not PORTS[to] then return nil, "The server redirected to an address that isn't http or https." end
    if from == "https" and to ~= "https" then
        return nil, "The server redirected from https to http: not followed, as it isn't secure."
    end
    return (target:gsub("^[^:]+", to)) -- LuaSocket knows schemes in lower case only
end

-- The message for a refused login (401 or 403), or nil. r: from request().
local function refused(r)
    if r.code ~= 401 and r.code ~= 403 then return nil end
    if r.login_dropped then
        return "The server redirected to " .. r.origin .. ", where the user name and password aren't sent ("
            .. tostring(r.code) .. "). If that's your library, use its address in the OPDS catalog."
    end
    return "The server refused the user name or password (" .. tostring(r.code) .. ")."
end

-- A GET, with the server's login and KOReader's timeouts (for a file
-- download, or a large page). newSink() gives the sink for each response
-- (nil: give up): called again after a redirect, so a redirect's own body
-- is dropped.
-- Redirects are followed here, not by LuaSocket, which sends the login on
-- to whichever server it's redirected to: once one leaves the first URL's
-- origin (scheme, host and port), the login isn't sent any more.
-- Returns { code, headers, status, as LuaSocket's; origin = the last URL's;
-- login_dropped = true if a redirect left the login behind; redirect_error
-- = why a redirect wasn't followed; block_timeout, total_timeout }.
local function request(server, url, headers, newSink, file)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local r = {}
    if file then
        r.block_timeout, r.total_timeout = socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT
    else
        r.block_timeout, r.total_timeout = socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT
    end
    headers["Authorization"] = Http.auth(server)
    local first = select(2, origin(url))
    r.origin = first
    socketutil:set_timeout(r.block_timeout, r.total_timeout)
    for hop = 0, MAX_REDIRECTS do
        local sink = newSink()
        if not sink then break end
        r.code, r.headers, r.status = socket.skip(1, http.request{
            url = url, method = "GET", headers = headers, sink = sink, redirect = false,
        })
        local location = REDIRECTS[r.code] and type(r.headers) == "table" and r.headers.location
        if not location or location == "" then break end
        if hop == MAX_REDIRECTS then
            r.redirect_error = "The server redirected too many times."
            break
        end
        local target, err = redirectTarget(url, location)
        if not target then
            r.redirect_error = err
            break
        end
        url = target
        r.origin = select(2, origin(url))
        if r.origin ~= first and headers["Authorization"] then
            headers["Authorization"] = nil
            r.login_dropped = true
        end
    end
    socketutil:reset_timeout()
    return r
end

--- Returns body, nil, nil and the response headers (lower-case names), or
-- nil, an error message and "http" (the server answered with an error),
-- "network" (it wasn't reached) or "not_modified" (304, for a conditional
-- request). server: { url, username, password } as in KOReader's OPDS
-- settings. extra_headers: more request headers (If-None-Match...).
function Http.get(server, url, extra_headers)
    local ltn12 = require("ltn12")
    local chunks
    local function newSink()
        chunks = {}
        return ltn12.sink.table(chunks)
    end
    local headers = {
        ["Accept-Encoding"] = "identity",
        ["Accept"] = "application/atom+xml, application/xml;q=0.9, image/*;q=0.8, */*;q=0.5",
    }
    for k, v in pairs(extra_headers or {}) do headers[k] = v end
    local r = request(server, url, headers, newSink)
    local code, status = r.code, r.status
    if code == 200 then return table.concat(chunks), nil, nil, r.headers or {} end
    if code == 304 then return nil, "not modified", "not_modified" end
    -- Without an HTTP status, the server wasn't reached (no network, timeout).
    if type(code) ~= "number" then
        return nil, "Network error: " .. tostring(code or status), "network"
    end
    return nil, r.redirect_error or refused(r) or ("Request failed: " .. tostring(status or code) .. " " .. url), "http"
end

--- True for an error message from Http.get when the server wasn't reached
-- (no network yet, as just after waking up, or a timeout).
function Http.isNetworkError(err)
    return type(err) == "string" and err:find("^Network error:") ~= nil
end

--- Downloads url to path, streaming (books can be large). Returns true, or
-- nil and an error message; on failure path is removed.
function Http.download(server, url, path)
    local ltn12 = require("ltn12")
    local file, ferr
    -- The sink closes the file at the end of a body, but not when there was
    -- none (a connection that failed, a 204).
    local function close()
        if file and io.type(file) == "file" then file:close() end
    end
    -- Opened afresh (emptied) for each response, after a redirect too.
    local function newSink()
        close()
        file, ferr = io.open(path, "wb")
        return file and ltn12.sink.file(file)
    end
    local r = request(server, url, { ["Accept-Encoding"] = "identity" }, newSink, true)
    close()
    if not file then return nil, "Can't write " .. path .. ": " .. tostring(ferr) end
    if r.code == 200 then return true end
    os.remove(path)
    local err = r.redirect_error or refused(r)
    if err then return nil, err end
    local socketutil = require("socketutil")
    local described = socketutil.describe_error
        and socketutil.describe_error(r.code, r.block_timeout, r.total_timeout)
    return nil, described or ("Download failed: " .. tostring(r.status or r.code))
end

--- fetch(url) for Sync.
function Http.fetcher(server)
    return function(url, headers) return Http.get(server, url, headers) end
end

--- fetch, but a request the network failed is tried again once, after wait
-- seconds (default 5): just after waking up, Wi-Fi counts as connected a
-- moment before the server can be reached. Once per job, so a sync while
-- really offline doesn't wait at every request. sleep: for tests.
function Http.retrying(fetch, wait, sleep)
    local left = 1
    return function(url, headers)
        local body, err, kind, resp_headers = fetch(url, headers)
        if kind == "network" and left > 0 then
            left = left - 1
            local logger = require("logger")
            logger.info("Athenaeum: network error, trying again shortly:", err)
            local pause = sleep or require("ffi/util").sleep
            pause(wait or 5)
            return fetch(url, headers)
        end
        return body, err, kind, resp_headers
    end
end

return Http
