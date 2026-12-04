--[[
@module  ui_main
@summary 餐厅取号叫号系统 · 主界面（1024x600 横屏）
@version 1.0.0
@usage
main.lua 在板级初始化完成后调用：
    require("ui_main").build()   -- 只建控件，不做业务
    sys.taskInit(require("ui_main").run)  -- 1s 秒针任务

=== 布局（1024x600）===
  [0..56]        顶栏：品牌 / 在线状态 / 播报开关 / 时钟日期
  [58..498]      主体
      左 14..392 三张桌型叫号卡（A 小桌 / B 中桌 / C 大桌），点卡片 = 叫下一位
      右 402..1010
          58..194   扫码取号卡（自绘二维码 + 在等 / 预计 / 今日取号）
          200..498  等待队列（三行 x 五格，队首高亮，过号号格描橙色）
  [504..536]     过号 / 播报提示条
  [544..588]     操作栏：取号 A/B/C · 叫号 A/B/C · 重呼 · 暂停

=== 三条交互约定 ===
1) 点叫号卡 = 叫该桌型的下一位。卡片右侧两个大按钮是**独立点击区**：
     【确认入座】顾客到店，点一次变绿"已入座"
     【过号顺延】客人没来，点一次 → 当前号顺延 SKIP_AHEAD 桌，同时叫下一位
   按钮做成 90x54、字号 16，手指点得准；卡面上不再显示窗口号（只用于"请到 N 号窗"提示）。
   入座和过号全部人工判定，没有任何"叫号 N 秒后自动过号"的定时逻辑。
2) 播报话术统一为"A029 号，请进店就餐啦"（config.C.SAY_TAIL 可改尾巴），
   喇叭把号码逐位念成"A 0 2 9 号，请进店就餐啦"。
3) 所有按钮回调都包一层 function() ... end，不要把带参函数直接挂给 on_click
   （LVGL 会把组件自身当第一个参数传进来）；只刷"变了的那几个控件"。
]]

local C   = require "config"
local K   = require "ui_kit"
local S   = require "store"
local QR  = require "ui_qr"
local TTS = require "ui_tts"

local M = {}
local T = C.T
local W, H = C.SCREEN_W, C.SCREEN_H
local L = C.LAYOUT

-- ==================== 控件引用 ====================
local root
local lblClock, lblDate, lblStatus, dotStatus, btnSound

-- cards[i] 一张叫号卡的全部零件
local cards = {}
-- rows[i]  一行等待队列（含 SLOT 个号码格）
local rows = {}

local lblWait, lblEta, lblToday, lblQueueTotal

local noticeBox, noticeIcon, noticeIconLbl, noticeText

local btnTake, btnCall, btnRehear, btnPause

-- ==================== 运行时状态 ====================
local soundOn = true
local noticeSeq = 0
local blinkOn = false
local pulseTimer = {}     -- [i] = 卡片脉冲定时器 id

local DEFAULT_NOTICE = string.format(
    "入座与过号都由店员在屏幕上确认 · 过号顺延 %d 桌后重新叫号",
    C.SKIP_AHEAD)

-- 统一话术：一条播报 = "A029 号，请进店就餐啦"
-- 屏幕用原名（A029），喇叭用逐位念法（A 0 2 9），两句尾巴都取 config 里的 SAY_TAIL
local SAY_TAIL = C.SAY_TAIL or "请进店就餐啦"

local function say_screen(no)
    return string.format("%s 号，%s", no, SAY_TAIL)
end

local function say_voice(no)
    return string.format("%s 号，%s", TTS.spell_no(no), SAY_TAIL)
end

-- 三种桌型色，索引与 S.types 一致
local function tint(i)
    local cfg = C.TYPES[i]
    return cfg and cfg.color or T.A
end

-- ==================== 提示条 ====================
--[[设置底部提示条
@param string text 正文
@param table|nil opt { fg, bg, icon, hold=毫秒后恢复默认文案 }
]]
local function set_notice(text, opt)
    opt = opt or {}
    noticeSeq = noticeSeq + 1
    local mine = noticeSeq
    local fg = opt.fg or T.WARN
    local bg = opt.bg or T.WARN_BG
    local icon = opt.icon or T.HEAD

    K.settxt(noticeText, text)
    K.setcolor(noticeText, fg)
    K.setcolor(noticeBox, bg, 255)
    K.setcolor(noticeIcon, icon, 255)
    K.setcolor(noticeIconLbl, bg)

    if opt.hold then
        sys.timerStart(function()
            if noticeSeq ~= mine then return end
            set_notice(DEFAULT_NOTICE, { fg = T.WARN, bg = T.WARN_BG, icon = T.HEAD })
        end, opt.hold)
    end
