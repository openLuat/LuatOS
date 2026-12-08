-- 1024×600 AirUI 原生控件、简化背景及从参考 HTML 提取的小图标。
local model_lib = require("call_model")
local notes_lib = require("contact_notes")
local coverage = require("font_coverage")
local M = {}
local config, model, root, widgets, timer_id, render_timer_id
local tick
local rendered_screen, rendered_phase, rendered_call_id, dirty, toast_text, toast_until
local service_status, camera_status
local contacts_total, contacts_items, contacts_offset, contacts_error, contacts_loading
local selected_contact, contacts_revision, rendered_contacts
local contact_notes, remark_editor, rendered_editor
local face_view
local C = {ink=0xF2F8FF, muted=0xA4B6CB, cyan=0x63E0E3, pale=0xC5F1ED}

local function known_glyph(cp)
    return (config.common_font_loaded and coverage.common or coverage.fixed)(cp)
end

local function contact_label(contact, index)
    local name = contact_notes and contact_notes:get(contact.open_id) or contact.name
    local ok, display = pcall(function()
        if type(name) ~= "string" or name == "" then return false end
        local parts, count, readable = {}, 0, false
        for _, cp in utf8.codes(name) do
            count = count + 1
            if count > 16 then parts[#parts+1] = "…"; break end
            local known = known_glyph(cp)
            parts[#parts+1] = known and utf8.char(cp) or "?"
            readable = readable or (known and cp ~= 32)
        end
        return readable and table.concat(parts) or nil
    end)
    name = ok and display or "微信用户"
    return tostring(index) .. ". " .. name .. " (" .. contact.open_id:sub(-4) .. ")"
end

local function now_ms()
    local high, low = mcu.ticks2(1)
    -- 用浮点乘数避免32位Lua整数在长时间开机后溢出。
    return high * 1000000.0 + low
end

local function request_render()
    dirty = true
    -- 合并同一轮事件；离开触摸回调后再修改控件，不必等待下一轮轮询。
    if not render_timer_id then
        render_timer_id = sys.timerStart(function()
            render_timer_id = nil
            if model then tick() end
        end, 1)
    end
end

local function asset(name)
    return config.asset_path .. name .. (name:sub(1, 3) == "bg_" and ".jpg" or ".png")
end

local function box(parent, x, y, w, h, color, radius, border)
    return airui.container({parent=parent, x=x, y=y, w=w, h=h,
        color=color, radius=radius or 0, border_color=border, border_width=border and 1 or 0})
end

local function label(parent, text, x, y, w, size, color, align, height)
    return airui.label({parent=parent, text=text, x=x, y=y, w=w,
        h=height or (size + 10), font="hzfont", font_size=size,
        color=color or C.ink, align=align or airui.TEXT_ALIGN_LEFT})
end

-- Dynamic ASCII clock uses the firmware bitmap default font.
-- Chinese labels keep explicit hzfont; rectangles and 1Hz updates are unchanged.
local function numeric_label(parent, text, x, y, w, size, color, align, height)
    return airui.label({parent=parent, text=text, x=x, y=y, w=w,
        h=height or (size + 10), color=color or C.ink,
        align=align or airui.TEXT_ALIGN_LEFT})
end

local function image(parent, name, x, y, w, h)
    return airui.image({parent=parent, src=asset(name), x=x, y=y, w=w, h=h, fit="contain"})
end

local function hit(parent, x, y, w, h, radius, callback)
    return airui.button({parent=parent, x=x, y=y, w=w, h=h,
        style={bg_opa=0, border_width=0, radius=radius, pad=0,
            pressed_bg_color=C.cyan, pressed_bg_opa=0, focus_outline_width=0},
        on_click=callback})
end

local function toast(text)
    toast_text, toast_until = text, now_ms() + 2200
    request_render()
end

local function update_clock()
    local now = now_ms()
    if widgets.clock_checked_at and now - widgets.clock_checked_at < 1000 then return end
    widgets.clock_checked_at = now
    local dt = os.date("*t")
    -- 未校时的开发板显示 --:--，避免把启动时刻当作真实时间。
    local value = dt.year >= 2025 and string.format("%02d:%02d", dt.hour, dt.min) or "--:--"
    if widgets.clock_value ~= value then
        widgets.clock:set_text(value)
        widgets.clock_value = value
    end
end

-- Warm, high-contrast palette shared by the home and call pages.
local H = {bg=0xF5F4EE, card=0xFFFFFF, ink=0x263B38, muted=0x71827C,
    green=0x2D7764, pale=0xE5F1EA, line=0xDAE5DD, warm=0xF1E9D9}

local function show_home_if_visible()
    if root then root:set_hidden(config.provisioning_visible == true or (face_view and face_view.visible()) == true) end
end

function M.open_face_test(on_back)
    if not config.face_camera or not model or model.phase ~= "idle" then return false end
    face_view = face_view or require("face_ui")
    local opened = face_view.open(config.face_camera,
        function() return not model or model.phase ~= "idle" end,
        function(reason)
            show_home_if_visible()
            if reason == "back" and on_back then on_back() end
        end,
        function() M.open_face_test(on_back) end)
    if opened then show_home_if_visible() end
    return opened
end

local function topbar()
    box(root, 42, 24, 42, 42, H.green, 14)
    label(root, "微", 42, 32, 42, 21, 0xFFFFFF, airui.TEXT_ALIGN_CENTER)
    label(root, "微信通话", 98, 26, 210, 20, H.ink)
    label(root, config.common_font_loaded == false and "中文字库待安装" or "设备通话", 99, 51, 180, 12, H.muted)
    if config.face_camera and model.screen == "home" and not remark_editor then
        box(root, 200, 25, 136, 44, H.card, 12, H.line)
        label(root, "人脸测试", 200, 38, 136, 14, H.green, airui.TEXT_ALIGN_CENTER)
        hit(root, 200, 25, 136, 44, 12, function()
            sys.timerStart(function() M.open_face_test() end, 1)
        end)
    end
    if config.provisioning_mode == "air8608" and model.screen == "home" and not remark_editor then
        box(root, 350, 25, 190, 44, H.card, 12, H.line)
        label(root, "开通与网络设置", 350, 38, 190, 14, H.green, airui.TEXT_ALIGN_CENTER)
        hit(root, 350, 25, 190, 44, 12, function()
            sys.timerStart(function() if config.on_provisioning then config.on_provisioning() end end, 1)
        end)
    end
    widgets.camera_status = label(root, "USB摄像头: " .. camera_status,
        575, 34, 244, 12, H.muted, airui.TEXT_ALIGN_RIGHT)
    widgets.camera_value = camera_status
    if config.touch_warning then
        label(root, config.touch_warning, 548, 53, 271, 14, H.ink, airui.TEXT_ALIGN_RIGHT)
    end
    widgets.clock = numeric_label(root, "--:--", 863, 30, 110, 20, H.ink, airui.TEXT_ALIGN_RIGHT)
    update_clock()
end

local function home_button(x, y, w, h, title, subtitle, primary, callback)
    local color, ink = primary and H.green or H.card, primary and 0xFFFFFF or H.ink
    box(root, x, y, w, h, color, 20, primary and nil or H.line)
    box(root, x + 22, y + 23, 54, 54, primary and 0x438E79 or H.pale, 18)
    label(root, title:sub(1, 6), x + 22, y + 36, 54, 19,
        primary and 0xFFFFFF or H.green, airui.TEXT_ALIGN_CENTER)
    label(root, title, x + 94, y + 24, w - 110, 22, ink)
    label(root, subtitle, x + 94, y + 59, w - 110, 12,
        primary and 0xD7EAE1 or H.muted)
    hit(root, x, y, w, h, 20, callback)
end

local function note_button(text, x, y, w, h, callback, primary)
    box(root, x, y, w, h, primary and H.green or H.card, 12, H.line)
    label(root, text, x, y + (h-20)//2, w, 16, primary and 0xFFFFFF or H.green, airui.TEXT_ALIGN_CENTER)
    hit(root, x, y, w, h, 12, callback)
end

local function edit_contact(contact)
    if not model or model.phase ~= "idle" or not contact then return end
    if not contact_notes then toast("联系人尚未就绪，请稍后重试"); return end
    remark_editor = {open_id=contact.open_id}
    toast_text, toast_until = nil, nil
    request_render()
end

local function save_remark()
    local editor, input = remark_editor, widgets.remark_input
    -- Flash writes and subsequent page teardown happen after the touch event.
    sys.timerStart(function()
        if not editor or remark_editor ~= editor or model.phase ~= "idle" then return end
        local value = notes_lib.normalize(input:get_text())
        if not value then widgets.remark_message:set_text("备注最多16个字，请勿输入换行。"); return end
        for _, cp in utf8.codes(value) do
            if not known_glyph(cp) then
                widgets.remark_message:set_text("有字无法显示，请换用常用字或英文。")
                return
            end
        end
        if not contact_notes:save(editor.open_id, value) then
            widgets.remark_message:set_text("备注保存失败，请重试。")
            return
        end
        remark_editor = nil
        contacts_revision = contacts_revision + 1
        toast(value == "" and "已清除备注" or "备注已保存")
    end, 1)
end

local function remark_page()
    label(root, "修改联系人备注", 48, 100, 900, 27, H.ink)
    label(root, "用户尾号 " .. remark_editor.open_id:sub(-4) .. " · 备注只保存在本设备", 49, 143, 900, 16, H.muted)
    local keyboard = airui.keyboard({parent=root, x=0, y=0, w=1024, h=236,
        mode="pinyin_26", font_size=20, auto_hide=false})
    widgets.remark_input = airui.textarea({parent=root, x=48, y=192, w=612, h=56,
        text=contact_notes:get(remark_editor.open_id) or "", placeholder="例如：妈妈、爸爸、办公室",
        -- Leave room for temporary pinyin letters; enforce the 16-character
        -- saved-name limit after the candidate has been selected.
        max_len=64, font="hzfont", font_size=22, keyboard=keyboard})
    keyboard:set_target(widgets.remark_input)
    widgets.remark_input:set_cursor(utf8.len(widgets.remark_input:get_text()))
    note_button("保存", 690, 192, 134, 56, save_remark, true)
    note_button("取消", 840, 192, 134, 56, function() remark_editor = nil; request_render() end)
    note_button("清除备注", 48, 261, 150, 44, function() widgets.remark_input:set_text("") end)
    widgets.remark_message = label(root, config.common_font_loaded and "最多16个字；留空保存可恢复原名称。"
        or "请安装常用中文字库，暂可使用英文备注。", 216, 272, 760, 16, H.muted)
end

local function home()
    local multiple = contacts_total and contacts_total > 1
    if multiple then
        label(root, "选择微信用户", 48, 99, 520, 27, H.ink)
        label(root, "选择用户后，可呼叫或修改备注", 49, 138, 500, 14, H.muted)
        for i, contact in ipairs(contacts_items or {}) do
            local y = 181 + (i - 1) * 68
            local contact_index = contacts_offset + i
            local active = selected_contact and selected_contact.open_id == contact.open_id
            box(root, 48, y, 485, 58, active and H.pale or H.card, 15, active and H.green or H.line)
            box(root, 62, y + 9, 40, 40, active and H.green or H.warm, 13)
            numeric_label(root, tostring(contact_index), 62, y + 18, 40, 15,
                active and 0xFFFFFF or H.green, airui.TEXT_ALIGN_CENTER)
            local name = contact_label(contact, contact_index):gsub("^%d+%. ", "")
            label(root, name, 115, y + 17, 395, 17, H.ink)
            hit(root, 48, y, 485, 58, 15, function()
                selected_contact = {open_id=contact.open_id, name=contact.name, index=contact_index}
                contacts_revision = contacts_revision + 1
                request_render()
            end)
        end
        box(root, 557, 101, 419, 355, H.card, 24, H.line)
        label(root, "呼叫用户", 584, 128, 220, 16, H.muted)
        if selected_contact then
            note_button("修改备注", 842, 116, 110, 38, function() edit_contact(selected_contact) end)
        end
        local selected_name = selected_contact and contact_label(selected_contact, selected_contact.index)
            or "请先选择用户"
        label(root, selected_name:gsub("^%d+%. ", ""), 584, 164, 360, 17, H.ink)
        home_button(580, 211, 373, 96, "语音通话", "双向语音", selected_contact ~= nil, function() M.start("audio") end)
        home_button(580, 326, 373, 96, "视频通话", "设备视频 · 双向语音", false, function() M.start("video") end)
        if contacts_loading then label(root, "正在同步联系人…", 48, 466, 440, 13, H.muted) end
        if contacts_error then label(root, contacts_error, 48, 466, 440, 13, 0xA95B4F) end
        if contacts_offset > 0 then
            box(root, 48, 500, 126, 48, H.card, 14, H.line)
            label(root, "上一页", 48, 515, 126, 15, H.ink, airui.TEXT_ALIGN_CENTER)
            hit(root, 48, 500, 126, 48, 14, function() M.refresh_contacts(math.max(0, contacts_offset - 4)) end)
        end
        if contacts_offset + #contacts_items < contacts_total then
            box(root, 186, 500, 126, 48, H.card, 14, H.line)
            label(root, "下一页", 186, 515, 126, 15, H.ink, airui.TEXT_ALIGN_CENTER)
            hit(root, 186, 500, 126, 48, 14, function() M.refresh_contacts(contacts_offset + 4) end)
        end
        box(root, 324, 500, 126, 48, H.card, 14, H.line)
        label(root, "更新", 324, 515, 126, 15, H.green, airui.TEXT_ALIGN_CENTER)
        hit(root, 324, 500, 126, 48, 14, function() M.refresh_contacts(contacts_offset) end)
        widgets.service_status = label(root, service_status or "正在准备微信通话", 550, 553, 420, 12, H.muted, airui.TEXT_ALIGN_RIGHT)
        return
    end
    label(root, "选择通话方式", 48, 113, 600, 29, H.ink)
    local single = contacts_total == 1 and contacts_items[1]
    label(root, single and contact_label(single, 1):gsub("^%d+%. ", "") or "与微信用户保持联系",
        49, 159, 610, 19, H.muted)
    if single then note_button("修改备注", 746, 141, 230, 52, function() edit_contact(single) end) end
    home_button(48, 224, 445, 155, "语音通话", "双向语音 · 点击呼叫", true, function() M.start("audio") end)
    home_button(518, 224, 458, 155, "视频通话", "设备视频 · 双向语音", false, function() M.start("video") end)
    box(root, 48, 449, 180, 48, H.card, 14, H.line)
    label(root, "更新联系人", 48, 464, 180, 15, H.green, airui.TEXT_ALIGN_CENTER)
    hit(root, 48, 449, 180, 48, 14, function() M.refresh_contacts(0) end)
    if contacts_loading or contacts_error then
        label(root, contacts_error or "正在同步联系人…", 246, 464, 650, 13, H.muted)
    end
    widgets.service_status = label(root, service_status or "正在准备微信通话", 48, 553, 928, 12, H.muted)
end

local function call_page(video)
    box(root, 48, 102, 928, 312, H.card, 24, H.line)
    box(root, 78, 130, 112, 112, H.pale, 38)
    label(root, video and "视频" or "语音", 78, 169, 112, 22, H.green, airui.TEXT_ALIGN_CENTER)
    widgets.title = label(root, video and "视频通话" or "语音通话", 222, 135, 660, 30, H.ink, nil, 45)
    widgets.halo = box(root, 222, 197, 18, 18, 0xE8BE69, 9)
    widgets.dot = box(root, 227, 202, 8, 8, 0xD49B35, 4)
    widgets.status = label(root, "", 250, 194, 650, 16, H.muted)
    widgets.duration = label(root, "00:00", 222, 238, 300, 36, H.ink, nil, 50)
    if video then
        widgets.video_message = label(root, "设备视频发送到手机", 222, 300, 650, 17, H.ink)
        widgets.self_text = label(root, "设备 USB 摄像头", 222, 334, 650, 13, H.muted)
    else
        widgets.description = label(root, "", 222, 307, 650, 14, H.muted)
        widgets.wave = airui.shape({parent=root, x=770, y=316, w=86, h=26, items={}})
    end
    widgets.service_status = label(root, service_status or "正在准备微信通话", 48, 569, 928, 12, H.muted)
end

local function audio_page() call_page(false) end
local function video_page() call_page(true) end

local function on_control(action)
    if action == "answer" then
        M.answer(model.call_id)
        return
    elseif action == "reject" then
        M.end_call("rejected", model.call_id)
        return
    elseif action == "hangup" then
        M.end_call(nil, model.call_id)
        return
    end
    if not model:toggle(action) then return end
    local messages = {
        mute = model.muted and "麦克风已静音" or "麦克风已开启",
        speaker = model.speaker_on and "扬声器已开启" or "扬声器已关闭",
        camera = model.camera_on and "设备视频已开启" or "设备视频已关闭",
    }
    toast(messages[action])
end

local function control(parent, action, x, diameter, cell_width)
    local circle_x = x + (cell_width - diameter) // 2
    local circle = box(parent, circle_x, 8, diameter, diameter, 0x42665D, diameter // 2, H.line)
    local icon = image(circle, "mic", (diameter - 26) // 2, (diameter - 26) // 2, 26, 26)
    local text = label(parent, "", x - 4, diameter + 15, cell_width + 8, 13,
        H.ink, airui.TEXT_ALIGN_CENTER, 24)
    -- 点击区域覆盖图标和文字，最小 75×96，而非仅图标可点。
    hit(parent, x - 2, 4, cell_width + 4, 100, 15, function() on_control(action) end)
    widgets.controls[action] = {circle=circle, icon=icon, text=text}
end

local function make_controls()
    if widgets.panel then widgets.panel:destroy() end
    widgets.controls = {}
    local active, audio = model.phase == "active", model.kind == "audio"
    local ringing = model.phase == "ringing"
    local actions = ringing and {"answer", "reject"} or (active and (audio and {"mute", "speaker", "hangup"}
        or {"mute", "speaker", "camera", "hangup"}) or {"hangup"})
    local panel_width = ringing and 300 or (active and 520 or 150)
    local panel_y = 440
    widgets.panel = box(root, (1024 - panel_width) // 2, panel_y,
        panel_width, 116, H.card, 23, H.line)
    local cell_width, gap = 100, 20
    local total_width = #actions * cell_width + (#actions - 1) * gap
    local left = (panel_width - total_width) // 2
    for i, action in ipairs(actions) do
        control(widgets.panel, action, left + (i - 1) * (cell_width + gap), 61, cell_width)
    end
end

local function sync_control(action, selected, icon, text)
    local c = widgets.controls[action]
    if not c then return end
    local is_end = action == "hangup" or action == "reject"
    local is_answer = action == "answer"
    if c.selected ~= selected then
        c.circle:set_color(is_end and 0xD35D5A or (is_answer and H.green or (selected and H.pale or 0x42665D)), 255)
        c.circle:set_border_color(is_end and 0xD35D5A or (is_answer and H.green or (selected and H.line or 0x42665D)), 1)
        c.selected = selected
    end
    if c.icon_value ~= icon then c.icon:set_src(asset(icon)); c.icon_value = icon end
    if c.text_value ~= text then c.text:set_text(text); c.text_value = text end
end

local function update_call()
    if model.screen == "home" then return end
    local active = model.phase == "active"
    local ringing = model.phase == "ringing"
    if widgets.call_phase ~= model.phase or widgets.call_direction ~= model.direction or
        widgets.video_unavailable ~= model.video_unavailable or widgets.ending_stalled ~= model.ending_stalled then
        local status
        if ringing then status = "微信小程序来电，等待接听"
        elseif model.phase == "connecting" then status = "正在接听，等待连接确认…"
        elseif model.phase == "ending" then status = model.ending_stalled and "结束异常，请再次挂断或重启设备" or "正在结束通话，等待确认…"
        elseif active and model.video_unavailable then status = "视频不可用，已保留双向语音"
        elseif active then status = "通话已连接"
        else status = "正在呼叫微信小程序…" end
        widgets.status:set_text(status)
        widgets.title:set_text(ringing and (model.kind == "audio" and "微信语音来电" or "微信视频来电")
            or (model.kind == "audio" and "语音通话" or "视频通话"))
        widgets.dot:set_color(active and 0x6FDCD0 or 0xF0CB75, 255)
        widgets.halo:set_color(active and 0x53D6C9 or 0xF0CB75, 26)
        if widgets.description then
            local description = ringing and "点击接听或拒接；接通前不开始计时"
                or (model.phase == "connecting" and "接听请求已发出，等待连接确认"
                or (active and ("麦克风及音频由设备通话服务管理") or "等待微信小程序端响应"))
            widgets.description:set_text(description)
        end
        widgets.call_phase, widgets.call_direction = model.phase, model.direction
    end
    sync_control("answer", false, "hangup", "接听")
    sync_control("reject", false, "hangup", "拒接")
    sync_control("mute", model.muted, model.muted and "mic_off" or "mic", model.muted and "已静音" or "静音")
    sync_control("speaker", model.speaker_on, model.speaker_on and "speaker" or "speaker_off",
        model.speaker_on and "扬声器开" or "扬声器关")
    sync_control("camera", model.camera_on, model.camera_on and "video" or "video_off",
        model.video_unavailable and "视频不可用" or (model.camera_on and "视频开" or "视频关"))
    sync_control("hangup", false, "hangup", model.phase == "ending" and "再次挂断" or (active and "挂断通话" or "取消呼叫"))
    if widgets.self_text and (widgets.camera_on ~= model.camera_on or widgets.video_unavailable ~= model.video_unavailable) then
        widgets.self_text:set_text(model.video_unavailable and "设备视频不可用" or (model.camera_on and "设备 USB 摄像头" or "设备视频已关闭"))
        widgets.video_message:set_text(model.video_unavailable and "视频不可用，本次保留语音" or (model.camera_on and "设备视频发送到手机" or "设备视频已关闭"))
        widgets.camera_on = model.camera_on
    end
    widgets.video_unavailable = model.video_unavailable
    widgets.ending_stalled = model.ending_stalled
end

local function update_toast()
    if widgets.toast_value == toast_text then return end
    if widgets.toast then widgets.toast:destroy(); widgets.toast = nil end
    if toast_text then
        local width = math.min(660, math.max(208, utf8.len(toast_text) * 14 + 40))
        widgets.toast = box(root, (1024 - width) // 2, 395, width, 42, 0x0F2230, 10, 0x34525F)
        label(widgets.toast, toast_text, 12, 11, width - 24, 13, 0xEAF9FB, airui.TEXT_ALIGN_CENTER)
    end
    widgets.toast_value = toast_text
end

local function rebuild()
    if root then root:destroy() end
    widgets = {}
    root = box(nil, 0, 0, 1024, 600, H.bg)
    if config.provisioning_visible or (face_view and face_view.visible()) then root:set_hidden(true) end
    topbar()
    if model.screen == "home" then
        if remark_editor then remark_page() else home() end
    elseif model.screen == "audio" then audio_page()
    else video_page() end
    rendered_screen, rendered_phase, rendered_call_id = model.screen, nil, model.call_id
    rendered_contacts = contacts_revision
    rendered_editor = remark_editor
end

local function update_wave()
    if not widgets.wave then return end
    local moving = config.animations == true and model.phase == "active" and not model.muted
    local now = now_ms()
    if not moving and widgets.wave_moving == false then return end
    if moving and widgets.wave_moving == true and
        now - widgets.wave_updated_at < (config.wave_interval_ms or 250) then return end
    local items = {}
    for i=1,9 do
        local h = moving and math.floor(7 + 18 * (1 + math.sin(now / 190 + i * 0.9)) / 2) or 7
        items[i] = {type="rect", x=(i-1)*10, y=(26-h)//2, w=4, h=h, radius=2,
            color=0x71DEDC, opacity=0, fill=true, fill_color=0x71DEDC, fill_opacity=170}
    end
    widgets.wave:set_items(items)
    widgets.wave_moving, widgets.wave_updated_at = moving, now
end

tick = function()
    if render_timer_id then sys.timerStop(render_timer_id); render_timer_id = nil end
    if toast_until and now_ms() >= toast_until then
        toast_text, toast_until, dirty = nil, nil, true
    end
    if rendered_screen ~= model.screen or rendered_call_id ~= model.call_id or rendered_editor ~= remark_editor or
        (model.screen == "home" and not remark_editor and rendered_contacts ~= contacts_revision) then rebuild(); dirty = true end
    if model.screen ~= "home" and rendered_phase ~= model.phase then
        make_controls()
        rendered_phase, dirty = model.phase, true
    end
    if dirty then
        update_call(); update_toast()
        if widgets.service_status and widgets.service_value ~= service_status then
            widgets.service_status:set_text(service_status or "正在准备微信通话")
            widgets.service_value = service_status
        end
        if widgets.camera_status and widgets.camera_value ~= camera_status then
            widgets.camera_status:set_text("USB摄像头: " .. camera_status)
            widgets.camera_value = camera_status
        end
        dirty = false
    end
    update_clock()
    if widgets.duration then
        local duration = model_lib.format_duration(model:duration())
        if widgets.last_duration ~= duration then
            widgets.duration:set_text(duration)
            widgets.last_duration = duration
        end
    end
    update_wave()
end

function M.init(options)
    if model then M.destroy() end
    config = options
    contacts_total, contacts_items, contacts_offset, contacts_error, contacts_loading = nil, {}, 0, nil, false
    selected_contact, contacts_revision, rendered_contacts = nil, 0, nil
    contact_notes, remark_editor, rendered_editor = nil, nil, nil
    service_status = nil
    camera_status = "等待预热"
    model = model_lib.new({now=now_ms,
        emit=function(event) sys.publish("WECHAT_CALL_ACTION", event) end})
    rendered_screen, rendered_phase, dirty = nil, nil, true
    tick()
    timer_id = sys.timerLoopStart(tick, 100)
end

function M.start(kind, call_id, video_scene)
    if contacts_total == 0 then
        toast("请先在微信小程序允许设备呼叫")
        return false, "NO_CONTACTS"
    end
    if contacts_total and contacts_total > 1 and not selected_contact then
        toast("请先选择用户")
        return false, "NO_CONTACT_SELECTED"
    end
    local target
    if contacts_total == 1 then
        local contact = contacts_items and contacts_items[1]
        if not contact or type(contact.open_id) ~= "string" or contact.open_id == "" then
            toast("联系人同步失败，请重试")
            return false, "INVALID_CONTACT"
        end
        target = contact.open_id
    elseif contacts_total and contacts_total > 1 then
        target = selected_contact.open_id
    end
    local ok, result = model:start(kind, call_id, video_scene, target)
    if ok and face_view then face_view.close("call") end
    if ok and config.on_call_screen then config.on_call_screen() end
    if ok then remark_editor, toast_text, toast_until = nil, nil, nil; request_render() end
    return ok, result
end

-- Touch callbacks only schedule a service request; SDK queries run in its task.
function M.refresh_contacts(offset)
    if not model or model.phase ~= "idle" or contacts_loading then return false end
    contacts_loading, contacts_error = true, nil
    contacts_revision = contacts_revision + 1
    request_render()
    sys.publish("TC_IOT_CONTACTS_REQUEST", offset or 0)
    return true
end

function M.set_contacts(total, users, offset, message)
    contacts_loading, contacts_error = false, message
    if type(total) == "number" and total >= 0 and type(users) == "table" then
        contacts_total, contacts_items, contacts_offset = total, users, offset or 0
        selected_contact = nil
    end
    contacts_revision = contacts_revision + 1
    if model then request_render() end
    if config.on_contacts_changed then config.on_contacts_changed(total) end
end

function M.set_contact_identity(identity)
    contact_notes = notes_lib.new(identity)
    remark_editor = nil
    contacts_revision = contacts_revision + 1
    if model then request_render() end
end

function M.incoming(kind, call_id, native_incoming)
    local ok, result = model:incoming(kind, call_id, native_incoming)
    if ok and face_view then face_view.close("call") end
    if ok and config.on_call_screen then config.on_call_screen() end
    if ok then remark_editor, toast_text, toast_until = nil, nil, nil; request_render() end
    return ok, result
end

function M.answer(call_id)
    local ok, err = model:answer(call_id)
    if ok then request_render() end
    return ok, err
end

-- 外部回调必须携带 start()/incoming() 的call_id，迟到事件不会更改当前页面。
function M.connected(call_id)
    local ok, err = model:connected(call_id)
    if ok then request_render() end
    return ok, err
end

function M.end_call(reason, call_id)
    if model.native_incoming or model.direction == "outgoing" then
        local ok, err = model:request_end(reason, call_id)
        if ok then request_render() end
        return ok, err
    end
    return M.finish_call(reason, call_id)
end

function M.answer_failed(call_id)
    local ok = model:answer_failed(call_id)
    if ok then request_render() end
    return ok
end

function M.wait_end(call_id, retry)
    local ok = model:mark_ending(call_id, retry)
    if ok then request_render() end
    return ok
end

function M.end_stalled(call_id)
    local ok = model:end_stalled(call_id)
    if ok then request_render() end
    return ok
end

function M.video_unavailable(call_id)
    local ok = model:video_failed(call_id)
    if ok then request_render() end
    return ok
end

function M.finish_call(reason, call_id)
    local cancelled = reason == "cancelled" or (reason == nil and model.phase == "dialing")
    local rejected = reason == "rejected"
    local incoming = model.direction == "incoming"
    local ok, err = model:end_call(reason, call_id)
    if ok then toast(rejected and (incoming and "已拒接来电" or "对方已拒接")
        or (cancelled and "已取消呼叫" or "通话已结束")) end
    return ok, err
end

function M.get_state() return model:snapshot() end

function M.set_status(text)
    if service_status == text then return end
    service_status = text
    if model then request_render() end
end

function M.show_touch_warning()
    config.touch_warning = "触摸未就绪，请断电检查排线"
    rendered_screen = nil
    request_render()
end

function M.set_provisioning_visible(visible)
    config.provisioning_visible = visible == true
    if visible and face_view then face_view.close("provisioning") end
    if visible and remark_editor then remark_editor = nil; request_render() end
    show_home_if_visible()
end

function M.set_camera_status(text)
    if camera_status == text then return end
    camera_status = text
    if model then request_render() end
end

function M.notify(text)
    if model then toast(text) end
end

function M.destroy()
    if face_view then face_view.close("destroy"); face_view = nil end
    if render_timer_id then sys.timerStop(render_timer_id); render_timer_id = nil end
    if timer_id then sys.timerStop(timer_id); timer_id = nil end
    if root then root:destroy(); root = nil end
    contact_notes, remark_editor, rendered_editor = nil, nil, nil
    model, widgets, rendered_screen, rendered_phase, rendered_call_id, toast_text, toast_until = nil, nil, nil, nil, nil, nil, nil
end

return M
