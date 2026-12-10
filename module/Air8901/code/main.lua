PROJECT = "Air8901"
VERSION = "001.999.000"

sys = require "sys"

local display = require "st7305"
local touch = require "panel_touch"
local keys = require "reader_keys"
local ui = require "reader_ui"
local update = require "reader_fota"
local network = require "reader_network"
local service = require "reader_service"
local cloud = require "reader_cloud"
local storage = require "reader_storage"
local library = require "reader_library"
local power = require "reader_power"
local watchdog = require "reader_wdt"

-- The touch controller's Y runs opposite to the display's X axis.
local swap_xy = true
local flip_x = true
local flip_y = false
local touch_x_max, touch_y_max = 299, 399
local touch_edge_margin = 6
local state_key = "reflective_reader"
local touch_poll_ms, release_quiet_ms = 12, 24
local prefetch_poll_ms = 4
local save_quiet_ms = 1000
local vbat_poll_ms = 10000
-- Typical single-cell Li-ion curve with a 3.60 V cutoff for the percentage display.
local battery_curve = {
    { 3600, 0 }, { 3700, 20 }, { 3750, 40 }, { 3850, 60 }, { 3950, 80 }, { 4200, 100 },
}
local vbat_previous, vbat_last

local function read_vbat()
    local channel = adc and adc.CH_VBAT
    if not channel or not adc.open(channel) then return nil end
    local ok, millivolts = pcall(adc.get, channel)
    adc.close(channel)
    if ok and type(millivolts) == "number" and millivolts > 0 then return millivolts end
end

