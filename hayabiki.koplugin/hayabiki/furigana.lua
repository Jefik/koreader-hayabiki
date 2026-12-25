--- Splits a word so that its reading goes over the kanji only.

local UTF8_CHAR = "[%z\1-\127\194-\244][\128-\191]*"

local function utf8_chars(s)
    local out = {}
    for ch in s:gmatch(UTF8_CHAR) do
        out[#out + 1] = ch
    end
    return out
end

local function codepoint(ch)
    local b1, b2, b3 = ch:byte(1, 3)
    if #ch == 3 then
        return (b1 % 16) * 4096 + (b2 % 64) * 64 + (b3 % 64)
    end
    return b1
end

local function encode_3byte(cp)
    return string.char(224 + math.floor(cp / 4096), 128 + math.floor(cp / 64) % 64, 128 + cp % 64)
end

local function is_kana(ch)
    local cp = codepoint(ch)
    return #ch == 3 and cp >= 0x3041 and cp <= 0x30FF and cp ~= 0x30FB
end

local function to_hiragana(s)
    return (s:gsub(UTF8_CHAR, function(ch)
        local cp = codepoint(ch)
        if #ch == 3 and cp >= 0x30A1 and cp <= 0x30F6 then
            return encode_3byte(cp - 0x60)
        end
        return ch
    end))
end

local function segment(word)
    local segments = {}
    for _, ch in ipairs(utf8_chars(word)) do
        local kana = is_kana(ch)
        local last = segments[#segments]
        if last and last.kana == kana then
            last.text = last.text .. ch
        else
            segments[#segments + 1] = { text = ch, kana = kana }
        end
    end
    return segments
end

-- Backtracking match of segments against the reading; fills out[i] with the
-- reading assigned to each kanji segment.
local function distribute(segments, i, reading, pos, out)
    local seg = segments[i]
    if not seg then
        return pos > #reading
    end
    if seg.kana then
        local kana = utf8_chars(to_hiragana(seg.text))
        for k = 1, #kana do
            if to_hiragana(reading[pos + k - 1] or "") ~= kana[k] then
                return false
            end
        end
        return distribute(segments, i + 1, reading, pos + #kana, out)
    end
    local last = (i == #segments) and #reading or #reading - 1
    for stop = pos, last do
        if distribute(segments, i + 1, reading, stop + 1, out) then
            out[i] = table.concat(reading, "", pos, stop)
            return true
        end
    end
    return false
end

--- { { text = "食", rt = "た" }, { text = "べ" }, { text = "物", rt = "もの" } }
-- One piece with the whole reading when it cannot be split.
local function furigana(expression, reading)
    if not reading or reading == "" or to_hiragana(expression) == to_hiragana(reading) then
        return { { text = expression } }
    end
    local segments, rts = segment(expression), {}
    if not distribute(segments, 1, utf8_chars(reading), 1, rts) then
        return { { text = expression, rt = reading } }
    end
    for i, seg in ipairs(segments) do segments[i] = { text = seg.text, rt = rts[i] } end
    return segments
end

return furigana
