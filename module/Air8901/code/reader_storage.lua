local storage = {}
local mount_path = "/little_flash"
local flash_vcc = 21 -- GPIO21 (PIN107)，Air8901 板载 Flash 电源使能
local external_spi
local suspended_id
local spi_hz = 2000000

local function power_on()
    gpio.setup(flash_vcc, 1, gpio.PULLUP)
    sys.wait(10)
end

local function setup_pins()
    assert(pins.setup(28, "GPIO12"), "SPI1 CS setup failed")
    assert(pins.setup(29, "SPI1_MOSI"), "SPI1 MOSI setup failed")
    assert(pins.setup(57, "SPI1_CLK"), "SPI1 clock setup failed")
    assert(pins.setup(58, "SPI1_MISO"), "SPI1 MISO setup failed")
end

--- 初始化外接 Flash，需在 task 中调用
function storage.init()
    if external_spi then return end
    power_on()

    local device
    local ok, reason = pcall(function()
        assert(lf and lf.init and lf.getInfo and lf.mount, "little_flash unavailable")
        setup_pins()
        device = assert(spi.deviceSetup(1, 12, 0, 0, 8, spi_hz, spi.MSB, 1, 0), "SPI1 setup failed")
        local flash = assert(lf.init(device), "SPI1 Flash initialization failed")
        local capacity, _, block_size = lf.getInfo(flash)
        log.info("reader.storage", "SPI1 flash initialized", "bytes", capacity, "block", block_size)
        -- lf.mount initializes LittleFS on a fresh board and mounts it on later boots.
        assert(lf.mount(flash, mount_path), "external LittleFS mount failed")
        log.info("reader.storage", "external mounted", mount_path, "bytes", capacity)
    end)
    if ok then
        external_spi = device -- LittleFS uses this SPI object for its entire mount.
    else
        if device then pcall(device.close, device) end
        log.warn("reader.storage", "using internal storage", reason)
    end
end

function storage.download_root()
    return external_spi and mount_path or "/"
end

-- io.exists opens the path through VFS and logs each expected miss. On LittleFS
-- fileSize is quiet, but zero also describes an existing empty file.
function storage.file_exists(path)
    if (io.fileSize(path) or 0) > 0 then return true end
    local directory, name = path:match("^(.*/)([^/]+)$")
    if not io.dexist(directory) then return false end
    local offset = 0
    while true do
        local ok, entries = io.lsdir(directory, 32, offset)
        if not ok or type(entries) ~= "table" then return io.exists(path) end
        for _, entry in ipairs(entries) do
            if entry.name == name then return true end
        end
        if #entries < 32 then return false end
        offset = offset + #entries
    end
end

function storage.idle()
    if not external_spi then return true end
    local status = external_spi:transfer("\x05", 1, 1)
    return type(status) == "string" and #status == 1 and (status:byte() & 1) == 0
end

local function cut_power()
    -- Release SCLK, MOSI, MISO, then CS to avoid feeding an unpowered chip.
    gpio.setup(15, nil, 0)
    gpio.setup(13, nil, 0)
    gpio.setup(14, nil, 0)
    gpio.setup(12, nil, 0)
    gpio.setup(flash_vcc, 0)
    log.info("reader.storage", "FLASH_VCC driven low", flash_vcc)
end

-- In Mode 1 the idle LittleFS mount and read-only font handles stay in RAM.
-- No filesystem operation may run between suspend and a successful resume.
function storage.suspend()
    if external_spi then
        local id = external_spi:transfer("\x9f", 1, 3)
        if type(id) ~= "string" or #id ~= 3 or id == "\0\0\0" or id == "\xff\xff\xff" then return false end
        if spi.close(1) ~= 0 then return false end
        suspended_id = id
    end
    cut_power()
    return true
end

function storage.resume()
    power_on()
    if not external_spi then return true end -- This boot was using internal storage.
    local ok, reason = pcall(function()
        setup_pins()
        gpio.setup(12, 1, gpio.PULLUP)
        -- LittleFS still owns the original SPI device and drives its own CS.
        assert(spi.setup(1, nil, 0, 0, 8, spi_hz, spi.MSB, 1, 0) == 0, "SPI1 resume failed")
        assert(external_spi:transfer("\x9f", 1, 3) == suspended_id, "Flash ID mismatch")
    end)
    if not ok then log.warn("reader.storage", "resume failed", reason) end
    return ok
end

-- PSM+ wake starts a fresh mount on boot.
function storage.power_off()
    if external_spi then
        if lf.unmount then lf.unmount(mount_path) end
        external_spi:close()
    end
    cut_power()
end

return storage
