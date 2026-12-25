--- Test helpers, and the program that runs a spec: ./luajit <repo>/spec/helper.lua <spec>, from KOReader's directory.

local root = debug.getinfo(1, "S").source:match("^@(.*)/spec/[^/]*$") or ".."
package.path = root .. "/hayabiki.koplugin/?.lua;common/?.lua;frontend/?.lua;" .. package.path
package.cpath = "common/?.so;" .. package.cpath
require("ffi").log = function() end
require("setupkoenv")

local Archiver = require("ffi/archiver")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local rapidjson = require("rapidjson")

local H = { root = root, failed = 0, passed = 0 }

-- H.tmp, a temporary directory made on first use.
setmetatable(H, { __index = function(_, key)
    if key == "tmp" then
        H.tmp = os.tmpname()
        os.remove(H.tmp)
        assert(lfs.mkdir(H.tmp))
        return H.tmp
    end
end })

local function show(value)
    return type(value) == "table" and rapidjson.encode(value, { sort_keys = true }) or tostring(value)
end

local function same(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then
        return a == b
    end
    for key, value in pairs(a) do
        if not same(value, b[key]) then
            return false
        end
    end
    for key in pairs(b) do
        if a[key] == nil then
            return false
        end
    end
    return true
end

function H.check(condition, what)
    if condition then
        H.passed = H.passed + 1
    else
        H.failed = H.failed + 1
        io.write("FAIL ", what, " (line ", debug.getinfo(2, "l").currentline, ")\n")
    end
    return condition
end

function H.eq(actual, expected, what)
    if same(actual, expected) then
        H.passed = H.passed + 1
        return true
    end
    H.failed = H.failed + 1
    io.write("FAIL ", what, " (line ", debug.getinfo(2, "l").currentline, ")\n  expected ", show(expected), "\n  got      ", show(actual), "\n")
end

--- One field of every row, to compare lists briefly.
function H.pluck(rows, field)
    local values = {}
    for i, row in ipairs(rows) do
        values[i] = row[field]
    end
    return values
end

--- New empty directory inside the temporary one.
function H.dir(name)
    local path = H.tmp .. "/" .. name
    assert(lfs.mkdir(path))
    return path
end

function H.files(dir)
    local names = {}
    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    return names
end

--- Writes a zip from { { name, table or string }, ... }; tables become JSON.
function H.zip(name, files)
    local path = H.tmp .. "/" .. name
    local writer = Archiver.Writer:new()
    assert(writer:open(path, "zip"))
    for _, file in ipairs(files) do
        local content = file[2]
        assert(writer:addFileFromMemory(file[1], type(content) == "table" and rapidjson.encode(content) or content))
    end
    writer:close()
    return path
end

--- The glossary of JMdict's redirect rows.
function H.redirect(target, href)
    return { { type = "structured-content", content = { tag = "span", style = { fontSize = "130%" }, content = {
        "⟶", { tag = "a", lang = "ja", href = href or "?query=" .. target .. "&wildcards=off", content = target },
    } } } }
end

--- Imports a dictionary made of these files and opens it.
function H.import(name, files, out_dir)
    local path = assert(require("hayabiki/importer").import(H.zip(name, files), out_dir or H.tmp))
    return assert(require("hayabiki/database").open(path)), path
end

package.loaded.helper = H
local ok, err = xpcall(function() dofile(arg[1]) end, debug.traceback)
if rawget(H, "tmp") then
    ffiUtil.purgeDir(H.tmp)
end
if not ok then
    H.failed = H.failed + 1
    io.write("ERROR ", err, "\n")
end
io.write(arg[1]:match("[^/]*$"), ": ", H.passed, " passed, ", H.failed, " failed\n")
os.exit(H.failed == 0 and 0 or 1)
