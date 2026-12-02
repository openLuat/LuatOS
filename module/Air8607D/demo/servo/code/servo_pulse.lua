--[[
@module  servo_pulse
@summary 伺服「脉冲 + 方向」控制（PWM1 分段式线性加减速，脉冲个数由硬件计数）
@version  9.0
@date    2026.11.26
@board   Air8607D（Air1602）：PWM1/GPIO65 → U10.6 PULSE，GPIO57 → U10.2 DIR

一、为什么是这个设计

  加减速不用"定时器按时改频率、软件累计脉冲"，而是启动时先算一张分段表：
      段 i = { 频率 f_i, 该段脉冲个数 n_i }
  逐段交给硬件：pwm.setup(ch, f_i, 50, n_i) + pwm.start(ch)
  pnum = n_i 由 PWM 外设自己数，发满 n_i 个自动停，软件完全不数脉冲。
  各段 n_i 之和严格等于目标个数，所以个数精确、与调度抖动/界面刷新无关。

  换段的时机：在"该段标称时长"上再加 (ramp_step_margin_permille 千分比 + ramp_step_margin_ms 毫秒)
  的余量，确保换段时上一段一定已经发完。
  · 定时器晚到 → 只是多几毫秒空档，个数不变（硬件早发完了）
  · 定时器早到 / 实际频率比指令快 → 上一段已经发完，个数也不变
  · 只有实际频率比指令慢超过这个余量时才会截断上一段
  余量越大越安全，但这段时间脉冲是停的 → 表现为"动一下、停一下"。
  PWM 频率是整数分频来的，误差量级 1/分频值（≤0.05% 量级），所以 0.5% 已经够。

二、为什么不用 "总 pnum + pwm.setFreq 连续改频"

  luat/weak/luat_pwm_weak.c 里 luat_pwm_setup 就是 luat_pwm_open(ch, f, duty, pnum)，
  luat_lib_pwm.c 的 pwm.setFreq 又是 confs[ch]->period = f; luat_pwm_setup(&conf)。
  也就是说每次改频率都是"带 pnum 重新打开通道"，通道会停一下、计数也重来。
  所以无法做到"硬件连续数总数 + 中途无缝改频"，段间空档是这套 API 的固有代价。

三、分段算法（加速段、减速段各自切成等时间的 ramp_segments 段）

  P_acc = (FMIN + FMAX) / 2 * ACC_MS/1000        加速段脉冲数
  P_dec = (FMAX + FMIN) / 2 * DEC_MS/1000        减速段脉冲数
  · 目标个数 N >= P_acc + P_dec：加速 SEGS 段 + 匀速 1 段 + 减速 SEGS 段
  · N 不够：解二次方程求缩放系数 s，加速/减速各乘 s、峰值降为 FMIN+(FMAX-FMIN)*s
  · 每段时长 = ramp_xxx_ms/SEGS，频率取该段中点，脉冲数 = 中点频率 x 段时长

四、其他约定
  · 占空比全程 50% 不变，只有"停止/发满"用 0% 占空比把引脚压成常量电平
  · 刻意不用 pwm.stop：它会释放引脚（悬空后被 50MHz RGB 总线串成假脉冲）
  · Air8607D 的 PULSE/DIR 经板上「3904 → SN74LVC2G14 → 2N7002 开漏」三级整形，
    整体仍是「GPIO 高电平 = 灌电流 = 驱动器输入有效」，与原 6N137 共阴极接法一致，
    所以本模块的电平语义不用改
  · 定时器回调里全程 pcall 兜底，任何 Lua 错误只压停，不会让 VM 重启
  · 本固件的 log 会对消息再做一次 printf 格式化，日志文本里不要出现百分号
]]
local M = {}

local conf = require "conf"
local P = conf.pulse
local D = conf.dir

