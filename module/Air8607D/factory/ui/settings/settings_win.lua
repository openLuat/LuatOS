--[[
@module  settings_win
@summary 设置主页面（TabOS 深色玻璃态）——左侧导航 + 右侧设备信息
@version 2.1
@date    2026.09.23
@author  江访
@usage
订阅: OPEN_SETTINGS_WIN → 打开设置主页
发布: OPEN_DISPLAY_WIN / OPEN_TIME_WIN / OPEN_THEME_WIN / OPEN_STORAGE_WIN /
      OPEN_STORAGE_PRI_WIN / OPEN_ABOUT_WIN
]]

require "settings_display_win"
require "settings_time_win"
require "settings_storage_win"
require "storage_pri_win"
require "settings_about_win"
require "settings_theme_win"

local theme = require "ui_theme"
local about = require "settings_about_app"

local window_id = nil
local main_container = nil

local sw, sh = 1024, 600
-- scr_w/scr_h 是「整屏」尺寸，sw/sh 会被 content_fit 收窄成内容区宽度（全屏 − 左栏），
-- 展示「屏幕分辨率」必须用前者，否则宽屏下会少写一条左栏宽度。
local scr_w, scr_h = 1024, 600
local pad = 12

-- 设置项定义（icon 为语义图标名，缺失时仅显示文字）
local ENTRY_ICONS = {
    ["OPEN_DISPLAY_WIN"]     = "brightness",
    ["OPEN_TIME_WIN"]        = "about",
    ["OPEN_THEME_WIN"]       = "theme",
    ["OPEN_STORAGE_WIN"]     = "storage",
    ["OPEN_STORAGE_PRI_WIN"] = "sort",
    ["OPEN_ABOUT_WIN"]       = "about",
}

local function update_screen_size()
    -- 本板是 1024×600 横屏，兜底必须按实装屏，不能沿用模板的 480×800 竖屏值，
    -- 否则 screen_w/screen_h 偶尔为 nil 时「屏幕分辨率」会显示成错的数。
    scr_w, scr_h = screen_w or 1024, screen_h or 600
    sw, sh = scr_w, scr_h
    -- 宽屏有左栏时收窄到右侧内容区（窄屏原样返回）；收窄后 wide 判定与内部几何自动自适应
    sw, sh = theme.content_fit(sw, sh)
    pad = theme.page_margin()
end

