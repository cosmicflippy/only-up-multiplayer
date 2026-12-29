-- ============================================================================
--  Only Up! Multiplayer: starter
--
--  Looks for a newer version of the mod, then starts the newest one on this PC.
--  The mod itself is in versions\<number>\. This file is not changed by updates,
--  so a faulty update can't stop the next one from arriving.
--
--    source.txt    where updates come from (a GitHub page)
--    current.txt   number of the version in use
--    bad.txt       a version that failed to start here, which is skipped
--    log_update.txt   what happened
--
--  Without internet, or if anything goes wrong, the version already here is used.
-- ============================================================================
local src = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("/", "\\")
local ROOT = src:match("^(.*\\)[Ss]cripts\\[^\\]+$") or "ue4ss\\Mods\\OnlyUpMultiplayer\\"
local VERSIONS, DOWNLOAD = ROOT .. "versions\\", ROOT .. "download\\"
local LONGEST_LOG = 500000     -- bytes

local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end
local function write(path, text)
    local f, err = io.open(path, "wb")
    if not f then error("can't write " .. path .. ": " .. tostring(err)) end
    f:write(text)
    f:close()
end

-- Logs from earlier days are kept, but not for ever.
for _, name in ipairs({ "update", "idle", "host", "join" }) do
    local path = ROOT .. "log_" .. name .. ".txt"
    local f = io.open(path, "rb")
    if f then
        local size = f:seek("end")
        f:close()
        if size > LONGEST_LOG then
            os.remove(path .. ".old")
            os.rename(path, path .. ".old")
        end
    end
end

local function log(text)
    print("[OnlyUpMultiplayer] " .. text .. "\n")
    local f = io.open(ROOT .. "log_update.txt", "a")
    if f then f:write(os.date("%Y-%m-%d %H:%M:%S  "), text, "\n") f:close() end
end

local function numberIn(name) return tonumber((read(ROOT .. name) or ""):match("^%s*(%d+)")) end

-- Every file of a version must at least be readable Lua before it is used.
local function complete(folder)
    local list = read(folder .. "files.txt")
    if not list or not list:find("app.lua", 1, true) then return false, "files.txt is missing or wrong" end
    for name in list:gmatch("[^\r\n]+") do
        if name:match("%.lua$") then
            local ok, err = loadfile(folder .. name)
            if not ok then return false, err end
        elseif not read(folder .. name) then return false, name .. " is missing" end
    end
    return true
end

-- Runs update.cmd, which does the downloading with Windows' own tools.
local function run(current, ...)
    local parts = { VERSIONS .. current .. "\\update.cmd", ... }
    for i, p in ipairs(parts) do parts[i] = '"' .. p .. '"' end
    local ok, _, code = os.execute('"' .. table.concat(parts, " ") .. '"')
    return ok == true, code
end

local function update(current)
    local source = (read(ROOT .. "source.txt") or ""):match("^%s*(%S+)")
    if not source then log("no update page is set, so updates are off") return end
    -- The second form is only this PC itself, for testing.
    if not source:match("^https://github%.com/[%w%-]+/[%w%-%._]+/releases/latest/download$") and not source:match("^http://127%.0%.0%.1:%d+$") then
        log("source.txt is not a GitHub page, so updates are off")
        return
    end
    local work = DOWNLOAD:sub(1, -2)
    local ok, code = run(current, "check", source, work)
    if not ok then log("could not look for updates (" .. tostring(code) .. "), using version " .. current) return end
    local latest, hash = (read(DOWNLOAD .. "latest.txt") or ""):match("^%s*(%d+)%s+(%x+)%s*$")
    latest = tonumber(latest)
    if not latest or #hash ~= 64 then log("the update page gave an unexpected answer, using version " .. current) return end
    if latest <= current then log("version " .. current .. " is up to date") return end
    if latest == numberIn("bad.txt") then log("version " .. latest .. " did not work here before, using version " .. current) return end

    ok, code = run(current, "get", source, work, hash)
    if not ok then log("version " .. latest .. " could not be downloaded (" .. tostring(code) .. "), using version " .. current) return end
    local fine, why = complete(DOWNLOAD .. "new\\")
    if not fine then log("version " .. latest .. " is damaged: " .. tostring(why)) return end
    ok, code = run(current, "place", work, VERSIONS .. latest)
    if not ok or not complete(VERSIONS .. latest .. "\\") then log("version " .. latest .. " could not be put in place (" .. tostring(code) .. ")") return end
    write(ROOT .. "previous.txt", tostring(current))
    write(ROOT .. "current.txt", tostring(latest))
    log("updated from version " .. current .. " to " .. latest)
end

local current = numberIn("current.txt")
if not current then log("current.txt is missing. Run the installer again") return end
local ok, err = pcall(update, current)
if not ok then log("ERROR while updating: " .. tostring(err)) end
current = numberIn("current.txt") or current

local folder = VERSIONS .. current .. "\\"
package.path = folder .. "?.lua;" .. package.path
local started, problem = pcall(function()
    local app, why = loadfile(folder .. "app.lua")
    if not app then error(why) end
    app(ROOT, folder, current)
end)
if started then log("version " .. current .. " started") return end

log("ERROR: version " .. current .. " did not start: " .. tostring(problem))
local before = numberIn("previous.txt")
if before and before ~= current and complete(VERSIONS .. before .. "\\") then
    write(ROOT .. "bad.txt", tostring(current))
    write(ROOT .. "current.txt", tostring(before))
    log("going back to version " .. before .. ". Start the game again")
end