-- ==================== 参数 ====================
local FMAX      = P.freq_hz or 50000        -- 匀速段（最高）脉冲频率 Hz
local FMIN      = P.freq_min_hz or 1000     -- 加速起点 / 减速终点频率 Hz
local DUTY      = P.duty or P.duty_default or 50  -- 占空比（全程不变）
local ACC_MS    = P.ramp_accel_ms or 0      -- 启动加速时长 ms（0 = 不加速）
local DEC_MS    = P.ramp_decel_ms or 0      -- 结束减速时长 ms（0 = 不减速）
local SEGS      = P.ramp_segments or 10     -- 加速段 / 减速段各分几段
local MARGIN_PERMILLE = P.ramp_step_margin_permille or 5  -- 换段余量的千分比（5 = 0.5%）
local MARGIN_MS  = P.ramp_step_margin_ms or 1    -- 换段余量固定毫秒（覆盖定时器抖动）
local RAMP_MS_STEP = (conf.ui and conf.ui.ramp_ms_step) or 100   -- 界面上加减速时长的步进
local RAMP_MS_MIN  = (conf.ui and conf.ui.ramp_ms_min) or 0      -- 下限（0 = 关闭加减速）
local RAMP_MS_MAX  = (conf.ui and conf.ui.ramp_ms_max) or 3000   -- 上限

-- 全部拉成整数：日志里用 %d 打印，传浮点会直接报错退出 VM
FMAX       = math.floor(FMAX + 0.5)
FMIN       = math.floor(FMIN + 0.5)
DUTY       = math.floor(DUTY + 0.5)
ACC_MS     = math.floor(ACC_MS + 0.5)
DEC_MS     = math.floor(DEC_MS + 0.5)
SEGS       = math.floor(SEGS + 0.5)
MARGIN_PERMILLE = math.floor(MARGIN_PERMILLE + 0.5)
MARGIN_MS  = math.floor(MARGIN_MS + 0.5)

