--- Turns a Yomitan dictionary zip into one read-only SQLite file.

local bit = require("bit")
local Database = require("hayabiki/database")
local ffi = require("ffi")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local rapidjson = require("rapidjson")
local sha2 = require("ffi/sha2")
local SQ3 = require("lua-ljsqlite3/init")
local zstd = require("ffi/zstd")
require("ffi/libarchive_h")
require("ffi/posix_h")
pcall(ffi.cdef, "char *sqlite3_temp_directory;")

local C = ffi.C
local libarchive = ffi.loadlib("archive", "13")
local sqlite = ffi.loadlib("sqlite3", "0")

local Importer = {
    SCHEMA = 1,
}

local BLOCK_SIZE = 32 * 1024
local ZSTD_LEVEL = 6
local PROGRESS_STEP = 4 * 1024 * 1024
local MAX_TAG_SETS = 20000
local ARCHIVE_WARN = -20
local CANCELLED = "cancelled"
local ARROW = "⟶"
local NOTHING = "no words, kanji, frequencies or pitch accents in this dictionary"

-- Shortest possible row, to give every row an id in bank order whatever the order of the banks in the zip.
local MIN_ROW_BYTES = { term = 20, meta = 12, kanji = 12, tag = 12 }

local RULES = { v1 = 0x01, v5 = 0x02, vs = 0x04, vk = 0x08, vz = 0x0A, ["adj-i"] = 0x10 }

local TABLES = [[
CREATE TABLE info (json TEXT);
CREATE TABLE term (id INTEGER PRIMARY KEY, expression TEXT, reading TEXT, score INT, sequence INT,
    mask INT, tagset INT, redirect TEXT, block INT, pos INT, len INT);
CREATE TABLE tagset (id INTEGER PRIMARY KEY, rules TEXT, tags TEXT, term_tags TEXT);
CREATE TABLE block (id INTEGER PRIMARY KEY, data BLOB);
CREATE TABLE freq (expression TEXT, n INT, reading TEXT, value INT, display TEXT, PRIMARY KEY (expression, n)) WITHOUT ROWID;
CREATE TABLE pitch (expression TEXT, n INT, reading TEXT, data INT, PRIMARY KEY (expression, n)) WITHOUT ROWID;
CREATE TABLE tag (name TEXT PRIMARY KEY, category TEXT, position INT, notes TEXT) WITHOUT ROWID;
CREATE TABLE kanji (character TEXT PRIMARY KEY, data TEXT) WITHOUT ROWID;
CREATE TEMP TABLE raw_freq (id INTEGER PRIMARY KEY, expression TEXT, reading TEXT, value INT, display TEXT);
CREATE TEMP TABLE raw_pitch (id INTEGER PRIMARY KEY, expression TEXT, reading TEXT, data INT);
]]

-- NULL readings are left out: they equal the expression.
local INDEXES = [[
CREATE INDEX term_expression ON term (expression);
CREATE INDEX term_reading ON term (reading) WHERE reading IS NOT NULL;
INSERT INTO freq SELECT expression, row_number() OVER (PARTITION BY expression ORDER BY id) - 1, reading, value, display FROM raw_freq;
INSERT INTO pitch SELECT expression, row_number() OVER (PARTITION BY expression ORDER BY id) - 1, reading, data FROM raw_pitch;
]]

local function fail(...)
    error(string.format(...), 0)
end

local function text(value)
    return type(value) == "string" and value or ""
end

-- Zip reading. Not ffi/archiver: it needs a whole bank in memory (Jiten: 58 MB) and rejects entries with a bad CRC. --

local function archiveError(archive, what)
    local message = libarchive.archive_error_string(archive)
    fail("%s: %s", what, message ~= nil and ffi.string(message) or "unknown zip error")
end

--- Iterates over the files of a zip: archive, name, size.
local function entries(zip_path)
    local archive = ffi.gc(libarchive.archive_read_new(), libarchive.archive_free)
    local entry = ffi.gc(libarchive.archive_entry_new(), libarchive.archive_entry_free)
    libarchive.archive_read_support_format_all(archive)
    if libarchive.archive_read_open_filename(archive, zip_path, 65536) ~= 0 then
        archiveError(archive, "cannot open the zip")
    end
    return function()
        local code = libarchive.archive_read_next_header2(archive, entry)
        if code == libarchive.ARCHIVE_EOF then
            -- Closes the file now rather than when collected.
            libarchive.archive_free(ffi.gc(archive, nil))
            return
        elseif code < ARCHIVE_WARN then
            archiveError(archive, "damaged zip")
        end
        local name = libarchive.archive_entry_pathname(entry)
        return archive, name ~= nil and ffi.string(name) or "", tonumber(libarchive.archive_entry_size(entry))
    end
