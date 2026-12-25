local Anki = require("hayabiki/anki")
local AutoUpdate = require("hayabiki/autoupdate")
local Conjugation = require("hayabiki/conjugation")
local DataStorage = require("datastorage")
local DictQuickLookup = require("ui/widget/dictquicklookup")
local Headword = require("hayabiki/headword")
local InfoMessage = require("ui/widget/infomessage")
local LanguageSupport = require("languagesupport")
local Lookup = require("hayabiki/lookup")
local Manager = require("hayabiki/manager")
local Memory = require("hayabiki/memory")
local ReaderDictionary = require("apps/reader/modules/readerdictionary")
local Renderer = require("hayabiki/renderer")
local Screen = require("device").screen
local Strokes = require("hayabiki/strokes")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

local NAME = "Japanese dictionary"
local CHARACTER_SIZE = 140 -- on the page of a kanji
local STUB = "/hayabiki/hayabiki.ifo"

local lookup
local deinflections = {} -- results of the deinflector since the last lookup, in order
local registered -- KOReader lists the stub dictionary, so it handles its order and state

local function recordDeinflections(deinflector)
    if deinflector._hayabiki_deinflect then return end
    local deinflectVerbatim = deinflector.deinflectVerbatim
    deinflector.deinflectVerbatim = function(self, text)
        if not lookup:hasTerms() then return deinflectVerbatim(self, text) end
        self:init()
        return Conjugation.deinflect(self.rules, text)
    end
    deinflector._hayabiki_deinflect = deinflector.deinflect
    deinflector.deinflect = function(self, ...)
        local results = self:_hayabiki_deinflect(...)
        util.arrayAppend(deinflections, results)
        return results
    end
end

-- Part-of-speech mask and deinflection of each word: the list KOReader looks up
-- ends with the deinflections, in the same order.
local function takeDeinflections(words)
    local rules, forms, offset = {}, {}, #deinflections - #words
    for i, word in ipairs(words) do
        local form = deinflections[offset + i]
        if form and form.term == word then rules[i], forms[i] = form.rules, form end
    end
    deinflections = {}
    return rules, forms
end

local function deinflector()
    local japanese = LanguageSupport.plugins and LanguageSupport.plugins.japanese
    return japanese and japanese.deinflector
end

local function hookDeinflector()
    if deinflector() then recordDeinflections(deinflector()) end
end

local function deinflect(text)
    local own = deinflector()
    return own and own._hayabiki_deinflect and own:_hayabiki_deinflect(text) or { { term = text, rules = 0, reasons = {} } }
end

-- An .ifo with no index: sdcv skips it, KOReader lists it among the
-- dictionaries, which gives ours an order, a switch and per-book settings.
local function writeStub(dictionary)
    local path = dictionary.data_dir .. STUB
    if lfs.attributes(path, "mode") == "file" then return end
    util.makePath((util.splitFilePathName(path)))
    local file = io.open(path, "w")
    if not file then return end
    file:write("StarDict's dict ifo file\nversion=3.0.0\nbookname=", NAME,
        "\nwordcount=1\nidxfilesize=1\nsametypesequence=h\nlang=ja-en\n")
    file:close()
    dictionary.dicts_order[path] = 0 -- first, as until now; KOReader puts new ones last
    G_reader_settings:saveSetting("dicts_order", dictionary.dicts_order)
end

-- KOReader looks some words up again by the title of their page, "reading【expression】".
local function pagesOf(word, rules)
    local reading, expression = word:match("^(.-)【(.+)】$")
    if not expression then return lookup:pages(word, rules) end
    local pages = {}
    for _, page in ipairs(lookup:pages(expression)) do
        if page.reading == reading then table.insert(pages, page) end
    end
    return pages
end

-- Position of the first result of a dictionary that comes after ours, or the end.
local function insertPosition(results, before)
    for i, result in ipairs(results) do
        if not before[result.dict] then return i end
    end
    return #results + 1
end

