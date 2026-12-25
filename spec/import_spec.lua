local H = require("helper")
local Database = require("hayabiki/database")
local Importer = require("hayabiki/importer")

local function index(title, extra)
    local json = { title = title, format = 3, revision = "r1" }
    for key, value in pairs(extra or {}) do
        json[key] = value
    end
    return { "index.json", json }
end

-- Terms --

local long = string.rep("長い説明、", 15000)
local words = H.import("words.zip", {
    -- The banks come out of order on purpose.
    { "term_bank_2.json", {
        { "青い", "あおい", "", "adj-i", 5, { "blue, second bank" }, 1, "" },
        { "手を貸す", "てをかす", "exp", "v5", 10, { "to help" }, 2, "" },
    } },
    { "image/絵.png", "not json" },
    { "tag_bank_1.json", { { "⭐", "popular", -10, "high priority term", 10 }, { "common", "", 0, "", 0 } } },
    { "term_bank_1.json", {
        { "青い", "あおい", "1 adj", "adj-i", 5, { "blue \"quoted\", [first] \\ bank" }, 1, "⭐ common" },
        { "青い", "あおい", "2 adj", "adj-i", 9, { { type = "structured-content", content = { tag = "b", content = "green" } } }, 1, "" },
        { "葵", "あおい", "n", "", 1, { "mallow" }, 3, "" },
        { "あおい", "", "forms", "", -7, { "a", "b" }, 4, "" },
        { "手貸す", "", "", "v5", -20, H.redirect("手を貸す"), -2, "" },
        { "a+b", "", "", "", 0, H.redirect("x", "?query=%E5%89%8D+%25&wildcards=off"), 0, "" },
        { "半分", "", "", "", 0, { { type = "structured-content", content = { "⟶ see ", { tag = "a", href = "?query=x", content = "x" } } } }, 0, "" },
        { "外", "", "", "", 0, H.redirect("外", "https://example.com/?query=x"), 0, "" },
        { "長", "", "", "", 0, { long }, 0, "" },
        { "する", "", "", "vs", 0, "bare text", 0, "" },
        { "来る", "くる", "", "vk", 0, { { type = "text", text = "to come" } }, 0, "" },
    } },
    index("Words [2026-01-02]", {
        isUpdatable = true, indexUrl = "https://example.com/i", downloadUrl = "https://example.com/d", author = "me",
        frequencyMode = "rank-based",
    }),
})

H.eq(words.info, {
    title = "Words [2026-01-02]", revision = "r1", schema = Importer.SCHEMA, has_rules = true,
    kinds = { term = true, freq = false, pitch = false, kanji = false }, counts = { term = 13, freq = 0, pitch = 0, kanji = 0 },
    frequency_mode = "rank-based", has_tags = true, updatable = true, index_url = "https://example.com/i",
    download_url = "https://example.com/d", author = "me", attribution = "", description = "",
}, "info")

local rows = words:find("あおい")
H.eq(H.pluck(rows, "expression"), { "青い", "青い", "青い", "葵", "あおい" }, "found by reading and expression, best score first")
H.eq(rows[2].glossary, { "blue \"quoted\", [first] \\ bank" }, "same score: order of the bank numbers")
H.eq(rows[1].glossary[1].content.content, "green", "structured content")
H.eq(words:tags(rows[2].term_tags), { { name = "⭐", category = "popular", position = -10, notes = "high priority term" },
    { name = "common", category = "", position = 0, notes = "" } }, "tags")