end

--[[播报：屏幕横幅 + 喇叭 TTS
C.SPEAK_HOOK 优先级最高（接了真人声 / 云 TTS 时用），否则走板上 TTS。
默认念 C.SAY_TIMES 遍（=2），叫号现场嘈杂，一遍经常听不清。]]
local function announce(text, times)
    log.info(C.LOG_TAG, "播报", text, "遍数", times or C.SAY_TIMES or 1)
    if not soundOn then return end
    times = times or C.SAY_TIMES or 1
    local hook = C.SPEAK_HOOK
    if type(hook) == "function" then
        for _ = 1, times do
            local ok, err = pcall(hook, text)
            if not ok then
                log.warn(C.LOG_TAG, "播报钩子异常", err)
                break
            end
        end
        return
    end
    TTS.say(text, times)
end

-- ==================== 动效 ====================
--[[叫号时卡片高亮脉冲：描边 + 号码色 + 底色交替 3 轮（约 540ms）
只重绘这张卡，不铺全屏蒙层 —— 全屏容器默认可点，会吃掉点击。]]
local function pulse_card(i)
    local c = cards[i]
    if not c then return end
    local color, dark = tint(i), C.TYPES[i].color2
    if pulseTimer[i] then
        sys.timerStop(pulseTimer[i])
        pulseTimer[i] = nil
    end
    local step = 0
    pulseTimer[i] = sys.timerLoopStart(function()
        step = step + 1
        if step > 5 then
            sys.timerStop(pulseTimer[i])
            pulseTimer[i] = nil
            K.border(c.box, T.EDGE, 1)
            K.setcolor(c.box, T.PANEL, 255)
            K.setcolor(c.num, S.paused and T.DIM or dark)
            return
        end
        if step % 2 == 1 then
            -- 亮：桌型色描边 + 暖底 + 亮色号码
            K.border(c.box, color, 2)
            K.setcolor(c.box, T.ROW_HL, 255)
            K.setcolor(c.num, color)
        else
            K.border(c.box, T.EDGE, 1)
            K.setcolor(c.box, T.PANEL, 255)
            K.setcolor(c.num, dark)
        end
    end, 90)
end

--[[取号时整行队列闪一下描边]]
local function pulse_row(i)
    local r = rows[i]
    if not r then return end
    K.border(r.box, tint(i), 2)
    sys.timerStart(function()
        K.border(r.box, T.ROW, 0)
    end, 260)
end

-- ==================== 顶栏 ====================
-- 一整条番茄红拉视觉，白底红字的圆角 logo，底部压一条金线。
-- 红底上的所有文字都用白 / 浅桃色，不用深色。
local function build_header()
    local hd = K.box(root, { x = 0, y = 0, w = W, h = L.HEADER_H, color = T.HEAD })

    -- 白底红字 logo
    local logo = K.box(hd, { x = 18, y = 11, w = 34, h = 34, color = T.PANEL, radius = 10 })
    K.text_mid(logo, {
        x = 0, y = 0, w = 34, h = 34, text = "合", size = 20,
        color = T.HEAD, align = airui.TEXT_ALIGN_CENTER,
    })
    K.text(hd, { x = 62, y = 8, w = 300, h = 24, text = "合宙小馆", size = 18, color = T.ON })
    K.text(hd, {
        x = 64, y = 33, w = 320, h = 16, text = "HEZHOU BISTRO · 智慧取号叫号",
        size = 12, color = T.PEACH,
    })

    dotStatus = K.box(hd, { x = 396, y = 24, w = 9, h = 9, color = T.OK_DOT, radius = 5 })
    lblStatus = K.text(hd, {
        x = 412, y = 18, w = 380, h = 20, text = "系统在线 · 队列实时同步",
        size = 14, color = T.PEACH,
    })

    -- 半透明白色胶囊：红底上不用描边，靠 bg_opa 做出"磨砂"感
    btnSound = K.btn(hd, {
        x = 836, y = 11, w = 34, h = 34, text = "声", size = 16,
        bg = T.ON, opa = 46, fg = T.ON, radius = 17,
        pressed = T.HEAD_DK, pressed_fg = T.ON,
        on_click = function() M.toggle_sound() end,
    })

    lblClock = K.text(hd, {
        x = 880, y = 6, w = 128, h = 30, text = "--:--:--", size = 22,
        color = T.ON, align = airui.TEXT_ALIGN_RIGHT,
    })
    lblDate = K.text(hd, {
        x = 880, y = 34, w = 128, h = 16, text = "", size = 12,
        color = T.PEACH, align = airui.TEXT_ALIGN_RIGHT,
    })

    K.box(hd, { x = 0, y = L.HEADER_H - 3, w = W, h = 3, color = T.GOLD })
