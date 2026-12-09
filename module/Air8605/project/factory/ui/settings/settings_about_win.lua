--[[
@module  settings_about_win
@summary 设置首页「设备信息」卡
@version 4.0
@date    2026.12.09
@author  江访

=== v4.0 变更（与 Air8607C1 固件设置页对齐）===
1) 字段收成 5 行：设备型号 / 设备ID / 主控芯片 / 固件版本 / 屏幕分辨率
2) 删除「设备名称」行与改名弹窗（设备名称不再展示、不再修改）
3) 「内核版本」并入「固件版本」，一行两项：内核:LuatOS-SoC_xxx 脚本:001.999.xxx
4) 卡片顶部加「设备信息」小标题，键值同一行、值超宽只缩字号不折行

=== 消息协议 ===
发布: ABOUT_DEVICE_GET_INFO                  → 请求设备信息
订阅: ABOUT_DEVICE_INFO(info)                → { model, unique_id, chip, firmware, kernel, version, screen }

=== 尺寸契约 ===
theme.card 自带 1px 描边，子组件坐标原点已内移到描边内侧：行宽必须用 (w - 2)，
行堆叠总高也要比卡片外高少 2。以前按外框 w x total_h 铺满，右/下各撑出 2px ——
容器天生带 LV_OBJ_FLAG_SCROLLABLE，超出就画滚动条，这张圆角卡片上便多出一对「滑块」。
]]
local theme = require "ui_theme"

--[[可展示的信息行，顺序与固件设置页一致
设备名称按需求移除；内核版本并入固件版本，一行展示：内核:xxx 脚本:xxx]]
local INFO_ROWS = {
    { key = "设备型号",   field = "model",     shrink = false },
    { key = "设备ID",     field = "unique_id", shrink = false },
    { key = "主控芯片",   field = "chip",      shrink = false },
    { key = "固件版本",   field = "firmware",  shrink = true  },
    { key = "屏幕分辨率", field = "screen",    shrink = false },
}

-- 字号下限（与 theme.FONT_MIN 一致）：固件版本那串最长，放不下时缩到这里为止
local FIT_MIN_FS = theme.FONT_MIN or 18

-- 字段 -> 值标签的更新函数（卡片每次重建都会重新登记）
local value_setters = {}

--[[按「可用宽度」截断文本，超长补 ASCII 的 "..."。
不用省略号 U+2026：内置 hzfont 没有这个字形，会渲染成方框。]]
local function fit_value(text, w, px)
    text = tostring(text or "")
    if text == "" then return "--" end
    if theme.text_width(text, px) <= w then return text end
    local keep = px * 3 + px          -- 给 "..." 和一点余量
    local cut = #text
    while cut > 1 and theme.text_width(string.sub(text, 1, cut), px) > w - keep do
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

