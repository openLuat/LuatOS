-- AirCAMERA_1034 test service. UART2 is reserved for exfacecam; USB belongs to
-- tc_iot. No automatic enrollment, deletion, module reset or USB initialization.
-- All public operations return accepted, reason; results arrive via on_event.
local sys = require("sys")
local face = require("exfacecam")
local M = {}
local current, created
local sequence = 0

local messages = {
    [1]="模组拒绝操作", [2]="模组已中止操作", [4]="模组摄像头异常",
    [5]="模组内部错误", [6]="模组参数错误", [7]="模组存储不足",
    [8]="未识别到已录入用户", [9]="模组用户已满", [10]="此人脸已录入，请使用验证",
    [12]="活体检测未通过", [13]="模组识别超时", [14]="模组权限不足",
    timeout="串口回应超时，结果待核对", cancelled="操作已取消",
    result_pending="上次指令结果未决，请先核对，勿重复录入",
    invalid_reply="模组回应不完整，结果待核对", write_failed="串口发送失败",
    module_restarted="模组已重新启动，本次结果待核对",
    busy="人脸操作正在进行", call_busy="通话优先，人脸测试已退出",
    invalid_name="名称需为1至32字节，不能包含空字符",
    created_exists="本次已有测试人脸，请先验证或确认清除",
    not_created="只允许清除此测试服务本次确认新录入的ID",
    identity_changed="用户信息已改变，未执行清除",
    enrollment_unconfirmed="已收到录入结果，但入库信息未确认",
    camera_timeout="等待摄像头停止超时", camera_unavailable="固件不支持人脸测试摄像头模式",
    camera_enter_failed="摄像头模式切换失败", delete_unconfirmed="清除结果待核对",
    camera_release_failed="摄像头模式释放失败", already_open="人脸服务尚未关闭",
    uart_owned="人脸串口已由其他 exfacecam 使用者打开", not_ready="人脸服务未就绪",
    invalid_uart="此测试服务仅支持UART2", invalid_parameter="人脸测试参数错误",
    not_open="人脸串口未打开", invalid_id="人脸用户ID无效",
    invalid_timeout="人脸操作超时参数无效", uart_setup_failed="UART2初始化失败",
    already_deleted="此测试用户已不存在，已结束清除确认",
    internal_error="人脸服务异常", late_reply="收到已取消或超时指令的迟到回应，请核对结果",
}

local function valid_id(id)
    return type(id) == "number" and id % 1 == 0 and id >= 0 and id <= 65535
end

local function live(ctx)
    return current == ctx and not ctx.closed
end

local function snapshot(ctx)
    local s = {state=ctx and ctx.state or "closed", busy=ctx and ctx.busy or false,
        operation=ctx and ctx.operation, created_id=created and created.id,
        code=ctx and ctx.code, uncertain=ctx and ctx.uncertain or false,
        count=ctx and ctx.count}
    if ctx and ctx.ids then
        s.ids = {}
        for i, id in ipairs(ctx.ids) do s.ids[i] = id end
    end
    return s
end

local function emit(ctx, event, extra)
    if current ~= ctx then return end
    local e = snapshot(ctx)
    e.event = event
    for key, value in pairs(extra or {}) do e[key] = value end
    e.message = e.message or (e.code ~= nil and M.message_for(e.code) or nil)
    if ctx.on_event then
        local ok = pcall(ctx.on_event, e)
        if not ok then log.warn("face.service", "event callback failed") end
    end
end

local function call_busy(ctx)
    if not ctx.is_call_busy then return false end
    local ok, busy = pcall(ctx.is_call_busy)
    return not ok or busy == true
end

local function camera_mode(ctx, enabled)
    local ok, code = pcall(ctx.tc.camera_face_mode, enabled)
    if not ok or type(code) ~= "number" then return -999 end
    return code
end

local function transport_uncertain(code)
    return code == "timeout" or code == "cancelled" or code == "invalid_reply"
        or code == "write_failed" or code == "module_restarted" or code == "internal_error"
end

local function finish(ctx, ok, detail)
    if not live(ctx) then return end
    detail = detail or {}
    ctx.busy, ctx.mutating = false, false
    ctx.state = ctx.operation == "open" and not ok and "error" or "ready"
    ctx.code, ctx.uncertain = detail.code, detail.uncertain == true
    detail.ok = ok
    emit(ctx, "result", detail)
end

local function run(ctx, operation, fn)
    ctx.busy, ctx.operation, ctx.code, ctx.uncertain = true, operation, nil, false
    ctx.state = operation == "open" and "opening" or "busy"
    emit(ctx, "state")
    sys.taskInit(function()
        if not live(ctx) then return end
        local ok = pcall(fn)
        if not ok and live(ctx) then
            -- Do not let an exception leave a pending UART operation behind.
            if ctx.owns_uart then face.cancel() end
            finish(ctx, false, {code="internal_error", uncertain=ctx.mutating == true})
        end
    end)
