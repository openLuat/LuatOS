--[[
@module  status_src_app
@summary 状态提供器应用模块，负责收集和管理系统状态信息
@version 1.2
@date    2026.05.19
@author  江访
@usage
本模块为状态提供器应用模块，主要功能包括：

消息协议（订阅/发布）:
订阅: WIFI_CONNECTED(ssid)          → 开启 RSSI 轮询（由 wifi_app 发布）
订阅: WIFI_DISCONNECTED(reason)    → 停止 RSSI 轮询，图标归零
订阅: IP_READY                     → 开始 RSSI 定时轮询
订阅: SIM_IND(st, vl)              → 更新 SIM 卡状态和 4G 信号
订阅: REQUEST_STATUS_REFRESH       → 重新发布当前所有状态

发布: STATUS_TIME_UPDATED(time, date, weekday)      → 时间更新（分钟/日期变化时）
发布: STATUS_SIGNAL_UPDATED(level)                   → 4G 信号等级更新
发布: STATUS_WIFI_SIGNAL_UPDATED(level)              → WiFi 信号等级更新 (0=未连接, 1-5=信号格)

1、管理时间信息，每秒更新当前时间、日期、星期；
2、管理WiFi信号强度，通过监听WIFI_CONNECTED/DISCONNECTED事件控制RSSI轮询；
3、提供状态查询接口供其他模块调用；
4、发布状态更新事件供UI系统响应；

== 设计原则 ==
WiFi 连接状态由 wifi_app 统一管理（监听 WLAN_STA_INC）。
status_provider 只负责 RSSI 信号强度轮询，通过 WIFI_CONNECTED/DISCONNECTED
控制轮询定时器的启停，不与 wifi_app 产生重复状态跟踪。

对外接口：
1、StatusProvider.get_time()：获取当前时间（HH:MM）
2、StatusProvider.get_date()：获取当前日期（YYYY-MM-DD）
3、StatusProvider.get_weekday()：获取当前星期几（中文）
4、StatusProvider.get_signal_level()：获取4G信号等级（-1或1-5，仅Air8000）
5、StatusProvider.get_wifi_signal_level()：获取WiFi信号等级（0=未连接, 1-5=信号格）
]]

local has_4g = _G.project_config and _G.project_config.features and _G.project_config.features.net_4g
local has_wifi = _G.project_config and _G.project_config.features and _G.project_config.features.wifi

local exnetif = require "exnetif"
local query_diag = require "sip_query_diag"

local current_time = "08:00"
local current_date = "1970-01-01"
local current_weekday = "星期四"

local wifi_connected = false
local wifi_signal_level = 0
local wifi_rssi = nil
local wifi_timer = nil

local weekday_map = {
    ["Sunday"] = "星期日",
    ["Monday"] = "星期一",
    ["Tuesday"] = "星期二",
    ["Wednesday"] = "星期三",
    ["Thursday"] = "星期四",
    ["Friday"] = "星期五",
    ["Saturday"] = "星期六",
}

--[[
更新时间信息并发布STATUS_TIME_UPDATED事件（只在分钟/日期真正变化时才发）
]]
local function update_time()
    local t = os.time()
    if t then
        local dt = os.date("*t", t)
        local hhmm = string.format("%02d:%02d", dt.hour, dt.min)
        local date = string.format("%04d-%02d-%02d", dt.year, dt.month, dt.day)
        local ew = os.date("%A", t)
        local weekday = weekday_map[ew] or ew
        local changed = hhmm ~= current_time or date ~= current_date or weekday ~= current_weekday
        current_time, current_date, current_weekday = hhmm, date, weekday
        -- 显示精度本来就只有分钟：每秒 publish 会让订阅方每秒 set_text 重绘一次顶栏
        if changed then
            sys.publish("STATUS_TIME_UPDATED", current_time, current_date, current_weekday)
        end
    end
end

--[[
RSSI信号强度转等级
@param number rssi - 信号强度值
@return number level - 信号等级（1-5，与图标 wifixinhao1-5 的格数一一对应；0 专表未连接）
]]
local function rssi_to_level(rssi)
    -- 拿不到 rssi 按最弱处理，不能返回 0：0 在图标里是 wifixinhao0（带斜杠的断开态）
    if not rssi then return 1 end
    if rssi > -50 then
        return 5
    elseif rssi > -60 then
        return 4
    elseif rssi > -70 then
        return 3
    elseif rssi > -80 then
        return 2
    else
        return 1
    end
end

