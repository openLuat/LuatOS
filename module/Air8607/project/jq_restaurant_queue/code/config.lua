--[[
@module  config
@summary 餐厅取号叫号系统 · 全局配置（屏幕 / 主题 / 布局 / 业务参数）
@version 1.0.0
@usage
所有可调参数都收在本文件，改外观、改桌型、改过号规则只动这里：
  C.T        主题色板（深空蓝底 + 三种桌型强调色）
  C.LAYOUT   1024x600 横屏布局常量
  C.TYPES    三种桌型（A 小桌 / B 中桌 / C 大桌）
  C.SKIP_*   过号顺延规则
  C.DEMO     客流模拟开关（默认关闭，全部交互靠人工点按钮）

== 屏幕方向 ==
面板原生 1024x600（横屏），本工程直接按横屏排版，不做 airui.set_rotation。
触摸只做一次线性变换（C.TP_*），旋转交给 LVGL —— 两处都转就点不准。
]]

local C = {}

-- ==================== 屏幕 / 板级 ====================
-- air8607_10i：Air8607(Air1603) + 10 寸 1024x600 RGB 屏 + GT911 + PWM3 背光
C.BOARD_PROFILE  = "air8607_10i"
C.NATIVE_W       = 1024
C.NATIVE_H       = 600
C.SCREEN_W       = 1024
C.SCREEN_H       = 600
C.ROTATION       = 0             -- 横屏，不旋转
C.BACKLIGHT_DUTY = 90            -- PWM3 背光占空比 0~100

C.LOG_TAG = "queue"

-- ==================== 调试开关 ====================
-- 触摸自检：开着时启动后 3 秒内打印 airui 收到的触摸点，没收到会报 error。
-- 排查"点不动"先开它：一条都没有 = 驱动层；有点但位置离谱 = 坐标层；点准了不动 = UI 层。
C.DEBUG_TP    = false

-- 刷新统计：开着时打开 airui 的 fps 日志，并在左上角画一个 500ms 换色的心跳方块。
C.DEBUG_FPS   = false

-- 兜底整屏刷新：只在"确认局部刷新失效"时打开验证，非常慢，正式配置别开。
C.DEBUG_FULL_REFRESH = false

-- ==================== 字体 ====================
-- cache_size：字形缓存条数，界面字号档位越多越容易淘汰重绘，内存吃紧就调小
-- antialias ：1 = 抗锯齿（好看、光栅化慢）；0 = 点阵（快、小字发虚）
C.FONT = { size = 16, cache_size = 2048, antialias = 1 }

-- ==================== 触摸 ====================
-- 坐标系只有两层（本工程不旋转，链路最短）：
--   1) GT911 芯片：报自己量程的原始坐标
--   2) tp 驱动：按 C.TP_W / C.TP_H / C.TP_DIRECTION / C.TP_SWAP_XY 做一次变换
-- 横屏下 direction=0、swap_xy=0 即为恒等变换，逻辑坐标 == 面板坐标。
C.TP_W         = C.NATIVE_W
C.TP_H         = C.NATIVE_H
C.TP_DIRECTION = 0
C.TP_SWAP_XY   = 0

-- 触摸读取方式：true = INT(GPIO51) 下降沿中断，false = 20ms 定时轮询（不给 pin_int）。
--
-- == 本板默认必须用 INT，实测结论 ==
-- 用轮询跑这块板（bsp V1028）时，串口只有芯片探测日志，之后一条输入事件都没有：
--   I/gt9xx TP detect read product id:0x00313139   ← 芯片在，能读
--   D/airui device_bind_touch bind ...             ← 绑定成功
--   （此后再无任何 I/gt9xx ... 输出）
-- 关键证据是**缺了**驱动在轮询分支里必然打印的
--   I/gt9xx no INT pin, poll touch every 20ms
-- 说明那个 20ms 软定时器根本没建起来（启动阶段已经出现多次
-- "luat_timer_start: no free timer, create new"，定时器池吃紧）。
-- 同一块板、同一套 AirUI，jf_airui_showcase 用 INT(GPIO51/下降沿) 是正常的，
-- 所以这里默认走 INT。
--
-- 若你的固件把"无 INT 脚轮询"那条路径修好了（串口能看到上面那行 poll 日志），
-- 再把这里改 false 走轮询，好处是彻底绕开 GT911 INT 电平闩锁的坑。
C.TP_USE_INT   = true
C.TP_INT_PIN   = 51

