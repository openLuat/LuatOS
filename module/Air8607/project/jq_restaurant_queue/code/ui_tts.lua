--[[
@module  ui_tts
@summary 叫号语音播报（LuatOS 内置 TTS + 板上 DAC/功放）
@version 1.0.0
@usage
local TTS = require "ui_tts"
TTS.init()                 -- 建常驻播报任务（在 sys.taskInit 里调用）
TTS.say("A 0 2 9 号，请进店就餐啦")

=== 为什么用 exaudio 而不是直接 audio_v2.tts ===
本板是 Air1603 内置 DAC + HT6873 功放，播报前要先把功放使能脚（GPIO73）拉高、
等 DAC / PA 稳定，并在结束时判断播放完成。exaudio 已经把这套时序和
新/旧音频框架的差异都封好了，直接调 audio_v2.tts 会漏掉 PA 时序（没声）。

=== 三个必须注意的点 ===
1) exaudio.setup() 全工程只能调一次。重复调用会重配编解码器，
   在带 ES8311 的板子上会反复 i2c.setup，直接导致触摸失灵。这里用 ready 标志兜住。
2) 播报是"单任务 + 打断"模型：新播报会打断旧的（叫号屏本来就该这样）。
   不要在触摸回调里 sys.taskInit —— 任务在 init() 里一次性建好，回调只 publish。
   一条内容可以念多遍（say 的第二个参数），两遍之间留 300ms，新播报到来时立即中断后续遍数。
3) 没有 TTS 引擎 / 没有喇叭时必须静默降级，屏幕提示照常，绝不能因为播报失败卡住界面。
]]

local C = require "config"
local TTS = {}

local exaudio          -- exaudio 模块
local ready = false    -- 音频已初始化
local dead = false     -- 初始化失败，不再重试
local gen = 0          -- 播报代次，用于打断
local pending_text     -- 待播文本
local pending_gen
local pending_times    -- 这条要念几遍
local task_started = false
local fail_count = 0

local TOPIC = "RQ_SPEAK"

--[[字面 require："exaudio" —— 打包工具按这段文本决定要不要把脚本库带上]]
local function load_exaudio()
    local ok, mod = pcall(function() return require "exaudio" end)
    if ok and type(mod) == "table" then return mod end
    return nil
end

local function setup()
    if ready then return true end
    if dead then return false end

    local cfg = C.TTS
    if not cfg or not cfg.enable then
        dead = true
        return false
    end

    exaudio = load_exaudio()
    if not exaudio then
        log.warn(C.LOG_TAG, "固件/脚本库缺 exaudio，语音播报关闭（屏幕提示不受影响）")
        dead = true
        return false
    end

    local ok, ret = pcall(exaudio.setup, {
        model       = cfg.model,
        pa_ctrl     = cfg.pa_ctrl,
        pa_on_level = cfg.pa_on_level,
        dac_delay   = cfg.dac_delay,
        pa_delay    = cfg.pa_delay,
    })
    if not ok or not ret then
        log.warn(C.LOG_TAG, "音频初始化失败，语音播报关闭", ret)
        dead = true
        return false
    end

    pcall(exaudio.vol, cfg.vol or 75)
    ready = true
    log.info(C.LOG_TAG, "语音播报就绪", "model=" .. tostring(cfg.model),
        "vol=" .. tostring(cfg.vol or 75), "PA=GPIO" .. tostring(cfg.pa_ctrl))
    return true
end

--========== 单遍播放 ==========
--[[播一遍：返回 false = 引擎失败（已累计失败次数），true = 播完或被打断]]
local function play_once(text, my)
    pcall(exaudio.play_stop, { type = 1 })
    local done = false
    local okp, ok2 = pcall(exaudio.play_start, {
        type    = 1,
        content = text,
        cbfnc   = function(ev)
            if ev == exaudio.PLAY_DONE then done = true end
        end,
    })
    if not (okp and ok2) then
        fail_count = fail_count + 1
        log.warn(C.LOG_TAG, "TTS 播放失败", tostring(ok2), "第", fail_count, "次")
        if fail_count >= 3 then
            dead, ready = true, false
            log.error(C.LOG_TAG, "连续 3 次播报失败，关闭语音（屏幕提示不受影响）")
        end
        return false
    end

    fail_count = 0
    local waited, limit = 0, C.TTS.max_ms or 15000
    while not done and gen == my and waited < limit do
        sys.wait(100)
        waited = waited + 100
    end
    if not done and gen == my then
        -- 超时或引擎没回调，强制收尾，避免下一条一直排队
        pcall(exaudio.play_stop, { type = 1 })
    end
    return true
end

--========== 常驻播报任务 ==========
local function speak_loop()
    while true do
        sys.waitUntil(TOPIC, 500)
        local text = pending_text
        if text then
            local my = pending_gen
            local times = pending_times or 1
            pending_text, pending_times = nil, nil
            -- 期间又来了新播报就直接丢弃这一条
            if my == gen and setup() then
                for n = 1, times do
                    if gen ~= my then break end
                    if not play_once(text, my) then break end
                    if n < times then
                        -- 两遍之间留个短停顿，听感上才像"再念一遍"而不是连读
                        local gap = 0
                        while gen == my and gap < 300 do
                            sys.wait(50)
                            gap = gap + 50
                        end
                    end
                end
            end
        end
    end
end

--[[建播报任务（必须在 task 上下文里调，main.lua 的 boot 里调一次）]]
function TTS.init()
    if task_started then return end
    task_started = true
    sys.taskInit(speak_loop)
end

--[[播报一段文字（异步，打断上一条）
@param string text 要念的内容
@param int times 念几遍，默认 1；叫号统一念两遍
]]
function TTS.say(text, times)
    if not text or text == "" then return end
    local cfg = C.TTS
    if not cfg or not cfg.enable or dead then return end

    times = tonumber(times) or 1
    if times < 1 then times = 1 end

    gen = gen + 1
    pending_text, pending_gen, pending_times = text, gen, times

    if not task_started then TTS.init() end
    sys.publish(TOPIC)
end

--[[立即停止当前播报]]
function TTS.stop()
    gen = gen + 1
    pending_text = nil
    if ready and exaudio then pcall(exaudio.play_stop, { type = 1 }) end
end

--[[当前是否可用（初始化过且没被判死）]]
function TTS.available()
    if dead then return false end
    local cfg = C.TTS
    return cfg and cfg.enable and true or false
end

--[[号码转成"逐位"念法：A029 → "A 0 2 9"
队列号是编号不是数量，念"二十九"会听错，逐位念最清楚。]]
function TTS.spell_no(no)
    if not no then return "" end
    if not (C.TTS and C.TTS.spell) then return no end
    local out = {}
    for i = 1, #no do
        out[#out + 1] = no:sub(i, i)
    end
    return table.concat(out, " ")
end

return TTS
