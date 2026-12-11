-- Air8606W V010，Air1602 主控与 Air6205 共用一条 SPI2 AirLink。
local board = {}
local link_started, settled = false, false

function board.init_screen()
    if not require("exair153x_wdt").init({wdt_pin = 1, auto_feed_period_s = 180}) then
        log.error("board", "Air153D 看门狗初始化失败")
    end
    if not (display and airui and tp) then
        return false, "请使用含 display、airui、tp 的 Air1602 固件"
    end
    pwm.setup(3, 10000, 0)
    pwm.start(3)
    gpio.setup(12, 1) -- LCD、触摸和音频的共用电源
    sys.wait(100)
    gpio.setup(73, 1) -- 与触摸共用 I2C 的器件也要有电
    sys.wait(100)

    if not display.init("custom", {
        id = 0, interface = "rgb", w = 1024, h = 600, pin_rst = 15,
        pclk_hz = 50000000, hbp = 140, hspw = 20, hfp = 160,
        vbp = 20, vspw = 3, vfp = 12,
    }) then return false, "RGB 显示初始化失败" end
    if not airui.init(1024, 600) then return false, "AirUI 初始化失败" end
    airui.font_load({type = "hzfont", size = 20, cache_size = 1024, antialias = 1})
    return true
end

function board.init_touch()
    pwm.setup(3, 10000, 100)
    pwm.start(3)
    local driver = require "tp_gt911"
    local params = {
        port = 1, pin_rst = 72, pin_int = 51, w = 1024, h = 600,
        int_type = tp.FALLING, i2c_speed = i2c.SLOW,
        reset_hold_ms = 20, rst_external_pullup = true,
    }
    local device, err = driver.init(params)
    if device then return true end
    log.warn("touch", err)
    sys.wait(200)
    return driver.init(params)
end

-- GPIO43 经三极管驱动无线模组的复位脚，高电平复位、低电平释放。
function board.reset_radio()
    settled = false
    if not gpio.setup(43, 1) then return false end
    sys.wait(20)
    if not gpio.setup(43, 0) then return false end
    sys.wait(200)
    return true
end

function board.peer_version()
    return airlink.ready() and airlink.sver() or 0
end

function board.ready()
    if not (airlink and wlan and netdrv and socket and netdrv.WHALE) then
        return false, "请使用支持 AirLink、WLAN 和 WHALE 网卡的 Air1602 固件"
    end
    if not link_started then
        gpio.setup(4, 1) -- 复位期间 SPI2 片选保持高电平
        if not board.reset_radio() then return false, "Air6205 复位失败" end
        airlink.config(airlink.CONF_SPI_ID, 2)
        airlink.config(airlink.CONF_SPI_CS, 4)
        airlink.config(airlink.CONF_SPI_RDY, 42)
        airlink.config(airlink.CONF_SPI_SPEED, 4000000)
        airlink.init()
        if not netdrv.setup(socket.LWIP_STA, netdrv.WHALE) then
            return false, "Wi-Fi 网卡初始化失败"
        end
        airlink.start(airlink.MODE_SPI_MASTER)
        link_started = true
    end
    if settled and airlink.ready() then return true end
    settled = false
    -- V1032 的 ready() 只反映最近 2 秒的通信，复位后不能立即使用旧值。
    -- 优先等从机上报版本。旧固件若只有链路心跳，仍允许尝试 WLAN。
    for i = 1, 60 do
        sys.wait(200)
        if i >= 11 and airlink.ready() then
            local version = board.peer_version()
            if version > 0 or i == 60 then
                settled = true
                log.info("air6205", "AirLink sver", version)
                return true
            end
        end
    end
    return false, "AirLink 未就绪，请检查 Air6205 装配和配套固件"
end

return board
