local theme = require "ui_theme"

local window_id
local root
local change_timer
local build_ui

local function select_appearance(id, wall)
    if id == theme.current() and wall == theme.current_wallpaper() then return end
    if change_timer then sys.timerStop(change_timer) end
    change_timer = sys.timerStart(function()
        change_timer = nil
        if not window_id or not theme.set_appearance(id, wall) then return end
        sys.publish("UI_THEME_CHANGED", id)
        root:destroy()
        build_ui()
    end, 60)
end

local function preview_tile(parent, x, y, w, h, label, selected, src, style, on_click)
    local dp = theme.dp
    local inset = dp(8)
    local tile = theme.card(parent, {
        x = x, y = y, w = w, h = h, radius = theme.R.md,
        border = selected and theme.C.primary or theme.C.stroke,
        border_w = selected and 2 or 1,
    })
    local preview_h = h - dp(41)
    local frame = theme.box(tile, {
        x = inset, y = inset, w = w - inset * 2, h = preview_h,
        radius = theme.R.sm, color = style and style.bg or theme.C.bg,
        clip_corner = true,
    })
    if style then
        local panel_w = math.floor((w - inset * 2) * .55)
        local panel_h = math.floor(preview_h * .65)
        local pane = theme.box(frame, {
            x = math.floor((w - inset * 2 - panel_w) / 2),
            y = math.floor((preview_h - panel_h) / 2),
            w = panel_w, h = panel_h, radius = theme.R.sm,
            color = style.card, opa = 255,
        })
        theme.box(pane, {
            x = dp(8), y = dp(8), w = math.floor(panel_w * .46), h = dp(3),
            color = style.text, opa = 255, radius = 2,
        })
        theme.box(pane, {
            x = dp(8), y = panel_h - dp(17), w = math.floor(panel_w * .36), h = dp(9),
            color = style.accent, opa = 255, radius = 5,
        })
    else
        theme.image(frame, { src = src, w = w - inset * 2, h = preview_h, fit = "cover" })
    end
    theme.label(tile, {
        x = inset, y = h - dp(28), w = w - 2 * inset, h = dp(23),
        text = label, px_size = theme.fs("label"),
        color = selected and theme.C.primary or theme.C.t1, align = airui.TEXT_ALIGN_CENTER,
    })
    -- Cover the preview and label with one hit target above the decorative widgets.
    theme.box(parent, {
        x = x, y = y, w = w, h = h, opa = 0, on_click = on_click,
    })
end

build_ui = function()
    local ctx = theme.page({ title = "主题风格", on_back = function() exwin.close(window_id) end })
    root = ctx.base
    local dp = theme.dp
    local body = theme.box(root, {
        x = ctx.x, y = ctx.y, w = ctx.w, h = ctx.h, opa = 0, scrollable = true,
    })
    local gap, title_h = dp(10), dp(32)
    local col_w = math.floor((ctx.w - gap) / 2)
    local appearance_h = dp(132)
    theme.section(body, { x = 0, y = 0, w = ctx.w, h = title_h, text = "外观" })
    for i, option in ipairs({ { "dawn", "浅色" }, { "night_glass", "深色" } }) do
        local id = option[1]
        preview_tile(body, (i - 1) * (col_w + gap), title_h, col_w, appearance_h,
            option[2], theme.current() == id, nil, theme.theme_of(id).swatch,
            function() select_appearance(id, theme.current_wallpaper()) end)
    end

    local wall_y = title_h + appearance_h + dp(18)
    theme.section(body, { x = 0, y = wall_y, w = ctx.w, h = title_h, text = "壁纸" })
    local cols = ctx.w >= dp(520) and 4 or 2
    local width = math.floor((ctx.w - (cols - 1) * gap) / cols)
    local height = dp(112)
    for i, wallpaper in ipairs(theme.wallpaper_list()) do
        local id = wallpaper.id
        preview_tile(body, ((i - 1) % cols) * (width + gap),
            wall_y + title_h + math.floor((i - 1) / cols) * (height + gap), width, height,
            wallpaper.name, theme.current_wallpaper() == id, theme.wallpaper_src(id, nil, true), nil,
            function() select_appearance(theme.current(), id) end)
    end
end

local function on_destroy()
    if change_timer then sys.timerStop(change_timer); change_timer = nil end
    if root then root:destroy(); root = nil end
    window_id = nil
end

sys.subscribe("OPEN_THEME_WIN", function()
    if window_id then return end
    window_id = exwin.open({ on_create = build_ui, on_destroy = on_destroy })
end)
