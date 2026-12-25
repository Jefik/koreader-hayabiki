local H = require("helper")
local furigana = require("hayabiki/furigana")

local function split(expression, reading)
    local out = {}
    for i, piece in ipairs(furigana(expression, reading)) do
        out[i] = piece.rt and piece.text .. "[" .. piece.rt .. "]" or piece.text
    end
    return table.concat(out, " ")
end

for _, case in ipairs{
    { "対極", "たいきょく", "対極[たいきょく]" },
    { "食べ物", "たべもの", "食[た] べ 物[もの]" },
    { "ちょっかいを出す", "ちょっかいをだす", "ちょっかいを 出[だ] す" },
    { "お茶", "おちゃ", "お 茶[ちゃ]" },
    { "ケシ粒", "けしつぶ", "ケシ 粒[つぶ]" },
    { "ネコ", "ねこ", "ネコ" },
    { "田中", "", "田中" },
    { "田中", nil, "田中" },
    { "今日は", "こんちわ", "今日は[こんちわ]" }, -- the kana do not match
} do
    H.eq(split(case[1], case[2]), case[3], case[1])
end