local function toResult(page, form)
    local result = lookup:toResult(page, NAME)
    result.hayabiki.conjugation = form and page.entries[1] and Conjugation.reasons(form, page.entries[1].rows) or {}
    return result
end

local function ownResults(words, rules, forms, results, only_last)
    if only_last then
        local first = 1
        for i, found in ipairs(results) do
            if #found > 0 then first = i + 1 end
        end
        local hit = lookup:lastHit(words, rules, first)
        if hit then results[hit] = { { dict = NAME, word = words[hit], definition = "" } } end
        return
    end
    local all, found = {}, {}
    for i, word in ipairs(words) do
        all[i] = {}
        for j, page in ipairs(pagesOf(word, rules[i])) do
            all[i][j] = toResult(page, forms[i])
            table.insert(found, page)
        end
    end
    if util.hasCJKChar(words[1]) and not words[1]:find("【", 1, true) then
        all.shorter = {}
        for i, item in ipairs(lookup:shorter(words[1], deinflect, found)) do
            all.shorter[i] = toResult(item.page, item.form)
        end
    end
    return all
end

-- Opens the page of a kanji over the popup, as a link does.
local function showKanji(popup, character)
    local page = lookup:kanjiPage(character)
    if not page then return false end
    local result = toResult(page)
    local dictionary = popup.ui.dictionary
    dictionary.highlight = nil -- only the first popup keeps it
    dictionary:showDict(character, { result })
    return true
end

