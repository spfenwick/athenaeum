--[[
Background jobs in a subprocess (syncs, downloads, covers): the child sends
back one table, written with dump() and read back here without letting it
run code.

    local pid, fd = Subprocess.start(function() return { ... } end)
    -- then, polling:
    local done, result = Subprocess.collect(job, "sync result")
]]

local Subprocess = {}

--- Reads a table written with dump(), or nil.
function Subprocess.decode(data, name)
    local chunk = data and data ~= "" and loadstring("return " .. data, name)
    if not chunk then return nil end
    setfenv(chunk, {})
    local ok, res = pcall(chunk)
    return ok and type(res) == "table" and res or nil
end

--- Runs fn in a subprocess and sends back the table it returns. Returns
-- pid and fd, or nil and an error.
function Subprocess.start(fn)
    local ffiutil = require("ffi/util")
    return ffiutil.runInSubProcess(function(_pid, child_fd)
        ffiutil.writeToFD(child_fd, require("dump")(fn()), true)
    end, true)
end

--- Whether job ({ pid, fd }) has finished, and if so its result (nil when
-- it sent none: it died).
function Subprocess.collect(job, name)
    local ffiutil = require("ffi/util")
    if not ffiutil.isSubProcessDone(job.pid) then return false end
    return true, Subprocess.decode(ffiutil.readAllFromFD(job.fd), name)
end

return Subprocess
