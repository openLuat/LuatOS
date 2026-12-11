--[[
    @module  air1103
    @summary 合宙 Air1103 语音芯片 PCM+PCM 串口协议驱动（exaudio 内部驱动）
    @remark 内部模块：仅供 exaudio 扩展库调用，业务代码请勿直接 require；使用 Air1103 请走 exaudio.setup({model="air1103"})。
    @version 1.6
    @date    2026.12.11
    @author  拓毅恒
    @usage
        local air1103 = require "air1103"

        -- 1) 初始化: UART1, 波特率 2M
        air1103.init(1, 2000000)

        -- 2) 注册回调
        air1103.on_audio_data(function(data)
            -- data: 每帧 512B PCM(16ms / 16kHz / 16bit / 单声道), 来自 Air1103 MIC 上行
        end)
        air1103.on_identify(function(text)
            -- text: 离线识别结果 UTF-8 文本(如 "打开灯光")
        end)

        -- 3) 下行播放(接 AI 大模型/通话下行音频)
        air1103.play_stream_start(20)     -- 启动流式播放, 音量 20(0~31)
        air1103.play_stream_write(pcm)    -- 喂入 PCM(任意长度, 内部按 320B/帧切分)
        air1103.play_stream_stop()        -- 停止播放

    合宙 Air1103 简介:
        Air1103 是合宙面向语音交互场景的外置语音芯片，通过 UART 与模组连接(默认 2M 波特率)，
        单芯片集成 MIC 采集与喇叭播放，支持 16kHz/16bit/单声道 PCM 双向流式传输，
        并提供离线语音识别能力，适合 SIP/VoLTE 通话、AI 语音对话等场景。

        相比传统音频编解码芯片(如 ES8311)，Air1103 的核心优势是【内置 AEC 回声消除】:
        - 芯片内部完成回声消除，在喇叭外放的同时采集 MIC，
          能有效抑制扬声器回声，避免对端听到自己的声音或产生啸叫；
        - 模组侧不需要额外跑 AEC 算法，也无需做复杂的音频调优；
        - 天然适配全双工语音场景(SIP 通话、VoLTE 通话、AI 打断/插话)，
          而 ES8311 这类纯编解码方案必须依赖模组侧软件 AEC 才能达到类似效果。

    帧结构: 55 AA + 长度(2B, 高字节在前/大端) + 命令(2B) + 数据(NB) + 和校验(1B)
    和校验: 包头 + 长度 + 命令 + 数据 逐字节累加, 取低 8 位
    命令/帧格式一览:
        20 80  Air1103→合宙模组  上行 MIC 录音   PCM 512B/帧 (16ms, 16kHz, 16bit, 单声道)
        01 80  Air1103→合宙模组  离线识别结果    N 字节 UTF-8 文本
        20 81  合宙模组→Air1103  下行播放 PCM   320B/帧 (10ms, 16kHz, 16bit, 单声道)
        02 01  合宙模组→Air1103  停止上行音频    (无数据)
        02 03  合宙模组→Air1103  设置播放音量    1 字节, 0~31
        02 05  合宙模组→Air1103  程序复位        1 字节, 00=程序复位(复位后自动恢复 MIC 上行)

    下行传输要求(强制约束):
        - 下行播放数据必须通过 命令 20 81 下发, 每帧固定 320 字节,
          即 10ms @ 16kHz / 16bit / 单声道(320B = 16kHz × 10ms × 2Byte)。
        - 必须保持 10ms/帧 连续发送, 不可长时间中断:
          数据流一断, Air1103 内部 DAC 缓冲被掏空 → 瞬态爆音 / 杂音。
        - 本库内部以 10ms 时间戳(每拍取 320B 切帧)保证该节奏;
          队列空时自动补发"静音帧"(320B 全0 + 20 81)保活, 调用方只要用
          play_stream_write 持续喂数据即可, 不必自己卡 10ms 计时。
        - 若使用 play_direct 直发, 调用方须自行保证每 10ms 发送一帧 320B(否则爆音/丢帧)。
        - 注意上行 MIC(20 80)是 Air1103→合宙模组, 每帧 512B / 16ms, 与下行帧率不同, 不要混用。
]]

local air1103 = {}
local perf = require "audio_perf"

