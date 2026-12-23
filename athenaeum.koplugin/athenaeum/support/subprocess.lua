--[[
Background jobs in a subprocess (syncs, downloads, covers): the child sends
back one table, written with dump() and read back here without letting it
run code.

    Subprocess.run(function() return { ... } end, {
        name = "sync result", interval = 1, on_done = function(result) ... end,
    })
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

--- Runs fn in a subprocess, looks every interval seconds whether it has
-- finished, then calls on_done(result) in the UI process: the table fn
-- returned, { error = message } if fn failed, or nil if the subprocess died.
-- opts: { name (of the result, for errors), interval, on_done }. The checks
-- and on_done run under Guard's "jobs". Returns true, or nil and an error if
-- it couldn't be started (on_done isn't called then).
-- The result goes through a pipe that's only read once the subprocess has
-- ended: more than the pipe holds (64 KB) would never finish.
function Subprocess.run(fn, opts)
    local UIManager = require("ui/uimanager")
    local pid, fd = Subprocess.start(function()
        local ok, result = pcall(fn)
        return ok and result or { error = tostring(result) }
    end)
    if not pid then return nil, tostring(fd) end
    local job = { pid = pid, fd = fd }
    local poll
    poll = require("athenaeum/support/guard").task("jobs", function()
        local done, result = Subprocess.collect(job, opts.name)
        if not done then
            UIManager:scheduleIn(opts.interval, poll)
            return
        end
        opts.on_done(result)
    end)
    UIManager:scheduleIn(opts.interval, poll)
    return true
end

return Subprocess
