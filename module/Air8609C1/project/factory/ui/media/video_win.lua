-- Local video player for HZV files and firmware-enabled MP4 playback.
local theme = require "ui_theme"
local video_picker = require "video_picker"
local video_util = require "video_util"
local config = (((_G.project_config or {}).media or {}).video or {})
local frame_size = config.default_frame_size or {}

local window_id
local root, viewport, placeholder, file_label, status_label, play_button, loop_button
local queue, queue_w, view_w, view_h, file_w
local player
local current_file
local playing, loop, completed = false, true, false
local pending = false
local open_files = {}
local queue_rows = {}

local function filename(path)
    return path and (path:match("([^/]+)$") or path) or "未选择视频"
end

local function show_status(text)
    if status_label then status_label:set_text(text) end
end

local function sync_controls()
    if not root then return end
    local text = theme.fit_text(filename(current_file), file_w, theme.fs("h3"))
    file_label:set_text(text)
    play_button:set_text(playing and "暂停" or (completed and "重播" or "播放"))
    loop_button:set_text(loop and "循环开" or "循环关")
end

local function release_player()
    if player then
        pcall(function() player:stop() end)
        pcall(function() player:destroy() end)
        player = nil
    end
    playing, completed = false, false
end

local function play(path)
    if not root then return end
    current_file = path
    release_player()
    placeholder:set_text("正在打开视频")
    pending = true
    sync_controls()
    show_status("正在打开")
    video_util.after_release(function()
        if not viewport or current_file ~= path then return end
        pending = false
        local ok, vw, vh, fmt, reason = video_util.check_frame(path)
        if not ok or (fmt ~= "hzv" and fmt ~= "mp4") then
            placeholder:set_text(reason or "当前仅支持 HZV 和 MP4 格式")
            show_status("无法播放")
            return
        end
        if fmt == "mp4" then
            vw, vh = view_w, view_h
        elseif not vw or not vh then
            vw, vh = video_util.frame_size(path, frame_size.w or 480, frame_size.h or 320)
        end
        -- HZV retains native dimensions. MP4 uses the player layer bounded by the viewport.
        player = video_util.create_player(path, {
            parent = viewport, x = math.floor((view_w - vw) / 2), y = math.floor((view_h - vh) / 2),
            w = vw, h = vh, loop = loop,
            on_complete = function()
                playing, completed = false, true
                sync_controls()
                show_status("播放完成")
            end,
        })
        playing = player ~= nil
        placeholder:set_text(playing and "" or (fmt == "mp4"
            and "MP4 解码后端未启用或初始化失败" or "无法播放该视频"))
        local cropped = vw > view_w or vh > view_h
        show_status(playing and (cropped and "正在播放  当前画面按原尺寸裁切" or "正在播放") or "无法播放")
        sync_controls()
    end)
end

local function render_queue()
    for _, row in ipairs(queue_rows) do row:destroy() end
    queue_rows = {}
    local y = 0
    for _, path in ipairs(open_files) do
        local selected = path == current_file
        queue_rows[#queue_rows + 1] = theme.row(queue, {
            x = 0, y = y, w = queue_w, h = theme.dp(48),
            text = filename(path), icon = "video",
            bg = selected and theme.C.selected or theme.C.surface,
            opa = theme.OPA.glass, border = theme.C.stroke_soft,
            on_click = function()
                sys.timerStart(function()
                    if not root then return end
                    play(path)
                    render_queue()
                end, 1)
            end,
        })
        y = y + theme.dp(54)
    end
    if #open_files == 0 then
        queue_rows[1] = theme.label(queue, {
            x = 0, y = theme.dp(8), w = queue_w, h = theme.dp(30),
            text = "暂无已选视频", px_size = theme.fs("label"), color = theme.C.t2,
        })
    end
end

local function select_file(path)
    for index, file in ipairs(open_files) do
        if file == path then table.remove(open_files, index); break end
    end
    table.insert(open_files, 1, path)
    if #open_files > 8 then table.remove(open_files) end
    play(path)
    render_queue()
end

local function open_picker()
    video_picker.open({
        media_type = "video",
        start_path = (current_file and current_file:match("^(.+/)")) or "/",
        sw = screen_w, sh = screen_h, on_pick = select_file,
    })
