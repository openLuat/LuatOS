--[[
@module  periph_audio
@summary 录音播放外设驱动（config.peripherals 中 type="audio"）
@version 1.0
@date    2026.10.26
@author  江访

=== 配置示例 ===

config/eng_xxx.lua 声明（板上只有一路音频，hw.audio 是硬件表，peripherals 只登记测试点）：
   hw = {
       audio = { model = "air1103", uart_id = 6, audio_mode = "new",
                 play_vol = 70, mic_vol = 70, record_format = "PCM_16000" },
   },
   peripherals = {
       { type = "audio", id = "audio1", name = "录音播放", record_seconds = 5 },
   }

=== 接口 ===

M.init(params)         → handle | false, err
M.list()               → { {id=, name=, handle=}, ... }
M.get(id)              → handle
M.reset_all()          → 关闭全部实例并清空注册表

handle.id / handle.name / handle.params
handle:start()         → ok, err      初始化音频（exaudio.setup，幂等）
handle:stop()          → ok           停止录音/播放并关掉音频
handle:record_start([秒]) → ok, err   录音（缺省 record_seconds 秒），可提前 record_stop
handle:record_stop()   → ok, err      提前结束录音并落盘
handle:play_start()    → ok, err      回放最近一次录音
handle:play_stop()     → ok, err      停止回放
handle:status()        → { enabled=bool, info=string }

=== 约定 ===

- 音频硬件一律读 config.hw.audio（model / uart_id / audio_mode / 音量 / 录音格式），
  没配 hw.audio 的板子 init 直接失败，"功能测试"里也不会出现「音频」组
- Air1103（model="air1103"）录音固定 PCM_16000（16kHz/16bit/单声道），回放走流式 PCM；
  其他 model 按 hw.audio.record_format 录成文件，amr/wav/mp3 走 exaudio 文件播放
- exaudio.setup 入参由 app/common/audio_hw 统一组装（必带 uart_id/audio_mode）。
  Air1103 实际接 UART6，漏传 uart_id 会被 exaudio 缺省绑到 UART1（隔离 485 那一路），
  现象是录音采不到数据、回放也没声音
- 录音起播后做 MIC 就绪探测（2.5s）：没采到数据直接报
  「未收到MIC数据，请检查麦克风、供电、UART和固件」，不让用户对着静音录音等满时长
- Air1103 的 MIC 上行常驻（见「Air1103 常驻 MIC 上行」一节）：录音不再复位芯片，
  第一帧就是真实声音；退化到 exaudio 那条路时才补 2 秒恢复上行的静音时长
- 录音一律「函数 path 手动落盘」：字符串 path 在 exaudio 内部按 "ab" 追加写，不会创建文件
  （与 module/Air8784/project/factory/user/factory.lua 同款写法）
- 状态经 sys.publish("AUDIO_TEST_STATE", id, state, info) 广播，
  state 取 idle / recording / playing / error
- 所有 exaudio.* 调用 pcall 包裹，失败返回 false + 错误串；exaudio 是固件扩展库，
  须 require 绑定，裸用全局 exaudio 在 LuatOS 里恒为 nil
]]

local M = {}

-- exaudio 是固件扩展库，须 require 绑定（tts_app / video_util 同款拿法）
local ok_exaudio, exaudio = pcall(require, "exaudio")
if not ok_exaudio then exaudio = nil end

-- exaudio.setup 入参统一组装（必带 uart_id/audio_mode，Air1103 靠它绑到 UART6）
local audio_hw = require "audio_hw"

-- 音频单通路：录音/播放统一走 audio_hw（Air1103 板录音出 MIC、播放出语音芯片下行）

-- 录音文件固定落 /ram（内存盘，掉电即失，只作当场试听）
local REC_PATH = "/ram/audio_test"
-- 流式回放每批字节数（Air1103 下行 320B/10ms，取 10 帧一批）
local PLAY_CHUNK = 3200
-- 流式回放喂数据节奏：Air1103 按 32KB/s 消费，每批等 #d/32 毫秒防溢出
local PLAY_BYTE_PER_MS = 32
-- MIC 上行就绪探测超时：Air1103 复位后约 1.4s 才恢复 MIC 上行，超时给足余量
local MIC_READY_TIMEOUT_MS = 2500
-- Air1103 录音时长补偿：芯片复位到恢复 MIC 上行之间落盘的是静音，
-- 按参考工程 boot_ms=1500 补 2 秒，用户要几秒就录到几秒有效音频
local AIR1103_UPSTREAM_DELAY_S = 2

