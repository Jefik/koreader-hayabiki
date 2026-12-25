local Database = require("hayabiki/database")
local Importer = require("hayabiki/importer")
local Renderer = require("hayabiki/renderer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

local MAX_PAGES = 32 -- per word, as Yomitan's default
local MAX_LENGTH = 20 -- of a text whose beginnings are looked up, as japanese.koplugin's default
local CACHE_SIZE = 16

local Lookup = {}
Lookup.__index = Lookup

-- list_dictionaries returns the manager's ordered list and the file of the
-- dictionary to sort by (false to sort by score alone).
function Lookup:new(list_dictionaries)
    return setmetatable({ list_dictionaries = list_dictionaries }, self)
end

function Lookup:open()
    if self.dictionaries then return self.dictionaries end
    self.dictionaries, self.cache, self.cached_words = {}, {}, {}
    local list, sort_path = self.list_dictionaries()
    for _, item in ipairs(list) do
        if item.enabled then
            local db, err = Database.open(item.path)
            if db then
                table.insert(self.dictionaries, { db = db, info = db.info, item = item, sorts = item.path == sort_path })
            else
                logger.warn("hayabiki: cannot open", item.path, err)
            end
        end
    end
    return self.dictionaries
end

function Lookup:close()
    for _, dictionary in ipairs(self.dictionaries or {}) do
        dictionary.db:close()
    end
    self.dictionaries, self.cache, self.cached_words = nil, nil, nil
end

-- Calls a method of a dictionary's database. A damaged file only takes its own
-- dictionary away: the menu then offers to import it again.
local function call(dictionary, method, ...)
    if dictionary.item.broken then return {} end
    local ok, result = pcall(dictionary.db[method], dictionary.db, ...)
    if ok then return result end
    logger.err("hayabiki:", dictionary.item.path, result)
    dictionary.item.broken = tostring(result):match("[^\n]*")
    return {}
end

function Lookup:hasTerms()
    for _, dictionary in ipairs(self:open()) do
        if dictionary.info.kinds.term or dictionary.info.kinds.kanji then return true end
    end
    return false
end

-- The title without its date. The dictionaries KOReader downloads end in "-ja-en".
local function plainTitle(title)
    return (Importer.baseTitle(title):gsub("%-ja%-en$", ""))
end

-- Whether a StarDict dictionary is another copy of one of these, whose results would only be repeated.
function Lookup:replaces(name)
    for _, dictionary in ipairs(self:open()) do
        if dictionary.info.kinds.term and not dictionary.item.broken
            and plainTitle(dictionary.info.title) == plainTitle(name) then
            return true
        end
    end
    return false
end

local function isKanji(word)
    return word:find("^[\227-\244][\128-\191]+$") ~= nil
end

-- Index of the last word any dictionary has, or nil. Stops looking at first.
-- rules has the part-of-speech mask of each word, by index.
function Lookup:lastHit(words, rules, first)
    for i = #words, first, -1 do
        for _, dictionary in ipairs(self:open()) do
            local kinds = dictionary.info.kinds
            if kinds.term and call(dictionary, "exists", words[i], rules[i]) == true
                or kinds.kanji and isKanji(words[i]) and (call(dictionary, "kanji", words[i]) or {}).meanings then
                return i
            end
        end
    end
end

-- Values to compare one after the other: lowest first, or highest when the
-- dictionary counts occurrences. Jiten gives all readings of a word the same
-- rank and tells them apart only in the kana value, so all of them count.
local function sortValues(dictionary, items)
    local occurrences = dictionary.info.frequency_mode == "occurrence-based"
    local values = {}
    for i, item in ipairs(items) do
        values[i] = occurrences and -item.value or item.value
    end
    table.sort(values)
    return values
end

local function comparePages(a, b)
    if a.exact ~= b.exact then return a.exact end
    for i = 1, math.max(#a.sort_values, #b.sort_values) do
        local x, y = a.sort_values[i] or math.huge, b.sort_values[i] or math.huge
        if x ~= y then return x < y end
    end
    if a.dictionary_index ~= b.dictionary_index then return a.dictionary_index < b.dictionary_index end
    if a.score ~= b.score then return a.score > b.score end
    if #a.expression ~= #b.expression then return #a.expression > #b.expression end
    if a.row_count ~= b.row_count then return a.row_count > b.row_count end -- 田中 the surname before 田中 in Taiwan
    return a.position < b.position
end

local function addSortValues(pages, dictionaries)
    for _, dictionary in ipairs(dictionaries) do
        for _, page in ipairs(dictionary.sorts and dictionary.info.kinds.freq and pages or {}) do
            page.sort_values = sortValues(dictionary, call(dictionary, "frequencies", page.expression, page.reading))
        end
    end
end

local function addMeta(page, dictionaries)
    for _, dictionary in ipairs(dictionaries) do
        local kinds = dictionary.info.kinds
        if kinds.freq then
            local items = call(dictionary, "frequencies", page.expression, page.reading)
            if #items > 0 then
                table.insert(page.frequencies, { title = dictionary.info.title, items = items })
            end
        end
        if kinds.pitch then
            local items = call(dictionary, "pitches", page.expression, page.reading)
            if #items > 0 then
                table.insert(page.pitches, { title = dictionary.info.title, items = items })
            end
        end
    end
end

local function redirectTarget(page)
    local target
    for _, entry in ipairs(page.entries) do
        for _, row in ipairs(entry.rows) do
            if not row.redirect then return end
            target = target or row.redirect
        end
    end
    return target
end

-- As Yomitan does.
local function sortTags(tags)
    table.sort(tags, function(a, b)
        if a.position ~= b.position then return a.position < b.position end
        return a.name < b.name
    end)
end

local function addTags(tags, seen, new)
    for _, tag in ipairs(new or {}) do
        if not seen[tag.name] then
            seen[tag.name] = true
            table.insert(tags, tag)
        end
    end
end

function Lookup:search(word, rules)
    local dictionaries = self:open()
    local pages, by_headword = {}, {}
    for index, dictionary in ipairs(dictionaries) do
        for _, row in ipairs(dictionary.info.kinds.term and call(dictionary, "rows", word, rules) or {}) do
            local key = row.expression .. "\t" .. row.reading
            local page = by_headword[key]
            if not page then
                page = {
                    expression = row.expression, reading = row.reading,
                    entries = {}, frequencies = {}, pitches = {}, tags = {}, sort_values = {}, dictionaries = dictionaries,
                    exact = row.expression == word, dictionary_index = index, score = row.score,
                    position = #pages + 1, row_count = 0, word = word,
                }
                by_headword[key] = page
                table.insert(pages, page)
            end
            page.score = math.max(page.score, row.score)
            page.row_count = page.row_count + 1
            local entry = page.entries[#page.entries]
            if not entry or entry.index ~= index then
                entry = { title = dictionary.info.title, index = index, rows = {} }
                table.insert(page.entries, entry)
            end
            table.insert(entry.rows, row)
        end
    end
    if #pages > 1 then addSortValues(pages, dictionaries) end
    table.sort(pages, comparePages)
    for i = #pages, MAX_PAGES + 1, -1 do
        pages[i] = nil
    end
    return pages
end

--- Reads the rest of a page, when it is needed: its glossaries, tags, frequencies and pitches. Returns the page.
function Lookup:load(page)
    local dictionaries = page.dictionaries
    if not dictionaries or dictionaries ~= self.dictionaries then return page end -- complete, or its files are closed
    page.dictionaries = nil
    addMeta(page, dictionaries)
    local seen = {}
    for _, entry in ipairs(page.entries) do
        for _, row in ipairs(entry.rows) do
            call(dictionaries[entry.index], "loadGlossary", row)
            row.tag_list = call(dictionaries[entry.index], "tags", row.tags or "") or {}
            sortTags(row.tag_list)
            addTags(page.tags, seen, call(dictionaries[entry.index], "tags", row.term_tags or ""))
        end
    end
    sortTags(page.tags)
    local target = redirectTarget(page)
    if target and target ~= page.word then
        page.target = self:search(target)[1]
        if page.target then self:load(page.target) end
    end
    return page
end

--- The kanji of a text that have a page, as keys.
function Lookup:kanjiOf(text)
    local found = {}
    for _, character in ipairs(util.splitToChars(text)) do
        for _, dictionary in ipairs(isKanji(character) and self:open() or {}) do
            if (call(dictionary, "kanji", character) or {}).meanings then found[character] = true end
        end
    end
    return found
end

-- The last page of a word that is a single kanji, nil when no dictionary has it.
function Lookup:kanjiPage(word)
    if not isKanji(word) then return end
    local items, tags, seen = {}, {}, {}
    for _, dictionary in ipairs(self:open()) do
        local item = dictionary.info.kinds.kanji and call(dictionary, "kanji", word)
        if item and item.meanings then
            item.title = dictionary.info.title
            table.insert(items, item)
            addTags(tags, seen, call(dictionary, "tags", item.tags or ""))
        end
    end
    sortTags(tags)
    if #items > 0 then
        return { expression = word, reading = "", kanji = items, tags = tags, entries = {}, frequencies = {}, pitches = {} }
    end
end

-- Pages of a word, in Yomitan's order. rules is the part-of-speech mask left
-- by the deinflection that produced the word, nil when there was none.
function Lookup:pages(word, rules)
    self:open()
    local key = word .. "\t" .. (rules or 0)
    local pages = self.cache[key]
    if pages then return pages end
    pages = self:search(word, rules)
    pages[#pages + 1] = self:kanjiPage(word)
    self.cache[key] = pages
    table.insert(self.cached_words, key)
    if #self.cached_words > CACHE_SIZE then
        self.cache[table.remove(self.cached_words, 1)] = nil
    end
    return pages
end

--- The words a text begins with, longest first, as Yomitan does: 部屋番号 also has 部屋 and 部.
-- deinflect(text) returns the text and its dictionary forms, { term, rules }. Pages in `found` are left out, and
-- together they are at most MAX_PAGES. Returns { page, form } items.
function Lookup:shorter(text, deinflect, found)
    local items, seen, count = {}, {}, #found
    local function isNew(page)
        local key = page.expression .. "\t" .. page.reading
        if seen[key] then return false end
        seen[key] = true
        return true
    end
    for _, page in ipairs(found) do isNew(page) end
    local characters = util.splitToChars(text)
    for length = math.min(#characters - 1, MAX_LENGTH), 1, -1 do
        for _, form in ipairs(deinflect(table.concat(characters, "", 1, length))) do
            for _, page in ipairs(self:pages(form.term, form.rules)) do
                if count >= MAX_PAGES then return items end
                if not page.kanji and isNew(page) then
                    count = count + 1
                    items[#items + 1] = { page = page, form = form }
                end
            end
        end
    end
    return items
end

-- A page as a KOReader dictionary result. The hayabiki field is for other
-- plugins: plain data plus the glossary as Yomitan sends it to Anki, read when
-- asked for. The definition only identifies the page until showPage() draws it.
function Lookup:toResult(page, dictionary_name)
    local function meta(name)
        self:load(page)
        return #page[name] > 0 and page[name] or (page.target or page)[name]
    end
    local titles = {}
    for i, entry in ipairs(page.kanji or page.entries) do titles[i] = entry.title end
    return {
        dict = dictionary_name,
        word = (page.reading == "" or page.expression == page.reading) and page.expression
            or page.reading .. "【" .. page.expression .. "】",
        definition = page.expression .. "\t" .. page.reading,
        hayabiki = setmetatable({
            dictionary = table.concat(titles, ", "),
            expression = page.expression,
            reading = page.reading,
            glossary = function() return Renderer.glossary(self:load(page).target or page) end,
        }, { __index = function(_, name) return (name == "frequencies" or name == "pitches") and meta(name) or nil end }),
        page = page,
        load = function() return self:load(page) end,
    }
end

local lazy_definition = {
    __index = function(result, key)
        if key ~= "definition" then return end
        local definition = Renderer.popup(result.load(), result.hayabiki.conjugation)
        rawset(result, key, definition)
        return definition
    end,
}

-- A word can have dozens of pages and only the ones looked at are drawn.
function Lookup.showPage(result)
    result.is_html, result.css = true, Renderer.css .. Renderer.tagCss()
    if lfs.attributes(Renderer.FONT_DIR .. "/" .. Renderer.FONT_FILE, "mode") == "file" then
        result.css = result.css .. Renderer.font_css
        result.dictionary_resource_directory = Renderer.FONT_DIR
    end
    result.ifo_lang = result.ifo_lang or { lang_in = "ja", lang_out = "en" }
    result.definition = nil
    return setmetatable(result, lazy_definition)
end

return Lookup