-- ==================== 配置 ====================
local UART_ID        = 1        -- 默认串口
local BAUD           = 2000000  -- 默认波特率
local FRAME_DOWN     = 320      -- 下行 PCM 帧字节数(10ms / 16kHz / 16bit / 单声道)
local STREAM_SILENT  = true     -- 队列空时发送静音帧保活(防爆音)
local STREAM_BURST   = 5        -- 单拍(10ms)最多连发帧数, 防 Air1103 接收缓存溢出丢帧
local TX_INTERVAL_US = 10000    -- 下行发送帧间隔(微秒) = 320B / 10ms
local STREAM_RAW_MAX = FRAME_DOWN * 200   -- 流式积压上限≈2s, 超出丢弃最旧帧防内存暴涨
local STREAM_BUFF_LEN = STREAM_RAW_MAX + FRAME_DOWN * 100  -- zbuff 容量

-- ==================== 命令常量(对应 PCM+PCM 串口协议) ====================
local CMD_UP_AUDIO    = string.char(0x20, 0x80)  -- Air1103→合宙模组 录音 PCM(上行)
local CMD_UP_IDENTIFY = string.char(0x01, 0x80)  -- Air1103→合宙模组 离线识别结果
local CMD_DOWN_AUDIO  = string.char(0x20, 0x81)  -- 合宙模组→Air1103 下行播放 PCM
local CMD_DOWN_STOP   = string.char(0x02, 0x01)  -- 合宙模组→Air1103 停止上行音频
local CMD_DOWN_VOL    = string.char(0x02, 0x03)  -- 合宙模组→Air1103 设置播放音量
local CMD_RESET       = string.char(0x02, 0x05)  -- 合宙模组→Air1103 程序复位(00=复位)

-- ==================== 状态 ====================
local is_inited     = false    -- 是否已初始化
local rxstr         = ""       -- 接收缓冲(跨 uart 回调累积, 用于帧解析)
local rx_enabled    = true     -- 是否解析接收数据
local cb_identify   = nil      -- function(text)   识别结果回调
local rx_drain_timer = nil     -- 合并积压接收事件，分批排空 UART
local rx_read_bytes, rx_discard_bytes = 0, 0
local cb_audio_data = nil      -- function(data)   上行 PCM 数据(512B/帧)回调

-- 下行流式播放缓冲(zbuff 增量写入)
local stream_running = false
local stream_timer   = nil
local stream_buff   = nil      -- 防止大缓冲拷贝
local stream_wr     = 0        -- 已写入字节
local stream_rd     = 0        -- 已读取字节
local silent_frame  = nil      -- 预打包静音保活帧(320B 全0 + 20 81 + 校验)
local notify_token  = 0        -- 提示音播放归属令牌, 防止旧监视定时器误触发
local report_tx_error = false -- TTS 专用: 检查 UART 完整提交结果
local tx_error = nil

-- ==================== 工具函数 ====================
-- 微秒级时间戳(mcu.ticks2, 64bit 计数不溢出), 用于下行 10ms 节拍基准
local function us_now()
    local h, l = mcu.ticks2(0)
    return h * 1000000 + l
end

-- 构造协议帧
-- @param cmd     命令(2B, 见上方命令常量)
-- @param payload 数据(可为 nil)
-- @return string 完整帧: 包头(55 AA) + 长度(2B 大端) + 命令(2B) + 数据 + 校验(1B)
-- @remark 和校验 = 包头+长度+命令+数据 逐字节累加取低 8 位
--
-- 【性能】下行 320B/帧、10ms 一帧 = 100 帧/秒。原实现每帧都
--   local tbl = { body:byte(1, -1) }   -- 324 元素的临时表，约 5KB/帧
-- 等于每秒产生 500KB 垃圾对象，GC 一到就停一下 —— 通话音"卡顿/爆音"的直接来源，
-- 工厂固件应用多、存活对象基数大，同样的 GC 停顿会被放大得比精简工程明显得多。
-- 现在帧头按 (命令,长度) 缓存，校验改成 4 字节一组批量取值累加，全程不建大表。

