--[[
@module  conf
@summary Air8607D 伺服驱动器「脉冲 + 方向」触摸屏控制 —— 参数配置
@version 1.0
@date    2026.11.26
@board   Air8607D（主控 Air1602）+ 10.1 寸 RGB 1024x600 + GT911 触摸

【相对 Air8607A 版本的移植差异】
依据：module/Air8607D/docs/AIR8607D_V0_202611161059(2).pdf（12 页原理图 Rev V0）
      与 https://docs.openluat.com/air8607d/air8607d-guide.html

  1. 主控 Air1603 → Air1602，GPIO 编号不同：
       方向输出  GPIO9  → GPIO57    （经板上 Q6→U14→Q9 开漏驱动 U10.2 DIR）
       触摸复位  GPIO14 → GPIO72    （TP1.1 TP_RST）
       触摸中断  GPIO51 不变        （TP1.4 WAKEUP）
       屏显示使能 GPIO15 不变       （J9.7 LCD_DISP）
       背光 PWM3 不变               （BL，进 U20 JW1160 背光升压 CTRL）
  2. 本板没有独立「LCD 供电使能」脚：LCD_3V3 由 U19(JW7809) 常开、
     AVDD/VGH/VGL 偏置常开，所以原来 Air8607A 的 GPIO17 已删除，
     conf.screen.pin_pwr 置 nil。
  3. 脉冲/方向不再需要外挂 6N137 光耦模块，板上已内置隔离开漏输出：
       Air8607D U10.6 PULSE  → 驱动器 PULSE-        （PWM1 / GPIO65）
       Air8607D U10.2 DIR    → 驱动器 SIGN- / DIR-  （GPIO57）
       Air8607D U10.8 GND5   → 24V 控制电源 0V
       驱动器共阳输入（如 PULHIP）各串 2k 接外部 +24V
     板上是「3904 → SN74LVC2G14 反相器 → 2N7002 开漏」三级整形，
     整体逻辑与原共阴极 6N137 接法一致：GPIO 高电平 = 灌电流 = 驱动器输入有效。
  4. RS-485 改为 U10.4/U10.5 圆口隔离 485：UART1 + 方向脚 GPIO64，
     接口供电使能 GPIO14 拉高打开（原 Air8607A 本轮未用 485，参数一并预置）。

驱动器需要先确认的参数（面板设置）：
  Pn001 = 0      位置控制模式
  Pn006 = 0/1    位置模式方向取反
  Pn007 = 3      外部脉冲指令形式 = 符号(方向)+脉冲
  Pn008 = 10000  电机旋转 1 圈的指令脉冲数
]]
local M = {}

-- ==================== 屏幕 ====================
M.screen = {
    w = 1024,
    h = 600,
    rotation = 0,
    pin_rst = 15,        -- J9.7 LCD_DISP（显示使能，本板无独立 RESET）
    pin_pwr = nil,       -- 本板无 LCD 供电使能脚，保持 nil
    backlight_pwm = 3,   -- 背光 PWM3（BL）
    backlight_freq = 1000,
    backlight_duty = 100,
    tp = { port = 1, pin_rst = 72, pin_int = 51 },  -- TP1: TP_RST / WAKEUP，I2C1 = GPIO38/39
    font_sizes = { 16, 20, 26 }, -- 界面用到的字号必须都在这里（hzfont 最小 16）
}

