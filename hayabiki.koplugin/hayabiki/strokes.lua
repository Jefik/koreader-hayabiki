--- The large character of a kanji page: its stroke order, from the font Yomitan uses, or plain without that font.

local Freetype = require("ffi/freetype")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local mime = require("mime")
local utf8charcode = require("ffi/util").utf8charcode

local Strokes = {
    FILE = "kanji-stroke-orders.ttf",
    path = nil, -- of the font, which the user downloads
    size = 280, -- in pixels
    plain = nil, -- function(character), returns it as a Blitbuffer
}

function Strokes.installed()
    return Strokes.path ~= nil and lfs.attributes(Strokes.path, "mode") == "file"
end

-- The numbered strokes, or the plain character, as a Blitbuffer in black on white.
local function draw(character)
    if Strokes.installed() then
        local font = Freetype.newFaceSize(Strokes.path, Strokes.size)
        local code = utf8charcode(character)
        local glyph = code and font:hasGlyph(code) and font:renderGlyph(code)
        font:done()
        if glyph then
            glyph.bb:invertRect(0, 0, glyph.bb:getWidth(), glyph.bb:getHeight())
            return glyph.bb
        end
    end
    return Strokes.plain and Strokes.plain(character)
end

-- Without the white around it.
local function toImage(bb)
    local left, top, right, bottom = bb:getWidth(), bb:getHeight(), -1, -1
    for y = 0, bb:getHeight() - 1 do
        for x = 0, bb:getWidth() - 1 do
            if bb:getPixel(x, y):getColor8().a < 255 then
                left, top, right, bottom = math.min(left, x), math.min(top, y), math.max(right, x), y
            end
        end
    end
    local w, h = right - left + 1, bottom - top + 1
    if w <= 0 then return end
    local pixels = ffi.new("uint8_t[?]", w * h)
    for y = 0, h - 1 do
        for x = 0, w - 1 do pixels[y * w + x] = bb:getPixel(left + x, top + y):getColor8().a end
    end
    -- MuPDF takes the format from the data: a PGM needs no compression.
    local data = mime.b64(("P5 %d %d 255\n"):format(w, h) .. ffi.string(pixels, w * h))
    return { src = "data:image/png;base64," .. data, width = w, height = h }
end

--- The large character of its page: src for an <img>, width and height. nil when it cannot be drawn.
function Strokes.image(character)
    local ok, bb = pcall(draw, character)
    if not ok then logger.warn("hayabiki: cannot draw", character, bb) end
    if not ok or not bb then return end
    local image = toImage(bb)
    bb:free()
    return image
end

return Strokes