--[[
更新WiFi信号强度
仅当wifi_connected为true时轮询RSSI并发布STATUS_WIFI_SIGNAL_UPDATED事件
]]
local function update_wifi_signal()
    if not wifi_connected then
        -- 未连接时确保图标显示为0
        if wifi_signal_level ~= 0 then
            wifi_signal_level = 0
            sys.publish("STATUS_WIFI_SIGNAL_UPDATED", wifi_signal_level)
        end
        return
    end
    local token, started = query_diag.begin("status.wifi")
    local info = wlan.getInfo()
    query_diag.finish("status.wifi", token, started)
    if info and info.rssi then
        wifi_rssi = info.rssi
        local new_level = rssi_to_level(wifi_rssi)
        if wifi_signal_level ~= new_level then
            wifi_signal_level = new_level
            sys.publish("STATUS_WIFI_SIGNAL_UPDATED", wifi_signal_level)
        end
    else
        -- 已连接但拿不到 RSSI（IP 尚未就绪）：按最弱显示，别用满格冒充
        if wifi_signal_level ~= 1 then
            wifi_signal_level = 1
            sys.publish("STATUS_WIFI_SIGNAL_UPDATED", wifi_signal_level)
        end
    end
end

--[[
处理WIFI_CONNECTED事件（由wifi_app发布）
连接成功后启动RSSI轮询定时器
@param string ssid - 连接的SSID
]]
local function handle_wifi_connected(ssid)
    log.info("status_provider", "WiFi已连接:", ssid)
    wifi_connected = true
    -- L2 已连 AP 但 IP 尚未获取：按最弱显示，IP_READY 后 RSSI 轮询会更新为真实等级 1-5
    wifi_signal_level = 1
    sys.publish("STATUS_WIFI_SIGNAL_UPDATED", wifi_signal_level)
end

local function handle_ip_ready()
    log.info("status_provider", "IP已就绪，启动RSSI轮询")
    -- IP就绪后才开始RSSI轮询（每秒更新一次）
    if wifi_timer then
        sys.timerStop(wifi_timer)
        wifi_timer = nil
    end
    wifi_timer = sys.timerLoopStart(update_wifi_signal, 1000)
    -- 立即刷新一次
    update_wifi_signal()
end

--[[
处理WIFI_DISCONNECTED事件（由wifi_app发布）
断开连接后停止RSSI轮询，图标归零
]]
local function handle_wifi_disconnected(reason, code)
    log.info("status_provider", "WiFi已断开:", reason, code)
    wifi_connected = false

    -- 停止RSSI轮询
    if wifi_timer then
        sys.timerStop(wifi_timer)
        wifi_timer = nil
    end

    -- 图标归零
    if wifi_signal_level ~= 0 then
        wifi_signal_level = 0
        sys.publish("STATUS_WIFI_SIGNAL_UPDATED", wifi_signal_level)
    end
end

-- 对外接口
local function get_time()
    return current_time
end

local function get_date()
    return current_date
end

local function get_weekday()
    return current_weekday
end

local function get_wifi_signal_level()
    return wifi_signal_level
end

-- 4G移动网络信号部分（仅Air8000）
local mobile_signal_level = -1
local sim_present = false
local mobile_timer = nil

if has_4g then
    pcall(mobile.setAuto, 10000, 30000, 5)
end

-- 是否 airlink 4G 桥接（Air780ER2 外挂）：mobile.* 经 airlink RPC 代理查询
local function is_airlink_4g()
    local cfg = _G.project_config
    if not (cfg and cfg.network) then return false end
    for _, nc in ipairs(cfg.network) do
        if nc.type and nc.type:find("4g_airlink", 1, true) then return true end
    end
    return false
end

-- airlink 桥接下 mobile.* 全是同步 RPC（走 UART3），一次 csq 查询就能占住 Lua 任务
-- 几十到几百毫秒。通话期间语音桥是 5ms 一拍的，被占住就是"通话音卡顿/爆音"。
-- 参考工程 net_app 的做法：通话中保持上次信号值，IP 事件照常处理，不查信号。
local sip_call_busy = false
local function set_sip_call_busy(s)
    sip_call_busy = s ~= nil and (
        s.state == "incoming" or s.state == "dialing" or s.state == "answering"
        or s.state == "talking" or s.state == "ending")
end
sys.subscribe("SIP_TEST_STATE", set_sip_call_busy)
-- 同事内核发布的是 SIP_STATE（不是工厂旧的 SIP_TEST_STATE）；漏订这个会导致
-- 通话期间仍每 2 秒查一次 mobile.csq（airlink 同步 RPC，占几十~几百毫秒），
-- 直接卡住 5ms 一拍的语音桥。
sys.subscribe("SIP_STATE", set_sip_call_busy)
-- 音频自检（diag：播放测试音/录音回放）期间同样要停掉 csq 查询，否则每 2 秒
-- 一次的 airlink 同步 RPC 会卡住回放。
local diag_busy = false
sys.subscribe("AUDIO_DIAG", function(s) diag_busy = s ~= nil and s.busy == true end)

