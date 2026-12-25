local Strokes = require("hayabiki/strokes")
local logger = require("logger")
local _ = require("gettext")

local Renderer = {}

local MAX_DEPTH = 100
local MAX_TARGETS = 3

-- MuPDF has no overline and no borders on inline elements, so the pitch line is a table. It makes some cells a hair
-- too narrow and breaks off the last character, hence the nowrap. An inline image in them can vanish, hence the block. Lengths are in em because it does not scale px.
Renderer.css = [[
a:link { color: black; }
.pitch { border-collapse: separate; border-spacing: 0; margin-bottom: 0.2em; }
.pitch td { padding: 0; white-space: nowrap; }
.pitch .line td { font-size: 0.4em; line-height: 1; }
.pitch .kana td { line-height: 1.1; }
.pitch .kana .up { margin-top: -0.3em; }
.pitch .kana .tag { margin-top: -0.4em; }
.pitch .kana .before-drop { padding-right: 0.1em; }
.pitch .high { border-top: 0.125em solid black; }
.pitch .drop { border-right: 0.125em solid black; }
.pitch .info { font-size: 0.75em; }
.name { font-size: 0.8em; }
.tags { border-collapse: separate; border-spacing: 0; margin-bottom: 0.15em; }
li .tags { margin-top: 0.2em; margin-bottom: 0.1em; }
.tags td, .pitch .kana .tag { padding: 0; white-space: nowrap; vertical-align: middle; }
.tags .tag, .pitch .kana .tag { font-size: 0.75em; line-height: 1.2; font-weight: bold; color: white; padding: 0.15em 0.4em 0; }
.tag a:link { color: white; text-decoration: none; }
.tags .value { font-size: 0.85em; line-height: 1.1; padding: 0.18em 0.4em 0; border: 0.06em solid black; }
.gap { width: 0.4em; }
.conjugation { color: #555555; text-align: left; line-height: 1; margin-bottom: 0.25em; }
.conjugation img { width: 0.85em; height: 0.87em; }
.marked { text-indent: -1.52em; text-align: left; }
.kanji { border-collapse: collapse; margin-bottom: 0.2em; }
.kanji td { padding: 0; vertical-align: top; text-align: left; }
.kanji .diagram { padding-right: 0.7em; }
.kanji img { display: block; }
.left { text-align: left; }
.whole { white-space: nowrap; }
]]

--- The user's choices for the popup: furigana, tags, frequency, pitch (also "number") and forms are on unless false,
-- compact is off unless true.
Renderer.options = {}
Renderer.font_size = 40 -- of the popup, in pixels
Renderer.max_width = 25 -- of a row, in em by widthOf()'s estimate

local function shows(part)
    return Renderer.options[part] ~= false
end

-- Yomitan's colours by category of the tag. Without colours they would be greys too light for the white text.
Renderer.TAG_GREY = "#404040"
Renderer.TAG_COLORS = {
    default = "#69696e", name = "#992a67", expression = "#b07f39", popular = "#025caa", frequent = "#4490a7",
    archaism = "#b04340", dictionary = "#9057ad", frequency = "#489148", partOfSpeech = "#565656", pronunciation = "#6640be",
}
Renderer.STAR_COLOR = "#ffd83b" -- an emoji in Yomitan
Renderer.colors = false -- set for colour screens

function Renderer.tagColor(category)
    return Renderer.colors and (Renderer.TAG_COLORS[category] or Renderer.TAG_COLORS.default) or Renderer.TAG_GREY
end

function Renderer.tagCss()
    if not Renderer.colors then return ".tag { background-color: " .. Renderer.TAG_GREY .. "; }\n" end
    local rules = {}
    for category, color in pairs(Renderer.TAG_COLORS) do
        rules[#rules + 1] = ".t-" .. category .. " { background-color: " .. color .. "; }\n"
    end
    rules[#rules + 1] = ".conjugation { color: #777777; }\n"
    rules[#rules + 1] = ".tags .value { border-color: " .. Renderer.TAG_COLORS.frequency .. "; }\n"
    rules[#rules + 1] = ".tags .p { border-color: " .. Renderer.TAG_COLORS.pronunciation .. "; }\n"
    return table.concat(rules)
end

-- MuPDF's own fallback loads this 16 MB font again for each script of a page (kanji, hiragana, katakana, symbols).
-- Naming it loads it once: a third of the memory and time of a popup.
Renderer.FONT_DIR = "fonts/noto"
Renderer.FONT_FILE = "NotoSansCJKsc-Regular.otf"
Renderer.font_css = [[
@font-face { font-family: 'cjk'; src: url(']] .. Renderer.FONT_FILE .. [['); }
.cjk { font-family: 'cjk'; }
.latin { font-family: 'Noto Sans'; }
]]

-- Glyphs missing from (or too small in) KOReader's bundled fonts.
local GLYPHS = {
    ["⭐"] = "★",
    ["📝"] = "✎",
    ["🔄"] = "⇄",
    ["ℹ"] = "ⓘ",
    ["💬"] = "※",
    ["⟶"] = "→",
    ["➡"] = "→",
    ["⛬"] = "∴",
    ["🌐"] = "⊕",
    ["\239\184\143"] = "", -- U+FE0F, emoji presentation
}

local function list(value)
    return type(value) == "table" and value or {}
end

-- The tables of a list, skipping anything else.
local function tables(value)
    local index, items = 0, list(value)
    return function()
        repeat index = index + 1 until items[index] == nil or type(items[index]) == "table"
        return items[index]
    end
end

local function str(value)
    return type(value) == "string" and value or ""
end

local function number(value)
    return string.format("%.14g", value)
end

-- Rough width of HTML in em: 1 for a CJK character, 0.55 for any other.
local function widthOf(html)
    local text = html:gsub("<[^>]*>", ""):gsub("&%a+;", " ")
    local wide = select(2, text:gsub("[\227-\244][\128-\191]+", ""))
    local all = select(2, text:gsub("[^\128-\191]", ""))
    return wide + (all - wide) * 0.55
end

local function escapeText(text)
    return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub("\194\160", "&nbsp;"))
end

local function escapeAttribute(text)
    return (text:gsub("&", "&amp;"):gsub('"', "&quot;"):gsub("\194\160", "&nbsp;"))
end

-- Yomitan's JAPANESE_RANGES and CHINESE_RANGES, the latter only where they add something.
local JAPANESE_RANGES = {
    { 0x3040, 0x30FF }, { 0x4E00, 0x9FFF }, { 0x3000, 0x303F }, { 0x3400, 0x4DBF }, { 0xF900, 0xFAFF },
    { 0xFF01, 0xFF9F }, { 0xFFE0, 0xFFEE }, { 0x20000, 0x323AF }, { 0x2EBF0, 0x2EE5F }, { 0x2F800, 0x2FA1F },
    { 0x323B0, 0x3347F },
}
local CHINESE_RANGES = {
    { 0x3100, 0x312F }, { 0x31A0, 0x31BF }, { 0x16FE0, 0x16FFF }, { 0xFE50, 0xFE6F }, { 0xFE10, 0xFE1F },
}

local function inRanges(code, ranges)
    for _, range in ipairs(ranges) do
        if code >= range[1] and code <= range[2] then return true end
    end
    return false
end

local function languageOf(text)
    if not text:find("[\227-\244]") then return nil end
    local chinese = false
    for a, b, c, d in text:gmatch("([\227-\244])([\128-\191])([\128-\191])([\128-\191]?)") do
        local code = (a:byte() % 16) * 4096 + (b:byte() % 64) * 64 + c:byte() % 64
        if a >= "\240" then
            code = d ~= "" and (a:byte() % 8) * 262144 + (b:byte() % 64) * 4096 + (c:byte() % 64) * 64 + d:byte() % 64 or 0
        end
        if inRanges(code, JAPANESE_RANGES) then return "ja" end
        chinese = chinese or inRanges(code, CHINESE_RANGES)
    end
    return chinese and "zh" or nil
end

--- Joins the HTML of structured content. `element(node, language, depth)` draws one element and `text(string)` one text.
-- Also returns the language the content's own texts give to the element around it, as Yomitan does.
local function walk(content, language, depth, element, text)
    local parts, detected = {}, nil
    local function add(item)
        if type(item) == "string" then
            if item ~= "" then
                parts[#parts + 1] = text(item)
                if not language then detected = languageOf(item) or detected end
            end
        elseif type(item) == "table" and depth < MAX_DEPTH then
            if type(item.tag) == "string" then
                parts[#parts + 1] = element(item, language, depth + 1)
            else
                for _, child in ipairs(item) do
                    if type(child) == "table" and type(child.tag) ~= "string" then
                        depth = depth + 1
                        add(child)
                        depth = depth - 1
                    else
                        add(child)
                    end
                end
            end
        end
    end
    add(content)
    return table.concat(parts), detected
end

---------------------------------------------------------------------------
-- Anki: the HTML of Yomitan's {glossary-brief}
---------------------------------------------------------------------------

local CELL_STYLE = "border-style:solid;padding:0.25em;vertical-align:top;border-width:1px;border-color:currentColor;"

-- Yomitan's structured-content-style.json, inlined by its Anki renderer.
local CLASS_STYLES = {
    table = "table-layout:auto;border-collapse:collapse;",
    thead = "font-weight:bold;",
    tfoot = "font-weight:bold;",
    th = "font-weight:bold;" .. CELL_STYLE,
    td = CELL_STYLE,
}

local PLAIN_TAGS = { ruby = true, rt = true, rp = true, table = true, thead = true, tbody = true, tfoot = true, tr = true }
local STYLED_TAGS = {
    div = true, span = true, ol = true, ul = true, li = true, details = true, summary = true, th = true, td = true,
}

-- In the order Yomitan assigns them.
local STYLE_KEYS = {
    "fontStyle", "fontWeight", "fontSize", "color", "background", "backgroundColor", "verticalAlign", "textAlign",
    "textEmphasis", "textShadow", "textDecorationLine", "textDecorationStyle", "textDecorationColor", "borderColor",
    "borderStyle", "borderRadius", "borderWidth", "clipPath", "margin", "marginTop", "marginLeft", "marginRight",
    "marginBottom", "padding", "paddingTop", "paddingLeft", "paddingRight", "paddingBottom", "wordBreak", "whiteSpace",
    "cursor", "listStyleType",
}
local STYLE_NAMES = {}
for _, key in ipairs(STYLE_KEYS) do
    STYLE_NAMES[key] = key:gsub("%u", function(c) return "-" .. c:lower() end)
end
STYLE_NAMES.textDecorationLine = "text-decoration"
local EM_KEYS = { marginTop = true, marginLeft = true, marginRight = true, marginBottom = true }

local function cssColor(hex)
    if #hex == 3 then hex = hex:gsub("%x", "%0%0") end
    if #hex ~= 6 then return nil end
    local value = tonumber(hex, 16)
    return string.format("rgb(%d, %d, %d)", math.floor(value / 65536), math.floor(value / 256) % 256, value % 256)
end

-- What a browser makes of a CSS value when it writes it back.
local function cssValue(key, value)
    value = value:gsub("'([^']*)'", '"%1"')
    if not value:find("var(", 1, true) then value = value:gsub("#(%x+)", cssColor) end
    if key:find("^margin") or key:find("^padding") then value = value:gsub("%f[%w.]0%f[^%w.%%]", "0px") end
    return value
end

local function strings(values)
    local found = {}
    for _, value in ipairs(values) do
        if type(value) == "string" then found[#found + 1] = value end
    end
    return found
end

local function styleCss(style)
    local parts = {}
    for _, key in ipairs(STYLE_KEYS) do
        local value = list(style)[key]
        if type(value) == "number" and EM_KEYS[key] then
            value = number(value) .. "em"
        elseif type(value) == "table" and key == "textDecorationLine" then
            value = table.concat(strings(value), " ")
            if value == "" then value = nil end
        end
        if type(value) == "string" then
            parts[#parts + 1] = STYLE_NAMES[key] .. ": " .. cssValue(key, value) .. ";"
        end
    end
    return table.concat(parts, " ")
end

local function attribute(name, value)
    return " " .. name .. '="' .. escapeAttribute(value) .. '"'
end

-- Sorted, because decoding loses the order; the dictionaries in use write them sorted.
local function dataAttributes(data)
    local names = {}
    for key, value in pairs(list(data)) do
        -- the DOM refuses these names and Yomitan ignores the error
        if type(key) == "string" and not key:find("%-%l") and not key:find("[%s/>=]")
            and (type(value) == "string" or type(value) == "number" or type(value) == "boolean") then
            local name = ("sc" .. key:gsub("^%l", string.upper)):gsub("%u", function(c) return "-" .. c:lower() end)
            names[#names + 1] = { key, attribute("data-" .. name, type(value) == "number" and number(value) or tostring(value)) }
        end
    end
    table.sort(names, function(a, b) return a[1] < b[1] end)
    for i, name in ipairs(names) do names[i] = name[2] end
    return table.concat(names)
end

local function glossaryText(text)
    return (escapeText(text):gsub("\n", "<br>"))
end

local TABLE_SECTIONS = { thead = true, tbody = true, tfoot = true }

-- Rows placed directly in a table end up in a <tbody>.
local function tableContent(node)
    local rows = node.content
    local items = type(rows) == "table" and not rows.tag and rows or { rows }
    for _, row in ipairs(items) do
        if type(row) == "table" and TABLE_SECTIONS[row.tag] then return rows end
    end
    return { tag = "tbody", content = rows }
end

local function urlDecode(text)
    return (text:gsub("%+", " "):gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
end

local glossaryElement
-- Yomitan leaves internal links dead in Anki; KOReader's popup follows bword:// ones.
local for_popup = false
-- Inside a list whose markers only the CJK font has.
local cjk_markers = false
-- Inside a list with a text for marker, which MuPDF does not know: it goes in the first line, left of the indent.
local text_marker
local LATIN_MARKERS = { disc = true, decimal = true, none = true }

local function glossaryLink(node, language, depth)
    local href = str(node.href)
    local internal = href:sub(1, 1) == "?"
    local query = for_popup and internal and href:match("[?&]query=([^&]+)")
    if query then
        href = "bword://" .. urlDecode(query)
    elseif internal then
        href = "#"
    end
    local lang = type(node.lang) == "string" and node.lang or nil
    local body, detected = walk(node.content, lang or language, depth, glossaryElement, glossaryText)
    return "<a" .. (lang and attribute("lang", lang) or "") .. attribute("href", href) .. "><span"
        .. (detected and attribute("lang", detected) or "") .. ">" .. body .. "</span>"
        .. (internal and "" or '<span style="display:none;"></span>') .. "</a>"
end

function glossaryElement(node, language, depth)
    local tag = node.tag
    if tag == "br" then return "<br>" end
    if tag == "a" then return glossaryLink(node, language, depth) end
    if for_popup and Renderer.options.compact and tag == "ul" and list(node.data).content == "glossary" then
        local glosses, items = {}, list(node.content)
        for item in tables(items.tag and { items } or items) do
            glosses[#glosses + 1] = walk(item.content, language, depth, glossaryElement, glossaryText)
        end
        return "<div>" .. table.concat(glosses, "; ") .. "</div>"
    end
    if tag == "img" and for_popup then return glossaryText(str(node.alt) ~= "" and node.alt or str(node.title)) end
    if not (PLAIN_TAGS[tag] or STYLED_TAGS[tag]) then return "" end

    local lang = type(node.lang) == "string" and node.lang or nil
    local content = node.content
    if tag == "table" then content = tableContent(node) end
    local outer_markers, outer_text = cjk_markers, text_marker
    local marker = for_popup and (tag == "ul" or tag == "ol") and str(list(node.style).listStyleType) or ""
    if tag == "ul" or tag == "ol" then text_marker = marker:match("^['\"](.-)%s*['\"]$") end
    cjk_markers = marker ~= "" and not LATIN_MARKERS[marker] and not text_marker
    local class = cjk_markers and ' class="cjk"' or ""
    local body, detected = walk(content, lang or language, depth, glossaryElement, glossaryText)
    local quoted = text_marker
    cjk_markers, text_marker = outer_markers, outer_text
    if tag == "li" and cjk_markers then body = '<div class="latin">' .. body .. "</div>" end
    if tag == "li" and text_marker then
        body = '<div class="marked">' .. escapeText(text_marker) .. "&nbsp;&nbsp;" .. body .. "</div>"
    end

    local attributes = { class, dataAttributes(node.data) }
    if lang then attributes[#attributes + 1] = attribute("lang", lang) end
    if tag == "td" or tag == "th" then
        for _, key in ipairs({ "colSpan", "rowSpan" }) do
            if type(node[key]) == "number" then
                attributes[#attributes + 1] = attribute(key:lower(), number(node[key]))
            end
        end
    end
    local style = STYLED_TAGS[tag] and styleCss(node.style) or ""
    if quoted and (tag == "ul" or tag == "ol") then style = style:gsub("list%-style%-type: [^;]*", "list-style-type: none") end
    local class_style = CLASS_STYLES[tag] or ""
    if style ~= "" then attributes[#attributes + 1] = attribute("style", class_style .. style) end
    if STYLED_TAGS[tag] then
        if type(node.title) == "string" then attributes[#attributes + 1] = attribute("title", node.title) end
        if node.open == true then attributes[#attributes + 1] = ' open=""' end
    end
    if detected then attributes[#attributes + 1] = attribute("lang", detected) end
    if style == "" and class_style ~= "" then attributes[#attributes + 1] = attribute("style", class_style) end

    local html = "<" .. tag .. table.concat(attributes) .. ">" .. body .. "</" .. tag .. ">"
    return tag == "table" and '<div style="display:block;">' .. html .. "</div>" or html
end

local function glossaryItem(item)
    if type(item) == "table" and item.type == "structured-content" then
        local body, detected = walk(item.content, nil, 0, glossaryElement, glossaryText)
        return "<span" .. (detected and attribute("lang", detected) or "") .. ">" .. body .. "</span>"
    end
    if type(item) == "table" and item.type == "text" then item = item.text end
    -- Yomitan leaves & alone here
    return (str(item):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub("\n", "<br>"))
end

local HANDLEBARS_ESCAPES = {
    ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;", ["'"] = "&#x27;", ["`"] = "&#x60;", ["="] = "&#x3D;",
}

local tagTable -- defined with the popup

-- As Yomitan's "compact tags": the part of speech only when it changes. The list already has the number of the sense.
local function entryTags(row, title, first, previous)
    local tags, parts = {}, {}
    for tag in tables(row.tag_list) do
        if tag.category == "partOfSpeech" then parts[#parts + 1] = tag.name end
    end
    local part_of_speech = table.concat(parts, " ")
    if shows("tags") then
        for tag in tables(row.tag_list) do
            if not tag.name:find("^%d+$") and (tag.category ~= "partOfSpeech" or part_of_speech ~= previous) then
                tags[#tags + 1] = tag
            end
        end
        if first then tags[#tags + 1] = { name = title, category = "dictionary" } end
    end
    return tagTable(tags), part_of_speech
end

local function glossaryRows(entries)
    local rows = {}
    for entry in tables(entries) do
        local open = '<li data-dictionary="' .. str(entry.title):gsub("[&<>\"'`=]", HANDLEBARS_ESCAPES) .. '">'
        local previous
        for row in tables(entry.rows) do
            local tags, items = "", {}
            if for_popup then tags, previous = entryTags(row, str(entry.title), previous == nil, previous) end
            for i, item in ipairs(list(row.glossary)) do items[i] = glossaryItem(item) end
            local body = items[1] or ""
            if #items > 1 and for_popup and Renderer.options.compact then
                body = table.concat(items, "; ")
            elseif #items > 1 then
                body = "<ul><li>" .. table.concat(items, "</li><li>") .. "</li></ul>"
            end
            rows[#rows + 1] = open .. tags .. body .. "</li>"
        end
    end
    return "<ol>" .. table.concat(rows) .. "</ol>"
end

local function kanjiMeanings(item)
    local meanings = {}
    for i, meaning in ipairs(list(item.meanings)) do meanings[i] = escapeText(str(meaning)) end
    return meanings
end

function Renderer.glossary(page)
    if page.kanji then
        local rows = {}
        for item in tables(page.kanji) do rows[#rows + 1] = "<li>" .. table.concat(kanjiMeanings(item), "</li><li>") .. "</li>" end
        return '<div style="text-align: left;" class="yomitan-glossary"><ul>' .. table.concat(rows) .. "</ul></div>"
    end
    return '<div style="text-align: left;" class="yomitan-glossary">' .. glossaryRows(list(page).entries) .. "</div>"
end

---------------------------------------------------------------------------
-- Pitch accent
---------------------------------------------------------------------------

local SMALL_KANA = {}
for kana in ("ぁぃぅぇぉゃゅょゎァィゥェォャュョヮ"):gmatch("[\227][\128-\191][\128-\191]") do SMALL_KANA[kana] = true end

local function moraeOf(reading)
    local morae = {}
    for char in reading:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if SMALL_KANA[char] and #morae > 0 then
            morae[#morae] = morae[#morae] .. char
        else
            morae[#morae + 1] = char
        end
    end
    return morae
end

-- `index` counts from 1; one past the last mora is the particle after the word.
local function isHigh(index, position)
    if type(position) == "string" then return position:sub(index, index) == "H" end
    if position == 1 then return index == 1 end
    return index > 1 and (position == 0 or index <= position)
end

local function downsteps(position)
    if type(position) ~= "string" then return number(position) end
    local steps = {}
    for i = 1, #position - 1 do
        if position:sub(i, i + 1) == "HL" then steps[#steps + 1] = i end
    end
    return steps[1] and table.concat(steps, ",") or position:sub(1, 1) == "L" and "0" or "-1"
end

local function isPosition(position)
    return type(position) == "number" or type(position) == "string" and position:find("^[HL]+$") ~= nil
end

local function pitchTable(line, kana)
    return '<table class="pitch"><tr class="line">' .. table.concat(line) .. '</tr><tr class="kana">'
        .. table.concat(kana) .. "</tr></table>"
end

-- The line is a row of low cells, so that the drop mark is a short hook, and the kana reach into it, as in Yomitan.
local function addPitch(line, kana, reading, position, info)
    local morae = moraeOf(reading)
    local start = 1
    for i, mora in ipairs(morae) do
        local high, next_high = isHigh(i, position), isHigh(i + 1, position)
        local drop = high and not next_high and not (type(position) == "string" and i >= #position)
        if i == #morae or high ~= next_high or drop then
            line[#line + 1] = "<td" .. (high and (drop and ' class="high drop"' or ' class="high"') or "") .. ">&nbsp;</td>"
            kana[#kana + 1] = "<td" .. (drop and ' class="before-drop"' or "") .. '><div class="up" lang="ja">'
                .. escapeText(table.concat(morae, "", start, i)) .. "</div></td>"
            start = i + 1
        end
    end
    line[#line + 1] = "<td></td>"
    kana[#kana + 1] = '<td class="info"><div class="up">&nbsp;[' .. downsteps(position) .. "]" .. info .. "</div></td>"
end

function Renderer.pitchHtml(reading, pitch)
    local position = list(pitch).position
    if type(reading) ~= "string" or not isPosition(position) then return "" end
    local line, kana = {}, {}
    addPitch(line, kana, reading, position, "")
    return pitchTable(line, kana)
end

---------------------------------------------------------------------------
-- Popup
---------------------------------------------------------------------------

local function replaceGlyphs(html)
    return (html:gsub("[\226\239\240][\128-\191]+", GLYPHS))
end

local function popupText(text)
    return replaceGlyphs(escapeText(text))
end

-- Titles often end in a date: "JMdict [2026-08-23]".
local function shortTitle(title)
    title = str(title)
    local short = title:gsub("%s*%[[^%[%]]*%]%s*$", "")
    return popupText(short ~= "" and short or title)
end

Renderer.NOTE = "hayabiki:note?"

local function urlEncode(text)
    return (text:gsub("[^%w%-_%.]", function(c) return string.format("%%%02X", c:byte()) end))
end

--- The text of a link that shows a note, nil for any other link. MuPDF has already decoded it.
function Renderer.noteOf(uri)
    return uri:sub(1, #Renderer.NOTE) == Renderer.NOTE and uri:sub(#Renderer.NOTE + 1) or nil
end

--- A tag as KOReader's fonts can show it.
function Renderer.tagName(tag)
    return replaceGlyphs(tag.name)
end

--- What the dictionary says of its tags, as text; nil when it says nothing.
function Renderer.notes(tags)
    local notes = {}
    for tag in tables(tags) do
        if str(tag.notes) ~= "" then notes[#notes + 1] = Renderer.tagName(tag) .. ": " .. tag.notes end
    end
    return #notes > 0 and table.concat(notes, "\n\n") or nil
end

local function tagCell(text, category)
    return '<td class="tag t-' .. (Renderer.TAG_COLORS[category] and category or "default") .. '">' .. text .. "</td>"
end

-- Tables because MuPDF gives inline text no background. They do not wrap, so the rows are cut here.
local function cellRows(items)
    local tables_, cells, width = {}, {}, 0
    local function flush()
        if #cells > 0 then tables_[#tables_ + 1] = '<table class="tags"><tr>' .. table.concat(cells) .. "</tr></table>" end
        cells, width = {}, 0
    end
    for _, item in ipairs(items) do
        if width > 0 and width + item.width > Renderer.max_width then flush() end
        cells[#cells + 1] = item.html .. '<td class="gap"></td>'
        width = width + item.width + 0.4
    end
    flush()
    return table.concat(tables_)
end

-- A tap anywhere on them shows the notes of all: one tag is too small to aim at.
function tagTable(tags)
    local items, notes = {}, Renderer.notes(tags)
    for i, tag in ipairs(tags) do
        local text = popupText(tag.name)
        if notes then text = '<a href="' .. Renderer.NOTE .. urlEncode(notes) .. '">' .. text .. "</a>" end
        items[i] = { html = tagCell(text, tag.category), width = widthOf(tag.name) * 0.8 + 0.6 }
    end
    return cellRows(items)
end

local function frequencyRows(page)
    local items = {}
    for dictionary in tables(page.frequencies) do
        local values, seen = {}, {}
        for item in tables(dictionary.items) do
            local display = item.display
            if type(display) ~= "string" then
                display = type(item.value) == "number" and number(item.value) or ""
            end
            if display ~= "" and not seen[display] then
                seen[display] = true
                values[#values + 1] = popupText(display)
            end
        end
        if #values > 0 then
            local title, value = shortTitle(dictionary.title), table.concat(values, ", ")
            items[#items + 1] = { html = tagCell(title, "frequency") .. '<td class="value">' .. value .. "</td>",
                width = widthOf(title) * 0.8 + widthOf(value) * 0.85 + 1.3 }
        end
    end
    return cellRows(items)
end

-- One line per dictionary, more when its patterns do not fit.
local function pitchRows(page, reading)
    local rows = {}
    for dictionary in tables(page.pitches) do
        local title, seen = shortTitle(dictionary.title), {}
        local label_width = widthOf(title) * 0.8 + 1
        local line, kana, width = { "<td></td><td></td>" }, { '<td><div class="tag t-pronunciation">' .. title .. '</div></td><td class="gap"></td>' }, label_width
        local empty, numbers = true, {}
        for item in tables(dictionary.items) do
            local position = item.position
            local key = isPosition(position) and downsteps(position)
            if key and not seen[key] then
                seen[key] = true
                local pattern_width = widthOf(reading) + 3
                if not empty and width + pattern_width > Renderer.max_width then
                    rows[#rows + 1] = pitchTable(line, kana)
                    line, kana, width = {}, {}, 0
                end
                addPitch(line, kana, reading, position, "&nbsp;&nbsp;")
                width, empty = width + pattern_width, false
                numbers[#numbers + 1] = "[" .. key .. "]"
            end
        end
        if Renderer.options.pitch == "number" then
            local value = table.concat(numbers, " ")
            if value ~= "" then
                rows[#rows + 1] = cellRows({ { html = tagCell(title, "pronunciation") .. '<td class="value p">' .. value .. "</td>", width = 0 } })
            end
        elseif not empty then rows[#rows + 1] = pitchTable(line, kana) end
    end
    return table.concat(rows)
end

--- True when the title of the popup has the reading above the word.
function Renderer.hasFurigana(page)
    return shows("furigana") and str(page.reading) ~= "" and page.reading ~= page.expression
end

local function popupHeader(page, is_target)
    local reading = str(page.reading) ~= "" and page.reading or str(page.expression)
    local pitch, plain = shows("pitch") and reading ~= "" and pitchRows(page, reading) or "", ""
    if (pitch == "" or Renderer.options.pitch == "number") and not is_target and reading ~= str(page.expression) and not Renderer.hasFurigana(page) then
        plain = '<div lang="ja">' .. escapeText(reading) .. "</div>"
    end
    return plain .. (shows("frequency") and frequencyRows(page) or "") .. pitch
end

-- Yomitan's jigsaw piece is an emoji, which KOReader's fonts do not have.
local JIGSAW = "iVBORw0KGgoAAAANSUhEUgAAAFIAAABUCAMAAAAmq5C0AAAAJFBMVEX////19fXR0dGjo6Nzc3NbW1v+/v5VVVX5+fnm5uZWVlb9/f33sykAAAABXklEQVRYw+2Y247DIAxEg8dAIP//v9t0t1K4KMRc0lbLPEdHOJgZw7JMjZcisNYMUp2ABtr+ScN0WSLsQeiwUMU2EK/NSNhIaCWSTUSNSE6R3EZ0NiPXu+7WypFDYiI/ZMcH9OWI02OSZXKzvzkfEr1belsRlv+BVIj/pTgqbIUmciInciK/BekZeMz8XoR0eIiSbNK/NuteH11BPj3Z0CtLmdJYYHe4TVxA7tnhjuGMYJ7fCGSKU1GcHYjihE/DZOOaHTu/H5GtYkonrbK0Es+YRdHNlasq5OkUulYh9c3IAYUP2J4BTdS/1fvX3W4bA8wta8H7C9G67q9FNRacCYqj8RPLgyKNM2zBr4U4zspbh9YcTx0/TTgZMndjjG+VQiRfOU4yJK4cehmS+iPxFcgB2zOgiXKVN7a69VRcpHiwjt9w0lce+axOxdwQI1HMy/evUocOvHuwFiKnuugHlipP0IGKARMAAAAASUVORK5CYII="
local JIGSAW_GREEN = "iVBORw0KGgoAAAANSUhEUgAAAFIAAABUCAMAAAAmq5C0AAAAHlBMVEX////E2LGQtWx1pElqnDq906iFrl7d6dLr8uStyZN24Q//AAABTklEQVRYw+2Y0XIDIQhFAwrI//9w00k7s4mmwIpJO/U+7sMRVrygl8vWCwRYai0IaUC68m4qlEPEehBmELneiZNjTIlTaifJTTshzFYHanMFOULOlaeOkPoPkAv+5YIdH9Xl7JGE7LxHYc77hmQf8d6KMgxTM4tyVZQwveH1hDZyIzdyI/8MkhVAMYZsoKrQdfnbpK9f3xv6kfDdS1n6TnP8Rg7kp88LP28mQGIPWo9z8eMv4vAI41gkegFwiPLDLD/f906FCfmZY3hsncz8FLLmI8uLE1+wPZpfRPxL8qa1tpFvbkMLZpKrzTchPmPBg0ZxXEHYbhQoVjtTs6SMdmZvHc32cXS8HAWRzXHmY0j0PHDFkOo59DEkeO6Ab0cuSJw9RvL2IhplrrNTsNiWHEWybcnhWV3MvhFGkjl0hZFgvpgFkaXbci1B5FaKPgBTDC9UxZL9zwAAAABJRU5ErkJggg=="

-- How the text in the book was made from the word: { "potential or passive", "negative" }.
local function conjugationLine(reasons)
    if #reasons == 0 then return "" end
    return '<div class="conjugation"><img src="data:image/png;base64,' .. (Renderer.colors and JIGSAW_GREEN or JIGSAW) .. '"/>&nbsp;'
        .. popupText(table.concat(reasons, "\194\160« ")) .. "</div>"
end

-- The distinct words the page redirects to, or nil when a row has content of its own.
local function redirects(page)
    local words, seen = {}, {}
    for entry in tables(page.entries) do
        for row in tables(entry.rows) do
            local word = row.redirect
            if type(word) ~= "string" or word == "" then return nil end
            if not seen[word] then
                seen[word] = true
                words[#words + 1] = word
            end
        end
    end
    return #words > 0 and words or nil
end

local STATISTICS = { { "freq", _("Frequency") }, { "grade", _("Grade") }, { "strokes", _("Strokes") }, { "jlpt", _("JLPT") } }

local function named(name, value)
    return '<span class="name">' .. name .. "</span>&nbsp;" .. value
end

local function readings(name, text)
    local items = {}
    for reading in str(text):gmatch("%S+") do items[#items + 1] = '<span class="whole">' .. popupText(reading) .. "</span>" end
    return #items > 0 and "<div class=\"left\">" .. named(name, table.concat(items, "、 ")) .. "</div>" or ""
end

local function statistics(item)
    local items = {}
    for _, statistic in ipairs(STATISTICS) do
        local value = list(item.stats)[statistic[1]]
        if type(value) == "number" then items[#items + 1] = named(statistic[2], number(value)) end
    end
    return #items > 0 and "<div class=\"left\">" .. table.concat(items, "&nbsp; ") .. "</div>" or ""
end

-- Yomitan's order, but with the meanings beside the diagram: under it they would not fit on the first screen.
local function kanjiPage(page)
    local parts = {}
    for item in tables(page.kanji) do
        local meanings = kanjiMeanings(item)
        if #meanings > 1 then
            for i, meaning in ipairs(meanings) do meanings[i] = i .. ".&nbsp;" .. meaning end
        end
        local text = replaceGlyphs(table.concat(meanings, "&nbsp; "))
        local image = #parts == 0 and Strokes.image(str(page.expression))
        if image then
            local em = Renderer.font_size
            text = ('<table class="kanji"><tr><td class="diagram"><img src="%s" style="width: %.2fem; height: %.2fem;"/></td><td>%s</td></tr></table>'):format(
                image.src, image.width / em, image.height / em, text)
        else
            text = '<div class="left">' .. text .. "</div>"
        end
        if #page.kanji > 1 then text = '<div class="name">' .. shortTitle(item.title) .. "</div>" .. text end
        parts[#parts + 1] = text .. readings(_("On"), item.on) .. readings(_("Kun"), item.kun) .. statistics(item)
    end
    return table.concat(parts)
end

-- JMdict's last row, a table of the other spellings, unless it is all there is.
local function withoutForms(entry, alone)
    local rows = {}
    for row in tables(entry.rows) do
        if not (" " .. str(row.tags) .. " "):find(" forms ", 1, true) then rows[#rows + 1] = row end
    end
    return #rows == 0 and alone and entry or { title = entry.title, rows = rows }
end

local function popupPage(page, depth)
    if page.kanji then return kanjiPage(page) end
    local parts = { popupHeader(page, depth > 1) }
    local words = redirects(page)
    if words then
        local target = type(page.target) == "table" and page.target or nil
        for _, word in ipairs(words) do
            local reading = ""
            -- the pitch line already shows it
            if target and target.expression == word and target.reading ~= word and str(target.reading) ~= ""
                and (Renderer.options.pitch == "number" or not shows("pitch") or #list(target.pitches) == 0) then
                reading = "【" .. popupText(target.reading) .. "】"
            end
            parts[#parts + 1] = '<div lang="ja">→ <a href="bword://' .. escapeAttribute(word) .. '">' .. popupText(word)
                .. "</a>" .. reading .. "</div>"
        end
        if target and depth < MAX_TARGETS then parts[#parts + 1] = popupPage(target, depth + 1) end
        return table.concat(parts)
    end

    for entry in tables(page.entries) do
        parts[#parts + 1] = replaceGlyphs(glossaryRows({ shows("forms") and entry or withoutForms(entry, #page.entries == 1) }))
    end
    return table.concat(parts)
end

-- Characters of the CJK font that KOReader's Noto Sans does not have.
local CJK = { "\226\133[\160-\191]", "\226[\134-\175\186-\191][\128-\191]", "[\227-\239][\128-\191][\128-\191]",
    "\240[\160-\175][\128-\191][\128-\191]" }

local function markCjk(text)
    for _, pattern in ipairs(CJK) do text = text:gsub(pattern, "\1%0\2") end
    return (text:gsub("\2\1", ""):gsub("\1", '<span class="cjk">'):gsub("\2", "</span>"))
end

--- Names the font of every CJK text of the HTML, for font_css.
function Renderer.nameFonts(html)
    local parts, position = {}, 1
    while true do
        local tag = html:find("<", position, true)
        parts[#parts + 1] = markCjk(html:sub(position, (tag or 0) - 1))
        if not tag then break end
        local stop = tag
        repeat
            stop = html:find('[">]', stop + 1)
            local quoted = stop and html:sub(stop, stop) == '"'
            if quoted then stop = html:find('"', stop + 1, true) end
        until not stop or not quoted
        parts[#parts + 1] = html:sub(tag, stop or -1)
        if not stop then break end
        position = stop + 1
    end
    return table.concat(parts)
end

-- Yomitan's layout: frequency, pitch accent, then each definition with its tags.
function Renderer.popup(page, conjugation)
    for_popup, cjk_markers = true, false
    local ok, html = pcall(popupPage, list(page), 1)
    for_popup = false
    if ok then return conjugationLine(list(conjugation)) .. html end
    logger.warn("hayabiki: cannot draw", str(list(page).expression), html)
    return _("This definition could not be shown.")
end

return Renderer