end

-- ==================== 左列：三张叫号卡 ====================
local function build_cards()
    for i = 1, #C.TYPES do
        local cfg = C.TYPES[i]
        local y = L.CARD_Y + (i - 1) * (L.CARD_H + L.CARD_GAP)

        -- 整张卡可点 = 叫下一位
        local box = K.box(root, {
            x = L.LEFT_X, y = y, w = L.LEFT_W, h = L.CARD_H,
            color = T.PANEL, radius = 18, border = T.EDGE, border_w = 1,
            on_click = function() M.on_call(i) end,
        })

        -- 左上弱光斑（参考稿 ::after 的径向高光）：6% 不透明的大圆
        -- 必须完全落在卡片内容区内（378-2 边框 = 376 宽、140-2 = 138 高），
        -- 一旦越界 1px，LVGL 就认为容器"内容可滚动"，会给卡片画出滚动条。
        local glow = K.box(box, {
            x = 238, y = 0, w = 136, h = 136, radius = 68, color = cfg.color, opa = 20,
        })

        -- 左侧竖色条（参考稿 ::before）
        local accent = K.box(box, {
            x = 0, y = 16, w = 4, h = L.CARD_H - 32, color = cfg.color, radius = 2,
        })

        -- 桌型徽标：大字母 + 人数（彩色底上白字）
        local badge = K.box(box, {
            x = 12, y = 14, w = 62, h = L.CARD_H - 28, color = cfg.color, radius = 14,
        })
        K.text_mid(badge, {
            x = 0, y = 8, w = 62, h = 44, text = cfg.key, size = 30,
            color = T.ON, align = airui.TEXT_ALIGN_CENTER,
        })
        K.text_mid(badge, {
            x = 0, y = 56, w = 62, h = 18, text = cfg.people, size = 12,
            color = T.ON, align = airui.TEXT_ALIGN_CENTER,
        })

        K.text(box, { x = 88, y = 12, w = 180, h = 16, text = "当前叫号", size = 12, color = T.DIM })

        -- 号码：本屏视觉主体，用深一档的桌型色，白底上不刺眼又有分量
        local num = K.text_mid(box, {
            x = 84, y = 28, w = 196, h = 62, text = "--", size = 44, color = cfg.color2,
        })

        -- 确认入座（独立点击区，不会被整卡叫号吃掉）
        -- 右侧只留这两个动作按钮，做得足够大（90x54）才好按：
        -- 内容区 376x138，x 282..372、y 14..128，四边都留了余量，不会触发滚动条。
        local seatBox = K.box(box, {
            x = 282, y = 14, w = 90, h = 54, color = T.CHIP, radius = 12,
            border = T.EDGE, border_w = 1,
            on_click = function() M.on_seat(i) end,
        })
        -- 有 1px 边框时内容区只有 88x52，label 必须比胶囊小 2，否则越界 → 滚动条
        local seatLbl = K.text_mid(seatBox, {
            x = 0, y = 0, w = 88, h = 52, text = "确认入座", size = 16,
            color = T.SUB, align = airui.TEXT_ALIGN_CENTER,
        })

        -- 过号顺延（手动）：客人没来，店员点这里把当前号顺延 SKIP_AHEAD 桌并叫下一位
        local skipBox = K.box(box, {
            x = 282, y = 74, w = 90, h = 54, color = T.DANGER_BG, radius = 12,
            border = T.DANGER, border_w = 1,
            on_click = function() M.on_skip(i) end,
        })
        local skipLbl = K.text_mid(skipBox, {
            x = 0, y = 0, w = 88, h = 52, text = "过号顺延", size = 16,
            color = T.DANGER, align = airui.TEXT_ALIGN_CENTER,
        })

        local info = K.text(box, {
            x = 88, y = 96, w = 186, h = 18, text = "", size = 12, color = T.SUB,
        })
        K.text(box, {
            x = 88, y = 118, w = 186, h = 16, text = "点此叫号", size = 12,
            color = T.DIM2, align = airui.TEXT_ALIGN_LEFT,
        })

        -- 装饰容器会吃掉点击，全部补上同一个回调
        local call = function() M.on_call(i) end
        K.hit(glow, call)
        K.hit(accent, call)
        K.hit(badge, call)

        cards[i] = {
            box = box, badge = badge, num = num,
            seatBox = seatBox, seatLbl = seatLbl,
            skipBox = skipBox, skipLbl = skipLbl,
            info = info,
        }
    end
