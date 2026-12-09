-- IST7601 多级色彩驱动，当前硬件适配 Air8902 V0 和 HINK-T037A02-A1。
-- 适用于固定 25 档波形的 Fast 双相静态整屏刷新。调用期间独占屏幕及 SPI0。
local sys = require("sys")
local M = {}

local SPI_ID, SPI_HZ = 0, 20000000
local PIN_CS, PIN_MOSI, PIN_DC, PIN_CLK = 8, 9, 10, 11
local PIN_RST, PIN_BUSY, PIN_EN = 2, 1, 22
local PANEL_SIGNALS = { PIN_CS, PIN_MOSI, PIN_DC, PIN_CLK, PIN_RST, PIN_BUSY }

local PHASE_BYTES = 720 * 480 // 2
local BLOCK_BYTES = 2880
local BLOCKS_PER_PHASE = PHASE_BYTES // BLOCK_BYTES
local FAST_BYTES = 2 * PHASE_BYTES
local BUSY_START_TIMEOUT_MS, BUSY_TIMEOUT_MS = 1000, 60000

local active = false

local function decode_lut(hex)
    local compact = hex:gsub("%s", "")
    return (compact:gsub("..", function(pair)
        return string.char(tonumber(pair, 16))
    end))
end

-- 来自 A02-color-kit，每套 LUT 为 799 字节。
local full_clear = decode_lut([[
    00000000000000eff3ff7d7dfffdefffffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffef
    bbff7d7dfffdefffffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffefbbff7d7dfffdefff
    ffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffefbbff7d7dfffdefffffefffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffefbbff7d7dfffdefffffefffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffefbbff7d7dfffdefffffefffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffefbbff7d7dfffdefffffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffef
    bbff7d7dfffdefffffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffefbbff7d7dfffdefff
    ffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
]])

local fast_color_phase1 = decode_lut([[
    00000000000000eff3ffef6dffef24ffffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffef
    bbbaef7fffefeffdffefefbbfb7fafffef7fbfffefeff7f7efbfff3feffeffefeff7ff6fffffefffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffefbbbaef7fffef2f7f
    ffefeffc9fef2fffef6f7fffefeffcdfef2fffef3fefff6fefdfd73f3fffefedffffefffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffefbbbaef7fffef2f7fffef7ffc9fef2fff
    ef6f7fffefeffcdfef2fffef3fefff6fefdfff3f7fffefffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffefbbbbef7fffefbfafffefbffcf7effdffef7fffffefeffcf7
    ef2fffef6f7fffefeff7ff6f6fffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffefbbbbef7fffef2f7fffef6ffdf7ef7dffef7fffffefeffcf7ef2fffef6f6fffef
    eff7ff6f2fffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffefbbbbef6dffef7fafffbfefb9b9efbfffafefedffefffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffef
    bbfbbffdffef7fefffefeff7fbbfefffef7fefff7fefd5be6fbfffefef6fffefefb9fdbfefffefbf3fffefeff3bbefbf
    ffef3fefffefefbdd76f7fffef3fffffefffffffffffffffffffffffffffffffffffffffffffffefbbb9efafff7f7f7d
    ff6feffbfbbfefff7fedfdffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
]])

local fast_color_phase2 = decode_lut([[
    00000000000000effffffdffffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffef
    f7ff3f7fffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeff3ff3f7fffefffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffefd7ff6fafffefffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffeffffffdffffefffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffefdfff6fafffefffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffefdbffaf6fffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffef
    fbff7f3fffefffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffbffbfbfffefffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
    ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
]])

local fast_waves = { fast_color_phase1, fast_color_phase2 }
local clear_block = string.rep("\0", BLOCK_BYTES)
local swapped_nibbles = {}
for byte = 0, 255 do
    swapped_nibbles[string.char(byte)] = string.char(((byte & 0x0F) << 4) | (byte >> 4))
end