-- 已登记实例：id → handle
local instances = {}
-- 回调由 C 层反调，带不上 handle，用模块级变量反查当前录音/回放实例
local rec_owner = nil
local play_owner = nil

-- 后置定义的收尾/关闭函数，先占位让前面的回调能引用到
local finalize_record
local audio_teardown
-- MIC 就绪探测定时器句柄（收尾时取消，防止残留定时器误判下一次录音）
local mic_probe_t = nil

-- ==================== Air1103 常驻 MIC 上行（照参考工程 flash_files/app/audio/audio_app.lua）====================
-- 参考工程的做法：初始化时复位一次让 MIC 上行常驻，之后录音只是"开始收集帧"，
-- 芯片不复位、不重启动上行，所以点录音第一帧就是真实声音，且录 5 秒就是 5 秒。
-- 它同时把 chip.feed 换成自带 55AA 解析器（校验失败只丢 1 字节重同步），
-- 而驱动内置 feed 校验失败会 rxstr="" 丢整缓冲，嘈杂 UART 下会长期解析不出帧。
local chip_ok, chip = pcall(require, "air1103")
if not chip_ok then chip = nil end
-- 模块名经变量传给 require：编译系统文本扫描扫不到，缺它的型号树不报缺文件，带它的树在 _compile_manifest 登记
local PCM_RX_MOD = "sipapp_pcm_rx"
local pcm_rx_ok, pcm_rx = pcall(require, PCM_RX_MOD)

local mic_frames = 0      -- 累计收到的 MIC 帧数（预热/存活判断）
local mic_last_ts = 0     -- 最近一次收到 MIC 帧的时间(秒)：判断上行是否还活着
local mic_rx_bytes = 0    -- UART2 原始接收字节数：诊断 Air1103 是否有上行数据
local mic_on_pcm          -- 常驻上行回调（先声明，供 parser 闭包引用）
local mic_parser = pcm_rx_ok and pcm_rx.new(function(d)
    if mic_on_pcm then mic_on_pcm(d) end
end) or nil

local original_feed, chip_feed_fn
local function mic_install()
    if not chip or not mic_parser then return false end
    if chip.feed == chip_feed_fn then return true end
    original_feed = chip.feed
    chip.feed = chip_feed_fn
    return true
end
local function mic_restore()
    if not chip then return end
    if chip.feed == chip_feed_fn and original_feed then chip.feed = original_feed end
    original_feed = nil
end
chip_feed_fn = function(data)
    if type(data) == "string" then
        mic_rx_bytes = mic_rx_bytes + #data
        return mic_parser.feed(data)
    end
end