-- ==================== 主题色（热情暖调）====================
-- 餐厅场景不要冷色。整体走"番茄红顶栏 + 奶油底 + 白卡片 + 金线"的餐厅招牌配色：
--   顶栏一整条番茄红拉住视觉，三种桌型用 琥珀 / 番茄 / 玫红 三种暖色区分，
--   正文用深可可色而不是纯黑（纯黑在奶油底上发脏）。
-- 亮色底还有个额外好处：脏区刷新只重绘浅色像素，比深底省一点渲染时间。
local T = {}
C.T = T

-- 底 / 面
T.BG        = 0xFFF1E2   -- 页面底：奶油暖橙
T.HEAD      = 0xE8452C   -- 顶栏：番茄红
T.HEAD_DK   = 0xC9341F   -- 顶栏深一档（按钮按下 / 描边）
T.GOLD      = 0xFFC94D   -- 顶栏下的金线
T.PEACH     = 0xFFE0D4   -- 红底上的次要文字
T.PANEL     = 0xFFFFFF   -- 卡片 / 面板
T.ROW       = 0xFFF7EE   -- 队列行底
T.CELL      = 0xFFFFFF   -- 号码格
T.CHIP      = 0xFFF3E6   -- 卡片里的小胶囊
T.LINE      = 0xF4E0CB   -- 分隔线
T.EDGE      = 0xF0D6BE   -- 描边

-- 字
T.TEXT      = 0x3B241A   -- 主文字（深可可）
T.SUB       = 0x8A6A57   -- 次要文字
T.DIM       = 0xB79A86   -- 弱文字
T.DIM2      = 0xD8C4B4   -- 更弱（空槽位）
T.ON        = 0xFFFFFF   -- 彩色底上的文字

-- 三种桌型（暖色三连：琥珀 → 番茄 → 玫红）
T.A         = 0xF59E0B
T.A2        = 0xB45309
T.B         = 0xE8452C
T.B2        = 0xC9341F
T.C         = 0xD6336C
T.C2        = 0x9F1239

-- 状态
T.OK        = 0x15803D   -- 在线 / 已入座
T.OK_BG     = 0xE9F7EF
T.OK_DOT    = 0x7CE8A8   -- 红顶栏上的在线点
T.WARN      = 0xC2410C   -- 过号 / 暂停
T.WARN_BG   = 0xFFEDD8   -- 提示条底
T.DANGER    = 0xC9341F
T.DANGER_BG = 0xFFE1D2
T.ROW_HL    = 0xFFF3E6   -- 叫号时卡片高亮底

-- 扫码卡（白卡纸）
T.PAPER      = 0xFFFFFF
T.PAPER_TXT  = 0x3B241A
T.PAPER_SUB  = 0x9A7E6C
T.PAPER_LINE = 0xF4E0CB
T.PAPER_NUM  = 0xE8452C
T.QR_FG      = 0x2B1A12

-- ==================== 布局（1024x600 横屏）====================
local L = {}
C.LAYOUT = L

L.HEADER_H   = 56

-- 左列：三种桌型的当前叫号卡
L.LEFT_X     = 14
L.LEFT_W     = 378
L.CARD_Y     = 58
L.CARD_H     = 140
L.CARD_GAP   = 10

-- 右上：扫码取号
L.QR_X       = 402
L.QR_Y       = 58
L.QR_W       = 608
L.QR_H       = 136

-- 右下：等待队列
L.QUEUE_X    = 402
L.QUEUE_Y    = 200
L.QUEUE_W    = 608
L.QUEUE_H    = 298