h 传入时卡片撑满该高度（宽屏右侧整列），富余高度均分到各行；
h 为 nil 时按内容自然高（窄屏，设置入口排在卡片下方）。]]
local function build_info_list(parent, x, y, w, h)
    local bw       = 1                     -- theme.card 默认描边宽度
    local inner_w  = w - 2 * bw            -- 卡片内容区宽
    local pad      = theme.dp(14)
    local fs_key   = math.max(theme.FONT_MIN, theme.fs("micro"))
    local fs_val   = math.max(theme.FONT_MIN, theme.fs("label"))
    local key_lh   = fs_key + 3            -- hzfont 行高 = 字号 + 3
    local val_lh   = fs_val + 3
    local title_lh = fs_val + 3
    local title_gap = theme.dp(10)
    local key_w    = theme.text_width("屏幕分辨率", fs_key)
    local value_x  = pad + key_w + theme.dp(12)
    local value_w  = inner_w - pad - value_x

    -- 卡片顶部小标题「设备信息」，与键列同一左边缘
    local total_h = pad * 2 + title_lh + title_gap
    for i, it in ipairs(INFO_ROWS) do
        it.row_h = theme.dp(8) * 2 + val_lh
        total_h = total_h + it.row_h + (i < #INFO_ROWS and 1 or 0)
    end

    local card_h = math.max(h or 0, total_h + 2 * bw)
    local extra = card_h - total_h - 2 * bw
    local card = theme.card(parent, { x = x, y = y, w = w, h = card_h, border_w = bw })

    theme.label(card, {
        x = pad, y = pad, w = inner_w - pad * 2, h = title_lh,
        text = "设备信息", px_size = fs_val,
        color = theme.C.t2, align = airui.TEXT_ALIGN_LEFT,
    })

    local cy = pad + title_lh + title_gap
    for i, it in ipairs(INFO_ROWS) do
        local row_h = it.row_h + math.floor(extra * i / #INFO_ROWS) - math.floor(extra * (i - 1) / #INFO_ROWS)
        local row = theme.box(card, {
            x = 0, y = cy, w = inner_w, h = row_h,
            color = theme.C.black, opa = 0,
        })

        theme.label(row, {
            x = pad, y = math.floor((row_h - key_lh) / 2),
            w = key_w, h = key_lh,
            text = it.key, px_size = fs_key,
            color = theme.C.t3, align = airui.TEXT_ALIGN_LEFT,
        })

        -- 值一律单行：放不下先缩字号（固件版本那串最长），缩到底再截断兜底
        local function size_for(text, base)
            local size = base
            if not it.shrink then return size end
            while size > FIT_MIN_FS and theme.text_width(text, size) > value_w do
                size = size - 1
            end
            return size
        end
        local value_label
        local function set_value(text)
            text = tostring(text or "")
            local size = size_for(text, fs_val)
            local display_text = fit_value(text, value_w, size)
            local value_h = size + 3
            -- Label 没有垂直对齐属性，按实际字号居中创建，避免单行值顶在两行框上方。
            if value_label and not value_label:is_destroyed() then value_label:destroy() end
            value_label = theme.label(row, {
                x = value_x, y = math.floor((row_h - value_h) / 2), w = value_w, h = value_h,
                text = display_text, px_size = size,
                color = theme.C.t1, align = airui.TEXT_ALIGN_LEFT,
            })
        end
        value_setters[it.field] = set_value
        set_value("--")

        if i < #INFO_ROWS then
            theme.divider(card, { x = pad, y = cy + row_h, w = inner_w - 2 * pad })
        end
        cy = cy + row_h + 1
    end

    return card, card_h
end

--[[设备信息回填：值由 settings_about_app 上报
（设备型号取自校准区、设备ID 与主控芯片读硬件）]]
local function on_device_info(info)
    if type(info) ~= "table" then return end
    for _, it in ipairs(INFO_ROWS) do
        local v = info[it.field]
        -- 固件版本：老字段缺失 firmware 时现场拼一行（内核 + 脚本）
        if it.field == "firmware" and (v == nil or v == "") then
            v = string.format("内核:%s 脚本:%s",
                tostring(info.kernel or "--"), tostring(info.version or "--"))
        end
        local set = value_setters[it.field]
        if set and v ~= nil and v ~= "" then set(tostring(v)) end
    end
    log.info("settings_about", "UI更新设备信息")
end

local M = {}
--[[挂载设备信息卡
宽屏：parent 省略，卡片撑满 (x, y, w, h) 整列；
窄屏：parent 给出滚动容器，卡片按内容自然高，返回值供调用方在下方排设置入口。]]
function M.mount(root, x, y, w, h, parent)
    value_setters = {}

    local host = root
    local fill_h = h
    if parent then
        -- 窄屏：卡片按内容自然高，设置入口排在卡片下方
        fill_h = nil
        host = theme.box(parent, {
            x = x, y = y, w = w, h = h,
            color = theme.C.black, opa = 0, scrollable = true,
        })
        x, y = 0, 0
    end

    local _, card_h = build_info_list(host, x, y, w, fill_h)
    -- 本地就能确定的先填上，其余等业务层上报（避免先闪一行 "--"）
    on_device_info({
        firmware = "内核:-- 脚本:" .. tostring(_G.VERSION or "--"),
        screen = string.format("%d × %d", screen_w or 480, screen_h or 800),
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
