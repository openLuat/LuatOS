-- 设置首页嵌入式设备信息卡：只读展示，无编辑项
-- 型号短名与业务层同源（见 settings_about_app.model_name），这里只做预填避免闪长名
local theme = require "ui_theme"
local about_app = require "settings_about_app"

-- 字段 -> 值标签的更新函数（行是在 build_info_list 里建的，这里存闭包）
local value_setters = {}

--[[可展示的信息行。lines = 该值最多占几行（决定行高与截断预算）
field 与 ABOUT_DEVICE_INFO 的键同名，改文案只动 key，不动 field：
  kernel  = 内核固件（LuatOS-SoC_V1031_Air1603_102），lines = 2
  version = 脚本项目版本（main.lua 的 VERSION，001.999.007），lines = 1]]
local ITEMS = {
    { key = "设备型号",     field = "model",       lines = 1, placeholder = "--" },
    { key = "设备ID",       field = "unique_id",   lines = 2, placeholder = "--" },
    { key = "内核固件",     field = "kernel",      lines = 2, placeholder = "--" },
    { key = "脚本项目版本", field = "version",     lines = 1, placeholder = "--" },
    { key = "主控芯片",     field = "chip",        lines = 1, placeholder = "--" },
    { key = "屏幕分辨率",   field = "resolution",  lines = 1, placeholder = "--" },
}

--[[按「可用宽度 x 行数」截断文本，超长补 ASCII 的 "..."。
不用省略号 U+2026：内置 hzfont 没有这个字形，会渲染成方框。]]
local function fit_value(text, w, px, lines)
    text = tostring(text or "")
    if text == "" then return "--" end
    local budget = w * lines
    if theme.text_width(text, px) <= budget then return text end
    local keep = px * 3 + px          -- 给 "..." 和一点余量
    local cut = #text
    while cut > 1 and theme.text_width(string.sub(text, 1, cut), px) > budget - keep do
        cut = cut - 1
    end
    -- 不要切在多字节字符中间（UTF-8 续字节 0x80~0xBF）
    while cut > 1 do
        local b = string.byte(text, cut)
        if b and b >= 0x80 and b < 0xC0 then cut = cut - 1 else break end
    end
    return string.sub(text, 1, cut) .. "..."
end

