local Anki = require("hayabiki/anki")
local AutoUpdate = require("hayabiki/autoupdate")
local ConfirmBox = require("ui/widget/confirmbox")
local Database = require("hayabiki/database")
local Device = require("device")
local Importer = require("hayabiki/importer")
local InfoMessage = require("ui/widget/infomessage")
local NetworkMgr = require("ui/network/manager")
local PluginShare = require("pluginshare")
local Strokes = require("hayabiki/strokes")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local Updater = require("hayabiki/updater")
local ffi = require("ffi")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local T = ffiutil.template
local _ = require("gettext")
local C = ffi.C

local JMDICT_URL = "https://github.com/yomidevs/jmdict-yomitan/releases/latest/download/"
local EDRDG = _("From the JMdict/EDICT and JMnedict files of the Electronic Dictionary Research and Development Group (edrdg.org), CC BY-SA 4.0. Zip made by yomidevs/jmdict-yomitan.")
-- Where Yomitan's own list of recommended dictionaries points to, plus JMdict itself and pitch accent, which it lacks.
-- By type, with a line after the last one of each.
local KUUUUBE_URL = "https://github.com/Kuuuube/yomitan-dictionaries/releases/download/yomitan-permalink/"
local DOWNLOADS = {
    { title = "JMdict", text = _("JMdict (words, recommended)"), url = JMDICT_URL .. "JMdict_english.zip",
        name = "JMdict_english.zip", size = 16, licence = EDRDG },
    { title = "JMdict", text = _("JMdict with examples (words)"), url = JMDICT_URL .. "JMdict_english_with_examples.zip",
        name = "JMdict_english_with_examples.zip", size = 19, licence = EDRDG .. "\n\n" .. _("Replaces JMdict without examples.") },
    { title = "Jitendex", text = _("Jitendex (words, with examples)"),
        url = "https://github.com/stephenmk/stephenmk.github.io/releases/latest/download/jitendex-yomitan.zip",
        name = "jitendex-yomitan.zip", size = 39, licence = _("From jitendex.org, based on JMdict and other sources, CC BY-SA 4.0."), last = true },
    { title = "JMnedict", text = _("JMnedict (names)"), url = JMDICT_URL .. "JMnedict.zip",
        name = "JMnedict.zip", size = 12, licence = EDRDG },
    { title = "KANJIDIC", text = _("KANJIDIC (kanji)"), url = JMDICT_URL .. "KANJIDIC_english.zip",
        name = "KANJIDIC_english.zip", size = 1,
        licence = _("From the KANJIDIC file of the Electronic Dictionary Research and Development Group (edrdg.org), CC BY-SA 4.0. Zip made by yomidevs/jmdict-yomitan.") },
    { title = _("Stroke order"), text = _("Stroke order (kanji)"), font = true, size = 18, last = true,
        url = "https://raw.githubusercontent.com/yomidevs/yomitan/8454f52378b9410393262122c6920606e187e18f/ext/data/fonts/" .. Strokes.FILE,
        licence = _("Numbers the strokes of the large character on the page of a kanji, which needs KANJIDIC. From the KanjiStrokeOrders font by Tim Eyre, with diagrams © Ulrich Apel and the Wadoku and AAAA projects, under a BSD-style licence.") },
    { title = "Jiten", text = _("Jiten (frequency, recommended)"), url = "https://api.jiten.moe/api/frequency-list/download",
        name = "jiten_freq_global.zip", size = 9, licence = _("Frequency data from jiten.moe, CC BY-SA 4.0.") },
    { title = "JPDB", text = _("JPDB (frequency)"), url = KUUUUBE_URL .. "JPDB_v2.2_Frequency_Kana.zip",
        name = "JPDB_v2.2_Frequency_Kana.zip", size = 6, licence = _("Frequency data from jpdb.io, collected by Kuuuube. It comes without a licence."), last = true },
    { title = "Wadoku", text = _("Wadoku (pitch accent)"),
        url = "https://github.com/classicsc/wadoku-pitch-dictionary-for-yomitan/releases/latest/download/wadoku-pitch.zip",
        name = "wadoku-pitch.zip", size = 5, licence = _("From the Japanese-German dictionary wadoku.de, © Ulrich Apel, under the WaDoku-Datei licence. Zip made by classicsc.") },
}
local OTHER_DICTIONARIES = _("Any other dictionary in Yomitan's format works too: copy its zip to this device and use \"Import dictionaries\".")

local PART_FILE = "download.zip.part"
local MIN_FREQUENCIES = 20000
local MAX_INDEX_SIZE = 1024 * 1024
local T1_RESET_INTERVAL = 4 * 60 -- as the AutoSuspend plugin

-- Of all instances: the plugin starts again with each book, and an import goes on meanwhile.
local running = false -- "background" for the automatic update
local background_pid, stopped
local infos = {} -- db path -> { stamp, info, err }

local Manager = {}
Manager.__index = Manager

function Manager:new(o)
    o = setmetatable(o, self)
    o.db_dir = o.data_dir .. "/db"
    o.update_dir = o.data_dir .. "/updates"
    o.menu = {}
    local settings = o.settings
    for _, key in ipairs({ "order", "disabled", "imported", "downloaded", "checked", "pending" }) do
        settings[key] = settings[key] or {}
    end
    return o
