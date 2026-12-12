-- Network time settings and SNTP scheduling.
local AUTO_KEY = "time_auto_sync"
local auto = not fskv or fskv.get(AUTO_KEY) ~= false
local pending, manual, timer, deadline
local available = socket and type(socket.sntp) == "function"
local sync

local function publish_state()
    sys.publish("TIME_SYNC_STATE", auto, pending == true, available == true)
end

local function schedule(delay)
    if timer then sys.timerStop(timer); timer = nil end
    if auto and available and not pending then
        timer = sys.timerStart(function()
            timer = nil
            sync(false)
        end, delay)
    end
end

local function complete(ok, reason)
    if not pending then return end
    local notify = manual
    pending, manual = nil, nil
    if deadline then sys.timerStop(deadline); deadline = nil end
    if ok then sys.publish("TIME_CHANGED", os.time()) end
    publish_state()
    if notify or ok then sys.publish("TIME_SYNC_RESULT", ok, reason) end
    schedule(ok and 300000 or 30000)
end

sync = function(user_requested)
    if not available then
        if user_requested then sys.publish("TIME_SYNC_RESULT", false, "当前固件不支持网络校时") end
        return
    end
    if pending then
        if user_requested then manual = true; publish_state() end
        return
    end
    local adapter = socket.dft()
    if not socket.adapter(adapter) then
        if user_requested then sys.publish("TIME_SYNC_RESULT", false, "请先连接网络") end
        schedule(30000)
        return
    end
    if timer then sys.timerStop(timer); timer = nil end
    pending, manual = true, user_requested
    publish_state()
    deadline = sys.timerStart(function() complete(false, "网络校时超时，请重试") end, 15000)
    local ok, result = pcall(socket.sntp, nil, adapter)
    if not ok or result == false then complete(false, "无法启动网络校时") end
end

sys.subscribe("TIME_SYNC_GET", publish_state)
sys.subscribe("TIME_SYNC_NOW", function() sync(true) end)
sys.subscribe("TIME_AUTO_SYNC_SET", function(enabled)
    auto = enabled == true
    publish_state()
    schedule(1)
    sys.timerStart(function() if fskv then fskv.set(AUTO_KEY, auto) end end, 1)
end)
sys.subscribe("IP_READY", function() schedule(1) end)
sys.subscribe("NTP_UPDATE", function() complete(true) end)
sys.subscribe("NTP_ERROR", function() complete(false, "网络校时失败，请重试") end)
schedule(1)