-- 帧头缓存: cmd -> { [len] = "55 AA len_hi len_lo cmd" }
local head_cache = {}
local function frame_head(cmd, ln)
    local by_len = head_cache[cmd]
    if not by_len then
        by_len = {}
        head_cache[cmd] = by_len
    end
    local h = by_len[ln]
    if not h then
        h = string.char(0x55, 0xAA, ln // 256, ln % 256) .. cmd
        by_len[ln] = h
    end
    return h
end

-- 逐字节累加(取低 8 位)。分块取 byte 避免逐字节函数调用，也不产生临时表
local function frame_sum(head, payload)
    local sum = 0
    local i, n = 1, #head
    while i <= n do
        local b1, b2, b3, b4 = head:byte(i, i + 3)
        sum = sum + b1 + (b2 or 0) + (b3 or 0) + (b4 or 0)
        i = i + 4
    end
    i, n = 1, #payload
    while i <= n do
        local b1, b2, b3, b4 = payload:byte(i, i + 3)
        sum = sum + b1 + (b2 or 0) + (b3 or 0) + (b4 or 0)
        i = i + 4
    end
    return sum % 256
end

local function pack(cmd, payload)
    local p = payload or ""
    local head = frame_head(cmd, #p)
    return head .. p .. string.char(frame_sum(head, p))
end

-- ==================== 串口接收回调 ====================
-- UART receive 事件: 读出数据 → 喂给帧解析器
local drain_uart
-- 每次最多处理 4KB，保证噪声/积压时仍能让出给 AirLink 和其他任务。
-- 关闭解析不等于停止 UART 接收，必须同样排空，不能只读 1024B 就返回。
drain_uart = function()
    rx_drain_timer = nil
    if not is_inited then return end
    for _ = 1, 4 do
        local data = uart.read(UART_ID, 1024)
        if not data or #data == 0 then return end
        rx_read_bytes = rx_read_bytes + #data
        if rx_enabled then air1103.feed(data)
        else rx_discard_bytes = rx_discard_bytes + #data end
        if #data < 1024 then return end
    end
    -- 仅保留一个后续排空任务；不为每个 receive 事件新增定时器。
    rx_drain_timer = sys.timerStart(drain_uart, 5)
end
local function on_uart_receive()
    if not rx_drain_timer then drain_uart() end
end

function air1103.rx_stats()
    return {read_bytes=rx_read_bytes,discard_bytes=rx_discard_bytes,enabled=rx_enabled,
        draining=rx_drain_timer~=nil}
end

-- ==================== 初始化 ====================
-- 初始化串口并注册接收回调
-- @param id   串口 ID, 默认 1
-- @param baud 波特率, 默认 2000000(固定 2M)
-- @return boolean true=成功 false=失败
function air1103.init(id, baud)
    if is_inited then return true end
    UART_ID = id or 1
    BAUD = baud or 2000000
    local ok = uart.setup(UART_ID, BAUD, 8, 1, uart.NONE, uart.LSB, 10240)
    if not ok then
        log.error("air1103", "串口初始化失败", UART_ID, BAUD)
        return false
    end
    uart.on(UART_ID, "receive", on_uart_receive)
    is_inited = true
    log.info("air1103", "初始化完成", UART_ID, BAUD)
    return true
end

-- Recovery must rebind even when init's idempotent flag is already set.
function air1103.rebind_rx()
    if not is_inited then return false end
    if rx_drain_timer then sys.timerStop(rx_drain_timer);rx_drain_timer=nil end
    rxstr = ""
    uart.on(UART_ID, "receive", on_uart_receive)
    return true
end

-- 取消初始化: 停止流式播放并关闭串口, 释放底层驱动与回调。
-- 换串口用法: 先 air1103.uninit() 再 air1103.init(新id, 2000000);
-- 注意：不 uninit 直接使用 air1103.init 换 id 不会生效。
-- @return boolean
function air1103.uninit()
    if rx_drain_timer then sys.timerStop(rx_drain_timer);rx_drain_timer=nil end
    -- 1) 若流式播放仍在运行先停止(此时串口仍开着, 内部 stop_audio 的 02 01 停止命令可送达 Air1103)
    if stream_running or stream_timer then
        air1103.play_stream_stop()
    end
    -- 2) 解绑 receive 回调并关闭串口(顺序不可反: uart.close 后该 uart 在 dispatch 层已不存在,
    --    uart.on 会因 luat_uart_dispatch_exist 检查失败而报 "no such uart id")
    if is_inited then
        uart.on(UART_ID, "receive", nil)
        uart.close(UART_ID)
        is_inited = false
    end
    -- 3) 清回调/接收缓冲/播放缓冲, 防止换串口重 init 后残留脏数据
    cb_identify = nil
    cb_audio_data = nil
    rx_enabled = true
    rxstr = ""
    stream_buff = nil
    stream_wr = 0
    stream_rd = 0
    log.info("air1103", "已取消初始化")
    return true
end

-- ==================== 事件回调注册 ====================
-- 注册离线识别结果回调
-- @param cb function(text), text 为 Air1103 发来的识别文本(UTF-8)
function air1103.on_identify(cb)
    cb_identify = cb
end

-- 注册上行 MIC 数据回调
-- @param cb function(data), data 为每帧 512B PCM(16ms / 16kHz / 16bit / 单声道)
function air1103.on_audio_data(cb)
    cb_audio_data = cb
end

-- 开关接收数据解析(非通话时关闭)
-- @param flag true=解析 false=丢弃
function air1103.set_rx_enable(flag)
    rx_enabled = flag
    if not flag then
        rxstr = ""
    end
