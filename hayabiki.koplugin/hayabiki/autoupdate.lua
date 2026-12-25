--- Updates the dictionaries by itself: downloads while Wi-Fi happens to be on, imports with no book open.
-- E-readers are mostly in airplane mode, so it tries whenever something changes and never turns Wi-Fi on.

local Device = require("device")
local DictQuickLookup = require("ui/widget/dictquicklookup")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local DAY = 24 * 60 * 60
local INTERVAL = 14 * DAY -- JMdict changes a little every day, and takes minutes to import on a Kindle
local MAX_WAIT = 3 * DAY -- then it is imported with the book open
local RETRY = 60 * 60
local MIN_BATTERY = 20
local MIN_SPACE = 300 * 1024 * 1024

local AutoUpdate = { retry_at = 0 }

local current -- the manager of the open book or file browser

local function connected()
    if not NetworkMgr:isConnected() then return false end
    if not Device:isAndroid() then return true end
    local _, kind = require("android").getNetworkInfo()
    return tonumber(kind) ~= require("ffi").C.ANETWORK_MOBILE
end

local function isReading()
    return require("apps/reader/readerui").instance ~= nil
end

local function hasPower()
    if not Device:hasBattery() then return true end
    local powerd = Device:getPowerDevice()
    return powerd:isCharging() or powerd:getCapacity() >= MIN_BATTERY
end

local function hasSpace(dir)
    local available = util.diskUsage(dir).available
    return not available or available >= MIN_SPACE
end

-- Enabled dictionaries not checked in the last two weeks. A date in the future comes from a wrong clock.
function AutoUpdate.due(manager, now)
    local list = {}
    for _, item in ipairs(manager:updatable()) do
        local checked = manager.settings.checked[item.file]
        if item.enabled and (not checked or now - checked >= INTERVAL or checked > now + DAY) then table.insert(list, item) end
    end
    return list
end

-- Updates that can be imported now.
function AutoUpdate.ready(manager, now, reading)
    local files = {}
    for file, update in pairs(manager.settings.pending) do
        if not reading or now - update.since >= MAX_WAIT or update.since > now + DAY then table.insert(files, file) end
    end
    table.sort(files)
    return files
end

local function downloadUpdates(manager, list)
    local settings, now = manager.settings, os.time()
    AutoUpdate.retry_at = now + RETRY
    local text = manager:runItem({ check = list }, nil, true)
    local decoded, answers = pcall(require("json").decode, text or "")
    if not decoded or type(answers) ~= "table" then return end
    local items = manager.compareIndexes(list, answers)
    local new = {}
    for _, item in ipairs(items) do new[item.replaces] = true end
    for i, item in ipairs(list) do
        if answers[i].revision and not new[item.file] then settings.checked[item.file] = now end
    end
    for _, item in ipairs(items) do
        local file = item.replaces
        item.zip, item.download_only = manager:updateZip(file), true
        local ok, err = manager:runItem(item, nil, true)
        if ok then
            settings.pending[file] = { since = now, title = item.title }
            settings.checked[file] = now
        else
            logger.warn("hayabiki:", item.url, err)
            if err == "cancelled" or not connected() then
                AutoUpdate.retry_at = 0
                return
            end
            settings.checked[file] = now - INTERVAL + DAY
        end
    end
end

local function importUpdate(manager, file)
    local title = manager.settings.pending[file].title
    local db_path, err = manager:runItem({ title = title, zip = manager:updateZip(file) }, nil, true)
    if db_path then
        local co = coroutine.running()
        while #DictQuickLookup.window_list > 0 do
            UIManager:scheduleIn(5, function() coroutine.resume(co) end)
            coroutine.yield()
        end
        if not manager.settings.pending[file] then return end -- deleted meanwhile
        db_path, err = current:install(db_path, file)
    end
    if db_path then return title end
    logger.warn("hayabiki:", title, err)
    if err ~= "cancelled" then manager:dropUpdate(file) end
    return nil, err
end

function AutoUpdate.run(manager)
    local now = os.time()
    if manager.settings.auto_update == false then return end
    local list = now >= AutoUpdate.retry_at and connected() and AutoUpdate.due(manager, now) or {}
    if #list == 0 and #AutoUpdate.ready(manager, now, isReading()) == 0 then return end
    if not hasPower() or not hasSpace(manager.data_dir) then return end
    manager:runInBackground(function()
        if #list > 0 then downloadUpdates(manager, list) end
        local updated = {}
        for _, file in ipairs(AutoUpdate.ready(manager, now, isReading())) do
            local title, err = importUpdate(manager, file)
            if err == "cancelled" then break end
            if title then table.insert(updated, title) end
        end
        if #updated > 0 and not isReading() then
            UIManager:show(Notification:new{ text = T(_("Dictionaries updated: %1"), table.concat(updated, ", ")) })
        end
    end)
end

local function attempt()
    AutoUpdate.run(current)
end

function AutoUpdate.schedule(manager, seconds)
    current = manager
    UIManager:unschedule(attempt)
    UIManager:scheduleIn(seconds, attempt)
end

return AutoUpdate