end

local block_ptr, block_len, block_offset = ffi.new("const void *[1]"), ffi.new("size_t[1]"), ffi.new("int64_t[1]")

--- Iterates over the pieces of the current file: pointer, size.
-- A wrong checksum is only noticed with the last piece. Some old pitch dictionaries have one although the data is
-- fine, so it is let through: real damage mostly fails to decompress or to parse.
local function pieces(archive, name)
    return function()
        local code
        repeat -- an empty piece is not the end
            block_len[0] = 0
            code = libarchive.archive_read_data_block(archive, block_ptr, block_len, block_offset)
        until code ~= 0 or block_len[0] > 0
        if code < ARCHIVE_WARN then
            local message = libarchive.archive_error_string(archive)
            if message == nil or not ffi.string(message):find("bad CRC", 1, true) then
                archiveError(archive, name)
            end
        end
        if code ~= libarchive.ARCHIVE_EOF and block_len[0] > 0 then
            return block_ptr[0], tonumber(block_len[0])
        end
    end
end

local function readText(archive, name)
    local parts = {}
    for ptr, size in pieces(archive, name) do
        parts[#parts + 1] = ffi.string(ptr, size)
    end
    return table.concat(parts)
end

-- Bank scanning --

--- Advances to the end of the next row; returns false when it needs more data.
-- `comma5` and `comma6` get the offsets of these commas of the row, which surround the glossary.
local function scanRow(s)
    local buf, i, len, depth = s.buf, s.pos, s.len, s.depth
    while i < len do
        local c = buf[i]
        if c == 0x22 then -- a string, skipped at once
            local j = i + 1
            while j < len and buf[j] ~= 0x22 do
                j = j + (buf[j] == 0x5C and 2 or 1)
            end
            if j >= len then
                break
            end
            i = j
        elseif c == 0x5B or c == 0x7B then
            depth = depth + 1
            if depth == 2 then
                s.row, s.commas, s.comma5, s.comma6 = i, 0, nil, nil
            end
        elseif c == 0x5D or c == 0x7D then
            depth = depth - 1
            if depth == 1 then
                s.pos, s.depth, s.row_end = i + 1, depth, i
                return true
            end
        elseif c == 0x2C and depth == 2 then
            local commas = s.commas + 1
            s.commas = commas
            if commas == 5 then
                s.comma5 = i
            elseif commas == 6 then
                s.comma6 = i
            end
        end
        i = i + 1
    end
    s.pos, s.depth = i, depth
    return false
end

--- Keeps the unfinished row, appends the piece after it.
local function append(s, ptr, size)
    local keep = s.depth >= 2 and s.row or s.pos
    local left = s.len - keep
    if left > 0 and keep > 0 then
        C.memmove(s.buf, s.buf + keep, left)
    end
    if left + size > s.capacity then
        s.capacity = (left + size) * 2
        local grown = C.realloc(s.buf, s.capacity)
        if grown == nil then
            fail("out of memory")
        end
        s.buf = ffi.cast("uint8_t *", grown)
    end
    ffi.copy(s.buf + left, ptr, size)
    s.len = left + size
    s.pos = s.pos - keep
    if s.depth >= 2 then
        s.row = 0
        s.comma5 = s.comma5 and s.comma5 - keep
        s.comma6 = s.comma6 and s.comma6 - keep
    end
end

--- Calls on_row(s) for each row of a bank (bytes s.row to s.row_end of s.buf) and on_piece(bytes read) as it advances.
local function scanBank(archive, name, size, s, on_row, on_piece)
    s.pos, s.len, s.depth = 0, 0, 0
    local read = 0
    for ptr, piece_size in pieces(archive, name) do
        append(s, ptr, piece_size)
        while scanRow(s) do
            on_row(s)
        end
        read = read + piece_size
        on_piece(read)
    end
    if s.depth ~= 0 or read < size then
        fail("%s: truncated file", name)
    end
end

local function decode(json, name)
    local value, err = rapidjson.decode(json)
    if value == nil then
        fail("%s: %s", name, err)
    end
    return value
end

-- Row contents --

local function rulesMask(rules)
    local mask = 0
    for rule in rules:gmatch("%S+") do
        mask = bit.bor(mask, RULES[rule] or RULES[rule:match("^v[15skz]")] or 0)
    end
    return mask
end

--- The word a "⟶ link" glossary points to; nil for any other glossary.
local function redirectTarget(json)
    if not (json:find(ARROW, 1, true) or json:find("\\u27[fF]6")) then
        return
    end
    local glossary = rapidjson.decode(json)
    if type(glossary) ~= "table" or #glossary ~= 1 then
        return
    end
    local href
    local pure = true
    local plain = {}
    local function walk(node)
        if type(node) == "string" then
            plain[#plain + 1] = node
        elseif type(node) ~= "table" then
            return
        elseif node.tag == "a" then
            pure = pure and not href
            href = node.href
        elseif node.tag == "img" or node.type == "image" then
            pure = false
        elseif node.content ~= nil then
            walk(node.content)
        else
            for _, child in ipairs(node) do
                walk(child)
            end
        end
    end
    walk(glossary)
    if pure and type(href) == "string" and table.concat(plain):gsub("%s", "") == ARROW then
        local query = href:match("^%?query=([^&]+)") or href:match("^%?.*&query=([^&]+)")
        return query and query:gsub("+", " "):gsub("%%(%x%x)", function(hex)
            return string.char(tonumber(hex, 16))
        end) or nil
    end
end

--- Yomitan's reading of a frequency: value, display.
local function parseFrequency(data)
    if type(data) == "table" then
        local value = tonumber(data.value) or 0
        local display = data.displayValue
        return value, type(display) == "string" and display or Database.numberText(value)
    elseif type(data) == "number" then
        return data, Database.numberText(data)
    elseif type(data) == "string" then
        return tonumber(data:match("%d+%.?%d*") or 0), data
    end
end

--- Downstep position of a "LHHL" string; the string itself when a number cannot tell it.
local function parsePosition(position)
    if type(position) ~= "string" then
        return tonumber(position) or 0
    end
    local first = position:find("HL", 1, true)
    if first and not position:find("HL", first + 1, true) then
        return first
    elseif not first and position:sub(1, 1) == "L" then
        return 0
    end
    return position
end

local function list(value)
    if type(value) == "table" then
        return rapidjson.array(value)
    end
    return rapidjson.array({ type(value) == "number" and value or nil })
end

--- A number for the common single accent, otherwise JSON: numbers, or arrays when there is more than the position.
local function packPitches(pitches)
    local packed = {}
    for i, pitch in ipairs(pitches) do
        local nasal, devoice, tags = list(pitch.nasal), list(pitch.devoice), list(pitch.tags)
        packed[i] = parsePosition(pitch.position)
        if #nasal + #devoice + #tags > 0 then
            packed[i] = { packed[i], nasal, devoice, tags }
        end
    end
    if #packed == 1 and type(packed[1]) == "number" then
        return packed[1]
    end
    return #packed > 0 and rapidjson.encode(packed) or nil
end

-- Index --

local function parseIndex(json)
    local index = decode(json:gsub("^\239\187\191", ""), "index.json")
    if type(index) ~= "table" or text(index.title) == "" then
        fail("index.json has no title")
    end
    return index
end

local function errorText(err)
    err = tostring(err)
    local sqlite = err:match("ljsqlite3(%[[^\n]*)")
    return sqlite and "database: " .. sqlite or err
end

function Importer.readIndex(zip_path)
    local ok, result = pcall(function()
        for archive, name in entries(zip_path) do
            if name == "index.json" then
                return parseIndex(readText(archive, name))
            end
        end
        fail("not a Yomitan dictionary: no index.json")
    end)
    if ok then
        return result
    end
    return nil, errorText(result)
end

--- The title without a date or version at its end: "JMdict [2026-08-23]" and "JMdict [2026-10-28]" are one dictionary.
-- A lone year stays, "NHK (1998)" and "NHK (2016)" are two.
function Importer.baseTitle(title)
    local base, version = title:match("^(.-)%s*[%[%(]([^%[%]%(%)]*)[%]%)]%s*$")
    if base and base ~= "" and (version:match("^[vV]%d[%w%.%-_]*$") or version:match("^%d+[%.%-/_]%d[%d%.%-/_]*$")
            or version:match("^%d%d%d%d%d%d%d%d$")) then
        return base
    end
    return title
end

--- ASCII, with a hash because titles can differ only in what is left out.
function Importer.fileName(title)
    title = Importer.baseTitle(title)
    local ascii = title:gsub("[^%w%-]+", "_"):gsub("^_+", ""):sub(1, 60):gsub("_+$", "")
    return (ascii ~= "" and ascii .. "-" or "") .. sha2.md5(title):sub(1, 8) .. ".db"
end

-- Import --

local temp_dir -- SQLite only gets the pointer: this keeps it alive

--- Makes SQLite sort in dir instead of /tmp, a RAM disk on Kindles. SQLITE_TMPDIR alone is only read when SQLite starts.
local function setTempDir(dir)
    temp_dir = dir and ffi.new("char[?]", #dir + 1, dir)
    local ok = pcall(function() sqlite.sqlite3_temp_directory = temp_dir end)
    if not ok and dir then
        C.setenv("SQLITE_TMPDIR", dir, 1)
    end
end

pcall(ffi.cdef, [[
typedef struct jd_sqlite3_vfs {
    int iVersion, szOsFile, mxPathname;
    struct jd_sqlite3_vfs *pNext;
    const char *zName;
    void *pAppData;
    void *methods[13];
    int (*xSetSystemCall)(struct jd_sqlite3_vfs *, const char *, void (*)(void));
} jd_sqlite3_vfs;
void *sqlite3_vfs_find(const char *);
int rmdir(const char *);
]])

--- SQLite deletes its temporary files right after opening them, which the user storage of Kindles does not support.
-- With keep, its "delete" is rmdir, which never touches a file. KOReader for Android hides the function, and does not need it.
local function keepTempFiles(keep)
    local found, vfs = pcall(function() return ffi.cast("jd_sqlite3_vfs *", sqlite.sqlite3_vfs_find(nil)) end)
    if found and vfs ~= nil and vfs.iVersion >= 3 then
        vfs.xSetSystemCall(vfs, "unlink", keep and ffi.cast("void (*)(void)", C.rmdir) or nil)
    end
end

local function removeTempFiles(dir)
    for name in lfs.dir(dir) do
        if name:find("^etilqs_") then
            os.remove(dir .. "/" .. name)
        end
    end
end

local Job = {}
Job.__index = Job

function Job:open(path)
    self.db = SQ3.open(path)
    self.db:exec("PRAGMA page_size=4096; PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; PRAGMA cache_size=-8000")
    self.db:exec(TABLES)
    self.db:exec("BEGIN")
    self.insert_term = self.db:prepare("INSERT INTO term VALUES (?,?,?,?,?,?,?,?,?,?,?)")
    self.insert_tagset = self.db:prepare("INSERT INTO tagset VALUES (?,?,?,?)")
    self.insert_block = self.db:prepare("INSERT INTO block VALUES (?,?)")
    self.insert_freq = self.db:prepare("INSERT INTO raw_freq VALUES (?,?,?,?,?)")
    self.insert_pitch = self.db:prepare("INSERT INTO raw_pitch VALUES (?,?,?,?)")
    self.insert_tag = self.db:prepare("INSERT OR REPLACE INTO tag VALUES (?,?,?,?)")
    self.insert_kanji = self.db:prepare("INSERT OR REPLACE INTO kanji VALUES (?,?)")
end

function Job:close()
    if self.db then
        self.db:close()
        self.db = nil
    end
    C.free(self.scan.buf)
    C.free(self.block)
    self.scan.buf, self.block = nil, nil
end

function Job:tagset(rules, tags, term_tags)
    local key = rules .. "\0" .. tags .. "\0" .. term_tags
    local id = self.tagsets[key]
    if not id then
        if self.tagset_count % MAX_TAG_SETS == 0 then
            self.tagsets = {}
        end
        self.tagset_count = self.tagset_count + 1
        id = self.tagset_count
        self.tagsets[key] = id
        self.insert_tagset:reset():bind(id, rules, tags, term_tags):step()
    end
    return id
end

function Job:flushBlock()
    if self.block_len > 0 then
        local data, size = zstd.zstd_compress(self.block, self.block_len, ZSTD_LEVEL)
        self.insert_block:reset():bind(self.block_id, SQ3.blob(data, tonumber(size))):step()
        self.block_id, self.block_len = self.block_id + 1, 0
    end
end

--- Stores a glossary, returns its offset in the current block.
function Job:addGlossary(ptr, size)
    if self.block_len + size > self.block_capacity then
        self:flushBlock()
        if size > self.block_capacity then
            local grown = C.realloc(self.block, size)
            if grown == nil then
                fail("out of memory")
            end
            self.block, self.block_capacity = ffi.cast("uint8_t *", grown), size
        end
    end
    local pos = self.block_len
    ffi.copy(self.block + pos, ptr, size)
    self.block_len = pos + size
    return pos
end

function Job:addTerm(s, id, name)
    if not s.comma5 then
        return
    end
    local buf, first, last = s.buf, s.comma5 + 1, s.row_end
    if self.format ~= 1 and s.comma6 then
        last = s.comma6
    end
    -- The glossary is stored as it comes, only the other fields are decoded.
    local row = decode(ffi.string(buf + s.row, first - s.row) .. "0" .. ffi.string(buf + last, s.row_end + 1 - last), name)
    local expression, reading = text(row[1]), text(row[2])
    if expression == "" then -- seen in some dictionaries
        expression = reading
    end
    if expression == "" then
        return
    end
    local ptr, size = buf + first, last - first
    local json
    if self.format == 1 then
        json = "[" .. ffi.string(ptr, size) .. "]"
        ptr, size = json, #json
    elseif size < 4096 then
        json = ffi.string(ptr, size)
    end
    local rules = text(row[4])
    local mask = rulesMask(rules)
    self.has_rules = self.has_rules or mask ~= 0
    local redirect = json and redirectTarget(json)
    local pos = self:addGlossary(ptr, size)
    self.insert_term:reset():bind(id, expression, reading ~= "" and reading ~= expression and reading or nil,
        tonumber(row[5]) or 0, tonumber(row[7]) or 0,
        mask, self:tagset(rules, text(row[3]), text(row[8])), redirect, self.block_id, pos, size):step()
    self.counts.term = self.counts.term + 1
end

function Job:addMeta(s, id, name)
    local row = decode(ffi.string(s.buf + s.row, s.row_end + 1 - s.row), name)
    local expression, mode, data = text(row[1]), row[2], row[3]
    -- No reading: for every reading. An empty one: the expression itself.
    local reading = type(data) == "table" and type(data.reading) == "string" and data.reading or nil
    if expression == "" then
        expression = reading or ""
    end
    if expression == "" then
        return
    end
    if reading == expression then
        reading = ""
    end
    if mode == "freq" then
        if type(data) == "table" and data.frequency ~= nil then
            data = data.frequency
        else
            reading = nil
        end
        local value, display = parseFrequency(data)
        if value then
            self.insert_freq:reset():bind(id, expression, reading, value, Database.packDisplay(value, display)):step()
            self.counts.freq = self.counts.freq + 1
        end
    elseif mode == "pitch" and type(data) == "table" and type(data.pitches) == "table" then
        local packed = packPitches(data.pitches)
        if packed then
            self.insert_pitch:reset():bind(id, expression, reading, packed):step()
            self.counts.pitch = self.counts.pitch + 1
        end
    end
end

function Job:addTag(s, _, name)
    local row = decode(ffi.string(s.buf + s.row, s.row_end + 1 - s.row), name)
    if text(row[1]) ~= "" then
        self.insert_tag:reset():bind(row[1], text(row[2]), tonumber(row[3]) or 0, text(row[4])):step()
        self.has_tags = true
    end
end

function Job:addKanji(s, _, name)
    local row = decode(ffi.string(s.buf + s.row, s.row_end + 1 - s.row), name)
    local character, meanings, stats = text(row[1]), {}, {}
    if character == "" then
        return
    end
    for i, meaning in ipairs(self.format == 1 and { unpack(row, 5) } or type(row[5]) == "table" and row[5] or {}) do
        meanings[i] = text(meaning)
    end
    for _, key in ipairs({ "strokes", "grade", "freq", "jlpt" }) do -- the rest are other books' numbers
        stats[key] = type(row[6]) == "table" and self.format ~= 1 and tonumber(row[6][key]) or nil
    end
    self.insert_kanji:reset():bind(character, rapidjson.encode({
        on = text(row[2]), kun = text(row[3]), tags = text(row[4]), meanings = rapidjson.array(meanings), stats = rapidjson.object(stats),
    })):step()
    self.counts.kanji = self.counts.kanji + 1
end

--- Lists the banks: { [file name] = { kind, base, size } }, their number, and the index.
local function listBanks(zip_path)
    local banks, by_name, index = {}, {}, nil
    for archive, name, size in entries(zip_path) do
        local kind, number = name:match("^term_(%l-)_?bank_(%d+)%.json$")
        if not kind then
            kind, number = name:match("^(kanji)_bank_(%d+)%.json$")
        end
        if not kind then
            kind, number = name:match("^(tag)_bank_(%d+)%.json$")
        end
        if name == "index.json" then
            index = parseIndex(readText(archive, name))
        elseif kind == "" or kind == "meta" or kind == "kanji" or kind == "tag" then
            kind = kind == "" and "term" or kind
            local bank = { kind = kind, number = tonumber(number), size = size }
            banks[#banks + 1], by_name[name] = bank, bank
        end
    end
    if not index then
        fail("not a Yomitan dictionary: no index.json")
    end
    table.sort(banks, function(a, b) return a.number < b.number end)
    local base = { term = 1, meta = 1, kanji = 1, tag = 1 }
    for _, bank in ipairs(banks) do
        bank.base = base[bank.kind]
        base[bank.kind] = bank.base + math.ceil(bank.size / MIN_ROW_BYTES[bank.kind])
    end
    return by_name, #banks, index
end

function Job:run(zip_path, out_dir, progress)
    local banks, total, index = listBanks(zip_path)
    if total == 0 then
        fail(NOTHING)
    end
    self.format = tonumber(index.format or index.version)
    self.path = out_dir .. "/" .. Importer.fileName(index.title)
    self.tmp_path = self.path .. ".tmp"
    os.remove(self.tmp_path)
    pcall(removeTempFiles, out_dir)
    setTempDir(out_dir)
    keepTempFiles(true)
    self:open(self.tmp_path)

    local done = 0
    local function report(value)
        if progress and progress(value, total) == false then
            fail(CANCELLED)
        end
    end
    for archive, name in entries(zip_path) do
        local bank = banks[name]
        if bank then
            local id = bank.base - 1
            local add = bank.kind == "term" and self.addTerm or bank.kind == "kanji" and self.addKanji
                or bank.kind == "tag" and self.addTag or self.addMeta
            local next_report = PROGRESS_STEP
            scanBank(archive, name, bank.size, self.scan, function(s)
                id = id + 1
                add(self, s, id, name)
            end, function(read)
                if read >= next_report and read < bank.size then
                    next_report = read + PROGRESS_STEP
                    report(done + read / bank.size)
                end
            end)
            collectgarbage()
            done = done + 1
            report(done)
        end
    end
    self:finish(index)
end

function Job:finish(index)
    local counts = self.counts
    if counts.term + counts.freq + counts.pitch + counts.kanji == 0 then
        fail(NOTHING)
    end
    self:flushBlock()
    self.db:exec(INDEXES)
    self.db:prepare("INSERT INTO info VALUES (?)"):bind(rapidjson.encode({
        title = index.title,
        revision = text(index.revision),
        schema = Importer.SCHEMA,
        kinds = { term = counts.term > 0, freq = counts.freq > 0, pitch = counts.pitch > 0, kanji = counts.kanji > 0 },
        has_rules = self.has_rules,
        has_tags = self.has_tags,
        counts = counts,
        frequency_mode = type(index.frequencyMode) == "string" and index.frequencyMode or nil,
        updatable = index.isUpdatable == true and text(index.indexUrl) ~= "" and text(index.downloadUrl) ~= "",
        index_url = text(index.indexUrl),
        download_url = text(index.downloadUrl),
        author = text(index.author),
        attribution = text(index.attribution),
        description = text(index.description),
    })):step()
    self.db:exec("COMMIT")
end

function Importer.import(zip_path, out_dir, progress)
    local job = setmetatable({
        scan = { capacity = 0, buf = nil },
        block = ffi.cast("uint8_t *", C.malloc(BLOCK_SIZE)), block_capacity = BLOCK_SIZE, block_len = 0, block_id = 1,
        tagsets = {}, tagset_count = 0, has_rules = false, has_tags = false,
        counts = { term = 0, freq = 0, pitch = 0, kanji = 0 },
    }, Job)
    local ok, err = pcall(job.run, job, zip_path, out_dir, progress)
    local closed, close_err = pcall(job.close, job)
    keepTempFiles(false)
    setTempDir(nil)
    pcall(removeTempFiles, out_dir)
    collectgarbage()
    if ok and closed then
        local file = io.open(job.tmp_path, "r")
        ffiUtil.fsyncOpenedFile(file)
        file:close()
        ok, err = os.rename(job.tmp_path, job.path)
    elseif ok then
        ok, err = false, close_err
    end
    if ok then
        return job.path
    end
    if job.tmp_path then
        os.remove(job.tmp_path)
    end
    return nil, errorText(err)
end

return Importer
