--- Updates the plugin itself from its GitHub repository.

local Archiver = require("ffi/archiver")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")

local Updater = {
    -- The version of the last push, and the repository as it is there.
    META_URL = "https://raw.githubusercontent.com/Jefik/koreader-hayabiki/main/hayabiki.koplugin/_meta.lua",
    ZIP_URL = "https://github.com/Jefik/koreader-hayabiki/archive/refs/heads/main.zip",
    FOLDER = "hayabiki.koplugin",
}

--- The version in the text of a _meta.lua, which is only read, not run.
function Updater.version(text)
    return type(text) == "string" and text:match('version%s*=%s*"(%d[%d%.]*)"') or nil
end

local function write(path, data)
    local file, err = io.open(path, "wb")
    if not file then return nil, err end
    local ok
    ok, err = file:write(data)
    local closed, close_err = file:close()
    if ok and closed then return true end
    return nil, err or close_err
end

-- The plugin's folder of the zip, wherever it is inside.
local function extract(zip, dir)
    local reader = Archiver.Reader:new()
    if not reader:open(zip) then return nil, reader.err end
    local files, err = {}, nil
    for entry in reader:iterate() do
        local path = ("/" .. entry.path):match("/" .. Updater.FOLDER:gsub("%p", "%%%0") .. "/(.+)$")
        if path and entry.mode == "file" then
            if ("/" .. path .. "/"):find("/../", 1, true) then
                err = "unexpected path in the zip"
                break
            end
            local data = tonumber(entry.size) == 0 and "" or reader:extractToMemory(entry.index)
            local ok
            for parent in path:gmatch("()/") do lfs.mkdir(dir .. "/" .. path:sub(1, parent - 1)) end
            if data then ok, err = write(dir .. "/" .. path, data) end
            if not ok then
                err = err or reader.err or "damaged zip"
                break
            end
            files[path] = data
        end
    end
    reader:close()
    if err then return nil, err end
    return files
end

local function remove(path)
    if lfs.attributes(path) then ffiUtil.purgeDir(path) end
end

--- Unpacks the plugin of the zip beside the one in dir. Returns its version, or nil and an error.
function Updater.unpack(zip, dir)
    local new = dir .. ".new"
    remove(new)
    local ok, err = lfs.mkdir(new)
    if not ok then return nil, err end
    local files
    files, err = extract(zip, new)
    local version = files and Updater.version(files["_meta.lua"])
    if files and not (version and files["main.lua"]) then err = "the zip does not have the plugin" end
    for path, data in pairs(files or {}) do
        if path:find("%.lua$") and not loadstring(data) then err = "damaged file: " .. path end
    end
    if not err then return version end
    remove(new)
    return nil, err
end

--- Puts what unpack() left in place of the plugin in dir, which stays as it was if that fails.
function Updater.replace(dir)
    local new, old = dir .. ".new", dir .. ".old"
    remove(old)
    local ok, err = os.rename(dir, old)
    if ok then
        ok, err = os.rename(new, dir)
        if not ok then os.rename(old, dir) end
    end
    remove(new)
    remove(old)
    return ok, err
end

return Updater
