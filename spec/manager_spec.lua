local helper = require("helper")
local check = helper.check

local C = require("ffi").C
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")

-- KOReader's UI reduced to a queue of scheduled functions and the texts shown.
local queue, shown, on_info = {}, {}, nil
local online, battery, served, popups, reader = true, 80, {}, { window_list = {} }, {}
local UIManager = {
    scheduleIn = function(_, _, func) table.insert(queue, func) end,
    unschedule = function(_, func)
        for i, queued in ipairs(queue) do
            if queued == func then return table.remove(queue, i) end
        end
    end,
    show = function(_, widget) table.insert(shown, widget.text) end,
    preventStandby = function() end,
    allowStandby = function() end,
}
local Trapper = {
    wrap = function(_, func) assert(coroutine.resume(coroutine.create(func))) end,
    info = function(_, text)
        table.insert(shown, text)
        if on_info then on_info(coroutine.running(), text) end
    end,
    confirm = function() return true end,
    reset = function() end,
}
local function widget() return { new = function(_, o) return o end } end
local stubs = {
    ["ui/uimanager"] = UIManager, ["ui/trapper"] = Trapper, ["ui/widget/confirmbox"] = widget(),
    ["ui/widget/infomessage"] = widget(), pluginshare = {},
    ["ui/network/manager"] = { isConnected = function() return online end },
    ["ui/widget/dictquicklookup"] = popups, ["ui/widget/notification"] = widget(), ["apps/reader/readerui"] = reader,
    ["socket.http"] = {
        USERAGENT = "LuaSocket",
        request = function(o)
            local body = served[o.url]
            if body then o.sink(body) end
            o.sink(nil)
            return 1, body and 200 or 404, {}, "404 Not Found"
        end,
    },
    device = {
        isKindle = function() return false end, isAndroid = function() return false end, hasBattery = function() return true end,
        getPowerDevice = function() return { isCharging = function() return false end, getCapacity = function() return battery end } end,
    },
    logger = { warn = function() end, err = function() end },
    -- A database is its title; a zip is a Lua chunk that gives what the import does.
    ["hayabiki/database"] = {
        open = function(path)
            local file = io.open(path)
            local title = file:read("*a")
            file:close()
            if title == "damaged" then return nil, "damaged" end
            return { info = { title = title, revision = title:match("%d+") or "1", updatable = title:find("auto") ~= nil,
                index_url = "https://x.y/" .. title:match("^%w+") .. ".json", download_url = "https://x.y/" .. title:match("^%w+") .. ".zip", schema = title:find("old") and 1 or 2, counts = { freq = 30000 },
                kinds = { freq = title:find("freq") ~= nil, term = title:find("freq") == nil } }, close = function() end }
        end,
    },
    ["hayabiki/importer"] = {
        SCHEMA = 2,
        baseTitle = function(title) return (title:gsub("%s*%[.-%]$", "")) end,
        readIndex = function(zip) return { title = dofile(zip).title } end,
        import = function(zip, dir, progress)
            local data = dofile(zip)
            local path = dir .. "/" .. data.file
            local out = io.open(path .. ".tmp", "w")
            out:write(data.title)
            out:close()
            progress(1, 2)
            if data.sleep then ffiutil.sleep(data.sleep) end
            if data.die then C.kill(C.getpid(), 9) end
            if data.err then return nil, data.err end
            os.rename(path .. ".tmp", path)
            return path
        end,
    },
}
local saved = {}
for name, stub in pairs(stubs) do saved[name], package.loaded[name] = package.loaded[name], stub end
package.loaded["hayabiki/manager"], package.loaded["hayabiki/autoupdate"] = nil, nil
local Manager = require("hayabiki/manager")

local dir = helper.root .. "/local/manager_spec"
os.execute("rm -rf '" .. dir .. "' && mkdir -p '" .. dir .. "/db'")
local function write(name, text)
    local file = assert(io.open(dir .. "/" .. name, "w"))
    file:write(text)
    file:close()
end

local changes = 0
local settings = {}
local manager = Manager:new{
    data_dir = dir, settings = settings, save = function() end, on_change = function() changes = changes + 1 end,
    close_files = function() end,
}
local function files()
    local names = {}
    for i, item in ipairs(manager:dictionaries()) do names[i] = item.file .. (item.enabled and "" or "-") end
    return table.concat(names, " ")
