local M = {}
M.CAL_KEY = "air8607d_tp_cal"
local device, bound, listener

function M.on_touch(callback)
    listener = callback
end

function M.init(config)
    if bound then return device end
    local params = config.params
    if not device then
        local bus = "I2C" .. params.port
        local gt911 = config.model == "gt911"
        local setup = i2c.setup(params.port, i2c.SLOW, true)
        if setup ~= 1 then
            log.error("touch", "TP_I2C_SETUP_FAIL", bus, setup)
            return nil
        end
        if gt911 then
            -- GPIO72 复用 LCD_B0，点屏后显式切回 GPIO 并保持复位。
            -- INT 先稳定在低电平，随后底层释放 RESET，选择 7 位地址 0x5D。
            if not gpio.setup(params.pin_rst, 0) then
                log.error("touch", "GT911_GPIO_FAIL", "RST", params.pin_rst)
                return nil
            end
            if not gpio.setup(params.pin_int, 0) then
                gpio.set(params.pin_rst, 1)
                log.error("touch", "GT911_GPIO_FAIL", "INT", params.pin_int)
                return nil
            end
            sys.wait(20)
        end
        device = tp.init(config.model, {
            port = params.port,
            pin_rst = gt911 and params.pin_rst or nil,
            pin_int = params.pin_int,
            int_type = tp.FALLING,
            w = params.w,
            h = params.h,
        }, function(dev, points)
            if listener then listener(dev, points) end
        end)
        if not device then
            log.error("touch", "TP_INIT_FAIL", config.model, bus)
            if gt911 then
                -- 底层探测失败可能留下 INT 输出低，释放该引脚后再允许重试。
                gpio.set(params.pin_rst, 1)
                gpio.setup(params.pin_int, nil, 0)
            end
            return nil
        end

        if config.model == "ns2009" and tp.calibration then
            local saved = fskv and fskv.get(M.CAL_KEY)
            if type(saved) == "table" then
                local ok, reason = tp.calibration(device, saved)
                if not ok then log.warn("touch", "触摸标定恢复失败", reason) end
            end
        end
    end
    bound = airui.device_bind_touch(device)
    if not bound then
        log.error("touch", "TP_BIND_FAIL", config.model)
        return nil
    end
    log.info("touch", "TP_READY", config.model, "I2C" .. params.port)
    return device
end

return M