end

-- ==================== 右上：扫码取号 ====================
local function build_qr_panel()
    local p = K.box(root, {
        x = L.QR_X, y = L.QR_Y, w = L.QR_W, h = L.QR_H,
        color = T.PAPER, radius = 20, border = T.EDGE, border_w = 1,
    })

    -- 二维码：纯 rect 图元，白底 + 21x21 模块 + 三个定位角
    local qb = K.box(p, { x = 10, y = 10, w = 116, h = 116, color = T.PANEL, radius = 10 })
    local items, total = QR.build({ n = 21, module = 4, fg = T.QR_FG, bg = 0xFFFFFF })
    airui.shape({ parent = qb, x = 16, y = 16, w = total, h = total, items = items })
    -- 中心 logo（盖在留白上，遮住中间几格）
    local logo = K.box(qb, { x = 46, y = 46, w = 24, h = 24, color = T.HEAD, radius = 12 })
    K.text_mid(logo, {
        x = 0, y = 0, w = 24, h = 24, text = "取", size = 12,
        color = T.ON, align = airui.TEXT_ALIGN_CENTER,
    })

    K.text(p, { x = 146, y = 20, w = 320, h = 34, text = "扫码取号", size = 26, color = T.HEAD })
    K.text(p, {
        x = 148, y = 56, w = 440, h = 18,
        text = "微信 / 支付宝扫一扫 · A 小桌 · B 中桌 · C 大桌",
        size = 12, color = T.PAPER_SUB,
    })

    -- 三段统计：在等桌数 / 预计等待 / 今日取号
    lblWait = K.text(p, { x = 146, y = 80, w = 60, h = 30, text = "0", size = 22, color = T.PAPER_NUM })
    K.text(p, { x = 206, y = 88, w = 70, h = 16, text = "桌在等", size = 12, color = T.PAPER_SUB })

    K.box(p, { x = 288, y = 82, w = 1, h = 30, color = T.PAPER_LINE })

    lblEta = K.text(p, { x = 300, y = 80, w = 60, h = 30, text = "0", size = 22, color = T.PAPER_NUM })
    K.text(p, { x = 360, y = 88, w = 70, h = 16, text = "分钟", size = 12, color = T.PAPER_SUB })

    K.box(p, { x = 436, y = 82, w = 1, h = 30, color = T.PAPER_LINE })

    lblToday = K.text(p, { x = 448, y = 80, w = 60, h = 30, text = "0", size = 22, color = T.PAPER_NUM })
    K.text(p, { x = 508, y = 88, w = 80, h = 16, text = "号已取", size = 12, color = T.PAPER_SUB })
end

-- ==================== 右下：等待队列 ====================
local function build_rows()
    local panel = K.box(root, {
        x = L.QUEUE_X, y = L.QUEUE_Y, w = L.QUEUE_W, h = L.QUEUE_H,
        color = T.PANEL, radius = 20, border = T.EDGE, border_w = 1,
    })

    K.box(panel, { x = 14, y = 13, w = 4, h = 16, color = T.HEAD, radius = 2 })
    K.text(panel, { x = 26, y = 8, w = 140, h = 24, text = "等待队列", size = 16, color = T.TEXT })

    -- 图例：三个小色块 + 桌型字母
    for i = 1, #C.TYPES do
        local cfg = C.TYPES[i]
        local x = 150 + (i - 1) * 46
        K.box(panel, { x = x, y = 17, w = 7, h = 7, color = cfg.color, radius = 2 })
        K.text(panel, { x = x + 11, y = 9, w = 22, h = 20, text = cfg.key, size = 12, color = T.DIM })
    end

    lblQueueTotal = K.text(panel, {
        x = 280, y = 10, w = 286, h = 20, text = "", size = 12,
        color = T.DIM, align = airui.TEXT_ALIGN_RIGHT,
    })

    for i = 1, #C.TYPES do
        local cfg = C.TYPES[i]
        local y = 40 + (i - 1) * 84

        local row = K.box(panel, {
            x = 14, y = y, w = 580, h = 76, color = T.ROW, radius = 14,
            border = T.ROW, border_w = 0,
        })
        K.box(row, { x = 0, y = 12, w = 3, h = 52, color = cfg.color, radius = 2 })
        K.text_mid(row, {
            x = 6, y = 6, w = 56, h = 32, text = cfg.key, size = 22,
            color = cfg.color2, align = airui.TEXT_ALIGN_CENTER,
        })
        K.text_mid(row, {
            x = 6, y = 40, w = 56, h = 18, text = cfg.people, size = 12,
            color = T.DIM, align = airui.TEXT_ALIGN_CENTER,
        })

        local items = {}
        for k = 1, C.SLOT do
            local ib = K.box(row, {
                x = 70 + (k - 1) * 103, y = 10, w = 96, h = 56,
                color = T.CELL, radius = 12, border = T.EDGE, border_w = 1,
            })
            local il = K.text_mid(ib, {
                x = 0, y = 0, w = 94, h = 54, text = "-", size = 22,
                color = T.DIM2, align = airui.TEXT_ALIGN_CENTER,
            })
            items[k] = { box = ib, lbl = il }
        end
        rows[i] = { box = row, items = items }
    end