if FMIN < 1 then FMIN = 1 end
if FMIN >= FMAX then FMIN = math.max(1, FMAX // 10) end
if SEGS < 1 then SEGS = 1 end
if MARGIN_PERMILLE < 0 then MARGIN_PERMILLE = 0 end
if MARGIN_MS < 0 then MARGIN_MS = 0 end

-- 当前状态（界面通过 snapshot() 读取）
local S = {
    dir_level  = 0,
    count      = conf.ui.count_default,  -- 目标脉冲个数（0 = 连续输出）
    acc_ms     = ACC_MS,  -- 加速时长 ms（界面可改，运行中改不生效）
    dec_ms     = DEC_MS,  -- 减速时长 ms（界面可改，运行中改不生效）
    running    = false,
    start_ms   = 0,
    elapsed_ms = 0,
    cur_freq   = 0,     -- 当前段频率（0 = 未输出）
    phase      = "idle",-- idle / accel / const / decel
}

-- 方向脚的输出闭包（gpio.setup 成功时才有值，失败为 nil）
local dir_set = nil

-- ==================== 内部工具 ====================

local function now_ms()
    if mcu and mcu.hz and mcu.ticks then
        local hz = mcu.hz()
        if hz and hz > 1 then
            return mcu.ticks() * 1000 // hz
        end
        return mcu.ticks()
    end
    return 0
end

--[[以 0% 占空比重配 = 常量低电平压停输出
0% 没有任何边沿，引脚也不悬空]]
local function park()
    log.info("pulse", string.format("call pwm.setup(%d, %d, 0) -- 压停: 通道, 频率Hz, 占空比",
        P.pwm_ch, FMAX))
    pwm.setup(P.pwm_ch, FMAX, 0)
    log.info("pulse", string.format("call pwm.start(%d) -- 应用压停", P.pwm_ch))
    pwm.start(P.pwm_ch)
end

-- ==================== 分段表 + 执行 ====================

local Ramp = {
    timer    = nil,     -- 当前段的"该换下一段了"定时器（一次性）
    steps    = nil,     -- { {f=, n=, phase=, cont=}, ... }
    idx      = 0,       -- 当前段序号
    f_now    = 0,       -- 当前段频率
    total_ms = 0,       -- 标称总时长（含余量，仅用于日志/界面）
    stopping = false,   -- true = 已按停止，正在执行减速分段
    phase    = "idle",
}

local PHASE_TXT = { accel = "加速段", const = "匀速段", decel = "减速段", idle = "停止" }

local function set_phase(phase)
    if Ramp.phase == phase then return end
    Ramp.phase = phase
    S.phase = phase
    log.info("pulse", "阶段 -> " .. (PHASE_TXT[phase] or phase))
end

local function stop_timer()
    if Ramp.timer and sys.timerStop then
        sys.timerStop(Ramp.timer)
    end
    Ramp.timer = nil
end

local function ramp_finish(reason)
    stop_timer()
    Ramp.steps = nil
    Ramp.idx = 0
    Ramp.stopping = false
    Ramp.phase = "idle"
    park()
    S.cur_freq = 0
    S.phase = "idle"
    if S.running then
        S.elapsed_ms = now_ms() - S.start_ms
        S.running = false
        log.info("pulse", string.format("停止(%s)：运行 %dms，目标 %d 脉冲",
            tostring(reason or "手动"), S.elapsed_ms, S.count))
    else
        log.info("pulse", string.format("停止(%s)：已处于停止态", tostring(reason or "手动")))
    end
end

--[[该段应该等多久才换下一段
标称时长 n/f，再加千分比 + 固定毫秒余量：
宁可让上一段发完之后多空几毫秒，也绝不提前打断（提前打断 = 丢脉冲 = 丢位置）。]]
local function segment_wait_ms(st)
    local ms = st.n * 1000 / st.f
    return math.floor(ms * (1000 + MARGIN_PERMILLE) / 1000 + MARGIN_MS + 0.5)
end

-- 前向声明
local start_segment

--[[装载第 i 段：把该段的频率和脉冲个数一起交给硬件
脉冲个数为 0 的段直接跳过（pnum=0 在 pwm.setup 里表示"连续"，不能当空段下发）]]
start_segment = function(i)
    local steps = Ramp.steps
    if not steps then return end

    while steps[i] and not steps[i].cont and (steps[i].n or 0) < 1 do
        i = i + 1
    end
    local st = steps[i]
    if not st then
        ramp_finish(Ramp.stopping and "手动停止" or "发满")
        return
    end

    Ramp.idx = i
    Ramp.f_now = st.f
    S.cur_freq = st.f
    set_phase(st.phase)

    local pnum = st.cont and 0 or st.n
    log.info("pulse", string.format("第 %d/%d 段：%dHz，%s 个脉冲", i, #steps, st.f,
        st.cont and "连续" or tostring(st.n)))

    if not pwm.setup(P.pwm_ch, st.f, DUTY, pnum) then
        log.error("pulse", "pwm.setup 失败，压停输出")
        ramp_finish("pwm.setup 失败")
        return
    end
    pwm.start(P.pwm_ch)

    if st.cont then
        Ramp.timer = nil            -- 连续段不会自己发满，只等"停止"
        return
    end

    Ramp.timer = sys.timerStart(function()
        -- 这个一次性定时器已经触发，先把 id 清掉，
        -- 否则后面 stop_timer 再调 sys.timerStop 会打 "luat_timer_get no find"
        Ramp.timer = nil
        -- 定时器回调里的 Lua 错误会让 VM 直接退出重启，必须 pcall 兜住
        local ok, err = pcall(start_segment, i + 1)
        if not ok then
            log.error("pulse", "分段执行异常: " .. tostring(err))
            pcall(ramp_finish, "分段异常")
        end
    end, segment_wait_ms(st))
end

--[[按目标脉冲个数生成分段表
@param n number 目标脉冲数（0 = 连续输出）
@return table { {f=, n=, phase=, cont=}, ... }]]
local function build_steps(n)
    local acc_ms, dec_ms = S.acc_ms, S.dec_ms        -- 界面可改，启动时取当前值
    local p_acc = (FMIN + FMAX) / 2 * acc_ms / 1000   -- 加速段脉冲数
    local p_dec = (FMAX + FMIN) / 2 * dec_ms / 1000   -- 减速段脉冲数
    local f_peak, acc_n, dec_n, const_n
    local s_acc, s_dec = 1, 1                          -- 加速/减速段的时长缩放系数

    if not n or n <= 0 then
        -- 连续输出：加速到 FMAX 后一直匀速
        f_peak, acc_n, dec_n, const_n = FMAX, p_acc, 0, nil
    elseif n >= p_acc + p_dec then
        -- 个数足够走完整个梯形
        f_peak  = FMAX
        acc_n   = p_acc
        dec_n   = p_dec
        const_n = n - p_acc - p_dec
    else
        -- 个数不够：加速/减速按同一比例 s 缩短，峰值随之降低
        -- 三段脉冲数 = [2*FMIN + (FMAX-FMIN)*s] * (Ta+Td) * s / 2 = n
        local ta, td = acc_ms / 1000, dec_ms / 1000
        local a = (FMAX - FMIN) * (ta + td) / 2
        local b = FMIN * (ta + td)
        local s = 1
        if a > 0 then
            s = (-b + math.sqrt(b * b + 4 * a * n)) / (2 * a)
        elseif b > 0 then
            s = n / b
        end
        if s > 1 then s = 1 end
        if s < 0 then s = 0 end
        s_acc, s_dec = s, s
        f_peak  = FMIN + (FMAX - FMIN) * s
        acc_n   = (FMIN + f_peak) / 2 * (acc_ms * s) / 1000
        dec_n   = n - acc_n
        const_n = 0
    end

    -- 等时间段：每段时长相同、频率取该段中点，
    -- 该段脉冲数 = 中点频率 x 段时长 / 1000（线性升频时区间平均频率正好等于中点频率）
    local list = {}
    if acc_n > 0 and acc_ms > 0 then
        local seg_ms = acc_ms * s_acc / SEGS
        for i = 1, SEGS do
            local f = FMIN + (f_peak - FMIN) * (i - 0.5) / SEGS
            list[#list + 1] = { phase = "accel", f = f, n = f * seg_ms / 1000 }
        end
    end
    if const_n and const_n > 0 then
        list[#list + 1] = { phase = "const", f = f_peak, n = const_n }
    end
    if dec_n > 0 and dec_ms > 0 then
        local seg_ms = dec_ms * s_dec / SEGS
        for i = 1, SEGS do
            local f = FMIN + (f_peak - FMIN) * (SEGS - i + 0.5) / SEGS
            list[#list + 1] = { phase = "decel", f = f, n = f * seg_ms / 1000 }
        end
    end
    if not n or n <= 0 then
        -- 连续段：pnum = 0，不会自己发满
        list[#list + 1] = { phase = "const", f = f_peak, n = 0, cont = true }
    end

    -- 频率取整
    local last = nil
    for i, st in ipairs(list) do
        st.f = math.floor(st.f + 0.5)
        if st.f < 1 then st.f = 1 end
        if st.f > FMAX then st.f = FMAX end
        if not st.cont then last = i end
    end

    -- 脉冲个数取整，并保证加起来刚好等于目标个数（余数都归到最后一段）
    local cum, built = 0, 0
    for i, st in ipairs(list) do
        if not st.cont then
            cum = cum + st.n
            local upto
            if i == last and n and n > 0 then
                upto = n
            else
                upto = math.floor(cum + 0.5)
            end
            st.n = upto - built
            built = upto
        end
    end

    return list
end

--[[手动停止时的减速分段表：从当前频率线性降到 FMIN，等时间段
每段脉冲数 = 中点频率 x 段时长 / 1000，最少 1 个（pnum=0 会变成"连续"，不能用）]]
local function build_decel_steps(f_from)
    local list = {}
    local dec_ms = S.dec_ms
    if dec_ms <= 0 or f_from <= FMIN then return list end

    local seg_ms = dec_ms / SEGS
    for i = 1, SEGS do
        local f = f_from + (FMIN - f_from) * (i - 0.5) / SEGS
        f = math.floor(f + 0.5)
        if f < FMIN then f = FMIN end
        if f > FMAX then f = FMAX end
        local n = math.floor(f * seg_ms / 1000 + 0.5)
        if n < 1 then n = 1 end
        list[#list + 1] = { phase = "decel", f = f, n = n }
    end
    return list
end

-- ==================== 初始化 / 方向 ====================

--[[初始化：配置管脚复用与方向脚
上电驻留：脉冲脚以 0% 占空比挂到 PWM 上压成常量电平，
避免上电到第一次启动之间引脚悬空被 50MHz RGB 总线串成假脉冲。]]
function M.init()
    if P.pin and pins and pins.setup then
        pcall(pins.setup, P.pin, P.pin_func)
    end
    -- Air8607D 的 DIR 是 GPIO57，直接走 gpio 库，conf.dir.pin 默认 nil
    if D.pin and pins and pins.setup then
        pcall(pins.setup, D.pin, D.pin_func)
    end

    -- gpio.setup 失败时不会报错、只返回空，后续 gpio.set 就完全没效果，
    -- 所以这里必须检查返回值（成功时返回设置闭包）
    local setfn = gpio.setup(D.gpio, 1)
    if type(setfn) == "function" then
        dir_set = setfn
    else
        dir_set = nil
        log.error("pulse", "方向 GPIO" .. D.gpio ..
            " gpio.setup 失败：管脚被复用占用或编号不支持，方向输出不会动作")
    end
    gpio.set(D.gpio, 0)
    S.dir_level = 0

    log.info("pulse", string.format("call pwm.setup(%d, %d, 0) -- 驻留: 通道, 频率Hz, 占空比",
        P.pwm_ch, P.park_freq))
    pwm.setup(P.pwm_ch, P.park_freq, 0)
    log.info("pulse", string.format("call pwm.start(%d) -- 驻留通道", P.pwm_ch))
    pwm.start(P.pwm_ch)

    S.cur_freq = 0
    S.phase = "idle"
    log.info("pulse", string.format(
        "就绪：脉冲 PWM%d(GPIO%d)，峰值 %dHz，占空比恒 %d，加减速 %dms 升 / %dms 降（%dHz 到 %dHz），每阶段 %d 段，换段余量 %d 毫秒 加 %d/1000 比例，目标个数 %d，方向 GPIO%d",
        P.pwm_ch, P.gpio, FMAX, DUTY, S.acc_ms, S.dec_ms, FMIN, FMAX, SEGS,
        MARGIN_MS, MARGIN_PERMILLE, S.count, D.gpio))
    return true
end

--[[方向脚输出电平
@param level number 1=高电平（驱动器输入导通） 0=低电平
]]
function M.set_direction_level(level)
    level = (level and level ~= 0) and 1 or 0
    if dir_set then
        dir_set(level)
    else
        gpio.set(D.gpio, level)
    end
    -- 回读单片机侧电平：回读不跟随说明 GPIO 没真正配成输出，
    -- 问题在 MCU/复用，不在板上开漏电路
    local okr, v = pcall(gpio.get, D.gpio)
    S.dir_level = level
    log.info("pulse", string.format("方向 GPIO%d -> %s，回读=%s", D.gpio,
        level == 1 and "高电平" or "低电平", okr and tostring(v) or "读取失败"))
end

function M.direction_level()
    return S.dir_level
end

-- ==================== 参数设置 ====================

--[[脉冲个数，0 = 连续输出
个数恒为正数，不带方向含义（方向只由 GPIO57 决定）；小于 0 按 0 处理。
运行中修改不生效，下次启动按新值输出]]
function M.set_count(n)
    n = math.floor(n + 0.5)
    if n < 0 then n = 0 end
    if n > conf.ui.count_max then n = conf.ui.count_max end
    S.count = n
    log.info("pulse", "目标脉冲个数 -> " .. n)
    return n
end

function M.count()
    return S.count
end

--[[设置加速 / 减速时长（界面 +/- 按钮调用）
运行中修改不生效，下次启动按新值；传 nil 表示该项不改
@return number, number 当前生效的 加速ms, 减速ms]]
function M.set_ramp_ms(acc_ms, dec_ms)
    if acc_ms then
        acc_ms = math.floor(acc_ms + 0.5)
        if acc_ms < RAMP_MS_MIN then acc_ms = RAMP_MS_MIN end
        if acc_ms > RAMP_MS_MAX then acc_ms = RAMP_MS_MAX end
        S.acc_ms = acc_ms
    end
    if dec_ms then
        dec_ms = math.floor(dec_ms + 0.5)
        if dec_ms < RAMP_MS_MIN then dec_ms = RAMP_MS_MIN end
        if dec_ms > RAMP_MS_MAX then dec_ms = RAMP_MS_MAX end
        S.dec_ms = dec_ms
    end
    log.info("pulse", string.format("加减速时长 -> 加速 %dms / 减速 %dms%s",
        S.acc_ms, S.dec_ms, S.running and "（运行中，下次启动生效）" or ""))
    return S.acc_ms, S.dec_ms
end

function M.ramp_ms()
    return S.acc_ms, S.dec_ms
end

-- ==================== 启停 ====================

--[[启动：生成分段表并逐段下发（每段的脉冲个数由硬件计数）
@return boolean, string
]]
function M.start()
    if S.running then
        log.warn("pulse", "启动被忽略：输出进行中，请先点 PWM停止")
        return false, "输出进行中"
    end

    local steps = build_steps(S.count)
    if #steps == 0 then
        log.error("pulse", "分段表为空，无法启动")
        return false, "分段表为空"
    end

    -- 标称总时长（含换段余量）
    local total, f_max, n_sum = 0, 0, 0
    for _, st in ipairs(steps) do
        if st.f > f_max then f_max = st.f end
        if not st.cont then
            total = total + segment_wait_ms(st)
            n_sum = n_sum + st.n
        end
    end

    Ramp.steps    = steps
    Ramp.stopping = false
    Ramp.idx      = 0
    Ramp.phase    = "idle"
    Ramp.total_ms = total
    S.running     = true
    S.elapsed_ms  = 0
    S.start_ms    = now_ms()

    log.info("pulse", string.format(
        "启动：目标 %d 个脉冲（分段和 %d），共 %d 段，%dHz 到 %dHz，预计 %dms，占空比恒 %d",
        S.count, n_sum, #steps, steps[1].f, f_max, math.floor(total + 0.5), DUTY))

    start_segment(1)
    if not Ramp.steps then
        return false, "启动失败"
    end
    return true
end

--[[停止：从当前频率按分段表线性降到最低频率，再以 0% 占空比压停
注意：这里刻意不调 pwm.stop！
pwm.stop 会把引脚释放脱离 PWM 外设，引脚就此悬空，
被 50MHz RGB 总线持续串出假脉冲——表现为:
"调了 stop，示波器反而一直在出脉冲"。]]
function M.stop(reason)
    reason = tostring(reason or "手动")

    if S.running and Ramp.steps then
        if Ramp.stopping then
            log.info("pulse", "已在减速中，等待减速完成")
            return
        end
        stop_timer()

        local steps = build_decel_steps(Ramp.f_now)
        if #steps == 0 then
            ramp_finish(reason)
            return
        end
        Ramp.stopping = true
        Ramp.steps = steps
        Ramp.idx = 0
        log.info("pulse", string.format("停止请求：从 %dHz 分 %d 段线性降到 %dHz 后压停",
            Ramp.f_now, #steps, FMIN))
        start_segment(1)
        return
    end

    -- 未运行：直接压停
    park()
    if S.running then
        S.elapsed_ms = now_ms() - S.start_ms
        S.running = false
        S.cur_freq = 0
        S.phase = "idle"
        log.info("pulse", string.format("停止(%s)：运行 %dms", reason, S.elapsed_ms))
    else
        log.info("pulse", string.format("停止(%s)：已处于停止态", reason))
    end
end

function M.is_running()
    return S.running
end

-- ==================== 界面读取 ====================

--[[取当前状态快照（界面刷新用）
@return table {dir_level, duty, freq, cur_freq, rpm, rpm_max, phase, count, running, elapsed_ms}
]]
function M.snapshot()
    local now = now_ms()
    local elapsed = S.running and (now - S.start_ms) or S.elapsed_ms
    local cur = S.running and S.cur_freq or 0
    local ppr = conf.servo.pulses_per_rev
    return {
        dir_level  = S.dir_level,
        duty       = DUTY,
        freq       = FMAX,
        acc_ms     = S.acc_ms,
        dec_ms     = S.dec_ms,
        cur_freq   = cur,
        period_us  = 1000000 // (cur > 0 and cur or FMAX),
        rpm        = cur / ppr * 60,
        rpm_max    = FMAX / ppr * 60,
        phase      = S.phase,
        count      = S.count,
        running    = S.running,
        elapsed_ms = elapsed,
    }
end

return M
