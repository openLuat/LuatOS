--[[
@module  board
@summary 板级初始化：上电时序 → LCD → AirUI → GT911 触摸 → 背光
@version 1.0.0
@usage
必须在 sys.taskInit 里调用（上电时序里有 sys.wait）：
    local board = require "board"
    local ok, err = board.init()

板级差异全部收在 config.lua 的 C.BOARD_PROFILE / C.NATIVE_W / C.NATIVE_H / C.TP_*：
  Air8607(Air1603) + 10 寸 1024x600 RGB（免序列 IC）+ GT911 + PWM3 背光

== 顺序不能乱 ==
1) 背光占空比先给 0（否则上电就是白屏 / 花屏）
2) I2C1 只在这里设一次，且必须在 tp.init 之前
3) RGB 屏初始化后等 100ms 再配触摸，否则 INT 配置会被冲掉
4) 首帧建完再点背光
]]

local C = require "config"
local M = {}

local function is_pc()
    return rtos and rtos.bsp and rtos.bsp() == "PC"
end

-- ==================== 上电时序 ====================
-- Air8607 官方 factory（eng_8607_10i_v0）的 pins 段为空，走默认复用：
--   SD_EN      = GPIO74 拉高
--   AUDIOPA_EN = GPIO73 拉低（未用功放，关断）
--   背光       = PWM3（PIN55 / GPIO13），先给 0 占空比
local function power_on()
    gpio.setup(74, 0)
    gpio.set(74, 1)
    gpio.setup(73, 0)
    gpio.set(73, 0)

    if pwm and pwm.setup and pwm.start then
        pwm.setup(3, 1000, 0)
        pwm.start(3)
    end

    --[[I2C1 轮询模式，全局只设这一次
    tp.init 之后绝对不能再调 i2c.setup：那时 TP 任务已经在轮询读总线，
    复位 I2C 控制器会把正在进行的传输挂住，BUSY 位再也清不掉，
    之后每次读都打 "i2c1 wait free CR 1, SR 60/68"，触摸任务空转抢 CPU。]]
    i2c.setup(1, 0, true)
    sys.wait(120)
end

-- ==================== 屏幕 ====================
local function init_screen()
    local ok, info = require("lcd_8607_10i").setup({
        pin_rst     = 15,
        screen_size = 10.0,
        rotation    = 0,
    })
    if not ok then
        return false, "屏幕初始化失败: " .. tostring(info)
    end

    -- 后端可能是 display（优先）或 lcd（降级），以实际后端尺寸为准
    local w, h = info.w, info.h
    local backend = (info.backend == "display") and display or lcd
    if backend and backend.getSize then
        local ok2, gw, gh = pcall(backend.getSize)
        if ok2 and gw and gh then w, h = gw, gh end
    end
    if w ~= C.NATIVE_W or h ~= C.NATIVE_H then
        return false, string.format("屏幕分辨率不符: %dx%d", w, h)
    end
    log.info(C.LOG_TAG, "屏幕就绪", info.backend, w, h)
    return true
end

-- ==================== AirUI ====================
local function init_airui()
    if not (airui and airui.init) then
        return false, "固件缺少 AirUI 核心库"
    end
    if not airui.init(C.NATIVE_W, C.NATIVE_H) then
        return false, "airui.init 失败"
    end

    -- hzfont 矢量字库：中文必需，12~255 任意字号
    local font_ok = airui.font_load({
        type       = "hzfont",
        size       = C.FONT.size,
        cache_size = C.FONT.cache_size,
        antialias  = C.FONT.antialias,
        global     = true,
    })
    if not font_ok then
        return false, "内置 hzfont 中文字库加载失败"
    end

    -- 横屏：不旋转。老固件可能没有 set_rotation，做一次能力探测
    if type(airui.set_rotation) == "function" then
        airui.set_rotation(C.ROTATION)
    end
    log.info(C.LOG_TAG, "AirUI 就绪", airui.version and airui.version() or "?",
        C.NATIVE_W .. "x" .. C.NATIVE_H)

    if C.DEBUG_FPS and type(airui.debug) == "function" then
        local ok, err = pcall(airui.debug, true)
        if not ok then log.warn(C.LOG_TAG, "airui.debug 打开失败", err) end
    end
    return true
end

-- ==================== 触摸 ====================
-- 触摸事件计数 + 前几次事件回显：不用开 DEBUG_TP 也能证明"输入链路是通的"。
-- 排查时最有用的三个信号：
--   有 I/gt9xx TP detect ...        → 芯片在线
--   有 device_bind_touch bind       → 绑定成功
--   有 I/queue TP#1 ...             → 事件真的进到 AirUI 了（说明问题在控件层）
local tp_stat = { n = 0 }
local tp_verbose = false

local function on_touch_event(state, x, y)
    tp_stat.n = tp_stat.n + 1
    if tp_verbose or tp_stat.n <= 3 then
        log.info(C.LOG_TAG, "TP#" .. tp_stat.n, "state=" .. tostring(state),
            "逻辑=" .. tostring(x) .. "," .. tostring(y))
        if type(x) == "number" and (x < 0 or y < 0 or x >= C.SCREEN_W or y >= C.SCREEN_H) then
            log.warn(C.LOG_TAG, "触摸逻辑坐标越界", x, y,
                "画布 " .. C.SCREEN_W .. "x" .. C.SCREEN_H,
                "→ 核对 C.TP_W / C.TP_H / C.TP_DIRECTION / C.TP_SWAP_XY")
        end
    end
