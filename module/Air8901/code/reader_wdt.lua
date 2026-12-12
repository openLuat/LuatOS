local watchdog = {}
local pin, timer_id = 24, 2 -- GPIO24 drives Q202. Long PSM+ timers use IDs >= 2.
local period_ms = 24 * 60 * 60 * 1000
local guard_ms, pulse_ms, hold_ms = 2000, 250, 200
local armed = false

-- Air153D sees the inverse of GPIO24. End with Q202 off to save power.
local function send_feed()
    gpio.set(pin, 1)
    sys.wait(guard_ms)
    gpio.set(pin, 0)
    sys.wait(pulse_ms)
    gpio.set(pin, 1)
    sys.wait(hold_ms)
    gpio.set(pin, 0)
    log.info("reader.wdt", "Air153D feed pulse sent")
end

function watchdog.start(on_maintenance)
    local reason, boot_mode = pm.lastReson()
    local timer_wake = boot_mode == 4 and reason == 1 and pm.dtimerWkId() == timer_id
    local check_due = boot_mode ~= 4 or timer_wake
    local report_due = boot_mode ~= 4 -- A normal boot also reports if a timer survived reset.
    gpio.setup(pin, 0)
    local active, remaining = pm.dtimerCheck(timer_id)
    -- A USB wake may restart Lua before the deadline. Keep the remaining interval.
    armed = active and type(remaining) == "number" and remaining > 0 and remaining <= period_ms
    if timer_wake or not armed then remaining, armed = 0, false end
    sys.taskInit(function()
        while true do
            if remaining <= 0 then
                armed = false
                send_feed()
                report_due = true
                remaining = period_ms - guard_ms - pulse_ms - hold_ms
            end
            if not armed then
                armed = pm.dtimerStart(timer_id, remaining)
                if not armed then log.warn("reader.wdt", "wake timer unavailable, staying awake") end
            end
            if report_due then
                report_due = false
                on_maintenance(check_due)
                check_due = false
            end
            -- Awake: Lua handles the deadline. In PSM+ the hardware timer restarts Lua.
            local delay = armed and remaining or math.min(remaining, 60000)
            sys.wait(delay)
            remaining = remaining - delay
            if remaining <= 0 then check_due = true end
        end
    end)
    return timer_wake
end

function watchdog.can_sleep(entry_ms)
    if not armed then return false end
    local active, remaining = pm.dtimerCheck(timer_id)
    return active and type(remaining) == "number" and remaining > entry_ms and remaining <= period_ms
end

return watchdog