-- 底部：过号提示条 + 操作按钮
L.NOTICE_X   = 14
L.NOTICE_Y   = 504
L.NOTICE_W   = 996
L.NOTICE_H   = 32
L.BTN_Y      = 544
L.BTN_H      = 44

-- ==================== 桌型 ====================
-- key    号码前缀（也是屏幕上的大字母）
-- people 人数范围，显示在桌型徽标里
-- win    对应的取餐 / 叫号窗口
-- start  开机时的当前叫号序号（参考稿里 A028 / B012 / C006）
C.TYPES = {
    { key = "A", people = "1-2人", label = "小桌", win = 1, start = 28, color = T.A, color2 = T.A2 },
    { key = "B", people = "3-5人", label = "中桌", win = 2, start = 12, color = T.B, color2 = T.B2 },
    { key = "C", people = "5-8人", label = "大桌", win = 3, start = 6,  color = T.C, color2 = T.C2 },
}

-- ==================== 业务参数 ====================
C.SLOT        = 5     -- 每个桌型屏幕上显示几个待叫号
C.INIT_QUEUE  = 6     -- 开机初始排队数（参考稿 minQueue）
C.SKIP_AHEAD  = 3     -- 过号后顺延几桌

-- 过号与入座都是"人工判定"，没有超时自动处理：
--   入座 → 点卡片上的【确认入座】
--   过号 → 点卡片上的【过号顺延】，当前号插回队列第 SKIP_AHEAD+1 位后自动叫下一位
-- 不做定时自动过号，是因为现场节奏由店员掌握（客人打电话说马上到、老人慢一点等等），
-- 机器不该替人下判断。

-- 队列自动补充：true 时每次叫号后自动补到 INIT_QUEUE（参考稿的演示行为）。
-- 默认 false —— 队列只由"取号"按钮增长，叫完就空，人工测试时因果最清楚。
C.AUTO_REFILL = false

-- 客流模拟：true 时后台自动随机取号 / 叫号（参考稿的演示循环）。
-- 默认 false，完全交给人工点按钮。演示给客户看时再打开。
C.DEMO        = false
C.DEMO_TAKE_MS = { 7000, 13000 }
C.DEMO_CALL_MS = { 9000, 16000 }

-- ==================== 语音播报（TTS）====================
-- 叫号时用板上喇叭念出来。走 LuatOS 自带 TTS 引擎（固件启动日志里有
-- "task luat_tts" 就说明编进去了），不需要任何音频文件。
--
-- 链路：exaudio（负责 DAC / PA 上电与音量）→ TTS 合成 → 喇叭
-- 板级：Air1603 内置 DAC + HT6873 功放（PA 使能 = GPIO73 高电平）
C.TTS = {
    enable      = true,       -- 总开关；屏幕上的「声/静」按钮还可以临时静音
    vol         = 60,         -- 音量 0~100
    model       = "dac",      -- 本板是内置 DAC，不是 ES8311
    pa_ctrl     = 73,         -- 功放使能脚（AUDIOPA_EN）
    pa_on_level = 1,          -- 高电平使能
    dac_delay   = 6,          -- 上电后等 DAC 稳定的时间（x10ms，手册值）
    pa_delay    = 10,         -- 使能功放后等 PA 稳定的时间（x10ms）
    spell       = true,       -- 号码逐位念：A029 → "A 0 2 9"（读成编号而不是二十九）
    max_ms      = 15000,      -- 单条播报最长等待，超时强制打断，防止播报卡死队列
}

-- 播报/提示的统一话术尾巴。一条 = 号码 + 号， + 这句
--   屏幕：A029 号，请进店就餐啦
--   喇叭：A 0 2 9 号，请进店就餐啦
C.SAY_TAIL = "请进店就餐啦"

-- 一条叫号念几遍。现场嘈杂，默认念两遍（两遍之间留 300ms 停顿）
C.SAY_TIMES = 2

-- 需要换成真人录音 / 云 TTS 时，把这里指向自己的播放函数：function(text) ... end
-- 一旦设置，ui_tts 会优先调它，只把文本原样传进来。
C.SPEAK_HOOK = nil

return C
