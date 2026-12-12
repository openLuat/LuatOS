--[[
    st7305.lua
    ST7305 单色反射式 TFT 驱动 (300 x 400, 4线 SPI)
    适用: Air780EHM / Air780EPM / Air780E (LuatOS)

    屏幕: FPT042MN-ZF21-H05-VT (4.2 寸, 300x400, 无背光, 3.3V, 4线SPI)
    驱动IC: ST7305

    接线(Air8901 开发板，PIN 为 Air780EHM 模组脚号):
      屏 PIN9  SCL   -> PIN86 / SPI0_CLK
      屏 PIN11 SDA   -> PIN85 / SPI0_MOSI
      屏 PIN13 CS    -> PIN83 / SPI0_CS  (GPIO8)
      屏 PIN12 RS    -> PIN78 / GPIO28   (数据/命令)
      屏 PIN8  RESET -> PIN106 / GPIO25  (低电平有效)
      屏 PIN5/6 LCD_VCC -> LCD_3.3V，由 PIN99 / GPIO23 高电平使能
      屏 PIN1/4/7/14/20/21 GND -> GND

    显存格式: 1bpp, 一个字节 = 2 行 x 4 列共 8 个像素
      bit7 bit5 bit3 bit1 = 偶数行的第 1~4 列
      bit6 bit4 bit2 bit0 = 奇数行的第 1~4 列
      整屏 75 字节/两行 x 200 = 15000 字节
]]

local st7305 = {}

local function ascii_glyph(code)
    return require("reader_bitmap").glyph(code < 128 and code or 63, 16, false)
end

local function chinese_glyph(char)
    local data, width = require("reader_bitmap").glyph(utf8.codepoint(char), 16, true)
    if width == 8 then return (data:gsub("..", "%0\0\0")) end
    return data
end

-- 屏幕参数
local panel_w, panel_h = 300, 400
local W, H = panel_w, panel_h
local BPL = 75              -- 每 2 行像素的数据字节数
local FB_SIZE = 15000       -- 整屏显存大小
local rotation = 0

-- 引脚配置, 可在 init 前修改 st7305.pin.xxx
st7305.pin = {
    spi_id = 0,                 -- SPI0
    cs = 8,                     -- PIN83  SPI0_CS = GPIO8
    dc = 28,                    -- PIN78 GPIO28，LCD_RS
    rst = 25,                   -- PIN106 GPIO25，LCD_RESET 低电平有效
    vcc = 23,                   -- PIN99 GPIO23，LCD_EN
    speed = 20 * 1000 * 1000,   -- 20MHz (ST7305 最高约 33MHz)
}

st7305.w = W
st7305.h = H
st7305.panel_w = panel_w
st7305.panel_h = panel_h

function st7305.set_rotation(turn)
    rotation = turn
    W, H = panel_w, panel_h
    if turn % 2 == 1 then W, H = panel_h, panel_w end
    BPL = W // 4
    st7305.w, st7305.h = W, H
end

function st7305.touch_coordinates(x, y)
    if rotation == 1 then return y, panel_w - 1 - x end
    if rotation == 2 then return panel_w - 1 - x, panel_h - 1 - y end
    if rotation == 3 then return panel_h - 1 - y, x end
    return x, y
end

-- 显示方向(MADCTL, 命令 0x36 的参数)
-- 0x48 为默认值; 若画面上下/左右颠倒, 依次试 0x08 / 0x40 / 0x00, 也可以在 init 时传 {madctl=0x..}
st7305.madctl = 0x48

local buf                  -- zbuff 显存
local ready = false
local sleep_at
local low_refresh = false

-- 4 个像素位 -> 显存字节中对应的 4 个位
local EXP = {}
for v = 0, 15 do
    local a = (v >> 3) & 1
    local b = (v >> 2) & 1
    local c = (v >> 1) & 1
    local d = v & 1
    EXP[v] = {
        even = (a << 7) | (b << 5) | (c << 3) | (d << 1),
        odd  = (a << 6) | (b << 4) | (c << 2) | d,
    }
end

local EXPAND = {}
local INVERSE = {}
for byte = 0, 255 do
    EXPAND[byte] = (EXP[byte >> 4].even << 8) | EXP[byte & 0x0F].even
    INVERSE[string.char(byte)] = string.char(0xFF - byte)
end
local glyph_cache, glyph_order, glyph_slot = {}, {}, 1

---------------------------------------------------------------------------
-- 底层
---------------------------------------------------------------------------

-- 单次 spi.send 上限 4096 字节, 内部自动分包
local function send_str(s)
    local n = #s
    local i = 1
    while i <= n do
        local j = i + 4095
        if j > n then j = n end
        spi.send(st7305.pin.spi_id, s:sub(i, j))
        i = j + 1
    end
end

-- 发送一条命令(可带参数), 整个命令在一个 CS 低电平内完成
local function cmd(c, data)
    gpio.set(st7305.pin.cs, 0)
    gpio.set(st7305.pin.dc, 0)
    spi.send(st7305.pin.spi_id, string.char(c))
    if data and #data > 0 then
        gpio.set(st7305.pin.dc, 1)
        send_str(data)
    end
    gpio.set(st7305.pin.cs, 1)
end
st7305.cmd = cmd

local function to_bytes(t)
    if not t or #t == 0 then return "" end
    return string.char(table.unpack(t))
end

-- ST7305 初始化序列 (4.2 寸 300x400 面板)
local function source_voltage(reg, value)
    return { reg, { value, value, value, value }, 0 }
end

local hpm_voltages = {
    source_voltage(0xC1, 0x69), source_voltage(0xC2, 0x19),
    source_voltage(0xC4, 0x4B), source_voltage(0xC5, 0x19),
}
local lpm_voltages = {
    source_voltage(0xC1, 0x0B), source_voltage(0xC2, 0x23),
    source_voltage(0xC4, 0x27), source_voltage(0xC5, 0x35),
}

