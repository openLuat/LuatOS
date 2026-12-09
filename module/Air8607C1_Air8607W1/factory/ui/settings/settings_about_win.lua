--[[
@module  settings_about_win
@summary 关于设备子页面（TabOS 主题化）
@version 3.4
@date    2026.12.09
@author  江访

=== 消息协议 ===
订阅: OPEN_ABOUT_WIN             -> 打开本页
发布: ABOUT_DEVICE_GET_INFO      -> 请求设备信息（型号 / ID / 固件版本 / 芯片 / 分辨率）
订阅: ABOUT_DEVICE_INFO(info)    -> { model, unique_id, version, kernel, firmware, chip, screen }

=== v3.4 变更 ===
1) 字段顺序与「设置」页统一：设备型号 / 设备ID / 主控芯片 / 固件版本 / 屏幕分辨率
2) 「固件版本」按 内核:LuatOS-SoC_xxx / 脚本:001.999.xxx 两行展示，两行同起点

=== v3.3 变更 ===
1) 按需求删除「设备名称」行及其改名弹窗（设备名称不再展示、不再修改）
2) 「固件版本」改为展示两项：脚本项目版本号 + 内核固件全称
   独立「内核版本」行随之移除，避免同一串内核名重复出现

=== v3.2 修复 ===
弹窗无法关闭：软键盘弹起后盖住弹窗底部的取消/保存按钮，点击落到键盘上。
弹窗改为避开键盘占据的屏幕底部区域定位，关闭路径统一收口
（逐容错），取消/保存/失焦/销毁都可靠关窗。（该弹窗已于 v3.3 随设备名称一并移除）

=== v3.0 重写解决的两件事 ===
1) 文字溢出容器
   原实现把几何量写死成「XX * density_scale」并散在四个函数里，而 LVGL 的 label
   默认是自动换行（LV_LABEL_LONG_WRAP）—— 行高不够时文字会自己撑破盒子、溢出到
   卡片外面（内核版本那段最长，最明显）。现在：
     · 行高由「字号 + 3」（hzfont 行高）+ 估算行数算出来，不再拍数值；
     · 键在上、值在下且占满整行宽（原来值是挤在右侧 60% 的窄列里）；
     · 值文本按可用宽度做「截断 + ...」兜底，无论上报多长都不会溢出。
2) 方框套方框不好看
   原来是「带描边的大卡 -> 里面每一小行再各自带描边」，双层边框 + 大量留白。
   现在整组只有一个卡片，行与行之间用 1px 主题分隔线（theme.divider）。
]]

local theme = require "ui_theme"

local window_id = nil
local main_container = nil

local sw, sh = 480, 800

-- 字段 -> 值标签的更新函数（行是在 build_info_list 里建的，这里存闭包）
local value_setters = {}

--[[可展示的信息行。lines = 该值占几行（决定行高与截断预算）
字段与顺序对齐固件「设置」页：设备型号 / 设备ID / 主控芯片 / 固件版本 / 屏幕分辨率
设备名称按需求移除；内核版本并入固件版本，一行展示：内核:xxx 脚本:xxx]]
local ITEMS = {
    { key = "设备型号",   field = "model",       lines = 1, placeholder = "--" },
    { key = "设备ID",     field = "unique_id",   lines = 1, placeholder = "--" },
    { key = "主控芯片",   field = "chip",        lines = 1, placeholder = "--" },
    { key = "固件版本",   field = "firmware",    lines = 1, shrink = true, placeholder = "--" },
    { key = "屏幕分辨率", field = "screen",      lines = 1, placeholder = "--" },
}

local function update_screen_size()
    sw, sh = screen_w or 480, screen_h or 800
    -- 宽屏有左栏时收窄到右侧内容区（窄屏原样返回）
    sw, sh = theme.content_fit(sw, sh)
end