--[[信息行卡片：单个卡片 + 行间分隔线，没有嵌套边框

尺寸契约（LVGL 内容区 = 外框 - 2x描边，pad=0）：theme.card 自带 1px 描边，
子组件坐标原点已经内移到描边内侧，行宽必须用 (w - 2)，行堆叠总高也要比卡片
外高少 2。以前直接按外框 w x total_h 铺满，右/下各撑出 2px —— 容器天生带
LV_OBJ_FLAG_SCROLLABLE，超出就画滚动条，这张圆角卡片上便多出一对「滑块」
（用户报的「没考虑容器倒角 -> 出现滑块」就是它）。]]
local function build_info_list(parent, x, y, w, h)
    local bw       = 1                     -- theme.card 默认描边宽度
    local inner_w  = w - 2 * bw            -- 卡片内容区宽
    local pad      = theme.dp(14)
    local fs_key   = math.max(theme.FONT_MIN, theme.fs("micro"))
    local fs_val   = math.max(theme.FONT_MIN, theme.fs("label"))
    local key_lh   = fs_key + 3            -- hzfont 行高 = 字号 + 3
    local val_lh   = fs_val + 3
    -- 键列宽取「最长的那一条」，不要写死某个字面量：加字段时写死的那份会把值列挤左，
    -- 长键压到值上（原来固定用 "屏幕分辨率" 5 字，现最长的 "脚本项目版本" 是 6 字）。
    local key_w    = 0
    for _, it in ipairs(ITEMS) do
        local kw = theme.text_width(it.key, fs_key)
        if kw > key_w then key_w = kw end
    end
    local value_x  = pad + key_w + theme.dp(12)
    --[[键列标签要比 text_width 估算再宽一点，多出来的塞进 12dp 的列间隙里（值列起点不动）。
    text_width 是「CJK 按 1.0 x 字号」的估算，真机 hzfont 的 adv_w 直接取字形位图宽度，
    个别字会多出 1~2px；标签宽正好等于估算值时，超出的那 1~2px 会让整串换行，
    而键列高只有一行（key_lh）—— 最后一两个字就被裁掉，看起来像「文案少了一个字」。]]
    local key_label_w = key_w + theme.dp(6)
    local value_w  = inner_w - pad - value_x

    -- 先算总高：每行 = 上下内边距 + 键行 + 间隙 + 值行*行数
    local total_h = pad * 2
    for i, it in ipairs(ITEMS) do
        it.row_h = theme.dp(8) * 2 + val_lh * (it.lines or 1)
        total_h = total_h + it.row_h + (i < #ITEMS and 1 or 0)
    end

    -- 填满可用高度，富余空间均分到各行；高度不足时由外层容器滚动。
    local card_h = math.max(h or 0, total_h + 2 * bw)
    local extra = card_h - total_h - 2 * bw
    local card = theme.card(parent, { x = x, y = y, w = w, h = card_h, border_w = bw })

    local cy = pad
    for i, it in ipairs(ITEMS) do
        local row_h = it.row_h + math.floor(extra * i / #ITEMS) - math.floor(extra * (i - 1) / #ITEMS)
        local row = theme.box(card, {
            x = 0, y = cy, w = inner_w, h = row_h,
            color = theme.C.black, opa = 0,
        })

        theme.label(row, {
            x = pad, y = math.floor((row_h - key_lh) / 2),
            w = key_label_w, h = key_lh,
            text = it.key, px_size = fs_key,
            color = theme.C.t3, align = airui.TEXT_ALIGN_LEFT,
        })
        local value_label
        local lines = it.lines or 1
        local function set_value(text)
            local display_text = fit_value(text, value_w, fs_val, lines)
            local shown_lines = math.min(lines, theme.text_lines(display_text, value_w, fs_val))
            local value_h = val_lh * shown_lines
            -- Label 没有垂直对齐属性，按实际行数居中创建，避免单行值顶在两行框上方。
            if value_label and not value_label:is_destroyed() then value_label:destroy() end
            value_label = theme.label(row, {
                x = value_x, y = math.floor((row_h - value_h) / 2), w = value_w, h = value_h,
                text = display_text, px_size = fs_val,
                color = theme.C.t1, align = airui.TEXT_ALIGN_LEFT,
            })
        end
        value_setters[it.field] = set_value
        set_value(it.placeholder)

        if i < #ITEMS then
            theme.divider(card, { x = pad, y = cy + row_h, w = inner_w - 2 * pad })
        end
        cy = cy + row_h + 1
    end

    return card, card_h
end

local function on_device_info(info)
    if not info then return end
    if info.model and value_setters.model then value_setters.model(info.model) end
    if info.unique_id and value_setters.unique_id then value_setters.unique_id(info.unique_id) end
    if info.kernel and value_setters.kernel then value_setters.kernel(info.kernel) end
    if info.version and value_setters.version then value_setters.version(info.version) end
    if info.chip and value_setters.chip then value_setters.chip(info.chip) end
    if info.resolution and value_setters.resolution then value_setters.resolution(info.resolution) end
    log.info("settings_about", "UI更新设备信息")
end

local M = {}
function M.mount(root, x, y, w, h, parent)
    value_setters = {}
    local host = parent or root
    if h then
        host = theme.box(host, {
            x = x, y = y, w = w, h = h,
            color = theme.C.black, opa = 0, scrollable = true,
        })
        x, y = 0, 0
    end
    local _, card_h = build_info_list(host, x, y, w, h)
    local cfg = _G.project_config or {}
    -- 型号与业务层同源：短名 Air8607 / Air8607A / Air8607W（见 settings_about_app.model_name）
    on_device_info({
        model = about_app.model_name(), chip = cfg.chip or "--",
        resolution = string.format("%d × %d", screen_w or 480, screen_h or 800),
    })
    sys.subscribe("ABOUT_DEVICE_INFO", on_device_info)
    sys.publish("ABOUT_DEVICE_GET_INFO")
    return card_h
end

function M.unmount()
    sys.unsubscribe("ABOUT_DEVICE_INFO", on_device_info)
    value_setters = {}
end
return M
