--- The title of the popup as in Yomitan: the word with furigana and the tags of the word in boxes.
-- A tap on a kanji shows its page, and a tap elsewhere what the dictionary says of the tags.

local Blitbuffer = require("ffi/blitbuffer")
local DictQuickLookup = require("ui/widget/dictquicklookup")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local Renderer = require("hayabiki/renderer")
local Screen = require("device").screen
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local furigana = require("hayabiki/furigana")
local util = require("util")

local Headword = {}

-- The word is WORD_SIZE times the text (2 in Yomitan), and shrinks down to MIN_SIZE to fit.
local WORD_SIZE, MIN_SIZE = 1.8, 22
local FURIGANA_SIZE, TAG_SIZE = 0.5, 0.66
-- In ems: a kanji from its baseline up, and below it, the space under the furigana, and where the underline goes.
local KANJI_TOP, KANJI_BOTTOM, GAP, UNDERLINE = 0.86, 0.1, 0.04, 0.17

local function text(value, face, size, bold, color)
    return TextWidget:new{ text = value, face = Font:getFace(face, math.floor(size)), bold = bold, fgcolor = color, padding = 0, lang = "ja" }
end

local function textSize()
    return G_reader_settings:readSetting("dict_font_size") or 20
end

local function titleSize()
    return math.max(MIN_SIZE, textSize()) -- as KOReader's
end

local function wordSize()
    return math.max(titleSize(), math.floor(textSize() * WORD_SIZE))
end

--- A character in black on white, in its Japanese form.
function Headword.character(character, size)
    local widget = text(character, "cfont", size)
    local area = widget:getSize()
    local bb = Blitbuffer.new(area.w, area.h, Blitbuffer.TYPE_BB8)
    bb:fill(Blitbuffer.COLOR_WHITE)
    widget:paintTo(bb, 0, 0)
    widget:free()
    return bb
end

--- Sets what the title of the popup shows; page is nil for other dictionaries, and kanji has those of the word with a page.
function Headword.set(popup, page, kanji)
    popup.hayabiki_page = page
    popup.hayabiki_kanji = page and not page.kanji and kanji or {}
    popup.hayabiki_note = page and Renderer.options.tags ~= false and Renderer.notes(page.tags) or nil
    popup.hayabiki_pieces = nil
end