--[[信息行卡片：单个卡片 + 行间分隔线，没有嵌套边框

尺寸契约（LVGL 内容区 = 外框 - 2x描边，pad=0）：theme.card 自带 1px 描边，
子组件坐标原点已经内移到描边内侧，行宽必须用 (w - 2)，行堆叠总高也要比卡片
外高少 2。以前直接按外框 w x total_h 铺满，右/下各撑出 2px —— 容器天生带
LV_OBJ_FLAG_SCROLLABLE，超出就画滚动条，这张圆角卡片上便多出一对「滑块」
（用户报的「没考虑容器倒角 -> 出现滑块」就是它）。]]
local function build_info_list(parent, x, y, w)
    local bw       = 1                     -- theme.card 默认描边宽度
    local inner_w  = w - 2 * bw            -- 卡片内容区宽
    local pad      = theme.dp(14)
    local fs_key   = theme.fs("micro")     -- 15
    local fs_val   = theme.fs("label")     -- 17
    local key_lh   = fs_key + 3            -- hzfont 行高 = 字号 + 3
    local val_lh   = fs_val + 3
    local gap      = theme.dp(4)
    local value_w  = inner_w - pad * 2

    -- 先算总高：每行 = 上下内边距 + 键行 + 间隙 + 值行*行数
    local total_h = 0
    for i, it in ipairs(ITEMS) do
        it.row_h = pad * 2 + key_lh + gap + val_lh * (it.lines or 1)
        total_h = total_h + it.row_h + (i < #ITEMS and 1 or 0)
    end

    local card = theme.card(parent, { x = x, y = y, w = w, h = total_h + 2 * bw, border_w = bw })

    local cy = 0
    for i, it in ipairs(ITEMS) do
        local row = theme.box(card, {
            x = 0, y = cy, w = inner_w, h = it.row_h,
            color = theme.C.black, opa = 0,
            on_click = it.on_click,
        })

        theme.label(row, {
            x = pad, y = pad, w = value_w, h = key_lh,
            text = it.key, px_size = fs_key,
            color = theme.C.t3, align = airui.TEXT_ALIGN_LEFT,
        })

        -- 值单行展示：固件版本那串最长，放不下就缩字号，不折行、不截断
        local lines = it.lines or 1
        local function size_for(text, base)
            local size = base
            if not it.shrink then return size end
            while size > (theme.FONT_MIN or 12) and theme.text_width(text, size) > value_w do
                size = size - 1
            end
            return size
        end
        local value_label = theme.label(row, {
            x = pad, y = pad + key_lh + gap, w = value_w,
            h = val_lh * lines,
            text = it.placeholder, px_size = size_for(it.placeholder, fs_val),
            color = theme.C.t1, align = airui.TEXT_ALIGN_LEFT,
        })
        value_setters[it.field] = function(text)
            if not value_label or value_label:is_destroyed() then return end
            text = tostring(text or "")
            pcall(function() value_label:set_font_size(size_for(text, fs_val)) end)
            value_label:set_text(text)
        end

        if i < #ITEMS then
            theme.divider(card, { x = pad, y = cy + it.row_h, w = value_w })
        end
        cy = cy + it.row_h + 1
    end

    return card, total_h + 2 * bw
end

local function build_ui()
    update_screen_size()

    local ctx = theme.page({
        title = "关于设备",
        sub = "设备型号、设备ID 与版本信息",
        on_back = function() exwin.close(window_id) end,
    })
    main_container = ctx.base

    -- 内容区可滚动：矮横屏（800×480）高密度时信息行可能超出，滚动兜底
    local body = theme.box(ctx.base, {
        x = ctx.x, y = ctx.y, w = ctx.w, h = ctx.h,
        color = theme.C.black, opa = 0, scrollable = true,
    })

    local _, card_h = build_info_list(body, 0, 0, ctx.w)

    -- 底部说明：剩余空间不够就不画，避免被裁成半行
    local fs_note = theme.fs("micro")
    local note_y = card_h + theme.dp(10)
    if note_y + (fs_note + 3) <= ctx.h then
        theme.label(body, {
            x = 0, y = note_y, w = ctx.w, h = fs_note + 3,
            text = "设备信息由系统上报（设备型号取自校准区）",
            px_size = fs_note, color = theme.C.t3,
            align = airui.TEXT_ALIGN_CENTER,
        })
    end
end

local function on_device_info(info)
    if not info then return end
    if info.model and value_setters.model then value_setters.model(info.model) end
    if info.unique_id and value_setters.unique_id then value_setters.unique_id(info.unique_id) end
    -- 固件版本一行：内核 + 脚本；老字段缺失 firmware 时现场拼一次
    if value_setters.firmware then
        local fw = info.firmware
        if not fw or fw == "" then
            fw = string.format("内核:%s 脚本:%s",
                tostring(info.kernel or "--"), tostring(info.version or "--"))
        end
        value_setters.firmware(fw)
    end
    if info.chip and value_setters.chip then value_setters.chip(info.chip) end
    if info.screen and value_setters.screen then value_setters.screen(info.screen) end
    log.info("settings_about", "UI更新设备信息")
end

local function on_create()
    value_setters = {}
    build_ui()
    sys.publish("ABOUT_DEVICE_GET_INFO")
    sys.subscribe("ABOUT_DEVICE_INFO", on_device_info)
end

local function on_destroy()
    sys.unsubscribe("ABOUT_DEVICE_INFO", on_device_info)
    if main_container then
        main_container:destroy()
        main_container = nil
    end
    value_setters = {}
end

local function on_get_focus() end

local function on_lose_focus()
end

local function open_handler()
    window_id = exwin.open({
        on_create = on_create,
        on_destroy = on_destroy,
        on_lose_focus = on_lose_focus,
        on_get_focus = on_get_focus,
    })
end

sys.subscribe("OPEN_ABOUT_WIN", open_handler)