local function hookReaderDictionary()
    if ReaderDictionary._hayabiki_rawSdcv then return end
    ReaderDictionary._hayabiki_rawSdcv = ReaderDictionary.rawSdcv

    ReaderDictionary.rawSdcv = function(self, words, dict_names, ...)
        local rules, forms = takeDeinflections(words)
        local names = dict_names or self.enabled_dict_names or {}
        if not util.arrayContains(names, NAME) or not lookup:hasTerms() then
            return self:_hayabiki_rawSdcv(words, dict_names, ...)
        end
        -- Ours also stand in for older copies of the same dictionaries, at the place of the first one.
        local others, before, reached = {}, {}, false
        for _, name in ipairs(names) do
            if name == NAME or lookup:replaces(name) then
                reached = true
            else
                table.insert(others, name)
                before[name] = not reached
            end
        end
        local cancelled, results = false, nil
        if #others > 0 then
            cancelled, results = self:_hayabiki_rawSdcv(words, others, ...)
        end
        results = results or {}
        for i = 1, #words do
            results[i] = results[i] or {}
        end
        if not cancelled then
            -- Without names the caller only wants the longest word that exists.
            local ok, own = pcall(ownResults, words, rules, forms, results, dict_names == nil)
            if not ok then
                logger.err("hayabiki: lookup failed:", own)
            elseif own then
                for i, pages in ipairs(own) do
                    local position = insertPosition(results[i], before)
                    for j, page in ipairs(pages) do
                        table.insert(results[i], position + j - 1, page)
                    end
                end
                util.arrayAppend(results[#words], own.shorter or {})
            end
        end
        return cancelled, results
    end

    local updateSdcvDictNamesOptions = ReaderDictionary.updateSdcvDictNamesOptions
    ReaderDictionary.updateSdcvDictNamesOptions = function(self, ...)
        updateSdcvDictNamesOptions(self, ...)
        if not registered and lookup:hasTerms() then
            table.insert(self.enabled_dict_names, 1, NAME)
        end
    end

    -- After KOReader's own cleaning, which strips the HTML of dictionaries it has not listed yet.
    local showDict = ReaderDictionary.showDict
    ReaderDictionary.showDict = function(self, word, results, ...)
        Renderer.font_size = Screen:scaleBySize(G_reader_settings:readSetting("dict_font_size") or 20)
        Renderer.max_width = 0.93 * (Screen:getWidth() - Screen:scaleBySize(110)) / Renderer.font_size -- without the margins
        for _, result in ipairs(results or {}) do
            if result.hayabiki then Lookup.showPage(result) end
        end
        return showDict(self, word, results, ...)
    end

    local onHtmlDictionaryLinkTapped = ReaderDictionary.onHtmlDictionaryLinkTapped
    ReaderDictionary.onHtmlDictionaryLinkTapped = function(self, dictionary, link)
        local note = link.uri and Renderer.noteOf(link.uri)
        if not note then return onHtmlDictionaryLinkTapped(self, dictionary, link) end
        UIManager:show(InfoMessage:new{ text = note, show_icon = false })
    end

    -- The title bar names the dictionaries of the page, as with KOReader's own.
    local changeDictionary = DictQuickLookup.changeDictionary
    DictQuickLookup.changeDictionary = function(self, index, skip_update)
        changeDictionary(self, index, true)
        local result = self.results[index]
        if not result then return end
        if result.hayabiki then
            self.displaydictname = self.displaydictname:gsub(NAME, function() return result.hayabiki.dictionary end, 1)
            if result.dictionary_resource_directory then self.definition = Renderer.nameFonts(self.definition) end
        end
        Headword.set(self, result.hayabiki and result.page, result.hayabiki and lookup:kanjiOf(result.page.expression))
        if not skip_update then self:update() end
    end
end

local JapaneseDict = WidgetContainer:extend{
    name = "hayabiki",
    is_doc_only = false,
}

function JapaneseDict:init()
    self.settings = G_reader_settings:readSetting("hayabiki", {})
    self.settings.popup = self.settings.popup or {}
    Renderer.options, Renderer.colors = self.settings.popup, Screen:isColorEnabled()
    local data_dir = DataStorage:getFullDataDir() .. "/data/hayabiki"
    Strokes.path = data_dir .. "/" .. Strokes.FILE
    Strokes.size = Screen:scaleBySize(CHARACTER_SIZE)
    Strokes.plain = function(character) return Headword.character(character, CHARACTER_SIZE) end
    self.manager = Manager:new{
        data_dir = data_dir,
        plugin_dir = self.path,
        version = self.version,
        settings = self.settings,
        save = function() G_reader_settings:saveSetting("hayabiki", self.settings) end,
        on_change = function() self:onDictionariesChanged() end,
        close_files = function() lookup:close() end,
    }
    if lookup then lookup:close() end
    lookup = Lookup:new(function() return self.manager:dictionaries(), self.manager:sortPath() end)
    if registered == nil then
        registered = lfs.attributes(self.ui.dictionary.data_dir .. STUB, "mode") == "file"
    end
    hookReaderDictionary()
    hookDeinflector()
    Memory.hook()
    Headword.hook(showKanji)
    Anki.hook(self.settings)
    if not registered then self.ui.dictionary:updateSdcvDictNamesOptions() end
    self.ui.menu:registerToMainMenu(self)
    AutoUpdate.schedule(self.manager, 15) -- a book was opened or closed
end

function JapaneseDict:onNetworkConnected()
    AutoUpdate.schedule(self.manager, 5)
end

function JapaneseDict:onResume()
    AutoUpdate.schedule(self.manager, 20) -- Wi-Fi may come back by itself, without the event above
end

function JapaneseDict:onDictionariesChanged()
    lookup:close()
    if lookup:hasTerms() then writeStub(self.ui.dictionary) end
    self.ui.dictionary:updateSdcvDictNamesOptions()
end

function JapaneseDict:addToMainMenu(menu_items)
    menu_items.hayabiki = {
        text = _("Japanese dictionary (Hayabiki)"),
        sorting_hint = "search",
        sub_item_table_func = function() return self.manager:menuItems() end,
    }
end

function JapaneseDict:onReaderReady()
    hookDeinflector()
end

-- The files must not stay open while the storage is handed to a computer.
function JapaneseDict:onSuspend()
    lookup:close()
end
function JapaneseDict:onUsbPlugIn()
    self.manager:stopBackground()
    lookup:close()
end
JapaneseDict.onCloseWidget = JapaneseDict.onSuspend

return JapaneseDict
