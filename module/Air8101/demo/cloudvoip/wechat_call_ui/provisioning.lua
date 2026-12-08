-- Air8608 onboarding controller. Cloud operation ownership and retries live on
-- the backend; this device only resumes its session and persists its result.
local sys = require("sys")
local store = require("provisioning_store")
local https = require("https_json")
local view = require("provisioning_ui")
local M = {}
local options, call_ui, service, settings, ca
local wifi, session, cloud, last_status
local busy, connected, calls_started, page, contacts_ready = false, false, false, nil, false
local session_invalid = false
local ntp_serial = 0
local show_settings, scan, connect, continue_onboarding, show_progress, show_qr

local messages = {
    not_whitelisted="本设备尚未登记出厂资格，请联系管理员。",
    factory_device_not_found="本设备尚未登记出厂资格，请联系管理员。",
    factory_not_found="本设备尚未登记出厂资格，请联系管理员。",
    factory_disabled="本设备开通资格已停用，请联系管理员。",
    onboarding_disabled="开通服务尚未启用，请联系管理员。",
    device_token_expired="设备会话已过期，请重新扫码确认。",
    session_expired="会话已过期，请重新扫码确认。",
    session_revoked="本次领取授权已撤销，请重新扫码确认。",
    onboarding_revoked="本次领取授权已撤销，请重新扫码确认。",
    rebind_not_open="请联系管理员核对设备，再重新扫码绑定。",
    manual_recovery_required="设备目前没有主人，请联系管理员核对恢复。",
    network_error="连接服务失败，请检查网络并重试。",
    invalid_response="服务响应无效，请稍后重试。",
}

local function message(title, text, actions, name)
    page = name or "message"
    local open_face
    if options.face_camera and (name == "settings" or name == "error" or name == nil) then
        open_face = function()
            if page ~= (name or "message") or not view.visible() then return end
            local function restore()
                if name == "settings" then show_settings() else message(title, text, actions, name) end
            end
            page = "face"
            view.close()
            if not call_ui.open_face_test(restore) then restore() end
        end
    end
    view.message(title, text, actions, open_face)
end

local function failure(text, retry)
    message("暂时无法继续", text,
        {{"重试", retry or continue_onboarding}, {"修改 Wi-Fi", function() scan() end},
         {"返回", function() show_settings() end}}, "error")
end

local function run(fn)
    if busy then return end
    busy = true
    sys.taskInit(function()
        local ok = pcall(fn)
        busy = false
        -- Never log exceptions carrying an HTTP body, SSID password or key.
        if not ok then failure("操作未完成，请重试。已保存的开通进度会继续保留。") end
    end)
end

local function post(path, body)
    return https.post(settings.backend_base_url .. "/onboarding/" .. path, body, ca, 15000)
end

local function session_body()
    return {session_id=session.session_id, device_token=session.device_token}
end

local function rebind_pending()
    return session and session.rebind == true and not session.acked
end

local function config_for_session()
    return cloud and session and cloud.onboarding_session_id == session.session_id
end

local function guide_open()
    return page == "qr" or page == "progress" or page == "request"
end

local function acknowledge()
    if not session or session.acked or not cloud or cloud.onboarding_session_id ~= session.session_id then return end
    local body = session_body()
    body.config_version = cloud.version
    local result, _, err = post("ack", body)
    if result and result.acknowledged == true then
        session.acked = true
        if not store.write("session", session) then session.acked = false end
    elseif err == "device_token_expired" or err == "onboarding_revoked" or err == "onboarding_not_found" then
        session_invalid = true
    end
end

local function start_calls()
    if calls_started then return end
    local cfg = {}
    for key, value in pairs(cloud) do cfg[key] = value end
    cfg.wifi_ssid, cfg.wifi_password = wifi.ssid, wifi.password
    cfg.call_status_url = cfg.backend_base_url .. "/device-status"
    cfg.call_status_ca = settings.ca
    local ok = service.start(options, call_ui, cfg, true)
    if not ok then failure("通话服务启动失败，请重新开机。", function() show_settings() end); return end
    calls_started = true
    message("配置已保存，继续绑定授权",
        "请在小程序完成添加设备，并点击“允许设备呼叫我”。联系人就绪后会自动进入通话首页。",
        {{"继续引导", function() view.entry(show_progress, show_settings); page="entry" end},
         {"联系人首页", function() page="home"; view.close() end},
         {"修改 Wi-Fi", function() scan() end}}, "binding")
