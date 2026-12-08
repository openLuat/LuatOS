-- Local AirCAMERA_1034 test screen. UART commands run in face_service tasks.
local face = require("face_service")
local M, active = {}, nil
local green, ink, muted = 0x2D7764, 0x263B38, 0x60726C
local positions = {"未检测到人脸", "人脸偏上", "人脸偏下", "人脸偏左", "人脸偏右",
    "距离较远", "距离较近", "眉部有遮挡", "眼部有遮挡", "面部有遮挡", "请正对摄像头"}

local function label(parent, text, x, y, w, h, size, color, align)
    return airui.label({parent=parent, text=text, x=x, y=y, w=w, h=h, font="hzfont",
        font_size=size, color=color, align=align or airui.TEXT_ALIGN_LEFT})
end

local function button(view, parent, text, x, y, w, fn, primary)
    airui.container({parent=parent, x=x, y=y, w=w, h=56, radius=12,
        color=primary and green or 0xFFFFFF, border_color=0xDAE5DD, border_width=1})
    label(parent, text, x, y+15, w, 30, 18, primary and 0xFFFFFF or green, airui.TEXT_ALIGN_CENTER)
    airui.button({parent=parent, x=x, y=y, w=w, h=56,
        style={bg_opa=0, border_width=0, pad=0}, on_click=function()
            sys.timerStart(function() if active == view then fn() end end, 1)
        end})
end

local function operate(view, fn, arg)
    view.confirm_delete = false
    local ok, err = fn(arg)
    if not ok and active == view then view.result:set_text(face.message_for(err)) end
end

local refresh
local function dismiss(view, why)
    if active ~= view then return end
    active = nil
    view.root:destroy()
    view.on_close(why)
    if why == "retry" then view.reopen() end
end

local function connect(view)
    view.confirm_delete = false
    view.result:set_text("正在连接摄像头")
    local ok, err = face.open({face_uart=view.uart, is_call_busy=view.is_call_busy,
        on_event=function(e)
            if active ~= view then return end
            if e.state == "closed" then dismiss(view, view.leaving or "call"); return end
            if e.event == "face_state" then
                if view.last_position ~= e.face_state then
                    view.last_position = e.face_state
                    view.hint:set_text(positions[e.face_state] or "请保持正面，等待识别结果。")
                end
                return
            end
            view.last_position = nil
            if e.event == "state" and e.state == "busy" then
                local operation = {register="正在录入", verify="正在验证", delete="正在删除"}
                view.result:set_text(operation[e.operation] or "请稍候")
            end
            if e.event == "result" or e.state == "error" then
                if not e.ok then
                    local detail = e.message or face.message_for(e.code)
                    if e.uncertain and not detail:find("核对", 1, true) then detail = detail .. "，结果待核对" end
                    view.result:set_text(detail)
                    if e.operation == "close" then view.leaving = nil end
                elseif e.operation == "register" then
                    view.result:set_text("录入成功，人脸编号 " .. e.user_id)
                elseif e.operation == "verify" then
                    local detail = e.created_id and (e.matches_created and "，与本次录入一致" or "，与本次录入不同") or ""
                    view.result:set_text("识别成功，人脸编号 " .. e.user_id .. detail)
                elseif e.operation == "delete" then
                    view.result:set_text("已删除本次测试人脸")
                elseif e.operation == "open" then
                    view.result:set_text("摄像头已就绪")
                end
            end
            refresh(view)
        end})
    if not ok then view.result:set_text(face.message_for(err)) end
    refresh(view)
end

refresh = function(view)
    if active ~= view then return end
    local state = face.get_state()
    local mode, id = state.state, state.created_id
    local key = table.concat({tostring(mode), tostring(state.operation), tostring(id), tostring(view.confirm_delete)}, "/")
    if view.key == key then return end
    view.key = key
    if view.row then view.row:destroy() end
    view.row = airui.container({parent=view.root, x=42, y=385, w=940, h=80, color=0xF5F4EE})
    if mode == "ready" then
        if view.confirm_delete and id then
            view.hint:set_text("删除后需要重新录入。确定删除测试人脸 " .. id .. " 吗？")
            button(view, view.row, "确认删除", 0, 4, 215,
                function() operate(view, face.delete_created, id); refresh(view) end, true)
            button(view, view.row, "取消", 235, 4, 215, function() view.confirm_delete=false; refresh(view) end)
        else
            view.hint:set_text("请正对摄像头。首次测试先录入，再验证两次返回的编号是否相同。")
            if not id then
                button(view, view.row, "录入测试人脸", 0, 4, 230, function() operate(view, face.register) end, true)
            end
            button(view, view.row, "验证人脸", id and 0 or 248, 4, 200, function() operate(view, face.verify) end, id ~= nil)
            if id then
                button(view, view.row, "删除本次录入", 220, 4, 223,
                    function() view.confirm_delete=true; refresh(view) end)
            end
        end
    elseif mode == "opening" or mode == "closing" then
        view.hint:set_text("正在准备摄像头，请稍候。")
    elseif mode == "busy" then
        view.hint:set_text(state.operation == "delete" and "正在删除测试人脸。" or "请保持正面对准摄像头，等待结果。")
    else
        view.hint:set_text("请检查摄像头供电、USB 和 UART 接线，再重新连接。")
        button(view, view.row, "重新连接", 0, 4, 215, function() M.close("retry") end, true)
    end
end

function M.visible() return active ~= nil end

function M.open(camera, is_call_busy, on_close, reopen)
    if active or is_call_busy() then return false end
    local view = {uart=camera.face_uart, is_call_busy=is_call_busy, on_close=on_close, reopen=reopen}
    active = view
    view.root = airui.container({x=0, y=0, w=1024, h=600, color=0xF5F4EE})
    label(view.root, "AirCAMERA_1034", 44, 26, 500, 40, 20, green)
    label(view.root, "人脸识别测试", 42, 78, 750, 65, 36, ink)
    label(view.root, "人脸模板保存在摄像头内。请由测试者本人操作。", 44, 155, 924, 44, 20, muted)
    view.result = label(view.root, "", 44, 225, 925, 72, 27, ink)
    view.hint = label(view.root, "", 44, 302, 925, 72, 18, muted)
    button(view, view.root, "返回", 44, 510, 185, function() M.close("back") end)
    connect(view)
    return true
end

function M.close(why)
    local view = active
    if not view then return end
    view.leaving = why
    local ok, err = face.close(why)
    if active ~= view then return end
    if why ~= "back" and why ~= "retry" or face.get_state().state == "closed" then
        dismiss(view, why)
    elseif not ok then
        view.leaving = nil
        view.result:set_text(face.message_for(err))
        refresh(view)
    end
end

return M
