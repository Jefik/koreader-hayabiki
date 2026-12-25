-- KOReader's own rules, with each verb's real part of speech.
package.path = "plugins/japanese.koplugin/?.lua;" .. package.path
local helper = require("helper")
local bit = require("bit")
local silent = setmetatable({}, { __index = function() return function() end end })
package.loaded.logger = silent
package.loaded["ui/widget/infomessage"], package.loaded["ui/uimanager"] = {}, {}
_G.G_reader_settings = { readSetting = function() end }

local Conjugation = require("hayabiki/conjugation")
local deinflector = require("deinflector"):new{}
deinflector:init()

local V1, V5, VS, VK, ADJ = 0x01, 0x02, 0x04, 0x08, 0x10
local forms = {
    { "来る", VK, { "来た", "来ない", "来ます", "来なかった", "来られる", "来ました" } },
    { "食べる", V1, { "食べられた", "食べられなかった", "食べている", "食べさせられた", "食べれば" } },
    { "考える", V1, { "考えられない", "考えられる", "考えた" } },
    { "見る", V1, { "見られた", "見て", "見ない" } },
    { "書く", V5, { "書かれた", "書けない", "書いてしまった", "書こう" } },
    { "する", VS, { "した", "しない", "される", "しています" } },
    { "高い", ADJ, { "高くなかった", "高ければ", "高すぎる" } },
}

local function find(results, term)
    for _, result in ipairs(results) do
        if result.term == term then return result end
    end
end
for _, verb in ipairs(forms) do
    for _, form in ipairs(verb[3]) do
        local result = find(Conjugation.deinflect(deinflector.rules, form), verb[1])
        helper.check(result and bit.band(result.rules, verb[2]) ~= 0, form .. " is " .. verb[1])
    end
end

local function reasons(form, term, mask)
    return table.concat(Conjugation.reasons(find(Conjugation.deinflect(deinflector.rules, form), term), { { mask = mask } }), ", ")
end
helper.eq(reasons("考えられなかった", "考える", V1), "potential or passive, negative, past", "conjugation of an ichidan verb")
helper.eq(reasons("書けない", "書く", V5), "potential, negative", "conjugation of a godan verb")
helper.eq(reasons("来た", "来る", VK), "past", "conjugation of 来る")
helper.eq(reasons("食べる", "食べる", V1), "", "the dictionary form has none")

for _, text in ipairs({ "食べさせられなかった", "行ってしまいました", "猫", "すみません", "読むな" }) do
    local mine = Conjugation.deinflect(deinflector.rules, text)
    helper.check(mine[1].term == text and mine[1].rules == 0, text .. " itself comes first")
    local missing = {}
    for _, result in ipairs(deinflector:deinflectVerbatim(text)) do
        if not find(mine, result.term) then missing[#missing + 1] = result.term end
    end
    helper.eq(missing, {}, "every form KOReader finds for " .. text)
end