end

local function receive_config()
    local function config_error(text)
        if not cloud or guide_open() then failure(text, show_progress) end
    end
    local value, _, err = post("config", session_body())
    if err == "config_acknowledged" or err == "onboarding_revoked" or err == "device_token_expired" then
        session_invalid = true
        if not cloud or guide_open() then show_qr() end
        return
    end
    if not value then config_error(messages[err] or "暂时不能领取配置，请稍后重试。"); return end
    if not store.valid_config(value) or value.backend_base_url ~= settings.backend_base_url then
        config_error("设备配置不完整，请联系管理员核对。"); return
    end
    if value.voip_type ~= settings.voip_type then
        config_error("小程序版本不匹配，请联系管理员核对。"); return
    end
    if cloud and (value.product_id ~= cloud.product_id or value.device_name ~= cloud.device_name or
        value.model_id ~= cloud.model_id) then
        session_invalid = true
        config_error("设备身份不匹配，请联系管理员核对。"); return
    end
    value.onboarding_session_id = session.session_id
    -- Exact read-back precedes ACK. A power cut before this point must leave
    -- the server's repeatable delivery authorization intact.
    if not store.write("config", value) then
        config_error("配置保存失败，请重试。"); return
    end
    cloud = value
    acknowledge()
    if not calls_started then start_calls()
    elseif guide_open() then show_progress() end
end

local function progress_text()
    if rebind_pending() then
        if config_for_session() then return "云配置已保存，正在确认保存结果。" end
        if last_status and last_status.confirmed then return "已确认重新绑定，正在核对原设备身份。" end
        return "请在小程序扫码，点击“确认添加设备”。"
    end
    if cloud then
        return "云配置已保存。请在小程序完成腾讯设备绑定，再点击“允许设备呼叫我”。"
    end
    if not last_status or not last_status.confirmed then return "等待小程序中的“确认添加设备”。预览二维码不会开通设备。" end
    local state = last_status.status
    if state == "failed" then return "开通暂未成功。原设备身份已保留，请在小程序继续或联系管理员。" end
    if state == "review" or state == "review_required" or state == "uncertain" or state == "needs_review" then
        return "云端结果待核对，请联系管理员。核对完成后继续原任务。"
    end
    return "正在注册和激活，请稍候。可返回或重新开机，已确认的任务会继续保留。"
end

local function poll()
    if not session or not connected or session_invalid then return end
    if cloud and (not rebind_pending() or config_for_session()) then
        local rebind = rebind_pending()
        acknowledge()
        if rebind and guide_open() and (session.acked or session_invalid) then show_progress() end
        return
    end
    local state, _, err = post("status", session_body())
    if not state then
        if err == "device_token_expired" or err == "onboarding_revoked" or err == "onboarding_not_found" then
            session_invalid = true
            if page == "qr" or page == "progress" then show_qr() end
            return
        end
        if page == "progress" or page == "qr" then
            view.set_text(messages[err] or "正在等待服务响应，开通进度会继续保留。")
        end
        return
    end
    last_status = state
    if state.config_saved then
        -- The old delivery was acknowledged, but its local configuration is
        -- now missing. Recovery needs a new approval from the current owner.
        session_invalid = true
        if page == "qr" or page == "progress" then show_qr() end
        return
    end
    if state.config_ready and state.confirmed then receive_config(); return end
    if state.confirmed then
        if page == "qr" or page == "progress" then
            message("开通进度", progress_text(), {{"返回", show_settings}}, "progress")
        end
    elseif session.scan_expires_at <= os.time() and (page == "qr" or page == "progress") then
        message("二维码已过期", "请重新申请二维码，由当前主人或本次开通用户确认。",
            {{"重新扫码", function() continue_onboarding(true) end}, {"返回", show_settings}}, "expired")
    end
end

