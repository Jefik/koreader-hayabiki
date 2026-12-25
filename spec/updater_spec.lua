local H = require("helper")
local Updater = require("hayabiki/updater")

local function read(path)
    local file = io.open(path)
    local text = file and file:read("*a")
    if file then file:close() end
    return text
end

local meta = "return {\n    version = \"1.2.0\",\n}\n"
H.eq({ Updater.version(meta), Updater.version("404: Not Found"), Updater.version(nil) }, { "1.2.0" }, "version")
H.check(Updater.version(read(H.root .. "/hayabiki.koplugin/_meta.lua")), "version of this plugin")

local plugins = H.dir("plugins")
local dir = H.dir("plugins/hayabiki.koplugin")
local function write(path, text)
    local file = assert(io.open(path, "w"))
    file:write(text)
    file:close()
end
write(dir .. "/main.lua", "return 'old'")
write(dir .. "/removed.lua", "return 1")

local function refused(what, pattern, files)
    local version, err = Updater.unpack(H.zip(what .. ".zip", files), dir)
    H.check(version == nil and tostring(err):find(pattern), what .. ": " .. tostring(err))
    H.eq(H.files(plugins), { "hayabiki.koplugin" }, what .. ": nothing left")
end
refused("other", "does not have the plugin", { { "a-main/README.md", "x" } })
refused("no version", "does not have the plugin", { { "a-main/hayabiki.koplugin/main.lua", "" }, { "a-main/hayabiki.koplugin/_meta.lua", "return {}" } })
refused("damaged", "damaged file: main.lua", { { "a-main/hayabiki.koplugin/main.lua", "return (" }, { "a-main/hayabiki.koplugin/_meta.lua", meta } })
refused("outside", "unexpected path", { { "a-main/hayabiki.koplugin/../../x.lua", "" } })

local version = Updater.unpack(H.zip("new.zip", {
    { "koreader-hayabiki-main/README.md", "x" }, { "koreader-hayabiki-main/spec/main.lua", "x" },
    { "koreader-hayabiki-main/hayabiki.koplugin/main.lua", "return 'new'" },
    { "koreader-hayabiki-main/hayabiki.koplugin/_meta.lua", meta },
    { "koreader-hayabiki-main/hayabiki.koplugin/hayabiki/empty.lua", "" },
}), dir)
H.eq({ version, read(dir .. "/main.lua") }, { "1.2.0", "return 'old'" }, "unpacked beside the old one")
H.check(Updater.replace(dir), "replaced")
H.eq({ H.files(plugins), H.files(dir), H.files(dir .. "/hayabiki"), read(dir .. "/main.lua") },
    { { "hayabiki.koplugin" }, { "_meta.lua", "hayabiki", "main.lua" }, { "empty.lua" }, "return 'new'" }, "only the new plugin")
H.check(not Updater.replace(dir) and read(dir .. "/main.lua") == "return 'new'", "nothing to put in place: stays as it was")