end

-- Helpers without UI

-- Yomitan's rule: numbers when both look like 1.2.3, text otherwise.
function Manager.isNewer(latest, current)
    local function numbers(revision)
        if not revision:match("^%d[%d%.]*$") or revision:find("..", 1, true) or revision:sub(-1) == "." then return end
        local parts = {}
        for part in revision:gmatch("%d+") do table.insert(parts, tonumber(part)) end
        return parts
    end
    local a, b = numbers(latest), numbers(current)
    if not a or not b or #a ~= #b then return latest > current end
    for i = 1, #a do
        if a[i] ~= b[i] then return a[i] > b[i] end
    end
    return false
end

function Manager.isHttps(url)
    return type(url) == "string" and url:match("^https://[^/%s]+[^%s]*$") ~= nil
end

local function basename(path)
    return path:match("([^/]+)$")
end

local function indexOf(list, value)
    for i, item in ipairs(list) do
        if item == value then return i end
    end
end

local function listFiles(dir, pattern)
    local files = {}
    if lfs.attributes(dir, "mode") ~= "directory" then return files end
    for name in lfs.dir(dir) do
        if name:sub(1, 1) ~= "." and name:lower():match(pattern)
            and lfs.attributes(dir .. "/" .. name, "mode") == "file" then
            table.insert(files, name)
        end
    end
    table.sort(files)
    return files
end

local function readInfo(path)
    local attributes = lfs.attributes(path) or {}
    local stamp = tostring(attributes.size) .. "@" .. tostring(attributes.modification)
    local known = infos[path]
    if not known or known.stamp ~= stamp then
        local db, err = Database.open(path)
        if db then
            db:close()
            if db.info.schema ~= Importer.SCHEMA then err = _("made by another version of the plugin") end
        end
        known = { stamp = stamp, info = db and db.info, err = err }
        infos[path] = known
    end
    return known.info, known.err
end

-- Dictionaries

-- A file that cannot be opened (made by another version of the plugin, damaged)
-- is listed disabled, with broken set, so that it can be deleted.
function Manager:dictionaries()
    if self.list then return self.list end
    local files, seen = {}, {}
    local existing = listFiles(self.db_dir, "%.db$")
    for _, file in ipairs(self.settings.order) do
        if indexOf(existing, file) and not seen[file] then
            seen[file] = true
            table.insert(files, file)
        end
    end
    for _, file in ipairs(existing) do
        if not seen[file] then table.insert(files, file) end
    end
    self.list = {}
    for i, file in ipairs(files) do
        local path = self.db_dir .. "/" .. file
        local info, err = readInfo(path)
        self.list[i] = {
            path = path,
            file = file,
            info = info or { title = file:gsub("%.db$", ""), kinds = {}, counts = {} },
            enabled = not err and not self.settings.disabled[file],
            broken = err,
        }
    end
    return self.list
end

-- Database to sort results by, nil for none. Lists of a few thousand words (JLPT
-- levels) are frequency dictionaries too, but only good when chosen by hand.
function Manager:sortPath()
    local chosen = self.settings.frequency
    if chosen == false then return end
    local first
    for _, item in ipairs(self:dictionaries()) do
        if item.enabled and item.info.kinds.freq then
            if item.file == chosen then return item.path end
            if (item.info.counts.freq or 0) >= MIN_FREQUENCIES then first = first or item.path end
        end
    end
    return first
end

function Manager:changed()
    self.list = nil
    self.save()
    self.on_change()
end

local function currentOrder(self)
    local order = {}
    for i, item in ipairs(self:dictionaries()) do order[i] = item.file end
    return order
end

-- The importer gives the same file to other dates of a dictionary, which keeps
-- its place and state. An update with another title inherits those of the old file.
function Manager:register(db_path, replaces)
    local settings, file = self.settings, basename(db_path)
    local order = currentOrder(self)
    infos[db_path] = nil
    self:dropUpdate(file)
    if replaces then self:dropUpdate(replaces) end
    local position = replaces ~= file and indexOf(order, replaces)
    if position then
        if indexOf(order, file) then
            table.remove(order, position)
        else
            order[position] = file
            settings.disabled[file] = settings.disabled[replaces]
        end
        settings.checked[file], settings.checked[replaces] = settings.checked[replaces], nil
        if settings.frequency == replaces then settings.frequency = file end
        settings.disabled[replaces] = nil
        os.remove(self.db_dir .. "/" .. replaces)
    elseif not indexOf(order, file) then
        table.insert(order, file)
    end
    settings.order = order
    self.list = nil
end

function Manager:delete(item)
    local settings = self.settings
    local order = currentOrder(self)
    table.remove(order, indexOf(order, item.file))
    settings.order = order
    settings.disabled[item.file] = nil
    if settings.frequency == item.file then settings.frequency = nil end
    settings.checked[item.file] = nil
    self:dropUpdate(item.file)
    os.remove(item.path)
    self:changed()
end

-- The zip of an automatic update that waits for its import.
function Manager:updateZip(file)
    return self.update_dir .. "/" .. file .. ".zip"
end

