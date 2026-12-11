-- Local audio browser and playback service. UI communicates through sys messages.
local audio_hw = require "audio_hw"

local M = {}
local OWNER = "music_app"
local audio_config = audio_hw.cfg() or {}
local SUPPORTED = audio_config.model == "air1103"
    and { mp3 = true, pcm = true }
    or { mp3 = true, wav = true, amr = true, pcm = true }
local generation = 0
local current_path
local playing = false
local pending = false
local release_timer

local function publish(state, message, path)
    current_path = path or current_path
    sys.publish("MUSIC_STATUS", {
        state = state,
        message = message,
        path = current_path,
    })
end

local function stop_internal(release)
    generation = generation + 1
    pending = false
    if release_timer then sys.timerStop(release_timer); release_timer = nil end
    if playing then
        local exaudio = audio_hw.exaudio()
        if exaudio and exaudio.play_stop then pcall(exaudio.play_stop, {type = 0}) end
        playing = false
    end
    if release then
        release_timer = sys.timerStart(function()
            release_timer = nil
            audio_hw.release(OWNER)
        end, 700)
    end
end

local function list_directory(path)
    local items = {}
    local offset = 0
    while offset < 1000 do
        local ok, page = io.lsdir(path, 100, offset)
        if type(ok) == "table" and page == nil then page, ok = ok, true end
        if not ok or type(page) ~= "table" or #page == 0 then break end
        for _, entry in ipairs(page) do
            local name = type(entry) == "string" and entry or entry.name
            local is_dir = type(entry) == "table" and entry.type == 1
            if type(name) == "string" then
                name = name:gsub("^/+", "")
                if name:sub(-1) == "/" then name, is_dir = name:sub(1, -2), true end
                local ext = name:match("%.([^%.]+)$")
                if is_dir or (ext and SUPPORTED[ext:lower()]) then
                    items[#items + 1] = {
                        name = name,
                        path = path .. name .. (is_dir and "/" or ""),
                        is_dir = is_dir,
                    }
                end
            end
        end
        offset = offset + #page
        if #page < 100 then break end
    end
    table.sort(items, function(a, b)
        if a.is_dir ~= b.is_dir then return a.is_dir end
        return a.name:lower() < b.name:lower()
    end)
    return items
end

local function on_list_request(path)
    sys.taskInit(function()
        local ok, items = pcall(list_directory, path)
        if ok then
            sys.publish("MUSIC_LIST_RESULT", path, items, nil)
        else
            sys.publish("MUSIC_LIST_RESULT", path, {}, tostring(items))
        end
    end)
end

local function start_playback(path, token)
    if token ~= generation then return end
    log.info("music_app", "开始播放", path)
    local acquired, acquire_error = audio_hw.acquire(OWNER)
    if not acquired then
        pending = false
        publish("error", acquire_error or "音频正在被其他功能使用", path)
        log.warn("music_app", "音频资源申请失败", tostring(acquire_error))
        return
    end

    local setup_ok, setup_error = audio_hw.setup(nil, OWNER)
    if not setup_ok then
        pending = false
        audio_hw.release(OWNER)
        publish("error", setup_error or "音频初始化失败", path)
        log.error("music_app", "音频初始化失败", tostring(setup_error))
        return
    end

    local exaudio = audio_hw.exaudio()
    if not exaudio or type(exaudio.play_start) ~= "function" then
        pending = false
        audio_hw.release(OWNER)
        publish("error", "exaudio.play_start 不可用", path)
        return
    end

    if audio_hw.is_air1103() then
        local version = type(exaudio.version) == "function" and exaudio.version() or "unknown"
        local chip_ok, chip = pcall(require, "air1103")
        local codec_ready = codec and type(codec.pcm16_converter) == "function"
        local audio_v2_ready = type(exaudio.is_audio_v2) == "function" and exaudio.is_audio_v2()
        log.info("music_app", "MP3 能力", "exaudio", tostring(version), "audio_v2", audio_v2_ready,
            "codec.pcm16_converter", codec_ready, "air1103.play_file",
            chip_ok and type(chip.play_file) or "missing")
        if tostring(version) < "202612060003" or not audio_v2_ready or not chip_ok
            or type(chip.play_file) ~= "function" or not codec_ready then
            pending = false
            audio_hw.release(OWNER)
            publish("error", "当前固件缺少 Air1103 MP3 解码能力，请更新 F101 固件", path)
            log.warn("music_app", "Air1103 file playback unavailable", "exaudio", version,
                "audio_v2", audio_v2_ready, "air1103.play_file", chip_ok and type(chip.play_file) or "missing",
                "pcm16_converter", codec_ready)
            return
        end
    end

    local call_ok, started, reason = audio_hw.play_start({
        type = 0,
        content = path,
        cbfnc = function(event, result)
            if event == exaudio.PLAY_DONE and generation == token then
                playing = false
                pending = false
                log.info("music_app", "播放结束", path, tostring(result))
                if result and result ~= "done" and result ~= "stopped" then
                    local detail = tostring(result)
                    local message = detail == "decode_failed" and "MP3 解码失败，文件可能损坏或编码不兼容"
                        or detail == "invalid_mp3" and "MP3 文件头无效或文件无法读取"
                        or detail == "read_failed" and "读取 TF 卡音频文件失败"
                        or detail == "uart_write_failed" and "Air1103 串口输出失败"
                        or detail == "playback_failed" and "音频播放内部异常，请查看 exaudio.file 日志"
                        or ("播放失败: " .. detail)
                    publish("error", message, path)
                    audio_hw.release(OWNER)
                elseif result == "stopped" then
                    publish("stopped", "已停止", path)
                    audio_hw.release(OWNER)
                else
                    publish("done", "播放完成", path)
                    release_timer = sys.timerStart(function()
                        release_timer = nil
                        audio_hw.release(OWNER)
                    end, 700)
                end
            end
        end,
    })
    if not call_ok or not started then
        pending = false
        audio_hw.release(OWNER)
        local detail = call_ok and reason or started
        local message = detail == "unsupported_format" and "此音频格式不受当前输出设备支持"
            or ("播放失败: " .. tostring(detail))
        publish("error", message, path)
        log.warn("music_app", "play_start failed", tostring(call_ok and reason or started))
        return
    end

    pending = false
    playing = true
    publish("playing", "正在播放", path)
end

local function on_play_request(path)
    if type(path) ~= "string" or path == "" then return end
    log.info("music_app", "收到播放请求", path)
    local ext = path:match("%.([^%.]+)$")
    if not ext or not SUPPORTED[ext:lower()] then
        publish("error", "当前支持 MP3、WAV 和 AMR 音频", path)
        return
    end
    if audio_hw.busy(OWNER) then
        publish("error", "音频正在被其他功能使用", path)
        return
    end

    local was_playing = playing
    stop_internal(false)
    current_path = path
    local token = generation
    pending = true
    publish("preparing", "正在准备播放", path)

    sys.taskInit(function()
        if was_playing then
            local exaudio = audio_hw.exaudio()
            if exaudio and exaudio.play_stop then pcall(exaudio.play_stop, {type = 0}) end
            sys.wait(700)
        end
        start_playback(path, token)
    end)
end

local function on_stop_request()
    stop_internal(true)
    publish("stopped", "已停止", current_path)
end

sys.subscribe("MUSIC_LIST_REQ", on_list_request)
sys.subscribe("MUSIC_PLAY_REQ", on_play_request)
sys.subscribe("MUSIC_STOP_REQ", on_stop_request)

return M
