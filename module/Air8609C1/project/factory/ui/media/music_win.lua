-- Local music browser UI. Playback and directory operations live in music_app.
local theme = require "ui_theme"

local window_id
local root
local list_box
local status_label
local selected_label
local play_button
local library_label
local library_page = 1
local list_hint
local playing = false
local rows = {}
local current_items = {}
local current_path = "/sd/"
local current_file
local ctx_w, title_w
local audio_config = (_G.project_config or {}).hw and (_G.project_config or {}).hw.audio or {}
local supported_formats = audio_config.model == "air1103" and "MP3、PCM" or "MP3、WAV、AMR、PCM"

local function media_name(path)
    return path and (path:match("([^/]+)$") or path) or ""
end

local function set_status(text)
    if status_label and not status_label:is_destroyed() then
        status_label:set_text(text or "")
    end
end

local function update_title()
    if selected_label then
        local width = title_w
        local text = current_file and media_name(current_file):gsub("%.[^%.]+$", "") or "尚未播放"
        selected_label:set_text(theme.fit_text(text, width, theme.fs("h3")))
    end
end

local function clear_rows()
    for _, row in ipairs(rows) do pcall(function() row:destroy() end) end
    rows = {}
end

local function play_neighbor(direction)
    local track_indexes = {}
    local selected = 0
    for index, item in ipairs(current_items) do
        if not item.is_dir then
            track_indexes[#track_indexes + 1] = index
            if item.path == current_file then selected = #track_indexes end
        end
    end
    if #track_indexes == 0 then
        set_status("此目录没有可播放音频")
        return
    end
    if selected == 0 then selected = (direction > 0) and 0 or 1 end
    selected = ((selected - 1 + direction) % #track_indexes) + 1
    local track = current_items[track_indexes[selected]]
    current_file = track.path
    update_title()
    sys.publish("MUSIC_PLAY_REQ", current_file)
end

local PAGE_SIZE = 18
local function render_items(path, items, err)
    if not list_box or path ~= current_path then return end
    clear_rows()
    current_items = items or {}
    local dp = theme.dp
    local row_h = dp(48)
    local width = ctx_w - dp(8)
    local y = 0
    local function add_row(opt)
        opt.x, opt.y, opt.w, opt.h = 0, y, width, row_h
        opt.bg, opt.opa, opt.border = theme.C.surface, theme.OPA.glass, theme.C.stroke_soft
        rows[#rows + 1] = theme.row(list_box, opt)
        y = y + row_h + dp(5)
    end
    local pages = math.max(1, math.ceil(#current_items / PAGE_SIZE))
    library_page = math.min(library_page, pages)
    local caption = "播放队列"
    if pages > 1 then caption = string.format("播放队列  %d/%d", library_page, pages) end
    library_label:set_text(caption)
    list_hint:set_text(err and ("读取目录失败: " .. tostring(err))
        or (#current_items == 0 and ("此目录没有 " .. supported_formats .. " 音频") or ""))

    if path ~= "/" then
        local up = path:gsub("/+$", ""):match("^(.*)/[^/]+$") or ""
        add_row({ text = "返回上一级", on_click = function()
            library_page = 1
            current_path = up .. "/"
            list_hint:set_text("正在读取目录")
            sys.publish("MUSIC_LIST_REQ", current_path)
        end })
    end
    if library_page > 1 then
        add_row({ text = "上一组", on_click = function()
            sys.timerStart(function()
                if not list_box or current_path ~= path then return end
                library_page = library_page - 1
                render_items(path, items, err)
            end, 1)
        end })
    end
    local first = (library_page - 1) * PAGE_SIZE + 1
    for i = first, math.min(first + PAGE_SIZE - 1, #current_items) do
        local entry = current_items[i]
        add_row({
            text = entry.name, icon = entry.is_dir and "file" or "music",
            sub = entry.is_dir and "文件夹" or nil,
            on_click = function()
                if entry.is_dir then
                    library_page = 1
                    current_path = entry.path
                    list_hint:set_text("正在读取目录")
                    sys.publish("MUSIC_LIST_REQ", current_path)
                else
                    current_file = entry.path
                    update_title()
                    sys.publish("MUSIC_PLAY_REQ", current_file)
                end
            end,
        })
    end
    if library_page < pages then
        add_row({ text = "下一组", on_click = function()
            sys.timerStart(function()
                if not list_box or current_path ~= path then return end
                library_page = library_page + 1
                render_items(path, items, err)
            end, 1)
        end })
    end
end

local function on_list_result(path, items, err)
    render_items(path, items, err)
end

local function on_music_status(status)
    if type(status) ~= "table" or not root then return end
    playing = status.state == "playing" or status.state == "preparing"
    if status.path then
        current_file = status.path
        update_title()
    end
    if play_button then play_button:set_text(playing and "停止" or "播放") end
    set_status(status.message or "")
end

local function set_directory(path)
    library_page = 1
    current_path = path
    clear_rows()
    current_items = {}
    list_hint:set_text("正在读取目录")
    sys.publish("MUSIC_LIST_REQ", path)
end

local function build_ui()
    local ctx = theme.page({
        title = "音乐",
        on_back = function() if window_id then exwin.close(window_id) end end,
    })
    root = ctx.base
    local dp = theme.dp
    local audio_cfg = (_G.project_config or {}).hw and (_G.project_config or {}).hw.audio
    if not audio_cfg then
        theme.label(root, {
            x = ctx.x, y = ctx.y, w = ctx.w, h = dp(36),
            text = "本机未配置音频输出", px_size = theme.fs("label"), color = theme.C.t2,
        })
        return
    end

    local gap = dp(12)
    local split = ctx.w >= dp(560) and ctx.w > ctx.h
    local pw = split and math.floor((ctx.w - gap) * .45) or ctx.w
    local ph = math.min(dp(330), math.floor(ctx.h * (split and .90 or .52)))
    local list_x = split and ctx.x + pw + gap or ctx.x
    local list_y = split and ctx.y or ctx.y + ph + gap
    ctx_w = split and (ctx.w - pw - gap) or ctx.w
    local card = theme.card(root, {
        x = ctx.x, y = ctx.y, w = pw, h = ph, radius = theme.R.lg,
    })
    local control_h = dp(43)
    local title_y = ph - dp(114)
    local art_size = math.max(0, math.min(dp(156), title_y - dp(25), pw - gap * 2))
    if art_size >= dp(38) then
        local art = theme.box(card, {
            x = math.floor((pw - art_size) / 2), y = math.floor((title_y - art_size) / 2),
            w = art_size, h = art_size, radius = theme.R.md, color = theme.C.selected,
        })
        local icon = math.floor(art_size * .66)
        local inset = math.floor((art_size - icon) / 2)
        theme.image(art, { icon = "music", x = inset, y = inset, w = icon, h = icon })
    end
    title_w = pw - 2 * gap
    selected_label = theme.label(card, {
        x = gap, y = math.max(2, title_y), w = title_w, h = dp(30),
        text = "", px_size = theme.fs("h3"), color = theme.C.t1, align = airui.TEXT_ALIGN_CENTER,
    })
    update_title()
    status_label = theme.label(card, {
        x = gap, y = math.max(dp(28), title_y + dp(32)), w = title_w, h = dp(25),
        text = "从播放队列选择曲目", px_size = theme.fs("micro"),
        color = theme.C.t2, align = airui.TEXT_ALIGN_CENTER,
    })

    local bw = math.floor((pw - gap * 4) / 3)
    local cy = ph - control_h - gap
    theme.ghost_button(card, {
        x = gap, y = cy, w = bw, h = control_h, text = "上一首",
        on_click = function() play_neighbor(-1) end,
    })
    play_button = theme.button(card, {
        x = gap * 2 + bw, y = cy, w = bw, h = control_h, text = "播放",
        on_click = function()
            if playing then sys.publish("MUSIC_STOP_REQ")
            elseif current_file then sys.publish("MUSIC_PLAY_REQ", current_file)
            else play_neighbor(1) end
        end,
    })
    theme.ghost_button(card, {
        x = gap * 3 + bw * 2, y = cy, w = bw, h = control_h, text = "下一首",
        on_click = function() play_neighbor(1) end,
    })

    library_label = theme.section(root, { x = list_x, y = list_y, w = ctx_w, h = dp(30), text = "播放队列" })
    local storage_y = list_y + dp(31)
    list_hint = theme.label(root, {
        x = list_x, y = storage_y, w = ctx_w, h = dp(25),
        text = supported_formats, px_size = theme.fs("micro"), color = theme.C.t2,
    })
    local items_y = storage_y + dp(30)
    list_box = theme.box(root, {
        x = list_x, y = items_y, w = ctx_w, h = math.max(1, ctx.sh - items_y - ctx.pad),
        opa = 0, scrollable = true,
    })
    set_directory(current_path)
end

local function on_destroy()
    sys.publish("MUSIC_STOP_REQ")
    if root then root:destroy(); root = nil end
    list_box, status_label, selected_label, list_hint, library_label, play_button = nil, nil, nil, nil, nil, nil
    playing = false
    rows = {}
    current_items = {}
end

local function open_handler()
    if window_id then return end
    window_id = exwin.open({
        on_create = build_ui,
        on_destroy = function()
            on_destroy()
            window_id = nil
        end,
    })
end

sys.subscribe("MUSIC_LIST_RESULT", on_list_result)
sys.subscribe("MUSIC_STATUS", on_music_status)
sys.subscribe("OPEN_MUSIC_WIN", open_handler)