local function battery_percent(millivolts)
    local first = battery_curve[1]
    if millivolts <= first[1] then return first[2] end
    for index = 2, #battery_curve do
        local low, high = battery_curve[index - 1], battery_curve[index]
        if millivolts <= high[1] then
            local fraction = (millivolts - low[1]) / (high[1] - low[1])
            return math.floor(low[2] + fraction * (high[2] - low[2]) + 0.5)
        end
    end
    return battery_curve[#battery_curve][2]
end

local function sample_battery()
    local millivolts = read_vbat()
    if not millivolts then return end
    -- Use the median of the last three valid samples to reject a single voltage dip.
    local previous, last = vbat_previous or millivolts, vbat_last or millivolts
    local stable = math.max(math.min(previous, last), math.min(math.max(previous, last), millivolts))
    vbat_previous, vbat_last = last, millivolts
    local percent = battery_percent(stable)
    ui.set_battery(percent)
    return millivolts, percent
end

local function screen_axis(value, extent, pixels, flipped)
    if value < -touch_edge_margin or value > extent + touch_edge_margin then return nil end
    value = math.max(0, math.min(extent, value))
    local point = (value * (pixels - 1) + extent // 2) // extent
    return flipped and pixels - 1 - point or point
end

sys.taskInit(function()
    log.info("reader", "boot", VERSION)
    local pending_state, pending_since
    local function shutdown()
        sys.timerStop(shutdown)
        if update.installing() or ui.writing_files() or ui.has_pending_work() then
            sys.timerStart(shutdown, 250)
            return
        end
        if pending_state and not fskv.set(state_key, pending_state) then
            log.warn("reader.power", "shutdown deferred: could not save reading state")
            sys.timerStart(shutdown, 1000)
            return
        end
        pending_state = nil
        log.info("reader.power", "shutting down")
        pm.shutdown()
    end
    local normal_boot = power.init(function()
        ui.reset_idle_timer()
        sys.publish(touch.input_event)
    end, ui.is_interactive, function()
        ui.request_shutdown(shutdown)
        sys.publish(touch.input_event)
    end)
    local storage_ready = fskv and fskv.init()
    local saved = storage_ready and fskv.get(state_key)
    local fota_due_key = "reader_fota_due"
    local fota_due = storage_ready and fskv.get(fota_due_key) == true
    if watchdog.start(function(check_due)
        sys.taskInit(network.request, cloud.report_battery, read_vbat)
        if check_due then
            fota_due = true
            -- A wallpaper maintenance wake can go straight back to PSM+ and lose Lua RAM.
            if storage_ready then fskv.set(fota_due_key, true) end
            sys.publish(touch.input_event)
        end
    end) and not (type(saved) == "table" and saved.saver_style == "clock") then
        -- Let the VBUS debounce settle. A timer-only wake keeps the wallpaper in panel RAM.
        sys.wait(120)
        if power.on_battery() then
            network.set_page("saver")
            power.wait_in_psm()
        end
    end
    while not display.init() do
        sys.wait(1000)
    end
    storage.init()
    library.load()

    if io.fsstat then
        local ok, total, used, block_size = io.fsstat("/")
        if ok then
            log.info("reader.storage", "total bytes", total * block_size, "free bytes", (total - used) * block_size)
        end
    end

    network.request(function()
        ui.start(saved, function(state, immediate)
            if storage_ready then
                if immediate and fskv.set(state_key, state) then
                    pending_state = nil
                else
                    pending_state, pending_since = state, mcu.ticks()
                end
            end
        end)
        if normal_boot then
            sys.taskInit(function()
                local ok, access, err = pcall(service.guest_access)
                if ok and access then
                    log.info("reader.device_code", access.number)
                else
                    log.warn("reader.device_code", "获取设备码失败", ok and err or "平台请求异常")
                end
            end)
        end
    end)
    local initial_vbat, percent = sample_battery()
    log.info("reader.vbat", "mV", initial_vbat or "unavailable", "percent", percent or "unavailable")
    sys.timerLoopStart(sample_battery, vbat_poll_ms)

    local function start_touch()
        while not touch.init({ w = display.panel_w, h = display.panel_h }) do
            log.warn("reader", "touch unavailable, retrying")
            sys.wait(2000)
        end
    end
    start_touch()

    local first_x, first_y, last_x, last_y, last_sample, directory_drag
    while true do
        if fota_due and ui.is_interactive() then
            fota_due = false
            if storage_ready then fskv.del(fota_due_key) end
            update.start(ui.set_update)
        end
        local x, y
        if touch.should_read() or first_x then x, y = touch.read() end
        local now = mcu.ticks()
        if x and y then
            if swap_xy then x, y = y, x end
            x = screen_axis(x, touch_x_max, display.panel_w, flip_x)
            y = screen_axis(y, touch_y_max, display.panel_h, flip_y)
            if x and y then x, y = display.touch_coordinates(x, y) end
        end
        if x and y then
            if not first_x then
                first_x, first_y, directory_drag = x, y, nil
            else
                local moved, _, _, drag_mode = ui.gesture(first_x, first_y, x, y, directory_drag or 1)
                if moved then
                    first_x, first_y, directory_drag = x, y, drag_mode or 2
                    log.info("reader.directory", "drag_ms", mcu.ticks() - now)
                end
            end
            last_x, last_y, last_sample = x, y, now
        elseif first_x and now - last_sample >= release_quiet_ms then
            local view, draw_ms, spi_ms
            if not directory_drag then view, draw_ms, spi_ms = ui.gesture(first_x, first_y, last_x, last_y) end
            if view then
                local total_ms = mcu.ticks() - now
                log.info("reader.perf", view, "quiet_ms", now - last_sample,
                    "action_ms", math.max(0, total_ms - draw_ms - spi_ms), "draw_ms", draw_ms,
                    "spi_ms", spi_ms, "handle_ms", total_ms)
            end
            first_x = nil
        end
        local step = not ui.has_pending_page() and keys.take()
        if step then
            ui.turn_by_key(step)
            now = mcu.ticks()
        end
        local saver_ready = ui.update(now, first_x ~= nil or keys.pressed() or keys.pending(),
            power.on_battery() and not network.busy() and not update.installing())
        -- A power-key release or USB insertion may arrive while the wallpaper is being drawn.
        local key_wake = power.take_key_wake()
        if saver_ready and (key_wake or not power.on_battery()) then
            ui.wake_saver()
            saver_ready = false
        end
        if pending_state and not first_x and not ui.has_pending_work() and now - pending_since >= save_quiet_ms then
            local started = mcu.ticks()
            if fskv.set(state_key, pending_state) then
                pending_state = nil
                log.info("reader.perf", "progress_save_ms", mcu.ticks() - started)
            else
                pending_since = mcu.ticks()
                log.warn("reader", "could not store reading state")
            end
        end
        if saver_ready and power.on_battery() and not first_x and not touch.interrupt_pending()
            and not pending_state and not network.busy() and not update.installing() then
            local clock_saver = saver_ready == "clock"
            if storage.idle() and (not clock_saver or storage.suspend()) then
                sys.timerStop(sample_battery)
                if clock_saver then
                    touch.power_off()
                    power.wait_in_clock(ui.refresh_clock)
                    while not storage.resume() do sys.wait(1000) end
                    start_touch()
                    ui.wake_saver()
                    sample_battery()
                    sys.timerLoopStart(sample_battery, vbat_poll_ms)
                else
                    ui.close_fonts_for_shutdown()
                    touch.power_off()
                    storage.power_off()
                    power.wait_in_psm()
                    cloud.wait_idle()
                    rtos.reboot()
                    return
                end
            end
            sys.wait(50)
        elseif first_x then
            sys.wait(touch_poll_ms)
        else
            local prefetching = ui.prefetch()
            if ui.has_pending_work() then
                sys.wait(1)
            elseif prefetching then
                sys.wait(prefetch_poll_ms)
            else
                local tick = mcu.ticks()
                local timeout = ui.idle_wait_ms(tick)
                if saver_ready and power.on_battery() and network.busy() then timeout = 500 end
                if pending_state then
                    local save_in = math.max(1, save_quiet_ms - (tick - pending_since))
                    timeout = math.min(timeout or save_in, save_in)
                end
                if not keys.pending() then touch.wait_idle(timeout, touch_poll_ms) end
            end
        end
    end
end)

sys.run()
