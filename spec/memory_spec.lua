local check = require("helper").check

-- On a system without malloc_trim nothing may be left to run when a popup closes.
local ffi = require("ffi")
local popup = { onCloseWidget = function() return "closed" end }
local original, scheduled = popup.onCloseWidget, 0
package.loaded["ui/widget/dictquicklookup"] = popup
package.loaded["ui/uimanager"] = { unschedule = function() end, scheduleIn = function() scheduled = scheduled + 1 end }

local function hookWith(functions)
    popup.onCloseWidget, package.loaded["hayabiki/memory"] = original, nil
    package.loaded.ffi = { cdef = ffi.cdef, C = setmetatable(functions, { __index = function(_, name) error("undefined symbol: " .. name) end }) }
    require("hayabiki/memory").hook()
    package.loaded.ffi = ffi
    return popup:onCloseWidget()
end
local function done() return 1 end

check(hookWith({ mallopt = done }) == "closed" and scheduled == 0, "Android: mallopt without malloc_trim")
check(hookWith({}) == "closed" and scheduled == 0, "neither of them")
check(hookWith({ mallopt = done, malloc_trim = done }) == "closed" and scheduled == 1, "glibc: trimmed after a popup")
