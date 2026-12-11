--[[
@module  tts_app
@summary TTS 播报服务（云端下行/本地共用播放路径）
@version 1.0.0
@date    2026.09.23
@author  江访

=== 设计要点 ===

1. 播放统一走 exaudio.play_start({ type = 1, content = 文本 })，
   **不走旧框架 audio.tts()**：旧框架在 DAC 模式下不出声（PA/DAC 通路
   未正确配置，llm_chat 已踩过）。DAC / ES8311 / TM8211 等 model 全走
   exaudio 统一路径，机型差异全部收敛在 config.hw.audio 表。

2. 打断式播报：新播报打断旧播报（含 AI 助手的 TTS）。打断只发一次
   play_stop，并广播 TTS_INTERRUPTED 让持有方（llm_chat）清理自身状态；
   旧播讲协程靠「播放代次 gen」自行退出，**不做** llm_chat 那套 vol(0)
   全局静音等待（那是它页面切换竞争的特有路径，会误伤新播报）。

3. **严禁 pm(SHUTDOWN)**：TTS 只需 play_stop。SHUTDOWN 会让 DAC 下电，
   再 setup + play_start 会失败（Air8601 DAC 模式已验证）。

4. 音量每次起播时读 project_config.hw.audio.play_vol（settings_disp_app
   的 set_volume 统一写回点，media_volume 持久化恢复），自动跟随
   「亮度和声音」页的音量设置，勿缓存、勿另起炉灶。

5. 无音频能力（hw.audio 未配置）时 available() 返回 false，say 静默跳过
   并发布 TTS_PLAY_END(false)。同一份固件在有/无喇叭的板子上都安全。

=== 对外接口 ===

  tts_app.available()   -> boolean  是否具备播报能力（hw.audio + exaudio）
  tts_app.say(text)             -- 异步播报（任意上下文可调，打断当前播报）
  tts_app.stop()                -- 停止当前播报

=== 对外事件 ===

  订阅  TTS_PLAY_REQUEST   string   请求播报文本（aircloud_app 等转发进来）
  订阅  TTS_STOP_REQUEST            请求停止播报
  发布  TTS_PLAY_BEGIN     string   开始播报（文本）
  发布  TTS_PLAY_END       boolean  播报结束（true=完整播完）
  发布  TTS_INTERRUPTED             播报被外部打断（持有方据此清理自身状态）
]]

local M = {}

-- exaudio 是固件扩展库，须 require 绑定（video_util / llm_chat 同款拿法），
-- 裸用全局 exaudio 在 LuatOS 里恒为 nil（会导致 available() 误判成"无音频能力"回 ERR no audio）；
-- 其顶层引用 i2s 常量，无音频固件上 require 会报错，故 pcall 兜底置 nil
local ok_exaudio, exaudio = pcall(require, "exaudio")
if not ok_exaudio then exaudio = nil end

-- exaudio.setup 入参统一组装（必带 uart_id/audio_mode，Air1103 靠它绑到 UART6）
local audio_hw = require "audio_hw"
-- 音频单通路：录音/播放统一走 audio_hw（Air1103 板录音出 MIC、播放出语音芯片下行）

local gen = 0   -- 播放代次：stop/新 say 时 +1，旧协程据此退出

--- 能力探测：C 库可能是 userdata，不能用 type(t)=="table" 前置判断
--- （见 aircloud_app 头部 has_api 的坑说明）
local function has_fn(t, key)
    if t == nil then return false end
    local ok, f = pcall(function() return t[key] end)
    return ok and type(f) == "function"
end

--- 读音频硬件配置（hw.audio 不存在 = 本板无播报能力）
local function get_audio_cfg()
    return _G.project_config and _G.project_config.hw and _G.project_config.hw.audio
end

function M.available()
    return exaudio ~= nil and get_audio_cfg() ~= nil
        and has_fn(exaudio, "setup") and has_fn(exaudio, "play_start")
end

--- 起播前保证音频通路完整：入参由 audio_hw 统一组装（必带 uart_id/audio_mode），
--- 音量也由它按 ac.play_vol（「亮度和声音」页 set_volume 的统一写回点）套用
local function tts_setup()
    local ok, err = audio_hw.setup()
    if not ok then
        log.warn("tts_app", "exaudio.setup 异常/失败", err)
        return false, err
    end
    return true
end

--- 播放一段文本（仅在协程内调用）
--- @param text string 播报文本
--- @param my_gen number 本次播放的代次
--- @return boolean 是否完整播完
local function play_blocking(text, my_gen)
    if not get_audio_cfg() then return false end
    local setup_ok, setup_error = tts_setup()
    if not setup_ok then
        sys.publish("TTS_PLAY_STATUS", false, setup_error)
        return false
    end
    sys.wait(100)                       -- 等 DAC/PA 上电稳定（setup 后需要时间）
    if gen ~= my_gen then return false end

    local done, playback_reason = false, nil
    -- 起播并取回 exaudio 的真实返回值：ok=pcall 结果，ret=起播是否成立，reason=拒绝原因
    local ok, ret, reason = audio_hw.play_start({
        type = 1,
        content = text,
        cbfnc = function(event, reason)
            if event == exaudio.PLAY_DONE then
                playback_reason = reason
                done = true
            end
        end
    })
    if not (ok and ret) then
        log.warn("tts_app", "exaudio.play_start 失败:", tostring(ok and reason or ret))
        return false
    end
    sys.publish("TTS_PLAY_BEGIN", text)

    local t = 0
    while not done and gen == my_gen and t < 30000 do
        sys.wait(100); t = t + 100
    end

    if not done and gen == my_gen then
        -- 自身超时未播完：补一次干净停止（TTS 只需 play_stop，勿 pm(SHUTDOWN)）
        pcall(exaudio.play_stop, { type = 1 })
    end
    if not done then return false end
    if playback_reason and playback_reason ~= "done" then
        log.warn("tts_app", "TTS 播放结束但未成功", playback_reason)
        sys.publish("TTS_PLAY_STATUS", false, playback_reason)
        return false
    end
    sys.publish("TTS_PLAY_STATUS", true, "done")
    return true
end

--- 异步播报（打断当前播报），任意上下文可调
play_blocking = audio_hw.guard(play_blocking)

function M.say(text)
    if audio_hw.busy() then
        sys.publish("TTS_PLAY_END", false)
        return false, "audio_busy"
    end
    if type(text) ~= "string" or text == "" then return end
    if not M.available() then
        log.warn("tts_app", "无音频能力（hw.audio 未配置），跳过播报:", text)
        sys.publish("TTS_PLAY_END", false)
        return
    end
    gen = gen + 1
    local my_gen = gen
    sys.publish("TTS_INTERRUPTED")          -- 让 llm_chat 等持有方清理状态
    pcall(exaudio.play_stop, { type = 1 })  -- 打断上一条（含 AI 助手 TTS）
    sys.taskInit(function()
        local ok = play_blocking(text, my_gen)
        if gen == my_gen then
            sys.publish("TTS_PLAY_END", ok and true or false)
        end
    end)
end

--- 停止当前播报
function M.stop()
    if audio_hw.busy() then return false, "audio_busy" end
    gen = gen + 1
    sys.publish("TTS_INTERRUPTED")
    pcall(exaudio.play_stop, { type = 1 })
    sys.publish("TTS_PLAY_END", false)
end

sys.subscribe("TTS_PLAY_REQUEST", function(text) M.say(tostring(text or "")) end)
sys.subscribe("TTS_STOP_REQUEST", function() M.stop() end)

log.info("tts_app", "模块已加载, available=", M.available())
return M
