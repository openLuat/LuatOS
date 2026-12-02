--[[
@module  main
@summary Air8607D 伺服「脉冲 + 方向」触摸屏手动控制（10.1 寸 1024x600）
@version 1.0
@date    2026.11.26
@board   Air8607D（Air1602）+ 10.1 寸 RGB 1024x600 + GT911 触摸

【功能】
  屏幕上手动控制：
    - 方向输出 GPIO57：直接输出高电平 / 低电平（经板上 U14/Q9 开漏到 U10.2 DIR）
    - 脉冲 PWM1(GPIO65)：峰值 50kHz / 占空比恒 50%，带线性加减速（时长可在界面上用 -/+
      调，默认各 800ms）：启动后由 1kHz 线性升到 50kHz，结束前由 50kHz 线性降回 1kHz 后压停；
      脉冲个数由右侧键盘输入（0 = 连续输出，点"PWM停止"时才减速）。启动时按目标个数排出分段表，
      每段 = 一个频率 + 该段脉冲个数，逐段 pwm.setup(ch, 频率, 50, 该段个数) 交给硬件
      自己数、发满自停；换段时机在标称时长上再留 2% + 3ms 余量，保证换段时上一段
      一定已经发完，所以只会多几毫秒空档，绝不会截断丢脉冲。
    - 运行期间不允许再次启动，必须先点"PWM停止"（停止为先把频率线性降下来，
      再以 0% 占空比重配压停，不调 pwm.stop——它会释放引脚导致 RGB 总线串出假脉冲）
    - 右侧实时显示当前频率、转速估算、已运行时间、加速/匀速/减速阶段

【接线】Air8607D 已板载隔离开漏输出，不需要外挂 6N137 模块（U10 为 8 孔圆口 DIN-802）
  U10.6 PULSE → 驱动器 PULSE-
  U10.2 DIR   → 驱动器 SIGN- / DIR-
  U10.8 GND5  → 24V 控制电源 0V（隔离侧信号回流）
  驱动器共阳输入（如 PULHIP）各串 2k 接外部 +24V
  ※ 不要再用 P1 的 GND 代替 GND5；两侧不共地
  ※ 上电/下载/复位前先让伺服保持未使能，确认无意外脉冲

【与 Air8607A 版本的差异】
  · 主控 Air1603 → Air1602：方向 GPIO9→GPIO57、触摸复位 GPIO14→GPIO72（详见 conf.lua）
  · 本板无 LCD 供电使能脚，pin_pwr 已删除；LCD_DISP 仍是 GPIO15、背光仍是 PWM3
  · 脉冲/方向输出由板载开漏电路完成，逻辑极性不变（GPIO 高 = 驱动器输入导通）

【启动顺序】
  供电/背光压灭 → 显示初始化 → airui 初始化 + 字体 → servo_pulse 初始化 →
  搭界面 → 触摸初始化 → 状态刷新任务 → 点亮背光
]]
PROJECT = "servo_ui"
VERSION = "1.0.0"



local conf = require "conf"
local exd = require "exd_air8607d_rgb"
local pulse = require "servo_pulse"
local mb = require "servo_modbus"
local ui = require "ui"

local S = conf.screen

-- ==================== 上电时序 ====================
local function power_on()
    -- 背光 PWM 先给 0 占空比，UI 就绪后再点亮，避免上电花屏
    log.info("main", string.format("call pwm.setup(%d, %d, %d) -- 背光: 通道, 频率Hz, 占空比%%",
        S.backlight_pwm, S.backlight_freq, 0))
    pwm.setup(S.backlight_pwm, S.backlight_freq, 0)
    log.info("main", string.format("call pwm.start(%d) -- 背光通道", S.backlight_pwm))
    pwm.start(S.backlight_pwm)

    -- Air8607D 没有独立的 LCD 供电使能脚，pin_pwr 为 nil 时跳过
    if S.pin_pwr then
        gpio.setup(S.pin_pwr, 0)   -- LCD 供电使能（低有效）
    end
    gpio.setup(S.pin_rst, 1)       -- LCD_DISP 显示使能

    pcall(i2c.setup, 1, i2c.FAST)  -- GT911 走 I2C1（GPIO38/39）
    sys.wait(100)
end

local function backlight_on()
    log.info("main", string.format("call pwm.setup(%d, %d, %d) -- 背光: 通道, 频率Hz, 占空比%%",
        S.backlight_pwm, S.backlight_freq, S.backlight_duty))
    if pwm.setup(S.backlight_pwm, S.backlight_freq, S.backlight_duty) then
        log.info("main", string.format("call pwm.start(%d) -- 背光通道", S.backlight_pwm))
        pwm.start(S.backlight_pwm)
        log.info("main", "背光已点亮")
    else
        log.error("main", "背光 PWM 初始化失败，请确认 PWM 通道")
    end
end

-- ==================== 触摸 ====================
local function touch_init()
    local dev = tp.init("gt911", {
        port = S.tp.port,
        pin_rst = S.tp.pin_rst,
        pin_int = S.tp.pin_int,
        int_type = tp.FALLING,
        w = S.w,
        h = S.h,
    })
    if dev then
        airui.device_bind_touch(dev)
        log.info("main", "GT911 触摸初始化完成")
        return true
    end
    log.error("main", "触摸初始化失败，按钮将无法点击")
    return false
end

-- ==================== 主流程 ====================
sys.taskInit(function()
    power_on()

    -- 先把脉冲脚/方向脚压成确定的电平，再做显示初始化：
    -- 显示一启动，50MHz 的 RGB 总线就是强干扰源，脉冲脚悬空时容易被串成假脉冲
    local okp, err = pcall(pulse.init)
    if not okp then
        log.error("main", "脉冲/方向初始化失败", tostring(err))
    end

    -- 485 Modbus 调试：初始化失败也不阻断界面，按钮里会重试
    local okm, mberr = pcall(mb.init)
    if not okm then
        log.error("main", "485 Modbus 初始化失败", tostring(mberr))
    end

    local ok, info = exd.setup({ pin_rst = S.pin_rst })
    if not ok then
        log.error("main", "显示初始化失败", info)
        return
    end
    log.info("main", "显示初始化完成", info.backend, info.w, info.h)
    if info.backend ~= "display" then
        log.warn("main", "固件缺少 display 核心库（当前走旧 lcd 后端），建议升级 Air1602 固件")
    end

    if not airui.init(S.w, S.h) then
        log.error("main", "airui.init 失败")
        return
    end
    airui.set_rotation(S.rotation or 0)
    -- 界面用到的字号必须逐个加载，漏了不会报错，只会渲染出方框
    for _, sz in ipairs(S.font_sizes) do
        airui.font_load({ type = "hzfont", size = sz, cache_size = 1024, antialias = 1 })
    end

    ui.build()
    touch_init()
    ui.run()

    backlight_on()
    log.info("main", "伺服手动控制界面已就绪")
end)



-- 原始 Air8607A 工程里的 pwm_app.lua 是 Air8000 PWM 演示代码（PWM4/GPIO21），
-- 与本工程的 PWM1 脉冲输出通道冲突，移植时未带入。
-- 需要单独验证 PWM 接口时，另建目录运行。

sys.run()
