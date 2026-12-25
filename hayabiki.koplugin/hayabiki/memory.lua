--- Gives the memory of closed dictionary popups back to the system.
-- glibc keeps the fonts and pages MuPDF frees, about 20 MB more after each lookup on a Kindle.

local DictQuickLookup = require("ui/widget/dictquicklookup")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")

pcall(ffi.cdef, "int mallopt(int param, int value);")
pcall(ffi.cdef, "int malloc_trim(size_t pad);")

local M_TRIM_THRESHOLD = -1
local M_MMAP_THRESHOLD = -3

local Memory = {}

local function trim()
    collectgarbage()
    collectgarbage()
    ffi.C.malloc_trim(0)
end

function Memory.hook()
    if Memory.hooked then return end
    Memory.hooked = true
    -- Not on Android (which has mallopt alone), macOS or musl. Large buffers get their own mapping, which goes away when freed.
    local available = pcall(function()
        local _ = ffi.C.malloc_trim
        ffi.C.mallopt(M_MMAP_THRESHOLD, 256 * 1024)
        ffi.C.mallopt(M_TRIM_THRESHOLD, 1024 * 1024)
    end)
    if not available then return end
    local onCloseWidget = DictQuickLookup.onCloseWidget
    DictQuickLookup.onCloseWidget = function(self, ...)
        if not DictQuickLookup._malloctrim_orig then -- malloctrim.koplugin does the same
            UIManager:unschedule(trim)
            UIManager:scheduleIn(0.5, trim)
        end
        return onCloseWidget(self, ...)
    end
end

return Memory