end

local function available()
    local ctx = current
    if not ctx or ctx.closed or ctx.state ~= "ready" then
        return nil, ctx and ctx.busy and "busy" or "not_ready"
    end
    if ctx.busy then return nil, "busy" end
    if call_busy(ctx) then M.close("call"); return nil, "call_busy" end
    return ctx
end

local function update_list(ctx)
    local ok, count, ids = face.list()
    if not live(ctx) then return false, "cancelled" end
    if not ok then return false, count end
    if type(count) ~= "number" or type(ids) ~= "table" or #ids ~= count then
        return false, "invalid_reply"
    end
    for _, id in ipairs(ids) do
        if not valid_id(id) then return false, "invalid_reply" end
    end
    ctx.count, ctx.ids = count, ids
    return true, ids
end

local function state_callback(ctx)
    return function(state, left, top, right, bottom, yaw, pitch, roll)
        if not live(ctx) then return end
        emit(ctx, "face_state", {face_state=state, left=left, top=top,
            right=right, bottom=bottom, yaw=yaw, pitch=pitch, roll=roll})
    end
end

-- on_event receives state/result/face_state events. is_call_busy must be a
-- non-yielding predicate. Native preemption also closes this service.
function M.open(options)
    if current and (not current.closed or current.releasing or current.camera_requested) then
        return false, "already_open"
    end
    options = options or {}
    if type(options) ~= "table" then return false, "invalid_parameter" end
    local port = options.face_uart or 2
    if port ~= 2 then return false, "invalid_uart" end
    local tc = rawget(_G, "tc_iot")
    if type(tc) ~= "table" then
        local ok, value = pcall(require, "tc_iot")
        if ok then tc = value end
    end
    if type(tc) ~= "table" or type(tc.camera_face_mode) ~= "function" then
        return false, "camera_unavailable"
    end
    if face.is_open() then return false, "uart_owned" end
    local ctx = {tc=tc, on_event=options.on_event, is_call_busy=options.is_call_busy,
        face_uart=port, closed=false, owns_uart=false, state="opening"}
    if call_busy(ctx) then return false, "call_busy" end
    current = ctx
    run(ctx, "open", function()
        ctx.camera_requested = true
        local code
        for attempt = 0, 200 do
            if not live(ctx) then return end
            if call_busy(ctx) then M.close("call"); return end
            code = camera_mode(ctx, true)
            if code ~= 1 or attempt == 200 then break end
            sys.wait(50)
        end
        if not live(ctx) then return end
        if code ~= 0 then
            finish(ctx, false, {code=code == 1 and "camera_timeout" or "camera_enter_failed", native_code=code})
            return
        end
        -- This service owns UART2 from here until close; no other callback or
        -- raw UART read is installed by the test UI.
        if face.is_open() then finish(ctx, false, {code="uart_owned"}); return end
        ctx.owns_uart = true
        local opened, err = face.open({face_uart=ctx.face_uart, on_late=function(mid, result)
            if live(ctx) then
                emit(ctx, "result", {ok=false, code="late_reply", uncertain=true,
                    operation=({[0x11]="open",[0x1d]="register",[0x12]="verify",[0x20]="delete"})[mid] or "query",
                    command=mid, module_code=result})
            end
        end})
        if not live(ctx) then return end
        if not opened then finish(ctx, false, {code=err}); return end
        local listed, list_err = update_list(ctx)
        if not listed then finish(ctx, false, {code=list_err}); return end
        finish(ctx, true)
    end)
    return true
end

function M.register(name)
    local ctx, err = available()
    if not ctx then return false, err end
    if created then return false, "created_exists" end
    sequence = sequence + 1
    name = name or ("face_test_" .. tostring(os.time()) .. "_" .. sequence)
    if type(name) ~= "string" or #name < 1 or #name > 32 or name:find("\0", 1, true) then
        return false, "invalid_name"
    end
    run(ctx, "register", function()
        local listed, ids = update_list(ctx)
        if not listed then finish(ctx, false, {code=ids}); return end
        local before = {}
        for _, id in ipairs(ids) do before[id] = true end
        ctx.mutating = true
        local ok, id = face.register({name=name, admin=false, timeout=15, on_state=state_callback(ctx)})
        if not live(ctx) then return end
        if not ok then finish(ctx, false, {code=id, uncertain=transport_uncertain(id)}); return end
        if not valid_id(id) or before[id] then
            finish(ctx, false, {code="invalid_reply", uncertain=true}); return
        end
        local queried, info = face.query(id)
        if not live(ctx) then return end
        if not queried or type(info) ~= "table" or info.name ~= name or info.admin ~= 0 then
            finish(ctx, false, {code="enrollment_unconfirmed", cause=info, user_id=id, uncertain=true}); return
        end
        -- Only a new ID absent before enrollment, with matching ordinary-user
        -- details, is eligible for the explicit delete_created confirmation.
        created = {id=id, name=name, admin=0}
        local refreshed, refresh_err = update_list(ctx)
        if not refreshed then
            finish(ctx, false, {code="enrollment_unconfirmed", cause=refresh_err,
                user_id=id, uncertain=true}); return
        end
        local found = false
        for _, entry in ipairs(ctx.ids) do if entry == id then found = true end end
        if not found then
            created = nil
            finish(ctx, false, {code="enrollment_unconfirmed", user_id=id, uncertain=true}); return
        end
        finish(ctx, true, {user_id=id, info=info})
    end)
    return true