-- 在 sys.taskInit 的任务中调用。path 指向无头的 345600 字节 Fast BIN。
-- 成功返回 true，失败返回 nil 和错误信息。
function M.showFile(path, mode)
    if mode ~= nil and mode ~= "fast" then return nil, "unsupported color mode" end
    if type(path) ~= "string" or path == "" then return nil, "invalid file path" end
    if active then return nil, "display busy" end

    local file, open_err = io.open(path, "rb")
    if not file then return nil, open_err end

    active = true
    local device, reset, set_power
    local ok, err = pcall(function()
        local size = assert(file:seek("end"))
        assert(size == FAST_BYTES, "invalid Fast BIN size: " .. size)

        set_power = assert(gpio.setup(PIN_EN, 0), "panel power GPIO setup failed")
        set_power(1)
        sys.wait(30)

        -- 先初始化 SPI0，再将其 MISO 所在的 GPIO10 配置为屏幕 DC。
        device = assert(spi.deviceSetup(SPI_ID, PIN_CS, 0, 0, 8, SPI_HZ, spi.MSB, 1, 0),
            "SPI setup failed")
        local dc = assert(gpio.setup(PIN_DC, 1), "DC GPIO setup failed")
        reset = assert(gpio.setup(PIN_RST, 1), "RESET GPIO setup failed")
        local busy = assert(gpio.setup(PIN_BUSY, nil), "BUSY GPIO setup failed")
        local ticks_per_ms = mcu.hz() / 1000

        local function send(level, bytes)
            dc(level)
            assert(device:send(bytes) == #bytes, "SPI short write")
        end

        local function cmd(op, data)
            send(0, string.char(op))
            if data then send(1, data) end
        end

        local function wait_busy(level, timeout_ms)
            local started = mcu.ticks()
            local timeout_ticks = ticks_per_ms * timeout_ms
            while busy() ~= level do
                local elapsed = (mcu.ticks() - started) & 0xffffffff
                assert(elapsed < timeout_ticks, "BUSY timeout waiting for level " .. level)
                sys.wait(1)
            end
        end

        local function cycle(op, data)
            cmd(op, data)
            wait_busy(0, BUSY_START_TIMEOUT_MS)
            wait_busy(1, BUSY_TIMEOUT_MS)
            sys.wait(10)
        end

        local function load_wave(wave)
            cmd(0x00, "\x0F")
            send(1, "\xA9")
            cmd(0x20, wave)
        end

        for _ = 1, 2 do
            reset(0)
            sys.wait(20)
            reset(1)
            sys.wait(10)
        end
        wait_busy(1, BUSY_TIMEOUT_MS)
        cmd(0xE9, "\x01")
        sys.wait(10)
        wait_busy(1, BUSY_TIMEOUT_MS)
        cmd(0x30, "\x04")
        cmd(0x41, "\x00")
        cmd(0xE0, "\x02")
        cmd(0xE6, "\x19")

        load_wave(full_clear)
        cmd(0x10)
        for _ = 1, BLOCKS_PER_PHASE do send(1, clear_block) end
        cycle(0x04)
        cycle(0x12, "\x00")
        cycle(0x02, "\x00")

        for phase, wave in ipairs(fast_waves) do
            load_wave(wave)
            cmd(0x10)
            -- 每相倒序读取，块内反转字节并交换半字节，使 Fast 与六色全刷的朝向一致。
            local phase_end = phase * PHASE_BYTES
            for block = 1, BLOCKS_PER_PHASE do
                local offset = phase_end - block * BLOCK_BYTES
                assert(file:seek("set", offset) == offset, "cannot seek to Fast block")
                local bytes = file:read(BLOCK_BYTES)
                assert(bytes and #bytes == BLOCK_BYTES, "incomplete Fast BIN")
                send(1, (bytes:reverse():gsub(".", swapped_nibbles)))
            end
            if phase == 1 then cycle(0x04) end
            cycle(0x12, "\x00")
        end
        cycle(0x02, "\x00")
    end)

    if not ok and reset then pcall(reset, 0) end
    local cleanup_ok = true
    if device then
        local called, closed = pcall(device.close, device)
        cleanup_ok = called and closed == true
    end
    if set_power then
        -- GPIO 释放后再切断屏幕的 VCC1，避免 I/O 反灌。
        for _, pin in ipairs(PANEL_SIGNALS) do
            local called, configured = pcall(gpio.setup, pin, nil)
            cleanup_ok = cleanup_ok and called and configured ~= nil
        end
        local powered_off = pcall(set_power, 0)
        cleanup_ok = cleanup_ok and powered_off
    end
    local close_called, file_closed = pcall(file.close, file)
    active = false
    if not ok then return nil, err end
    if not (cleanup_ok and close_called and file_closed) then
        return nil, "display cleanup failed"
    end
    return true
end

return M