local INIT_CMDS = {
    { 0xD6, { 0x17, 0x02 }, 0 },
    { 0xD1, { 0x01 }, 0 },
    { 0xC0, { 0x11, 0x04 }, 0 },
    hpm_voltages[1], hpm_voltages[2], hpm_voltages[3], hpm_voltages[4],
    { 0xD8, { 0xA6, 0xE9 }, 0 },    -- Oscillator setting for the 32 Hz HPM profile.
    { 0xB2, { 0x12 }, 0 },          -- FRCTRL: HPM 32 Hz, LPM 1 Hz.
    { 0xB3, { 0xE5, 0xF6, 0x05, 0x46, 0x77, 0x77, 0x77, 0x77, 0x76, 0x45 }, 0 },
    { 0xB4, { 0x05, 0x46, 0x77, 0x77, 0x77, 0x77, 0x76, 0x45 }, 0 },
    { 0x62, { 0x32, 0x03, 0x1F }, 0 },
    { 0xB7, { 0x13 }, 0 },
    { 0xB0, { 0x64 }, 0 },          -- Gate line = 400
    { 0x11, nil, 200 },             -- Sleep out
    { 0xC9, { 0x00 }, 20 },
    { 0x36, { 0x48 }, 0 },          -- MADCTL 显示方向
    { 0x3A, { 0x11 }, 0 },          -- 1bpp / 4 像素打包
    { 0xB9, { 0x20 }, 0 },
    { 0xB8, { 0x29 }, 0 },
    -- 不使用 0x21 反显: 反射屏保持白底黑字, 对比度更好
    { 0x2A, { 0x12, 0x2A }, 0 },    -- CASET
    { 0x2B, { 0x00, 0xC7 }, 0 },    -- RASET
    { 0x35, { 0x00 }, 0 },
    { 0xD0, { 0xFF }, 0 },
    { 0x38, nil, 20 },              -- HPM for the bookshelf, menus and reading.
    { 0x29, nil, 100 },             -- Display on
}

---------------------------------------------------------------------------
-- 初始化
---------------------------------------------------------------------------

--- 初始化屏幕, 必须在 task 中调用(sys.wait)
-- @param opt table 可选, 覆盖引脚 {spi_id=, cs=, dc=, rst=, vcc=, speed=}
function st7305.init(opt)
    if opt then
        for k, v in pairs(opt) do st7305.pin[k] = v end
    end
    local p = st7305.pin

    if p.vcc then
        gpio.setup(p.vcc, 1, gpio.PULLUP)
        sys.wait(50) -- 等待 LCD_VCC 稳定后再复位
    end

    -- Air780EPM/EHM 需要先做引脚功能映射, 老款 Air780E 没有 pins 库时会自动跳过
    -- 下面按默认接线写死, 若修改了 pin 配置, 请同步修改这里
    if pins and pins.setup then
        pcall(pins.setup, 83, "SPI0_CS")
        pcall(pins.setup, 86, "SPI0_CLK")
        pcall(pins.setup, 85, "SPI0_MOSI")
        pcall(pins.setup, 78, "GPIO28")   -- LCD_RS
    end

    -- 先让 CS/DC 处于确定电平
    pcall(gpio.setup, p.cs, 1)
    gpio.setup(p.dc, 0)

    local result = spi.setup(p.spi_id, p.cs, 0, 0, 8, p.speed, spi.MSB, spi.master, spi.full)
    log.info("st7305", "spi", p.spi_id, "requested_hz", p.speed, "setup_result", result)

    -- 硬件复位; 若未接复位脚，可传 rst = false 使用软复位命令
    if p.rst then
        gpio.setup(p.rst, 0)
        sys.wait(10)
        gpio.set(p.rst, 1)
        sys.wait(120)
    else
        cmd(0x01)
        sys.wait(120)
    end

    -- 初始化寄存器
    for i = 1, #INIT_CMDS do
        local c = INIT_CMDS[i]
        if c[1] == 0x36 then
            cmd(0x36, string.char(st7305.madctl or 0x48))
        else
            cmd(c[1], to_bytes(c[2]))
        end
        if c[3] > 0 then sys.wait(c[3]) end
    end

    -- 显存
    buf = zbuff.create(FB_SIZE, 0x00)
    if not buf then
        log.error("st7305", "zbuff create fail, 需要 15000 字节")
        return false
    end

    sleep_at = nil
    low_refresh = false
    ready = true
    st7305.clear(false)
    st7305.flush()
    log.info("st7305", "init ok", "HPM 32 Hz")
    return true
end

---------------------------------------------------------------------------
-- 刷屏
---------------------------------------------------------------------------

local function fb_to_str()
    if buf.query then
        local ok, s = pcall(buf.query, buf, 0, FB_SIZE)
        if ok and s and #s == FB_SIZE then return s end
    end
    if buf.toStr then
        return buf:toStr()
    end
end

local function flush_window(left, right, first, last, data)
    if not ready then return end
    local p = st7305.pin
    -- The full-frame pixel order is unchanged, but MX numbers column windows from the right.
    if (st7305.madctl or 0x48) & 0x40 ~= 0 then
        left, right = 0x12 + 0x2A - right, 0x12 + 0x2A - left
    end
    cmd(0x2A, string.char(left, right))
    cmd(0x2B, string.char(first, last))

    gpio.set(p.dc, 0)
    gpio.set(p.cs, 0)
    spi.send(p.spi_id, string.char(0x2C))
    gpio.set(p.dc, 1)
    if data then send_str(data) end
    gpio.set(p.cs, 1)
end

