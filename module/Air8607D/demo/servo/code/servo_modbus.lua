--[[
@module  servo_modbus
@summary 伺服驱动器 Modbus-RTU 主站（最小实现）+ LW-XP 寄存器映射
@version 1.1
@date    2026.11.26
@board   Air8607D：U10.4 = 485_1A、U10.5 = 485_1B（隔离 485，UART1）
         485_EN = GPIO14（拉高打开接口供电），方向控制 = GPIO64（高=发送）

【独立模块】与 servo_pulse 控制逻辑完全解耦：
  main.lua 只在启动时 pcall(mb.init) 打开 485 并探活，失败不阻断界面；
  界面“读取转速”按钮调用 debug_read_speed()，它自己起任务协程收发，
  因此可以在非协程的界面回调里安全调用。

只实现本测试用得到的部分：
  0x03 读多个寄存器 / 0x06 写单个寄存器，CRC16(MODBUS)，低字节在前。
地址定义见 docs/MODBUS 通讯地址（总）.pdf 与说明书 6.3.9 节：
  Pn 组首地址 0x0000（Pn001=0x0001，Pn008=0x0008，…）
  Un 组首地址 0x2000（Un000=0x2000，Un020=0x2014，…）
  32bit 参数占 2 个连续寄存器，默认高字在前（conf.mb.hi_word_first）
]]
local M = {}

local conf = require "conf"
local MB = conf.mb

local EVT = "SERVO_MB_RX"
local EVT_TX = "SERVO_MB_TX_DONE"
local uart_id
local rx_buf = ""
local rx_frame = nil   -- 接收回调里匹配成功的完整帧，由 transact() 取走
local inited = false
local busy = false

-- 用到的寄存器地址
M.REG = {
    P_CTRL_MODE = 0x0001, -- Pn001 控制模式（0=位置）
    P_DIR_REV   = 0x0006, -- Pn006 位置模式方向取反
    P_PULSE_FMT = 0x0007, -- Pn007 外部脉冲指令输入形式（3=符号+脉冲）
    P_PULSE_REV = 0x0008, -- Pn008 电机旋转 1 圈的指令脉冲数（32bit）
    P_STATION   = 0x0600, -- Pn600 站号

    U_SPEED     = 0x2000, -- Un000 电机转速 rpm（有符号）
    U_POS_DEV   = 0x2010, -- Un016 位置偏差（32bit）
    U_POS_CMD   = 0x2014, -- Un020 伺服当前位置（指令脉冲单位，32bit）
    U_POS_ENC   = 0x2016, -- Un022 伺服当前位置（编码器单位，32bit）
    U_LOAD      = 0x201B, -- Un027 电机负载率
    U_DI_STATE  = 0x2020, -- Un032 DI 输入状态
    U_DO_STATE  = 0x201F, -- Un031 DO 输出状态
    U_ENABLE    = 0x203A, -- Un058 伺服使能状态

    -- 报警码：说明书 6.3.9 的「状态显示组」首地址 0x3E00。
    -- 该组未在《MODBUS 通讯地址（总）.pdf》里列出，读不到属正常现象，
    -- 报警信息以面板显示为准（E13/E15/E16 等见说明书第 5 章）。
    ALARM       = 0x3E00,
}

-- ==================== 基础工具 ====================

local function crc16(s)
    local crc = 0xFFFF
    for i = 1, #s do
        crc = crc ~ s:byte(i)
        for _ = 1, 8 do
            if (crc & 1) == 1 then
                crc = (crc >> 1) ~ 0xA001
            else
                crc = crc >> 1
            end
        end
    end
    return crc & 0xFF, (crc >> 8) & 0xFF
end

--[[把二进制串打成 "01 03 02 00 64 B9 AF " 便于日志判读]]
local function hex(s)
    return (s:gsub(".", function(c) return string.format("%02X ", c:byte()) end))
end

local function now_ms()
    if mcu and mcu.hz and mcu.ticks then
        local hz = mcu.hz()
        if hz and hz > 1 then
            return mcu.ticks() * 1000 // hz
        end
        return mcu.ticks()
    end
    return 0
end

local function s16(v)
    if v >= 0x8000 then return v - 0x10000 end
    return v
end

local function s32(v)
    if v >= 0x80000000 then return v - 0x100000000 end
    return v
end