end

-- ==================== 底部：提示条 + 操作栏 ====================
local function build_footer()
    noticeBox = K.box(root, {
        x = L.NOTICE_X, y = L.NOTICE_Y, w = L.NOTICE_W, h = L.NOTICE_H,
        color = T.WARN_BG, radius = 8,
    })
    noticeIcon = K.box(noticeBox, { x = 12, y = 8, w = 16, h = 16, color = T.WARN, radius = 4 })
    noticeIconLbl = K.text_mid(noticeIcon, {
        x = 0, y = 0, w = 16, h = 16, text = "!", size = 12,
        color = T.WARN_BG, align = airui.TEXT_ALIGN_CENTER,
    })
    noticeText = K.text_mid(noticeBox, {
        x = 38, y = 0, w = 942, h = L.NOTICE_H, text = DEFAULT_NOTICE,
        size = 14, color = T.WARN,
    })

    -- 取号组：奶油底 + 桌型色描边，轻一点
    btnTake = {}
    for i = 1, #C.TYPES do
        local cfg = C.TYPES[i]
        btnTake[i] = K.btn(root, {
            x = 14 + (i - 1) * 112, y = L.BTN_Y, w = 104, h = L.BTN_H,
            text = "取号 " .. cfg.key, size = 16,
            bg = T.CHIP, fg = cfg.color2,
            border = cfg.color, border_w = 2,
            pressed = cfg.color, pressed_fg = T.ON,
            on_click = function() M.on_take(i) end,
        })
    end

    -- 叫号组：实心桌型色，是本屏的主操作
    btnCall = {}
    for i = 1, #C.TYPES do
        local cfg = C.TYPES[i]
        btnCall[i] = K.btn(root, {
            x = 356 + (i - 1) * 112, y = L.BTN_Y, w = 104, h = L.BTN_H,
            text = "叫号 " .. cfg.key, size = 16,
            bg = cfg.color, fg = T.ON, pressed = cfg.color2, pressed_fg = T.ON,
            on_click = function() M.on_call(i) end,
        })
    end

    btnRehear = K.btn(root, {
        x = 700, y = L.BTN_Y, w = 140, h = L.BTN_H, text = "重 呼", size = 16,
        bg = T.PANEL, fg = T.HEAD, border = T.HEAD, border_w = 2,
        pressed = T.HEAD, pressed_fg = T.ON,
        on_click = function() M.on_rehear() end,
    })

    btnPause = K.btn(root, {
        x = 848, y = L.BTN_Y, w = 162, h = L.BTN_H, text = "暂停叫号", size = 16,
        bg = T.CHIP, fg = T.WARN, border = T.WARN, border_w = 2,
        pressed = T.WARN, pressed_fg = T.ON,
        on_click = function() M.toggle_pause() end,
    })
end

