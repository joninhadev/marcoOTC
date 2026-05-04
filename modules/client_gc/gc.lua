-- Garbage Collector Manager
-- Manages Lua memory by running incremental and full GC cycles periodically
-- Reduces memory spikes and improves client performance

local gcEvent = nil
local fullGcEvent = nil

-- Configuration
local GC_INTERVAL = 30 * 1000        -- incremental GC every 30 seconds
local FULL_GC_INTERVAL = 5 * 60 * 1000 -- full GC every 5 minutes
local GC_STEP_SIZE = 100              -- incremental step size (KB)
local MEMORY_THRESHOLD = 50 * 1024    -- force full GC if memory exceeds 50MB

local function getMemoryUsage()
    return collectgarbage("count") -- returns KB
end

local function runIncrementalGC()
    local before = getMemoryUsage()

    -- run incremental step
    collectgarbage("step", GC_STEP_SIZE)

    local after = getMemoryUsage()
    local freed = before - after

    -- if memory is above threshold, force a full collection
    if after > MEMORY_THRESHOLD then
        collectgarbage("collect")
        local afterFull = getMemoryUsage()
        freed = before - afterFull
        g_logger.debug(string.format("[GC] Full collect triggered (threshold). Memory: %.1fMB -> %.1fMB (freed %.1fKB)",
            before / 1024, afterFull / 1024, freed))
    end

    scheduleIncrementalGC()
end

local function runFullGC()
    local before = getMemoryUsage()

    collectgarbage("collect")
    collectgarbage("collect") -- second pass catches weak references

    local after = getMemoryUsage()
    local freed = before - after

    g_logger.debug(string.format("[GC] Full cycle. Memory: %.1fMB -> %.1fMB (freed %.1fKB)",
        before / 1024, after / 1024, freed))

    scheduleFullGC()
end

function scheduleIncrementalGC()
    gcEvent = scheduleEvent(runIncrementalGC, GC_INTERVAL)
end

function scheduleFullGC()
    fullGcEvent = scheduleEvent(runFullGC, FULL_GC_INTERVAL)
end

function init()
    -- configure Lua GC for incremental mode
    -- setpause: controls how long GC waits before starting a new cycle (200 = wait until memory doubles)
    -- setstepmul: controls speed of GC relative to allocation (200 = GC runs at 2x allocation speed)
    collectgarbage("setpause", 110)
    collectgarbage("setstepmul", 200)

    -- initial cleanup
    collectgarbage("collect")

    local memoryMB = getMemoryUsage() / 1024
    g_logger.info(string.format("[GC] Garbage Collector initialized. Current memory: %.1fMB", memoryMB))

    -- schedule periodic collections
    scheduleIncrementalGC()
    scheduleFullGC()
end

function terminate()
    if gcEvent then
        removeEvent(gcEvent)
        gcEvent = nil
    end

    if fullGcEvent then
        removeEvent(fullGcEvent)
        fullGcEvent = nil
    end

    -- final cleanup
    collectgarbage("collect")
    g_logger.info("[GC] Garbage Collector terminated.")
end