function Manager:dropUpdate(file)
    if not self.settings.pending[file] then return end
    self.settings.pending[file] = nil
    os.remove(self:updateZip(file))
end

-- Zips

function Manager:isImported(name)
    local known = self.settings.imported[name]
    local attributes = lfs.attributes(self.data_dir .. "/" .. name)
    if not known or not attributes or known.size ~= attributes.size
        or math.abs(known.mtime - attributes.modification) > 2 then -- FAT32 keeps even seconds
        return false
    end
    if known.refused then return known.refused == Importer.SCHEMA end
    for _, item in ipairs(self:dictionaries()) do
        if item.file == known.db then return not item.broken end
    end
    return true -- deleted by the user, who can still choose the file by hand
end

function Manager:newZips()
    local zips = {}
    for _, name in ipairs(listFiles(self.data_dir, "%.zip$")) do
        if not self:isImported(name) then table.insert(zips, name) end
    end
    return zips
end

-- Not offered again until it, or the plugin's format, changes. Errors that may
-- go away by themselves (no space, no memory) are not remembered.
function Manager:refuseZip(zip, err)
    local name = basename(zip)
    local attributes = zip == self.data_dir .. "/" .. name and lfs.attributes(zip)
    if attributes and not err:find("^database:") and not err:find("out of memory", 1, true) then
        self.settings.imported[name] = {
            size = attributes.size, mtime = attributes.modification, refused = Importer.SCHEMA,
        }
    end
end

-- After a successful import.
function Manager:finishZip(zip, db_path)
    local settings, name = self.settings, basename(zip)
    if zip ~= self.data_dir .. "/" .. name then return end
    if settings.downloaded[name] or settings.delete_zip then
        os.remove(zip)
        settings.imported[name], settings.downloaded[name] = nil, nil
        return
    end
    local attributes = lfs.attributes(zip)
    if attributes then
        settings.imported[name] = {
            size = attributes.size, mtime = attributes.modification, db = basename(db_path),
        }
    end
end

-- A name that does not overwrite a zip of the user.
function Manager:downloadPath(name)
    local base, path = name:gsub("%.zip$", ""), self.data_dir .. "/" .. name
    local i = 2
    while lfs.attributes(path) and not self.settings.downloaded[basename(path)] do
        path = string.format("%s/%s (%d).zip", self.data_dir, base, i)
        i = i + 1
    end
    return path
end

function Manager:cleanUp()
    os.remove(self.data_dir .. "/" .. PART_FILE)
    local function remove(dir, pattern)
        for _, name in ipairs(listFiles(dir, pattern)) do os.remove(dir .. "/" .. name) end
    end
    for _, dir in ipairs({ self.db_dir, self.update_dir }) do
        remove(dir, "%.tmp")
        remove(dir, "^etilqs_") -- SQLite's, left by a stopped import
    end
    remove(self.update_dir, "%.db$")
    for _, name in ipairs(listFiles(self.update_dir, "%.zip$")) do
        if not self.settings.pending[name:sub(1, -5)] then os.remove(self.update_dir .. "/" .. name) end
    end
    for name in pairs(self.settings.downloaded) do
        if not lfs.attributes(self.data_dir .. "/" .. name) then self.settings.downloaded[name] = nil end
    end
end

-- Subprocess side

-- http.request follows redirects, but never from https to http.
local function fetch(url, sink, on_headers)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local block_timeout = 30
    socketutil:set_timeout(block_timeout, -1)
    local code, _, status = socket.skip(1, http.request{
        url = url,
        sink = sink,
        response_headers = on_headers,
    })
    socketutil:reset_timeout()
    if code == 200 then return true end
    return nil, socketutil.describe_error and socketutil.describe_error(code, block_timeout)
        or tostring(status or code)
end

local function download(url, path, part, progress, magic)
    local file, err = io.open(part, "wb")
    if not file then return nil, err end
    local received, total = 0, 0
    local ok
    ok, err = fetch(url, function(chunk, source_err)
        if not chunk then return source_err == nil or nil, source_err end
        received = received + #chunk
        if progress(received, total) == false then return nil, "cancelled" end
        return file:write(chunk)
    end, function(_, headers)
        total = tonumber(headers["content-length"]) or 0
    end)
    local closed, close_err = file:close()
    if ok and not closed then ok, err = nil, close_err end
    if ok then
        file = io.open(part, "rb")
        local start = file and file:read(4)
        if file then file:close() end
        if start ~= (magic or "PK\3\4") or total > 0 and received ~= total then
            ok, err = nil, _("the server did not send the right file")
        end
    end
    if ok then ok, err = os.rename(part, path) end
    if not ok then os.remove(part) end
    return ok, err
end

local function fetchText(url)
    local chunks, size = {}, 0
    local ok, err = fetch(url, function(chunk)
        if chunk then
            size = size + #chunk
            if size > MAX_INDEX_SIZE then return nil, "answer too large" end
            table.insert(chunks, chunk)
        end
        return 1
    end)
    if not ok then return nil, err end
    return table.concat(chunks)
end

local function fetchIndex(url)
    local text, err = fetchText(url)
    if not text then return nil, err end
    local decoded, index = pcall(require("json").decode, text)
    if not decoded or type(index) ~= "table" or type(index.revision) ~= "string" then
        return nil, _("invalid index")
    end
    return { revision = index.revision, download_url = index.downloadUrl }
