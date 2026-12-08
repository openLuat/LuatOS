-- Board profiles supply LCD, touch and optional product media wiring.
-- LCD and touch parameters are configured in config.lua; AirUI owns all drawing.
local M = {}
local is_pc, lcd_config, touch_bus, touch_device, font

function M.init_display(config)
    is_pc = rtos.bsp() == "PC"
    if not airui or not airui.init or not airui.font_load then
        return false, "需要匹配的 106/16MB 腾讯 IoT 固件（包含 AirUI/LVGL9 和 hzfont）"
    end

    lcd_config = config.lcd
    if not is_pc then
        if not lcd then
            return false, "固件缺少 lcd 核心库"
        end
        gpio.setup(lcd_config.backlight_pin, 0)
        if lcd_config.power_pin then gpio.setup(lcd_config.power_pin, 1) end
        sys.wait(20)

        -- Without an explicit pin the LCD binding defaults reset to GPIO0 (UART1 TX).
        if not lcd.init(lcd_config.driver, {
            port = lcd.RGB, pin_rst = lcd_config.reset_pin or 0xff, direction = 0,
            w = config.width, h = config.height, xoffset = 0, yoffset = 0,
            bpp = lcd_config.bpp,
            hbp = lcd_config.hbp, hspw = lcd_config.hspw, hfp = lcd_config.hfp,
            vbp = lcd_config.vbp, vspw = lcd_config.vspw, vfp = lcd_config.vfp,
            bus_speed = lcd_config.bus_speed, pclk = lcd.PCLK_FALLING,
        }) then
            return false, "AirLCD_1100 LCD 初始化失败"
        end
        -- 当前 SDK 的 custom 路径将 RST 拉低，需由 Lua 释放复位。
        sys.wait(20)
        if lcd_config.reset_pin then gpio.set(lcd_config.reset_pin, 1) end
        sys.wait(20)
        if not lcd.setupBuff(nil, true) then
            return false, "LCD 帧缓冲分配失败"
        end
        lcd.autoFlush(false)
    end

    local color_format = is_pc and airui.COLOR_FORMAT_ARGB8888 or airui.COLOR_FORMAT_RGB565
    if not airui.init(config.width, config.height, color_format) then
        return false, "AirUI 初始化失败"
    end

    -- Air8101 has the hzfont renderer but no built-in TTF. The full common
    -- font belongs in the ordinary filesystem, outside the small LuaDB.
    local font_path = config.font_path
    local common_font = false
    config.common_font_loaded = false
    for _, path in ipairs({config.common_font_path or "/wc_common.ttf", "/wc_common.ttf", "/fonts/wc_common.ttf"}) do
        local file = io.open(path, "rb")
        if file then
            file:close()
            font_path, common_font = path, true
            break
        end
    end
    font = airui.font_load({
        type = "hzfont", path = font_path, size = 20,
        cache_size = 1024, antialias = 1, global = false,
    })
    if not font then
        return false, "中文矢量字库加载失败，请检查 hzfont 支持及 " .. font_path
    end
    config.common_font_loaded = common_font
    log.info("wechat.font", "hzfont", font_path, "coverage", common_font and "common" or "fixed")
    if not common_font then
        log.warn("wechat.font", "常用中文字库未安装，请将字体资源写入 /wc_common.ttf")
    end

    log.info("wechat.board", is_pc and "PC SDL" or config.board_name or "EVB_Air8101 V3.0", "display ready")
    return true
end

function M.init_touch(config)
    if is_pc then return true end
    if not (i2c and i2c.createSoft and tp and tp.init and airui.device_bind_touch) then
        return false, "固件缺少 GT911 触摸支持"
    end
    local cfg = config.touch
    touch_bus = i2c.createSoft(cfg.scl_pin, cfg.sda_pin, cfg.delay_us)
    if not touch_bus then return false, "GT911 软件 I2C 初始化失败" end
    if cfg.reset_hold_ms then
        -- Hold RST low before the native driver releases it. INT low selects 0x5D.
        gpio.setup(cfg.reset_pin, 0)
        gpio.setup(cfg.interrupt_pin, 0)
        sys.wait(cfg.reset_hold_ms)
    end
    touch_device = tp.init("gt911", {
        port = touch_bus, pin_rst = cfg.reset_pin, pin_int = cfg.interrupt_pin,
        int_type = tp.FALLING, w = config.width, h = config.height,
        direction = cfg.direction, swap_xy = cfg.swap_xy,
    })
    if not touch_device then return false, "GT911 探测失败" end
    if not airui.device_bind_touch(touch_device) then return false, "GT911 绑定 AirUI 失败" end
    log.info("wechat.touch", "GT911 ready")
    return true
end

function M.init(config)
    local ok, err = M.init_display(config)
    if not ok then return false, err end
    return M.init_touch(config)
end

function M.configure_media(config)
    if not tc_iot or type(tc_iot.camera_source) ~= "function" or
        type(tc_iot.camera_face_mode) ~= "function" or type(tc_iot.audio_source) ~= "function" or
        type(tc_iot.audio_ring) ~= "function" then
        return false, "请烧录配套的 Air8608U 通话固件"
    end
    local camera = config.face_camera
    local rc = tc_iot.camera_source("usb_mjpeg", camera)
    if rc ~= 0 then return false, "摄像头配置失败 (" .. tostring(rc) .. ")" end
    rc = tc_iot.audio_source(config.audio.source, config.audio)
    if rc ~= 0 then return false, "音频配置失败 (" .. tostring(rc) .. ")" end
    return true
end

function M.backlight(enabled)
    if not is_pc and lcd_config then
        gpio.set(lcd_config.backlight_pin, enabled and 1 or 0)
        log.info("wechat.board", "backlight", "GPIO" .. lcd_config.backlight_pin, enabled and "on" or "off")
    end
end

return M
