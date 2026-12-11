-- System time settings.
local theme = require "ui_theme"
local window_id, root, now_label, status_label, sync_button, auto_switch
local date_input, time_input, clock_timer
local syncing, updating_switch, sync_available, dirty, saving

local function refresh_clock()
    if not now_label then return end
    now_label:set_text(os.date("%Y-%m-%d  %H:%M:%S"))
    if not dirty then
        date_input:set_text(os.date("%Y-%m-%d"))
        time_input:set_text(os.date("%H:%M:%S"))
        dirty = false
    end
end

local function show_status(message)
    if status_label then status_label:set_text(message or "") end
end

local function on_sync_state(enabled, active, available)
    local was_syncing = syncing
    syncing, sync_available = active, available
    updating_switch = true
    auto_switch:set_state(enabled and available)
    updating_switch = false
    sync_button:set_text(active and "同步中..." or "立即同步")
    if active then show_status("正在同步网络时间")
    elseif was_syncing and not active then show_status("")
    elseif not available then show_status("当前固件不支持网络校时") end
end

local function on_sync_result(ok, reason)
    show_status(ok and "网络时间已同步" or reason or "网络校时失败")
end

local function on_set_result(ok, reason)
    saving = false
    if ok then dirty = false; refresh_clock() end
    show_status(ok and "时间已保存" or reason or "时间设置失败")
end

local function build()
    local ctx = theme.page({title = "设置时间", on_back = function() exwin.close(window_id) end})
    root = ctx.base
    local dp = theme.dp
    local body = theme.box(root, {x = ctx.x, y = ctx.y, w = ctx.w, h = ctx.h, opa = 0, scrollable = true})
    local w, inset = ctx.w, dp(16)
    local span = w - 2 * inset
    local function label(parent, y, value, font, color)
        return theme.label(parent, {x = inset, y = dp(y), w = span, h = theme.fs(font) + dp(8),
            text = value, px_size = theme.fs(font), color = color or theme.C.t1})
    end
    local current = theme.card(body, {x = 0, y = 0, w = w, h = dp(96)})
    label(current, 12, "当前时间", "caption", theme.C.t2)
    now_label = label(current, 42, "", "h2")

    local network = theme.card(body, {x = 0, y = dp(108), w = w, h = dp(147)})
    label(network, 12, "网络时间", "h3")
    label(network, 52, "自动同步网络时间", "body")
    auto_switch = theme.switch(network, {
        x = w - inset - dp(54), y = dp(50), w = dp(54), h = dp(29), checked = false,
        on_change = function(self)
            if not updating_switch and sync_available then sys.publish("TIME_AUTO_SYNC_SET", self:get_state()) end
        end,
    })
    sync_button = theme.button(network, {
        x = inset, y = dp(91), w = span, h = dp(40), text = "立即同步", size = 18,
        bg = theme.C.primary, fg = theme.C.on_primary,
        on_click = function()
            if not sync_available then show_status("当前固件不支持网络校时"); return end
            if not syncing then sys.publish("TIME_SYNC_NOW") end
        end,
    })
    status_label = label(body, 263, "", "caption", theme.C.t2)

    local form = theme.card(body, {x = 0, y = dp(300), w = w, h = dp(187)})
    label(form, 12, "手动设置", "h3")
    local gap = dp(10)
    local date_w = math.floor((span - gap) * 0.55)
    local keyboard = theme.keyboard({parent = root, x = 0, y = 0, w = ctx.sw,
        h = dp(200), mode = "text", auto_hide = true,
        on_commit = function(self) self:hide() end})
    date_input = theme.input({parent = form, x = inset, y = dp(52), w = date_w, h = dp(48),
        text = os.date("%Y-%m-%d"), placeholder = "年-月-日", max_len = 10, keyboard = keyboard,
        on_text_change = function() dirty = true end})
    time_input = theme.input({parent = form, x = inset + date_w + gap, y = dp(52),
        w = span - date_w - gap, h = dp(48), text = os.date("%H:%M:%S"), placeholder = "时:分:秒",
        max_len = 8, keyboard = keyboard, on_text_change = function() dirty = true end})
    theme.button(form, {x = inset, y = dp(120), w = span, h = dp(43), text = "保存时间", size = 18,
        bg = theme.C.primary, fg = theme.C.on_primary,
        on_click = function()
            if saving then return end
            if syncing then show_status("请等待网络校时结束"); return end
            local y, m, d = date_input:get_text():match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
            local h, min, s = time_input:get_text():match("^(%d%d):(%d%d):(%d%d)$")
            if not y or not h then show_status("输入格式为 YYYY-MM-DD 和 HH:MM:SS"); return end
            keyboard:hide()
            saving = true
            sys.publish("TIME_SET", tonumber(y), tonumber(m), tonumber(d), tonumber(h), tonumber(min), tonumber(s))
        end,
    })
    sync_available = socket and type(socket.sntp) == "function"
    dirty, saving = false, false
    refresh_clock()
    clock_timer = sys.timerLoopStart(function()
        if now_label then now_label:set_text(os.date("%Y-%m-%d  %H:%M:%S")) end
    end, 1000)
    sys.subscribe("TIME_SYNC_STATE", on_sync_state)
    sys.subscribe("TIME_SYNC_RESULT", on_sync_result)
    sys.subscribe("TIME_SET_RESULT", on_set_result)
    sys.subscribe("TIME_CHANGED", refresh_clock)
    sys.publish("TIME_SYNC_GET")
end

local function destroy()
    sys.unsubscribe("TIME_SYNC_STATE", on_sync_state)
    sys.unsubscribe("TIME_SYNC_RESULT", on_sync_result)
    sys.unsubscribe("TIME_SET_RESULT", on_set_result)
    sys.unsubscribe("TIME_CHANGED", refresh_clock)
    if clock_timer then sys.timerStop(clock_timer); clock_timer = nil end
    if root then root:destroy() end
    root, window_id, now_label, status_label, sync_button, auto_switch = nil, nil, nil, nil, nil, nil
    syncing, sync_available = false, false
end

sys.subscribe("OPEN_TIME_WIN", function()
    if not window_id then window_id = exwin.open({on_create = build, on_destroy = destroy}) end
end)

