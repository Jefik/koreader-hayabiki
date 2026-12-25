--- Every dictionary form of a word, with all the parts of speech that lead to it.
-- KOReader's deinflector stops at the first path to a word, which often has the wrong part of speech (来た as an
-- ichidan verb), and which path comes first changes from one start to the next.

local bit = require("bit")

local Conjugation = {}

local by_ending = setmetatable({}, { __mode = "k" })

--- Rules by their last kana, in a fixed order. One without an ending applies to every word.
local function rulesByEnding(rules)
    if by_ending[rules] then return by_ending[rules] end
    local reasons, always, endings = {}, {}, {}
    for reason in pairs(rules) do reasons[#reasons + 1] = reason end
    table.sort(reasons)
    for _, reason in ipairs(reasons) do
        for _, rule in ipairs(rules[reason]) do
            local list = always
            if rule.kanaIn ~= "" then
                local kana = rule.kanaIn:sub(-3)
                endings[kana] = endings[kana] or {}
                list = endings[kana]
            end
            list[#list + 1] = { reason = reason, rule = rule }
        end
    end
    by_ending[rules] = { always = always, endings = endings }
    return by_ending[rules]
end

--- Same result as Deinflector:deinflectVerbatim(): { term, rules, reasons } of the text itself and of each form found.
-- `rules` has every part of speech, and `paths` the { rules, reasons } of each one, shortest first.
function Conjugation.deinflect(rules, text)
    local index = rulesByEnding(rules)
    local results = { { term = text, rules = 0, reasons = {} } }
    local by_term, seen = { [text] = results[1] }, {}
    local queue = { results[1] }
    local current
    local function apply(item)
        local rule = item.rule
        if current.rules ~= 0 and bit.band(current.rules, rule.rulesIn) == 0
            or current.term:sub(-#rule.kanaIn) ~= rule.kanaIn and rule.kanaIn ~= ""
            or #current.term - #rule.kanaIn + #rule.kanaOut <= 0 then
            return
        end
        local term = current.term:sub(1, #current.term - #rule.kanaIn) .. rule.kanaOut
        local key = term .. "\t" .. rule.rulesOut
        if seen[key] then return end
        seen[key] = true
        local reasons = { item.reason, unpack(current.reasons) }
        local path = { term = term, rules = rule.rulesOut, reasons = reasons }
        queue[#queue + 1] = path
        local result = by_term[term]
        if not result then
            result = { term = term, rules = rule.rulesOut, reasons = reasons, paths = { path } }
            by_term[term] = result
            results[#results + 1] = result
        elseif result.rules ~= 0 then
            result.rules = bit.bor(result.rules, rule.rulesOut)
            result.paths[#result.paths + 1] = path
        end
    end
    local position = 1
    while queue[position] do
        current = queue[position]
        for _, item in ipairs(index.endings[current.term:sub(-3)] or {}) do apply(item) end
        for _, item in ipairs(index.always) do apply(item) end
        position = position + 1
    end
    return results
end

--- What was undone to get to these dictionary rows, from the dictionary form on: { "potential", "negative" }.
function Conjugation.reasons(form, rows)
    for _, path in ipairs(form.paths or {}) do
        for _, row in ipairs(rows) do
            if bit.band(row.mask, path.rules) ~= 0 then return path.reasons end
        end
    end
    return form.reasons
end

return Conjugation