end

function M.verify()
    local ctx, err = available()
    if not ctx then return false, err end
    run(ctx, "verify", function()
        local ok, info = face.verify({timeout=15, on_state=state_callback(ctx)})
        if not live(ctx) then return end
        if not ok then finish(ctx, false, {code=info, uncertain=transport_uncertain(info)}); return end
        if type(info) ~= "table" or not valid_id(info.user_id) then
            finish(ctx, false, {code="invalid_reply", uncertain=true}); return
        end
        finish(ctx, true, {user_id=info.user_id, info=info,
            matches_created=created ~= nil and created.id == info.user_id})
    end)
    return true
end

-- The caller must confirm this exact ID with the user before calling.
-- No general delete/clear API is exposed by this test service.
function M.delete_created(id)
    local ctx, err = available()
    if not ctx then return false, err end
    if not created or not valid_id(id) or created.id ~= id then return false, "not_created" end
    local target = created
    run(ctx, "delete", function()
        local queried, info = face.query(id)
        if not live(ctx) then return end
        if not queried then
            if info == face.MR_FAILED4_UNKNOWNUSER then
                created = nil
                for index, entry in ipairs(ctx.ids or {}) do
                    if entry == id then table.remove(ctx.ids, index); break end
                end
                if ctx.ids then ctx.count = #ctx.ids end
                finish(ctx, true, {user_id=id, code="already_deleted"})
            else finish(ctx, false, {code=info}) end
            return
        end
        if type(info) ~= "table" or info.name ~= target.name or info.admin ~= target.admin then
            created = nil
            finish(ctx, false, {code="identity_changed"}); return
        end
        ctx.mutating = true
        local deleted, code = face.delete(id)
        if not live(ctx) then return end
        if not deleted then finish(ctx, false, {code=code, uncertain=transport_uncertain(code)}); return end
        local listed, ids = update_list(ctx)
        if not listed then finish(ctx, false, {code=ids, uncertain=true}); return end
        for _, entry in ipairs(ids) do
            if entry == id then finish(ctx, false, {code="delete_unconfirmed", uncertain=true}); return end
        end
        created = nil
        finish(ctx, true, {user_id=id})
    end)
    return true
end

function M.close(reason)
    local ctx = current
    if not ctx then return true end
    if ctx.releasing then return true end
    if ctx.closed and not ctx.camera_requested then return true end
    local operation, uncertain = ctx.operation, ctx.mutating == true
    ctx.closed, ctx.busy, ctx.releasing = true, false, true
    ctx.state, ctx.operation = "closing", "close"
    if ctx.owns_uart then
        face.cancel()
        face.close()
        ctx.owns_uart = false
    end
    local function complete(code)
        if current ~= ctx then return end
        ctx.releasing = false
        ctx.state = code == 0 and "closed" or "error"
        ctx.camera_requested = code ~= 0
        ctx.code = code == 0 and (reason == "call" and "call_busy" or "cancelled") or "camera_release_failed"
        ctx.uncertain = uncertain
        emit(ctx, "result", {ok=code == 0, code=ctx.code, native_code=code,
            interrupted_operation=operation, uncertain=uncertain, reason=reason})
    end
    local code = ctx.camera_requested and camera_mode(ctx, false) or 0
    if code ~= -3 then complete(code); return code == 0, code == 0 and nil or "camera_release_failed" end
    emit(ctx, "state")
    -- A short native mutex handoff is the only retry here. Never retry a UART
    -- enrollment/deletion. New open is blocked until this release has ended.
    sys.taskInit(function()
        for _ = 1, 10 do
            sys.wait(50)
            if current ~= ctx then return end
            code = camera_mode(ctx, false)
            if code ~= -3 then break end
        end
        complete(code)
    end)
    return true
end

M.cancel = M.close

function M.get_state()
    return snapshot(current)
end

function M.message_for(code)
    return messages[code] or ("人脸操作失败：" .. tostring(code or "unknown"))
end

sys.subscribe("TC_IOT_CAMERA_FACE_CLOSED", function()
    if current and not current.closed then M.close("call") end
end)

return M