end

local function fetchIndexes(dictionaries)
    local answers = {}
    for i, item in ipairs(dictionaries) do
        local index, err = fetchIndex(item.info.index_url)
        answers[i] = index or { err = err }
    end
    return answers
end

-- Lines sent to the parent: a word, then tab separated values.
local function work(item, db_dir, part, fd)
    -- When memory runs out this process must go, not KOReader.
    local oom = io.open("/proc/self/oom_score_adj", "w")
    if oom then
        oom:write("1000")
        oom:close()
    end
    local function send(...)
        local fields = { ... }
        for i, field in ipairs(fields) do fields[i] = tostring(field):gsub("[\t\n]", " ") end
        return ffiutil.writeToFD(fd, table.concat(fields, "\t") .. "\n")
    end
    local function reporter(stage)
        local last = 0
        return function(done, total)
            local now = ffiutil.getTimestamp()
            if now - last < 0.5 and done ~= total then return true end
            last = now
            return send(stage, done, total) -- fails, and so cancels, when the parent is gone
        end
    end
    local ok, result, err = xpcall(function()
        if item.check then return require("json").encode(fetchIndexes(item.check)) end
        if item.download_only then return download(item.url, item.zip, part, reporter("download")) end
        if item.font then return download(item.url, Strokes.path, part, reporter("download"), "\0\1\0\0") end
        if item.url then
            local downloaded, download_err = download(item.url, item.zip, part, reporter("download"))
            if not downloaded then return nil, download_err end
        end
        local index, index_err = Importer.readIndex(item.zip)
        if not index then return nil, index_err end
        send("title", index.title)
        return Importer.import(item.zip, db_dir, reporter("import"))
    end, debug.traceback)
    if not ok then
        logger.err("hayabiki: import failed:", result)
        result, err = nil, tostring(result):match("^[^\n]*")
    end
    if result then
        send("done", result)
    else
        send("error", err or "unknown error")
    end
end

-- Parent side

-- Waits while the UI runs; false when the message on screen was tapped.
local function pause(seconds)
    local co = coroutine.running()
    local resume = function() coroutine.resume(co, true) end
    UIManager:scheduleIn(seconds, resume)
    local undisturbed = coroutine.yield()
    if not undisturbed then UIManager:unschedule(resume) end
    return undisturbed
end

local function newReader(fd)
    local pending = ""
    return function()
        local size = ffiutil.getNonBlockingReadSize(fd) or 0
        if size > 0 then
            local buffer = ffi.new("char[?]", size)
            local count = tonumber(C.read(fd, ffi.cast("void*", buffer), size))
            if count > 0 then pending = pending .. ffi.string(buffer, count) end
        end
        local messages = {}
        pending = pending:gsub("([^\n]*)\n", function(line)
            table.insert(messages, util.splitToArray(line, "\t", true))
            return ""
        end)
        return messages
    end
end

local function progressText(state, item, position)
    local title = state.title or item.title
    local text
    if state.stage == "download" then
        local megabytes = string.format("%.1f", state.done / 1e6)
        if state.total > 0 then megabytes = megabytes .. " / " .. string.format("%.1f", state.total / 1e6) end
        text = T(_("Downloading %1\n%2 MB"), title, megabytes)
    elseif state.stage == "import" then
        text = T(_("Importing %1\n%2/%3"), title, math.floor(state.done), state.total)
    else
        text = T(_("Preparing %1…"), title)
    end
    return position and position .. "\n" .. text or text
end

-- Kindle's own suspend timer has to be reset, as the AutoSuspend plugin does.
local function keepAwake(last_reset)
    if not Device:isKindle() or PluginShare.keepalive or os.time() - last_reset < T1_RESET_INTERVAL then
        return last_reset
    end
    local powerd = Device:getPowerDevice()
    if not powerd:isCharging() or powerd:isCharged() then powerd:resetT1Timeout() end
    return os.time()
end

-- Returns db_path, or nil and an error; "cancelled" when the user stopped it.
-- In the background nothing is shown, and the caller's coroutine is not Trapper's, which a tap resumes.
function Manager:runItem(item, position, background)
    collectgarbage()
    collectgarbage() -- the child starts with a copy of this memory
    local part = self.data_dir .. "/" .. PART_FILE
    local pid, fd = ffiutil.runInSubProcess(function(_, child_fd)
        work(item, background and self.update_dir or self.db_dir, part, child_fd)
    end, true)
    if not pid then return nil, fd end
    background_pid = background and pid

    local read = newReader(fd)
    local state, result, err = {}, nil, nil
    local shown_text, shown_stage, delay = nil, nil, 0.25
    local last_reset = os.time()
    local finished = false
    while true do
        for _, message in ipairs(read()) do
            local kind = message[1]
            if kind == "title" then
                state.title = Importer.baseTitle(message[2])
            elseif kind == "done" then
                result, finished = message[2], true
            elseif kind == "error" then
                err, finished = message[2], true
            else
                state.stage, state.done, state.total = kind, tonumber(message[2]), tonumber(message[3])
            end
        end
        if state.exited then break end
        local text = not background and progressText(state, item, position)
        if text ~= shown_text and text then
            -- Only the numbers differ within a stage, so the box keeps its size.
            Trapper:info(text, shown_stage == state.stage and shown_text ~= nil, true)
            shown_text, shown_stage = text, state.stage
        end
        if not background then last_reset = keepAwake(last_reset) end
        if not pause(delay) then
            if Trapper:confirm(_("Stop the import?"), _("Continue"), _("Stop")) then
                ffiutil.terminateSubProcess(pid)
                ffiutil.isSubProcessDone(pid, true)
                err = "cancelled"
                -- It may have finished while the question was on screen.
                for _, message in ipairs(read()) do
                    if message[1] == "done" then result, err = message[2], nil end
                end
                finished = true
                break
            end
            shown_text = nil
        end
        delay = math.min(delay * 2, 1)
        -- One more read after the exit, for what was written in between.
        state.exited = ffiutil.isSubProcessDone(pid)
    end
    C.close(fd)
    background_pid = nil
    if background and stopped then return nil, "cancelled" end
    if not finished then return nil, _("the import was killed, probably for lack of memory") end
    return result, err, not item.url
