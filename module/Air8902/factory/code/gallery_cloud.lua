local M = {}
local TAG = "gallery.cloud"
local CLOUD_EVENT = "AIR8902_AIRCLOUD_BATTERY"
local AUTH_TIMEOUT_MS = 12000
local ACK_TIMEOUT_MS = 5000
local excloud

local function send_battery()
    local adapter = socket.LWIP_GP
    if not socket.adapter(adapter) then return nil, "4G not ready" end
    if not adc.open(adc.CH_VBAT) then return nil, "VBAT ADC open failed" end
    local sampled, voltage = pcall(adc.get, adc.CH_VBAT)
    adc.close(adc.CH_VBAT)
    if not sampled then return nil, voltage end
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

    local authenticated, acknowledged, report_sequence, failure
    excloud.on(function(event, data)
        if event == "auth_result" then
            authenticated = data.success
            if not authenticated then failure = data.message or "authentication failed" end
        elseif event == "disconnect" then
            failure = "AirCloud disconnected"
        elseif event == "connect_result" and not data.success then
            failure = data.error or "AirCloud connection failed"
        elseif event == "message" and report_sequence and data.header.sequence_num == report_sequence then
            for _, field in ipairs(data.tlvs) do
                if field.field == excloud.FIELD_MEANINGS.REPORT_RESPONSE then
                    acknowledged = true
                    break
                end
            end
        else
            return
        end
        sys.publish(CLOUD_EVENT)
    end)

    local function wait_for(condition, timeout)
        local started = mcu.ticks()
        while not condition() and not failure do
            local elapsed = ((mcu.ticks() - started) & 0xFFFFFFFF) * 1000 // mcu.hz()
            if elapsed >= timeout then break end
            sys.waitUntil(CLOUD_EVENT, math.min(500, timeout - elapsed))
        end
        return condition()
    end

    ok, err = excloud.open()
    if not ok then return nil, err end
    if not wait_for(function() return authenticated end, AUTH_TIMEOUT_MS) then
        return nil, failure or "AirCloud authentication timeout"
    end
    if failure then return nil, failure end

    -- send 成功只表示提交给传输层，等同流水号的 18 号上报回执再记录成功。
    ok, err = excloud.send({{
        field_meaning = excloud.FIELD_MEANINGS.BATTERY_LEVEL,
        data_type = excloud.DATA_TYPES.INTEGER,
        value = millivolts,
    }}, true)
    if not ok then return nil, err end
    report_sequence = excloud.status().sequence_num
    if not wait_for(function() return acknowledged end, ACK_TIMEOUT_MS) then
        return nil, failure or "AirCloud battery acknowledgment timeout"
    end
    return millivolts
end

function M.report_battery()
    local ok, voltage, err = pcall(send_battery)
    if excloud then
        local closed, close_err = pcall(excloud.close)
        if not closed then log.warn(TAG, "AirCloud close failed", close_err) end
    end
    if not ok then
        log.warn(TAG, "battery report failed", voltage)
    elseif voltage then
        log.info(TAG, "battery reported", voltage, "mV")
    elseif err then
        log.warn(TAG, "battery report failed", err)
    end
end

return M