show_progress = function()
    if rebind_pending() and session_invalid then show_qr(); return end
    if rebind_pending() and config_for_session() then
        message("开通进度", progress_text(), {{"重试", function() run(poll) end}, {"返回", show_settings}}, "progress")
        return
    end
    if cloud and not rebind_pending() then
        message("继续绑定和呼叫授权", progress_text(),
            {{"打开小程序", function() view.entry(show_progress, show_settings); page="entry" end},
             {"联系人首页", function() page="home"; view.close(); call_ui.refresh_contacts(0) end},
             {"返回", show_settings}}, "binding")
        return
    end
    if session_invalid then show_qr(); return end
    if not session then continue_onboarding(); return end
    message("开通进度", progress_text(), {{"显示二维码", function() show_qr() end}, {"返回", show_settings}}, "progress")
    run(poll)
end

show_qr = function()
    if not session then continue_onboarding(); return end
    if session_invalid or session.device_expires_at <= os.time() then
        message("需要重新扫码确认", "本次领取授权已结束。请由当前主人或有效开通用户重新扫码确认，继续原设备身份。",
            {{"重新扫码", function() continue_onboarding(true) end}, {"返回", show_settings}}, "expired")
        return
    end
    if last_status and last_status.confirmed then show_progress(); return end
    if session.scan_expires_at <= os.time() then
        show_progress() -- Query confirmation before ever replacing an expired QR.
        return
    end
    -- Construct only the public scan credential. The device token is never
    -- passed to the QR widget even if a server response accidentally includes it.
    local qr = json.encode({type="air8608_onboarding", v=1,
        session_id=session.session_id, scan_token=session.scan_token})
    page = "qr"
    view.qr(qr, session.scan_expires_at, show_progress, show_settings)
end

continue_onboarding = function(renew, rebind)
    if not connected then scan(); return end
    rebind = rebind == true or rebind_pending()
    if cloud and not rebind then show_progress(); return end
    if session and not renew and (not rebind or rebind_pending()) then
        if rebind and config_for_session() then show_progress() else show_qr() end
        return
    end
    run(function()
        message("正在申请开通会话", "正在核对出厂资格，请稍候。", {}, "request")
        local mac = wlan.getMac()
        local muid
        if mcu and type(mcu.muid) == "function" then
            local ok, value = pcall(mcu.muid)
            if ok and type(value) == "string" then muid = value end
        end
        local body = {sta_mac=mac, muid=muid}
        if rebind then body.rebind = true end
        local value, _, err = post("sessions", body)
        local function request_error(text)
            if page == "request" then failure(text, function() continue_onboarding(true, rebind) end) end
        end
        if not value then request_error(messages[err] or "无法申请会话，请联系管理员核对出厂资格。"); return end
        value.version = 1
        if rebind then value.rebind = true end
        if not store.valid_session(value) then request_error("服务响应无效，请稍后重试。"); return end
        -- Persist the private device credential before displaying the QR.
        if not store.write("session", value) then
            request_error("会话保存失败，请重试。"); return
        end
        session, last_status, session_invalid = value, nil, false
        if page == "request" then show_qr() end
    end)
end

local function online()
    return socket.adapter(socket.LWIP_STA) ~= nil and socket.adapter(socket.LWIP_STA) ~= false
end

connect = function(ssid, password)
    run(function()
        message("正在连接 Wi-Fi", "连接和校时完成后继续开通。", {}, "connecting")
        connected = false
        if wlan.disconnect then wlan.disconnect() end
        for _=1,20 do if not online() then break end; sys.wait(100) end
        if online() then
            failure("网络尚未断开，请稍后重试。", function() connect(ssid, password) end); return
        end
        wlan.connect(ssid, password or "")
        for _=1,150 do if online() then break end; sys.wait(200) end
        if not online() then failure("Wi-Fi 连接失败，请检查密码或选择其他网络。",
            function() connect(ssid, password) end); return end
        local value = {version=1, ssid=ssid, password=password or ""}
        if not store.write("wifi", value) then failure("网络配置保存失败，请重试。", function() connect(ssid, password) end); return end
        wifi = value
        view.set_text("已联网，正在校准时间。")
        local before = ntp_serial
        socket.sntp()
        for _=1,75 do if ntp_serial > before and os.time() >= 1735689600 then break end; sys.wait(200) end
        if ntp_serial <= before or os.time() < 1735689600 then
            failure("联网校时失败，请检查网络后重试。", function() connect(ssid, password) end); return
        end
        connected = true
        if cloud then
            if calls_started then page="home"; view.close(); call_ui.refresh_contacts(0) else start_calls() end
            if rebind_pending() then
                if config_for_session() then show_progress() else show_qr() end
                poll()
            else
                acknowledge()
            end
        elseif session then
            poll()
            if not cloud then show_qr() end
        else
            page="entry"
            view.entry(continue_onboarding, show_settings)
        end
    end)