H.eq({ rows[2].tags, rows[2].term_tags, rows[2].rules, rows[2].score, rows[2].sequence }, { "1 adj", "⭐ common", "adj-i", 5, 1 }, "fields")
H.eq({ rows[5].reading, rows[5].tags, rows[5].glossary }, { "あおい", "forms", { "a", "b" } }, "empty reading is the expression")
H.eq(#words:find("青い"), 3, "find by expression")
H.eq(words:find("無い"), {}, "no rows")
H.eq(words:find("長")[1].glossary[1], long, "row larger than a block")
H.eq(words:find("する")[1].glossary, { "bare text" }, "glossary that is not a list")
H.eq(words:find("来る")[1].glossary, { { type = "text", text = "to come" } }, "text object")

H.eq(words:find("手貸す")[1].redirect, "手を貸す", "redirect")
H.eq(words:find("a+b")[1].redirect, "前 %", "redirect target is decoded")
H.eq(words:find("半分")[1].redirect, nil, "a link in a text is no redirect")
H.eq(words:find("外")[1].redirect, nil, "an outside link is no redirect")

H.eq({ words:exists("あおい"), words:exists("葵"), words:exists("無い") }, { true, true, false }, "exists")
H.eq({ words:exists("手貸す", 0x02), words:exists("手貸す", 0x01), words:exists("手貸す", 0) }, { true, false, true }, "exists with rules")
H.eq(#words:find("手貸す", 0x02), 1, "a deinflected word finds the redirect")
H.eq(H.pluck(words:find("あおい", 0x10), "expression"), { "青い", "青い", "青い" }, "find with rules")
H.eq({ words:exists("する", 0x04), words:exists("来る", 0x08), words:exists("来る", 0x04) }, { true, true, false }, "vs and vk")
H.eq({ words:frequencies("青い", "あおい"), words:pitches("青い", "あおい") }, { {}, {} }, "no frequencies, no pitches")
words:close()

local plain = H.import("plain.zip", {
    index("Plain", { format = 1 }),
    { "term_bank_1.json", '[ ["\\u732b", "ねこ", "n", "", 1, "cat", "feline"],\n ["\\u732b","ねこ","n","",3, "\\u27f6"] ]' },
})
rows = plain:find("猫", 0x02)
H.eq(H.pluck(rows, "glossary"), { { "⟶" }, { "cat", "feline" } }, "format 1, and rules ignored without any in the dictionary")
H.eq({ plain.info.has_rules, plain:tags("⭐") }, { false, { { name = "⭐", category = "", position = 0, notes = "" } } }, "no rules, no tags")
plain:close()

-- Many blocks and rows across the pieces of the zip --

local bank = {}
for i = 1, 3000 do
    bank[i] = { "語" .. i, "ご", "t" .. i, "v1", i, { ("%d "):format(i):rep(40) }, i, "" }
end
local many = H.import("many.zip", { index("Many"), { "term_bank_1.json", bank } })
rows = many:find("ご")
local intact = #rows == 3000
for i, row in ipairs(rows) do
    local n = 3001 - i
    intact = intact and row.expression == "語" .. n and row.tags == "t" .. n and row.glossary[1] == ("%d "):format(n):rep(40)
end
H.check(intact, "3000 rows over many blocks")
H.check(#many.blocks <= 4, "few blocks kept")
many:close()

-- Frequencies --

local freq = H.import("freq.zip", {
    index("Freq", { frequencyMode = "occurrence-based" }),
    { "term_meta_bank_10.json", { { "上", "freq", 7 } } },
    { "term_meta_bank_9.json", {
        { "上", "freq", { reading = "うえ", frequency = 5 } },
        { "上", "freq", { reading = "うえ", frequency = { value = 90, displayValue = "90㋕" } } },
        { "上", "freq", { reading = "かみ", frequency = "5/10077" } },
        { "の", "freq", { value = 1 } },
        { "の", "freq", { reading = "の", frequency = "12906" } },
        { "の", "freq", { value = 3, displayValue = "third" } },
        { "の", "freq", { value = 4, displayValue = "4=four" } },
        { "の", "freq", 0.5 },
        { "の", "freq", "none" },
        { "上", "ipa", { reading = "うえ", transcriptions = {} } },
    } },
})
H.eq(freq:frequencies("上", "うえ"), { { value = 5, display = "5" }, { value = 90, display = "90㋕" }, { value = 7, display = "7" } }, "by reading, in order")
H.eq(freq:frequencies("上", "かみ"), { { value = 5, display = "5/10077" }, { value = 7, display = "7" } }, "text frequency")
H.eq(freq:frequencies("上", "じょう"), { { value = 7, display = "7" } }, "without a reading: for all")
H.eq(freq:frequencies("の", "の"), {
    { value = 1, display = "1" }, { value = 12906, display = "12906" }, { value = 3, display = "third" },
    { value = 4, display = "4=four" }, { value = 0.5, display = "0.5" }, { value = 0, display = "none" },
}, "shapes")
H.eq(freq:frequencies("下", "した"), {}, "no frequency")
H.eq({ freq.info.counts.freq, freq.info.frequency_mode, freq.info.kinds }, { 10, "occurrence-based", { term = false, freq = true, pitch = false, kanji = false } }, "info")
H.eq({ freq:exists("上"), freq:find("上") }, { false, {} }, "no terms")
freq:close()

-- Pitches --

local function pitch(expression, reading, ...)
    return { expression, "pitch", { reading = reading, pitches = { ... } } }
end
local function plainPitch(position)
    return { position = position, nasal = {}, devoice = {}, tags = {} }
end
local accents = H.import("pitch.zip", { index("Pitch"), { "term_meta_bank_1.json", {
    pitch("箸", "はし", { position = 1 }),
    pitch("橋", "はし", { position = "LHL" }),
    pitch("端", "はし", { position = "LHH" }),
    pitch("端", "は", { position = "HL" }),
    pitch("二つ", "ふたつ", { position = 0 }, { position = 3 }),
    pitch("二つ", "ふたつ", { position = "HLLH" }),
    pitch("三つ", "みっつ", { position = "HLHL" }),
    pitch("学", "がく", { position = 0, nasal = 2, devoice = { 1, 3 }, tags = { "n" } }),
    pitch("かな", "かな", { position = 2 }),
} } })
H.eq(accents:pitches("箸", "はし"), { plainPitch(1) }, "position")
H.eq(accents:pitches("橋", "はし"), { plainPitch(2) }, "one drop is a number")
H.eq(accents:pitches("端", "はし"), { plainPitch(0) }, "no drop")
H.eq(accents:pitches("端", "は"), { plainPitch(1) }, "drop after the first mora")
H.eq(accents:pitches("二つ", "ふたつ"), { plainPitch(0), plainPitch(3), plainPitch(1) }, "several rows")
H.eq(accents:pitches("三つ", "みっつ"), { plainPitch("HLHL") }, "two drops stay a pattern")
H.eq(accents:pitches("学", "がく"), { { position = 0, nasal = { 2 }, devoice = { 1, 3 }, tags = { "n" } } }, "nasal, devoice, tags")
H.eq(accents:pitches("かな", "かな"), { plainPitch(2) }, "kana word")
H.eq(accents:pitches("学", "まなぶ"), {}, "other reading")
accents:close()

-- File names, replacement --

local name = Importer.fileName
H.eq(name("JMdict [2026-08-23]"), name("JMdict"), "date")
H.eq(name("JMdict (v2.1)"), name("JMdict"), "version")
H.check(name("NHK (1998)") ~= name("NHK (2016)"), "a year is part of the title")
H.check(name("X [Extra]") ~= name("X"), "a word is part of the title")
H.check(name("大辞林") ~= name("大辞泉"), "Japanese titles")
H.check(name("a/b") ~= name("a:b"), "titles that differ in a removed character")
H.check(name("a/b:*?\"<>|\\. 辞典"):match("^[%w_%-]+%.db$"), "safe characters")

local out = H.dir("out")
local function release(date, gloss)
    return H.zip("release.zip", { index("Daily [" .. date .. "]"), { "term_bank_1.json", { { "日", "ひ", "", "", 0, { gloss }, 0, "" } } } })
end
local first = Importer.import(release("2026-01-01", "old"), out)
local second = Importer.import(release("2026-02-02", "new"), out)
H.eq({ #H.files(out), second }, { 1, first }, "the new release replaces the old one")
local daily = Database.open(second)
H.eq(daily:find("日")[1].glossary, { "new" }, "new contents")
daily:close()

-- Kanji --

local kanji = H.import("kanji.zip", { index("Kanji"),
    { "kanji_bank_1.json", {
        { "猫", "ビョウ", "ねこ", "jouyou", { "cat" }, { strokes = "11", grade = "8", freq = "1702", skip = "1-3-8" } },
        { "唖", "ア アク", "おし", "", { "mute", "dumb" }, {} },
    } },
    { "kanji_meta_bank_1.json", { { "猫", "freq", 5 } } },
    { "tag_bank_1.json", { { "jouyou", "frequent", 0, "", 0 } } },
})
H.eq(kanji:kanji("猫"), { on = "ビョウ", kun = "ねこ", tags = "jouyou", meanings = { "cat" }, stats = { strokes = 11, grade = 8, freq = 1702 } }, "kanji")
H.eq(kanji:kanji("唖"), { on = "ア アク", kun = "おし", tags = "", meanings = { "mute", "dumb" }, stats = {} }, "kanji without statistics")
H.eq({ kanji:kanji("犬"), kanji:exists("猫"), kanji.info.counts.kanji }, { nil, false, 2 }, "no such kanji")
kanji:close()
kanji = H.import("kanji1.zip", { index("Kanji 1", { format = 1 }), { "kanji_bank_1.json", { { "猫", "ビョウ", "ねこ", "", "cat", "feline" } } } })
H.eq(kanji:kanji("猫").meanings, { "cat", "feline" }, "kanji in format 1")
kanji:close()

-- Progress and errors: nothing is left behind --

local empty = H.dir("empty")
local function refused(what, pattern, path, dir, progress)
    local result, err = Importer.import(path, dir or empty, progress)
    H.check(result == nil and tostring(err):find(pattern), what .. ": " .. tostring(err))
    H.eq(H.files(empty), {}, what .. ": files left")
end

local calls = {}
local two = H.zip("two.zip", { index("Two"), { "term_bank_1.json", bank }, { "term_bank_2.json", bank } })
Importer.import(two, out, function(done, total) calls[#calls + 1] = done .. "/" .. total end)
H.eq(calls, { "1/2", "2/2" }, "progress")
refused("cancelled", "^cancelled$", two, nil, function() return false end)
refused("empty", "no words", H.zip("empty.zip", { index("Empty"), { "kanji_bank_1.json", {} } }))
refused("only ipa", "no words", H.zip("ipa.zip", { index("Ipa"), { "term_meta_bank_1.json", { { "a", "ipa", {} } } } }))
refused("no index", "index%.json", H.zip("other.zip", { { "a.txt", "a" } }))
refused("no title", "title", H.zip("untitled.zip", { { "index.json", {} }, { "term_bank_1.json", bank } }))
refused("cut bank", "term_bank_1%.json", H.zip("cut.zip", { index("Cut"), { "term_bank_1.json", '[["a","","","",0,["b"],0,""],["c",' } }))
refused("broken row", "term_bank_1%.json", H.zip("broken.zip", { index("Broken"), { "term_bank_1.json", '[["a" "","","",0,["b"],0,""]]' } }))
refused("missing zip", "zip", H.tmp .. "/none.zip")
refused("missing folder", "database", two, H.tmp .. "/none")
H.eq(Importer.readIndex(two), { title = "Two", format = 3, revision = "r1" }, "readIndex")
H.eq({ Importer.readIndex(H.tmp .. "/other.zip") }, { nil, "not a Yomitan dictionary: no index.json" }, "readIndex without index")
H.eq({ Database.open(two) }, { nil, select(2, Database.open(two)) }, "not a database")

-- A wrong checksum with good data --

local file = io.open(two, "rb")
local bytes = file:read("*a")
file:close()
local entry = bytes:find("PK\1\2" .. ("."):rep(42) .. "term_bank_2.json")
local crc = bytes:sub(entry + 16, entry + 19)
bytes = bytes:gsub(crc:gsub("%W", "%%%0"), "\1\2\3\4")
file = io.open(two, "wb")
file:write(bytes)
file:close()
local bad_crc = assert(Database.open(assert(Importer.import(two, out))))
H.eq(bad_crc.info.counts.term, 6000, "zip with a wrong checksum")
bad_crc:close()

-- KOReader for Android exports only some functions of SQLite --

local ffi = require("ffi")
local loadlib = ffi.loadlib
local function hidden(_, name)
    if name == "sqlite3_vfs_find" or name == "sqlite3_temp_directory" then error("undefined symbol: " .. name) end
end
ffi.loadlib = function(name, ...)
    local lib = loadlib(name, ...)
    if name ~= "sqlite3" then return lib end
    return setmetatable({}, { __index = function(_, key) hidden(_, key) return lib[key] end, __newindex = hidden })
end
package.loaded["hayabiki/importer"] = nil
local AndroidImporter = require("hayabiki/importer")
ffi.loadlib, package.loaded["hayabiki/importer"] = loadlib, Importer
local android = assert(Database.open(assert(AndroidImporter.import(two, out))))
H.eq(android.info.counts.term, 6000, "import on Android")
android:close()
