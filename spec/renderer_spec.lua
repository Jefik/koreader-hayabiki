-- From KOReader's folder: ./luajit <repo>/spec/renderer_spec.lua
local spec_dir = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$")
local Render = dofile(spec_dir .. "/render.lua")
local Renderer = require("hayabiki/renderer")
local rapidjson = require("rapidjson")

local failures = 0
local function check(name, got, expected)
    if got ~= expected then
        failures = failures + 1
        print(string.format("FAIL %s\n  expected %s\n  got      %s", name, tostring(expected), tostring(got)))
    end
end
local function checkFind(name, text, part, absent)
    local found = text:find(part, 1, true) ~= nil
    if found == (absent or false) then
        failures = failures + 1
        print(string.format("FAIL %s\n  %s %s\n  in %s", name, absent and "unexpected" or "missing", part, text))
    end
end

local function structured(content)
    return { type = "structured-content", content = content }
end
local function link(word, href)
    return structured({ tag = "span", content = { "⟶", { tag = "a", lang = "ja", href = href or "?query=" .. word, content = word } } })
end
local function pageOf(rows, page)
    page = page or {}
    page.expression, page.reading = page.expression or "猫", page.reading or "ねこ"
    page.entries = { { title = "JMdict [2026-12-24]", rows = rows } }
    return page
end