end
local function import()
    shown = {}
    manager:importFolder()
    while #queue > 0 do
        ffiutil.usleep(20000)
        table.remove(queue, 1)()
    end
    return shown[#shown]
end

check(Manager.isNewer("JMdict.2026-12-24", "JMdict.2025-11-08"), "newer date")
check(Manager.isNewer("1.10.0", "1.9.0") and not Manager.isNewer("1.9", "1.9"), "numbers")
check(Manager.isHttps("https://a.b/c") and not Manager.isHttps("http://a.b/c") and not Manager.isHttps(nil), "https only")

check(import():find(dir, 1, true) ~= nil, "no zips: tells the folder")
write("a.zip", "return { title = 'JMdict [2025-01-01]', file = 'JMdict.db' }")
write("b.zip", "return { title = 'freq A', file = 'freq A.db' }")
write("c.zip", "return { title = 'Kanji', file = 'Kanji.db', err = 'only kanji' }")
write("d.zip", "return { title = 'Big', file = 'Big.db', die = true }")
local text = import()
check(files() == "JMdict.db freq A.db", "imported in the order of the names")
check(text:find("only kanji", 1, true) and text:find("lack of memory", 1, true), "errors of each zip")
check(changes == 1 and lfs.attributes(dir .. "/db/Big.db.tmp") == nil, "leftovers of a killed import removed")
check(lfs.attributes(dir .. "/a.zip") ~= nil and table.concat(manager:newZips(), " ") == "d.zip",
    "zips are kept, and neither imported nor refused ones repeated")
write("c.zip", "return { title = 'Kanji', file = 'Kanji.db', err = 'only kanji' } -- changed")
check(#manager:newZips() == 2, "a refused zip that changed is tried again")

settings.disabled["JMdict.db"] = true
write("a.zip", "return { title = 'JMdict [2026-01-01]', file = 'JMdict.db' } -- changed")
os.remove(dir .. "/c.zip")
os.remove(dir .. "/d.zip")
import()
check(files() == "JMdict.db- freq A.db" and manager:dictionaries()[1].info.title == "JMdict [2026-01-01]",
    "an update keeps the place and the state")
write("db/New name.db", "New name")
manager:register(dir .. "/db/New name.db", "JMdict.db")
check(files() == "New name.db- freq A.db" and not lfs.attributes(dir .. "/db/JMdict.db"), "also when its title changes")

settings.delete_zip = true
write("e.zip", "return { title = 'freq B', file = 'freq B.db' }")
import()
check(lfs.attributes(dir .. "/e.zip") == nil and lfs.attributes(dir .. "/a.zip") ~= nil, "zip deleted when asked to")
settings.delete_zip = nil

check(manager:sortPath() == dir .. "/db/freq A.db", "first frequency dictionary")
settings.frequency = "freq B.db"
check(manager:sortPath() == dir .. "/db/freq B.db", "chosen frequency dictionary")
settings.frequency = false
check(manager:sortPath() == nil, "sorting off")
settings.frequency = "freq B.db"
manager:delete(manager:dictionaries()[3])
check(settings.frequency == nil and files() == "New name.db- freq A.db", "deleted")

write("db/bad.db", "damaged")
manager:changed()
check(files() == "New name.db- freq A.db bad.db-" and manager:dictionaries()[3].broken ~= nil, "damaged database listed, disabled")
manager:delete(manager:dictionaries()[3])
write("db/old.db", "old schema")
manager:changed()
check(manager:dictionaries()[3].broken and not manager:dictionaries()[3].enabled, "old schema has to be imported again")
manager:delete(manager:dictionaries()[3])

write("slow.zip", "return { title = 'Slow', file = 'Slow.db', sleep = 20 }")
on_info = function(co) table.insert(queue, 1, function() coroutine.resume(co, false) end) end
local started = os.time()
check(import():find("stopped", 1, true) and os.time() - started < 5, "a tap stops the import")
on_info = nil
check(#manager:newZips() == 1 and files() == "New name.db- freq A.db", "a stopped import leaves nothing")
os.remove(dir .. "/slow.zip")

write("JMnedict.zip", "of the user")
check(manager:downloadPath("JMnedict.zip") == dir .. "/JMnedict (2).zip", "a download does not overwrite a zip of the user")

local installed = {
    { file = "a.db", info = { title = "A [2025-01-01]", revision = "2025", download_url = "https://x.y/a.zip" } },
    { file = "b.db", info = { title = "B", revision = "2025", download_url = "https://x.y/b.zip" } },
    { file = "c.db", info = { title = "C", revision = "2025", download_url = "https://x.y/c.zip" } },
    { file = "d.db", info = { title = "D", revision = "2025", download_url = "https://x.y/d.zip" } },
}
local items, lines, errors = Manager.compareIndexes(installed, {
    { revision = "2026" }, { revision = "2025" }, { revision = "2026", download_url = "http://x.y/c.zip" }, { err = "timeout" },
})
check(#items == 1 and items[1].url == "https://x.y/a.zip" and items[1].replaces == "a.db", "one update")
check(#lines == 1 and #errors == 2, "plain http and failures are reported")

-- Automatic updates

local AutoUpdate = require("hayabiki/autoupdate")
local DAY = 24 * 60 * 60
local function auto(steps)
    shown = {}
    AutoUpdate.schedule(manager, 0)
    for _ = 1, steps or 1000 do
        if #queue == 0 then break end
        ffiutil.usleep(5000)
        table.remove(queue, 1)()
    end
    return shown[#shown]
end
local function serve(revision)
    served["https://x.y/One.json"] = '{ "revision": "' .. revision .. '" }'
    -- The start of a zip, as a Lua chunk.
    served["https://x.y/One.zip"] = "PK\3\4" .. revision
end
stubs["hayabiki/importer"].import = function(zip, out_dir)
    local file = io.open(zip, "rb")
    local revision = file:read("*a"):sub(5)
    file:close()
    if revision == "9" then return nil, "bad zip" end
    file = io.open(out_dir .. "/One.db", "w")
    file:write("One auto " .. revision)
    file:close()
    return out_dir .. "/One.db"
end
stubs["hayabiki/importer"].readIndex = function() return { title = "One" } end
local function listDir(path)
    local names = {}
    for name in lfs.dir(path) do if name:sub(1, 1) ~= "." then table.insert(names, name) end end
    return names
end
local function installed_title() return Manager.new(Manager, { data_dir = dir, settings = settings }):dictionaries()[1].info.title end
local function age(days) settings.checked["One.db"] = os.time() - days * DAY end

os.execute("rm -rf '" .. dir .. "/db/'* '" .. dir .. "'/*.zip")
write("db/One.db", "One auto 1")
settings.disabled = {}
manager:changed()
serve(2)
online = false
check(auto() == nil and installed_title() == "One auto 1", "no connection: nothing happens")
online, settings.auto_update = true, false
check(auto() == nil and installed_title() == "One auto 1", "switched off")
settings.auto_update, battery = nil, 10
check(auto() == nil and installed_title() == "One auto 1", "low battery")
battery = 80
check(auto():find("One", 1, true) and installed_title() == "One auto 2", "downloaded and imported with no book open")
check(not next(settings.pending) and #listDir(dir .. "/updates") == 0, "nothing left behind")

serve(3)
check(auto() == nil and installed_title() == "One auto 2", "not again within two weeks")
local function reset() AutoUpdate.retry_at = 0 end
local function later(days)
    age(days)
    reset()
end
later(15)
reader.instance = {}
check(auto() == nil and settings.pending["One.db"] and installed_title() == "One auto 2", "with a book open it only downloads")
online = false
check(auto() == nil and installed_title() == "One auto 2", "and waits")
settings.pending["One.db"].since = os.time() - 4 * DAY
popups.window_list = { {} }
auto(100)
check(installed_title() == "One auto 2", "not replaced under an open popup")
popups.window_list = {}
while #queue > 0 do table.remove(queue, 1)() end
check(installed_title() == "One auto 3" and shown[1] == nil, "after three days imported with the book open, without a notice")

online = true
later(15)
serve(4)
auto()
reader.instance, online = nil, false
check(auto():find("One", 1, true) and installed_title() == "One auto 4", "imported offline when the book closes")

online = true
later(15)
serve(9)
check(auto() == nil and installed_title() == "One auto 4" and not next(settings.pending), "a bad file is dropped, the old one stays")
later(15)
served["https://x.y/One.json"] = nil
auto()
check(os.time() - settings.checked["One.db"] > 14 * DAY, "a failed check counts as none")
serve(5)
check(auto() == nil and installed_title() == "One auto 4", "and waits an hour")
reset()
manager.runItem = (function(runItem)
    return function(self, item, ...)
        if item.zip and not item.download_only then manager:stopBackground() end
        return runItem(self, item, ...)
    end
end)(manager.runItem)
auto()
check(settings.pending["One.db"] ~= nil and installed_title() == "One auto 4", "stopped by USB: kept for later")
manager.runItem = nil
write("One.zip", "PK\3\0046")
import()
check(installed_title() == "One auto 6" and not next(settings.pending), "and a manual import still works, and replaces it")
later(15)
reader.instance = {}
serve(7)
auto()
check(settings.pending["One.db"] ~= nil, "another update waits")
manager:delete(manager:dictionaries()[1])
check(not next(settings.pending) and #listDir(dir .. "/updates") == 0, "deleting a dictionary drops its update")

os.execute("rm -rf '" .. dir .. "'")
for name in pairs(stubs) do package.loaded[name] = saved[name] end
package.loaded["hayabiki/manager"], package.loaded["hayabiki/autoupdate"] = nil, nil
