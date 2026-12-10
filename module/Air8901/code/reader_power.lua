local power = {}
local watchdog = require "reader_wdt"
local network = require "reader_network"
local update = require "reader_fota"
local read_vbus, stable_level
local wake_event = "READER_SAVER_WAKE"
local key_wake = false
local debounce_ms = 40
local long_press_ms = 3000
local entry_timeout_ms = 80000

function power.on_battery()
    return stable_level == 0 and read_vbus() == 0
end

function power.take_key_wake()
    local pending = key_wake
    key_wake = false
    return pending
end

local function stay_in_saver()
    return power.on_battery() and not key_wake
end

function power.init(on_change, can_prompt, on_long_press)
    local reason, last_mode, reset, pads = pm.lastReson()
    if last_mode == 4 then
        pm.power(pm.WORK_MODE, 1)
    else
        -- Keep USB available during startup without delaying the reader UI.
        pm.power(pm.WORK_MODE, 0)
        sys.timerStart(pm.power, 10000, pm.WORK_MODE, 1)
    end
    log.info("reader.power", "boot reason", reason, last_mode, reset, pads)
    -- EC718 reports PWRKEY as wake source 5 or wake-pad IRQ bit 8 after hibernation.
    key_wake = last_mode == 4 and (reason == 5 or ((pads or 0) & 0x100) ~= 0)
    if key_wake then log.info("reader.power", "PSM+ wake by power key") end

    local pressed_at, allow_long, long_handled
    local key = gpio.PWR_KEY
    local function long_press()
        if pressed_at and not long_handled and gpio.get(key) == 0 then
            long_handled = true
            log.info("reader.power", "power key held", long_press_ms, "ms")
            on_long_press()
        end
    end
    local function begin_press(allow_prompt)
        if pressed_at then return end
        pressed_at, allow_long, long_handled = mcu.ticks(), allow_prompt, false
        if allow_long then
            on_change() -- Restart the idle interval so the dialog can open before screen saver entry.
            sys.timerStart(long_press, long_press_ms)
        end
    end
    gpio.debounce(key, debounce_ms, 1)
    gpio.setup(key, function()
        if gpio.get(key) == 0 then
            begin_press(can_prompt())
        elseif pressed_at then
            sys.timerStop(long_press)
            local held_ms = ((mcu.ticks() - pressed_at) & 0xFFFFFFFF) * 1000 // mcu.hz()
            pressed_at = nil
            if long_handled then return end
            if allow_long and held_ms >= long_press_ms then
                -- The release callback can run before an overdue Lua timer.
                log.info("reader.power", "power key long press", held_ms, "ms")
                on_long_press()
            elseif held_ms >= debounce_ms then
                -- Keep a short press even if it arrives during a screen draw or power transition.
                key_wake = true
                log.info("reader.power", "power key short press", held_ms, "ms")
                sys.publish(wake_event)
                on_change()
            end
        end
    end, gpio.PULLUP, gpio.BOTH)
    -- A press that wakes PSM+ may already be low when Lua starts.
    if key_wake and gpio.get(key) == 0 then begin_press(false) end
    local function sample()
        local level = read_vbus()
        if stable_level ~= level then
            stable_level = level
            log.info("reader.power", "VBUS", level)
            sys.publish(wake_event)
            on_change()
        end
    end
    local function changed()
        sys.timerStop(sample)
        sys.timerStart(sample, 100)
    end
    -- Unplug starts the idle interval; insertion also wakes the reader.
    read_vbus = gpio.setup(gpio.WAKEUP1, changed, 0, gpio.BOTH)
    if read_vbus then changed() else log.error("reader.power", "VBUS interrupt unavailable") end
    return last_mode ~= 4 -- Air8902 uses the same distinction between normal boot and PSM+ wake.
end

-- The LCD retains the wallpaper in LPM at 1 Hz. TP and onboard Flash are off.
function power.wait_in_psm()
    while stay_in_saver() do
        if gpio.get(gpio.PWR_KEY) ~= 0 and not network.busy()
            and not update.installing() and watchdog.can_sleep(entry_timeout_ms) then
            log.info("reader.power", "LCD LPM 1 Hz, TP and Flash off, requesting PSM+")
            if pm.power(pm.WORK_MODE, 3) then
                -- A real PSM+ wake restarts Lua. A key or USB can also arrive during entry.
                if stay_in_saver() and not sys.waitUntil(wake_event, entry_timeout_ms) then
                    log.warn("reader.power", "Lua still running 80 s after PSM+ request")
                end
                pm.power(pm.WORK_MODE, 1)
            else
                log.warn("reader.power", "PSM+ request rejected")
            end
        end
        if stay_in_saver() then sys.waitUntil(wake_event, 1000) end
    end
end

-- A clock tick redraws in this task; a user wake returns to the saved page.
function power.wait_in_clock(refresh)
    log.info("reader.power", "clock standby, Mode 1 between minutes, TP and Flash off")
    while stay_in_saver() do
        local delay = refresh()
        if not stay_in_saver() then return end
        if pm.power(pm.WORK_MODE, 1) then
            if stay_in_saver() then sys.waitUntil(wake_event, delay) end
        else
            log.warn("reader.power", "Mode 1 request rejected")
            if stay_in_saver() then sys.waitUntil(wake_event, math.min(delay, 1000)) end
        end
    end
end

return power
