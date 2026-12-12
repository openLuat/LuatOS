-- Built-in glass appearances shared by the desktop and application pages.
local theme = require "ui_theme"

-- ==================== 1. 晨曦浅色（默认主题） ====================
--[[晨曦主题对齐 portrait-os.html：彩色渐变壁纸、半透明白色卡片和浅色细描边。]]
theme.register({
    id = "dawn",
    name = "晨曦浅色",
    desc = "冷调浅白 | 琥珀强调（默认）",
    order = 1,
    style = { wallpaper = true, dark = false },
    colors = {
        -- ===== 竖屏工程（Air8609C1 720×1280）视觉基准 =====
        -- 取自 Air8609C1-v1.2.32-Lua 的 ui_shell / app_views 实际用色。
        bg = 0xEDF2F8, bg_top = 0xE6EEF9,
        panel = 0xFFFFFF, panel_hi = 0xF1F6FF, line_soft = 0xDCE5EF,
        surface = 0xFFFFFF, line = 0xDCE5EF,
        t1 = 0x182439, t2 = 0x52667D, t3 = 0x7D93AD,
        -- 主强调是蓝（键名沿用 amber，值是竖屏的 BLUE）
        amber = 0x256EC3, amber_light = 0x1F5BA8, amber_deep = 0x1B5AA8,
        cyan = 0x256EC3, cyan_light = 0x1F5BA8,
        warn = 0xC48017, warn_deep = 0xA76A12,
        green = 0x25824D, green_light = 0x1D6E3D,
        violet = 0x52667D, violet_light = 0x42556C,
        rose = 0xB83D51, rose_light = 0x9A3244,
        stroke = 0xFFFFFF, stroke_soft = 0xF2F8FC, stroke_hi = 0xD6E8F2,
        selected = 0xD4E5FB, pressed = 0xD4E5FB,
        rose_deep = 0x9A3244, green_deep = 0x1D6E3D,
        dialog = 0xFFFFFF, on_amber = 0xFFFFFF,
        bubble_user = 0x256EC3, avatar_text = 0xFFFFFF,
        dev1 = 0x52667D, dev2 = 0x7D93AD,
        scrim = 0x182439,
        divider = 0x68819A,
        -- 浅底上白滑球会「消失」，轨道压深一档、滑球保持白（见文件头注释）
        track = 0xD4E1F3, track_hi = 0x9DB4CE, input_bg = 0xFFFFFF,
        knob = 0xFFFFFF, knob_off = 0x9DB4CE,
        qr_dark = 0x182439, qr_light = 0xFFFFFF,
        rail_bg = 0xFFFFFF,
    },
    opa = {
        glass = 132, glass_hi = 158, glass_soft = 100,
        rail = 176, rail_active = 96, dock = 108,
        stroke = 255, stroke_hi = 255,
        fill = 224, fill_hi = 242,
        scrim = 150, off = 190, divider = 92,
    },
    swatch = { bg = 0xEAF0F8, card = 0xFFFFFF, accent = 0xB86E08, text = 0x1B2430 },
})

-- 深色外观沿用同一套玻璃层级和蓝色强调，只调整文字与面板的对比度。
theme.register({
    id = "night_glass",
    name = "深色",
    order = 2,
    style = { wallpaper = true, dark = true },
    colors = {
        bg = 0x172136, bg_top = 0x283550, panel = 0x25334E,
        panel_hi = 0x354668, surface = 0x26364F, line = 0x536684, line_soft = 0x475B78,
        t1 = 0xF5F8FF, t2 = 0xD0DCF1, t3 = 0xACBCD5,
        amber = 0x78BFFF, amber_light = 0xB9DFFF, amber_deep = 0x51A4F1,
        cyan = 0x85D4FF, cyan_light = 0xB6E5FF, green = 0x75D6A5, rose = 0xFFA1AC,
        on_amber = 0x101D33, dialog = 0x1F2D45,
        selected = 0x3A5678, pressed = 0x334D6E,
        stroke = 0x536684, stroke_soft = 0x475B78, stroke_hi = 0x7390B3,
        input_bg = 0x253752, rail_bg = 0x25334E, track = 0x40546F,
    },
    opa = { glass = 210, glass_hi = 240, glass_soft = 168, dock = 210, rail = 215 },
    swatch = { bg = 0x172136, card = 0x25334E, accent = 0x78BFFF, text = 0xF5F8FF },
})

theme.restore()
return theme
