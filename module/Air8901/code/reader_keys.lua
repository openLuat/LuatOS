-- Air8901 TP2: KEY+ on pin 3 (WAKEUP0), KEY- on pin 4 (GPIO22).
local keys = {}
local active = false
local held, pending, releases = {}, {}, {}
local debounce_ms, short_ms = 40, 3000

function keys.set_active(enabled)
    if enabled == active then return end
    for _, finish in pairs(releases) do sys.timerStop(finish) end
    active, held, pending, releases = enabled, {}, {}, {}
    local function configure(pin, step, idle_pin)
        if not enabled then
            gpio.close(pin)
            -- Plain input removes the WAKEUP0 interrupt before entering a screen saver.
            gpio.setup(idle_pin or pin, nil, gpio.PULLUP)
            return
        end
        local released_at
        local function finish()
            if not active or not held[pin] or not released_at or gpio.get(pin) == 0 then return end
            local elapsed = ((released_at - held[pin]) & 0xffffffff) * 1000 // mcu.hz()
            held[pin], released_at = nil, nil
            if elapsed >= debounce_ms and elapsed < short_ms then
                pending[#pending + 1] = step
                sys.publish("READER_INPUT")
            end
        end
        releases[pin] = finish
        gpio.setup(pin, function()
            if releases[pin] ~= finish then return end
            if gpio.get(pin) == 0 then
                sys.timerStop(finish)
                released_at = nil
                if not held[pin] then
                    held[pin] = mcu.ticks()
                    sys.publish("READER_INPUT")
                end
            elseif held[pin] and not released_at then
                released_at = mcu.ticks()
                sys.timerStart(finish, debounce_ms)
            end
        end, gpio.PULLUP, gpio.BOTH)
    end
    configure(gpio.WAKEUP0, 1)
    configure(gpio.WAKEUP5, -1, 22)
end

function keys.pressed()
    for _, start in pairs(held) do
        if ((mcu.ticks() - start) & 0xffffffff) * 1000 // mcu.hz() < short_ms then return true end
    end
    return false
end

function keys.pending()
    return #pending > 0
end

function keys.take()
    if #pending > 0 then return table.remove(pending, 1) end
end

return keys
