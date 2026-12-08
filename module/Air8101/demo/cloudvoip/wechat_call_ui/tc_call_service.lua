-- Real Tencent device service. Private provisioning is loaded only via require.
-- UI IDs are opaque: outgoing SDK events echo the fifth voip_call argument;
-- SDK 2.8 incoming IDs are local tokens and never go to device-status.
local SCRIPT_REVISION = "deviceauth-end-20261030-1"
local https_json = require("https_json")
local sys = require("sys")
local M = {}
local started = false

function M.start(options, ui, supplied_config, network_ready)
    if started then return false, "ALREADY_STARTED" end
    started = true
    log.info("wechat.service", "script_revision", SCRIPT_REVISION)
    local tc, provisioning, ready, current
    local media_confirmed, incoming, reconcile_terminal
    local sdk_28, async_contacts = false, false
    local contact_job, contact_cache
    local sdk_recovering, contacts_recovery_failed, verify_incoming = false, false, false
    local status_text, report_generation = nil, 0
    local last_sdk_status
    local report_room, report_value
    local status_token, trusted_ca, status_prefix, status_url
    local auth_ready = false

    local function status(text)
        if status_text ~= text then
            status_text = text
            log.info("wechat.service", "status", text)
            ui.set_status(text)
        end
    end
    local function notify(text, code)
        if type(code) == "number" then text = text .. " (" .. tostring(code) .. ")" end
        log.info("wechat.service", "notice", text)
        ui.notify(text)
    end
    local function task(fn, on_error)
        sys.taskInit(function()
            local ok = pcall(fn)
            if not ok then
                if on_error then pcall(on_error) end
                notify("设备通话操作失败")
            end
        end)
    end
    local function matching(call)
        if current ~= call or call.ending then return false end
        local state = ui.get_state()
        return state.call_id == call.id and state.phase ~= "idle"
    end
    local function registered()
        return ready and tc.online() and tc.voip_is_registered()
    end
    local camera_state
    local camera_texts = {off="等待预热", warming="预热中", ready="已就绪",
        failed="启动失败", stalled="视频已中断", unavailable="状态不可用"}
    local function refresh_camera_status()
        local state = "unavailable"
        if type(tc.camera_status) == "function" then
            local ok, value = pcall(tc.camera_status)
            if ok and camera_texts[value] then state = value end
        end
        if camera_state == state then return state end
        camera_state = state
        log.info("wechat.camera", "state", state)
        ui.set_camera_status(camera_texts[state])
        return state
    end
    local function refresh_status(periodic)
        if not ready then return end
        local online = tc.online()
        local is_registered, reason, error = tc.voip_is_registered()
        if periodic or sdk_28 then
            local busy = tc.voip_is_busy()
            if not last_sdk_status or last_sdk_status.online ~= online or
                last_sdk_status.registered ~= is_registered or last_sdk_status.busy ~= busy or
                last_sdk_status.reason ~= reason or last_sdk_status.error ~= error then
                log.info("tc_iot", "status", online, is_registered, busy, reason or "legacy", error or 0)
                last_sdk_status = {online=online, registered=is_registered, busy=busy, reason=reason, error=error}
            end
        end
        if not online then status("腾讯设备离线")
        elseif not is_registered then
            if not sdk_28 then status("等待微信 VoIP 注册")
            elseif reason == "no_contacts" then status("暂无可用微信授权用户")
            elseif reason == "contacts_filtered" then status("微信联系人未通过校验，请检查日志")
            elseif reason == "unknown" then status("微信授权用户状态未知，等待重试")
            elseif reason == "query_pending" then status("正在查询微信授权用户")
            elseif reason == "query_timeout" then status("微信授权查询超时，请更新联系人")
            elseif reason == "offline" then status("腾讯设备离线")
            elseif reason == "not_initialized" then status("微信通话尚未初始化")
            else status("微信通话状态未就绪") end
        else status(sdk_28 and "微信授权用户已就绪" or "微信通话已就绪") end
    end
    local function clear_contacts()
        if contact_job then contact_job.total = -1 end
        contact_job, contact_cache = nil, nil
    end
    -- One SDK cursor walk per refresh. All Lua callers share its result, and
    -- cancel/answer actions can run while the contacts worker waits for I/O.
    local function contact_snapshot(fresh, interested)
        if not fresh and contact_cache and not contact_job then return contact_cache.total, contact_cache.users end
        local job = contact_job
        if not job then
            local token = tc.voip_contacts_refresh()
            if token <= 0 then return token end
            job = {}
            contact_job = job
            task(function()
                local total, users
                repeat
                    total, users = tc.voip_contacts_page(token, 0, 10)
                    if total == nil then sys.wait(100) end
                until total ~= nil or contact_job ~= job
                if contact_job ~= job then return end
                if total >= 0 then
                    for offset = 10, total - 1, 10 do
                        local check, page = tc.voip_contacts_page(token, offset, 10)
                        if check ~= total then total, users = -1, nil; break end
                        for _, user in ipairs(page) do users[#users + 1] = user end
                    end
                end
                job.total, job.users = total, users
                contact_cache = total >= 0 and job or nil
                contact_job = nil
            end, function()
                job.total = -1
                if contact_job == job then contact_job, contact_cache = nil, nil end
            end)
        end
        while job.total == nil do
            if interested and not interested() then return -1 end
            sys.wait(100)
        end
        return job.total, job.users
    end
    sys.subscribe("TC_IOT_OFFLINE", clear_contacts)
    local function connect_sdk(cfg)
        while tc.init(cfg.product_id, cfg.device_name, cfg.device_secret,
            cfg.region or "china", cfg.voip_type or 2) ~= 0 do sys.wait(5000) end
        while not tc.online() do sys.wait(1000) end
        while tc.voip_init(cfg.voip_type or 2, cfg.data_path or "/tc_iot/voip", cfg.model_id, cfg.wxa_appid, async_contacts) ~= 0 do
            sys.wait(5000)
        end
    end
    local function disconnect_sdk()
        clear_contacts()
        tc.deinit()
        if tc.online() or tc.voip_is_busy() then error("SDK shutdown incomplete") end
        verify_incoming = true
    end
    local function accept_incoming(id)
        if sdk_recovering then return false end
        if not verify_incoming then return true end
        if not ready then return false end
        local state = tc.voip_state()
        return state and state.id == id and state.incoming
    end
    local load_contact_page
    local function refresh_contacts()
        if not sdk_28 or not ready or current or not tc.online() or tc.voip_is_busy() then return end
        local is_registered, reason = tc.voip_is_registered()
        if is_registered or reason == "query_pending" or reason == "query_timeout" then return end
        local total
        if async_contacts then total = contact_snapshot(true)
        else total = tc.voip_get_user_list(0, 10) end
        log.info("tc_iot", "contacts_query", "count_or_error", total)
        refresh_status(true)
        -- The successful query also filled the SDK's named contact cache.
        -- Publish it to the UI so an initial empty/failed page can recover.
        if type(total) == "number" and total >= 0 then load_contact_page(0, true) end
    end

    -- Never query the blocking SDK binding from an AirUI touch callback.
    load_contact_page = function(offset, use_initial_cache)
        if type(ui.set_contacts) ~= "function" then return end
        offset = math.max(0, math.floor(tonumber(offset) or 0))
        if not ready or not tc or not tc.online() then
            ui.set_contacts(nil, nil, offset, "设备尚未连接")
            return
        end
        if current or tc.voip_is_busy() then
            ui.set_contacts(nil, nil, offset, "通话中不可更新联系人")
            return
        end
        local total, users
        -- voip_init already obtained the first page. Reuse it for the initial
        -- display when the firmware exposes it; user refreshes and outgoing
        -- calls still query the SDK so revoked contacts cannot be called.
        if async_contacts then
            local all
            total, all = contact_snapshot(not use_initial_cache and offset == 0)
            if current or not ready then return end
            if total >= 0 then
                users = {}
                for i = offset + 1, math.min(offset + 4, total) do users[#users + 1] = all[i] end
            end
        elseif use_initial_cache and type(tc.voip_get_cached_contacts) == "function" then
            total, users = tc.voip_get_cached_contacts(offset, 4)
        end
        if not async_contacts and (type(total) ~= "number" or total < 0 or type(users) ~= "table") then
            if type(tc.voip_get_contacts) == "function" then
                total, users = tc.voip_get_contacts(offset, 4)
            else
                local ids
                total, ids = tc.voip_get_user_list(offset, 4)
                if type(ids) == "table" then
                    users = {}
                    for _, id in ipairs(ids) do users[#users + 1] = {open_id=id, name=""} end
                end
            end
        end
        if type(total) ~= "number" or total < 0 or type(users) ~= "table" then
            local _, reason = tc.voip_is_registered()
            local message = reason == "query_timeout" and "联系人查询超时，请更新联系人" or
                reason == "query_pending" and "正在查询联系人，请稍后更新" or "联系人同步失败，请重试"
            ui.set_contacts(nil, nil, offset, message)
            return
        end
        -- A member can disappear between pages; return to the first page.
        if total > 0 and offset >= total then
            load_contact_page(0)
            return
        end
        ui.set_contacts(total, users, offset)
    end

    local function recover_contacts(offset)
        if sdk_recovering then return end
        if current or tc.voip_is_busy() then
            ui.set_contacts(nil, nil, offset, "通话中不可更新联系人")
            return
        end
        local was_ready = ready
        sdk_recovering, ready = true, false
        status("正在重新连接微信通话")
        task(function()
            -- Recheck after task dispatch: an incoming call may now own the SDK.
            if current or tc.voip_is_busy() then
                sdk_recovering, ready = false, was_ready
                ui.set_contacts(nil, nil, offset, "通话中不可更新联系人")
                refresh_status(true)
                return
            end
            disconnect_sdk()
            log.info("wechat.service", "contacts_recovery", "disconnected")
            -- One attempt per manual refresh. Native init waits at most 60 s
            -- for login; do not use the startup helper's unlimited retries.
            local cfg = provisioning
            local ret = tc.init(cfg.product_id, cfg.device_name, cfg.device_secret,
                cfg.region or "china", cfg.voip_type or 2)
            if ret ~= 0 or not tc.online() then error("SDK reconnect failed") end
            ret = tc.voip_init(cfg.voip_type or 2, cfg.data_path or "/tc_iot/voip", cfg.model_id, cfg.wxa_appid, async_contacts)
            if ret ~= 0 then error("AV reconnect failed") end
            ready, contacts_recovery_failed, sdk_recovering = true, false, false
            last_sdk_status = nil
            local camera_ret = tc.camera_warmup()
            if camera_ret ~= 0 then notify("摄像头预热请求失败", camera_ret) end
            refresh_camera_status()
            load_contact_page(0, true)
            refresh_status(true)
            local _, reason = tc.voip_is_registered()
            log.info("wechat.service", "contacts_recovery", reason or "unknown")
            sdk_recovering = false
        end, function()
            sdk_recovering, ready, contacts_recovery_failed = false, false, true
            status("联系人恢复失败，请更新联系人")
            ui.set_contacts(nil, nil, offset, "联系人恢复失败，请更新联系人")
        end)
    end

    -- The device's cloud identity proves possession of the per-device key.  The
    -- business token is held in RAM and reissued after each reboot; no key or
    -- signature is written to logs or persistent storage.
    local function authenticate_device()
        if not status_prefix or not trusted_ca then return false, "业务后端地址或服务器证书未配置" end
        local ok, raw_mac = pcall(wlan.getMac)
        if not ok or type(raw_mac) ~= "string" then return false, "无法读取设备 MAC 地址" end
        local compact = raw_mac:gsub("[:-]", ""):upper()
        if #compact ~= 12 or not compact:match("^%x+$") then return false, "设备 MAC 地址无效" end
        local mac = compact:gsub("(%x%x)", "%1:"):sub(1, 17)
        local identity = {productId = provisioning.product_id, deviceName = provisioning.device_name, mac = mac}
        local function post(path, body)
            local request_ok, code, _, response = pcall(function()
                return https_json.request(status_prefix .. path, body, trusted_ca, 5000)
            end)
            if not request_ok or type(code) ~= "number" or code < 200 or code >= 300 then
                return nil, type(code) == "number" and code or nil
            end
            local decoded, value = pcall(json.decode, response)
            if not decoded or type(value) ~= "table" then return nil end
            return value
        end
        local challenge, code = post("/device-auth/challenge", identity)
        if not challenge then return false, "设备身份认证失败", code end
        if type(challenge.challenge) ~= "string" or #challenge.challenge ~= 64 or
            not challenge.challenge:match("^%x+$") or challenge.mac ~= mac then
            return false, "设备身份认证响应无效"
        end
        local signed, signature = pcall(function()
            local key = crypto.base64_decode(provisioning.device_secret)
            if type(key) ~= "string" or #key == 0 then return nil end
            local message = "twecall-provision-v1\n" .. identity.productId .. "\n" ..
                identity.deviceName .. "\n" .. mac .. "\n" .. challenge.challenge
            return crypto.hmac_sha256(message, key)
        end)
        if not signed or type(signature) ~= "string" or #signature ~= 64 or
            not signature:match("^%x+$") then return false, "设备身份签名失败" end
        identity.challenge, identity.signature = challenge.challenge, signature
        local issued
        issued, code = post("/device-auth/complete", identity)
        if not issued then return false, "设备身份认证失败", code end
        if type(issued.deviceToken) ~= "string" or issued.deviceToken == "" then
            return false, "设备身份认证响应无效"
        end
        status_token, auth_ready = issued.deviceToken, true
        return true
    end
    local function response_json(body)
        if type(body) ~= "string" then return nil end
        local parsed, value = pcall(json.decode, body)
        return parsed and type(value) == "table" and value or nil
    end
    local function token_rejected(code, used_token, response)
        if code == 403 and response and type(response.error) == "table" and
            response.error.code == "device_forbidden" and status_token == used_token then
            status_token, auth_ready = nil, false
        end
    end

    -- Outgoing reports are serialized per call. A pending ENDED survives a
    -- cancelled registration and cannot be superseded by another call's reports.
    local function outgoing_request(call, value)
        local used_token = status_token
        local ok, code, _, body = pcall(function()
            return https_json.request(call.report_url, {
                    deviceToken = used_token,
                    productId = provisioning.product_id, deviceName = provisioning.device_name,
                    callId = call.backend_id, openId = call.open_id,
                    roomType = call.kind == "audio" and "voice" or "video", state = value,
                }, trusted_ca, 3000)
        end)
        local response = ok and response_json(body) or nil
        token_rejected(code, used_token, response)
        local http_ok = ok and type(code) == "number" and code >= 200 and code < 300
        local http_code = ok and type(code) == "number" and code or nil
        return http_ok and (not response or response.accepted ~= false), http_code, response
    end
    local function report_outgoing(call, value)
        if not call.registration_attempted then return end
        if value == "ENDED" then
            if call.ended_reported then return end
            call.ended_requested = true
            if call.media_timer then sys.timerStop(call.media_timer); call.media_timer = nil end
            call.report_pending = "ENDED"
        elseif value == "TALKING" then
            if call.ended_requested or call.talking_reported or call.report_pending == "TALKING" then return end
            call.report_pending = "TALKING"
        elseif value == "MEDIA_READY" then
            if call.ended_requested or call.talking or not call.local_media_ready then return end
            if call.report_pending ~= "TALKING" then call.report_pending = value end
        else return end
        if call.registration_inflight or call.report_worker then return end
        call.report_worker = true
        task(function()
            while call.report_pending do
                local state = call.report_pending
                call.report_pending = nil
                if state == "ENDED" or
                    (not call.ended_requested and current == call and not call.ending and
                        (call.talking or (state == "MEDIA_READY" and call.local_media_ready))) then
                    local accepted, response = false, nil
                    for attempt = 1, 2 do
                        if state ~= "ENDED" and call.ended_requested then break end
                        local _, result
                        if state == "MEDIA_READY" and not status_token then break end
                        accepted, _, result = outgoing_request(call, state)
                        response = result
                        if accepted then break end
                        if attempt == 1 then sys.wait(300) end
                    end
                    if accepted then
                        if state == "ENDED" then call.ended_reported = true
                        elseif state == "TALKING" then call.talking_reported = true
                        elseif matching(call) and response and response.state == "TALKING" and
                            response.deviceMediaReady == true and response.phoneCalling == true then
                            media_confirmed(call)
                        end
                    elseif state ~= "MEDIA_READY" and (state == "ENDED" or not call.ended_requested) then
                        if state == "ENDED" and call.failure_notice then
                            -- Keep the original dialing failure visible after a
                            -- best-effort ENDED retry; retain the fixed log notice.
                            log.info("wechat.service", "notice", "主叫状态同步失败")
                        else notify("主叫状态同步失败") end
                    end
                    if state == "MEDIA_READY" and not call.talking and matching(call) and
                        not call.ended_requested and not call.media_timer then
                        local delay = call.media_retry_ms or 500
                        call.media_retry_ms = math.min(delay * 2, accepted and 2000 or 8000)
                        call.media_timer = sys.timerStart(function()
                            call.media_timer = nil
                            if matching(call) and not call.talking and not call.ended_requested then
                                report_outgoing(call, "MEDIA_READY")
                            end
                        end, delay)
                    end
                end
            end
            call.report_worker = false
        end)
    end
    local function report_state(call, value)
        if call.native_incoming then return end
        if call.direction == "outgoing" then report_outgoing(call, value); return end
        if call.direction ~= "incoming" or not provisioning or
            type(status_url) ~= "string" or status_url == "" or
            type(status_token) ~= "string" or status_token == "" or not trusted_ca then return end
        if report_room == call.id and (report_value == value or report_value == "ENDED") then return end
        report_generation = report_generation + 1
        local generation = report_generation
        report_room, report_value = call.id, value
        task(function()
            for attempt = 1, 2 do
                if generation ~= report_generation then return end
                if value == "TALKING" and (current ~= call or call.ending or not call.talking) then return end
                local used_token = status_token
                local code, _, body = https_json.request(status_url, {
                        deviceToken = used_token,
                        productId = provisioning.product_id, deviceName = provisioning.device_name,
                        roomId = call.id, state = value,
                    }, trusted_ca, 3000)
                if generation ~= report_generation then return end
                token_rejected(code, used_token, response_json(body))
                if code and code >= 200 and code < 300 then return end
                if attempt == 1 then sys.wait(300) end
            end
            notify("通话状态同步失败")
        end)
    end

    local function finish(call, reason)
        if current ~= call then return end
        -- Clear before end_call: its emitted UI action must not hang up another call.
        current = nil
        call.ending = true
        report_state(call, "ENDED")
        local state = ui.get_state()
        if state.call_id == call.id then ui.finish_call(reason, call.id) end
    end
    local function recover_outgoing(call)
        if current ~= call or call.recovering then return end
        if type(tc.deinit) ~= "function" then
            status("结束通话失败，请重启设备")
            notify("结束通话失败，请重启设备")
            return
        end
        -- SDK 2.8 can acknowledge a dial without receiving a call reply. Its
        -- hangup then returns INVALID_ARGUMENT because no session exists.
        -- Destroy the SDK connection and callbacks before releasing this call;
        -- clearing the UI alone would leave its pending dial alive.
        call.recovering, call.end_pending = true, true
        call.end_watch_generation = (call.end_watch_generation or 0) + 1
        ready = false
        status("正在重新连接微信通话")
        ui.wait_end(call.id)
        task(function()
            disconnect_sdk()
            log.info("wechat.service", "call_recovery", "disconnected")
            finish(call, "cancelled")
            connect_sdk(provisioning)
            ready = true
            last_sdk_status = nil
            load_contact_page(0, true)
            refresh_status(true)
            log.info("wechat.service", "call_recovery", "connected")
        end, function()
            ready = false
            status("通话恢复失败，请重启设备")
        end)
    end
    local function watch_outgoing_end(call, retry)
        if call.end_deadline and not retry then return end
        local function now_ms()
            local high, low = mcu.ticks2(1)
            return high * 1000000.0 + low
        end
        call.end_watch_generation = (call.end_watch_generation or 0) + 1
        local generation = call.end_watch_generation
        local deadline = now_ms() + 10000
        call.end_deadline = deadline
        task(function()
            while current == call and call.end_watch_generation == generation and now_ms() < deadline do sys.wait(100) end
            if current ~= call or call.end_watch_generation ~= generation then return end
            call.end_pending = false
            ui.end_stalled(call.id)
            notify("结束通话超时，请再次挂断或重启设备")
        end)
    end
    local function outgoing_terminal(call, reason)
        if current ~= call or call.terminal or call.recovering then return end
        call.terminal, call.ending = true, true
        ui.wait_end(call.id)
        watch_outgoing_end(call)
        task(function()
            -- A native terminal may arrive before the audio/camera cleanup.
            -- Keep both the UI and service occupied until that cleanup is idle.
            while current == call and tc.voip_is_busy() do sys.wait(100) end
            if current == call then finish(call, reason) end
        end)
    end
    local function request_outgoing_end(call, reason)
        if current ~= call or call.terminal or call.end_pending or call.recovering then return end
        call.ending = true
        if not call.native_started then
            -- Registration can still be in flight. Its captured call will send
            -- ENDED after RINGING completes; it must never dial or end a newer call.
            finish(call, reason)
            return
        end
        call.end_pending = true
        ui.wait_end(call.id, true)
        -- Only a fresh user/request attempt gets another deadline. A terminal
        -- arriving while cleanup is busy must not extend the current deadline.
        watch_outgoing_end(call, true)
        task(function()
            if current ~= call or call.terminal then return end
            local ret = tc.voip_hangup()
            if current ~= call or call.terminal then return end
            if ret ~= 0 then
                call.end_pending = false
                notify("结束通话失败，请再次挂断", ret)
            end
            -- Zero only submits the request. CALL_ENDED/CALL_FAILED and native
            -- idle are both required before clearing current or reporting ENDED.
        end, function() if current == call then call.end_pending = false end end)
    end
    local function fail_outgoing(call, reason, message, code)
        if current ~= call then return end
        call.failure_notice = true
        finish(call, reason)
        notify(message, code)
    end
    local function controls(call)
        call.control_generation = (call.control_generation or 0) + 1
        local generation = call.control_generation
        task(function()
            if not matching(call) or call.control_generation ~= generation then return end
            local state = ui.get_state()
            if state.phase ~= "active" or not call.talking then return end
            if type(tc.media_controls) ~= "function" then notify("固件缺少音视频控制接口"); return end
            local ret = tc.media_controls(state.muted == true, state.speaker_on ~= false,
                state.type == "video" and state.camera_on ~= false and not call.video_unavailable)
            if matching(call) and ret ~= 0 then notify("音视频控制失败", ret) end
        end)
    end
    media_confirmed = function(call)
        if not matching(call) or not call.native_started or call.talking then return end
        if not ui.connected(call.id) then return end
        call.talking = true
        log.info("wechat.service", "media confirmed")
        controls(call)
    end
    local function choose_user(call)
        local total, users
        if async_contacts then
            local contacts
            total, contacts = contact_snapshot(true, function() return matching(call) end)
            if contacts then
                users = {}
                for _, contact in ipairs(contacts) do users[#users + 1] = contact.open_id end
            end
        else
            total, users = tc.voip_get_user_list(0, 10)
        end
        if type(total) ~= "number" or total < 0 or type(users) ~= "table" then
            return nil, "授权用户查询失败", total
        end
        local wanted = call.target_open_id
        if type(wanted) ~= "string" or wanted == "" then wanted = provisioning.call_open_id end
        if type(wanted) ~= "string" or wanted == "" then wanted = options.call_open_id end
        if type(wanted) == "string" and wanted ~= "" then
            local offset = 0
            while true do
                for _, id in ipairs(users) do
                    if id == wanted then return id end
                end
                offset = offset + 10
                if async_contacts or offset >= total or not matching(call) then break end
                total, users = tc.voip_get_user_list(offset, 10)
                if type(total) ~= "number" or total < 0 or type(users) ~= "table" then
                    return nil, "授权用户查询失败", total
                end
            end
            return nil, "指定呼叫对象不在授权列表中"
        end
        if total == 1 and #users == 1 and type(users[1]) == "string" and users[1] ~= "" then return users[1] end
        if total == 0 then return nil, "请先在微信小程序允许设备呼叫" end
        return nil, "存在多位微信用户，请配置唯一呼叫对象"
    end
    local function integer_digits(value)
        local digits, result = "0123456789", ""
        local negative = value < 0
        if negative then value = -value end
        repeat
            local digit = value % 10
            result = digits:sub(digit + 1, digit + 1) .. result
            value = value // 10
        until value == 0
        return negative and ("-" .. result) or result
    end
    local function new_backend_id(call)
        -- snprintf_ switches %f above 1e9 to exponent notation, including '+'.
        -- Always include this local call's integer epoch/ticks/ID; TRNG bytes
        -- alone may repeat and would collide with the backend's ENDED record.
        local high, low = mcu.ticks2(1)
        local generated = "call-" .. integer_digits(os.time()) .. "-" .. integer_digits(high) ..
            "-" .. integer_digits(low) .. "-" .. call.id
        -- Firmware modules may be read-only userdata; test the operation via
        -- pcall instead of rejecting them with type(module) == "table".
        local ok, bytes = pcall(function()
            return crypto.trng(8)
        end)
        if ok and type(bytes) == "string" and #bytes == 8 then
            local hex, encoded = "0123456789abcdef", {}
            for i = 1, 8 do
                local byte = bytes:byte(i)
                local high, low = byte // 16 + 1, byte % 16 + 1
                encoded[i] = hex:sub(high, high) .. hex:sub(low, low)
            end
            return generated .. "-" .. table.concat(encoded)
        end
        return generated
    end
    local function register_outgoing(call, user)
        if type(call.id) ~= "string" or #call.id > 128 or not call.id:match("^[A-Za-z0-9_-]+$") then
            return false, "主叫标识格式无效"
        end
        local prefix = status_prefix
        if not prefix or not trusted_ca then
            return false, "业务后端地址或服务器证书未配置"
        end
        if type(status_token) ~= "string" or status_token == "" then
            return false, "设备身份认证尚未完成，请稍后重试"
        end
        call.backend_id = new_backend_id(call)
        if #call.backend_id > 128 or not call.backend_id:match("^[A-Za-z0-9_-]+$") then
            return false, "主叫标识生成失败"
        end
        call.open_id, call.report_url = user, prefix .. "/device-call"
        call.registration_attempted, call.registration_inflight = true, true
        local accepted, code, response = outgoing_request(call, "RINGING")
        call.registration_inflight = false
        if call.ended_requested or not matching(call) then
            report_outgoing(call, "ENDED")
            return false
        end
        if not accepted then
            if code == 200 and response and response.accepted == false and response.state == "ENDED" then
                return false, "通话标识已结束，请重新呼叫"
            end
            return false, code and "主叫登记失败，请检查业务后端" or "主叫登记失败，未收到 HTTP 状态码", code
        end
        return true
    end
    local function outgoing_error(call)
        call.registration_inflight = false
        if current ~= call then report_outgoing(call, "ENDED"); return end
        call.failure_notice = true
        request_outgoing_end(call, "failed")
    end

    local function on_action(event)
        if type(event) ~= "table" or event.demo_mode ~= false then return end
        if incoming:action(event) then return end
        if event.action == "start_call" then
            if current then
                if current.id ~= event.call_id then
                    ui.end_call("busy", event.call_id)
                    notify("上一通尚未结束，请稍后重试")
                end
                return
            end
            local call = {id=event.call_id, direction="outgoing", kind=event.type,
                          target_open_id=event.target_open_id}
            current = call
            task(function()
                if not matching(call) then return end
                if not ready or not tc.online() or (not async_contacts and not registered()) then
                    fail_outgoing(call, "not_ready", "微信通话尚未注册"); return
                end
                if tc.voip_is_busy() then fail_outgoing(call, "busy", "设备正在通话中"); return end
                local user, message, code = choose_user(call)
                if not matching(call) then return end
                if not user then fail_outgoing(call, "no_target", message, code); return end
                -- The user-list request may yield; recheck before the actual call.
                if not registered() or tc.voip_is_busy() then
                    fail_outgoing(call, "not_ready", "设备通话状态已变化，请重试"); return
                end
                if not matching(call) then return end
                local announced, reason, http_code = register_outgoing(call, user)
                if not matching(call) then return end
                if not announced then fail_outgoing(call, "failed", reason or "主叫登记失败", http_code); return end
                if not registered() or tc.voip_is_busy() then
                    fail_outgoing(call, "not_ready", "设备通话状态已变化，请重试"); return
                end
                if not matching(call) then return end
                local receive_ret = 0
                if type(tc.remote_video_configure) == "function" then
                    receive_ret = tc.remote_video_configure(false)
                end
                if not matching(call) then return end
                if receive_ret ~= 0 then
                    fail_outgoing(call, "control_error", "视频下行关闭失败", receive_ret); return
                end
                local state = ui.get_state()
                local reset = type(tc.media_controls) == "function" and
                    tc.media_controls(state.muted == true, state.speaker_on ~= false,
                        state.type == "video" and state.camera_on ~= false) or nil
                if not matching(call) then return end
                if reset ~= 0 then fail_outgoing(call, "control_error", "音视频状态重置失败", reset); return end
                call.native_started = true
                local ret = tc.voip_call(user, call.backend_id, call.kind == "video" and 1 or 0, 0, call.id)
                if current == call and ret ~= 0 then
                    call.native_started = false -- The synchronous request was not submitted.
                    fail_outgoing(call, "failed", "呼叫失败", ret)
                elseif current == call then
                    reconcile_terminal(true)
                end
            end, function() outgoing_error(call) end)
        elseif event.action == "answer_call" then
            local call = current
            if not call or call.id ~= event.call_id or call.direction ~= "incoming" or call.answer_requested then return end
            call.answer_requested = true
            task(function()
                if not matching(call) or ui.get_state().phase ~= "connecting" then return end
                if not ready then notify("微信通话尚未就绪"); return end
                local reset = type(tc.media_controls) == "function" and
                    tc.media_controls(false, true, call.kind == "video") or nil
                if not matching(call) then return end
                if reset ~= 0 then
                    notify("音视频状态重置失败", reset)
                    local rejected = tc.voip_join(call.id, 11)
                    if matching(call) then
                        if rejected == 0 then finish(call, "control_error")
                        else notify("拒接失败，请结束后重试", rejected) end
                    end
                    return
                end
                call.native_started = true
                local ret = tc.voip_join(call.id, 0)
                if matching(call) and ret ~= 0 then notify("接听失败，请结束后重试", ret) end
            end)
        elseif event.action == "end_call" then
            local call = current
            if not call or call.id ~= event.call_id then return end
            if call.direction == "outgoing" then
                request_outgoing_end(call, event.reason or "hangup")
                return
            end
            if call.ending then return end
            call.ending = true
            task(function()
                -- The UI is already home. Keep the captured ID/current owner until
                -- this cleanup completes; late tasks cannot end a later native call.
                if current ~= call then return end
                local ret = 0
                if call.direction == "incoming" and not call.native_started then
                    if ready then ret = tc.voip_join(call.id, 11) end
                elseif call.native_started then
                    ret = tc.voip_hangup()
                end
                if current ~= call then return end
                if ret == 0 then finish(call, event.reason or "hangup")
                else notify("结束通话失败，请检查设备状态", ret) end
            end)
        elseif event.action == "toggle_mute" or event.action == "toggle_speaker" or event.action == "toggle_camera" then
            local call = current
            if call and call.id == event.call_id then
                controls(call)
            end
        end
    end

    incoming = require("incoming_call").new({ui=ui, options=options, notify=notify, controls=controls,
        current=function() return current end, set_current=function(value)
            current = value
            if value then reconcile_terminal(true) end
        end,
        tc=function() return tc end, ready=function() return ready end, accept_incoming=accept_incoming})
    sys.subscribe("WECHAT_CALL_ACTION", on_action)
    sys.subscribe("TC_IOT_CONTACTS_REQUEST", function(offset)
        if sdk_recovering then return end
        if sdk_28 and tc then
            local _, reason = tc.voip_is_registered()
            if reason == "query_timeout" or contacts_recovery_failed then
                recover_contacts(offset)
                return
            end
        end
        task(function() load_contact_page(offset) end, function()
            if type(ui.set_contacts) == "function" then
                ui.set_contacts(nil, nil, offset, "联系人同步失败，请重试")
            end
        end)
    end)
    sys.subscribe("TC_IOT_INCOMING", function(id)
        if type(id) ~= "string" or id == "" then return end
        if not accept_incoming(id) then return end
        if current then
            if current.id ~= id then notify("设备已有通话，忽略新的来电提示") end
            return
        end
        -- This SDK notification has no verified audio/video discriminator.
        local ok, ui_id = ui.incoming("video", id)
        if ok then
            current = {id=ui_id, direction="incoming", kind="video"}
            notify("收到微信来电")
        end
    end)
    sys.subscribe("TC_IOT_INCOMING_BUSY", function(id)
        if type(id) ~= "string" or id == "" then return end
        task(function()
            -- A queued busy notice must not reject a room adopted meanwhile.
            if not tc or (current and current.id == id) then return end
            tc.voip_join(id, 9)
        end)
    end)
    sys.subscribe("TC_IOT_TALKING", function(id)
        if sdk_28 then return end -- SDK 2.8 uses the correlated two-party confirmation below.
        local call = current
        if not call or call.id ~= id or call.ending or not matching(call) then return end
        if call.direction == "incoming" and not call.native_started then return end
        if call.direction == "outgoing" and not call.native_started then return end
        if call.talking then return end
        if not ui.connected(call.id) then return end
        call.talking = true
        report_state(call, "TALKING")
        controls(call)
    end)
    sys.subscribe("TC_IOT_MEDIA_STARTED", function(id)
        local call = current
        if call and call.native_incoming and call.id == id then incoming:media_started(call); return end
        if not sdk_28 or not call or call.id ~= id or call.direction ~= "outgoing" or
            not call.native_started or not matching(call) then return end
        call.local_media_ready = true
        report_outgoing(call, "MEDIA_READY")
    end)
    sys.subscribe("TC_IOT_MEDIA_ERROR", function(id, code)
        local call = current
        if not call or call.id ~= id or not call.native_started or not matching(call) then return end
        if ui.end_call("media_error", id) then
            notify(code == -32001 and "设备内存不足，正在结束通话" or "音视频连接失败，正在结束通话", code)
        end
    end)
    local function ended(id, reason)
        local call = current
        if call and call.id == id then
            if call.native_incoming then incoming:terminal(call, reason)
            elseif call.direction == "outgoing" and call.native_started then outgoing_terminal(call, reason)
            else finish(call, reason) end
        end
    end
    -- The msgbus can drop an event when full. Reconcile the native generation,
    -- including a terminal delivered before the asynchronous Lua start returns.
    reconcile_terminal = function(just_started)
        local call = current
        if not sdk_28 or not call or call.terminal or call.recovering or
            not (call.native_incoming or call.native_started) then return end
        local state = tc.voip_state()
        if not state or state.ended_generation == nil then return end
        if state.id == call.id and state.generation > 0 then
            call.native_generation = state.generation
        elseif state.ended_id == call.id and state.ended_generation > 0 and
            (not call.native_generation or state.ended_generation == call.native_generation) then
            ended(call.id, state.ended_topic == "TC_IOT_CALL_FAILED" and "failed" or "remote_end")
        elseif just_started or (call.native_generation and call.native_generation ~= state.generation) then
            -- The SDK has a single native call. If a successful start/adoption
            -- no longer owns it, a subsequent terminal may have replaced ours.
            ended(call.id, "remote_end")
        end
    end
    sys.subscribe("TC_IOT_CALL_ENDED", function(id) ended(id, "remote_end") end)
    sys.subscribe("TC_IOT_CANCELLED", function(id) ended(id, "cancelled") end)
    sys.subscribe("TC_IOT_CALL_FAILED", function(id, code)
        local call = current
        if call and call.native_incoming and call.id == id then
            incoming:terminal(call, "failed")
            notify("来电已结束", code)
            return
        end
        if call and call.direction == "outgoing" and call.id == id then
            if call.native_started then
                call.failure_notice = true
                outgoing_terminal(call, "failed")
                notify("呼叫失败", code)
            else fail_outgoing(call, "failed", "呼叫失败", code) end
        end
    end)
    sys.subscribe("TC_IOT_HANGUP_ERROR", function(id, code)
        local call = current
        if not call or call.direction ~= "outgoing" or call.id ~= id or call.terminal or not call.ending then return end
        if sdk_28 and code == -3 then recover_outgoing(call); return end
        if call.recovering then return end
        call.end_pending = false
        notify("结束通话失败，请再次挂断", code)
    end)
    sys.subscribe("TC_IOT_AUTHORIZED", function() task(refresh_status) end)

    status("正在准备微信通话")
    task(function()
        local ok, cfg = true, supplied_config
        if not cfg then ok, cfg = pcall(require, "tc_iot_config") end
        if not ok or type(cfg) ~= "table" then status("设备通话配置未完成"); return end
        for _, key in ipairs({"product_id", "device_name", "device_secret", "model_id", "wxa_appid", "wifi_ssid"}) do
            local value = cfg[key]
            if type(value) ~= "string" or value == "" or value:find("YOUR_", 1, true) then
                status("设备通话配置未完成"); return
            end
        end
        provisioning = cfg
        if type(ui.set_contact_identity) == "function" then
            ui.set_contact_identity({product_id=cfg.product_id, device_name=cfg.device_name, wxa_appid=cfg.wxa_appid})
        end
        status_url = type(cfg.call_status_url) == "string" and cfg.call_status_url ~= "" and
            cfg.call_status_url or "https://wxvoip.luatos.com/api/twecall/device-status"
        status_prefix = status_url:match("^(https://[^/]+/.-)/device%-status$")
        local ca_override = type(cfg.call_status_ca) == "string" and cfg.call_status_ca ~= ""
        local ca_error, ca_input_bytes
        trusted_ca, ca_error, ca_input_bytes = https_json.ca(ca_override and cfg.call_status_ca or nil)
        log.info("wechat.service", "ca", ca_override and "configured" or "builtin_der",
            "input_bytes", ca_input_bytes, "der_bytes", trusted_ca and #trusted_ca or 0, "result", ca_error or "ok")
        if not trusted_ca then status("服务器证书无效，请检查配置"); return end
        -- Business tokens are issued by authenticate_device(), never configured.
        local sdk = tc_iot
        if type(sdk) ~= "table" then status("固件未包含腾讯通话模块"); return end
        tc = sdk
        local version = "unavailable"
        if type(tc.sdk_version) == "function" then
            local version_ok, value = pcall(tc.sdk_version)
            if version_ok and type(value) == "string" then version = value end
        end
        sdk_28 = version == "2.8.221"
        async_contacts = type(tc.voip_contacts_refresh) == "function" and type(tc.voip_contacts_page) == "function"
        log.info("tc_iot", "sdk_version", version)
        status("正在连接无线网络")
        if not network_ready then
            wlan.init()
            wlan.connect(cfg.wifi_ssid, cfg.wifi_password or "")
            while not socket.adapter(socket.LWIP_STA) do sys.waitUntil("IP_READY", 1000) end
            socket.sntp()
            sys.waitUntil("NTP_UPDATE", 10000)
        end
        sys.subscribe("NTP_UPDATE", function() task(function() tc.set_time(os.time()) end) end)
        tc.set_time(os.time())
        status("正在连接腾讯设备服务")
        connect_sdk(cfg)
        ready = true
        if type(ui.set_contacts) == "function" then
            task(function() load_contact_page(0, true) end, function()
                ui.set_contacts(nil, nil, 0, "联系人同步失败，请重试")
            end)
        end
        task(function()
            local warned = false
            while true do
                if not auth_ready then
                    local ok, message, code = authenticate_device()
                    if ok then
                        log.info("wechat.service", "设备身份认证成功")
                        if warned then notify("设备身份认证已恢复") end
                        warned = false
                    elseif not warned then
                        notify(message or "设备身份认证失败，请检查网络", code)
                        warned = true
                    end
                end
                sys.wait(10000)
            end
        end)
        local ret = tc.camera_warmup()
        if ret ~= 0 then notify("摄像头预热请求失败", ret) end
        refresh_camera_status()
        refresh_status()
        -- The initial UI request also supplies the first authorization snapshot.
        local status_polls = 0
        while true do
            sys.wait(1000)
            reconcile_terminal()
            refresh_camera_status()
            status_polls = status_polls + 1
            if status_polls == 10 then
                status_polls = 0
                refresh_status(true)
                task(refresh_contacts)
            end
        end
    end)
    return true
end

return M