--[[收集当前硬件支持的设置入口]]
local function collect_entries()
    local cfg = _G.project_config or {}
    local fe = cfg.features or {}
    local ui = cfg.ui or {}
    local entries = {}

    local function add(label, event, desc)
        entries[#entries + 1] = { label = label, event = event, desc = desc, icon = ENTRY_ICONS[event] }
    end

    add("显示亮度", "OPEN_DISPLAY_WIN", "屏幕背光与媒体音量调节")
    add("设置当前时间", "OPEN_TIME_WIN", "手动校准系统时钟")
    add("主题风格", "OPEN_THEME_WIN", "外观配色与强调色")
    if ui.show_storage_settings then add("存储和内存", "OPEN_STORAGE_WIN", "文件系统容量与内存占用") end
    add("关于设置", "OPEN_ABOUT_WIN", "设备型号、固件版本等信息")
    -- 本板没有外挂 Flash，只有 TF 卡这一个外部存储位置
    if fe.sd_card then add("存储顺序", "OPEN_STORAGE_PRI_WIN", "外部应用安装位置优先级") end
    -- 客户版不装后装应用，设置里不再给「后装APP自启」入口
    return entries
end

local function read_chip(cfg)
    local expected = cfg.chip or "Air1602"
    local ok, bsp = pcall(rtos.bsp)
    local actual = (ok and type(bsp) == "string" and bsp) or ""
    -- PC 模拟器 rtos.bsp() 是 "PC"，回落配置值；真机读出别的型号要暴露出来
    if actual == "" or actual == "PC" then
        log.info("settings", "主控芯片(配置)", expected)
        return expected
    end
    if actual:find(expected, 1, true) then
        log.info("settings", "主控芯片确认", expected, actual)
        return expected
    end
    log.warn("settings", "主控芯片与配置不一致", expected, actual)
    return actual
end

local function read_resolution()
    local cfg = _G.project_config or {}
    local p = (cfg.hw and cfg.hw.lcd and cfg.hw.lcd.params) or {}
    local w, h = scr_w, scr_h
    -- display 新库优先，lcd 旧库兼容；都拿不到才用全局屏尺寸兜底。
    -- 不可裸用 lcd.getSize()：lcd→display 迁移后 _G.lcd 可能为 nil。
    local ok = pcall(function()
        local dw, dh
        if display and display.getSize then dw, dh = display.getSize() end
        if (not dw or dw == 0) and _G.lcd and _G.lcd.getSize then dw, dh = _G.lcd.getSize() end
        if dw and dw > 0 and dh and dh > 0 then w, h = dw, dh end
    end)
    if not ok then w, h = scr_w, scr_h end
    local okr, rot = pcall(function()
        return airui and airui.get_rotation and airui.get_rotation()
    end)
    if okr and (rot == 90 or rot == 270) then w, h = h, w end
    if p.w and p.h and (w ~= p.w or h ~= p.h) then
        log.warn("settings", "屏幕分辨率与屏参不一致", w, h, p.w, p.h)
    else
        log.info("settings", "屏幕分辨率确认", w, h)
    end
    return w, h
end

local function build_info_card(parent, x, y, w, h)
    local card = theme.card(parent, { x = x, y = y, w = w, h = h })

    theme.section(card, { x = pad, y = pad, w = w - 2 * pad,
        text = "设备信息与固件版本", px_size = theme.fs("label"), color = theme.C.t2 })

    local cfg = _G.project_config or {}
    local rw, rh = read_resolution()
    local rows = {
        { "设备型号", about.get_model() },
        { "主控芯片", read_chip(cfg) },
        { "内核固件全称", about.get_core_firmware() },
        { "脚本项目版本号", VERSION or "--" },
        { "屏幕分辨率", string.format("%d × %d", rw, rh) },
    }

    local row_h = math.max(theme.dp(30), math.floor((h - pad * 2 - theme.dp(24)) / math.max(1, #rows)))
    local fs = theme.fs("caption")
    local lh = fs + 3
    local tx = theme.dp(10)
    local inner = w - 2 * pad
    for i, r in ipairs(rows) do
        local y0 = pad + theme.dp(24) + (i - 1) * row_h
        local key_w = theme.text_width(r[1], fs) + theme.dp(8)
        local val_w = inner - tx - theme.dp(12) - key_w
        -- 值列吃掉左标题之外的整行宽度，一行放不下就折行，折到行高装得下为止
        local lines = math.max(1, math.ceil(theme.text_width(r[2], fs) / math.max(1, val_w)))
        if lh * lines > row_h then lines = math.max(1, math.floor(row_h / lh)) end
        theme.label(card, {
            x = pad + tx, y = y0 + math.floor((row_h - lh) / 2), w = key_w, h = lh,
            text = r[1], px_size = fs, color = theme.C.t1,
        })
        theme.label(card, {
            x = pad + inner - val_w, y = y0 + math.floor((row_h - lh * lines) / 2),
            w = val_w, h = lh * lines,
            text = theme.fit_text(r[2], val_w, fs, lines), px_size = fs,
            color = theme.C.t1, align = airui.TEXT_ALIGN_RIGHT,
        })
        if i < #rows then
            theme.divider(card, { x = pad, y = y0 + row_h, w = inner })
        end
    end
    return card
end

local function build_ui()
    update_screen_size()
    -- 统一骨架：背景 + 页边距 + 标题栏一次算清，不再各页自己拼
    local ctx = theme.page({
        title = "设置",
        sub = "显示、存储与设备信息",
        on_back = function() exwin.close(window_id) end,
    })
    main_container = ctx.base
    pad = ctx.pad

    local y = ctx.y
    local body_h = ctx.h
    local entries = collect_entries()
    local wide = sw >= 560

    if wide then
        local nav_w = math.max(theme.dp(180), math.min(theme.dp(240), math.floor(sw * 0.26)))
        local nav = theme.card(main_container, { x = pad, y = y, w = nav_w, h = body_h })

        local row_h = math.max(theme.dp(42), math.floor((body_h - pad * 2) / math.max(1, #entries)))
        row_h = math.min(row_h, theme.dp(56))
        for i, e in ipairs(entries) do
            local event = e.event
            theme.row(nav, {
                x = pad - theme.dp(2), y = pad + (i - 1) * row_h, w = nav_w - 2 * pad + theme.dp(4),
                h = row_h - theme.dp(2),
                icon = e.icon, icon_size = theme.dp(28), tint = theme.C.amber,
                text = e.label, px_size = theme.fs("body"),
                on_click = function() sys.publish(event) end,
            })
        end

        build_info_card(main_container, pad + nav_w + pad, y, sw - nav_w - 3 * pad, body_h)
    else
        -- 窄屏：两列入口卡片
        local cols = (sw >= 420) and 2 or 1
        local gap = pad
        local cw = math.floor((sw - 2 * pad - (cols - 1) * gap) / cols)
        local ch = theme.dp(62)
        for i, e in ipairs(entries) do
            local col = (i - 1) % cols
            local row = math.floor((i - 1) / cols)
            local x = pad + col * (cw + gap)
            local cy = y + row * (ch + gap)
            if cy + ch > screen_h - pad then break end
            local event = e.event
            -- 窄屏下这些行直接落在页面底色上，必须自带卡面（否则只剩孤立文字）
            theme.row(main_container, {
                x = x, y = cy, w = cw, h = ch,
                icon = e.icon, icon_size = theme.dp(28),
                px_size = theme.fs("body"), sub_px = theme.fs("micro"),
                bg = theme.C.surface, opa = theme.OPA.glass, border = theme.C.stroke,
                text = e.label, sub = e.desc,
                on_click = function() sys.publish(event) end,
            })
        end
    end
end

local function on_create() build_ui() end

local function on_destroy()
    if main_container then main_container:destroy(); main_container = nil end
end

--[[主题切换后标记脏，等本页重新获得焦点时再重建
（换肤发生在主题页，此时本页在下层；直接重建会打乱窗口栈顺序）]]
local theme_dirty = false
local function on_theme_changed() theme_dirty = true end
sys.subscribe("UI_THEME_CHANGED", on_theme_changed)

local function on_get_focus()
    if theme_dirty then
        theme_dirty = false
        if main_container then main_container:destroy(); main_container = nil end
        build_ui()
    end
end
local function on_lose_focus() end

local function open_handler()
    window_id = exwin.open({
        on_create = on_create,
        on_destroy = on_destroy,
        on_lose_focus = on_lose_focus,
        on_get_focus = on_get_focus,
    })
end

sys.subscribe("OPEN_SETTINGS_WIN", open_handler)
