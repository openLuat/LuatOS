local weekdays = {"星期日", "星期一", "星期二", "星期三", "星期四", "星期五", "星期六"}

local function publish_time()
    local now = os.date("*t")
    if not now then return end
    local time = string.format("%02d:%02d", now.hour, now.min)
    local date = string.format("%04d-%02d-%02d", now.year, now.month, now.day)
    sys.publish("STATUS_TIME_UPDATED", time, date, weekdays[now.wday])
end

sys.subscribe("REQUEST_STATUS_REFRESH", publish_time)
sys.subscribe("TIME_CHANGED", publish_time)
sys.timerLoopStart(publish_time, 1000)