-- ==================== 脉冲输出：PWM1 / GPIO65 → U10.6 ====================
M.pulse = {
    pwm_ch           = 1,     -- PWM1 通道（Air1602 上对应 GPIO65，板上经 U15/Q1 开漏到 U10.6）
    duty             = 50,    -- 占空比 %
    duty_default     = 50,    -- 默认占空比 %（兼容旧字段）
    duty_min         = 1,
    duty_max         = 99,

    -- 频率与线性加减速
    freq_hz          = 50000, -- 匀速段（最高）脉冲频率 Hz
    freq_min_hz      = 1000,  -- 加速起点 / 减速终点频率 Hz（降到这个频率就压停）
    ramp_accel_ms    = 800,   -- 启动加速时长 ms：freq_min_hz 线性升到 freq_hz（0 = 关加速）
    ramp_decel_ms    = 800,   -- 结束减速时长 ms：freq_hz 线性降到 freq_min_hz（0 = 关减速）
    ramp_segments    = 10,    -- 加速段 / 减速段各分几档频率（档数越多曲线越平滑）

    -- 换段余量：每段都按 pnum 让硬件数满再换下一段，
    --   余量 = 标称时长 x (1000 + permille)/1000 + ms
    --   注意：余量这段时间里脉冲是停的，留太大减速会"动一下停一下"。
    ramp_step_margin_permille = 5, -- 换段余量千分比（5 = 0.5%）
    ramp_step_margin_ms       = 1, -- 换段余量固定毫秒

    -- 加减速按脉冲数自动排表：
    --   800ms 升频本身要吃 (1000+50000)/2*0.8 ≈ 20400 个脉冲，减速同理；
    --   所以目标个数 < 40800 时，加速/减速时长会按比例缩短，峰值频率也随之降低
    --   （形成一个升不到 freq_hz 的三角形）。想让 1 圈(10000)也升到 50kHz
    --   就把 ramp_accel_ms / ramp_decel_ms 调小，例如 150/150。
    --   每档时长 = ramp_xxx_ms / ramp_segments。

    period_us_min    = 5,     -- 一个脉冲的周期下限 5us（200kHz）
    period_us_max    = 2000,  -- 上限 2000us（500Hz）
    period_us_default = 100,  -- 默认 100us = 10kHz（10000脉冲/圈 => 60rpm）

    -- 脉冲输出只走 pwm.setup/start/stop 三个接口。
    -- 脉冲个数通过 pwm.setup 第 4 个参数（pnum）下发给硬件：
    --   个数 = 0 → 持续输出；个数 > 0 → PWM 外设发满自动停，无任何软件定时器。

    -- 停止（以及上电后未启动）时，让 PWM 以这个频率输出 0% 占空比 = 常量电平：
    -- 引脚始终由 PWM 外设持有，既不产生边沿，也不会悬空被 RGB 总线干扰。
    -- 注意：不要改成 gpio.setup(65) 拉低——那样之后 pwm.start 可能抢不回引脚，
    -- 表现为"日志正常、示波器没有任何波形"。
    park_freq = 100,

    -- 若某平台 PWM 通道需要显式复用到管脚，把 GPIO65 所在物理管脚号填这里
    pin              = nil,
    pin_func         = "PWM1",
    gpio             = 65,    -- 仅注释用（PWM 脚由外设接管，不需要 gpio.setup）
}

-- ==================== 方向输出：GPIO57 → U10.2 ====================
M.dir = {
    gpio     = 57,       -- Air8607D：DIR_CTR = GPIO57（经 U14/Q9 开漏到 U10.2）
    pin      = nil,      -- Air1602 固件按 GPIO 编号直接用 gpio 库，无需 pins.setup
    pin_func = "GPIO57",
}

-- ==================== 机械换算（只用于界面显示 rpm） ====================
M.servo = {
    pulses_per_rev = 10000, -- 必须与驱动器 Pn008 一致
}

-- ==================== 界面初始值 / 步进 ====================
M.ui = {
    count_default    = 10000,   -- 默认目标脉冲数（恒为正，方向由 GPIO57 决定）
    count_max        = 1000000, -- 目标脉冲数上限，发满即自动停止
    duty_step        = 5,       -- 占空比 +/- 步进
    period_step      = 5,       -- 周期 +/- 步进 us
    refresh_ms       = 200,     -- 状态刷新周期

    ramp_ms_step     = 100,     -- 界面上加减速时长的 +/- 步进 ms
    ramp_ms_min      = 0,       -- 加减速时长下限（0 = 关闭加减速）
    ramp_ms_max      = 3000,    -- 加减速时长上限
}

-- ==================== RS485 / Modbus（调试阶段已启用单项读取）====================
-- Air8607D：U10.4 = 485_1A、U10.5 = 485_1B，UART1 隔离 485；
--           485_EN = GPIO14（拉高打开接口供电），方向控制 = GPIO64（高=发送）
M.mb = {
    enable         = true,   -- 485 调试阶段先打开；验证通过后补完整业务
    uart_id        = 1,      -- Air8607D 隔离 485 走 UART1
    baud           = 57600,
    parity         = "none",
    stop_bits      = 1,
    slave          = 1,
    timeout        = 3000,  -- 等应答超时 ms（从发完帧算起）
    hi_word_first  = true,
    rs485_en_gpio  = 14,    -- 485 接口供电使能，拉高打开
    rs485_dir_gpio = 64,    -- 方向控制：高电平发送、低电平接收
    rs485_rx_level = 0,
}

return M
