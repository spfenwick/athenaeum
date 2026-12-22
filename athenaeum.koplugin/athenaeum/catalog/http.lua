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

-- The message for a refused login (401 or 403), or nil. moved_to: where the
-- login wasn't sent (see request), if a link or redirect led there.
local function refused(code, moved_to)
    if code ~= 401 and code ~= 403 then return nil end
    if moved_to then
        return "The catalog led to " .. moved_to .. ", which wants a login (" .. tostring(code)
            .. "). The user name and password are only sent to the catalog's own address: if this is"
            .. " your server, use that address in the OPDS catalog."
    end
    return "The server refused the user name or password (" .. tostring(code) .. ")."
end

local REDIRECTS = { [301] = true, [302] = true, [303] = true, [307] = true, [308] = true }
local MAX_REDIRECTS = 5
local PORTS = { http = "80", https = "443" }

-- A URL's scheme, and its origin ("https://host:443"): a login is only sent
-- to the origin it's for.
local function origin(url)
    local parsed = require("socket.url").parse(url) or {}
    local scheme = (parsed.scheme or ""):lower()
    local port = parsed.port
    if not port or port == "" then port = PORTS[scheme] or "" end
    return scheme, scheme .. "://" .. (parsed.host or ""):lower() .. ":" .. port
end

-- The address to ask for a catalog's link or redirect. One to http on the host of an
-- https catalog is taken for the catalog itself, whatever its port: a server
-- behind a reverse proxy that doesn't know its public address writes such
-- addresses. It's asked at the catalog's own scheme and port, so the login is
-- never sent over http, nor to another port.
local function catalogUrl(server, url)
    local socket_url = require("socket.url")
    url = url:gsub("^%a[%w+.-]*:", string.lower) -- LuaSocket only knows lower-case schemes
    local link, catalog = socket_url.parse(url), socket_url.parse(server.url or "")
    if not (link and catalog and link.host and catalog.host) then return url end
    if link.scheme ~= "http" or (catalog.scheme or ""):lower() ~= "https"
        or link.host:lower() ~= catalog.host:lower() then
        return url
    end
    return socket_url.build{ scheme = "https", host = catalog.host, port = catalog.port,
        path = link.path, params = link.params, query = link.query }
end

-- Where a redirect from url leads, or nil and why it isn't followed.
local function redirectTarget(server, url, location)
    local target = catalogUrl(server, require("socket.url").absolute(url, location))
    local scheme = origin(target)
    if not PORTS[scheme] then return nil, "Refused a redirect to an address that isn't http or https." end
    if origin(url) == "https" and scheme ~= "https" then
        return nil, "Refused a redirect from https to http, which isn't secure."
    end
    return target
end

-- One GET, with KOReader's timeouts (for a file download, or a large page).
-- The server's login is only sent to the catalog's own scheme, host and port:
-- a catalog can link anywhere. Redirects are followed here, not by LuaSocket:
-- it sends the login on to wherever they lead. Here it's left out from the
-- first redirect to another origin on. new_sink() gives the
-- sink for each request, so a redirect's own page doesn't end up in the
-- result; it may return nil and an error.
-- Returns LuaSocket's code (or an error message), headers and status, and
-- { block_timeout, total_timeout (those used), moved_to (the other origin,
-- without the login), refused (why a redirect wasn't followed) }.
local function request(server, url, extra_headers, new_sink, file)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local headers = {}
    for k, v in pairs(extra_headers) do headers[k] = v end
    local info = {}
    url = catalogUrl(server, url)
    local scheme, first = origin(url)
    if not PORTS[scheme] then
        info.refused = "Not a web address: " .. url .. "\nThe catalog's address in KOReader's OPDS catalog"
            .. " must start with http:// or https://."
        return nil, nil, nil, info
    end
    local _scheme2, own = origin(server.url or "")
    local auth = Http.auth(server)
    if first == own then
        headers["Authorization"] = auth
    elseif auth then
        info.moved_to = first
    end
    if file then
        info.block_timeout, info.total_timeout = socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT,
            socketutil.FILE_TOTAL_TIMEOUT)
    else
        info.block_timeout, info.total_timeout = socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT,
            socketutil.LARGE_TOTAL_TIMEOUT)
    end
    local code, resp_headers, status
    local redirects = 0
    while true do
        local sink, serr = new_sink()
        if not sink then
            code, resp_headers, status = serr, nil, nil
            break
        end
        code, resp_headers, status = socket.skip(1, http.request{
            url = url, method = "GET", headers = headers, sink = sink, redirect = false,
        })
        local location = REDIRECTS[code] and resp_headers and resp_headers.location
        location = location and location:gsub("%s", "") or ""
        if location == "" then break end
        if redirects >= MAX_REDIRECTS then
            info.refused = "Too many redirects."
            break
        end
        redirects = redirects + 1
        local target, why = redirectTarget(server, url, location)
        if not target then
            info.refused = why
            break
        end
        local _scheme3, from = origin(url)
        local _scheme4, to = origin(target)
        if from ~= to and headers["Authorization"] then
            headers["Authorization"] = nil
            info.moved_to = to
        end
        url = target
    end
    socketutil:reset_timeout()
    return code, resp_headers, status, info