-- ==================== 刷新 ====================
--[[刷新一张叫号卡的静态部分（号码 / 统计 / 入座胶囊）]]
local function refresh_card(i)
    local t = S.types[i]
    local c = cards[i]
    if not t or not c then return end

    K.settxt(c.num, t.current and t.current.no or "--")
    K.settxt(c.info, string.format("等待 %d 桌 · 已叫 %d 次", #t.queue, t.called))

    if t.current and t.current.seated then
        K.settxt(c.seatLbl, "已入座")
        K.setcolor(c.seatLbl, T.OK)
        K.setcolor(c.seatBox, T.OK_BG, 255)
        K.border(c.seatBox, T.OK, 1)
    else
        K.settxt(c.seatLbl, "确认入座")
        K.setcolor(c.seatLbl, T.SUB)
        K.setcolor(c.seatBox, T.CHIP, 255)
        K.border(c.seatBox, T.EDGE, 1)
    end
    if pulseTimer[i] == nil then
        K.setcolor(c.num, S.paused and T.DIM or C.TYPES[i].color2)
    end
end

--[[刷新"过号顺延"胶囊：暂停时置灰，提示当前点不动]]
local function refresh_skip(i)
    local c = cards[i]
    if not c then return end
    if S.paused then
        K.setcolor(c.skipLbl, T.DIM2)
        K.setcolor(c.skipBox, T.CHIP, 255)
        K.border(c.skipBox, T.EDGE, 1)
    else
        K.setcolor(c.skipLbl, T.DANGER)
        K.setcolor(c.skipBox, T.DANGER_BG, 255)
        K.border(c.skipBox, T.DANGER, 1)
    end
end

--[[刷新一行等待队列]]
local function refresh_queue(i)
    local t = S.types[i]
    local r = rows[i]
    if not t or not r then return end
    local color = tint(i)

    for k = 1, C.SLOT do
        local cell = r.items[k]
        local q = t.queue[k]
        if q then
            K.settxt(cell.lbl, q.no)
            if k == 1 then
                -- 队首：实心桌型色，下一张要叫的就是它
                K.setcolor(cell.box, color, 255)
                K.setcolor(cell.lbl, T.ON)
                K.border(cell.box, color, 1)
            elseif q.skipped then
                -- 过号顺延回来的号：暖橙底 + 深橙字
                K.setcolor(cell.box, 0xFFE9D5, 255)
                K.setcolor(cell.lbl, T.A2)
                K.border(cell.box, T.A, 1)
            else
                K.setcolor(cell.box, T.CELL, 255)
                K.setcolor(cell.lbl, T.SUB)
                K.border(cell.box, T.EDGE, 1)
            end
        else
            K.settxt(cell.lbl, "-")
            K.setcolor(cell.box, 0xFFFBF5, 255)
            K.setcolor(cell.lbl, T.DIM2)
            K.border(cell.box, T.EDGE, 1)
        end
    end
end

--[[刷新右上扫码卡的三个统计 + 队列抬头汇总]]
local function refresh_stats()
    local s = S.summary()
    K.settxt(lblWait, tostring(s.waiting))
    K.settxt(lblEta, tostring(s.eta))
    K.settxt(lblToday, tostring(s.taken))
    K.settxt(lblQueueTotal, string.format("共 %d 桌在等 · 已叫 %d 次 · 过号 %d",
        s.waiting, s.called, s.skipped))
end

-- ==================== 时钟 ====================
local WEEK = { "周日", "周一", "周二", "周三", "周四", "周五", "周六" }

local function update_clock()
    local ok, t = pcall(os.date, "*t")
    if ok and type(t) == "table" and t.hour then
        K.settxt(lblClock, string.format("%02d:%02d:%02d", t.hour or 0, t.min or 0, t.sec or 0))
        K.settxt(lblDate, string.format("%02d-%02d %s", t.month or 1, t.day or 1,
            WEEK[t.wday or 1] or ""))
    else
        K.settxt(lblClock, "--:--:--")
        K.settxt(lblDate, "")
    end
end

-- ==================== 暂停状态 ====================
local function apply_pause()
    local on = S.paused
    K.settxt(btnPause, on and "恢复叫号" or "暂停叫号")
    K.setstyle(btnPause, K.btn_style({
        bg = on and T.WARN or T.CHIP,
        fg = on and T.ON or T.WARN,
        border = T.WARN, border_w = 2, radius = 12,
        pressed = on and T.WARN or T.DANGER_BG, pressed_fg = on and T.ON or T.WARN,
    }), on and "on" or "off")

    K.settxt(lblStatus, on and "叫号已暂停 · 点右下角恢复" or "系统在线 · 队列实时同步")
    K.setcolor(lblStatus, on and T.GOLD or T.PEACH)
    K.setcolor(dotStatus, on and T.GOLD or T.OK_DOT, 255)

    for i = 1, #S.types do
        local c = cards[i]
        if c and pulseTimer[i] == nil then
            K.setcolor(c.num, on and T.DIM or C.TYPES[i].color2)
        end
        refresh_skip(i)
    end
end

-- ==================== 业务回调 ====================
--[[取号：模拟顾客扫码取号]]
function M.on_take(i)
    local cfg = C.TYPES[i]
    if not cfg then return end
    local t = S.types[i]
    local no = S.take(cfg.key)
    if not no then return end

    refresh_queue(i)
    refresh_card(i)
    refresh_stats()
    pulse_row(i)

    local ahead = #t.queue - 1
    if ahead < 0 then ahead = 0 end
    set_notice(string.format("取号成功 %s · 前方还有 %d 桌等待", no, ahead),
        { fg = T.ON, bg = cfg.color, icon = T.ON, hold = 4000 })
    log.info(C.LOG_TAG, "取号", no, "前方", ahead, "桌")
end

--[[叫号：点叫号卡或底部叫号按钮]]
function M.on_call(i)
    local cfg = C.TYPES[i]
    if not cfg then return end

    local no, err = S.call(cfg.key)
    if not no then
        if err == "paused" then
            set_notice("叫号已暂停 · 请先点右下角【恢复叫号】",
                { fg = T.DANGER, bg = T.DANGER_BG, icon = T.DANGER, hold = 2500 })
        else
            set_notice(cfg.key .. " 桌队列已空 · 请先点【取号 " .. cfg.key .. "】",
                { fg = T.DANGER, bg = T.DANGER_BG, icon = T.DANGER, hold = 2500 })
        end
        return
    end

    refresh_card(i)
    refresh_queue(i)
    refresh_stats()
    pulse_card(i)

    -- 整条提示栏铺满桌型色 + 喇叭念同一句话
    set_notice(say_screen(no), { fg = T.ON, bg = cfg.color, icon = T.ON, hold = 6000 })
    announce(say_voice(no))
    log.info(C.LOG_TAG, "叫号", no, "窗口", cfg.win)
end

--[[过号顺延：客人没来，店员点这里确认
当前号插回队列第 SKIP_AHEAD+1 位，然后自动叫下一位]]
function M.on_skip(i)
    local cfg = C.TYPES[i]
    if not cfg then return end

    local no, old = S.skip(cfg.key)
    if not no then
        if old == "paused" then
            set_notice("叫号已暂停 · 请先点右下角【恢复叫号】",
                { fg = T.DANGER, bg = T.DANGER_BG, icon = T.DANGER, hold = 2500 })
        else
            set_notice(cfg.key .. " 桌没有下一位可叫 · 请先取号再顺延",
                { fg = T.DANGER, bg = T.DANGER_BG, icon = T.DANGER, hold = 3000 })
        end
        return
    end

    refresh_card(i)
    refresh_queue(i)
    refresh_stats()
    pulse_card(i)

    local text = string.format("%s 已过号，顺延 %d 桌 · %s",
        old, C.SKIP_AHEAD, say_screen(no))
    set_notice(text, { fg = T.ON, bg = cfg.color, icon = T.ON, hold = 8000 })
    announce(string.format("%s 号已过号，%s", TTS.spell_no(old), say_voice(no)))
    log.info(C.LOG_TAG, "过号顺延", old, "→", no)
end

--[[确认入座：顾客已到店]]
function M.on_seat(i)
    local cfg = C.TYPES[i]
    if not cfg then return end
    local t = S.types[i]
    if not t or not t.current then return end

    if t.current.seated then
        set_notice(t.current.no .. " 已确认入座 · 无需重复确认",
            { fg = T.SUB, bg = T.CHIP, icon = T.DIM, hold = 2000 })
        return
    end

    S.seat(cfg.key)
    refresh_card(i)
    refresh_stats()
    set_notice(string.format("%s 号已确认入座 · 请到 %d 号窗", t.current.no, cfg.win),
        { fg = T.OK, bg = T.OK_BG, icon = T.OK, hold = 3000 })
    log.info(C.LOG_TAG, "入座确认", t.current.no)
end

--[[重呼：把三种桌型当前的号码再播一遍]]
function M.on_rehear()
    local screen_parts, voice_parts = {}, {}
    for i = 1, #S.types do
        local t = S.types[i]
        if t.current and t.current.no then
            screen_parts[#screen_parts + 1] = t.current.no
            voice_parts[#voice_parts + 1] = TTS.spell_no(t.current.no) .. " 号"
        end
    end
    if #screen_parts == 0 then
        set_notice("当前没有可播报的号码", { fg = T.SUB, bg = T.CHIP, icon = T.DIM, hold = 2000 })
        return
    end

    local text = "现在叫号：" .. table.concat(screen_parts, " / ") .. " · " .. SAY_TAIL
    set_notice(text, { fg = T.ON, bg = T.HEAD, icon = T.GOLD, hold = 6000 })
    announce(table.concat(voice_parts, "，") .. "，" .. SAY_TAIL)
    for i = 1, #S.types do pulse_card(i) end
    log.info(C.LOG_TAG, "重呼", text)
end

--[[暂停 / 恢复叫号]]
function M.toggle_pause()
    S.paused = not S.paused
    apply_pause()
    if S.paused then
        set_notice("叫号已暂停 · 顾客仍可取号，恢复后继续叫号",
            { fg = T.DANGER, bg = T.DANGER_BG, icon = T.DANGER, hold = 4000 })
    else
        set_notice("叫号已恢复 · 继续为三种桌型叫号",
            { fg = T.OK, bg = T.OK_BG, icon = T.OK, hold = 3000 })
    end
    log.info(C.LOG_TAG, "叫号" .. (S.paused and "暂停" or "恢复"))
end

--[[语音播报开关（只影响 announce，界面上的叫号不受影响）]]
function M.toggle_sound()
    soundOn = not soundOn
    if not soundOn then TTS.stop() end
    K.settxt(btnSound, soundOn and "声" or "静")
    K.setstyle(btnSound, K.btn_style({
        bg = T.ON, opa = soundOn and 46 or 16,
        fg = soundOn and T.ON or T.PEACH,
        radius = 17,
        pressed = T.HEAD_DK, pressed_fg = T.ON,
    }), soundOn and "on" or "off")
    set_notice(soundOn and "语音播报已开启 · 叫号会从喇叭念出来" or "语音播报已静音 · 仅屏幕提示",
        { fg = T.SUB, bg = T.CHIP, icon = T.DIM, hold = 2500 })
    log.info(C.LOG_TAG, "语音播报", soundOn and "开启" or "静音")
end

--[[全量刷新（开机 / 复位时用）]]
function M.refresh_all()
    for i = 1, #S.types do
        refresh_card(i)
        refresh_skip(i)
        refresh_queue(i)
    end
    refresh_stats()
end

-- ==================== 构建 ====================
function M.build()
    if root then return end

    root = K.box(airui.screen, {
        x = 0, y = 0, w = W, h = H, color = T.BG,
    })

    build_header()
    build_cards()
    build_qr_panel()
    build_rows()
    build_footer()

    update_clock()
    M.refresh_all()
    apply_pause()
    set_notice(DEFAULT_NOTICE, { fg = T.WARN, bg = T.WARN_BG, icon = T.HEAD })
end

-- ==================== 1s 秒针任务 ====================
--[[阻塞式主循环：时钟 + 在线状态灯 + 统计兜底刷新
叫号 / 取号 / 入座 / 过号全是事件驱动的，这里只做"跟时间有关"的刷新。
（业务上不再有任何超时判定，所以这一秒循环去掉也不影响正确性。）]]
function M.run()
    local n = 0
    while true do
        sys.wait(1000)
        n = n + 1

        update_clock()

        -- 状态点呼吸：只在暂停时停下（暂停期间由 apply_pause 固定成金色）
        if not S.paused then
            blinkOn = not blinkOn
            K.setcolor(dotStatus, blinkOn and T.OK_DOT or 0x3FB272, 255)
        end

        -- 统计每 5 秒兜底刷一次（叫号/取号本身是即时刷的）
        if n % 5 == 0 then refresh_stats() end
    end
end

-- ==================== 客流模拟（默认关闭）====================
--[[C.DEMO = true 时后台自动随机取号 / 叫号，用来给客户看"队列在动"。
默认关闭，所有动作都由人工点按钮触发。]]
function M.demo()
    if not C.DEMO then return end

    local function pick()
        local r = math.random()
        if r < 0.5 then return 1 end     -- A 50%
        if r < 0.8 then return 2 end     -- B 30%
        return 3                          -- C 20%
    end

    local function rnd(range)
        return math.random(range[1], range[2])
    end

    sys.taskInit(function()
        while true do
            sys.wait(rnd(C.DEMO_TAKE_MS))
            M.on_take(pick())
        end
    end)

    sys.taskInit(function()
        while true do
            sys.wait(rnd(C.DEMO_CALL_MS))
            local i = pick()
            M.on_call(i)
            -- 模拟顾客到店：叫号 5 秒后自动入座，避免全被判过号
            if not S.paused then
                sys.timerStart(function() M.on_seat(i) end, 5000)
            end
        end
    end)
    log.info(C.LOG_TAG, "客流模拟已开启（config.C.DEMO = true）")
end

return M
