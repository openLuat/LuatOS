--[[
@module  main
@summary 餐厅取号叫号系统 · 入口（LuatOS + AirUI，横屏 1024x600）
@version 1.0.0
@usage
硬件：Air8607（Air1603）+ 10 寸 1024x600 RGB 屏 + GT911 电容触摸 + PWM3 背光

界面与交互（详见 readme.md）：
  顶栏      品牌 / 在线状态 / 语音开关 / 时钟日期
  左列      三张桌型叫号卡：点卡片 = 叫下一位，"确认入座"胶囊单独可点
  右上      扫码取号卡（自绘二维码 + 在等桌数 / 预计等待 / 今日取号）
  右下      等待队列：A / B / C 三行 x 五格，队首高亮，过号号格描橙色
  底部      提示条 + 操作栏：取号 A/B/C · 叫号 A/B/C · 重呼 · 暂停

启动顺序（顺序错了会花屏 / 点不动）：
  1 上电时序：背光 0 占空比 → SD_EN → PA 关断 → I2C1 轮询模式
  2 屏幕初始化 → airui.init → hzfont → 横屏（不旋转）
  3 触摸初始化（横屏 direction=0）→ device_bind_touch
  4 业务数据 S.init() → 建界面 → 点亮背光 → 启动 1s 秒针任务
]]

PROJECT = "RESTAURANT_QUEUE"
VERSION = "1.0.0"

_G.sys = require "sys"

local C     = require "config"
local board = require "board"
local S     = require "store"

log.info(C.LOG_TAG, PROJECT, VERSION)

-- 看门狗：60 秒超时，3 秒喂一次（界面里没有长阻塞等待）
if wdt and wdt.init then
    wdt.init(60000)
    sys.timerLoopStart(wdt.feed, 3000)
end

local function boot()
    -- 1、板级：上电 → 屏幕 → AirUI → 触摸
    local ok, err = board.init()
    if not ok then
        log.error(C.LOG_TAG, "板级初始化失败", err)
        return
    end

    -- 2、业务数据：三种桌型的初始队列
    S.init()

    -- 3、界面
    local ui = require "ui_main"
    ui.build()

    -- 3.5、播报任务（只建任务，音频在第一次叫号时惰性初始化，
    --      避免开机阶段和触摸抢 i2c / 拉长启动时间）
    require("ui_tts").init()

    -- 4、首帧渲染完再点背光，避免开机花屏
    sys.wait(120)
    board.backlight_on()

    -- 5、排查用探针（默认都关闭，见 config.lua）
    if C.DEBUG_TP then
        board.probe_touch(3)
    end
    if C.DEBUG_FPS then
        board.probe_heartbeat(60)
    end

    -- 6、1s 任务（时钟 / 在线状态灯 / 统计兜底刷新）
    sys.taskInit(ui.run)

    -- 7、可选：客流模拟（config.C.DEMO = true 时才启动）
    ui.demo()

    log.info(C.LOG_TAG, "取号叫号系统启动完成",
        C.SCREEN_W .. "x" .. C.SCREEN_H,
        "初始在等", S.summary().waiting, "桌")
end

sys.taskInit(function()
    local ok, err = pcall(boot)
    if not ok then
        log.error(C.LOG_TAG, "启动异常", err)
    end
end)

sys.run()
