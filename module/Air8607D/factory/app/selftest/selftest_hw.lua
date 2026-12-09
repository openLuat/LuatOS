--[[
@module  selftest_hw
@summary 本机硬件自检的单项实现（串口回环、DI、伺服、蜂鸣器、扬声器、TF、LCD、触摸）
@version 1.0
@date    2026.12.06

约定：每个函数阻塞执行一项测试，返回一行可读的判定字符串，
形如 `RS485=PASS,TX_HEX=...,RX_HEX=...`。界面只解析 `名称=状态` 着色，
不重复实现测试逻辑。会 yield 的操作（uart.setup / fatfs.mount / exaudio）
只能由 selftest_app 的排队任务调用，不能在界面回调里直接调。
]]

local config = require "air8607d_config"
local board = require "air8607d_board"
local sd = require "air8607d_sd"
local touch = require "air8607d_touch"
local M = {}

local function hex(data)
    return (data:gsub(".", function(byte) return string.format("%02X", byte:byte()) end))
end

function M.serial(name, text)
    local port = config[name:lower()]
    local id = port.uart_id
    if text == "" then text = "123" end
    if #text > 64 or text:find("%c") then return "ERROR,BAD_ARG" end

    local strict_window = (config.selftest_level == "line")
    local ok, reply = pcall(function()
        assert(gpio.setup(port.power, 1), "POWER")
        sys.wait(100)
        local ret
        --[[方向脚两种控制方式

        manual_de = false：交给 UART 内置的 485 自动方向（pin485 参数），
                           发完由驱动在 rs485_delay 后切回接收。
        manual_de = true ：自己用 GPIO 切。用于「能发不能收」的情况——
                           本板实测出现过发得出去、收不回来的现象，
                           怀疑驱动切接收的时机或电平不对，改由 Lua 显式控制。
                           接收态 DE=0、发送态 DE=1（对应 rs485_level=0）。]]
        local manual = (port.manual_de == true) and port.de
        if manual then
            ret = uart.setup(id, port.baud, 8, 1, uart.NONE, uart.LSB, 1024)
            assert(ret == 0, "UART_SETUP")
            assert(gpio.setup(port.de, 1), "DE")
            sys.wait(2)                       -- 等方向脚稳定
            uart.rxClear(id)
            assert(uart.write(id, text) == #text, "UART_WRITE")
            -- 9600 下每字节约 1.04 ms，留一倍余量再切回接收
            sys.wait(math.ceil(#text * 10 * 1000 / port.baud) * 2 + 2)
            gpio.set(port.de, 0)              -- 切回接收
        else
            if port.de then
                ret = uart.setup(id, port.baud, 8, 1, uart.NONE, uart.LSB, 1024, port.de, 0, 2000)
            else
                ret = uart.setup(id, port.baud, 8, 1, uart.NONE)
            end
            assert(ret == 0, "UART_SETUP")
            uart.rxClear(id)
            assert(uart.write(id, text) == #text, "UART_WRITE")
        end
        --[[等待回包的窗口

        产线 600 ms：工装是自动回发的，600 ms 足够，节拍快。
        客户 2000 ms：客户多半是手动点电脑那边的「发送」，2 秒才够反应。
                      窗口太短会出现「板子发完就不等了、电脑才发过来」的假失败。]]
        sys.wait(strict_window and 600 or 2000)
        local received = uart.read(id, 1024) or ""
        --[[判定口径按档位分

        产线：必须原样收回 "123"，多一个字节都算 FAIL——要的是精确回环。
        客户：收到任意数据就算通。客户手里那台设备（USB 转 485 模块、
              另一台机器）多半是定时连发，"123123" 这种超集很常见，
              按产线口径会一直判失败，实际上线路是好的。]]
        local strict = strict_window
        local ok = (received == text)
        if not strict and #received > 0 then ok = true end
        --[[客户版把「发出去了但没人回」判成待确认，不是失败

        产线上没回包就是不良品，判 FAIL 合理；但客户手里往往就没接对端设备，
        线路本身可能是好的。判成红色的「失败」会让人以为板子坏了，
        所以这种情况给 OUTPUT，界面显示「待确认」，并提示可以跳过。]]
        local status = ok and "PASS" or "FAIL"
        if not ok and not strict and #received == 0 then status = "OUTPUT" end
        return string.format("%s=%s,TX_HEX=%s,RX_HEX=%s",
            name, status, hex(text), hex(received))
    end)
    pcall(uart.close, id)
    if port.de then gpio.setup(port.de, 0) end
    gpio.set(port.power, 0)
    if ok then return reply end
    log.error("selftest", name, reply)
    return name .. "=FAIL,UART_OR_POWER"
end

function M.inputs()
    -- 回包字段沿用 X1～X6：产线工装按这个格式解析，不能改。
    -- 界面侧一律显示成「第 N 格」，客户不需要认板子上的丝印代号。
    local values, failed = board.read_inputs()
    if not values then return "DI=FAIL," .. failed end
    local fields = {}
    for i, value in ipairs(values) do fields[i] = "X" .. i .. "=" .. value end
    return "DI," .. table.concat(fields, ",")
end

--[[输出一段脉冲（DIR + PULSE）

产线 100 个 @ 1 kHz：整整 100 ms，工装用示波器量波形，节拍快。
客户 2000 个 @ 2 kHz：整整 1 秒。为什么改这么长——客户没有示波器，
                      只能接伺服驱动器看电机转。100 个脉冲在细分 1000 的驱动器上
                      只有 0.1 圈，肉眼几乎看不出；2000 个能转 2 圈，一眼就知道动没动。
                      而且 1 秒的时间足够看清方向。]]
function M.servo(direction)
    if direction ~= "0" and direction ~= "1" then return "ERROR,BAD_ARG" end
    local servo = config.servo
    local line = (config.selftest_level == "line")
    local hz = line and servo.hz or (servo.hz_client or 2000)
    local count = line and servo.count or (servo.count_client or 2000)
    local ok, started = pcall(function()
        gpio.set(servo.direction, tonumber(direction))
        sys.wait(20)
        if not pwm.open(servo.pwm, hz, 50, count) then return false end
        sys.wait(count * 1000 // hz + 50)
        return true
    end)
    pwm.close(servo.pwm)
    gpio.setup(servo.pulse, 0)
    gpio.set(servo.direction, 0)
    if not ok or not started then return "SERVO=FAIL,PWM" end
    return string.format("SERVO=OUTPUT,HZ=%d,COUNT=%d,DIR_CTR=%s", hz, count, direction)
end

function M.buzzer()
    local buzzer = config.buzzer
    local ok = pwm.open(buzzer.pwm, buzzer.hz, 50, buzzer.count)
    if ok then sys.wait(250) end
    pwm.close(buzzer.pwm)
    gpio.setup(buzzer.pin, 0)
    return ok and "BUZZER=OUTPUT" or "BUZZER=FAIL,PWM"
end

function M.speaker()
    local audio_hw = require "audio_hw"
    local ok, err = audio_hw.setup()
    if not ok then
        log.error("selftest", "SPEAKER", err)
        return "SPEAKER=FAIL,SETUP"
    end
    local audio = audio_hw.exaudio()
    local done
    ok = audio.play_start({
        type = 1, content = "扬声器测试",
        cbfnc = function(event, reason)
            if event == audio.PLAY_DONE then done = reason or "done" end
        end,
    })
    if not ok then return "SPEAKER=FAIL,PLAY" end
    for _ = 1, 100 do
        if done then break end
        sys.wait(50)
    end
    if done == "done" then return "SPEAKER=PLAYED" end
    audio.play_stop({type = 1})
    return "SPEAKER=FAIL,PLAYBACK"
end

function M.sd()
    local ok, detail = sd.verify(config.storage.sd_card)
    if ok then return "SD=PASS,BYTES=8192" end
    log.error("selftest", "SD", detail)
    return "SD=FAIL," .. detail
end

--[[纯色表

LCD 自检（M.lcd）和界面的屏幕测试页（air8607d_test_win）共用这张表，
值就是 airui 认的 0xRRGGBB 整数。
]]
local swatch
M.colors = {RED = 0xFF0000, GREEN = 0x00FF00, BLUE = 0x0000FF, WHITE = 0xFFFFFF, BLACK = 0x000000}
local colors = M.colors

function M.hide_lcd()
    if swatch then swatch:destroy(); swatch = nil end
end

function M.lcd(name)
    if name == "" then name = "WHITE" end
    name = name:upper()
    if name == "EXIT" then
        M.hide_lcd()
        return "LCD=EXIT"
    end
    local color = colors[name]
    if color == nil and name ~= "BARS" then return "ERROR,BAD_COLOR" end
    require "lcd_common"
    if not lcd_drv.hw_init() then return "LCD=FAIL,RGB_INIT" end
    if not lcd_drv.airui_init() then return "LCD=FAIL,AIRUI_INIT" end

    local items = {}
    local fills = name == "BARS" and {colors.RED, colors.GREEN, colors.BLUE} or {color}
    for i, fill in ipairs(fills) do
        local left, right = (i - 1) * screen_w // #fills, i * screen_w // #fills
        items[i] = {type = "rect", x = left, y = 0, w = right - left, h = screen_h,
            fill = true, fill_color = fill, color = fill}
    end
    local frame = airui.shape({
        x = 0, y = 0, w = screen_w, h = screen_h,
        items = items,
    })
    if not frame then return "LCD=FAIL,FRAME" end
    M.hide_lcd()
    swatch = frame
    sys.wait(100)
    if not lcd_drv.backlight_on() then return "LCD=FAIL,BACKLIGHT" end
    return "LCD=SHOWING," .. name
end

local function open_touch()
    require "lcd_common"
    if not lcd_drv.hw_init() or not lcd_drv.airui_init() then return nil, "DISPLAY" end
    return tp_drv.init(), "INIT"
end

function M.touch()
    local device, err = open_touch()
    if not device then return "TP=FAIL," .. err end
    local touch_point
    touch.on_touch(function(_, points)
        for _, point in pairs(points) do
            if point.event == tp.EVENT_DOWN then touch_point = point; break end
        end
    end)
    for _ = 1, 100 do
        if touch_point then break end
        sys.wait(50)
    end
    touch.on_touch(nil)
    if touch_point then return string.format("TP=PASS,X=%d,Y=%d", touch_point.x, touch_point.y) end
    return "TP=FAIL,TIMEOUT"
end

function M.calibrate_touch()
    if config.hw.tp.model ~= "ns2009" or not (tp and tp.calibration) then
        return "TP_CAL=FAIL,UNSUPPORTED"
    end
    local device, err = open_touch()
    if not device then return "TP_CAL=FAIL," .. err end
    if not fskv or not fskv.init() then return "TP_CAL=FAIL,FSKV" end
    if M.lcd("WHITE") ~= "LCD=SHOWING,WHITE" then
        M.hide_lcd()
        return "TP_CAL=FAIL,DISPLAY"
    end

    local target, result
    local active = true
    local ok, reason = tp.calibration(device, function(event, x, y)
        if not active then return end
        if target then target:destroy(); target = nil end
        if event == "point" then
            target = airui.shape({
                x = x - 12, y = y - 12, w = 25, h = 25,
                items = {
                    {type = "rect", x = 0, y = 11, w = 25, h = 3, fill = true, fill_color = 0x000000},
                    {type = "rect", x = 11, y = 0, w = 3, h = 25, fill = true, fill_color = 0x000000},
                },
            })
        elseif event == "done" then
            result = x
        end
    end)
    if ok then
        -- 内核给每个标定点 30 秒。
        for _ = 1, 1250 do
            if result ~= nil then break end
            sys.wait(100)
        end
    end
    active = false
    if target then target:destroy() end
    M.hide_lcd()
    if not ok then return "TP_CAL=FAIL," .. tostring(reason) end
    if not result then return "TP_CAL=FAIL,CALIBRATION" end
    local data = tp.calibration(device)
    if not data or not fskv.set(touch.CAL_KEY, data) then return "TP_CAL=FAIL,SAVE" end
    return "TP_CAL=PASS,SAVED"
end

return M
