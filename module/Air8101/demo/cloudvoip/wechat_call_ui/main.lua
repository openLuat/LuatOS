-- Real AirLCD_1100/GT911 + Tencent IoT call entry; packaged as main.lua.
PROJECT = "Air8101WechatCallLCD"
VERSION = "001.001.048"
sys = require("sys")
local config = require("config")
config.animations = false
local board = require("board")
local ui = require("call_ui")
local service = require("tc_call_service")

sys.taskInit(function()
    log.info("wechat.device", "app_version", VERSION)
    local ok, err = board.init_display(config)
    if not ok then log.error("wechat.startup", err); return end
    ui.init(config)
    sys.wait(80)
    board.backlight(true)
    local probe_ok, touch_ready, touch_error = pcall(board.init_touch, config)
    if not probe_ok or not touch_ready then
        log.warn("wechat.touch", touch_error or touch_ready)
        ui.show_touch_warning()
    end
    if config.face_camera then
        local ready, reason = board.configure_media(config)
        if not ready then
            ui.set_camera_status("固件不匹配")
            ui.set_status(reason)
            log.error("wechat.board", reason)
            return
        end
    end
    local started, reason
    if config.provisioning_mode == "air8608" then
        started, reason = require("provisioning").start(config, ui, service)
    else
        started, reason = service.start(config, ui)
    end
    log.info("wechat.device", "UI ready", config.width, config.height, started, reason or "")
end)
sys.run()
