--[[
    触摸屏驱动，当前面板使用 CST836U (0x15)

    接线(屏幕 FPC 15-19 脚 -> Air780EHM):
      19 TP_SCL -> GPIO18 (PIN67)
      18 TP_SDA -> GPIO19 (PIN66)
      15 TP_VCC -> TP_3.3V，由 GPIO27 (PIN16) 高电平使能
      16 TP_RST -> GPIO26 (PIN25), 低电平有效
      17 TP_INT -> GPIO20 (PIN102 / WAKEUP3), 内部上拉，下降沿
]]

local tp = {}

tp.pin = {
    scl = 18,   -- PIN67，软件 I2C SCL
    sda = 19,   -- PIN66，软件 I2C SDA
    address = 0x15, -- CST836U
    vcc = 27,   -- PIN16，TP_EN
    rst = 26,   -- PIN25，TP_RST
}

local dev = nil
local chip = nil
local addr = nil
local W, H = 300, 400
local read_irq
local irq_pending = false
tp.input_event = "READER_INPUT"

local function touch_interrupt()
    if not irq_pending then sys.publish(tp.input_event) end
    irq_pending = true
end

-- Only idle waits use the interrupt. Keep sampling an active contact until release.
function tp.wait_idle(timeout, poll_ms)
    if not read_irq then
        sys.wait(math.min(timeout or poll_ms, poll_ms))
    elseif not irq_pending then
        sys.waitUntil(tp.input_event, timeout)
    end
end

function tp.should_read()
    local pending = irq_pending
    irq_pending = false
    return not read_irq or pending
end

function tp.interrupt_pending()
    return irq_pending
end

function tp.power_off()
    if read_irq then gpio.close(gpio.WAKEUP3) end
    gpio.setup(20, nil, gpio.PULLDOWN) -- disable the GPIO20/WAKEUP3 pad before dropping TP_EN
    if tp.pin.i2c_id then i2c.close(tp.pin.i2c_id) end
    gpio.close(tp.pin.scl)
    gpio.close(tp.pin.sda)
    gpio.set(tp.pin.rst, 0)
    gpio.setup(tp.pin.vcc, 0)
    dev, addr, chip, read_irq, irq_pending = nil, nil, nil, nil, false
end

local function i2c_read(reg, len)
    local ok, data = i2c.transfer(dev, addr, reg, nil, len)
    if ok and data and #data >= len then return data end
    if i2c.send(dev, addr, reg, 0) then
        local d = i2c.recv(dev, addr, len)
        if d and #d >= len then return d end
    end
    return nil
end

-- 扫描 I2C 总线上所有有应答的地址
-- 总线悬空/没接设备时, 每个地址都会读到 0xFF, 必须排除掉
local function scan()
    local found = {}
    for a = 1, 0x7F do
        local ok, data = i2c.transfer(dev, a, nil, nil, 1)
        if ok and data and #data > 0 and data:byte(1) ~= 0xFF then
            found[#found + 1] = a
        end
    end
    return found
end

--- 初始化，需在 task 中调用
function tp.init(opt)
    dev, addr, chip = nil, nil, nil
    read_irq, irq_pending = nil, false
    if opt then
        for k, v in pairs(opt) do tp.pin[k] = v end
    end
    if opt and opt.w then W = opt.w end
    if opt and opt.h then H = opt.h end

    gpio.setup(tp.pin.rst, 0)
    gpio.setup(tp.pin.vcc, 1, gpio.PULLUP)
    sys.wait(10)
    gpio.set(tp.pin.rst, 1)
    sys.wait(120)

    if tp.pin.i2c_id then
        dev = tp.pin.i2c_id
        i2c.setup(dev, i2c.FAST)
    else
        if tp.pin.scl == 18 and tp.pin.sda == 19 and pins and pins.setup
            and not (pins.setup(67, "GPIO18") and pins.setup(66, "GPIO19")) then
            log.error("tp", "software I2C pin setup failed")
            return false
        end
        -- 开启内部上拉, 避免总线悬空导致扫描误判
        pcall(gpio.setup, tp.pin.scl, 1)
        pcall(gpio.setup, tp.pin.sda, 1)
        dev = i2c.createSoft(tp.pin.scl, tp.pin.sda, 5)
    end
    if not dev then
        log.error("tp", "i2c init fail")
        return false
    end

    if tp.pin.address == 0x15 then
        addr, chip = tp.pin.address, "CST836U"
        if gpio.WAKEUP3 then
            read_irq = gpio.setup(gpio.WAKEUP3, touch_interrupt, gpio.PULLUP, gpio.FALLING)
            if read_irq and read_irq() == 0 then irq_pending = true end
        end
        log.info("tp", "CST836U configured", "0x15", "TP_INT", read_irq and "GPIO20/WAKEUP3" or "polling")
        return true
    end

    -- 扫描总线, 打印所有设备地址
    local found = scan()
    -- 正常最多 1~3 个设备; 扫出大量地址说明总线悬空/接错, 判定为无效
    if #found > 16 then
        log.warn("tp", "I2C bus abnormal: too many devices (", #found,
                 "), check SCL/SDA wiring and pull-up")
        return false
    end
    if #found == 0 then
        log.warn("tp", "I2C scan: no device, check SCL/SDA/VCC wiring")
        return false
    end
    local list = {}
    for _, a in ipairs(found) do list[#list + 1] = string.format("0x%02X", a) end
    log.info("tp", "I2C devices:", table.concat(list, " "))

    -- 根据扫描到的地址识别触摸 IC
    local name_map = {
        [0x38] = "FT6336", [0x5D] = "GT911", [0x14] = "GT911-alt",
        [0x1A] = "CST820", [0x15] = "CST816", [0x20] = "CST816",
    }
    for _, a in ipairs(found) do
        local name = name_map[a]
        if name then
            addr = a
            chip = name
            log.info("tp", "touch chip found", chip, string.format("0x%02X", addr))
            return true
        end
    end
    -- 没识别出已知型号, 用第一个设备试 FT 协议
    addr = found[1]
    chip = "UNKNOWN"
    log.info("tp", "using unknown chip at", string.format("0x%02X", addr))
    return true
end

--- 读取触摸点
function tp.read()
    -- 初始化失败时 addr/chip 为空, 直接返回, 避免传 nil 给 i2c 导致崩溃
    if not dev or not addr or not chip then return nil end
    if chip == "GT911" or chip == "GT911-alt" then
        local status_reg = string.char(0x81, 0x4E)
        local d = i2c_read(status_reg, 6)
        if not d or d:byte(1) & 0x80 == 0 then return nil end
        i2c.send(dev, addr, status_reg .. string.char(0))
        if d:byte(1) & 0x0F == 0 then return nil end
        local x = d:byte(3) | (d:byte(4) << 8)
        local y = d:byte(5) | (d:byte(6) << 8)
        return x, y, true
    end

    -- FT 和 CST 系列的触点数、首点 X/Y 位于连续的 0x02 到 0x06 寄存器。
    local d = i2c_read(string.char(0x02), 5)
    if not d then return nil end
    local count = d:byte(1) & 0x0F
    if count == 0 or (chip == "CST836U" and count > 2) then return nil end
    if (chip == "FT6336" or chip == "CST836U") and d:byte(2) >> 6 == 1 then return nil end
    local x = ((d:byte(2) & 0x0F) << 8) | d:byte(3)
    local y = ((d:byte(4) & 0x0F) << 8) | d:byte(5)
    return x, y, true
end

function tp.chip() return chip end
function tp.addr() return addr end

return tp