end

function Manager:process(items)
    util.makePath(self.db_dir)
    self:cleanUp()
    local imported, failed, cancelled = {}, {}, false
    for i, item in ipairs(items) do
        if item.url and not item.font then
            item.zip = self:downloadPath(item.name)
            self.settings.downloaded[basename(item.zip)] = true
        end
        local db_path, err, refused = self:runItem(item, #items > 1 and T(_("Dictionary %1 of %2"), i, #items))
        if db_path and item.font then
            table.insert(imported, item.title)
        elseif db_path then
            self:register(db_path, item.replaces)
            if item.url then self.settings.checked[basename(db_path)] = os.time() end
            self:finishZip(item.zip, db_path)
            local info = readInfo(db_path)
            table.insert(imported, info and info.title or item.title)
        elseif err == "cancelled" then
            cancelled = true
        else
            logger.warn("hayabiki:", item.zip or item.url, err)
            if refused then self:refuseZip(item.zip, err) end
            table.insert(failed, item.title .. ": " .. err)
        end
        self:cleanUp()
        self.save()
        if cancelled then break end
    end

    local text = {}
    if #imported > 0 then table.insert(text, _("Imported:") .. "\n" .. table.concat(imported, "\n")) end
    if #failed > 0 then table.insert(text, _("Failed:") .. "\n" .. table.concat(failed, "\n")) end
    if cancelled then table.insert(text, _("Import stopped.")) end
    return table.concat(text, "\n\n"), #imported > 0
end

-- items: { title =, zip = path } or { title =, url =, name = zip name, replaces = db file name }
function Manager:import(items, touchmenu)
    if running == "background" then
        UIManager:show(InfoMessage:new{ text = _("The dictionaries are being updated in the background. Try again in a few minutes.") })
    end
    if running then return end
    running = true
    Trapper:wrap(function()
        local auto_suspend_paused = PluginShare.pause_auto_suspend
        PluginShare.pause_auto_suspend = true
        local ok, text, changed = xpcall(self.process, debug.traceback, self, items)
        PluginShare.pause_auto_suspend = auto_suspend_paused
        running = false
        Trapper:reset()
        if not ok then
            logger.err("hayabiki:", text)
            text, changed = _("The import failed. See crash.log."), true
        end
        UIManager:show(InfoMessage:new{ text = text })
        if changed then self:changed() end
        self:refreshMenu(touchmenu)
        if items[1].url then NetworkMgr:afterWifiAction() end
    end)
end

function Manager:importFolder(touchmenu)
    util.makePath(self.data_dir)
    local items = {}
    for i, name in ipairs(self:newZips()) do
        items[i] = { title = name, zip = self.data_dir .. "/" .. name }
    end
    if #items > 0 then return self:import(items, touchmenu) end
    UIManager:show(InfoMessage:new{
        text = T(_("No new dictionaries. Copy Yomitan zips to this folder, without extracting them:\n\n%1"), self.data_dir),
    })
end

function Manager:chooseFile(touchmenu)
    local PathChooser = require("ui/widget/pathchooser")
    UIManager:show(PathChooser:new{
        select_directory = false,
        path = G_reader_settings:readSetting("home_dir") or Device.home_dir or self.data_dir,
        file_filter = function(name) return name:lower():match("%.zip$") ~= nil end,
        onConfirm = function(path)
            self:import({ { title = basename(path), zip = path } }, touchmenu)
        end,
    })
end

function Manager:confirmDelete(title, delete)
    UIManager:show(ConfirmBox:new{ text = T(_("Delete %1?"), title), ok_text = _("Delete"), ok_callback = delete })
end

function Manager:confirmDownload(source, touchmenu)
    if source.font and Strokes.installed() then -- it has no updates, and is in no list to delete it from
        return self:confirmDelete(source.title, function()
            os.remove(Strokes.path)
            self:refreshMenu(touchmenu)
        end)
    end
    UIManager:show(ConfirmBox:new{
        text = T(_("Download %1?\nAbout %2 MB."), source.text, source.size) .. "\n\n" .. source.licence,
        ok_text = _("Download"),
        ok_callback = function()
            NetworkMgr:runWhenOnline(function()
                self:import({ { title = source.title, url = source.url, name = source.name, font = source.font } }, touchmenu)
            end)
        end,
    })
end

-- Updates

-- Splits the answers into import items, lines for the question, and errors.
function Manager.compareIndexes(dictionaries, answers)
    local items, lines, errors = {}, {}, {}
    for i, item in ipairs(dictionaries) do
        local info, answer = item.info, answers[i]
        local title = Importer.baseTitle(info.title)
        if not answer.revision then
            table.insert(errors, title .. ": " .. tostring(answer.err))
        elseif item.broken or Manager.isNewer(answer.revision, info.revision) then
            local url = type(answer.download_url) == "string" and answer.download_url or info.download_url
            if Manager.isHttps(url) then
                table.insert(items, {
                    title = title, url = url, replaces = item.file,
                    name = item.file:gsub("%.db$", "") .. ".zip",
                })
                table.insert(lines, T(_("%1: %2 (installed: %3)"), title, answer.revision, info.revision))
            else
                table.insert(errors, title .. ": " .. _("the download address is not https"))
            end
        end
    end
    return items, lines, errors
end

function Manager:updatable()
    local list = {}
    for _, item in ipairs(self:dictionaries()) do
        if item.info.updatable and Manager.isHttps(item.info.index_url) then table.insert(list, item) end
    end
    return list
end

-- Runs the function in a coroutine, unless an import is already running.
function Manager:runInBackground(func)
    if running then return end
    running, stopped = "background", false
    UIManager:preventStandby()
    coroutine.wrap(function()
        util.makePath(self.update_dir)
        self:cleanUp()
        local ok, err = xpcall(func, debug.traceback)
        if not ok then logger.err("hayabiki: automatic update failed:", err) end
        self:cleanUp()
        self.save()
        UIManager:allowStandby()
        running = false
    end)()
end

function Manager:stopBackground()
    stopped = running == "background"
    if background_pid then ffiutil.terminateSubProcess(background_pid) end
end

-- Moves an imported update to its place. The old file must not be open: the Kindle's storage fails on deleted files.
function Manager:install(new_path, replaces)
    self.close_files()
    local path = self.db_dir .. "/" .. basename(new_path)
    local ok, err = os.rename(new_path, path)
    if ok then self:register(path, replaces) end
    self:changed()
    return ok, err
end

-- Inside Trapper:wrap().
function Manager:updatePlugin()
    local message = InfoMessage:new{ text = _("Updating the plugin…") }
    UIManager:show(message)
    UIManager:forceRePaint()
    local zip = self.data_dir .. "/plugin.zip"
    local completed, version, err = Trapper:dismissableRunInSubprocess(function()
        local ok, download_err = download(Updater.ZIP_URL, zip, zip .. ".part", function() return true end)
        if not ok then return false, download_err end
        local unpacked, unpack_err = Updater.unpack(zip, self.plugin_dir)
        return unpacked or false, unpack_err
    end, message)
    os.remove(zip)
    os.remove(zip .. ".part")
    UIManager:close(message)
    if not completed then return end
    local installed
    if version then
        installed, err = Updater.replace(self.plugin_dir) -- not in the subprocess, which a tap kills
    end
    if installed then
        UIManager:askForRestart(T(_("Version %1 is installed. KOReader has to restart to use it."), version))
    else
        UIManager:show(InfoMessage:new{ text = _("The plugin could not be updated:") .. "\n" .. tostring(err) })
    end
end

function Manager:checkUpdates(touchmenu)
    local list = self:updatable()
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            local message = InfoMessage:new{ text = _("Checking for updates…") }
            UIManager:show(message)
            UIManager:forceRePaint()
            local completed, answers = Trapper:dismissableRunInSubprocess(function()
                local results = fetchIndexes(list)
                local meta, err = fetchText(Updater.META_URL)
                results.plugin, results.plugin_err = Updater.version(meta), err
                return results
            end, message)
            UIManager:close(message)
            if not completed then return end
            if type(answers) ~= "table" then
                UIManager:show(InfoMessage:new{ text = _("Could not check for updates.") })
                return
            end
            local items, lines, errors = Manager.compareIndexes(list, answers)
            if not answers.plugin then
                table.insert(errors, _("This plugin") .. ": " .. tostring(answers.plugin_err or _("no version found")))
            elseif Manager.isNewer(answers.plugin, self.version)
                and Trapper:confirm(T(_("Version %1 of this plugin is available (installed: %2)."), answers.plugin, self.version),
                    _("Not now"), _("Update")) then
                return self:updatePlugin()
            end
            local failures = #errors > 0 and "\n\n" .. _("Could not check:") .. "\n" .. table.concat(errors, "\n") or ""
            if #items == 0 then
                UIManager:show(InfoMessage:new{ text = _("No updates.") .. failures })
                return
            end
            UIManager:show(ConfirmBox:new{
                text = _("Updates available:") .. "\n" .. table.concat(lines, "\n") .. failures,
                ok_text = _("Update"),
                ok_callback = function() self:import(items, touchmenu) end,
            })
        end)
    end)