-- The expected HTML comes from a converter whose output was checked against cards made by Yomitan.
local GLOSSARIES = {
    { "one plain gloss",
        [==[[["a < b & \"c\"\nsecond line"]]]==],
        [==[<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]">a &lt; b & "c"<br>second line</li></ol></div>]==] },
    { "several plain glosses",
        [==[[["to meddle", "to poke one's nose into", {"type": "text", "text": "to\ninterfere"}], ["x"]]]==],
        [==[<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]"><ul><li>to meddle</li><li>to poke one's nose into</li><li>to<br>interfere</li></ul></li><li data-dictionary="JMdict [2026-12-24]">x</li></ol></div>]==] },
    { "glosses, note and reference",
        [==[[[{"type": "structured-content", "content": [{"tag": "ul", "data": {"content": "glossary"}, "lang": "en", "style": {"listStyleType": "circle"}, "content": [{"tag": "li", "content": "childhood friend"}, {"tag": "li", "content": "old playmate"}]}, {"tag": "ul", "data": {"content": "notes"}, "lang": "ja", "style": {"listStyleType": "'📝 '"}, "content": {"tag": "li", "content": "usu. as ～に"}}, {"tag": "ul", "data": {"content": "references"}, "lang": "en", "style": {"listStyleType": "'➡️ '"}, "content": {"tag": "li", "content": ["see: ", {"tag": "a", "lang": "ja", "href": "?query=発句&wildcards=off", "content": "発句"}, {"tag": "span", "data": {"content": "refGlosses"}, "style": {"fontSize": "65%", "verticalAlign": "middle"}, "content": " first verse"}]}}]}]]]==],
        [==[<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]"><span><ul data-sc-content="glossary" lang="en" style="list-style-type: circle;"><li>childhood friend</li><li>old playmate</li></ul><ul data-sc-content="notes" lang="ja" style="list-style-type: &quot;📝 &quot;;"><li>usu. as ～に</li></ul><ul data-sc-content="references" lang="en" style="list-style-type: &quot;➡️ &quot;;"><li>see: <a lang="ja" href="#"><span>発句</span></a><span data-sc-content="refGlosses" style="font-size: 65%; vertical-align: middle;"> first verse</span></li></ul></span></li></ol></div>]==] },
    { "redirect",
        [==[[[{"type": "structured-content", "content": {"tag": "span", "style": {"fontSize": "130%"}, "content": ["⟶", {"tag": "a", "lang": "ja", "href": "?query=挙句&wildcards=off", "content": "挙句"}]}}]]]==],
        [==[<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]"><span><span style="font-size: 130%;">⟶<a lang="ja" href="#"><span>挙句</span></a></span></span></li></ol></div>]==] },
    { "forms table",
        [==[[[{"type": "structured-content", "content": {"tag": "table", "data": {"content": "formsTable"}, "content": [{"tag": "tr", "content": [{"tag": "th", "content": ""}, {"tag": "th", "style": {"textAlign": "center"}, "content": "今日"}]}, {"tag": "tr", "content": [{"tag": "th", "colSpan": 1, "style": {"textAlign": "left"}, "content": "きょう"}, {"tag": "td", "rowSpan": 2, "content": "★"}]}]}}]]]==],
        [==[<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]"><span><div style="display:block;"><table data-sc-content="formsTable" style="table-layout:auto;border-collapse:collapse;"><tbody><tr><th style="font-weight:bold;border-style:solid;padding:0.25em;vertical-align:top;border-width:1px;border-color:currentColor;"></th><th style="font-weight:bold;border-style:solid;padding:0.25em;vertical-align:top;border-width:1px;border-color:currentColor;text-align: center;" lang="ja">今日</th></tr><tr><th colspan="1" style="font-weight:bold;border-style:solid;padding:0.25em;vertical-align:top;border-width:1px;border-color:currentColor;text-align: left;" lang="ja">きょう</th><td rowspan="2" style="border-style:solid;padding:0.25em;vertical-align:top;border-width:1px;border-color:currentColor;">★</td></tr></tbody></table></div></span></li></ol></div>]==] },
    { "table with sections",
        [==[[[{"type": "structured-content", "content": {"tag": "table", "content": [{"tag": "thead", "content": {"tag": "tr", "content": {"tag": "th", "content": "a"}}}, {"tag": "tbody", "content": {"tag": "tr", "content": {"tag": "td", "content": "b"}}}]}}]]]==],
        [==[<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]"><span><div style="display:block;"><table style="table-layout:auto;border-collapse:collapse;"><thead style="font-weight:bold;"><tr><th style="font-weight:bold;border-style:solid;padding:0.25em;vertical-align:top;border-width:1px;border-color:currentColor;">a</th></tr></thead><tbody><tr><td style="border-style:solid;padding:0.25em;vertical-align:top;border-width:1px;border-color:currentColor;">b</td></tr></tbody></table></div></span></li></ol></div>]==] },
    { "ruby, external link and styles",
        [==[[[{"type": "structured-content", "content": [{"tag": "div", "data": {"name": "用例"}, "style": {"marginLeft": 0.5, "fontWeight": "bold", "textDecorationLine": ["underline", "overline"], "fontStyle": "italic"}, "title": "a \"title\"", "content": [{"tag": "ruby", "content": ["猫", {"tag": "rp", "content": "("}, {"tag": "rt", "content": "ねこ"}, {"tag": "rp", "content": ")"}]}, "と & <犬>\nです"]}, {"tag": "br"}, {"tag": "a", "href": "https://example.org/?a=1&b=2", "content": "site"}, {"tag": "details", "content": [{"tag": "summary", "content": "more"}, " text"]}]}]]]==],
        [==[<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]"><span><div data-sc-name="用例" style="font-style: italic; font-weight: bold; text-decoration: underline overline; margin-left: 0.5em;" title="a &quot;title&quot;" lang="ja"><ruby lang="ja">猫<rp>(</rp><rt lang="ja">ねこ</rt><rp>)</rp></ruby>と &amp; &lt;犬&gt;<br>です</div><br><a href="https://example.org/?a=1&amp;b=2"><span>site</span><span style="display:none;"></span></a><details><summary>more</summary>&nbsp;text</details></span></li></ol></div>]==] },
    { "images and unknown tags are left out",
        [==[[[{"type": "structured-content", "content": [{"tag": "img", "path": "a.png", "width": 1, "height": 1}, {"tag": "blink", "content": "no"}, "yes", null, 3]}, {"type": "image", "path": "b.png"}]]]==],
        [==[<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]"><ul><li><span>yes</span></li><li></li></ul></li></ol></div>]==] },
    { "empty glossary",
        [==[[[]]]==],
        [==[<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]"></li></ol></div>]==] },
}

for _, case in ipairs(GLOSSARIES) do
    local rows = {}
    for i, glossary in ipairs(rapidjson.decode(case[2])) do rows[i] = { glossary = glossary } end
    check("glossary: " .. case[1], Renderer.glossary(pageOf(rows)), case[3])
end

check("glossary: every dictionary in one list, titles escaped", Renderer.glossary({ entries = {
    { title = "A & \"B\"", rows = { { glossary = { "one" } } } },
    { title = "C", rows = { { glossary = { "two" } }, { glossary = { "three" } } } },
} }), '<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="A &amp; &quot;B&quot;">one</li>'
    .. '<li data-dictionary="C">two</li><li data-dictionary="C">three</li></ol></div>')
check("glossary: what the browser does to attributes", Renderer.glossary(pageOf({ { glossary = { structured({
    tag = "span", data = { ["sentence-key"] = "x", ["used"] = "b", ["codeName"] = "a" },
    style = { color = "#1A73E8", backgroundColor = "var(--bg, #333)", padding = "0 0.5em" }, content = "z",
}) } } })), '<div style="text-align: left;" class="yomitan-glossary"><ol><li data-dictionary="JMdict [2026-12-24]"><span>'
    .. '<span data-sc-code-name="a" data-sc-used="b" style="color: rgb(26, 115, 232); background-color: var(--bg, #333);'
    .. ' padding: 0px 0.5em;">z</span></span></li></ol></div>')

-- The pattern as text: _ low, ^ high, \ high and then a drop.
local function pattern(reading, position)
    local html = Renderer.pitchHtml(reading, { position = position })
    local marks, kana = {}, {}
    local line, below = html:match('<tr class="line">(.-)</tr><tr class="kana">(.*)</tr>')
    for class in line:gmatch("<td([^>]*)>&nbsp;") do
        marks[#marks + 1] = class:find("drop") and "\\" or class:find("high") and "^" or "_"
    end
    for text in below:gmatch('<div class="up" lang="ja">([^<]*)') do kana[#kana + 1] = text .. marks[#kana + 1] end
    return table.concat(kana) .. below:match("%[.-%]")
end
check("pitch: heiban", pattern("さくら", 0), "さ_くら^[0]")
check("pitch: atamadaka", pattern("きょう", 1), "きょ\\う_[1]")
check("pitch: nakadaka", pattern("おさななじみ", 4), "お_さなな\\じみ_[4]")
check("pitch: odaka", pattern("あたま", 3), "あ_たま\\[3]")
check("pitch: one mora", pattern("え", 0), "え_[0]")
check("pitch: small kana first, long vowel, small tsu and n", pattern("ァッチャーン", 3), "ァ_ッチャ\\ーン_[3]")
check("pitch: string", pattern("にほんご", "HLLH"), "に\\ほん_ご^[1]")
check("pitch: string with two drops", pattern("かきくけこ", "HLHLL"), "か\\き_く\\けこ_[1,3]")
check("pitch: odd position", Renderer.pitchHtml("ねこ", { position = {} }), "")

local one, two = { name = "1", category = "" }, { name = "2", category = "" }
local noun = { name = "n", category = "partOfSpeech", notes = "noun" }
local verb = { name = "vs", category = "partOfSpeech", notes = "verb" }
local kana = { name = "uk", category = "", notes = "top 1% + 50%20" }
-- The tags of each definition, as text.
local function tagsOf(html)
    local rows = {}
    for item in html:gmatch("<li data%-dictionary.-</li>") do
        local tags = {}
        for tag in (item:match('<table class="tags">(.-)</table>') or ""):gmatch('<td class="tag[^>]*>(.-)</td>') do
            tags[#tags + 1] = (tag:gsub("<[^>]*>", ""))
        end
        rows[#rows + 1] = table.concat(tags, " ")
    end
    return table.concat(rows, "|")
end

local cat_page = pageOf({
    { tags = "1 n uk", tag_list = { one, noun, kana }, glossary = { "cat", "feline" } },
    { tags = "2 n", tag_list = { two, noun }, glossary = { "shamisen" } },
    { tags = "3 vs", tag_list = { verb }, glossary = { "geisha" } },
    { tags = "forms", tag_list = { { name = "forms", category = "" } }, glossary = { "猫（★）", "ネコ" } },
}, {
    frequencies = { { title = "Jiten", items = {
        { value = 12343, display = "12343" }, { value = 69748, display = "69748㋕" }, { value = 12343, display = "12343" },
    } } },
    pitches = {
        { title = "First", items = { { position = 1 }, { position = 0 }, { position = 1 } } }, { title = "Second [2024]", items = { { position = 1 } } },
    },
})
local html = Renderer.popup(cat_page)
check("popup: a line per pitch dictionary", select(2, html:gsub('<table class="pitch">', "")), 2)
check("popup: equal pitch shown once in each", select(2, html:gsub("%[1%]", "")), 2)
checkFind("popup: pitch dictionary", html, '<div class="tag t-pronunciation">Second</div>')
checkFind("popup: frequency", html, '<table class="tags"><tr><td class="tag t-frequency">Jiten</td><td class="value">12343, 69748㋕</td>')
check("popup: tags, the part of speech when it changes", tagsOf(html), "n uk JMdict [2026-12-24]||vs|forms")
checkFind("popup: the definition as in Anki", html, "</table><ul><li>cat</li><li>feline</li></ul></li>")
checkFind("popup: the reading is above the word", html, '<div lang="ja">ねこ</div>', true)
check("notes of the tags", Renderer.notes({ { name = "⭐", notes = "high priority term" }, kana, { name = "x", notes = "" } }),
    "★: high priority term\n\nuk: top 1% + 50%20")
check("no notes", Renderer.notes({ one }), nil)
local tag_links = {}
for _, uri in ipairs(Render.links(Render.open(html, 1060, 2000, 39))) do tag_links[Renderer.noteOf(uri) or ""] = true end
check("popup: the tags link to their notes", tag_links["n: noun\n\nuk: top 1% + 50%20"], true)
check("other links are no notes", Renderer.noteOf("bword://猫"), nil)

local function withOptions(options)
    Renderer.options = options
    local result = Renderer.popup(cat_page)
    Renderer.options = {}
    return result
end
checkFind("option: no furigana", withOptions({ furigana = false, pitch = false }), '<div lang="ja">ねこ</div>')
checkFind("option: no furigana, the pitch line has the reading", withOptions({ furigana = false }), '<div lang="ja">ねこ</div>', true)
check("option: no tags", tagsOf(withOptions({ tags = false })), "|||")
checkFind("option: no frequency", withOptions({ frequency = false }), "Jiten", true)
checkFind("option: pitch as a number", withOptions({ pitch = "number" }), '<td class="tag t-pronunciation">First</td><td class="value p">[1] [0]</td>')
checkFind("option: no pitch", withOptions({ pitch = false }), "First", true)
checkFind("option: no other forms", withOptions({ forms = false }), "ネコ", true)
checkFind("option: compact", withOptions({ compact = true }), "</table>cat; feline</li>")
Renderer.options = { compact = true, forms = false }
checkFind("option: compact glosses of JMdict", Renderer.popup(pageOf({ { glossary = { structured({ tag = "ul", data = { content = "glossary" },
    content = { { tag = "li", content = "old friend" }, { tag = "li", content = "playmate" } } }) } } })), "<div>old friend; playmate</div>")
local conjugated = Renderer.popup(pageOf({ { glossary = { "to think" } } }), { "potential or passive", "negative" })
checkFind("popup: conjugation", conjugated, "&nbsp;potential or passive&nbsp;« negative</div>")
check("popup: no conjugation", Renderer.popup(pageOf({ { glossary = { "to think" } } }), {}):find("conjugation", 1, true), nil)
local marked = Renderer.popup(pageOf({ { glossary = { structured({ tag = "ul", style = { listStyleType = "'➡️ '" }, content = { tag = "li", content = "see" } }) } } }))
checkFind("popup: a text as list marker", marked, '<div class="marked">→&nbsp;&nbsp;see</div>')
checkFind("popup: no other marker beside it", marked, "list-style-type: none")
checkFind("option: forms stay when they are all there is", Renderer.popup(pageOf({ { tags = "forms", glossary = { "ネコ" } } })), "ネコ")
checkFind("options do not change Anki notes", Renderer.glossary(cat_page), "<ul><li>cat</li><li>feline</li></ul></li>")
checkFind("options do not change Anki notes: forms", Renderer.glossary(cat_page), "ネコ")
Renderer.options = {}
checkFind("glossary: without tags", Renderer.glossary(cat_page), "<table", true)
Renderer.colors = true
checkFind("colours of the tags", Renderer.tagCss(), ".t-popular { background-color: #025caa; }")
Renderer.colors = false

html = Renderer.popup({ expression = "猫", reading = "ねこ", entries = {
    { title = "JMdict [2026-12-24]", rows = { { glossary = { "⭐ cat" } } } },
    { title = "国語", rows = { { glossary = { "動物" } } } },
} })
checkFind("popup: glyphs the fonts have", html, "★ cat</li>")
check("popup: every dictionary named", tagsOf(html), "JMdict [2026-12-24]|国語")

html = Renderer.popup(pageOf({ { redirect = "挙句", glossary = { link("挙句") } } }, {
    expression = "挙げ句", reading = "挙げ句",
    target = pageOf({ { glossary = { "last line" } } }, { expression = "挙句", reading = "あげく" }),
}))
checkFind("popup: redirect with its target", html, '<div lang="ja">→ <a href="bword://挙句">挙句</a>【あげく】</div><ol><li data-dictionary')
checkFind("glossary: links stay dead after a popup", Renderer.glossary(pageOf({ { glossary = { link("挙句") } } })), 'href="#"')

local cat = { expression = "猫", reading = "", entries = {}, kanji = {
    { title = "KANJIDIC", on = "ビョウ", kun = "ねこ ねこま", meanings = { "cat", "a < b" }, stats = { strokes = 11, jlpt = 2 } } } }
check("popup: kanji", Renderer.popup(cat), '<div class="left">1.&nbsp;cat&nbsp; 2.&nbsp;a &lt; b</div>'
    .. '<div class="left"><span class="name">On</span>&nbsp;<span class="whole">ビョウ</span></div>'
    .. '<div class="left"><span class="name">Kun</span>&nbsp;<span class="whole">ねこ</span>、 <span class="whole">ねこま</span></div>'
    .. '<div class="left"><span class="name">Strokes</span>&nbsp;11&nbsp; <span class="name">JLPT</span>&nbsp;2</div>')
local Strokes = require("hayabiki/strokes")
Strokes.path = "fonts/noto/NotoSansCJKsc-Regular.otf" -- any font with the character
checkFind("popup: kanji with its diagram", Renderer.popup(cat), '<td class="diagram"><img src="data:image/png;base64,UDUg')
check("no diagram of a character the font lacks", Strokes.image("\244\143\191\189"), nil)
Strokes.path = "missing.ttf"
check("nothing to draw without the font", Strokes.image("猫"), nil)
Strokes.plain = function()
    local bb = require("ffi/blitbuffer").new(9, 9, 1)
    bb:fill(require("ffi/blitbuffer").COLOR_WHITE)
    bb:paintRect(2, 3, 5, 4, require("ffi/blitbuffer").COLOR_BLACK)
    return bb
end
local plain = Strokes.image("猫")
check("the plain character, without the white around it", plain.width .. "x" .. plain.height, "5x4")
Strokes.plain = nil
checkFind("glossary: kanji", Renderer.glossary(cat), "<ul><li>cat</li><li>a &lt; b</li></ul>")

-- MuPDF gives the words back intact.
local words = { "挙句", "Ａ／Ｂ", "ice cream", "100%", "a%20b", 'say "x"', "C#", "R&B", "what?" }
local items = {}
for i, word in ipairs(words) do
    local encoded = word:gsub("[^%w\128-\255]", function(c) return string.format("%%%02X", c:byte()) end)
    items[i] = link(word, "?query=" .. encoded .. "&wildcards=off")
end
local uris = {}
local document = Render.open(Renderer.popup(pageOf({ { glossary = items } })), 1060, 2000, 39)
for _, uri in ipairs(Render.links(document)) do uris[uri] = true end
for _, word in ipairs(words) do check("link: " .. word, uris["bword://" .. word], true) end
checkFind("link: not encoded in the source", Renderer.popup(pageOf({ { glossary = { link("５０％", "?query=５０％&wildcards=off") } } })),
    'href="bword://５０％"')

check("popup: an image as its text", (Renderer.popup(pageOf({ { glossary = { structured({ tag = "img", path = "a.png", alt = "名" }) } } }))
    :find("名", 1, true)) ~= nil, true)
check("style: a list with a null", (Renderer.glossary(pageOf({ { glossary = { structured({ tag = "span", content = "z",
    style = { textDecorationLine = { "underline", rapidjson.null } } }) } } })):find("text-decoration: underline;", 1, true)) ~= nil, true)

check("fonts named outside the tags", Renderer.nameFonts('a 猫ねこ★ “b”<i title="猫 > 犬">犬</i>&nbsp;é𠀋'),
    'a <span class="cjk">猫ねこ★</span> “b”<i title="猫 > 犬"><span class="cjk">犬</span></i>&nbsp;é<span class="cjk">𠀋</span>')

-- Nothing raises.
local deep = "x"
for _ = 1, 5000 do deep = { tag = "div", content = deep } end
local cyclic = pageOf({ { redirect = "a", glossary = {} } })
cyclic.target = cyclic
local odd = {
    {}, { entries = {} }, { entries = { {} } }, { entries = { 3, { rows = { {}, 3 } } } }, pageOf({ { glossary = rapidjson.null } }), cyclic,
    pageOf({ { tags = rapidjson.null, term_tags = 3, glossary = { rapidjson.null, 1, true, {}, { type = "image" }, { type = "text" },
        structured(), structured(rapidjson.null), structured(deep), structured({ tag = "a" }), structured({ tag = "nope", content = "n" }),
        structured({ tag = "ul", style = 3, data = { content = {} }, content = 5 }), structured("\255\240\128 bad utf-8 \227"),
        structured({ tag = "table", content = { tag = "td", colSpan = "x", style = { marginLeft = {}, textDecorationLine = { {} } } } }),
    } } }),
    { reading = "ねこ", frequencies = 3, pitches = { 3, { items = { 3, {}, { position = "x" } } } } },
    { kanji = { 3, {}, { on = 3, meanings = { {} }, stats = { strokes = "x" } } } },
    { reading = 5, frequencies = { {}, { items = { {}, 3 } } }, pitches = { 3, { items = { {}, { position = "x" } } } } },
}
for i, page in ipairs(odd) do
    for _, name in ipairs({ "popup", "glossary" }) do
        local ok, result = pcall(Renderer[name], page)
        check("odd page " .. i .. " " .. name, ok and type(result) or result, "string")
    end
end

print(failures == 0 and "renderer: ok" or "renderer: " .. failures .. " failed")
os.exit(failures == 0 and 0 or 1)
