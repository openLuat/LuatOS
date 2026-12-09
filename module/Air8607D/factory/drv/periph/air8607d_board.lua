local config = require "air8607d_config"
local M = {}

function M.init()
    if is_pc then return end
    -- 先将 TF 卡片选置为非选中，再开启 SD_3V3。
    gpio.setup(config.storage.sd_card.pin_cs, 1)
    gpio.setup(config.storage.sd_card.power, 1)
    gpio.setup(config.rs485.de, 0)
    gpio.setup(config.rs485.power, 0)
    gpio.setup(config.rs232.power, 0)
    gpio.setup(config.hw.audio.pa_ctrl, 0)
    gpio.setup(config.buzzer.pin, 0)
    gpio.setup(config.servo.pulse, 0)
    gpio.setup(config.servo.direction, 0)

    pwm.open(config.hw.lcd.backlight.pwm_ch, config.hw.lcd.backlight.pwm_freq, 0)
    for _, input in ipairs(config.inputs) do
        if not gpio.setup(input.pin) then
            log.error("board", "输入引脚初始化失败", input.physical, input.pin)
        end
    end
    sys.wait(100)
end

function M.read_inputs()
    local values = {}
    for i, input in ipairs(config.inputs) do
        local value = gpio.get(input.pin)
        if value ~= 0 and value ~= 1 then return nil, "GPIO" .. input.pin end
        values[i] = value
    end
    return values
end

return M