function st7305.snapshot_rows(top, bottom)
    if not buf then return end
    local offset = top // 2 * BPL
    local length = ((bottom + 1) // 2 - top // 2) * BPL
    local data = buf.query and buf:query(offset, length)
    if type(data) == "string" and #data == length then return data end
    local frame = fb_to_str()
    if frame then return frame:sub(offset + 1, offset + length) end
end

function st7305.restore_rows(top, data)
    if buf then buf:copy(top // 2 * BPL, data) end
end

local reverse_bits, turn_nibbles = {}, {}
for byte = 0, 255 do
    local reversed = 0
    for bit = 0, 7 do reversed = (reversed << 1) | ((byte >> bit) & 1) end
    reverse_bits[string.char(byte)] = string.char(reversed)
end
for nibble = 0, 15 do
    turn_nibbles[nibble] = ((nibble & 8) >> 2) | ((nibble & 4) << 1)
        | ((nibble & 2) >> 1) | ((nibble & 1) << 2)
end

local function turn_landscape(data, groups)
    local output, upper, lower = {}, {}, {}
    local columns = groups * 3
    local first, second = {}, {}
    for y = 1, columns do
        local from = (columns - y) * 2 * BPL + 1
        first[y] = {data:byte(from, from + BPL - 1)}
        second[y] = {data:byte(from + BPL, from + 2 * BPL - 1)}
    end
    for x = 1, BPL do
        for y = 1, columns do
            -- Transpose each 4x4 tile, which occupies two bytes in either orientation.
            local a, b = first[y][x], second[y][x]
            upper[y] = turn_nibbles[a >> 4] | (turn_nibbles[b >> 4] << 4)
            lower[y] = turn_nibbles[a & 15] | (turn_nibbles[b & 15] << 4)
        end
        output[2 * x - 1] = string.char(table.unpack(upper))
        output[2 * x] = string.char(table.unpack(lower))
    end
    return table.concat(output)
end

function st7305.flush_rows(top, bottom, cache)
    if not ready or bottom <= top then return end
    if rotation % 2 == 1 then
        -- A physical column address covers 12 pixels. Include the rest of each edge group.
        local first, last = top // 12, (bottom - 1) // 12
        local source = st7305.snapshot_rows(first * 12, (last + 1) * 12)
        local data
        if cache and cache.source == source and cache.rotation == rotation then
            data = cache.data
        else
            data = turn_landscape(source, last - first + 1)
            if rotation == 3 then data = data:reverse():gsub(".", reverse_bits) end
            if cache then cache.source, cache.rotation, cache.data = source, rotation, data end
        end
        if rotation == 1 then
            flush_window(0x2A - last, 0x2A - first, 0, panel_h // 2 - 1, data)
        else
            flush_window(0x12 + first, 0x12 + last, 0, panel_h // 2 - 1, data)
        end
    else
        local first, last = top // 2, (bottom - 1) // 2
        local data = st7305.snapshot_rows(top, bottom)
        if rotation == 2 then
            local last_pair = panel_h // 2 - 1
            first, last = last_pair - last, last_pair - first
            data = data:reverse():gsub(".", reverse_bits)
        end
        flush_window(0x12, 0x2A, first, last, data)
    end
end

function st7305.flush()
    st7305.flush_rows(0, H)
end

---------------------------------------------------------------------------
-- 绘图
---------------------------------------------------------------------------

--- 清屏
-- @param black true=全黑, false/nil=全白
function st7305.clear(black)
    if not buf then return end
    buf:set(0, black and 0xFF or 0x00, FB_SIZE)
end

function st7305.new_frame_buffer()
    return zbuff.create(FB_SIZE, 0x00)
end

function st7305.with_frame_buffer(frame, render)
    local original = buf
    buf = frame
    local ok, err = pcall(render)
    buf = original
    if not ok then error(err) end
end

function st7305.snapshot()
    return fb_to_str()
end

function st7305.restore(frame)
    buf:copy(0, frame)
end

function st7305.copy_frame_rows(frame, source_y, target_y, height)
    if not buf or #frame ~= FB_SIZE or height <= 0 or source_y < 0 or target_y < 0
        or source_y + height > H or target_y + height > H
        or (source_y | target_y | height) & 1 ~= 0 then return false end
    local first = source_y // 2 * BPL + 1
    buf:copy(target_y // 2 * BPL, frame:sub(first, first + height // 2 * BPL - 1))
    return true
end

--- 画点
function st7305.pixel(x, y, color)
    if not ready or x < 0 or y < 0 or x >= W or y >= H then return end
    local idx = (y // 2) * BPL + (x // 4)
    local m = 1 << (7 - (x & 3) * 2 - (y & 1))
    local v = buf[idx]
    if color and color ~= 0 then
        buf[idx] = v | m
    else
        buf[idx] = v & (0xFF - m)
    end
end

local function write_masked(index, mask, black)
    if mask == 0xFF then
        buf[index] = black and 0xFF or 0x00
    elseif black then
        buf[index] = buf[index] | mask
    else
        buf[index] = buf[index] & (0xFF - mask)
    end
end

local function fill_half_span(offset, count, pixels, black)
    if count < 8 or not buf.query then
        for i = offset, offset + count - 1 do write_masked(i, pixels, black) end
        return
    end

    local bytes = buf:query(offset, count)
    if type(bytes) ~= "string" or #bytes ~= count then
        for i = offset, offset + count - 1 do write_masked(i, pixels, black) end
        return
    end
    local bits = pixels == 0xAA and 0xAAAAAAAAAAAAAAAA or 0x5555555555555555
    local parts = {}
    for start = 1, count, 8 do
        local width = math.min(8, count - start + 1)
        local format = "I" .. width
        local word = string.unpack(format, bytes, start)
        local mask = width == 8 and bits or bits & ((1 << (width * 8)) - 1)
        parts[#parts + 1] = string.pack(format, black and (word | mask) or (word & ~mask))
    end
    buf:copy(offset, table.concat(parts))
end

--- 填充矩形。完整的两行四列像素直接写显存字节，边缘保留原像素。
function st7305.fill(x, y, w, h, color)
    if not ready then return end
    local x0, y0 = math.max(0, x), math.max(0, y)
    local x1, y1 = math.min(W, x + w), math.min(H, y + h)
    if x0 >= x1 or y0 >= y1 then return end
    local black = color and color ~= 0
    if x0 == 0 and x1 == W and y0 % 2 == 0 and y1 % 2 == 0 then
        buf:set(y0 // 2 * BPL, black and 0xFF or 0x00, (y1 - y0) // 2 * BPL)
        return
    end
    local first, last = x0 // 4, (x1 - 1) // 4
    local left = EXP[0x0F >> (x0 & 3)]
    local right = EXP[(0x0F << ((-x1) & 3)) & 0x0F]
    local left_mask, right_mask = left.even | left.odd, right.even | right.odd
    for pair = y0 // 2, (y1 - 1) // 2 do
        local pixels = (y0 <= pair * 2 and 0xAA or 0) | (y1 > pair * 2 + 1 and 0x55 or 0)
        local base = pair * BPL
        if first == last then
            write_masked(base + first, pixels & left_mask & right_mask, black)
        else
            write_masked(base + first, pixels & left_mask, black)
            if last - first > 1 then
                if pixels == 0xFF then
                    buf:set(base + first + 1, black and 0xFF or 0x00, last - first - 1)
                else
                    fill_half_span(base + first + 1, last - first - 1, pixels, black)
                end
            end
            write_masked(base + last, pixels & right_mask, black)
        end
    end
end

--- 画横线
function st7305.hline(x, y, len, color)
    st7305.fill(x, y, len, 1, color)
end

--- 画竖线
function st7305.vline(x, y, len, color)
    st7305.fill(x, y, 1, len, color)
end

--- 画直线 (Bresenham)
function st7305.line(x0, y0, x1, y1, color)
    local dx = math.abs(x1 - x0)
    local dy = -math.abs(y1 - y0)
    local sx = x0 < x1 and 1 or -1
    local sy = y0 < y1 and 1 or -1
    local err = dx + dy
    while true do
        st7305.pixel(x0, y0, color)
        if x0 == x1 and y0 == y1 then break end
        local e2 = err * 2
        if e2 >= dy then err = err + dy; x0 = x0 + sx end
        if e2 <= dx then err = err + dx; y0 = y0 + sy end
    end
end

--- 画矩形边框
function st7305.rect(x, y, w, h, color)
    st7305.hline(x, y, w, color)
    st7305.hline(x, y + h - 1, w, color)
    st7305.vline(x, y, h, color)
    st7305.vline(x + w - 1, y, h, color)
end

--- 显示 ASCII 字符串 (8x16 字库)
-- @param s     要显示的字符串
-- @param x,y   坐标, x 会向下对齐到 4 的倍数
-- @param color 1/true=黑, 0/nil=白
-- @param scale 缩放倍数, 默认 1
-- @param glyph 可选的 8x16 字形读取函数
function st7305.text(s, x, y, color, scale, glyph)
    if not ready then return end
    scale = scale or 1
    glyph = glyph or ascii_glyph
    local on = color and color ~= 0
    if scale == 1 then
        if x < 0 then x = 0 end
        x = x - (x & 3)
        for i = 1, #s do
            local g = glyph(s:byte(i))
            local bi = x // 4
            if bi >= 0 and bi + 1 < BPL then
                for row = 0, 15 do
                    local yy = y + row
                    if yy >= 0 and yy < H then
                        local bits = g:byte(row + 1)
                        if bits ~= 0 then
                            local idx = (yy // 2) * BPL + bi
                            local odd = yy & 1
                            local e1 = EXP[bits >> 4]
                            local e2 = EXP[bits & 0x0F]
                            local b1 = odd == 1 and e1.odd or e1.even
                            local b2 = odd == 1 and e2.odd or e2.even
                            local v1, v2 = buf[idx], buf[idx + 1]
                            if on then
                                buf[idx] = v1 | b1
                                buf[idx + 1] = v2 | b2
                            else
                                buf[idx] = v1 & (0xFF - b1)
                                buf[idx + 1] = v2 & (0xFF - b2)
                            end
                        end
                    end
                end
            end
            x = x + 8
        end
    else
        for i = 1, #s do
            local g = glyph(s:byte(i))
            for row = 0, 15 do
                local bits = g:byte(row + 1)
                if bits ~= 0 then
                    for col = 0, 7 do
                        if bits & (0x80 >> col) ~= 0 then
                            st7305.fill(x + col * scale, y + row * scale, scale, scale, color)
                        end
                    end
                end
            end
            x = x + 8 * scale
        end
    end
end

--- 显示单色位图 (每行按字节对齐, 高位在左)
-- @param data string 位图数据, 长度 = h * ceil(w/8)
function st7305.bitmap(data, x, y, w, h, color)
    if not ready then return end
    local x0, y0 = math.max(0, x), math.max(0, y)
    local x1, y1 = math.min(W, x + w), math.min(H, y + h)
    if x0 >= x1 or y0 >= y1 then return end
    local stride = (w + 7) // 8
    local first, last = x0 // 4, (x1 - 1) // 4
    local left_mask = 0x0F >> (x0 & 3)
    local right_mask = (0x0F << ((-x1) & 3)) & 0x0F
    local black = color and color ~= 0
    for yy = y0, y1 - 1 do
        local source_row = (yy - y) * stride
        local dest_row = (yy // 2) * BPL
        local odd = yy & 1 ~= 0
        for block = first, last do
            local source_bit = block * 4 - x
            local byte_index, shift = source_bit // 8, source_bit & 7
            local byte = byte_index >= 0 and (data:byte(source_row + byte_index + 1) or 0) or 0
            local nibble
            if shift <= 4 then
                nibble = (byte >> (4 - shift)) & 0x0F
            else
                local next_byte = byte_index + 1 < stride and (data:byte(source_row + byte_index + 2) or 0) or 0
                nibble = (((byte << 8) | next_byte) >> (12 - shift)) & 0x0F
            end
            if block == first then nibble = nibble & left_mask end
            if block == last then nibble = nibble & right_mask end
            if nibble ~= 0 then
                local mapped = EXP[nibble]
                write_masked(dest_row + block, odd and mapped.odd or mapped.even, black)
            end
        end
    end
end

local function glyph_row(data, row, h, stride)
    if row < 0 or row >= h then return 0 end
    local start = row * stride + 1
    local a, b, c = data:byte(start, start + stride - 1)
    return (EXPAND[a or 0] << 32) | (EXPAND[b or 0] << 16) | EXPAND[c or 0]
end

local function packed_glyph(data, w, h, x_phase, y_phase)
    local key = string.char(w, h, x_phase, y_phase) .. data
    if glyph_cache[key] then return glyph_cache[key] end
    local rows = {}
    local stride = (w + 7) // 8
    local width = (x_phase + w + 3) // 4
    local tail = (x_phase + w) & 3 ~= 0
    local tail_mask = (1 << ((width * 4 - x_phase - w) * 2)) - 1
    for pair = 0, (h + y_phase - 1) // 2 do
        local even = glyph_row(data, pair * 2 - y_phase, h, stride)
        local odd = glyph_row(data, pair * 2 + 1 - y_phase, h, stride)
        local word = (even | (odd >> 1)) >> (x_phase * 2)
        -- Widths up to 20 pixels occupy at most six bytes after alignment.
        word = word >> ((6 - width) * 8)
        rows[pair + 1] = string.pack(">I8", word & ~tail_mask):sub(9 - width)
    end
    local glyph = { rows = rows, head = x_phase ~= 0, tail = tail }
    if glyph_order[glyph_slot] then glyph_cache[glyph_order[glyph_slot]] = nil end
    glyph_order[glyph_slot], glyph_cache[key] = key, glyph
    glyph_slot = glyph_slot % 768 + 1
    return glyph
end

local function combine_glyph_row(glyphs, pair)
    local parts, carry = {}, nil
    for _, glyph in ipairs(glyphs) do
        local row = glyph.rows[pair]
        local first, last = 1, #row
        if glyph.head then
            parts[#parts + 1] = string.char((carry or 0) | row:byte(1))
            first = 2
        end
        if glyph.tail then
            carry, last = row:byte(-1), last - 1
        else
            carry = nil
        end
        if first <= last then parts[#parts + 1] = row:sub(first, last) end
    end
    if carry then parts[#parts + 1] = string.char(carry) end
    return table.concat(parts)
end

local function copy_text_row(offset, row, parity, left, right)
    local count = #row
    if parity == 0xFF and count > 1 then
        local first = left ~= 0xFF and ((buf[offset] & ~left) | (row:byte(1) & left))
        local last = right ~= 0xFF and ((buf[offset + count - 1] & ~right) | (row:byte(-1) & right))
        buf:copy(offset, row)
        if first then buf[offset] = first end
        if last then buf[offset + count - 1] = last end
        return
    end
    for i = 1, count do
        local mask = parity & (i == 1 and left or 0xFF) & (i == count and right or 0xFF)
        local index = offset + i - 1
        buf[index] = (buf[index] & ~mask) | (row:byte(i) & mask)
    end
end

--- 绘制一行等高的字形，单个字形和整行均按屏幕原生格式组合。
-- 调用方先准备统一的文字背景，行外像素保留。
function st7305.bitmap_line(items, x, y, h, color)
    if not ready or x < 0 or y < 0 or y + h > H or h < 1 or #items == 0 then return false end
    local glyphs, last_x = {}, x
    local y_phase = y & 1
    for _, item in ipairs(items) do
        if item.width < 4 or item.width > 20 or last_x + item.width > W then return false end
        glyphs[#glyphs + 1] = packed_glyph(item.data, item.width, h, last_x & 3, y_phase)
        last_x = last_x + item.width
    end
    local left = EXP[0x0F >> (x & 3)]
    local right = EXP[(0x0F << ((-last_x) & 3)) & 0x0F]
    local left_mask, right_mask = left.even | left.odd, right.even | right.odd
    local black = color and color ~= 0
    for pair = 1, (h + y_phase + 1) // 2 do
        local first_y = (y // 2 + pair - 1) * 2
        local parity = (first_y >= y and 0xAA or 0) | (first_y + 1 < y + h and 0x55 or 0)
        local bytes = combine_glyph_row(glyphs, pair)
        if not black then bytes = bytes:gsub(".", INVERSE) end
        copy_text_row((first_y // 2) * BPL + x // 4, bytes, parity, left_mask, right_mask)
    end
    return true
end

local function native_panel_row(items, parts, pair)
    for index, item in ipairs(items) do
        local stride = item.width // 4
        local start = pair * stride + 1
        parts[index] = item.data:sub(start, start + stride - 1)
    end
    return table.concat(parts)
end

local function native_line_plan(items, x)
    local last_x, aligned = x, (x & 3) == 0
    for _, item in ipairs(items) do
        aligned = aligned and item.width & 3 == 0
        last_x = last_x + item.width
    end
    if aligned then return nil, last_x, true end
    local plan = {}
    local right = x
    for index, item in ipairs(items) do
        local phase = right & 3
        local stride = (item.width + 3) // 4
        local end_x = right + item.width
        local width = (phase + item.width + 3) // 4
        local tail = end_x & 3 ~= 0
        local emitted = width - (tail and 1 or 0)
        plan[index] = {
            data = item.data, stride = stride, take = ">I" .. stride,
            shift = phase * 2, extend = (width - stride) * 8,
            prefix = (width - 1) * 8, tail = tail,
            put = emitted > 0 and (">I" .. emitted),
            aligned = phase == 0 and not tail,
        }
        right = end_x
    end
    return plan, right, false
end

local function mixed_panel_row(plan, parts, pair)
    local count, carry = 0, 0
    for _, item in ipairs(plan) do
        local start = pair * item.stride + 1
        if item.aligned then
            count = count + 1
            parts[count] = item.data:sub(start, start + item.stride - 1)
        else
            local bits = string.unpack(item.take, item.data, start)
            local word = ((bits << item.extend) >> item.shift) | (carry << item.prefix)
            carry = item.tail and (word & 0xFF) or 0
            if item.put then
                count = count + 1
                parts[count] = string.pack(item.put, item.tail and (word >> 8) or word)
            end
        end
    end
    if plan[#plan].tail then
        count = count + 1
        parts[count] = string.char(carry)
    end
    return table.concat(parts, "", 1, count)
end

local function odd_panel_row(previous, current, count)
    local parts = {}
    for start = 1, count, 8 do
        local format = "I" .. math.min(8, count - start + 1)
        local even = previous and string.unpack(format, previous, start) or 0
        local odd = current and string.unpack(format, current, start) or 0
        local word = ((even & 0x5555555555555555) << 1) | ((odd & 0xAAAAAAAAAAAAAAAA) >> 1)
        parts[#parts + 1] = string.pack(format, word)
    end
    return table.concat(parts)
end

function st7305.prepare_native_line(items, x, y, color, height)
    if not ready or #items == 0 then return end
    local plan, last_x, direct = native_line_plan(items, x)
    local left = EXP[0x0F >> (x & 3)]
    local right = EXP[(0x0F << ((-last_x) & 3)) & 0x0F]
    return {
        pairs = height // 2, pair = 0, parts = {}, odd = y % 2 ~= 0,
        offset = (y // 2) * BPL + x // 4, color = color, direct = direct,
        left = left.even | left.odd, right = right.even | right.odd,
        render = direct and native_panel_row or mixed_panel_row, source = direct and items or plan,
    }
end

function st7305.draw_native_rows(job, limit)
    local last = job.pairs - (job.odd and 0 or 1)
    local stop = math.min(last, job.pair + limit - 1)
    for pair = job.pair, stop do
        local parity, row = 0xFF
        if job.odd then
            local current = pair < job.pairs and job.render(job.source, job.parts, pair) or nil
            job.count = job.count or #current
            row = odd_panel_row(job.previous, current, job.count)
            parity = pair == 0 and 0x55 or (pair == last and 0xAA or 0xFF)
            job.previous = current
        else
            row = job.render(job.source, job.parts, pair)
        end
        if not job.color then row = row:gsub(".", INVERSE) end
        local offset = job.offset + pair * BPL
        if job.direct and parity == 0xFF then
            buf:copy(offset, row)
        else
            copy_text_row(offset, row, parity, job.left, job.right)
        end
    end
    job.pair = stop + 1
    return job.pair > last
end

function st7305.native_bitmap_line(items, x, y, color, height)
    local h = height or 16
    if ready and #items > 0 and h == 16 and (x & 3) == 0 and (y & 1) == 0 then
        local aligned = true
        for _, item in ipairs(items) do
            if item.width & 3 ~= 0 then aligned = false break end
        end
        if aligned then
            local parts, offset = {}, y // 2 * BPL + x // 4
            for pair = 0, 7 do
                local row = native_panel_row(items, parts, pair)
                if not color then row = row:gsub(".", INVERSE) end
                buf:copy(offset + pair * BPL, row)
            end
            return
        end
    end
    local job = st7305.prepare_native_line(items, x, y, color, h)
    if job then st7305.draw_native_rows(job, h // 2 + 1) end
end

local function qr_module_row(matrix, row, phase, scale, count)
    local bytes = {}
    for i = 1, count do bytes[i] = 0 end
    if row > 0 then
        for column, cells in ipairs(matrix) do
            if cells[row] > 0 then
                local start = phase + (column - 1) * scale
                local finish = start + scale
                local first, last = start // 4, (finish - 1) // 4
                local left = 0x0F >> (start & 3)
                local right = (0x0F << ((-finish) & 3)) & 0x0F
                for block = first, last do
                    local mask = (block == first and left or 0x0F) & (block == last and right or 0x0F)
                    bytes[block + 1] = bytes[block + 1] | EXP[mask].even
                end
            end
        end
    end
    return string.char(table.unpack(bytes))
end

function st7305.qr_bitmap(matrix, x, y, scale)
    if not ready then return end
    local side, phase = #matrix * scale, x & 3
    local count = (phase + side + 3) // 4
    local left = EXP[0x0F >> phase]
    local right = EXP[(0x0F << ((-x - side) & 3)) & 0x0F]
    local rows, pairs = {}, {}
    for row = 0, #matrix do rows[row] = qr_module_row(matrix, row, phase, scale, count) end
    local finish = y + side
    for pair = y // 2, (finish - 1) // 2 do
        local first_y = pair * 2
        local top = first_y >= y and ((first_y - y) // scale + 1) or 0
        local bottom = first_y + 1 < finish and ((first_y + 1 - y) // scale + 1) or 0
        local key = (top << 8) | bottom
        if not pairs[key] then
            local parts = {}
            for start = 1, count, 8 do
                local format = "I" .. math.min(8, count - start + 1)
                local a = string.unpack(format, rows[top], start)
                local b = string.unpack(format, rows[bottom], start)
                parts[#parts + 1] = string.pack(format, a | (b >> 1))
            end
            pairs[key] = table.concat(parts)
        end
        local parity = (top > 0 and 0xAA or 0) | (bottom > 0 and 0x55 or 0)
        copy_text_row(pair * BPL + x // 4, pairs[key], parity, left.even | left.odd, right.even | right.odd)
    end
end

-- ST7305 §7.12 specifies the source voltage and settling sequence in each direction.
function st7305.set_low_refresh(enabled)
    if not ready or sleep_at or low_refresh == enabled then return end
    if not enabled then
        cmd(0x38)
        sys.wait(300)
    end
    for _, setting in ipairs(enabled and lpm_voltages or hpm_voltages) do
        cmd(setting[1], to_bytes(setting[2]))
    end
    cmd(0xC9, string.char(0))
    sys.wait(20)
    if enabled then
        cmd(0x39)
        sys.wait(100)
    end
    low_refresh = enabled
end

-- 在 task 中调用。ST7305 §7.11 要求从 LPM 先切到 HPM 再停扫。
function st7305.sleep()
    if not ready or sleep_at then return end
    if low_refresh then
        cmd(0x38)
        sys.wait(300)
    end
    cmd(0x10)
    sleep_at = mcu.ticks()
end

function st7305.is_sleeping()
    return sleep_at ~= nil
end

-- 在 task 中调用，返回后可继续写屏。
function st7305.wakeup()
    if not sleep_at then return end
    -- ST7305 §7.11: allow at least 100 ms between sleep transitions.
    local elapsed = mcu.ticks() - sleep_at
    if elapsed < 100 then sys.wait(100 - math.max(0, elapsed)) end
    cmd(0x11)
    sys.wait(120)
    if low_refresh then
        cmd(0x39)
        sys.wait(100)
    end
    sleep_at = nil
end

---------------------------------------------------------------------------
-- 中文显示 (16x16, 数据已按 ST7305 显存格式打包)
---------------------------------------------------------------------------

-- 简单 UTF-8 解析: 返回一个字符和下一个位置
local function utf8_next(s, i)
    local c = s:byte(i)
    if not c then return nil end
    if c < 0x80 then return string.char(c), i + 1 end
    if c < 0xE0 then return s:sub(i, i + 1), i + 2 end
    return s:sub(i, i + 2), i + 3
end

--- 显示含中文的字符串 (16x16), x 会自动对齐到 4 的倍数, y 对齐到偶数
-- @param s     UTF-8 字符串 (中文/英文/数字均可)
-- @param x,y   坐标
-- @param color true=黑 false=白
function st7305.text_cn(s, x, y, color)
    if not ready then return end
    x = x - (x & 3)
    y = y - (y & 1)
    local on = color and color ~= 0
    local i, n = 1, #s
    while i <= n do
        local ch, ni = utf8_next(s, i)
        i = ni
        local g = chinese_glyph(ch)
        if g then
            for rg = 0, 7 do
                local base = ((y >> 1) + rg) * BPL + (x >> 2)
                for cg = 0, 3 do
                    local b = g:byte(rg * 4 + cg + 1)
                    if b ~= 0 then
                        local idx = base + cg
                        if idx >= 0 and idx < FB_SIZE then
                            local v = buf[idx]
                            if on then buf[idx] = v | b else buf[idx] = v & (0xFF - b) end
                        end
                    end
                end
            end
        end
        x = x + 16
    end
end

--- 显示一行居中的中文
function st7305.text_cn_center(s, y, color)
    st7305.text_cn(s, (W - #s * 8) // 2, y, color)
end

---------------------------------------------------------------------------
-- 图案绘制
---------------------------------------------------------------------------

--- 画圆 (Bresenham, 只画轮廓)
function st7305.circle(cx, cy, r, color)
    local x, y, d = 0, r, 3 - 2 * r
    while x <= y do
        st7305.pixel(cx + x, cy + y, color)
        st7305.pixel(cx - x, cy + y, color)
        st7305.pixel(cx + x, cy - y, color)
        st7305.pixel(cx - x, cy - y, color)
        st7305.pixel(cx + y, cy + x, color)
        st7305.pixel(cx - y, cy + x, color)
        st7305.pixel(cx + y, cy - x, color)
        st7305.pixel(cx - y, cy - x, color)
        if d < 0 then
            d = d + 4 * x + 6
            x = x + 1
        else
            d = d + 4 * (x - y) + 10
            x = x + 1
            y = y - 1
        end
    end
end

--- 填充圆
function st7305.fill_circle(cx, cy, r, color)
    local y = -r
    while y <= r do
        local dx = math.floor(math.sqrt(r * r - y * y))
        st7305.fill(cx - dx, cy + y, dx * 2 + 1, 1, color)
        y = y + 1
    end
end

--- 画三角形 (空心)
function st7305.triangle(x0, y0, x1, y1, x2, y2, color)
    st7305.line(x0, y0, x1, y1, color)
    st7305.line(x1, y1, x2, y2, color)
    st7305.line(x2, y2, x0, y0, color)
end

--- 棋盘格
function st7305.checkerboard(x, y, w, h, cell, color)
    local on = color and color ~= 0
    local rows = math.floor(h / cell)
    local cols = math.floor(w / cell)
    for r = 0, rows - 1 do
        for c = 0, cols - 1 do
            if (r + c) & 1 == 0 then
                st7305.fill(x + c * cell, y + r * cell, cell, cell, on)
            end
        end
    end
end

--- 进度条
function st7305.progress(x, y, w, h, pct, color)
    st7305.rect(x, y, w, h, color)
    local fw = math.floor((w - 4) * pct / 100)
    if fw > 0 then st7305.fill(x + 2, y + 2, fw, h - 4, color) end
end

--- 电池图标
function st7305.icon_battery(x, y, level, color)
    st7305.progress(x, y, 22, 11, math.max(0, math.min(level or 0, 100)), color)
    st7305.fill(x + 22, y + 3, 2, 5, color)
end

--- 信号图标
function st7305.icon_signal(x, y, level, color)
    for i = 1, 4 do
        local h = i * 3
        if i <= level then
            st7305.fill(x + (i - 1) * 5, y + 12 - h, 3, h, color)
        else
            st7305.vline(x + (i - 1) * 5, y + 12 - h, h, color)
        end
    end
end

--- 天气图标 (晴/多云/雨)
function st7305.icon_weather(x, y, kind, color)
    if kind == "sun" then
        st7305.circle(x + 12, y + 12, 6, color)
        for a = 0, 7 do
            local ang = a * math.pi / 4
            local x1 = x + 12 + math.floor(9 * math.cos(ang))
            local y1 = y + 12 + math.floor(9 * math.sin(ang))
            local x2 = x + 12 + math.floor(13 * math.cos(ang))
            local y2 = y + 12 + math.floor(13 * math.sin(ang))
            st7305.line(x1, y1, x2, y2, color)
        end
    elseif kind == "cloud" then
        st7305.circle(x + 9, y + 14, 6, color)
        st7305.circle(x + 17, y + 11, 8, color)
        st7305.fill(x + 4, y + 14, 20, 7, false)
        st7305.hline(x + 4, y + 18, 20, color)
    elseif kind == "rain" then
        st7305.circle(x + 9, y + 9, 5, color)
        st7305.circle(x + 17, y + 8, 7, color)
        st7305.hline(x + 5, y + 13, 18, color)
        for i = 0, 4 do
            st7305.line(x + 6 + i * 4, y + 16, x + 4 + i * 4, y + 21, color)
        end
    end
end

--- 波形图
function st7305.wave(x, y, w, h, color)
    local mid = y + h // 2
    for i = 0, w - 1 do
        local v = math.sin(i * 0.12) * 0.7 + math.sin(i * 0.05) * 0.3
        local py = mid - math.floor(v * h / 2)
        st7305.pixel(x + i, py, color)
        st7305.pixel(x + i, mid, color)
    end
end

--- 按钮 (带边框和文字)
function st7305.button(x, y, w, h, label, selected, color)
    if selected then
        st7305.fill(x, y, w, h, color)
        st7305.text_cn(label, x + (w - #label * 8) // 2, y + (h - 16) // 2, not color)
    else
        st7305.rect(x, y, w, h, color)
        st7305.text_cn(label, x + (w - #label * 8) // 2, y + (h - 16) // 2, color)
    end
end

--- 椭圆
function st7305.ellipse(cx, cy, rx, ry, color)
    for deg = 0, 360 do
        local a = deg * math.pi / 180
        st7305.pixel(cx + math.floor(rx * math.cos(a)), cy + math.floor(ry * math.sin(a)), color)
    end
end

--- 菱形
function st7305.diamond(cx, cy, r, color)
    st7305.line(cx, cy - r, cx + r, cy, color)
    st7305.line(cx + r, cy, cx, cy + r, color)
    st7305.line(cx, cy + r, cx - r, cy, color)
    st7305.line(cx - r, cy, cx, cy - r, color)
end

--- 五角星
function st7305.star(cx, cy, r, color)
    local pts = {}
    for i = 0, 9 do
        local a = (i * 36 - 90) * math.pi / 180
        local rr = (i % 2 == 0) and r or (r * 0.4)
        pts[#pts + 1] = { cx + math.floor(rr * math.cos(a)), cy + math.floor(rr * math.sin(a)) }
    end
    for i = 1, 10 do
        local p1 = pts[i]
        local p2 = pts[i % 10 + 1]
        st7305.line(p1[1], p1[2], p2[1], p2[2], color)
    end
end

--- 心形
function st7305.heart(cx, cy, size, color)
    for deg = 0, 360 do
        local a = deg * math.pi / 180
        local x = 16 * math.sin(a) ^ 3
        local y = 13 * math.cos(a) - 5 * math.cos(2 * a) - 2 * math.cos(3 * a) - math.cos(4 * a)
        st7305.pixel(cx + math.floor(x * size / 16), cy - math.floor(y * size / 16), color)
    end
end

--- 网格
function st7305.grid(x, y, w, h, step, color)
    local i = x
    while i <= x + w do st7305.vline(i, y, h, color); i = i + step end
    i = y
    while i <= y + h do st7305.hline(x, i, w, color); i = i + step end
end

--- 直方图
function st7305.bars(x, y, w, h, values, color)
    local n = #values
    local bw = math.floor(w / n)
    for i = 1, n do
        local bh = math.floor(h * values[i] / 100)
        st7305.rect(x + (i - 1) * bw, y + h - bh, bw - 2, bh, color)
    end
end

--- 时钟表盘 (带指针)
function st7305.clock(cx, cy, r, hour, minute, color)
    st7305.circle(cx, cy, r, color)
    for i = 0, 11 do
        local a = (i * 30 - 90) * math.pi / 180
        st7305.line(cx + math.floor((r - 6) * math.cos(a)), cy + math.floor((r - 6) * math.sin(a)),
                    cx + math.floor(r * math.cos(a)), cy + math.floor(r * math.sin(a)), color)
    end
    local ha = ((hour % 12) * 30 - 90) * math.pi / 180
    local ma = (minute * 6 - 90) * math.pi / 180
    st7305.line(cx, cy, cx + math.floor(r * 0.5 * math.cos(ha)), cy + math.floor(r * 0.5 * math.sin(ha)), color)
    st7305.line(cx, cy, cx + math.floor(r * 0.75 * math.cos(ma)), cy + math.floor(r * 0.75 * math.sin(ma)), color)
    st7305.fill_circle(cx, cy, 2, color)
end

--- 虚线
function st7305.dashed(x0, y0, x1, y1, color)
    local dx, dy = x1 - x0, y1 - y0
    local steps = math.max(math.abs(dx), math.abs(dy))
    for i = 0, steps, 8 do
        local t = i / steps
        st7305.pixel(x0 + math.floor(dx * t), y0 + math.floor(dy * t), color)
        st7305.pixel(x0 + math.floor(dx * math.min(t + 1 / steps, 1)), y0 + math.floor(dy * math.min(t + 1 / steps, 1)), color)
    end
end

return st7305
