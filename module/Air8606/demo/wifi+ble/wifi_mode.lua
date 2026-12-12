local config = require "config"
local ui = require "demo_ui"
local wifi = {}

local phase = "off"
local scan_pending, join_sent, sta_down = false, false, false
local ip_timer, last_reason, scan_rssi
local associated = false

local function cancel_timer()
    if ip_timer then sys.timerStop(ip_timer) end
    ip_timer = nil
end

local function show_networks()
    local aps = wlan.scanResult(32) or {}
    table.sort(aps, function(a, b) return a.rssi > b.rssi end)
    local lines, target = {}, nil
    for i, ap in ipairs(aps) do
        -- SSID 按原始字节比较，保留中文标点的全角和半角差别。
        if not target and ap.ssid == config.WIFI_SSID and type(ap.bssid) == "string"
            and #ap.bssid == 6 and ap.bssid ~= string.rep("\0", 6) then
            target = ap
        end
        local ssid = ap.ssid ~= "" and ap.ssid or "(隐藏热点)"
        ssid = ssid:gsub("%c", " ")
        log.info("wifi.scan", ssid, ap.rssi)
        if i <= 8 then
            lines[#lines + 1] = string.format("%d dBm   %s", ap.rssi, ssid)
        end
    end
    local title = string.format("附近热点  %d 个", #aps)
    if #aps > #lines then title = title .. "（最强 8 个）" end
    ui.details(title, #lines > 0 and table.concat(lines, "\n") or "未发现 2.4 GHz 热点")
    return target
end

sys.subscribe("WLAN_SCAN_DONE", function() scan_pending = false end)

local function valid_ip(ip)
    return type(ip) == "string" and ip:match("^%d+%.%d+%.%d+%.%d+$") and ip ~= "0.0.0.0"
end

local function online(ip)
    cancel_timer()
    phase, associated, sta_down = "online", true, false
    local signal = scan_rssi and string.format("\n扫描信号  %d dBm", scan_rssi) or ""
    ui.status("Wi-Fi 已联网", config.WIFI_SSID .. signal .. "\nIP  " .. ip)
end

local function saw_association()
    if phase == "joining" and not associated then
        associated, sta_down = true, false
        ui.status("Wi-Fi 已关联", config.WIFI_SSID .. "\n等待 DHCP 分配 IPv4 地址…")
    end
end

local function observe_station()
    local link = netdrv.link(socket.LWIP_STA)
    local ip = socket.localIP(socket.LWIP_STA)
    if link and wlan.ready() and valid_ip(ip) then
        online(ip)
    elseif link then
        saw_association()
    end
    return link, ip
end

sys.subscribe("IP_READY", function(_, adapter)
    if adapter == socket.LWIP_STA and (phase == "joining" or phase == "online") then
        -- 快速重试时旧通知可能晚到，以当前 STA 的地址为准。
        observe_station()
    end
end)

-- 部分 AirLink 固件不转发每个 STA 事件。检查指定网卡的链路及实际 IPv4。
local function watch_connection()
    cancel_timer()
    local elapsed = 0
    ip_timer = sys.timerLoopStart(function()
        elapsed = elapsed + 1
        local link, ip = observe_station()
        if phase == "joining" and elapsed >= 30 then
            cancel_timer()
            phase = "idle"
            log.warn("wifi.sta", "超时", "link", link, "ip", ip, "reason", last_reason)
            wlan.disconnect()
            if link or (link == nil and associated) then
                ui.status("获取 IP 超时", "热点已关联，未取得 IPv4。检查路由器 DHCP 后点 Wi-Fi 重试。")
            else
                local reason = last_reason or (associated and "等待地址期间已失去热点连接" or "未收到关联成功或断开原因")
                ui.status("热点关联超时", reason .. "\n检查热点认证配置后点 Wi-Fi 重试。")
            end
        end
    end, 1000)
end

local function disconnected(reason)
    sta_down, associated = true, false
    if phase == "online" then
        phase = "joining"
        ui.status("Wi-Fi 重新连接中", reason)
        watch_connection()
    end
    if phase == "joining" then last_reason = reason end
end

sys.subscribe("IP_LOSE", function(adapter)
    if adapter == socket.LWIP_STA and phase == "online" then disconnected("已失去 IP 地址") end
end)
sys.subscribe("WLAN_STA_INC", function(event, arg)
    if phase == "joining" or phase == "closing" or phase == "online" then
        log.info("wifi.sta", event, arg)
    end
    if event == "DISCONNECTED" then
        disconnected("STA 断开，原因码 " .. tostring(arg))
    elseif event == "CONNECTED" then
        saw_association()
    end
end)

function wifi.start(still_wanted)
    phase, scan_pending, join_sent, sta_down = "idle", false, false, false
    associated, last_reason, scan_rssi = false, nil, nil
    ui.details("附近热点", "正在扫描 2.4 GHz 频段…")
    if not wlan.init() then
        ui.status("Wi-Fi 初始化失败", "请检查 AirLink，点 Wi-Fi 重试。")
        return
    end
    ui.status("Wi-Fi 扫描中", "扫描结束后会连接 config.lua 中的热点。")
    scan_pending = true
    wlan.scan()
    local done = sys.waitUntil("WLAN_SCAN_DONE", 10000)
    if done then scan_pending = false end
    if not still_wanted() then return end
    if not done then
        ui.details("附近热点", "未收到本次扫描结果")
        ui.status("Wi-Fi 扫描超时", "点 Wi-Fi 重试，或点 BLE 切换。")
        return
    end
    local target = show_networks()
    scan_rssi = target and target.rssi
    local ssid, password = config.WIFI_SSID, config.WIFI_PASSWORD
    if ssid == "" then
        ui.status("Wi-Fi 扫描完成", "填写 config.lua 中的热点后可联网。\n点 BLE 可测试蓝牙。")
        return
    end
    if type(ssid) ~= "string" or #ssid > 32 or ssid:find("%z") or
        type(password) ~= "string" or #password > 63 or password:find("%z") then
        ui.status("热点配置无效", "检查 config.lua 中的 SSID 和密码长度。")
        return
    end
    -- 按 Air8606 出厂工程的顺序清除旧关联，再让 Air6205 在 Wi-Fi 模式内重连。
    wlan.disconnect()
    sys.wait(500)
    if not still_wanted() then return end
    phase, sta_down = "joining", false
    local bssid = target and target.bssid
    log.info("wifi.sta", "连接", ssid, "BSSID", bssid and bssid:toHex() or "按 SSID 直连",
        "RSSI", target and target.rssi)
    join_sent = wlan.connect(ssid, password, 1, bssid)
    if not join_sent then
        phase = "idle"
        ui.status("无法发起连接", "点 Wi-Fi 重试。")
        return
    end
    ui.status("Wi-Fi 连接中", ssid .. "\n等待热点关联…")
    watch_connection()
end

-- 返回 false 表示上一轮扫描或关联仍未确认结束，交给主任务复位 Air6205。
function wifi.stop()
    cancel_timer()
    phase = "closing"
    local need_disconnect = join_sent or netdrv.link(socket.LWIP_STA) or wlan.ready()
    if need_disconnect then
        sta_down = false
        wlan.disconnect()
    end
    -- 未关联过的 STA 可能没有 DISCONNECTED。发出断开后给从机处理时间，
    -- 连续观察旧链路已下线，避免只因缺一条通知就复位整个 Air6205。
    local down_samples = 0
    for _ = 1, 30 do
        local down = netdrv.link(socket.LWIP_STA) == false and not wlan.ready()
        if down and airlink.ready() then down_samples = down_samples + 1 else down_samples = 0 end
        if not scan_pending and down_samples > 0 and
            (not need_disconnect or sta_down or down_samples >= 6) then
            phase, join_sent = "off", false
            return true
        end
        sys.wait(100)
    end
    return false
end

return wifi