end

local function toggle_play()
    if pending then return end
    if not current_file then open_picker(); return end
    if not player or completed then play(current_file); return end
    if playing then
        pcall(function() player:pause() end)
        playing = false
        show_status("已暂停")
    else
        pcall(function() player:play() end)
        playing = true
        show_status("正在播放")
    end
    sync_controls()
end

local function build_ui(file)
    local ctx = theme.page({
        title = "视频",
        on_back = function() if window_id then exwin.close(window_id) end end,
    })
    root = ctx.base
    local dp = theme.dp
    local gap, ctrl_h = dp(12), dp(42)
    local wide = ctx.w >= dp(540) and ctx.sw > ctx.sh
    local player_w = wide and math.floor((ctx.w - gap) * .64) or ctx.w
    view_w = player_w
    view_h = math.max(dp(50), math.min(math.floor(view_w * 9 / 16),
        ctx.h - dp(wide and 124 or 242)))
    viewport = theme.box(root, {
        x = ctx.x, y = ctx.y, w = view_w, h = view_h,
        color = 0x101723, opa = 255, radius = theme.R.md, clip_corner = true,
    })
    placeholder = theme.label(viewport, {
        x = gap, y = math.max(0, math.floor((view_h - dp(25)) / 2)),
        w = view_w - gap * 2, h = dp(25), text = "选择本地视频开始播放",
        px_size = theme.fs("label"), color = 0xD6E3F7, align = airui.TEXT_ALIGN_CENTER,
    })
    local info_y = ctx.y + view_h + gap
    local info = theme.card(root, { x = ctx.x, y = info_y, w = view_w, h = dp(103) })
    file_w = view_w - 2 * gap
    file_label = theme.label(info, {
        x = gap, y = dp(8), w = file_w, h = dp(28),
        text = "", px_size = theme.fs("h3"), color = theme.C.t1,
    })
    status_label = theme.label(info, {
        x = gap, y = dp(34), w = file_w, h = dp(21),
        text = "本地视频  HZV / MP4", px_size = theme.fs("micro"), color = theme.C.t2,
    })
    local bw = math.floor((file_w - gap * 2) / 3)
    play_button = theme.button(info, {
        x = gap, y = dp(55), w = bw, h = ctrl_h, text = "播放", on_click = toggle_play,
    })
    loop_button = theme.ghost_button(info, {
        x = gap * 2 + bw, y = dp(55), w = bw, h = ctrl_h, text = "循环开",
        on_click = function()
            loop = not loop
            sync_controls()
            if current_file and (playing or pending) then play(current_file) end
        end,
    })
    theme.ghost_button(info, {
        x = gap * 3 + bw * 2, y = dp(55), w = bw, h = ctrl_h, text = "选择文件",
        on_click = open_picker,
    })

    local queue_x = wide and ctx.x + player_w + gap or ctx.x
    local queue_y = wide and ctx.y or info_y + dp(103) + gap
    queue_w = wide and ctx.w - player_w - gap or ctx.w
    theme.section(root, { x = queue_x, y = queue_y, w = queue_w, h = dp(30), text = "本次打开" })
    queue_y = queue_y + dp(31)
    queue = theme.box(root, {
        x = queue_x, y = queue_y, w = queue_w, h = math.max(1, ctx.sh - ctx.pad - queue_y),
        opa = 0, scrollable = true,
    })
    current_file = nil
    sync_controls()
    local initial = type(file) == "string" and file ~= "" and file or config.default_file
    if initial and initial ~= "" and io.exists(initial) then select_file(initial)
    else render_queue() end
end

local function on_destroy()
    video_util.cancel_pending()
    release_player()
    video_picker.close()
    if root then root:destroy() end
    root, viewport, window_id, pending = nil, nil, nil, false
    placeholder, file_label, status_label, play_button, loop_button = nil, nil, nil, nil, nil
    queue, queue_rows, open_files = nil, {}, {}
    current_file = nil
end

sys.subscribe("OPEN_VIDEO_WIN", function(file)
    if window_id then return end
    window_id = exwin.open({
        on_create = function() build_ui(file) end,
        on_destroy = on_destroy,
    })
end)