end

-- Menu

function Manager:showDetails(item, touchmenu)
    local TextViewer = require("ui/widget/textviewer")
    local info, lines = item.info, {}
    local function add(label, value)
        if value and value ~= "" then table.insert(lines, label .. " " .. value) end
    end
    if item.broken then
        table.insert(lines, _("This file cannot be used. Import or download the dictionary again."))
        add(_("Error:"), item.broken)
    end
    add(_("Revision:"), info.revision)
    local labels = { term = _("Words:"), freq = _("Frequencies:"), pitch = _("Pitch accents:"), kanji = _("Kanji:") }
    for _, kind in ipairs({ "term", "kanji", "freq", "pitch" }) do
        if info.kinds[kind] then add(labels[kind], util.getFormattedSize(info.counts[kind] or 0)) end
    end
    add(_("Size:"), util.getFriendlySize(lfs.attributes(item.path, "size") or 0))
    add(_("Author:"), info.author)
    for _, text in ipairs({ info.description or "", info.attribution or "" }) do
        if text ~= "" then table.insert(lines, "\n" .. text) end
    end
    local viewer
    viewer = TextViewer:new{
        title = info.title,
        title_multilines = true,
        text = table.concat(lines, "\n"),
        buttons_table = { {
            {
                text = _("Delete"),
                callback = function()
                    self:confirmDelete(info.title, function()
                        UIManager:close(viewer)
                        self:delete(item)
                        self:refreshMenu(touchmenu)
                    end)
                end,
            },
            { text = _("Close"), callback = function() UIManager:close(viewer) end },
        } },
    }
    UIManager:show(viewer)