local function update_mobile_signal()
    local old_level = mobile_signal_level
    if sip_call_busy or diag_busy then return end
    if not sim_present then
        mobile_signal_level = -1
    else
        local token, started = query_diag.begin("status.csq")
        local ok, csq = pcall(mobile.csq)
        query_diag.finish("status.csq", token, started)
        -- 查询失败（airlink RPC 偶发超时等）保持上次等级，避免图标抖动
        if not (ok and type(csq) == "number") then return end
        if csq == 99 or csq <= 5 then
            mobile_signal_level = 1
        elseif csq <= 10 then
            mobile_signal_level = 2
        elseif csq <= 15 then
            mobile_signal_level = 3
        elseif csq <= 20 then
            mobile_signal_level = 4
        else
            mobile_signal_level = 5
        end
    end
    if old_level ~= mobile_signal_level then
        sys.publish("STATUS_SIGNAL_UPDATED", mobile_signal_level)
    end
end

local function handle_sim_ind(st, vl)
    log.info("status_provider", "SIM_IND", st, vl or "")
    if st == "RDY" then
        sim_present = true
    elseif st == "NORDY" then
        sim_present = false
    end
    update_mobile_signal()
end

local function get_signal_level()
    return mobile_signal_level
end

local function get_sensor_latest()
    return nil, nil, nil
end

local function get_history(st)
    return {}
end

--[[
模块初始化
]]
local function init_module()
    -- 时间更新（每秒）
    sys.timerLoopStart(update_time, 1000)
    update_time()

    -- 订阅WiFi连接/断开事件（由wifi_app发布），替代直接监听WLAN_STA_INC
    -- 这样wifi_app是WLAN_STA_INC的唯一消费者，状态管理清晰
    if has_wifi then
        -- 订阅 WiFi 连接/断开事件（由 wifi_app 发布），替代直接监听 WLAN_STA_INC
        -- 这样 wifi_app 是 WLAN_STA_INC 的唯一消费者，状态管理清晰
        sys.subscribe("WIFI_CONNECTED", handle_wifi_connected)
        sys.subscribe("WIFI_DISCONNECTED", handle_wifi_disconnected)
        sys.subscribe("IP_READY", handle_ip_ready)
        -- 保留 exnetif.notify_status 作为兜底
        exnetif.notify_status(function(net_type, adapter)
            if net_type and (net_type == "WiFi" or net_type == "WIFI") and adapter == socket.LWIP_STA then
                -- WiFi 成为活跃网卡：启动 RSSI 轮询
                wifi_connected = true
                if not wifi_timer then
                    update_wifi_signal()
                    wifi_timer = sys.timerLoopStart(update_wifi_signal, 1000)
                end
            else
                -- 非 WiFi 活跃或全部断开：停止 RSSI 轮询
                if wifi_timer then
                    sys.timerStop(wifi_timer)
                    wifi_timer = nil
                end
                if not net_type then
                    -- 所有网络断开
                    wifi_connected = false
                    wifi_signal_level = 0
                    sys.publish("STATUS_WIFI_SIGNAL_UPDATED", 0)
                end
            end
        end)
    end

    -- 有4G模块
    if has_4g then
        sys.subscribe("SIM_IND", handle_sim_ind)
        if _G.project_config and _G.project_config.chip == "PC" then
            sim_present = true
        elseif is_airlink_4g() then
            -- airlink 4G 桥接：SIM_IND 不经桥接转发、simPin 查询不可靠，
            -- 乐观默认有卡，信号等级以 csq 实测为准
            sim_present = true
        else
            local ok, pin = pcall(mobile.simPin)
            sim_present = ok and pin or false
        end
        mobile_timer = sys.timerLoopStart(update_mobile_signal, 2000)
        update_mobile_signal()
        sys.subscribe("REQUEST_STATUS_REFRESH", function()
            sys.publish("STATUS_TIME_UPDATED", current_time, current_date, current_weekday)
            sys.publish("STATUS_SIGNAL_UPDATED", mobile_signal_level)
            sys.publish("STATUS_WIFI_SIGNAL_UPDATED", wifi_signal_level)
        end)
    elseif has_wifi then
        -- 非4G但有WiFi（Air1601/Air8101等）：启动时检查是否已有连接
        if _G.project_config and _G.project_config.chip == "PC" then
            -- PC模拟器，不检测真实连接
        else
            local info = wlan.getInfo()
            if info and info.ssid then
                wifi_connected = true
                -- 先按最弱显示，RSSI 轮询拿到信号后更新为真实等级 1-5
                wifi_signal_level = 1
                sys.publish("STATUS_WIFI_SIGNAL_UPDATED", wifi_signal_level)
                update_wifi_signal()
                wifi_timer = sys.timerLoopStart(update_wifi_signal, 1000)
            else
                wifi_connected = false
                wifi_signal_level = 0
            end
        end
        sys.subscribe("REQUEST_STATUS_REFRESH", function()
            sys.publish("STATUS_TIME_UPDATED", current_time, current_date, current_weekday)
            sys.publish("STATUS_WIFI_SIGNAL_UPDATED", wifi_signal_level)
        end)
    end
end

init_module()