end

local function init_touch()
    local opts = {
        port      = 1,
        pin_rst   = 14,
        w         = C.TP_W,
        h         = C.TP_H,
        direction = C.TP_DIRECTION,
        swap_xy   = C.TP_SWAP_XY or 0,
    }
    -- 不给 pin_int 时驱动才去走 20ms 软定时轮询；本板默认给 INT（见 config 里的实测说明）
    if C.TP_USE_INT then
        opts.pin_int  = C.TP_INT_PIN or 51
        opts.int_type = tp.FALLING
    end

    local touch
    for attempt = 1, 3 do
        touch = tp.init("gt911", opts)
        if touch then break end
        log.warn(C.LOG_TAG, "GT911 未就绪，200ms 后重试", attempt)
        sys.wait(200)
    end
    if not touch then
        return false, "GT911 触摸初始化失败，请检查排线与板级配置"
    end
    if not airui.device_bind_touch(touch) then
        return false, "AirUI 绑定触摸失败"
    end

    M.touch = touch
    log.info(C.LOG_TAG, "GT911 就绪",
        C.TP_USE_INT and ("INT=GPIO" .. (C.TP_INT_PIN or 51) .. "(下降沿)") or "INT=关闭(20ms 轮询)",
        "量程=" .. C.TP_W .. "x" .. C.TP_H,
        "direction=" .. tostring(C.TP_DIRECTION))

    -- 全工程只有这里订阅触摸（airui 是单订阅槽，多处订阅会互相顶掉）
    if type(airui.touch_subscribe) == "function" then
        local ok = airui.touch_subscribe(on_touch_event)
        if not ok then log.warn(C.LOG_TAG, "触摸订阅失败，DebugTP 不可用") end
    end
    return true
end

-- ==================== 对外：总初始化 ====================
function M.init()
    local pc = is_pc()

    if not pc then
        if not (gpio and i2c and tp) then
            return false, "固件缺少 GPIO/I2C/TP 核心库"
        end
        power_on()
        local ok, err = init_screen()
        if not ok then return false, err end
        -- RGB 屏初始化收尾需要一点时间，紧接着配 TP 会把 INT 配置冲掉
        sys.wait(100)
    end

    local ok, err = init_airui()
    if not ok then return false, err end

    if not pc then
        local ok2, err2 = init_touch()
        if not ok2 then return false, err2 end
        -- 兜底点亮：即使上层忘记调用 backlight_on，首帧后也会亮
        sys.timerStart(function() M.backlight_on() end, 500)
    end

    log.info(C.LOG_TAG, "板级初始化完成", C.BOARD_PROFILE)
    return true
end

-- ==================== 背光 ====================
function M.backlight_on()
    if is_pc() then return end
    if pwm and pwm.setDuty then
        pwm.setDuty(3, C.BACKLIGHT_DUTY)
    end
end

-- ==================== 触摸自检（排查"点不动"用）====================
-- init_touch 里已经装了唯一的订阅，这里只是把回显打开 seconds 秒并做结果判定。
--   一条都没有        → 驱动层：INT 脚没接对 / i2c 读失败 / RST 异常
--   有点但位置离谱    → 坐标层：C.TP_W / C.TP_H / C.TP_DIRECTION / C.TP_SWAP_XY
--   点准了但界面不动  → UI 层：控件被更大的容器盖住 / 没绑 on_click
--
-- 注意：回调里的 x, y **已经是逻辑坐标**（airui 内部按显示旋变换算过），不要再转第二次。
function M.probe_touch(seconds)
    seconds = seconds or 3
    if is_pc() then return end

    local base = tp_stat.n
    tp_verbose = true

    sys.timerStart(function()
        tp_verbose = false
        local hits = tp_stat.n - base
        if hits == 0 then
            log.error(C.LOG_TAG, "触摸自检失败：" .. seconds .. "s 内没有任何触摸事件",
                "→ C.TP_USE_INT=true 时先确认 GPIO" .. (C.TP_INT_PIN or 51) .. " 是 INT",
                "→ 再看串口有没有 luat_tp/gt9xx 的报错与 i2c wait free")
        else
            log.info(C.LOG_TAG, "触摸自检通过：收到", hits, "次触摸事件")
        end
    end, seconds * 1000)
end

-- ==================== 刷新心跳（排查"画面不动"用）====================
-- 左上角画一个 24x24 方块，每 500ms 红 / 绿换一次。
--   方块在闪     → 刷新链路正常，问题在控件层
--   方块一动不动 → 帧没到屏上，再看 C.DEBUG_FPS 的 fps 日志定位在渲染还是写屏
function M.probe_heartbeat(seconds)
    seconds = seconds or 60
    if is_pc() then return end
    local K = require "ui_kit"

    local box = K.box(airui.screen, {
        x = 4, y = 4, w = 24, h = 24, color = 0xFF1744, radius = 6,
    })
    if not box then
        log.warn(C.LOG_TAG, "刷新心跳方块创建失败")
        return
    end

    local on, n = false, 0
    local limit = math.floor(seconds * 2)
    local timer
    timer = sys.timerLoopStart(function()
        on = not on
        n = n + 1
        K.setcolor(box, on and 0x00C853 or 0xFF1744, 255)
        if n >= limit then
            sys.timerStop(timer)
            K.hide(box, true)
            log.info(C.LOG_TAG, "刷新心跳结束，共", n, "拍")
        end
    end, 500)
end

return M
