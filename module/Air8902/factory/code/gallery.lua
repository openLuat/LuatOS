local gallery_fota = require("gallery_fota")
local gallery_cloud = require("gallery_cloud")
local epd_color = require("exepd_ist7601")

local TAG = "gallery"
local NATIVE_WIDTH, NATIVE_HEIGHT = 720, 480
local FRAME_BYTES = NATIVE_WIDTH * NATIVE_HEIGHT // 2
local FAST_FRAME_BYTES = 2 * FRAME_BYTES
local DEFAULT_PICTURE = "/luadb/default_badge.bin"
local DOWNLOAD_PICTURE = "/ram/gallery_picture.bin"
local DISPLAYED_KEY = "gallery_has_image"
local PANEL_POWER = 22
local PANEL_SIGNALS = {8, 9, 10, 11, 2, 1}
local WATCHDOG_PIN = 24
local MAINTENANCE_TIMER = 2 -- 780EHM 的 0、1 号定时器最长只能设 2.5 小时。
local MAINTENANCE_INTERVAL_MS = 24 * 60 * 60 * 1000
local PSM_ENTRY_TIMEOUT_MS = 80000
local PLATFORM_HOST = "https://api.luatos.com"
local PLATFORM_API = PLATFORM_HOST .. "/iot/eink/open_api"
local POWER_EVENT = "AIR8902_GALLERY_POWER_EVENT"
local SHORT_PRESS_LIMIT_MS = 3000
local WAKE_DEEP_TIMER = 1
local WAKE_POWERKEY = 5
local BOOT_FROM_SLEEP = 4

local function feed_watchdog()
    -- 用 Air153D 的反相喂狗波形，由业务定时器控制单次发送。
    gpio.set(WATCHDOG_PIN, 1)
    sys.wait(2000)
    gpio.set(WATCHDOG_PIN, 0)
    sys.wait(250)
    gpio.set(WATCHDOG_PIN, 1)
    sys.wait(200)
    gpio.set(WATCHDOG_PIN, 0)
end

local function cut_panel_power()
    -- SPI 关闭后仍需释放信号脚，避免屏幕断电后经 IO 反灌。
    for _, pin in ipairs(PANEL_SIGNALS) do gpio.setup(pin, nil) end
    gpio.set(PANEL_POWER, 0)
end

local function draw(bin)
    local device, panel
    local started = mcu.ticks()
    gpio.set(PANEL_POWER, 1)
    sys.wait(30)
    local ok, err = pcall(function()
        device = assert(spi.deviceSetup(0, 8, 0, 0, 8, 20000000, spi.MSB, 1, 0))
        panel = assert(epd.open(epd.MODEL_JD7601, {
            port = "device", pin_dc = 10, pin_rst = 2, pin_busy = 1,
        }, device))
        assert(panel:init())
        local info = panel:info()
        assert(info.width == NATIVE_WIDTH and info.height == NATIVE_HEIGHT and info.stride == 360)
        assert(panel:drawIndex4(0, 0, NATIVE_WIDTH, NATIVE_HEIGHT, bin))
        assert(panel:refresh(epd.FULL).wait())
        local asleep, sleep_err = panel:sleep(epd.SLEEP_DEEP)
        if not asleep then log.warn(TAG, "panel sleep", sleep_err) end
    end)
    if panel then panel:close() end
    if device then device:close() end
    cut_panel_power()
    if not ok then log.error(TAG, "display", err) end
    return ok, (mcu.ticks() - started) * 1000 // mcu.hz()
end

