--- Read-only queries on a dictionary made by importer.lua.

local bit = require("bit")
local ffi = require("ffi")
local rapidjson = require("rapidjson")
local SQ3 = require("lua-ljsqlite3/init")
local zstd = require("ffi/zstd")
require("ffi/posix_h")

local Database = {}
Database.__index = Database

local CACHED_BLOCKS = 4

local QUERIES = {
    exists = "SELECT 1 FROM term WHERE expression = ?1 OR reading = ?1 LIMIT 1",
    exists_rules = "SELECT 1 FROM term WHERE (expression = ?1 OR reading = ?1) AND mask & ?2 LIMIT 1",
    find = [[SELECT expression, reading, score, sequence, mask, rules, tags, term_tags, redirect, block, pos, len
        FROM term JOIN tagset ON tagset.id = term.tagset WHERE expression = ?1 OR reading = ?1 ORDER BY term.id]],
    block = "SELECT data FROM block WHERE id = ?1",
    frequencies = "SELECT value, display FROM freq WHERE expression = ?1 AND (reading IS NULL OR reading = ?2) ORDER BY n",
    tag = "SELECT category, position, notes FROM tag WHERE name = ?1",
    kanji = "SELECT data FROM kanji WHERE character = ?1",
    pitches = "SELECT data FROM pitch WHERE expression = ?1 AND (reading IS NULL OR reading = ?2) ORDER BY n",
}

function Database.numberText(value)
    return string.format(value % 1 == 0 and "%.0f" or "%.14g", value)
end

--- Stored form of a frequency's display: nil when it is the value, what follows the value ("㋕"), or "=" and the whole.
function Database.packDisplay(value, display)
    local number = Database.numberText(value)
    if display == number then
        return nil
    elseif display:sub(1, #number) == number and display:sub(#number + 1, #number + 1) ~= "=" then
        return display:sub(#number + 1)
    end
    return "=" .. display
end

local function unpackDisplay(value, stored)
    if stored and stored:sub(1, 1) == "=" then
        return stored:sub(2)
    end
    return Database.numberText(value) .. (stored or "")
end

function Database.open(path)
    local self = setmetatable({ statements = {}, blocks = {} }, Database)
    local ok, err = pcall(function()
        self.db = SQ3.open(path, "ro")
        self.info = rapidjson.decode(self.db:rowexec("SELECT json FROM info"))
    end)
    if ok and type(self.info) == "table" then
        return self
    end
    self:close()
    return nil, ok and "no dictionary information" or tostring(err):match("[^\n]*")
end

function Database:close()
    if self.db then
        self.db:close()
        self.db, self.statements, self.blocks = nil, {}, {}
    end
end

function Database:query(name, ...)
    local statement = self.statements[name]
    if not statement then
        statement = self.db:prepare(QUERIES[name])
        self.statements[name] = statement
    end
    return statement:reset():bind(...)
end

function Database:usesRules(rules)
    return rules and rules ~= 0 and self.info.has_rules
end

function Database:exists(term, rules)
    if not self.info.kinds.term then
        return false
    end
    local statement = self:usesRules(rules) and self:query("exists_rules", term, rules) or self:query("exists", term)
    return statement:step() ~= nil
end

--- Uncompressed block, the last few are kept: the rows of a word are usually together.
function Database:block(id)
    local blocks = self.blocks
    for i, block in ipairs(blocks) do
        if block.id == id then
            table.insert(blocks, 1, table.remove(blocks, i))
            return block.data
        end
    end
    local blob = self:query("block", id):step()[1]
    local ptr = zstd.zstd_uncompress_ctx(blob[1], blob[2])
    local data = ffi.gc(ffi.cast("char *", ptr), ffi.C.free)
    table.insert(blocks, 1, { id = id, data = data })
    blocks[CACHED_BLOCKS + 1] = nil
    return data
end

--- Rows without their glossary, see loadGlossary.
function Database:rows(term, rules)
    local rows = {}
    if not self.info.kinds.term then
        return rows
    end
    local mask = self:usesRules(rules) and rules
    local statement = self:query("find", term)
    for row in statement.step, statement do
        if not mask or bit.band(tonumber(row[5]), mask) ~= 0 then
            rows[#rows + 1] = {
                expression = row[1],
                reading = row[2] or row[1],
                score = tonumber(row[3]),
                sequence = tonumber(row[4]),
                mask = tonumber(row[5]),
                rules = row[6],
                tags = row[7],
                term_tags = row[8],
                redirect = row[9],
                place = { tonumber(row[10]), tonumber(row[11]), tonumber(row[12]) },
                order = #rows,
            }
        end
    end
    table.sort(rows, function(a, b)
        if a.score ~= b.score then
            return a.score > b.score
        end
        return a.order < b.order
    end)
    return rows
end

function Database:loadGlossary(row)
    local block, pos, len = unpack(row.place)
    local glossary = rapidjson.decode(ffi.string(self:block(block) + pos, len))
    row.glossary = type(glossary) == "table" and (#glossary > 0 or next(glossary) == nil) and glossary or { glossary }
end

function Database:find(term, rules)
    local rows = self:rows(term, rules)
    for _, row in ipairs(rows) do
        self:loadGlossary(row)
    end
    return rows
end

--- "" stands for a reading equal to the expression, see the importer.
local function storedReading(expression, reading)
    return reading ~= expression and reading or ""
end

function Database:frequencies(expression, reading)
    local items = {}
    if self.info.kinds.freq then
        local statement = self:query("frequencies", expression, storedReading(expression, reading))
        for row in statement.step, statement do
            local value = tonumber(row[1])
            items[#items + 1] = { value = value, display = unpackDisplay(value, row[2]) }
        end
    end
    return items
end

function Database:pitches(expression, reading)
    local items = {}
    if self.info.kinds.pitch then
        local statement = self:query("pitches", expression, storedReading(expression, reading))
        for row in statement.step, statement do
            local pitches = type(row[1]) == "string" and rapidjson.decode(row[1]) or { tonumber(row[1]) }
            for _, pitch in ipairs(pitches) do
                if type(pitch) ~= "table" then
                    pitch = { pitch, {}, {}, {} }
                end
                items[#items + 1] = { position = pitch[1], nasal = pitch[2], devoice = pitch[3], tags = pitch[4] }
            end
        end
    end
    return items
end

--- What the dictionary says of the tags of a row: { { name = "v5r", category = "partOfSpeech", position = -3, notes = "Godan verb…" } }.
function Database:tags(names)
    self.tag_lists = self.tag_lists or {}
    local items = self.tag_lists[names]
    if items then return items end
    items = {}
    for name in names:gmatch("%S+") do
        local row = self.info.has_tags and self:query("tag", name):step() or {}
        items[#items + 1] = { name = name, category = row[1] or "", position = tonumber(row[2]) or 0, notes = row[3] or "" }
    end
    self.tag_lists[names] = items
    return items
end

--- { on = "ビョウ", kun = "ねこ", meanings = {}, stats = { strokes =, grade =, freq = } }, or nil.
function Database:kanji(character)
    local row = self.info.kinds.kanji and self:query("kanji", character):step()
    return row and rapidjson.decode(row[1]) or nil
end

return Database
