PROJECT = "air8606_wifi_ble"
VERSION = "1.0.1"

sys = sys or require "sys"
log.info(PROJECT, VERSION)
local board = require "board"
local ui = require "demo_ui"
local wifi = require "wifi_mode"
local peripheral = require "ble_mode"
local modes = {wifi = wifi, ble = peripheral}
local owner, switching
local wanted, pending = "wifi", true

-- 触摸回调只记下最后一次选择。读写无线硬件的切换过程在同一个任务中串行执行。
local function select_mode(mode)
    if switching == mode then
        wanted, pending = mode, false
        return
    end
    if wanted == mode and pending then return end
    if not switching and not pending and owner == "ble" and mode == "ble" and peripheral.running() then return end
    wanted, pending = mode, true
    ui.status("准备切换", mode == "wifi" and "目标模式  Wi-Fi" or "目标模式  BLE")
    sys.publish("DEMO_SELECT_MODE")
end

local function switch_to(mode)
    if owner then
        ui.status("正在结束当前模式", owner == "wifi" and "等待 Wi-Fi 停止" or "等待 BLE 停播或断开")
        if not modes[owner].stop() then
            if not peripheral.release_for_reset() then
                ui.status("尚未确认停止", "可先在手机断开 BLE 后重试。若持续超时，请检查配套固件。")
                return
            end
            ui.status("正在恢复无线模组", "停止事件超时，复位 Air6205 后重新建立通信。")
            if not board.reset_radio() then
                ui.status("无线模组复位失败", "请检查 Air6205，点模式按钮重试。")
                return
            end
        end
        owner = nil
    end
    if wanted ~= mode then return end
    ui.status("等待 AirLink", "正在检查 Air6205 链路。")
    local ready, reason = board.ready()
    if not ready then
        ui.status("无线链路未就绪", reason .. "。点模式按钮重试。")
        return
    end
    if wanted ~= mode then return end
    owner = mode
    if mode == "wifi" then
        wifi.start(function() return wanted == "wifi" end)
    else
        peripheral.start(function() return wanted == "ble" end)
    end
end

sys.taskInit(function()
    local ok, err = board.init_screen()
    if not ok then log.error(PROJECT, err) return end
    ui.init(select_mode)
    ok, err = board.init_touch()
    if not ok then
        ui.status("触摸初始化失败", err or "请检查 GT911 与屏幕连接")
        return
    end
    while true do
        if not pending then sys.waitUntil("DEMO_SELECT_MODE") end
        if pending then
            switching, pending = wanted, false
            switch_to(switching)
            switching = nil
        end
    end
end)

sys.run()