end

function Manager:showOrder(touchmenu)
    local SortWidget = require("ui/widget/sortwidget")
    local entries = {}
    for i, item in ipairs(self:dictionaries()) do
        entries[i] = { text = item.info.title, file = item.file }
    end
    UIManager:show(SortWidget:new{
        title = _("Order of the dictionaries"),
        item_table = entries,
        callback = function()
            local order = {}
            for i, entry in ipairs(entries) do order[i] = entry.file end
            self.settings.order = order
            self:changed()
            self:refreshMenu(touchmenu)
        end,
    })
end

function Manager:sortTitle()
    local path = self:sortPath()
    for _, item in ipairs(self:dictionaries()) do
        if item.path == path then return item.info.title end
    end
    return self.settings.frequency == false and _("off") or _("none")
end

function Manager:frequencyMenu()
    local function option(text, value)
        return {
            text = text,
            radio = true,
            checked_func = function() return self.settings.frequency == value end,
            callback = function()
                self.settings.frequency = value
                self:changed()
            end,
        }
    end
    local menu = { option(_("Automatic: the first one enabled"), nil) }
    for _, item in ipairs(self:dictionaries()) do
        if item.enabled and item.info.kinds.freq then
            table.insert(menu, option(item.info.title, item.file))
        end
    end
    table.insert(menu, option(_("Off"), false))
    return menu
end