end

--- Returns body, nil, nil and the response headers (lower-case names), or
-- nil, an error message and "http" (the server answered with an error),
-- "network" (it wasn't reached) or "not_modified" (304, for a conditional
-- request). server: { url, username, password } as in KOReader's OPDS
-- settings. extra_headers: more request headers (If-None-Match...).
function Http.get(server, url, extra_headers)
    local ltn12 = require("ltn12")
    local chunks
    local headers = {
        ["Accept-Encoding"] = "identity",
        ["Accept"] = "application/atom+xml, application/xml;q=0.9, image/*;q=0.8, */*;q=0.5",
    }
    for k, v in pairs(extra_headers or {}) do headers[k] = v end
    local code, resp_headers, status, info = request(server, url, headers, function()
        chunks = {}
        return ltn12.sink.table(chunks)
    end)
    if code == 200 then return table.concat(chunks), nil, nil, resp_headers or {} end
    if code == 304 then return nil, "not modified", "not_modified" end
    if info.refused then return nil, info.refused, "http" end
    -- Without an HTTP status, the server wasn't reached (no network, timeout).
    if type(code) ~= "number" then
        return nil, "Network error: " .. tostring(code or status), "network"
    end
    return nil, refused(code, info.moved_to) or ("Request failed: " .. tostring(status or code) .. " " .. url), "http"
end

--- True for an error message from Http.get when the server wasn't reached
-- (no network yet, as just after waking up, or a timeout).
function Http.isNetworkError(err)
    return type(err) == "string" and err:find("^Network error:") ~= nil
end

--- Downloads url to path, streaming (books can be large). Returns true, or
-- nil and an error message; on failure path is removed.
function Http.download(server, url, path)
    local file, write_error
    local function close()
        if not file then return true end
        local ok, err = file:close()
        file = nil
        return ok, err
    end
    -- Opened again (emptied) for each request: a redirect has a page too.
    local function newSink()
        close()
        local err
        file, err = io.open(path, "wb")
        if not file then
            write_error = err
            return nil, err
        end
        return function(chunk)
            if not chunk then return 1 end -- closed below, whether or not it all came
            local ok, werr = file:write(chunk)
            if ok then return 1 end
            write_error = werr
            return nil, werr
        end
    end
    local code, _headers, status, info = request(server, url, { ["Accept-Encoding"] = "identity" }, newSink, true)
    local closed, cerr = close()
    if not closed then write_error = write_error or cerr end
    if code == 200 and not write_error then return true end
    os.remove(path)
    if write_error then return nil, "Can't write " .. path .. ": " .. tostring(write_error) end
    if info.refused then return nil, info.refused end
    local login = refused(code, info.moved_to)
    if login then return nil, login end
    local socketutil = require("socketutil")
    local described = socketutil.describe_error
        and socketutil.describe_error(code, info.block_timeout, info.total_timeout)
    return nil, described or ("Download failed: " .. tostring(status or code))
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