end

scan = function()
    run(function()
        message("正在扫描 Wi-Fi", "请选择 2.4 GHz 无线网络。", {}, "networks")
        wlan.scan()
        sys.waitUntil("WLAN_SCAN_DONE", 8000)
        local items = wlan.scanResult() or {}
        local visible = {}
        for _, network in ipairs(items) do
            if type(network.ssid) == "string" and network.ssid ~= "" then visible[#visible+1] = network end
        end
        table.sort(visible, function(a,b) return (a.rssi or -200) > (b.rssi or -200) end)
        local function credentials(network)
            page="credentials"
            view.credentials(network, connect, scan)
        end
        view.networks(visible, 0, credentials, scan, function() credentials(nil) end, show_settings)
    end)
end

show_settings = function()
    local actions = {{"更换 Wi-Fi", scan}}
    if connected then
        actions[#actions+1] = {cloud and "继续绑定授权" or "继续开通", function()
            if cloud then show_progress()
            else page="entry"; view.entry(continue_onboarding, show_settings) end
        end}
    end
    if cloud and connected then
        actions[#actions+1] = {"重新扫码绑定", function() continue_onboarding(false, true) end}
    end
    if calls_started then actions[#actions+1] = {"联系人首页", function() page="home"; view.close() end} end
    message(cloud and "设备设置" or "欢迎使用 Air8608",
        cloud and "重新配网会保留设备身份、激活结果和微信绑定。" or
        "先连接 Wi-Fi，再用微信扫码完成添加设备和呼叫授权。", actions, "settings")
end

function M.start(config, ui, call_service)
    options, call_ui, service = config, ui, call_service
    settings = config.onboarding or {}
    options.on_provisioning_visibility = call_ui.set_provisioning_visible
    view.init(config)
    if not store.init() then message("无法保存设备配置", "设备存储尚未就绪，请联系管理员。", {}); return false end
    if not https.valid_url(settings.backend_base_url) then
        message("开通服务尚未配置", "请联系管理员配置设备开通服务。", {}); return false
    end
    ca = https.ca(settings.ca)
    if not ca then message("证书配置无效", "请联系管理员检查服务证书。", {}); return false end
    wifi, session, cloud = store.read("wifi"), store.read("session"), store.read("config")
    if not store.valid_session(session) then session = nil end
    if not store.valid_config(cloud) then cloud = nil end
    session_invalid = not cloud and session and session.acked == true or false
    if cloud and cloud.voip_type ~= settings.voip_type then
        message("小程序版本不匹配", "请联系管理员核对产品包和小程序版本。", {}); return false
    end
    options.on_provisioning = function() if not busy then show_settings() end end
    options.on_call_screen = function() page="home"; view.close() end
    options.on_contacts_changed = function(total)
        contacts_ready = type(total) == "number" and total > 0
        if contacts_ready and page == "binding" and not rebind_pending() then page="home"; view.close() end
    end
    sys.subscribe("NTP_UPDATE", function() ntp_serial = ntp_serial+1 end)
    wlan.init()
    if wifi and type(wifi.ssid) == "string" and wifi.ssid ~= "" then connect(wifi.ssid, wifi.password)
    else show_settings() end
    sys.taskInit(function()
        while true do
            sys.wait(3000)
            if connected and session and not busy and not session_invalid and (not cloud or not session.acked) then run(poll) end
        end
    end)
    return true
end

return M