end

-- ==================== 帧解析 ====================
-- 喂入串口接收数据
-- @param data string 从 UART 读出的原始字节
-- @remark 按 55 AA 帧头切分; 长度大端; 校验失败则丢弃整缓冲
function air1103.feed(data)
    if not data or #data == 0 then return end
    rxstr = rxstr .. data
    while #rxstr >= 6 do
        local pos = rxstr:find("\x55\xAA", 1, true)
        if not pos then
            rxstr = ""
            break
        end
        if pos > 1 then rxstr = rxstr:sub(pos) end
        -- 长度(2B, 大端): byte3=高字节, byte4=低字节
        local ln = rxstr:byte(3) * 256 + rxstr:byte(4)
        local total = 6 + ln + 1   -- 头(2)+长(2)+命(2)+数据(ln)+校验(1)
        if #rxstr < total then break end
        local frame = rxstr:sub(1, total)
        rxstr = rxstr:sub(total + 1)
        -- 和校验: 前面所有字节累加取低 8 位
        local sum = 0
        local tbl = { frame:byte(1, total - 1) }
        for i = 1, #tbl do sum = sum + tbl[i] end
        if (sum % 256) ~= frame:byte(total) then
            rxstr = ""
            break
        end
        local cmd = frame:sub(5, 6)
        local payload = frame:sub(7, 6 + ln)
        if cmd == CMD_UP_IDENTIFY then
            if cb_identify then cb_identify(payload) end
        elseif cmd == CMD_UP_AUDIO then
            if cb_audio_data then cb_audio_data(payload) end
        end
    end
end

-- ==================== 控制指令 ====================
-- 停止 Air1103 发送上行音频(命令 02 01, 无数据)
-- @return boolean
function air1103.stop_audio()
    if not is_inited then return false end
    uart.write(UART_ID, pack(CMD_DOWN_STOP, nil))
    return true
end

-- 程序复位 Air1103(命令 02 05, 数据 00=程序复位)
-- @remark 协议无"开始上行"指令; 复位后 Air1103 重新初始化会自动开始发送 MIC 上行
-- @return boolean
function air1103.reset()
    if not is_inited then return false end
    uart.write(UART_ID, pack(CMD_RESET, string.char(0x00)))
    log.info("air1103", "发送程序复位 02 05 00, 等待重新初始化后自动恢复上行")
    return true
end

-- 设置播放音量(命令 02 03, 数据 0~31)
-- @param vol 音量值 0~31
-- @return boolean
function air1103.set_volume(vol)
    if not is_inited then return false end
    vol = math.max(0, math.min(31, vol or 20))
    uart.write(UART_ID, pack(CMD_DOWN_VOL, string.char(vol)))
    return true
end