function Manager:showAnkiFields()
    local keys = { "reading", "sort", "query", "pitch" }
    local labels = { reading = _("Reading"), sort = _("Dictionary form"), query = _("Text in the book"), pitch = _("Pitch accent") }
    local names, fields = Anki.fields(), {}
    for i, key in ipairs(keys) do fields[i] = { description = labels[key], text = names[key], hint = _("left out") } end
    local dialog
    dialog = require("ui/widget/multiinputdialog"):new{
        title = _("Fields of the note"),
        fields = fields,
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Save"), callback = function()
                self.settings.anki_fields = {}
                for i, text in ipairs(dialog:getFields()) do self.settings.anki_fields[keys[i]] = util.trim(text) end
                self.save()
                UIManager:close(dialog)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Manager:importMenu()
    return {
        {
            text_func = function() return T(_("Import new zips (%1)"), #self:newZips()) end,
            help_text = T(_("Imports the Yomitan zips in this folder:\n\n%1"), self.data_dir),
            keep_menu_open = true,
            callback = function(touchmenu) self:importFolder(touchmenu) end,
        },
        {
            text = _("Choose file…"),
            keep_menu_open = true,
            callback = function(touchmenu) self:chooseFile(touchmenu) end,
        },
        {
            text = _("Delete zips after importing"),
            help_text = _("Only the zips in the dictionary folder. Downloaded zips are always deleted."),
            checked_func = function() return self.settings.delete_zip == true end,
            callback = function()
                self.settings.delete_zip = not self.settings.delete_zip or nil
                self.save()
            end,
        },
    }
end

-- By address, as JMdict with and without examples have the same title; by title for zips from elsewhere.
function Manager:isInstalled(source)
    if source.font then return Strokes.installed() end
    for _, item in ipairs(self:dictionaries()) do
        local url = item.info.download_url
        if url == source.url
            or (url or "") == "" and Importer.baseTitle(item.info.title):find(source.title, 1, true) == 1 then
            return true
        end
    end
    return false
end

function Manager:downloadMenu()
    local menu = {}
    for i, source in ipairs(DOWNLOADS) do
        menu[i] = {
            text = source.text,
            help_text = source.licence .. "\n\n" .. OTHER_DICTIONARIES,
            separator = source.last,
            checked_func = function() return self:isInstalled(source) end,
            keep_menu_open = true,
            callback = function(touchmenu) self:confirmDownload(source, touchmenu) end,
        }
    end
    menu[#menu].separator = true
    table.insert(menu, {
        text = _("Other dictionaries"),
        keep_menu_open = true,
        callback = function() UIManager:show(InfoMessage:new{ text = OTHER_DICTIONARIES }) end,
    })
    return menu
end

function Manager:dictionaryItem(item)
    local settings = self.settings
    return {
        text = item.broken and T(_("%1 (import again)"), item.info.title) or item.info.title,
        checked_func = function() return not item.broken and not settings.disabled[item.file] end,
        callback = function(touchmenu)
            if item.broken then return self:showDetails(item, touchmenu) end
            settings.disabled[item.file] = not settings.disabled[item.file] or nil
            self:changed()
        end,
        hold_callback = function(touchmenu) self:showDetails(item, touchmenu) end,
    }
end

-- Always the same table, refilled, so that an open menu shows the changes.
function Manager:dictionariesMenu()
    local menu = self.menu
    for i = #menu, 1, -1 do menu[i] = nil end
    for i, item in ipairs(self:dictionaries()) do menu[i] = self:dictionaryItem(item) end
    if #menu > 0 then menu[#menu].separator = true end
    util.arrayAppend(menu, {
        {
            text = _("Download"),
            help_text = OTHER_DICTIONARIES,
            sub_item_table_func = function() return self:downloadMenu() end,
        },
        {
            text = _("Import dictionaries"),
            sub_item_table_func = function() return self:importMenu() end,
        },
        {
            text = _("Order"),
            enabled_func = function() return #self:dictionaries() > 1 end,
            keep_menu_open = true,
            callback = function(touchmenu) self:showOrder(touchmenu) end,
        },
    })
    return menu
end

function Manager:popupMenu()
    local options = self.settings.popup
    local function set(key, value)
        options[key] = value
        self.save()
    end
    local function toggle(key, text, help)
        return {
            text = text,
            help_text = help,
            checked_func = function() return options[key] ~= false end,
            callback = function() set(key, options[key] == false or nil) end,
        }
    end
    local function pitch(text, value)
        return {
            text = text,
            radio = true,
            checked_func = function() return options.pitch == value end,
            callback = function() set("pitch", value) end,
        }
    end
    local pitch_names = { [false] = _("off"), number = _("number") }
    return {
        toggle("furigana", _("Furigana above the word"), _("When off, the reading has a line of its own.")),
        toggle("tags", _("Tags"), _("How common the word is, the part of speech and the dictionary. Tap them in the popup to see what they mean.")),
        toggle("frequency", _("Frequency"), _("One box per frequency dictionary. Sorting by frequency does not depend on it.")),
        {
            text_func = function() return T(_("Pitch accent: %1"), pitch_names[options.pitch] or _("line and number")) end,
            sub_item_table = { pitch(_("Line and number"), nil), pitch(_("Number"), "number"), pitch(_("Off"), false) },
        },
        toggle("forms", _("Other forms"), _("JMdict's table of the other spellings and readings of a word.")),
        {
            text = _("Compact definitions"),
            help_text = _("The translations of a sense in one line. Anki notes do not change."),
            checked_func = function() return options.compact == true end,
            callback = function() set("compact", not options.compact or nil) end,
        },
    }
end

function Manager:menuItems()
    return {
        {
            text = _("Dictionaries"),
            sub_item_table_func = function() return self:dictionariesMenu() end,
        },
        {
            text = _("Popup"),
            sub_item_table_func = function() return self:popupMenu() end,
        },
        {
            text_func = function() return T(_("Sort by frequency: %1"), self:sortTitle()) end,
            help_text = _("Common words first, by this frequency dictionary."),
            sub_item_table_func = function() return self:frequencyMenu() end,
        },
        {
            text = _("Check for updates"),
            help_text = _("Of the dictionaries, at the address each one's zip gives, and of this plugin, on GitHub."),
            keep_menu_open = true,
            callback = function() self:checkUpdates() end,
        },
        {
            text = _("Update dictionaries automatically"),
            help_text = _("Every two weeks, and only when Wi-Fi is already on: it is never turned on for this, and mobile data is not used. New versions are downloaded in the background and imported once the book is closed, or after three days with it open. This plugin itself is only updated from \"Check for updates\"."),
            checked_func = function() return self.settings.auto_update ~= false end,
            callback = function()
                self.settings.auto_update = self.settings.auto_update == false
                self.save()
                AutoUpdate.schedule(self, 5)
            end,
        },
        Anki.available() and {
            text = _("Anki notes like Yomitan's"),
            help_text = _("Furigana, reading, glossary, pitch accent and the sentence of the book, in the notes of the Anki plugin. Hold to change the names of the fields."),
            checked_func = function() return self.settings.anki ~= false end,
            callback = function()
                self.settings.anki = self.settings.anki == false
                self.save()
            end,
            hold_callback = function() self:showAnkiFields() end,
        } or nil,
    }
end

function Manager:refreshMenu(touchmenu)
    self:dictionariesMenu()
    if touchmenu and touchmenu.updateItems then touchmenu:updateItems() end
end

return Manager
