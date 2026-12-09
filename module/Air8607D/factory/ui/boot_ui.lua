-- Air8607D 桌面启动流程：点屏 → 开机画面 → 挂载 TF → 起桌面。
local config = require "air8607d_config"
local sd = require "air8607d_sd"
require "lcd_common"
local M = {}

local function logo_show()
    for _, path in ipairs({"/luadb/logo.png", "/logo.png"}) do
        if io.exists(path) then
            return airui.image({
                x = (screen_w - 128) // 2, y = (screen_h - 128) // 2,
                w = 128, h = 128, src = path,
            })
        end
    end
end

local function init_touch()
    if is_pc then return true end
    if tp_drv.init() then return true end
    sys.wait(200)
    if tp_drv.init() then return true end
    log.error("boot_ui", "触摸初始化失败", config.hw.tp.model)
    return false
end

local function load_builtin_pages()
    require "settings_config_app"
    require "settings_about_app"
    require "settings_time_app"
    require "settings_storage_app"
    require "settings_memory_app"
    require "settings_win"
    require "file_manager_win"
    require "ui_theme_themes"
    require("ui_theme").restore()
end

local function boot_user()
    if not lcd_drv.hw_init() then return end
    if not lcd_drv.airui_init() then return end
    local logo = logo_show()
    local settings_display = require "settings_display_app"
    settings_display.restore_brightness()
    sys.wait(100)
    if not lcd_drv.backlight_on() then log.error("boot_ui", "开机背光启动失败") end
    init_touch()

    if not is_pc then
        local ok, err = sd.mount(config.storage.sd_card)
        if not ok then log.warn("boot_ui", err) end
    end
    -- exapp 加载时扫描已挂载的 /sd/app_store/ 和 /app_store/。
    exwin = require "exwin"
    exapp = require "exapp"
    lcd_drv.airui_core_init()

    require "status_provider_app"
    require "settings_auto_app"
    sys.taskInit(settings_display.restore_volume)

    load_builtin_pages()
    require "idle_win"
    require "air8607d_test_win"
    require "video_win"
    sys.publish("OPEN_IDLE_WIN")
    if logo then logo:destroy() end
end

function M.start_user()
    sys.taskInit(boot_user)
end

return M