mic_on_pcm = function(data)
    if not data or #data == 0 then return end
    mic_frames = mic_frames + 1
    mic_last_ts = os.time()
    local h = rec_owner
    if h and not h.closing and h.state == "recording" and h.rec_fp then
        h.mic_got = true
        for i = 1, #data - 1, 2 do
            local lo, hi = data:byte(i, i + 1)
            local sample = lo + hi * 256
            if sample >= 32768 then sample = sample - 65536 end
            if sample < h.pcm_min then h.pcm_min = sample end
            if sample > h.pcm_max then h.pcm_max = sample end
        end
        local wrote, result = pcall(h.rec_fp.write, h.rec_fp, data)
        if not wrote or result == nil or result == false
            or (type(result) == "number" and result ~= #data) then
            h.rec_write_error = tostring(wrote and "short write" or result)
            h.mic_fail = true
            log.warn("periph_audio", "录音写文件失败", h.id, h.rec_write_error)
        end
    end
end

-- 预热：探测 300ms，已在出帧直接返回；没帧才复位一次（此时用户还没录音，无感）
local mic_warming = false
local warm_generation = 0
local function mic_warmup(generation)
    generation = generation or warm_generation
    if generation ~= warm_generation then return false end
    if audio_hw.busy() then return false end
    if not chip or not mic_parser or not audio_hw.is_air1103() then return false end
    if mic_warming then
        -- 已有预热在跑（例如回放结束后的异步恢复）：等它结束，别让录音在没上行时开跑
        local w = 0
        while generation == warm_generation and mic_warming and w < 6000 do sys.wait(50); w = w + 50 end
        return generation == warm_generation and mic_last_ts > 0 and (os.time() - mic_last_ts) <= 2
    end
    mic_warming = true
    mic_install()
    pcall(chip.on_audio_data, mic_on_pcm)
    pcall(chip.set_rx_enable, true)
    mic_parser.reset()
    local before = mic_frames
    local rx_before = mic_rx_bytes
    local parser_before = mic_parser.stats()
    local waited = 0
    while generation == warm_generation and mic_frames == before and waited < 300 do
        sys.wait(50); waited = waited + 50
    end
    if generation ~= warm_generation then mic_warming = false; return false end
    if mic_frames > before then
        mic_warming = false
        log.info("periph_audio", "Air1103 MIC 上行已在运行，无需复位")
        return true
    end
    log.warn("periph_audio", "Air1103 MIC 上行未启动，复位一次(≈1.4s boot)")
    pcall(chip.reset)
    waited = 0
    while generation == warm_generation and mic_frames == before and waited < 3000 do
        sys.wait(50); waited = waited + 50
    end
    mic_warming = false
    local ok = generation == warm_generation and mic_frames > before
    log.info("periph_audio", "Air1103 MIC 上行预热", ok and "成功" or "失败", "等待", waited, "ms")
    if not ok then
        local stats = mic_parser.stats()
        log.warn("periph_audio", "Air1103 MIC 无有效帧", "UART RX", mic_rx_bytes - rx_before,
            "checksum", stats.checksum_errors - parser_before.checksum_errors,
            "discarded", stats.discarded - parser_before.discarded)
    end
    return ok
end

local warmup_impl = mic_warmup
mic_warmup = function(generation)
    local was_warming = mic_warming
    local ok, result = pcall(warmup_impl, generation)
    if not ok then
        if not was_warming then mic_warming = false end
        log.warn("periph_audio", "MIC warmup failed", result)
        return false
    end
    return result
end

--[[
@function audio_cfg
@summary 取板级音频配置（hw.audio），没有即本板无音频能力
@return table|nil
]]
local function audio_cfg()
    local cfg = _G.project_config
    return cfg and cfg.hw and cfg.hw.audio
end

--[[
@function publish_state
@summary 广播实例状态，并写回 handle 供 status() 读取
@param h 实例 handle
@param state idle / recording / playing / error
@param info 状态描述
]]
local function publish_state(h, state, info)
    if not h then return end
    h.state = state
    h.info = tostring(info or "")
    sys.publish("AUDIO_TEST_STATE", h.id, state, h.info)
end

--[[
@function rec_format_of
@summary 录音格式 → exaudio 常量 + 文件扩展名 + 是否 PCM（决定回放走流式还是文件）
@param ac hw.audio 配置
@return number|nil, string, boolean
]]
local function rec_format_of(ac)
    if exaudio == nil then return nil, ".pcm", true end
    -- Air1103 只支持 PCM_16000，配置写了别的也按这个走
    if ac.model == "air1103" then return exaudio.PCM_16000, ".pcm", true end
    local f = tostring(ac.record_format or "AMR_NB"):upper()
    if f == "PCM_8000"  then return exaudio.PCM_8000,  ".pcm", true end
    if f == "PCM_16000" then return exaudio.PCM_16000, ".pcm", true end
    if f == "PCM_24000" then return exaudio.PCM_24000, ".pcm", true end
    if f == "PCM_32000" then return exaudio.PCM_32000, ".pcm", true end
    if f == "PCM_48000" then return exaudio.PCM_48000, ".pcm", true end
    if f == "AMR_WB"    then return exaudio.AMR_WB,    ".amr", false end
    return exaudio.AMR_NB, ".amr", false
end

--[[
@function audio_setup
@summary 初始化音频（首次 setup，之后只 pm(RESUME) 恢复）
@param h 实例 handle
@return boolean, string|nil
]]
local function audio_setup(h)
    if audio_hw.busy() then return false, "audio_busy" end
    local ac = audio_cfg()
    if not ac then return false, "未配置 hw.audio" end
    if exaudio == nil then return false, "缺少 exaudio 扩展库" end
    if h.inited then
        pcall(exaudio.pm, exaudio.RESUME)
        -- 再次进入页面也补一次预热（上次若被别的页面停过上行，这里恢复）
        if audio_hw.is_air1103() then sys.taskInit(mic_warmup, warm_generation) end
        return true
    end

    -- 入参由 audio_hw 统一组装（DAC 模式 pa_ctrl/pa_on_level/dac_delay、
    -- ES8311 模式 i2c_id/dac_ctrl/i2s_sample 等与分总线 tx/rx_bus、
    -- Air1103 模式 uart_id + audio_mode="new" + 16bit/单声道）
    local sp = audio_hw.params()
    local ok, err = audio_hw.setup()
    if not ok then return false, err end
    pcall(exaudio.mic_vol, ac.mic_vol or 70)
    h.inited = true
    -- setup 是全局一次性的（boot_ui 已收口）：日志只记本次申请的入参，
    -- 真实通路是否通要看录音的 MIC 就绪探测结果
    log.info("periph_audio", "音频就绪", h.id, sp.model, "uart:", tostring(sp.uart_id))
    -- Air1103：进页面即在后台预热 MIC 上行。预热完成后再点录音，
    -- 第一帧就是真实声音，录几秒就是几秒，不需要再补 2 秒静音时长。
    if audio_hw.is_air1103() then sys.taskInit(mic_warmup, warm_generation) end
    return true
end

-- 录音数据回调：C 层把编码后的音频帧写入 zbuff 后反调，随后 exaudio 会 del 该 zbuff
local function rec_data_cb(buff, len)
    local h = rec_owner
    if not h or h.closing or not h.rec_fp then return end
    if buff and len and len > 0 then
        local ok, data = pcall(buff.toStr, buff, 0, len)
        if ok and type(data) == "string" and #data > 0 then
            h.mic_got = true
            pcall(h.rec_fp.write, h.rec_fp, data)
        end
    end
end

-- 录音完成回调：time 到期触发（提前 stop 的场景由 record_stop 自己收尾）
local function rec_done_cb(event)
    if exaudio == nil or event ~= exaudio.RECORD_DONE then return end
    local h = rec_owner
    if not h or h.closing or h.state ~= "recording" then return end
    finalize_record(h)
end

--[[
@function finalize_record
@summary 录音收尾：关文件、算时长/大小、广播结果
@param h 实例 handle
]]
finalize_record = function(h)
    if mic_probe_t then
        sys.timerStop(mic_probe_t)
        mic_probe_t = nil
    end
    if h.rec_timer then
        sys.timerStop(h.rec_timer)
        h.rec_timer = nil
    end
    if h.rec_fp then
        local ok, result = pcall(h.rec_fp.close, h.rec_fp)
        assert(ok and result ~= false and result ~= nil, "record file close failed")
        h.rec_fp = nil
    end
    rec_owner = nil
    local sz = 0
    if h.rec_path and io.exists(h.rec_path) then
        sz = io.fileSize(h.rec_path) or 0
    end
    h.rec_bytes = sz
    if h.mic_fail then
        h.rec_ready = false
        if h.rec_write_error then
            publish_state(h, "error", "录音失败：PCM 文件写入错误 " .. h.rec_write_error)
        else
            publish_state(h, "error", "录音失败：未收到MIC数据，请检查麦克风、供电、UART和固件")
        end
    elseif sz > 0 and h.pcm_min == h.pcm_max then
        h.rec_ready = false
        publish_state(h, "error", string.format("录音失败：PCM 电平无变化 (%d)，请检查麦克风接线", h.pcm_min))
    elseif sz > 0 then
        h.rec_ready = true
        publish_state(h, "idle", string.format("录音完成 %d 秒 %d 字节，PCM %d..%d，可播放",
            h.rec_seconds or 0, sz, h.pcm_min, h.pcm_max))
    else
        h.rec_ready = false
        publish_state(h, "error", "录音失败：没有采到数据")
    end
end

--[[
@function mic_probe
@summary MIC 上行就绪探测：到点还没采到数据即判定麦克风/供电/UART/固件有问题，直接收尾报错
]]
local function mic_probe()
    mic_probe_t = nil
    local h = rec_owner
    if not h or h.mic_got then return end
    if h.state ~= "recording" then return end
    local ac = audio_cfg() or {}
    h.mic_fail = true
    log.error("periph_audio", "未收到MIC数据", h.id,
              "model:", tostring(ac.model), "uart:", tostring(audio_hw.params().uart_id))
    pcall(exaudio.record_stop)
    finalize_record(h)
end

--[[
@function record_start
@summary 开始录音（函数 path 手动落盘），到时长自动结束
@param h 实例 handle
@param seconds 录音时长（秒），缺省用 params.record_seconds，超过 max_record_time 按后者钳制
@return boolean, string|nil
]]
local function record_start(h, seconds)
    if not h or not h.inited then return false, "音频未初始化" end
    if h.state == "recording" then return false, "正在录音" end
    if h.state == "playing" then return false, "正在播放，请先停止" end

    local generation = warm_generation
    local ac = audio_cfg() or {}
    local fmt, ext = rec_format_of(ac)
    if fmt == nil then return false, "缺少 exaudio 扩展库" end

    -- 时长以入参优先，最后按硬件最长录音钳一刀，防止把 Air1103 喂过头
    local secs = tonumber(seconds) or h.params.record_seconds or 5
    local max_t = tonumber(ac.max_record_time) or 30
    if secs < 1 then secs = 1 end
    if secs > max_t then secs = max_t end

    local path = REC_PATH .. ext
    if io.exists(path) then pcall(os.remove, path) end
    local fp = io.open(path, "wb")
    if not fp then return false, "录音文件打开失败: " .. path end

    h.rec_path = path
    h.rec_fp = fp
    h.rec_seconds = secs
    h.mic_got = false
    h.mic_fail = false
    h.rec_write_error = nil
    h.pcm_min, h.pcm_max = 32767, -32768
    rec_owner = h

    -- Air1103：MIC 上行常驻，录音=文件打开即收帧，芯片不复位、不重启动上行。
    -- 时长由本地定时器按 os.time 差值控制，录 5 秒就是 5 秒，不补 2 秒静音。
    if audio_hw.is_air1103() and chip and mic_parser then
        mic_install()
        pcall(chip.on_audio_data, mic_on_pcm)
        pcall(chip.set_rx_enable, true)
        -- 上行可能已被上一次回放停掉（exaudio.finish → play_stream_stop → 02 01）。
        -- 此时必须先恢复，否则整段录音一个字节都采不到（就是"只能录一次"）。
        local mic_ready = true
        if mic_last_ts == 0 or os.time() - mic_last_ts > 2 then
            log.warn("periph_audio", "录音前 MIC 上行已停，复位恢复(≈1.4s)")
            mic_ready = mic_warmup(generation)
        end
        if generation ~= warm_generation or not h.inited then
            if h.rec_fp then pcall(h.rec_fp.close, h.rec_fp); h.rec_fp = nil end
            if rec_owner == h then rec_owner = nil end
            if h.rec_path then pcall(os.remove, h.rec_path); h.rec_path = nil end
            return false, "audio_test_closed"
        end
        if not mic_ready then
            if h.rec_fp then pcall(h.rec_fp.close, h.rec_fp); h.rec_fp = nil end
            if rec_owner == h then rec_owner = nil end
            if h.rec_path then pcall(os.remove, h.rec_path); h.rec_path = nil end
            h.rec_bytes, h.rec_ready = 0, false
            local reason = "录音失败：Air1103 MIC未就绪，没有收到上行 PCM 帧"
            publish_state(h, "error", reason)
            return false, reason
        end
        h.state = "recording"
        h.rec_end_ts = os.time() + secs
        if h.rec_timer then sys.timerStop(h.rec_timer); h.rec_timer = nil end
        h.rec_timer = sys.timerLoopStart(function()
            if h.state ~= "recording" then
                if h.rec_timer then sys.timerStop(h.rec_timer); h.rec_timer = nil end
                return
            end
            if os.time() >= h.rec_end_ts then
                sys.timerStop(h.rec_timer); h.rec_timer = nil
                finalize_record(h)
            end
        end, 200)
        publish_state(h, "recording", string.format("录音中 %d 秒...", secs))
        log.info("periph_audio", "开始录音(air1103 常驻上行)", h.id, "时长", secs, "格式 PCM_16000")
        return true
    end

    -- Air1103 每次录音都复位芯片，恢复 MIC 上行前落盘的是静音，时长补 AIR1103_UPSTREAM_DELAY_S
    local cmd_secs = secs
    if audio_hw.is_air1103() then cmd_secs = secs + AIR1103_UPSTREAM_DELAY_S end

    local ok, ret = audio_hw.record_start({
        format = fmt,
        time = cmd_secs,
        path = rec_data_cb,
        cbfnc = rec_done_cb,
    })
    if not ok or not ret then
        pcall(fp.close, fp)
        h.rec_fp = nil
        rec_owner = nil
        return false, "录音启动失败: " .. tostring(ret)
    end
    if mic_probe_t then
        sys.timerStop(mic_probe_t)
        mic_probe_t = nil
    end
    mic_probe_t = sys.timerStart(mic_probe, MIC_READY_TIMEOUT_MS)
    publish_state(h, "recording", string.format("录音中 %d 秒...", h.rec_seconds))
    log.info("periph_audio", "开始录音", h.id, "时长", h.rec_seconds, "格式", tostring(ac.record_format))
    return true
end

--[[
@function record_stop
@summary 提前结束录音（audio_v2 的 record_stop 后可能不再触发 RECORD_DONE，须主动收尾）
@param h 实例 handle
@return boolean, string|nil
]]
local function record_stop(h)
    if not h or h.state ~= "recording" then return false, "当前没有在录音" end
    if audio_hw.is_air1103() then
        -- 只关文件收尾；不调 exaudio.record_stop（它会发 02 01 把 MIC 上行硬停，
        -- 下次录音又得靠 02 05 复位重启，前 2 秒静音会复现）
        finalize_record(h)
        return true
    end
    pcall(exaudio.record_stop)
    -- 收尾自身幂等（rec_fp 关一次即置 nil），新旧框架都走这里
    finalize_record(h)
    return true
end

-- 流式回放协程：边读文件边喂 Air1103，喂完 exaudio.finish() 排空触发 PLAY_DONE
-- play_gen 是每次回放的代号：停止后立刻重开时，上一个协程靠它认出自己已过期
local function playback_tx_error()
    if chip and type(chip.get_tx_error) == "function" then
        local ok, err = pcall(chip.get_tx_error)
        if ok then return err end
    end
end

local function fail_stream_playback(h, gen, reason)
    if play_owner ~= h or h.play_gen ~= gen then return end
    h.play_failed = tostring(reason or "播放数据发送失败")
    if h.play_fp then pcall(h.play_fp.close, h.play_fp); h.play_fp = nil end
    pcall(exaudio.play_stop, {type = 2})
    if play_owner == h then
        play_owner = nil
        h.stop_req = false
        publish_state(h, "error", "播放失败：" .. h.play_failed)
        sys.taskInit(mic_warmup, warm_generation)
    end
end

local function play_stream_task(h, gen)
    if play_owner ~= h or h.play_gen ~= gen or h.stop_req then return end
    local file = io.open(h.rec_path, "rb")
    if not file then
        play_owner = nil
        publish_state(h, "error", "回放文件打开失败")
        return
    end
    h.play_fp = file
    local has_pending = chip and type(chip.get_pending) == "function"
    local bytes_queued = 0
    while h.play_gen == gen and not h.stop_req do
        local d, read_error = file:read(PLAY_CHUNK)
        if not d then
            if read_error then
                if h.play_fp == file then file:close(); h.play_fp = nil end
                fail_stream_playback(h, gen, "录音文件读取失败：" .. tostring(read_error))
                return
            end
            break
        end
        if #d == 0 then break end
        -- 最后一批不足 PLAY_CHUNK 补静音，保证 320B 帧对齐
        if #d < PLAY_CHUNK then
            d = d .. string.rep("\0", PLAY_CHUNK - #d)
        end
        --[[ 照参考工程 feed_pcm 的节奏：
        按 640B(2 帧) 小块喂，写之前看芯片还没发完的字节数(get_pending)，
        超过 1920B(6 帧) 就等 10ms。原来的写法是一次塞 3200B + 固定 sleep 100ms，
        全靠估算；芯片消费稍慢就堆积、丢帧，听起来就是卡顿。]]
        for pos = 1, #d, 640 do
            if has_pending then
                while h.play_gen == gen and not h.stop_req and chip.get_pending() > 1920 do
                    sys.wait(10)
                    local tx_error = playback_tx_error()
                    if tx_error then
                        if h.play_fp == file then file:close(); h.play_fp = nil end
                        fail_stream_playback(h, gen, tx_error)
                        return
                    end
                end
            end
            if h.play_gen ~= gen or h.stop_req then break end
            local called, accepted, write_error = pcall(exaudio.play_stream_write, d:sub(pos, pos + 639))
            if not called or accepted == false or accepted == nil then
                if h.play_fp == file then file:close(); h.play_fp = nil end
                fail_stream_playback(h, gen, called and write_error or accepted)
                return
            end
            bytes_queued = bytes_queued + math.min(640, #d - pos + 1)
            local tx_error = playback_tx_error()
            if tx_error then
                if h.play_fp == file then file:close(); h.play_fp = nil end
                fail_stream_playback(h, gen, tx_error)
                return
            end
        end
        -- 无 get_pending 时退回按速率估算的节奏
        if not has_pending then
            sys.wait(math.max(20, math.floor(#d / PLAY_BYTE_PER_MS)))
            local tx_error = playback_tx_error()
            if tx_error then
                if h.play_fp == file then file:close(); h.play_fp = nil end
                fail_stream_playback(h, gen, tx_error)
                return
            end
        end
    end
    if h.play_fp == file then file:close(); h.play_fp = nil end
    if h.play_gen == gen and not h.stop_req then
        local called, finished, finish_error = pcall(exaudio.finish)
        if not called or finished == false or finished == nil then
            fail_stream_playback(h, gen, called and finish_error or finished)
            return
        end
        log.info("periph_audio", "Air1103 PCM 回放数据已送入队列", h.id, bytes_queued, "bytes")
    end
end

-- 流式/文件回放完成回调
local function play_done_cb(event)
    if exaudio == nil or event ~= exaudio.PLAY_DONE then return end
    local h = play_owner
    if not h or h.closing then return end
    local tx_error = playback_tx_error()
    local failure = h.play_failed or tx_error
    play_owner = nil
    h.stop_req = false
    h.play_failed = nil
    if failure then
        publish_state(h, "error", "播放失败：" .. tostring(failure))
    else
        publish_state(h, "idle", "播放完成")
    end
    -- 播完 exaudio 会发 02 01 停 MIC 上行；立刻异步恢复，保证下一次录音还能采到声
    if audio_hw.is_air1103() then sys.taskInit(mic_warmup, warm_generation) end
end
--[[
@function play_start
@summary 回放最近一次录音：PCM 走流式，amr/wav/mp3 走文件播放
@param h 实例 handle
@return boolean, string|nil
]]
local function play_start(h)
    if audio_hw.busy() then return false, "audio_busy" end
    if not h or not h.inited then return false, "音频未初始化" end
    if h.state == "recording" then return false, "正在录音，请先停止" end
    if h.state == "playing" then return false, "正在播放" end
    if not h.rec_path or not h.rec_ready then return false, "还没有可用的录音" end

    local ac = audio_cfg() or {}
    local _, _, is_pcm = rec_format_of(ac)

    h.stop_req = false
    h.play_failed = nil
    h.play_gen = (h.play_gen or 0) + 1
    play_owner = h
    local gen = h.play_gen
    local function done(event)
        if play_owner == h and h.play_gen == gen then play_done_cb(event) end
    end
    local ok, ret
    if is_pcm then
        ok, ret = audio_hw.play_start({
            type = 2,
            cbfnc = done,
            priority = 1,
            sampling_rate = 16000,
            sampling_depth = 16,
            signed_or_unsigned = true,
        })
        if ok and ret then
            sys.taskInit(play_stream_task, h, gen)
        end
    else
        ok, ret = audio_hw.play_start({
            type = 0,
            content = h.rec_path,
            cbfnc = done,
        })
    end
    if not ok or not ret then
        play_owner = nil
        return false, "播放启动失败: " .. tostring(ret)
    end
    publish_state(h, "playing", "播放中...")
    log.info("periph_audio", "开始回放", h.id, h.rec_path, is_pcm and "流式PCM" or "文件")
    return true
end

--[[
@function play_stop
@summary 停止回放
@param h 实例 handle
@return boolean, string|nil
]]
local function play_stop(h)
    if not h or h.state ~= "playing" then return false, "当前没有在播放" end
    -- stop_req 置起后不再归位：正在跑的喂数协程靠它退出，归位只在 play_start / 播完
    h.stop_req = true
    h.play_gen = h.play_gen + 1
    play_owner = nil
    if h.play_fp then pcall(h.play_fp.close, h.play_fp); h.play_fp = nil end
    pcall(exaudio.play_stop, { type = 2 })
    pcall(exaudio.play_stop, { type = 0 })
    play_owner = nil
    publish_state(h, "idle", "已停止播放")
    -- 停播会让 exaudio 发 02 01 停掉 MIC 上行，这里立刻异步恢复，下次录音零等待
    if audio_hw.is_air1103() then sys.taskInit(mic_warmup, warm_generation) end
    return true
end

--[[
@function audio_teardown
@summary 关闭实例：停掉录音/回放，只清状态不下电（Air1103 供电脚常供电）
@param h 实例 handle
@return boolean
]]
audio_teardown = function(h)
    if not h then return false end
    warm_generation = warm_generation + 1
    h.inited = false
    h.stop_req = true
    h.play_gen = h.play_gen + 1
    local was_playing = play_owner == h
    if was_playing then play_owner = nil end
    if h.play_fp then
        assert(h.play_fp:close(), "playback file close failed")
        h.play_fp = nil
    end
    if rec_owner == h or h.rec_fp or h.rec_timer then
        if not audio_hw.is_air1103() then exaudio.record_stop() end
        finalize_record(h)
    end
    if was_playing then exaudio.play_stop({type=0}) end
    local waited = 0
    while mic_warming do
        if waited >= 6500 then error("factory MIC worker did not stop") end
        sys.wait(20); waited = waited + 20
    end
    mic_restore()
    if mic_parser then mic_parser.reset() end
    mic_last_ts = 0
    assert(audio_hw.shutdown())
    publish_state(h, "idle", "closed")
    log.info("factory_handoff", "AUDIO_TEST_CLOSED", h.id)
    sys.publish("AUDIO_EXIT_RESULT", h.id, true, "closed")
    return true
end

--[[
@function audio_status
@summary 读取状态
@param h 实例 handle
@return table { enabled=bool, info=string }
]]
local function audio_status(h)
    if not h then return { enabled = false, info = "invalid" } end
    local ac = audio_cfg()
    if not ac then return { enabled = false, info = "未配置 hw.audio" } end
    if not h.inited then
        return { enabled = false, info = string.format("%s | %s 未初始化", h.name or "?", tostring(ac.model or "?")) }
    end
    local info = h.info
    if not info or info == "" then
        info = string.format("%s | %s | 录音格式 %s", h.name or "?",
                             tostring(ac.model or "?"), tostring(ac.record_format or "AMR_NB"))
        if h.rec_ready then
            info = info .. string.format(" | 已录 %d 字节", h.rec_bytes or 0)
        end
    end
    return { enabled = true, info = info }
end

-- 创建 handle 并挂载方法
local function make_handle(params)
    local h = {
        id = params.id,
        name = params.name or params.id,
        params = params,
        state = "idle",
        info = "",
        inited = false,
        rec_path = nil,
        rec_fp = nil,
        rec_bytes = 0,
        rec_ready = false,
        mic_got = false,
        mic_fail = false,
        rec_seconds = params.record_seconds or 5,
        stop_req = false,
        play_gen = 0,
    }
    h.quiesce = function(self)
        self.closing = true
        self.stop_req = true
        self.play_gen = self.play_gen + 1
        warm_generation = warm_generation + 1
        if self.rec_timer then sys.timerStop(self.rec_timer); self.rec_timer = nil end
        if mic_probe_t then sys.timerStop(mic_probe_t); mic_probe_t = nil end
    end
    h.start        = audio_hw.guard(audio_setup)
    h.stop         = audio_hw.guard(audio_teardown)
    h.record_start = audio_hw.guard(record_start)
    h.record_stop  = audio_hw.guard(record_stop)
    h.play_start   = audio_hw.guard(play_start)
    h.play_stop    = audio_hw.guard(play_stop)
    h.status       = audio_status
    return h
end

--[[
登记音频实例（不初始化音频）
@param table params  config.peripherals 条目
@return table|false  handle 或 false, 错误串
]]
function M.init(params)
    if type(params) ~= "table" then return false, "params must be table" end
    if not params.id then return false, "missing id" end
    if instances[params.id] then return false, "duplicated id: " .. tostring(params.id) end
    if not audio_cfg() then return false, "未配置 hw.audio" end
    local h = make_handle(params)
    instances[params.id] = h
    log.info("periph_audio", "音频已登记", params.id)
    return h
end

--[[
列出已登记实例
@return table  { {id=, name=, handle=}, ... }
]]
function M.list()
    local out = {}
    for id, h in pairs(instances) do
        out[#out + 1] = { id = id, name = h.name, handle = h }
    end
    return out
end

--[[
取单个实例 handle
@param string id  实例 id
@return table|nil  handle
]]
function M.get(id)
    return instances[id]
end

-- 关闭全部实例并清空注册表
function M.reset_all()
    if audio_hw.busy() then return false, "audio_busy" end
    for id, h in pairs(instances) do
        pcall(h.stop, h)
        instances[id] = nil
    end
    rec_owner = nil
    play_owner = nil
    return true
end

audio_hw.register_busy_probe("periph_audio", function()
    if mic_warming then return true end
    for _, h in pairs(instances) do
        if h.state == "recording" or h.state == "playing" then return true end
    end
    return false
end)
return M
