local helper = require("helper")
local check = helper.check

-- Databases as plain tables: title -> rows, frequencies, pitches.
local databases = {}
package.loaded["hayabiki/database"] = {
    open = function(path)
        local data = databases[path]
        return {
            info = { title = path, frequency_mode = data.mode,
                kinds = { term = data.terms ~= nil, freq = data.freq ~= nil, pitch = data.pitch ~= nil, kanji = data.kanji ~= nil } },
            exists = function(_, word) return #helper.filter(data.terms, word) > 0 end,
            rows = function(_, word)
                if data.damaged then error("database disk image is malformed") end
                return helper.filter(data.terms, word)
            end,
            loadGlossary = function() end,
            frequencies = function(_, expression, reading) return data.freq[expression .. reading] or {} end,
            pitches = function(_, expression, reading) return data.pitch[expression .. reading] or {} end,
            kanji = function(_, character) return data.kanji[character] end,
            tags = function(_, names)
                local tags = {}
                for name in names:gmatch("%S+") do tags[#tags + 1] = { name = name, position = name == "⭐" and -10 or 0 } end
                return tags
            end,
            close = function() end,
        }
    end,
}
package.loaded["hayabiki/renderer"] = {
    popup = function(page) return page.expression end,
    glossary = function(page) return "glossary of " .. page.expression end,
    tagCss = function() return "" end,
    css = "", font_css = "", FONT_DIR = "fonts/noto", FONT_FILE = "NotoSansCJKsc-Regular.otf",
}
package.loaded.logger = { warn = function() end, err = function() end }

function helper.filter(rows, word)
    local found = {}
    for _, row in ipairs(rows or {}) do
        if row.expression == word or row.reading == word then found[#found + 1] = row end
    end
    return found
end

local function row(expression, reading, score, redirect)
    return { expression = expression, reading = reading, score = score, redirect = redirect, glossary = {} }
end
local function values(...)
    local items = {}
    for i, value in ipairs({ ... }) do items[i] = { value = value, display = tostring(value) } end
    return items
end

databases.jmdict = { terms = {
    row("今日", "こんにち", 1989800), row("今日", "きょう", 999800), row("今日", "こんち", 0),
    row("教", "きょう", 5), row("挙げ句", "あげく", 0, "挙句"), row("挙句", "あげく", 0),
} }
databases.names = { terms = { row("今日", "きょう", 0), row("今日", "いまび", 0) } }
databases.jiten = { mode = "rank-based", freq = {
    ["今日こんにち"] = values(97, 24656), ["今日きょう"] = values(97, 8973), ["今日こんち"] = values(97, 119288),
} }
databases.counts = { mode = "occurrence-based", freq = {
    ["今日こんにち"] = values(10), ["今日きょう"] = values(500),
} }
databases.pitch = { pitch = { ["挙句あげく"] = { { position = 0 } } } }

local Lookup = require("hayabiki/lookup")
local function readings(names, sort, word)
    local list = {}
    for i, name in ipairs(names) do list[i] = { path = name, enabled = true } end
    local found = {}
    for i, page in ipairs(Lookup:new(function() return list, sort end):pages(word)) do found[i] = page.reading end
    return table.concat(found, " ")
end

check(readings({ "jmdict" }, nil, "今日") == "こんにち きょう こんち", "score alone")
check(readings({ "jmdict", "jiten" }, "jiten", "今日") == "きょう こんにち こんち", "equal ranks fall back to the next value")
check(readings({ "jmdict", "jiten" }, nil, "今日") == "こんにち きょう こんち", "sorting by frequency off")
check(readings({ "jmdict", "counts" }, "counts", "今日") == "きょう こんにち こんち", "occurrence counts, missing last")
check(readings({ "names", "jmdict" }, nil, "今日"):match("^きょう いまび"), "dictionary order before score")

databases.people = { terms = { row("田中", "ティエンジョン", 0), row("田中", "田中", 0), row("田中", "田中", 0) } }
check(readings({ "people" }, nil, "田中") == "田中 ティエンジョン", "more rows first when all else is equal")

databases.tagged = { terms = { row("青", "あお", 1), row("青", "あお", 0) } }
databases.tagged.terms[1].term_tags, databases.tagged.terms[2].term_tags = "news1k ⭐", "ichi ⭐"
local tags = {}
local tagged = Lookup:new(function() return { { path = "tagged", enabled = true } } end)
for i, tag in ipairs(tagged:load(tagged:pages("青")[1]).tags) do tags[i] = tag.name end
check(table.concat(tags, " ") == "⭐ ichi news1k", "tags of the word: once each, in Yomitan's order")

local lookup = Lookup:new(function()
    return { { path = "jmdict", enabled = true }, { path = "names", enabled = true },
        { path = "pitch", enabled = true }, { path = "jiten", enabled = false } }, "jiten"
end)
check(#lookup:pages("今日")[2].entries == 2, "one page for the headword of two dictionaries")
check(lookup:pages("きょう")[1].expression ~= nil and #lookup:pages("きょう") == 2, "found by reading")
local page = lookup:load(lookup:pages("挙げ句")[1])
check(page.target.expression == "挙句", "redirect target")
local result = lookup:toResult(page, "Yomitan")
check(result.word == "あげく【挙げ句】" and result.hayabiki.glossary() == "glossary of 挙句", "result of a redirect")
check(result.definition == "挙げ句\tあげく" and Lookup.showPage(result).definition == "挙げ句", "drawn when shown")
check(result.hayabiki.pitches[1].items[1].position == 0, "pitch of the target")
check(lookup:lastHit({ "今日", "ない", "挙句", "ない" }, {}, 1) == 3, "last word found")
check(lookup:lastHit({ "今日", "ない" }, {}, 2) == nil, "stops at the first index wanted")
lookup:close()

databases["JMdict [2026-12-24]"] = { terms = { row("猫", "ねこ", 0) } }
databases.kanjidic = { kanji = { ["猫"] = { on = "ビョウ", kun = "ねこ", tags = "jouyou", meanings = { "cat" } }, ["掵"] = { meanings = { "cliff" } } } }
local with_kanji = Lookup:new(function()
    return { { path = "JMdict [2026-12-24]", enabled = true }, { path = "kanjidic", enabled = true } }
end)
local cat = with_kanji:pages("猫")
check(#cat == 2 and cat[2].kanji[1].title == "kanjidic", "a single kanji has a last page")
local kanji_result = with_kanji:toResult(cat[2], "Yomitan")
check(kanji_result.word == "猫" and kanji_result.hayabiki.dictionary == "kanjidic", "result of a kanji")
check(#with_kanji:pages("ねこ") == 1 and #with_kanji:pages("猫猫") == 0, "but not a longer word")
check(with_kanji:lastHit({ "掵", "ない" }, {}, 1) == 1, "a kanji that is no word is found")
check(with_kanji:replaces("JMdict [2026-10-28]") and with_kanji:replaces("JMdict-ja-en"), "older copies are replaced")
check(not with_kanji:replaces("JMnedict-ja-en") and not with_kanji:replaces("kanjidic"), "other dictionaries are not")
local kanji = with_kanji:kanjiOf("猫の掵犬")
check(kanji["猫"] and kanji["掵"] and not kanji["の"] and not kanji["犬"], "the kanji of a word that have a page")
with_kanji:close()

databases.damaged = { damaged = true, terms = {} }
local items = { { path = "damaged", enabled = true }, { path = "jmdict", enabled = true } }
check(#Lookup:new(function() return items end):pages("今日") == 3 and items[1].broken, "a damaged dictionary does not take the others away")
check(#lookup:pages("今日") > 0, "reopens after closing")

databases.rooms = { terms = { row("部屋番号", "へやばんごう", 0), row("部屋", "へや", 0), row("部", "ぶ", 0), row("部", "べ", 1), row("屋", "や", 0) },
    kanji = { ["部"] = { meanings = { "section" } } } }
local rooms = Lookup:new(function() return { { path = "rooms", enabled = true } } end)
local function shorter(text, deinflect, found)
    local list = {}
    for i, item in ipairs(rooms:shorter(text, deinflect or function(part) return { { term = part, rules = 0 } } end, found or {})) do
        list[i] = item.page.expression .. item.page.reading
    end
    return table.concat(list, " ")
end
helper.eq(shorter("部屋番号"), "部屋へや 部べ 部ぶ", "words a text begins with, longest first, without the page of the kanji")
helper.eq(shorter("部屋番号を見た", nil, rooms:pages("部屋番号")), "部屋へや 部べ 部ぶ", "a word already found is not repeated")
helper.eq(shorter("部屋番", function(part) return { { term = part, rules = 0 }, { term = "部屋", rules = 1 } } end), "部屋へや 部べ 部ぶ", "nor one found again")
databases.many = { terms = {} }
for i = 1, 40 do databases.many.terms[i] = row("字" .. i, "じ", 0) end
local many = Lookup:new(function() return { { path = "many", enabled = true }, { path = "rooms", enabled = true } } end)
helper.eq(#many:shorter("じゃ", function(part) return { { term = part, rules = 0 } } end, many:pages("部")), 29, "32 pages at most")
