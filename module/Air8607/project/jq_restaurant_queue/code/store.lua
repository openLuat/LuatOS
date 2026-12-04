--[[
@module  store
@summary 餐厅取号叫号系统 · 业务数据层（队列 / 叫号 / 过号顺延 / 统计）
@version 1.0.0
@usage
纯 Lua 数据层，不碰任何 AirUI 控件。UI 层调动作函数，再自己刷新显示。

对外接口：
  S.init()            初始化三种桌型的队列（可重复调用，用于复位）
  S.types             桌型数组，顺序与 config.TYPES 一致
  S.take(key)         取一个号，返回号码字符串
  S.call(key)         叫下一位，返回新号码（失败返回 nil, "paused"|"empty"|"no_type"）
  S.seat(key)         "确认入座"：把当前号标记为已到店，返回 boolean
  S.skip(key)         "过号顺延"：当前号插回队列第 SKIP_AHEAD+1 位后叫下一位，
                      返回 新号码, 被顺延的旧号码
  S.summary()         汇总：在等桌数 / 预计等待分钟 / 今日取号 / 已叫号 / 过号
  S.paused            叫号暂停标志（取号不受影响）

== 号码规则 ==
号码 = 前缀 + 3 位序号，如 A028 / B012 / C006。
序号只增不减，过号顺延回来的是同一个号码，不会重新发号。

== 入座 / 过号：全部人工判定，没有定时器 ==
现场节奏由店员掌握（客人说马上到、老人走得慢、临时加位……），
机器不替人下判断，所以这里没有任何"叫号后 N 秒自动过号"的逻辑：
  入座 → UI 调 S.seat()
  过号 → UI 调 S.skip()，当前号顺延 SKIP_AHEAD 桌后重新排队
]]

local C = require "config"

local S = {}

S.types  = {}     -- 桌型数组
S.taken  = 0      -- 本次开机累计取号数
S.called = 0      -- 本次开机累计叫号次数
S.skipped = 0     -- 累计过号数
S.seated = 0      -- 累计入座确认数
S.paused = false  -- 叫号暂停

-- ==================== 工具 ====================
--[[号码格式化：A + 3 位补零]]
local function fmt(t)
    return t.key .. string.format("%03d", t.seq)
end

--[[按前缀查桌型]]
function S.type(key)
    for i = 1, #S.types do
        if S.types[i].key == key then return S.types[i], i end
    end
    return nil
end

--[[队列不足时自动补号（仅 C.AUTO_REFILL 打开时生效）]]
local function ensure(t)
    if not C.AUTO_REFILL then return end
    while #t.queue < C.INIT_QUEUE do
        t.seq = t.seq + 1
        t.queue[#t.queue + 1] = { no = fmt(t), skipped = false }
    end
end

-- ==================== 初始化 ====================
--[[建三种桌型的初始队列
开机状态：当前叫号 = 起始序号，队列 = 起始序号后面的 INIT_QUEUE 个号
（与参考稿一致：A028 正在叫，A029..A034 在排队）]]
function S.init()
    S.types   = {}
    S.taken   = 0
    S.called  = 0
    S.skipped = 0
    S.seated  = 0
    S.paused  = false

    for i = 1, #C.TYPES do
        local cfg = C.TYPES[i]
        local t = {
            key     = cfg.key,
            people  = cfg.people,
            label   = cfg.label,
            win     = cfg.win,
            color   = cfg.color,
            color2  = cfg.color2,
            seq     = cfg.start,
            queue   = {},
            current = nil,
            called  = 0,
            skipped = 0,
        }
        --[[开机时的当前号视为"已入座"
        屏幕上刚开机就挂着三个"待确认"的号没有意义，也没人真的坐在那儿等着被确认；
        标成已入座后状态是中性的绿色，第一次叫号照常从队列取。]]
        t.current = { no = fmt(t), seated = true, skipped = false }
        for _ = 1, C.INIT_QUEUE do
            t.seq = t.seq + 1
            t.queue[#t.queue + 1] = { no = fmt(t), skipped = false }
        end
        S.types[i] = t
    end
end

-- ==================== 业务动作 ====================
--[[取号（模拟顾客扫码取号）
@return string|nil 新号码
]]
function S.take(key)
    local t = S.type(key)
    if not t then return nil end
    t.seq = t.seq + 1
    local no = fmt(t)
    t.queue[#t.queue + 1] = { no = no, skipped = false }
    S.taken = S.taken + 1
    return no
end

--[[叫下一位（不做任何自动判定，纯人工触发）
@return string|nil no | string 失败原因 paused/empty/no_type
]]
function S.call(key)
    local t = S.type(key)
    if not t then return nil, "no_type" end
    if S.paused then return nil, "paused" end
    if #t.queue == 0 then return nil, "empty" end

    local nxt = table.remove(t.queue, 1)
    t.current = { no = nxt.no, seated = false, skipped = nxt.skipped or false }
    t.called = t.called + 1
    S.called = S.called + 1
    ensure(t)
    return t.current.no
end

--[[确认入座（店员点"确认入座"，顾客已到店）
@return boolean 是否发生了变化
]]
function S.seat(key)
    local t = S.type(key)
    if not t or not t.current then return false end
    if t.current.seated then return false end
    t.current.seated = true
    S.seated = S.seated + 1
    return true
end

--[[过号顺延（店员点"过号顺延"，客人没来）
把当前号插回队列第 SKIP_AHEAD+1 位重新排队，然后自动叫下一位。
@return string|nil 新叫的号, string|nil 被顺延的号 | string 失败原因 paused/empty
]]
function S.skip(key)
    local t = S.type(key)
    if not t then return nil, "no_type" end
    if S.paused then return nil, "paused" end
    if not t.current then return nil, "empty" end
    -- 后面没有别的号可叫时不做顺延：否则插回去又立刻被叫出来，等于原地重复
    if #t.queue == 0 then return nil, "empty" end

    local old = t.current.no
    -- 队首之后第 SKIP_AHEAD 个；队列不够长就排到队尾
    local pos = math.min(C.SKIP_AHEAD + 1, #t.queue + 1)
    table.insert(t.queue, pos, { no = old, skipped = true })
    t.skipped = t.skipped + 1
    S.skipped = S.skipped + 1

    local nxt = table.remove(t.queue, 1)
    t.current = { no = nxt.no, seated = false, skipped = nxt.skipped or false }
    t.called = t.called + 1
    S.called = S.called + 1
    ensure(t)
    return t.current.no, old
end

--[[汇总统计
@return table { waiting, eta, taken, called, skipped, seated }
]]
function S.summary()
    local waiting = 0
    for i = 1, #S.types do
        waiting = waiting + #S.types[i].queue
    end
    -- 一桌大约 0.8 分钟（参考稿的估算口径），空队列时显示 0
    local eta = 0
    if waiting > 0 then
        eta = math.max(1, math.floor(waiting * 0.8 + 0.5))
    end
    return {
        waiting = waiting,
        eta     = eta,
        taken   = S.taken,
        called  = S.called,
        skipped = S.skipped,
        seated  = S.seated,
    }
end

return S