-- The pieces of the word side by side, and their width.
local function layOut(page, size)
    local pieces = Renderer.hasFurigana(page) and furigana(page.expression, page.reading) or { { text = page.expression } }
    local width = 0
    for _, piece in ipairs(pieces) do
        piece.base = text(piece.text, "tfont", size, true)
        piece.over = {}
        local base_w, over_w = piece.base:getSize().w, 0
        for i, kana in ipairs(piece.rt and util.splitToChars(piece.rt) or {}) do
            piece.over[i] = text(kana, "cfont", size * FURIGANA_SIZE)
            over_w = over_w + piece.over[i]:getSize().w
        end
        piece.x, piece.w = width, math.max(base_w, over_w)
        piece.base_x = width + math.floor((piece.w - base_w) / 2)
        -- Each kana gets the same share of the space left, half on each side, as browsers do.
        piece.over_gap = (piece.w - over_w) / math.max(1, #piece.over)
        width = width + piece.w
    end
    return pieces, width
end

local function free(pieces)
    for _, piece in ipairs(pieces) do
        piece.base:free()
        for _, kana in ipairs(piece.over) do kana:free() end
    end
end

local function widthOf(value, size)
    local widget = text(value, "tfont", size, true)
    local width = widget:getSize().w
    widget:free()
    return width
end

-- A dashed line under the kanji that a tap opens.
local function underline(piece, kanji, size, bb, x, top)
    local em, thickness, start = Screen:scaleBySize(size), Size.line.thin, ""
    local y = top + piece.base:getBaseline() + math.floor(em * UNDERLINE)
    local dash = math.max(2 * thickness, math.floor(em / 12))
    for _, character in ipairs(util.splitToChars(piece.text)) do
        local from = kanji[character] and start ~= "" and widthOf(start, size) or 0
        start = start .. character
        if kanji[character] then
            for left = from, widthOf(start, size) - dash, 2 * dash do
                bb:paintRect(x + left, y, dash, thickness, Blitbuffer.COLOR_BLACK)
            end
        end
    end
end

-- The largest size at which the word fits: the size, its pieces and its width.
-- Without pieces, not even the smallest does.
local function fit(page, max_width)
    local size = wordSize()
    local pieces, width = layOut(page, size)
    while width > max_width and size > MIN_SIZE do
        free(pieces)
        size = math.max(MIN_SIZE, math.min(size - 1, math.floor(size * max_width / width)))
        pieces, width = layOut(page, size)
    end
    if width <= max_width then return size, pieces, width end
    free(pieces)
    return titleSize()
end

-- Where the furigana ends, from the top of the word.
local function furiganaBottom(base, size)
    return math.floor(base:getBaseline() - Screen:scaleBySize(size) * (KANJI_TOP + GAP))
end

-- Paints the word on the line that ends at bottom. Returns its width and height, or nil when it does not fit.
local function paintWord(popup, bb, x, bottom, max_width)
    local size, pieces, width = fit(popup.hayabiki_page, max_width)
    popup.hayabiki_pieces, popup.hayabiki_word_size = pieces, size
    if not pieces then return end
    local height = pieces[1].base:getSize().h
    for _, piece in ipairs(pieces) do
        local top = bottom - height
        piece.base:paintTo(bb, x + piece.base_x, top)
        underline(piece, popup.hayabiki_kanji, size, bb, x + piece.base_x, top)
        local descent = math.floor(Screen:scaleBySize(size) * FURIGANA_SIZE * KANJI_BOTTOM)
        local over_x = x + piece.x + piece.over_gap / 2
        for _, kana in ipairs(piece.over) do
            kana:paintTo(bb, math.floor(over_x), top + furiganaBottom(piece.base, size) - descent - kana:getBaseline())
            over_x = over_x + kana:getSize().w + piece.over_gap
        end
    end
    free(pieces)
    return width, height
end

-- The character of the word at x, from its left edge.
local function characterAt(popup, x)
    for _, piece in ipairs(popup.hayabiki_pieces or {}) do
        if x >= piece.x and x < piece.x + piece.w then
            local characters, start = util.splitToChars(piece.text), ""
            for i, character in ipairs(characters) do
                start = start .. character
                local right = piece.base_x + widthOf(start, popup.hayabiki_word_size)
                if x < right or i == #characters then return character end
            end
        end
    end
end

local TAG_GAP = 3 * Size.padding.small
-- The font leaves room below the word, which goes over KOReader's space before the definition.
local OVERLAP = math.floor(Size.padding.large / 2)

-- TextWidget paints colours as greys: its white text on black is the mask for the colour.
local function paintColored(label, bb, x, y, color)
    local size = label:getSize()
    local mask = Blitbuffer.new(size.w, size.h, Blitbuffer.TYPE_BB8)
    label:paintTo(mask, 0, 0)
    bb:colorblitFromRGB32(mask, x, y, 0, 0, size.w, size.h, color)
    mask:free()
end

-- As many tags as fit.
local function paintTags(popup, bb, x, y, height, max_width)
    local padding, width = Size.padding.small, 0
    for _, tag in ipairs(popup.hayabiki_page.tags or {}) do
        local label = text(Renderer.tagName(tag), "cfont", textSize() * TAG_SIZE, true, Blitbuffer.COLOR_WHITE)
        local size = label:getSize()
        local w, h = size.w + 4 * padding, size.h
        local fits = width + w + TAG_GAP <= max_width
        if fits then
            local left, top = x + width + TAG_GAP, y + math.floor((height - h) / 2)
            bb:paintRoundedRectRGB32(left, top, w, h, Blitbuffer.colorFromString(Renderer.tagColor(tag.category)), Size.radius.default)
            if Renderer.colors and tag.name == "⭐" then
                paintColored(label, bb, left + 2 * padding, top, Blitbuffer.colorFromString(Renderer.STAR_COLOR))
            else
                label:paintTo(bb, left + 2 * padding, top)
            end
            width = width + w + TAG_GAP
        end
        label:free()
        if not fits then break end
    end
    return width
end

local function paintTitle(popup, widget, bb, x, y)
    local bottom, max_width = y + popup.word_line_height + OVERLAP, math.min(widget.max_width, popup.hayabiki_max_width)
    local width, height
    if popup.hayabiki_page.kanji then -- the page itself has the kanji, larger
        width, height = -TAG_GAP, widget:getSize().h
    else
        width, height = paintWord(popup, bb, x, bottom, max_width)
    end
    if not width then -- "reading【expression】", cut
        width, height = widget:getSize().w, widget:getSize().h
        widget:_hayabiki_paintTo(bb, x, bottom - height)
    end
    if Renderer.options.tags ~= false then
        width = width + paintTags(popup, bb, x + width, bottom - height, height, max_width - width)
    end
    popup.hayabiki_word_area = Geom:new{ x = x, y = y, w = math.max(0, width), h = popup.word_line_height + OVERLAP }
end

-- The room for the word beside the counter and the edit button, as DictQuickLookup:init computes it, and a gap.
local function maxWidth(popup)
    local large = popup.temp_large_window or DictQuickLookup.temp_large_window_request or G_reader_settings:isTrue("dict_largewindow")
    local width = large and Screen:getWidth() - 2 * Size.margin.default or popup.width or Screen:getWidth() - Screen:scaleBySize(80)
    local counter = text(("%d / %d"):format(#popup.results, #popup.results), "cfont", titleSize())
    width = width - 2 * Size.border.window - 2 * Size.padding.large - Screen:scaleBySize(32)
        - 2 * Size.padding.small - Size.padding.default - counter:getSize().w
    counter:free()
    return width - Size.padding.large
end

-- The height of the title: the tallest word, or KOReader's without words of these dictionaries.
local function setHeight(popup)
    for _, result in ipairs(popup.results or {}) do
        if result.hayabiki and result.page then
            popup.hayabiki_max_width = popup.hayabiki_max_width or maxWidth(popup)
            local size, pieces = titleSize(), nil
            if not result.page.kanji then size, pieces = fit(result.page, popup.hayabiki_max_width) end
            local word = text("z", "tfont", size, true)
            local height = word:getSize().h
            if pieces then
                if Renderer.hasFurigana(result.page) then
                    height = height + math.max(0, math.ceil(Screen:scaleBySize(size) * FURIGANA_SIZE) - furiganaBottom(word, size))
                end
                free(pieces)
            end
            word:free()
            popup.word_line_height = math.max(popup.word_line_height or 0, height - OVERLAP)
            if pieces and size == titleSize() and Renderer.hasFurigana(result.page) then return end -- none is taller
        end
    end
end

--- show_kanji(popup, character) returns whether there was a page to show.
function Headword.hook(show_kanji)
    if DictQuickLookup._hayabiki_init then return end
    DictQuickLookup._hayabiki_init = DictQuickLookup.init
    DictQuickLookup.init = function(self, ...)
        setHeight(self)
        self:_hayabiki_init(...)
        local widget = self.lookup_word_text
        if not widget then return end
        widget._hayabiki_paintTo = widget.paintTo
        widget.paintTo = function(this, bb, x, y)
            if self.hayabiki_page then return paintTitle(self, this, bb, x, y) end
            return this:_hayabiki_paintTo(bb, x, self.hayabiki_max_width and y + self.word_line_height + OVERLAP - this:getSize().h or y)
        end
    end
    local onTap = DictQuickLookup.onTap
    DictQuickLookup.onTap = function(self, arg, ges)
        local page, area = self.hayabiki_page, self.hayabiki_word_area
        if page and area and ges.pos:intersectWith(area) then
            local character = not page.kanji and characterAt(self, ges.pos.x - area.x)
            if character and show_kanji(self, character) then return true end
            if self.hayabiki_note then
                UIManager:show(InfoMessage:new{ text = self.hayabiki_note, show_icon = false })
                return true
            end
        end
        return onTap(self, arg, ges)
    end
end

return Headword