local function read_single_picture(path)
    local file, err = io.open(path, "rb")
    if not file then
        log.warn(TAG, "open picture", path, err)
        return
    end
    local frame = file:read(FRAME_BYTES + 1)
    file:close()
    if not frame or #frame ~= FRAME_BYTES then
        log.warn(TAG, "invalid single-phase picture", path, frame and #frame)
        return
    end
    return frame
end

local function device_id()
    local id = hmeta and hmeta.devid and hmeta.devid()
    if type(id) == "string" and id ~= "" then return id end
end

local function wait_for_4g(seconds)
    for _ = 1, seconds do
        if socket.adapter(socket.LWIP_GP) then return true end
        sys.wait(1000)
    end
    return socket.adapter(socket.LWIP_GP)
end

local function post_platform(path, fields)
    local status, _, body = http.request("POST", PLATFORM_API .. path, {
        ["Content-Type"] = "application/json",
    }, json.encode(fields), {adapter = socket.LWIP_GP, timeout = 10000}).wait()
    if status ~= 200 or type(body) ~= "string" then return nil, status end

    local result = json.decode(body)
    if type(result) == "table" and result.code == 0 and type(result.value) == "table" then
        return result.value, status
    end
    return nil, status
end

local function request_device_code()
    local imei = device_id()
    if not imei or not wait_for_4g(10) then return end

    local value = post_platform("/generate", {prod = "K8902", imei = imei})
    local code = value and value.code
    if (type(code) == "string" and code ~= "") or type(code) == "number" then
        log.info("gallery.device_code", code)
    end
end

local function fetch_picture()
    local id = device_id()
    if not id then return end
    if not wait_for_4g(30) then
        log.warn(TAG, "gallery network timeout")
        return
    end

    local value, list_status = post_platform("/list", {code = id, type = "badge", page = 1, size = 3})
    if not value then
        log.warn(TAG, "gallery list failed", list_status)
        return
    end
    -- 平台把用户选中的当前图片放在第一条。
    local record = type(value.records) == "table" and value.records[1]
    if record == nil then return end
    local uri = type(record) == "table" and record.uri
    if type(uri) ~= "string" or not uri:match("^/[^/]") or uri:find("[%c%s\\]") then
        log.warn(TAG, "invalid current picture uri")
        return
    end

    local code
    for attempt = 1, 2 do
        code = http.request("GET", PLATFORM_HOST .. uri, nil, nil, {
            adapter = socket.LWIP_GP, timeout = 15000, dst = DOWNLOAD_PICTURE,
        }).wait()
        log.info(TAG, "powerkey_refresh", code)
        if code ~= -4 and code ~= -8 then break end
        if attempt == 1 then sys.wait(500) end
    end
    if code ~= 200 then return end

    local size = io.fileSize(DOWNLOAD_PICTURE)
    if size == FRAME_BYTES or size == FAST_FRAME_BYTES then
        return size
    end
    log.warn(TAG, "invalid image size", size)
end

sys.taskInit(function()
    local reason, boot_mode, reset_reason, wake_pins = pm.lastReson()
    log.info(TAG, "boot", PROJECT, VERSION, reason, boot_mode, reset_reason, wake_pins)
    assert(epd and epd.MODEL_JD7601, "需要 Air780EHM V2058 114")
    gpio.setup(PANEL_POWER, 0)
    cut_panel_power()
    gpio.setup(WATCHDOG_PIN, 0)

    local normal_boot = boot_mode ~= BOOT_FROM_SLEEP
    local powerkey_wake = not normal_boot and reason == WAKE_POWERKEY
    local maintenance_wake = not normal_boot and reason == WAKE_DEEP_TIMER
        and pm.dtimerWkId() == MAINTENANCE_TIMER
    local key = gpio.PWR_KEY
    local vbus = gpio.WAKEUP1
    local pressed_at, refresh_requested
    local pending_key_reports = 0
    local accept_short = powerkey_wake
    local ignore_boot_hold = false
    local last_maintenance_tick

    local function usb_connected()
        return gpio.get(vbus) == 1
    end

    local function log_vbus()
        log.info(TAG, "VBUS", usb_connected() and "connected" or "disconnected")
    end

    local function read_powerkey()
        if gpio.get(key) == 0 then
            if pressed_at then return end
            pressed_at = mcu.ticks()
        else
            if not pressed_at then return end
            local held_ms = ((mcu.ticks() - pressed_at) & 0xFFFFFFFF) * 1000 // mcu.hz()
            pressed_at = nil
            if ignore_boot_hold then
                ignore_boot_hold = false
            else
                pending_key_reports = pending_key_reports + 1
                if accept_short and held_ms < SHORT_PRESS_LIMIT_MS then
                    refresh_requested = true
                end
            end
        end
        return true
    end

    gpio.debounce(key, 40, 1)
    gpio.setup(key, function()
        if read_powerkey() then sys.publish(POWER_EVENT) end
    end, gpio.PULLUP, gpio.BOTH)
    if gpio.get(key) == 0 then
        -- PSM+ 唤醒由这次按下触发，启动 tick 从零计。真正开机的初始长按只用于开机。
        pressed_at = powerkey_wake and 0 or mcu.ticks()
        ignore_boot_hold = normal_boot
    elseif powerkey_wake then
        refresh_requested = true
        pending_key_reports = 1
    end

    -- 模组内部的 VBUS 接到 WAKEUP1，休眠期间由插线的上升沿唤醒。
    gpio.debounce(vbus, 100, 1)
    gpio.setup(vbus, function()
        log_vbus()
        sys.publish(POWER_EVENT)
    end, gpio.PULLDOWN, gpio.BOTH)
    log_vbus()

    local function wait_for_release()
        while pressed_at do
            if not sys.waitUntil(POWER_EVENT, 100) then read_powerkey() end
        end
    end

    local function maintenance_remaining()
        local active, remaining = pm.dtimerCheck(MAINTENANCE_TIMER)
        if active and remaining > 0 then return remaining, true end
        if not last_maintenance_tick then return 0, false end
        -- 休眠定时器失效时，当前运行周期用系统 tick 计时并保持常规模式。
        local elapsed = math.floor(((mcu.ticks() - last_maintenance_tick) & 0xFFFFFFFF) * (1000 / mcu.hz()))
        return math.max(0, MAINTENANCE_INTERVAL_MS - elapsed), false
    end

    local function run_maintenance(already_reported)
        pm.power(pm.WORK_MODE, 0)
        last_maintenance_tick = mcu.ticks()
        if not pm.dtimerStart(MAINTENANCE_TIMER, MAINTENANCE_INTERVAL_MS) then
            log.warn(TAG, "maintenance wake timer unavailable")
        end
        feed_watchdog()
        log.info(TAG, "watchdog feed pulse sent, check OTA")
        mobile.flymode(0, false)

        local reported = already_reported
        local function report_battery()
            if reported then return end
            reported = true
            -- 到期维护可同时满足一个已排队的按键上报。
            if pending_key_reports > 0 then pending_key_reports = pending_key_reports - 1 end
            gallery_cloud.report_battery()
        end

        local ota_result = gallery_fota.check_once(report_battery)
        if ota_result ~= "rebooting" then report_battery() end
        return ota_result
    end

    if powerkey_wake then wait_for_release() end
    if normal_boot or maintenance_wake or maintenance_remaining() == 0 then
        if run_maintenance() == "rebooting" then return end
    elseif usb_connected() then
        -- 进入 PSM+ 前显式打开过飞行模式，唤醒后需要恢复。
        mobile.flymode(0, false)
    end

    local display_state = fskv.get(DISPLAYED_KEY)

    local function remember_picture(state)
        if display_state == state then return end
        display_state = state
        if not fskv.set(DISPLAYED_KEY, state) then
            log.warn(TAG, "save display state failed")
        end
    end

    local function refresh_from_gallery()
        mobile.flymode(0, false)
        local size = fetch_picture()
        local fast = size == FAST_FRAME_BYTES
        local frame, ok, ms
        if size then
            if fast then
                local started = mcu.ticks()
                log.info(TAG, "displaying fast picture", size)
                local err
                ok, err = epd_color.showFile(DOWNLOAD_PICTURE, "fast")
                ms = ((mcu.ticks() - started) & 0xFFFFFFFF) * 1000 // mcu.hz()
                if not ok then log.error(TAG, "fast display", err) end
            else
                frame = read_single_picture(DOWNLOAD_PICTURE)
            end
        end
        os.remove(DOWNLOAD_PICTURE)
        if frame then ok, ms = draw(frame) end
        if ok then
            remember_picture(true)
            log.info(TAG, fast and "displayed fast picture" or "displayed", ms)
        end
    end

    if powerkey_wake then
        accept_short = false
        if refresh_requested then
            refresh_requested = false
            refresh_from_gallery()
        end
    end
    if not display_state and (normal_boot or powerkey_wake) then
        local frame = read_single_picture(DEFAULT_PICTURE)
        if frame then
            local ok, ms = draw(frame)
            if ok then
                remember_picture("default")
                log.info(TAG, "displayed default picture", ms)
            end
        end
    end
    if normal_boot then request_device_code() end

    local function report_for_key()
        if pending_key_reports == 0 or maintenance_remaining() == 0 then return end
        if not socket.adapter(socket.LWIP_GP) then mobile.flymode(0, false) end
        local ready = wait_for_4g(10)
        if maintenance_remaining() == 0 then return end
        pending_key_reports = pending_key_reports - 1
        if not ready then
            log.warn(TAG, "powerkey battery report: 4G not ready")
            return
        end
        log.info(TAG, "powerkey press, report battery")
        gallery_cloud.report_battery()
        return true
    end

    local powerkey_reported = false
    while true do
        accept_short = true
        wait_for_release()
        local remaining, wake_timer_active = maintenance_remaining()
        -- 若上报期间维护恰好到期，本轮维护沿用刚才的上报。
        local already_reported = powerkey_reported
        powerkey_reported = false
        if remaining == 0 then
            accept_short = false
            if run_maintenance(already_reported) == "rebooting" then return end
        elseif refresh_requested or pending_key_reports > 0 then
            accept_short = false
            if refresh_requested then
                refresh_requested = false
                refresh_from_gallery()
            end
            powerkey_reported = report_for_key()
        else
            local sleep_requested = not usb_connected()
                and wake_timer_active and remaining > PSM_ENTRY_TIMEOUT_MS
            if sleep_requested then
                mobile.flymode(0, true)
                sleep_requested = not usb_connected()
                if sleep_requested then
                    log.info(TAG, "enter PSM+")
                    pm.power(pm.WORK_MODE, 3)
                else
                    mobile.flymode(0, false)
                end
            end
            -- USB 在线时也按剩余时间唤醒业务任务。临近到期时在常规模式下完成喂狗。
            local timeout = sleep_requested and PSM_ENTRY_TIMEOUT_MS or remaining
            if not sys.waitUntil(POWER_EVENT, timeout) and sleep_requested then
                log.warn(TAG, "PSM+ entry timeout, reboot")
                rtos.reboot()
                return
            end
            if sleep_requested then
                pm.power(pm.WORK_MODE, 0)
                if usb_connected() then mobile.flymode(0, false) end
            end
        end
    end
end)