-- ==================== 流式播放(下行) ====================
-- 启动流式播放发送任务(接 AI 大模型 / 通话下行音频)
-- @param vol 音量(0~31), 可省; 非 nil 时先设置音量
-- @param options 可选, {report_tx_error=true} 时记录失败/短写并停止发送
-- @return boolean
-- @remark 传输要求: 以 10ms/帧 从缓冲取 320B 切帧(命令 20 81)发送;
--         队列空时自动补发静音帧(全0)保活, 保证数据流连续不断;
--         每次唤醒最多连发 STREAM_BURST 帧, 防 Air1103 接收缓存(约2KB)溢出丢帧。
function air1103.play_stream_start(vol, options)
    if not is_inited then return false, "not_initialized" end
    report_tx_error = options and options.report_tx_error == true or false
    tx_error = nil
    if vol then air1103.set_volume(vol) end
    if not stream_buff then
        stream_buff = zbuff.create(STREAM_BUFF_LEN, 0, zbuff.HEAP_AUTO)
    end
    if not stream_buff then return false, "no_memory" end
    stream_buff:clear(0)   -- 内存清零
    stream_buff:used(0)    -- used 归零(否则 del/avail 判断错位)
    stream_wr = 0
    stream_rd = 0
    stream_running = true
    if not silent_frame then
        -- 预打包一帧静音(320B 全0 + 20 81 命令头 + 校验)
        silent_frame = pack(CMD_DOWN_AUDIO, string.rep(string.char(0), FRAME_DOWN))
    end
    -- 流式发送节拍: 以绝对时间戳 next_tx 为 10ms 基准
    local STREAM_TICK_MS  = 10            -- 定时器节拍(ms)
    local MAX_BURST       = STREAM_BURST  -- 单拍最多连发帧数(追赶上限)
    local CLEANUP_THRESHOLD = FRAME_DOWN * 10  -- 每读出 10 帧即压缩, 限制写偏移防 zbuff 越界
    local next_tx = us_now()              -- 下次发送绝对时间戳(us), 启动即置当前→首拍即发
    local function stream_play_tick()
        if not stream_running then
            if stream_timer then sys.timerStop(stream_timer); stream_timer = nil end  -- 任务结束自动停定时器, 防空转
            return
        end
        if not stream_buff then
            if stream_timer then sys.timerStop(stream_timer); stream_timer = nil end
            return
        end
        local now = us_now()
        perf.down_tick(now, stream_wr-stream_rd)
        local burst = 0
        while stream_running and burst < MAX_BURST and now >= next_tx do
            local avail = stream_wr - stream_rd
            if avail >= FRAME_DOWN then
                -- 逐帧切+打包(每帧≈3ms)
                local body = stream_buff:toStr(stream_rd, FRAME_DOWN)
                local f = pack(CMD_DOWN_AUDIO, body)
                local write_started = perf.begin("uart_tx")
                local wr = uart.write(UART_ID, f)
                perf.down_submit(false, wr, #f)
                perf.finish("uart_tx", write_started)
                if report_tx_error and wr ~= #f then
                    tx_error = "uart_write_failed"
                    stream_running = false
                    if stream_timer then sys.timerStop(stream_timer); stream_timer = nil end
                    return
                end
                if wr and wr > 0 then
                    stream_rd = stream_rd + FRAME_DOWN
                    -- 逐帧压缩: 读游标超阈值即回收已读部分, 限制写偏移≤容量, 杜绝 zbuff 越界
                    if stream_rd >= CLEANUP_THRESHOLD then
                        stream_buff:del(0, stream_rd)
                        stream_wr = stream_wr - stream_rd
                        stream_rd = 0
                    end
                end
            else
                -- 队列空: 发静音帧保活(数据流永不断→Air1103 DAC 连续输出→消除爆音)
                if STREAM_SILENT then
                    perf.count("underflow")
                    local write_started = perf.begin("uart_tx")
                    local wr = uart.write(UART_ID, silent_frame)
                    perf.down_submit(true, wr, #silent_frame)
                    perf.finish("uart_tx", write_started)
                    if report_tx_error and wr ~= #silent_frame then
                        tx_error = "uart_write_failed"
                        stream_running = false
                        if stream_timer then sys.timerStop(stream_timer); stream_timer = nil end
                        return
                    end
                end
            end
            next_tx = next_tx + TX_INTERVAL_US  -- 基准前进 10ms/帧(落后则下轮继续补发)
            burst = burst + 1
            now = us_now()
        end
        perf.down_end(now, burst>=MAX_BURST and now>=next_tx, stream_wr-stream_rd)
    end
    -- 启动循环定时器: 每 STREAM_TICK_MS 触发一拍(替代 sys.wait 轮询)
    stream_timer = sys.timerLoopStart(stream_play_tick, STREAM_TICK_MS)
    return true
end

-- 流式喂入 PCM 数据(追加原始字节, 不在本函数切帧/打包)
-- @param data PCM 数据块(任意长度, 内部按 320B/帧 对齐切分后逐帧 10ms 发送;
--             数据须为 16kHz / 16bit / 单声道, 与下行帧格式一致)
-- @remark 积压超 STREAM_RAW_MAX 时丢弃最旧整帧(对齐 320B, 保序), 防内存无限增长
function air1103.play_stream_write(data)
    if not stream_running then return end
    if not stream_buff then return end
    if not data or #data == 0 then return end
    -- 积压限流: 用"未读原始字节"判断, 超过阈值丢最旧整帧(对齐 320B, 保序)
    local avail = stream_wr - stream_rd
    if avail + #data > STREAM_RAW_MAX then
        local drop = (avail + #data) - STREAM_RAW_MAX
        drop = drop - (drop % FRAME_DOWN)
        stream_rd = stream_rd + drop
    end
    -- 防御性兜底: 写前若逼近容量上限, 先物理回收已读部分, 仍放不下则丢最旧整帧, 绝不允许越界
    if stream_wr + #data > STREAM_BUFF_LEN - FRAME_DOWN * 10 then
        if stream_rd > 0 then
            stream_buff:del(0, stream_rd)
            stream_wr = stream_wr - stream_rd
            stream_rd = 0
        end
        while stream_wr + #data > STREAM_BUFF_LEN - FRAME_DOWN * 10 do
            local d = FRAME_DOWN
            stream_buff:del(0, d)
            stream_wr = stream_wr - d
        end
    end
    -- zbuff 增量写入(O(1) memcpy), 写前 seek 到 stream_wr, 写后手动同步 used
    stream_buff:seek(stream_wr)
    stream_buff:write(data)
    stream_wr = stream_wr + #data
    stream_buff:used(stream_wr)
    perf.down_queue(stream_wr-stream_rd)
end

-- 立即结束流式播放并丢弃待发数据
-- @param keep_rx 可选, true 时不发送停 MIC 命令, 保留原接收开关状态
function air1103.play_stream_stop(keep_rx)
    stream_running = false
    notify_token = notify_token + 1   -- 作废任何进行中的提示音监视定时器
    if stream_timer then sys.timerStop(stream_timer); stream_timer = nil end  -- 停循环定时器, 防空转
    if not keep_rx then
        air1103.stop_audio()   -- 默认沿用 02 01 停上行惯例, 由调用方按需恢复
    end
    -- 清空残留原始缓冲+游标, 防内存残留到下一次通话
    if stream_buff then
        stream_buff:clear(0)
        stream_buff:used(0)
    end
    stream_wr = 0
    stream_rd = 0
end

-- 查询流式缓冲中尚未发送到 Air1103 的字节数(供上层"播完后再停"的排空判定)
function air1103.get_pending()
    if not stream_running then return 0 end
    return stream_wr - stream_rd
end

-- 查询流式播放是否仍在运行
function air1103.is_running()
    return stream_running
end

-- UART 提交失败/短写, 不代表芯片播放 ACK; 每次启动流时清空
function air1103.get_tx_error()
    return tx_error
end

-- MP3/WAV 文件解码后的 PCM 文件播放入口，供 exaudio.play_start(type=0) 使用。
-- 优先使用 F101 原生 Air1103 输出队列，旧 SOC 则按 10 ms 一帧回退到 Lua UART。
local function feed_native_file(tx, read_pcm, stop_reason)
    local tail = ""
    local max_read = 0
    repeat
        local stopped = stop_reason()
        if stopped then return stopped end

        local read_started = us_now()
        local chunk, eof = read_pcm()
        max_read = math.max(max_read, us_now() - read_started)
        if not chunk then
            log.warn("air1103.file", "PCM 文件读取失败", tostring(eof))
            return eof or "read_failed"
        end

        local data = tail .. chunk
        if eof then data = data .. string.rep("\0", (-#data) % FRAME_DOWN) end
        local whole = #data - (#data % FRAME_DOWN)
        tail = data:sub(whole + 1)

        local pos = 0
        while pos < whole do
            stopped = stop_reason()
            if stopped then return stopped end
            local count, err = tx:write(data, pos)
            if not count then
                log.error("air1103.file", "原生输出队列写入失败", tostring(err),
                    "offset", pos, "bytes", whole)
                return err or "output_failed"
            end
            pos = pos + count
            if pos < whole then sys.wait(10) end
        end
    until eof

    tx:finish()
    while true do
        local stopped = stop_reason()
        if stopped then return stopped end
        local done, err, frames, max_gap, late, underruns = tx:status()
        if done then
            log.info("air1103.file", "native", "frames", frames, "max_gap_us", max_gap,
                "gaps_gt_15ms", late, "underruns", underruns, "max_read_us", max_read)
            if err then
                log.error("air1103.file", "native UART 输出失败", tostring(err), "frames", frames)
                return err
            end
            sys.wait(100)
            return stop_reason() or "done"
        end
        sys.wait(10)
    end
end

local function feed_file_over_uart(read_pcm, stop_reason)
    local due, last, frames = nil, nil, 0
    local max_gap, late_gaps = 0, 0
    local max_read = 0
    local tail = ""

    local function send_frame(frame)
        local now = us_now()
        due = due or now
        while due > now do
            sys.wait(math.max(1, math.floor((due - now + 999) / 1000)))
            local stopped = stop_reason()
            if stopped then return stopped end
            now = us_now()
        end
        local packet = pack(CMD_DOWN_AUDIO, frame)
        if not is_inited or uart.write(UART_ID, packet) ~= #packet then
            return "uart_write_failed"
        end
        if last then
            local gap = now - last
            max_gap = math.max(max_gap, gap)
            if gap > 15000 then late_gaps = late_gaps + 1 end
        end
        last = now
        frames = frames + 1
        due = now + math.max(8500, TX_INTERVAL_US + (due - now))
    end

    repeat
        local stopped = stop_reason()
        if stopped then return stopped end
        local read_started = us_now()
        local chunk, eof = read_pcm()
        max_read = math.max(max_read, us_now() - read_started)
        if not chunk then return eof or "read_failed" end

        local data = tail .. chunk
        if eof then data = data .. string.rep("\0", (-#data) % FRAME_DOWN) end
        local whole = #data - (#data % FRAME_DOWN)
        for pos = 1, whole, FRAME_DOWN do
            local err = send_frame(data:sub(pos, pos + FRAME_DOWN - 1))
            if err then return err end
        end
        tail = data:sub(whole + 1)
    until eof

    sys.wait(100)
    log.info("air1103.file", "frames", frames, "max_gap_us", max_gap,
        "gaps_gt_15ms", late_gaps, "max_read_us", max_read)
    return stop_reason() or "done"
end

function air1103.play_file(read_pcm, stop_reason)
    if not is_inited then return "not_initialized" end
    if type(read_pcm) ~= "function" or type(stop_reason) ~= "function" then
        return "invalid_argument"
    end
    if audio_v2 and type(audio_v2.air1103_output) == "function" then
        local tx, err = audio_v2.air1103_output(UART_ID)
        if not tx then return err or "output_failed" end
        local ok, result = pcall(feed_native_file, tx, read_pcm, stop_reason)
        tx:close()
        if not ok then
            local detail = tostring(result)
            if debug and type(debug.traceback) == "function" then
                detail = debug.traceback(detail, 2)
            end
            log.error("air1103.file", "native playback exception", detail)
            return "native_playback_exception"
        end
        return result
    end
    return feed_file_over_uart(read_pcm, stop_reason)
end

-- ==================== 直接播放(下行, 绕过流式队列) ====================
-- 直接发送一帧下行 PCM(命令 20 81), 不经过流式缓冲/定时器
-- @param data 单帧 PCM(必须 320B / 10ms; 不足补0, 超出截断)
-- @return boolean true=已发送
-- @remark 适合隔离测试"模组→Air1103 纯传输链路"时逐帧直发
function air1103.play_direct(data)
    if not is_inited then return false end
    if not data or #data == 0 then return false end
    local payload = data
    if #payload < FRAME_DOWN then
        payload = payload .. string.rep(string.char(0), FRAME_DOWN - #payload)
    elseif #payload > FRAME_DOWN then
        payload = payload:sub(1, FRAME_DOWN)
    end
    uart.write(UART_ID, pack(CMD_DOWN_AUDIO, payload))
    return true
end

-- ==================== 本地提示音播放 ====================

-- 提示音播放完成事件, 通过 sys.publish 发出, 业务层可订阅
local NOTIFY_EVENTS = { busy = "AIR1103_BUSY_DONE", hangup = "AIR1103_HANGUP_DONE" }

-- 生成单频正弦 PCM (16k/16bit/LE), 两端 30ms 淡入淡出(起落平滑, 无爆音)
-- @param freq 频率 (Hz)
-- @param ms   时长 (毫秒)
-- @param vol  幅度 (0~1)
-- @return PCM 二进制字符串
local function gen_sine(freq, ms, vol)
    local n = math.floor(16000 * ms / 1000)
    local amp = math.floor((vol or 0.6) * 32767)
    local fade = math.floor(16000 * 0.03)
    local out = {}
    for i = 0, n - 1 do
        local s = math.sin(2 * math.pi * freq * i / 16000)
        local env = 1
        if i < fade then env = i / fade
        elseif i > n - fade then env = (n - i) / fade end
        out[#out + 1] = string.pack("<h", math.floor(s * amp * env))
    end
    return table.concat(out)
end

-- 生成静音 PCM
-- @param ms 时长 (毫秒)
-- @return PCM 二进制字符串
local function gen_silence(ms)
    return string.rep("\0", math.floor(16000 * 2 * ms / 1000))
end

-- 本地提示音音频库
-- 格式统一为 16k/16bit/LE PCM; 业务层通过 play_tone/play_busy/play_hangup 调用。
-- PCM 数据由电脑离线预生成为文件(air1103_<name>.pcm, 默认放 /luadb/),
-- 首次播放时才 io.open 读取并缓存; 不在模块加载期动态合成/分配,
-- 避免启动期大块分配导致死机。
local TONE_PATH = "/luadb/"      -- 提示音 .pcm 所在目录(末尾需要斜杠)
local tone_cache = {}
local function load_tone(name)
    local v = tone_cache[name]
    if v ~= nil then return v end       -- 已读过(含读取失败)
    local f = io.open(TONE_PATH .. "air1103_" .. name .. ".pcm", "rb")
    if f then
        v = f:read("*a")
        f:close()
    end
    if v == nil or v == "" then v = false end
    tone_cache[name] = v
    return v or nil
end

-- 设置提示音 .pcm 所在目录(可选, 默认 /luadb/; 末尾自动补斜杠)
function air1103.set_tone_path(path)
    if type(path) == "string" and path ~= "" then
        TONE_PATH = path:sub(-1) == "/" and path or (path .. "/")
    end
end

-- 播放队列(FIFO): 元素为 {name=提示音名, data=PCM 数据}
local play_queue = {}
local queue_running = false
local queue_token  = 0
local queue_on_done = nil
local tone_loop = nil   -- 循环提示音序列(名称表); 非空时播完自动重播, 直到 stop_tones()

-- 播放提示音, 结束后复位 1103 并恢复上行, 通过 sys.publish 发出完成事件

-- 从队列取一段写入流; 队列空则播放完毕收尾
local function queue_pump()
    -- 循环模式: 队列播空则重新入队整个序列继续播放(中途不复位芯片)
    if #play_queue == 0 and tone_loop then
        for i = 1, #tone_loop do
            local nm = tone_loop[i]
            local data = load_tone(nm)
            if data then play_queue[#play_queue + 1] = { name = nm, data = data } end
        end
    end
    if #play_queue == 0 then
        queue_running = false
        air1103.play_stream_stop()   -- 停下行(同时停上行), 需复位恢复 MIC
        air1103.reset()
        air1103.set_rx_enable(true)
        queue_token = queue_token + 1
        if type(queue_on_done) == "function" then
            local cb = queue_on_done
            queue_on_done = nil
            cb()
        end
        return
    end
    local item = table.remove(play_queue, 1)
    air1103._last_tone = item.name
    air1103.play_stream_write(item.data)
end

-- 监视播放排空; 排空后发布完成事件, 再接续下一段或收尾
local function queue_watch(my_token)
    if my_token ~= queue_token then return end
    if not queue_running then return end
    if air1103.get_pending() > 0 then
        sys.timerStart(queue_watch, 20, my_token)
    else
        local ev = NOTIFY_EVENTS[air1103._last_tone]
        if ev then sys.publish(ev) end
        queue_pump()
        if queue_running then
            sys.timerStart(queue_watch, 20, my_token)
        end
    end
end

-- 入队并播放指定提示音
-- @param name     tones 中的键名(busy/hangup)
-- @param on_done  可选, 整队播放完成时回调
-- @return boolean
function air1103.play_tone(name, on_done)
    local data = load_tone(name)
    if not data or #data == 0 or not is_inited then return false end
    -- 避免只入队不播放
    if queue_running and not stream_running then
        queue_running = false
        play_queue = {}
        queue_on_done = nil
    end
    table.insert(play_queue, { name = name, data = data })
    if not queue_running then
        queue_running = true
        queue_token = queue_token + 1
        air1103.play_stream_start(nil)
        queue_pump()
        sys.timerStart(queue_watch, 50, queue_token)
    end
    if type(on_done) == "function" then queue_on_done = on_done end
    return true
end

-- 接听前播放嘟嘟声(单次)
-- @param on_done 可选, 整队播放完成时回调
-- @return boolean
function air1103.play_busy(on_done)
    if not is_inited then return false end
    tone_loop = nil
    air1103.play_tone("busy", nil)
    air1103.play_tone("gap", nil)              -- 停一秒
    return air1103.play_tone("busy", on_done)  -- 末段, 整队完成回调
end

-- 循环播放来电振铃(重复"嘟嘟声→停1秒→嘟嘟声"), 直到 stop_tones()
-- 用于按键接通的场景: 未接通前一直响
-- @return boolean
function air1103.play_busy_loop()
    if not is_inited then return false end
    tone_loop = { "busy", "gap", "busy", "gap" }
    if queue_running then return true end   -- 已在循环中
    for i = 1, #tone_loop do
        if not air1103.play_tone(tone_loop[i], nil) then
            tone_loop = nil
            return false
        end
    end
    return true
end

-- 停止循环提示音并结束当前播放
-- @param skip_reset 可选, true 时不复位芯片(复位延后到紧随的提示音收尾), 供挂断提示音衔接
-- @return boolean
function air1103.stop_tones(skip_reset)
    tone_loop = nil
    if not queue_running then return true end
    queue_running = false
    play_queue = {}
    queue_token = queue_token + 1
    air1103.play_stream_stop()
    if not skip_reset then
        air1103.reset()
        air1103.set_rx_enable(true)
    end
    return true
end

-- 对方挂断后播放提示音
-- @param on_done 可选, 整队播放完成时回调
-- @return boolean
function air1103.play_hangup(on_done)
    tone_loop = nil
    return air1103.play_tone("hangup", on_done)
end

return air1103