--[[从接收缓存里找一帧完整且 CRC 正确的应答（容忍 485 半双工回显）]]
local function pick_frame(buf)
    for i = 1, #buf - 4 do
        if buf:byte(i) == MB.slave then
            local fc = buf:byte(i + 1)
            local total
            if fc == 0x03 then
                total = (buf:byte(i + 2) or 0) + 5
            elseif fc == 0x06 then
                total = 8
            elseif (fc & 0x80) ~= 0 then
                total = 5
            end
            if total and (i + total - 1) <= #buf then
                local part = buf:sub(i, i + total - 1)
                -- CRC 只覆盖到数据尾，末尾 2 字节是 CRC 本身，不能一起参与计算
                local lo, hi = crc16(part:sub(1, total - 2))
                if part:byte(-2) == lo and part:byte(-1) == hi then
                    return part
                end
            end
        end
    end
    return nil
end

--[[发一帧并等应答，返回原始应答帧]]
local function transact(body)
    if not inited then return nil, "485 未初始化" end
    if busy then return nil, "总线忙" end
    busy = true

    local adu = string.char(MB.slave) .. body
    local lo, hi = crc16(adu)
    adu = adu .. string.char(lo, hi)

    -- 清掉驱动侧（C 层）残留缓存：Lua 里的 rx_buf 清空只清了一半，
    -- 上次没取走的字节还会留在串口驱动里，混进本次匹配
    if uart.rxClear then uart.rxClear(uart_id) end
    rx_buf = ""
    rx_frame = nil
    log.info("mb", "TX " .. hex(adu))
    uart.write(uart_id, adu)

    -- 等固件报"发送完成"（此时方向脚已切回接收），最多等一帧的发送时间 + 余量。
    -- 固件不支持 sent 事件时退化成按波特率估算等待，不阻断收发。
    local tx_ms = math.ceil(#adu * 11 * 1000 / MB.baud) + 2
    if not sys.waitUntil(EVT_TX, tx_ms + 20) then
        sys.wait(tx_ms)
    end

    -- 帧匹配在接收回调里做，这里只等事件/到期。
    -- 不要用 "waitUntil(EVT, 5)" 死循环轮询：每 5ms 建停一个定时器，
    -- 3s 超时就要建 600 次，会把 timer pool 耗干（日志里的
    -- "luat_timer_start no free timer" / "luat_timer_get no find" 就是它）。
    local f
    local deadline = now_ms() + MB.timeout
    while true do
        f = rx_frame
        if f then break end
        local left = deadline - now_ms()
        if left <= 0 then break end
        sys.waitUntil(EVT, left)
    end
    busy = false

    if not f then
        -- 超时时把收到的原始字节打出来：
        --   0 字节          → 接收侧根本没通（方向脚没切回 / RE 常关 / 线没接对）
        --   有字节但不匹配  → 缺头（换向太慢吃了前几字节）或 CRC/帧长判断有问题
        log.warn("mb", string.format("应答超时：收到 %d 字节 %s", #rx_buf,
            #rx_buf > 0 and hex(rx_buf) or "（一个字节都没有）"))
        return nil, "应答超时"
    end
    log.info("mb", "RX " .. hex(f))
    local fc = f:byte(2)
    if (fc & 0x80) ~= 0 then
        return nil, string.format("异常码 0x%02X", f:byte(3) or 0)
    end
    return f
end

-- ==================== 对外接口 ====================

--[[初始化 485 串口（先打开接口供电，再做一次探活）
@return boolean, string
]]
function M.init()
    if not MB.enable then
        log.info("mb", "conf.mb.enable = false，跳过 485")
        return false, "disabled"
    end
    uart_id = MB.uart_id

    -- Air8607D：U10 圆口隔离 485 的接口供电由 GPIO14 拉高打开
    if MB.rs485_en_gpio then
        gpio.setup(MB.rs485_en_gpio, 1)
        gpio.set(MB.rs485_en_gpio, 1)
        log.info("mb", "485 接口供电使能 GPIO" .. MB.rs485_en_gpio .. " -> 高")
        sys.wait(20)
    end

    local par = uart.NONE
    if MB.parity == "even" then
        par = uart.EVEN
    elseif MB.parity == "odd" then
        par = uart.ODD
    end

    local ret
    if MB.rs485_dir_gpio then
        -- 第 10 个参数 = 发完到切回接收的延时(us)，按 12 bit/字节 折算（API 默认也是这个算法）。
        -- 不要写死 2000：9600 时 2ms 还勉强，57600 时一字节才 174us，2ms 会把应答帧头吃掉。
        local tx_delay = math.ceil(12000000 / MB.baud)
        ret = uart.setup(uart_id, MB.baud, 8, MB.stop_bits or 1, par,
            uart.LSB, 1024, MB.rs485_dir_gpio, MB.rs485_rx_level or 0, tx_delay)
        log.info("mb", string.format("485 换向延时 %d us（%d bit 时间）", tx_delay, tx_delay * MB.baud // 1000000))
    else
        ret = uart.setup(uart_id, MB.baud, 8, MB.stop_bits or 1, par)
    end
    if ret ~= 0 then
        return false, "uart.setup 失败(" .. tostring(ret) .. ")"
    end

    uart.on(uart_id, "receive", function(id, len)
        local d = uart.read(id, len)
        if d and #d > 0 then
            rx_buf = rx_buf .. d
            -- 顺手做帧匹配：匹配到就记下来，transact() 被事件唤醒后直接取，
            -- 不需要定时轮询
            if not rx_frame then rx_frame = pick_frame(rx_buf) end
        end
        sys.publish(EVT)
    end)

    -- 发送完成事件：transact() 靠它判断"帧已出完、方向脚已切回接收"，
    -- 比按波特率估算更准；不支持时 transact() 会自动退化成定时等待
    pcall(uart.on, uart_id, "sent", function()
        sys.publish(EVT_TX)
    end)

    inited = true
    local par_txt = (MB.parity == "even") and "E" or (MB.parity == "odd") and "O" or "N"
    log.info("mb", string.format("uart%d %d 8%s%d 站号%d 方向脚%d 就绪",
        uart_id, MB.baud, par_txt, MB.stop_bits or 1, MB.slave, MB.rs485_dir_gpio or -1))

    -- 探活失败不让初始化失败：调试阶段允许"先上界面、再点按钮重试"
    local regs, err = M.read(M.REG.U_ENABLE, 1)
    if not regs then
        log.warn("mb", "探活失败(" .. tostring(err) .. ")：485 已就绪，可在界面点读取重试")
        return true, "no response"
    end
    return true
end

function M.available()
    return inited
end

--[[读多个寄存器
@return table|nil, string 寄存器数组（16bit 无符号）
]]
function M.read(addr, count)
    local f, err = transact(string.char(0x03,
        (addr >> 8) & 0xFF, addr & 0xFF,
        (count >> 8) & 0xFF, count & 0xFF))
    if not f then return nil, err end
    if f:byte(2) ~= 0x03 then return nil, "功能码不符" end

    local n = f:byte(3) or 0
    local regs = {}
    for i = 1, n // 2 do
        -- 帧结构：1 站号 | 2 功能码 | 3 字节数 | 4.. 数据 | 末 2 字节 CRC
        -- 第 1 个寄存器 = 第 4、5 字节，故偏移是 i*2+2 / i*2+3
        regs[i] = ((f:byte(i * 2 + 2) or 0) << 8) | (f:byte(i * 2 + 3) or 0)
    end
    return regs
end

--[[读 32bit（占 2 个寄存器），按有符号返回]]
function M.read32(addr)
    local regs = M.read(addr, 2)
    if not regs or #regs < 2 then return nil end
    local v
    if MB.hi_word_first then
        v = (regs[1] << 16) | regs[2]
    else
        v = (regs[2] << 16) | regs[1]
    end
    return s32(v)
end

--[[写单个寄存器（0x06）]]
function M.write(addr, value)
    value = math.floor(value) & 0xFFFF
    local f, err = transact(string.char(0x06,
        (addr >> 8) & 0xFF, addr & 0xFF,
        (value >> 8) & 0xFF, value & 0xFF))
    if not f then return false, err end
    return true
end

--[[当前位置（指令脉冲单位），失败返回 nil]]
function M.get_position()
    return M.read32(M.REG.U_POS_CMD)
end

--[[读一组状态，全失败返回 nil
@return table {pos, speed, dev, load, enabled, di, do, alarm}
]]
function M.read_status()
    local st = {}
    local regs

    st.pos = M.read32(M.REG.U_POS_CMD)

    regs = M.read(M.REG.U_SPEED, 1)
    st.speed = regs and s16(regs[1]) or nil

    st.dev = M.read32(M.REG.U_POS_DEV)

    regs = M.read(M.REG.U_LOAD, 1)
    st.load = regs and regs[1] or nil

    regs = M.read(M.REG.U_ENABLE, 1)
    st.enabled = regs and regs[1] or nil

    regs = M.read(M.REG.U_DI_STATE, 1)
    st.di = regs and regs[1] or nil

    regs = M.read(M.REG.U_DO_STATE, 1)
    st.do_ = regs and regs[1] or nil

    regs = M.read(M.REG.ALARM, 1) -- 读不到不影响其它项
    st.alarm = regs and regs[1] or nil

    if st.pos == nil and st.speed == nil and st.enabled == nil then
        return nil
    end
    return st
end

--[[打印驱动器关键参数，用来确认脉冲设置对不对]]
function M.dump_params()
    local function one(name, addr)
        local regs = M.read(addr, 1)
        local v = regs and regs[1] or nil
        log.info("mb", string.format("%s = %s", name, v == nil and "读取失败" or tostring(v)))
        return v
    end

    local mode = one("Pn001 控制模式(0=位置)", M.REG.P_CTRL_MODE)
    if mode and mode ~= 0 then
        log.warn("mb", "Pn001 不是 0，驱动器不在位置控制模式，脉冲指令无效")
    end

    one("Pn006 方向取反(0/1)", M.REG.P_DIR_REV)

    local fmt = one("Pn007 脉冲形式(3=方向+脉冲)", M.REG.P_PULSE_FMT)
    if fmt and fmt ~= 3 then
        log.warn("mb", "Pn007 不是 3，请改成 3 后重新上电，否则脉冲/方向不匹配")
    end

    local ppr = M.read32(M.REG.P_PULSE_REV)
    if ppr then
        log.info("mb", string.format("Pn008 每圈指令脉冲数 = %d", ppr))
        if ppr ~= conf.servo.pulses_per_rev then
            log.warn("mb", string.format("Pn008(%d) 与 conf.servo.pulses_per_rev(%d) 不一致，速度换算会偏",
                ppr, conf.servo.pulses_per_rev))
        end
    else
        log.warn("mb", "Pn008 读取失败")
    end
end

--[[打印一组运行状态]]
function M.dump_status()
    local st = M.read_status()
    if not st then
        log.warn("mb", "状态读取失败（485 无应答）")
        return nil
    end
    log.info("mb", string.format(
        "转速=%s rpm 位置=%s 偏差=%s 负载=%s 使能=%s DI=0x%04X DO=0x%04X 报警=%s",
        tostring(st.speed), tostring(st.pos), tostring(st.dev), tostring(st.load),
        tostring(st.enabled), st.di or 0, st.do_ or 0, tostring(st.alarm)))
    if st.enabled == 0 then
        log.warn("mb", "伺服未使能(Un058=0)：脉冲发出去电机也不会转，请检查 S-ON/DI 接线")
    end
    return st
end

-- ==================== 调试阶段：单项读取 ====================
-- 资料：module/Air8607/demo/servo_drv/docs/
--   《Modbus 和律为驱动通讯.pdf》：0x03 读寄存器、CRC16 低字节在前
--   《MODBUS 通讯地址（总）.pdf》：Un000 电机转速 = 十六进制地址 0x2000（十进制 8192）
-- 用一条最简单的读命令验证 485 链路：01 03 20 00 00 01 CRC_L CRC_H
-- 已知帧校验：01 03 21 18 00 01 -> CRC 0E 31，与本文件 crc16() 输出一致
local last_result = "未读取"
local reading = false

--[[真正读寄存器：内部 transact() 要 sys.wait / sys.waitUntil 等应答，
--  必须跑在任务协程里，不能在普通回调里直接调用]]
local function do_read_speed()
    if not inited then
        local ok, err = M.init()
        if not ok then
            last_result = "485 未就绪: " .. tostring(err)
            log.error("mb", last_result)
            return false, last_result
        end
    end

    local regs, err = M.read(M.REG.U_SPEED, 1)
    if not regs or regs[1] == nil then
        last_result = "读取失败: " .. tostring(err)
        log.warn("mb", "Un000 " .. last_result)
        return false, last_result
    end

    local rpm = s16(regs[1])
    last_result = string.format("Un000 %d rpm", rpm)
    log.info("mb", string.format("Un000 电机转速 = %d rpm（原始 0x%04X）", rpm, regs[1]))
    return true, last_result
end

--[[调试用：读 Un000 电机转速（1 个 16bit 有符号寄存器）
界面按钮回调（LVGL 事件 / sys.timerStart 回调）不是协程，在里面调 sys.wait 会报
"attempt to yield from outside a coroutine" 并导致系统重启，所以这里由本模块
自己起一个任务去读；结果写进 last_result，界面刷新任务下一次轮询即可看到。
@return boolean 是否已受理（true = 已开始读，结果稍后由 last_result() 取）
]]
function M.debug_read_speed()
    if reading then
        log.info("mb", "上一次读取未结束，忽略本次点击")
        return false
    end
    reading = true
    last_result = "读取中..."
    sys.taskInit(function()
        local ok, ret = pcall(do_read_speed)
        reading = false
        if not ok then
            last_result = "读取异常: " .. tostring(ret)
            log.error("mb", last_result)
        end
    end)
    return true
end

--[[给界面刷新的结果文本]]
function M.last_result()
    return last_result
end

return M
