-- Draws a popup page with KOReader's MuPDF, to look at it on the PC.
-- From KOReader's folder: ./luajit <repo>/spec/render.lua page.json out.png [width height font_size]
-- page.json is a page as the renderer takes it, or { "html": ..., "css": ... } to draw HTML as it is.
local repo = debug.getinfo(1, "S").source:match("^@(.*)/spec/[^/]*$")
package.path = "common/?.lua;frontend/?.lua;" .. repo .. "/hayabiki.koplugin/?.lua;" .. package.path
package.cpath = "common/?.so;" .. package.cpath
require("setupkoenv")

local DrawContext = require("ffi/drawcontext")
local Mupdf = require("ffi/mupdf")
local rapidjson = require("rapidjson")
local Renderer = require("hayabiki/renderer")

-- What HtmlBoxWidget and DictQuickLookup:getHtmlDictionaryCss() put before the dictionary's CSS.
local BASE_CSS = [[
article, aside, button, details, dialog, figcaption, figure, footer, form, header, main, nav, summary { display: block; }
@page { margin: 0; font-family: 'Noto Sans'; }
body { margin: 0; line-height: 1.3; text-align: justify; }
blockquote, dd { margin: 0 1em; }
ol, ul, menu { margin: 0; padding: 0 1.7em; }
]]

local Render = {}

function Render.open(body, width, height, font_size, css)
    local html = string.format("<html><head><style>\n%s\n%s</style></head><body>%s</body></html>",
        BASE_CSS, css or Renderer.css, body)
    local document = Mupdf.openDocumentFromText(html:gsub("%<br ?/?%>", "&nbsp;<div></div>"), "html")
    document:layoutDocument(width, height, font_size)
    return document
end

function Render.links(document)
    local uris = {}
    for number = 1, document:getPages() do
        local page = document:openPage(number)
        for _, link in ipairs(page:getPageLinks()) do
            table.insert(uris, link.uri)
        end
        page:close()
    end
    return uris
end

function Render.png(document, path, width, height)
    local page = document:openPage(1)
    local bb = page:draw_new(DrawContext.new(), width, height, 0, 0)
    page:close()
    bb:writePNG(path)
    bb:free()
end

if not arg[1] or not arg[0]:find("render%.lua$") then
    return Render
end

local file = assert(io.open(arg[1]))
local page = assert(rapidjson.decode(file:read("*a")))
file:close()
local width, height, font_size = tonumber(arg[3]) or 1060, tonumber(arg[4]) or 1000, tonumber(arg[5]) or 39
local start = os.clock()
local body = page.html or Renderer.popup(page)
local rendered = os.clock()
local document = Render.open(body, width, height, font_size, page.css)
print(string.format("html %d bytes in %.2f ms, layout %.2f ms, %d pages", #body,
    (rendered - start) * 1000, (os.clock() - rendered) * 1000, document:getPages()))
print("links", table.concat(Render.links(document), " "))
Render.png(document, arg[2], width, height)
