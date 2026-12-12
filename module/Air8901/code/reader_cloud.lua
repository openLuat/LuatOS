local M = {}
local network = require "reader_network"
local TAG = "reader.cloud"
local CLOUD_EVENT = "AIR8901_AIRCLOUD_BATTERY"
local AUTH_TIMEOUT_MS = 12000
local excloud
local reporting = false

local function send_battery(read_vbat)
    local adapter = socket.LWIP_GP
    if not network.wait_online(adapter) then return nil, "4G not ready" end
    local voltage = read_vbat()
    if type(voltage) ~= "number" or not (voltage > 0 and voltage < 65536) then
        return nil, "invalid VBAT sample"
    end
    local millivolts = math.floor(voltage + 0.5)

    socket.dft(adapter)
    if not excloud then excloud = require("excloud") end
    local ok, err = excloud.setup({
        transport = "tcp",
        use_getip = true,
        auto_reconnect = false,
        max_getip_retry = 1,
        timeout = 10,
        mtn_log_enabled = false,
        aircloud_mtn_log_enabled = false,
    })
    if not ok then return nil, err end

    local authenticated, failure
    excloud.on(function(event, data)
        if event == "auth_result" then
            authenticated = data.success
            if not authenticated then failure = data.message or "authentication failed" end
        elseif event == "disconnect" then
            failure = "AirCloud disconnected"
        elseif event == "connect_result" and not data.success then
            failure = data.error or "AirCloud connection failed"
        else
            return
        end
        sys.publish(CLOUD_EVENT)
    end)

    ok, err = excloud.open()
    if not ok then return nil, err end
    local started = mcu.ticks()
    while not authenticated and not failure do
        local elapsed = ((mcu.ticks() - started) & 0xFFFFFFFF) * 1000 // mcu.hz()
        if elapsed >= AUTH_TIMEOUT_MS then return nil, "AirCloud authentication timeout" end
        sys.waitUntil(CLOUD_EVENT, AUTH_TIMEOUT_MS - elapsed)
    end
    if failure then return nil, failure end

    ok, err = excloud.send({{
        field_meaning = excloud.FIELD_MEANINGS.BATTERY_LEVEL,
        data_type = excloud.DATA_TYPES.INTEGER,
        value = millivolts,
    }}, false)
    if not ok then return nil, err end
    -- Like Air8902, allow the queued TCP write to drain before closing the official library.
    sys.wait(1000)
    return millivolts
end

function M.report_battery(read_vbat)
    if reporting then return end
    reporting = true
    local ok, voltage, err = pcall(send_battery, read_vbat)
    if excloud then
        local closed, close_err = pcall(excloud.close)
        if not closed then log.warn(TAG, "AirCloud close failed", close_err) end
    end
    if not ok then
        log.warn(TAG, "battery report failed", voltage)
    elseif voltage then
        log.info(TAG, "battery sent", voltage, "mV")
    elseif err then
        log.warn(TAG, "battery report failed", err)
    end
    reporting = false
    sys.publish(CLOUD_EVENT)
end

-- Let an in-flight report finish before an application-requested reboot.
function M.wait_idle()
    while reporting do sys.waitUntil(CLOUD_EVENT) end
end

return M
