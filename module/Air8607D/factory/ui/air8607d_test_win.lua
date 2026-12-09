-- Air8607D 本机硬件自检列表、状态行和测试子页。
--[[
两档由 config.selftest_level 决定（"customer" / "line"），**测的项目完全相同**，
区别只在文案详细程度：

  customer  客户自检：每一项都写清「要准备什么、怎么点、什么算通过」，
            用大白话，不出现占空比、波特率这类术语。
            客户出问题时照样能一项一项自己排查，不会被藏起来。
  line      产线测试：同一份项目表，引导换成原始技术说明（工装怎么接、参数多少），
            方便产线工程师按工装规范操作。

为什么不按档位隐藏项目：客户机器坏了要能自己定位是哪一路出问题，
把 RS485 / 六路输入 / DIR-PULSE 藏掉等于让客户只能返厂。所以一律保留，
靠文案和「需要准备」提示来降低门槛，没条件的项目自己跳过即可。
]]
local theme = require "ui_theme"
local selftest = require "selftest_app"
local hw = require "selftest_hw"
local config = require "air8607d_config"
local M = {}

local RESULT = "AIR8607D_TEST_RESULT"
local CHANGED = "AIR8607D_TEST_CHANGED"

-- 当前档位；写错值一律按客户版处理
local level = (config.selftest_level == "line") and "line" or "customer"

--[[测试项表

字段：
  id          结果键，与 selftest_app 的指令名对应
  name        列表主标题，用客户看得懂的词
  hint        列表副标题，一句话说清「要做什么」
  icon        语义图标
  action      子页按钮文案；manual=true 表示由人判断结果
  guide       客户版引导：怎么点、什么算通过
  line_guide  产线版引导：工装接法与参数；缺省时回落到 guide
]]
local items = {
    -- ===== 开箱即可测 =====
    {id = "LCD", name = "屏幕", hint = "看五种颜色，有没有花屏、亮线、暗点", icon = "img",
        guide = "点「下一色」依次看红、绿、蓝、白、黑五种纯色。\n"
            .. "任何一屏出现花屏、亮线、暗点、缺色，就点「异常」。"},
    {id = "TP", name = "触摸", hint = "按提示点九个位置", icon = "mouse",
        guide = "依次点屏幕上的九个方块，点满九个自动出结果。\n"
            .. "某个位置点不中、或者点这里亮那里，就是触摸有问题。"},
    {id = "SPEAKER", name = "声音", hint = "放一段语音，听有没有声音", icon = "other_func",
        action = "播放", manual = true,
        guide = "点「播放」，能听到人说话就算正常。\n"
            .. "没声音先确认设置里的音量不是 0，再回来重试。"},
    {id = "BUZZER", name = "提示音", hint = "听一声短鸣", icon = "other_func",
        action = "响一下", manual = true,
        guide = "点「响一下」，听到「嘀」一声就算正常。"},
    {id = "BL", name = "亮度", hint = "亮度会变两档，看有没有变化", icon = "brightness",
        manual = true,
        guide = "分别点「20%」和「40%」，屏幕明显变暗或变亮就算正常。\n"
            .. "两档看起来一样亮，或者屏幕完全不亮，就是背光有问题。"},
    {id = "SD", name = "内存卡", hint = "插卡后自动读写", icon = "storage",
        action = "开始检测",
        guide = "插入内存卡后点「开始检测」。\n"
            .. "手边没有卡可以跳过这一项，不影响其它测试。"},

    -- ===== 需要简单准备 =====
    {id = "RS232", name = "串口 RS232", hint = "一根导线短接两个脚就能自测", icon = "other_func",
        action = "发送 123", arg = "123",
        guide = "用导线把 J11 的 3 脚和 2 脚短接，点「发送 123」。\n"
            .. "屏幕显示「通过」就正常。",
        line_guide = "J11.3 为板 TX，J11.2 为板 RX，J11.4 为 GND。接 RS232 工装回发，或在 J11 做收发回环。"},
    {id = "RS485", name = "485 通信", hint = "需要 USB 转 485 模块或另一台 485 设备", icon = "other_func",
        action = "发送 123", arg = "123",
        guide = "S 端子 4 接 A、5 接 B、8 接地线。\n"
            .. "电脑上串口速率选 9600，先准备好要发的内容。\n"
            .. "点「发送 123」后，马上在电脑上点发送。\n"
            .. "屏幕显示「也收到了回信」就正常。\n"
            .. "没接电脑可以跳过，不影响其它测试。",
        line_guide = "按 S 端子 4=A、5=B、8=隔离地接工装。9600 8N1，工装收到数据后延时约 50 ms 原样回发。"},
    {id = "DI?", name = "六路输入", hint = "需要 24V 电源和一根导线", icon = "other_func",
        action = "刷新电平", manual = true,
        --[[客户版：J8 一律按「从左到右第几格」叫，不出现 X1 / IN1 这类丝印代号

        官方手册的 J8 定义：8 位绿色端子，正对插口从左到右 1～8 格；
        1～6 格 = IN1～IN6（六路输入），7 格 = GND2，8 格 = VCC。
        干接点在某一输入格与 7 格之间短接，闭合读 0、松开读 1。
        底层回包字段仍叫 X1～X6（产线工装协议），界面显示时统一翻成「第 N 格」。

        引导按「照着做」写：编号分步、只讲动作不讲原理、不出现 GND2/VCC 这类丝印代号，
        并且必须写「连住别松开」——短接松开后再点刷新读到的是 1，客户会以为没测通。
        第 3 步的「第 1 格 读到 0」与结果区文案一字不差，客户能直接对照。]]
        guide = "J8 从左到右数 8 格：1～6 格是输入。\n"
            .. "1. 24V 正极接第 8 格，负极接第 7 格。\n"
            .. "2. 导线连住第 1 格和第 7 格，别松开。\n"
            .. "3. 点「刷新电平」。\n"
            .. "4. 屏幕显示「第 1 格 读到 0」就对了。\n"
            .. "5. 第 2～6 格照样挨个试。",
        line_guide = "J8 从左到右 1～8 格：1～6 为 DI（GPIO22/56/6/5/4/49），7=GND2，8=VCC。对每一格与 7 格保持干接点短接再刷新，闭合读数为 0，松开为 1。"},
    {id = "SERVO", name = "伺服接口", hint = "接 4 根线，看电机转不转", icon = "other_func",
        manual = true,
        --[[客户版不谈波形、不谈参数，只说「哪根线接哪儿 / 点哪个 / 看什么」

        接线依据官方手册 U10（DIN-802 圆口，24V 共阳型单端伺服输入）：
          6 孔 PULSE → 驱动器 PULSE-；2 孔 DIR → 驱动器 SIGN-/DIR-；
          8 孔 GND5 → 24V 控制电源 0V；外部 +24V → 驱动器共阳输入。
        孔位是三排错位，不适合让客户自己数孔，所以按配套线束上印的数字说。
        注意 8 孔接的是隔离侧 24V 电源负极，不能混到 P1 的 GND。
        判定仍留在人工：脉冲发出去了也要客户亲眼看到电机转，不能自己判「通过」。
        「使能」「细分」「1 秒」这类词客户看不懂，一律不出现；产线档保持原样。]]
        guide = "先断电，照线束上的数字接线：\n"
            .. "1. 6 号线 → 驱动器脉冲负端\n"
            .. "2. 2 号线 → 驱动器方向负端\n"
            .. "3. 8 号线 → 24V 电源负极\n"
            .. "4. 24V 正极 → 驱动器脉冲、方向的正端\n"
            .. "接好通电，点「正转」再点「反转」。\n"
            .. "两个方向都转点「通过」，不转点「异常」。\n"
            .. "没接电机可以跳过，不影响其它测试。\n"
            .. "端子名字不一样，按驱动器说明书对。",
        line_guide = "断开伺服驱动，接工装测量 S 端子 2=DIR、6=PULSE、8=GND5。每次输出 100 个 1 kHz 脉冲。"},
}

-- 电阻屏标定跟着触摸走，位置紧挨着「触摸」那一项
if config.hw.tp.model == "ns2009" then
    local at = #items + 1
    for i, it in ipairs(items) do
        if it.id == "TP" then at = i + 1 break end
    end
    table.insert(items, at, {
        id = "TP_CAL", name = "触摸标定", hint = "按屏幕上的十字依次按住再松手", icon = "other_func",
        action = "开始标定",
        guide = "按住屏幕上出现的每个十字片刻再松手。四点全部完成后自动保存。",
    })
end

--[[当前档位下这一项要显示的引导文字

@table item 测试项
@return string|nil

「需要准备什么」已经写在列表副标题和子页副标题里了，这里不再重复一行，
少一行字就少一分阅读负担。]]
local function guide_of(item)
    if level == "line" and item.line_guide then return item.line_guide end
    return item.guide
end

local results, overview = {}, nil
local lcd_patterns = {{"红", "RED"}, {"绿", "GREEN"}, {"蓝", "BLUE"}, {"白", "WHITE"}, {"黑", "BLACK"}}

local function record(id, state, detail)
    results[id] = {state = state, detail = detail}
    sys.publish(CHANGED, id)
end

sys.subscribe(RESULT, function(id, reply)
    if reply == "LCD=EXIT" then return end
    local state = reply:match("^[%w_]+=([A-Z_]+)")
    local detail = reply
    if id == "RS485" or id == "RS232" then
        local tx, rx = reply:match("TX_HEX=(%x*),RX_HEX=(%x*)")
        if tx then
            if level == "customer" then
                -- 客户版只给结论；HEX、收发字节数这些留给产线档排查
                if state == "PASS" then
                    detail = "发出去了，也收到了回信，收发都正常。"
                elseif state == "OUTPUT" then
                    detail = "已经发出去，但没收到回信。\n没接对端设备可以跳过这一项。"
                else
                    detail = "发出去了，但收到的内容不对。\n请检查接线后重试。"
                end
            else
                detail = "发送 HEX  " .. tx .. "\n接收 HEX  " .. (rx ~= "" and rx or "无数据")
            end
        elseif level == "customer" then
            -- pcall 失败时回包里没有 TX_HEX/RX_HEX，别把 "=FAIL,UART_OR_POWER" 甩给客户
            detail = "没测成。\n请检查接线后重试。"
        end
    elseif id == "DI?" and reply:match("^DI=FAIL") and level == "customer" then
        -- 读不到 GPIO 时不要把 "DI=FAIL,GPIO22" 这种原始回包丢给客户；
        -- 产线档要走下面的通用分支，保留原始回包好定位是哪一路。
        return record(id, "失败", "读不到输入电平。\n请确认 24V 电源已接好，再点一次刷新。")
    elseif id == "DI?" and reply:match("^DI,") then
        --[[六路电平不能只把数字贴出来就算完

        原先是 record(id, "已读取", "1 1 1 1 1 1")，客户一根线都没接、点一下刷新
        就看到一行数字，以为"测完了"。这里改成按读数给结论：
        全是 1 = 还没接信号；有 0 = 接到了，但要让用户确认是不是自己短的那一路。]]
        -- 回包形如 "DI,X1=1,X2=0,X3=1,..."，字段名是工装协议，客户看不到，
        -- 显示时把 Xn 翻成「第 n 格」，客户只需要数端子上的格子。
        -- 产线档要逐路核对六个值，直接显示原始回包。
        if level == "line" then return record(id, "待确认", reply) end
        local lows = {}
        for idx, v in reply:gmatch("X(%d+)=(%d)") do
            if v == "0" then lows[#lows + 1] = "第 " .. idx .. " 格" end
        end
        if #lows == 0 then
            return record(id, "待确认", "还没检测到输入。\n"
                .. "请按上面 1～3 步连好线，再点一次刷新。")
        end
        return record(id, "待确认", table.concat(lows, "、") .. " 读到 0，其它格没动。\n"
            .. "确认是你连住的那一格，就点「通过」。")
    end

    --[[客户版只给结论，不露产线术语

    SD 的原始回包是 "SD=PASS,BYTES=8192"，伺服是 "SERVO=OUTPUT,HZ=...,COUNT=..."，
    扬声器/蜂鸣器是 "SPEAKER=PLAYED"。这些字段是给产线排查用的，客户看了只会更困惑，
    所以在这里按档位换成人话；产线档保持原样。]]
    if level == "customer" then
        local ok = (state == "PASS" or state == "PLAYED" or state == "OUTPUT")
        if id == "SERVO" then
            -- 伺服必须人工判定：脉冲发出去了也要客户看电机转没转，不能自己判「通过」
            return record(id, ok and "待确认" or "失败",
                ok and "已发出转动指令。\n电机转了点「通过」，没转点「异常」。"
                    or "转动指令没发出去。\n检查接线后，再点一次「正转」。")
        elseif id == "SD" then
            return record(id, ok and "通过" or "失败",
                ok and "内存卡正常" or "读写失败，请检查是否插卡")
        elseif id == "SPEAKER" then
            return record(id, ok and "待确认" or "失败",
                ok and "已播放，请确认能听到声音" or "播放失败")
        elseif id == "BUZZER" then
            return record(id, ok and "待确认" or "失败",
                ok and "已响过，请确认听到了" or "没有响")
        end
    end

    if state == "PASS" then
        record(id, "通过", detail)
    elseif state == "OUTPUT" or state == "PLAYED" or state == "SHOWING" then
        record(id, "待确认", detail)
    else
        record(id, "失败", detail)
    end
end)

local function show_result(label, id, detail)
    local result = results[id]
    local state = result and result.state or "未测试"
    local colors = {["通过"] = theme.SEM.success, ["失败"] = theme.SEM.danger,
        ["待确认"] = theme.SEM.warning, ["测试中"] = theme.SEM.info}
    label:set_color(colors[state] or theme.C.t2)
    label:set_text(detail and result and (state .. "\n" .. result.detail) or state)
end

local function busy_notice()
    airui.msgbox({title = "功能测试", text = "请等待正在执行的测试完成。",
        buttons = {"确定"}, on_action = function(dialog) dialog:destroy() end})
end

local function open_display_test()
    local id, root
    local index = 1
    id = exwin.open({
        on_create = function()
            --[[screen_w/screen_h 是 lcd_common 初始化时写进 _G 的全局量。
            某些情况下（PC 模拟器、LCD 驱动未按常规初始化）它们是 nil，
            直接拿去建全屏容器会让页面创建失败、窗口立刻被销毁，
            表现就是「点进去一闪又回桌面」。这里给个兜底尺寸。]]
            local w, h = screen_w or 1024, screen_h or 600
            root = theme.box(airui.screen, {x = 0, y = 0, w = w, h = h,
                color = hw.colors.RED, opa = 255})
            theme.bind_root(root)
            local bar = theme.box(root, {x = 0, y = h - theme.dp(88), w = w, h = theme.dp(88), color = theme.C.bg})
            local pad = theme.dp(10)
            local bw = (w - 5 * pad) // 4
            local hint = theme.label(bar, {x = pad, y = pad, w = w - 2 * pad, h = theme.dp(23)})
            local function update()
                local pattern = lcd_patterns[index]
                root:set_color(hw.colors[pattern[2]], 255)
                hint:set_text(string.format("%s色 %d/%d   检查颜色、亮点和花屏", pattern[1], index, #lcd_patterns))
            end
            local actions = {
                {"下一色", function() index = math.min(index + 1, #lcd_patterns); update() end},
                {"通过", function()
                    if index < #lcd_patterns then
                        hint:set_text("请先查看五种纯色")
                        return
                    end
                    record("LCD", "通过", "五种纯色已确认")
                    exwin.close(id)
                end},
                {"异常", function() record("LCD", "失败", "实屏显示异常"); exwin.close(id) end},
                {"返回", function() exwin.close(id) end},
            }
            for i, action in ipairs(actions) do
                theme.button(bar, {x = pad + (i - 1) * (bw + pad), y = theme.dp(39),
                    w = bw, h = theme.dp(41), text = action[1], on_click = action[2]})
            end
            update()
        end,
        on_destroy = function() if root then root:destroy() end end,
    })
end

local function open_touch_test()
    local id, root
    id = exwin.open({
        on_create = function()
            --[[screen_w/screen_h 是 lcd_common 初始化时写进 _G 的全局量。
            某些情况下（PC 模拟器、LCD 驱动未按常规初始化）它们是 nil，
            直接拿去建全屏容器会让页面创建失败、窗口立刻被销毁，
            表现就是「点进去一闪又回桌面」。这里给个兜底尺寸。]]
            local w, h = screen_w or 1024, screen_h or 600
            root = theme.box(airui.screen, {x = 0, y = 0, w = w, h = h, color = theme.C.bg})
            theme.bind_root(root)
            local bw, bh, gap = theme.dp(72), theme.dp(54), theme.dp(12)
            local progress = theme.label(root, {x = 0, y = h // 4, w = w, h = theme.dp(32),
                align = airui.TEXT_ALIGN_CENTER, text = "依次点击九个触摸点  0/9"})
            local seen, count = {}, 0
            for row, y in ipairs({gap, (h - bh) // 2, h - bh - gap}) do
                for col, x in ipairs({gap, (w - bw) // 2, w - bw - gap}) do
                    local point = (row - 1) * 3 + col
                    theme.button(root, {x = x, y = y, w = bw, h = bh, text = tostring(point),
                        on_click = function(widget)
                            if seen[point] then return end
                            seen[point], count = true, count + 1
                            widget:set_text("OK")
                            progress:set_text(string.format("触摸点  %d/9", count))
                            if count == 9 then record("TP", "通过", "九个触摸点均响应") end
                        end})
                end
            end
            theme.ghost_button(root, {x = (w - theme.dp(112)) // 2, y = h - bh - theme.dp(62),
                w = theme.dp(112), h = theme.dp(40), text = "返回", on_click = function() exwin.close(id) end})
        end,
        on_destroy = function() if root then root:destroy() end end,
    })
end

local function open_test(item)
    if selftest.busy() then busy_notice(); return end
    if item.id == "LCD" then open_display_test(); return end
    if item.id == "TP" then open_touch_test(); return end

    local id, ctx, status
    local brightness = {}
    local previewed
    local function update(key)
        if key == item.id and status then show_result(status, key, true) end
    end
    local function submit(arg)
        if not ctx then return end
        if not selftest.submit(item.id, arg) then busy_notice(); return end
        record(item.id, "测试中", "")
    end
    --[[输出脉冲前的确认

    产线：提醒先断开真实驱动、接上工装，避免带电转电机。
    客户：电机本来就要转，只需要提示"接下来会动"。]]
    local function servo_output(direction)
        if level == "line" then
            airui.msgbox({title = "伺服工装确认", text = "实际伺服驱动已断开，S 端子已接测量工装。",
                buttons = {"取消", "输出脉冲"}, on_action = function(dialog, choice)
                    dialog:destroy()
                    if choice == "输出脉冲" then submit(direction) end
                end})
            return
        end
        airui.msgbox({title = direction == "1" and "正转测试" or "反转测试",
            text = "电机马上会转一下，先看看周围有没有东西挡着。",
            buttons = {"取消", "开始"}, on_action = function(dialog, choice)
                dialog:destroy()
                if choice == "开始" then submit(direction) end
            end})
    end
    id = exwin.open({
        on_create = function()
            ctx = theme.page({title = item.name, sub = item.hint, icon = item.icon,
                on_back = function() exwin.close(id) end})
            local pad = theme.dp(12)
            --[[卡片高度按最长的引导文字留够：客户版的说明普遍 4~6 行
            （「需要准备」+ 操作步骤 + 判断标准），原来 250 高、引导只给 96，
            第四行会被下面的状态行压住。这里统一放大到 340，并把引导区高度写成
            变量，后面状态行和按钮行都跟着它排，不再各自硬编码。]]
            --[[伺服页客户版多了 4 行接线说明（共 9 行），160 放不下会压住状态行。
            只给客户版伺服页加高；卡片、状态行、按钮行都跟着 guide_h 排，不会错位。]]
            local guide_h = theme.dp(level == "customer" and item.id == "SERVO" and 240 or 160)
            local card_h = math.min(ctx.h, guide_h + theme.dp(136))
            local card = theme.card(ctx.base, {x = ctx.x, y = ctx.y, w = ctx.w, h = card_h})
            local guide = guide_of(item)
            if guide then
                theme.label(card, {x = pad, y = pad, w = ctx.w - 2 * pad, h = guide_h, text = guide})
            end
            status = theme.label(card, {x = pad, y = pad + guide_h + theme.dp(4),
                w = ctx.w - 2 * pad, h = theme.dp(52)})
            show_result(status, item.id, true)
            sys.subscribe(CHANGED, update)
            local btn_y = pad + guide_h + theme.dp(62)
            local bw, x = (ctx.w - 5 * pad) // 4, pad
            local function add(caption, click)
                theme.ghost_button(card, {x = x, y = btn_y, w = bw, h = theme.dp(44),
                    text = caption, on_click = click})
                x = x + bw + pad
            end
            if item.id == "SERVO" then
                if level == "line" then
                    add("DIR 0", function() servo_output("0") end)
                    add("DIR 1", function() servo_output("1") end)
                else
                    add("正转", function() servo_output("1") end)
                    add("反转", function() servo_output("0") end)
                end
            elseif item.id == "BL" then
                for _, level in ipairs({20, 40}) do
                    add(level .. "%", function()
                        previewed = true
                        if lcd_drv.backlight_on(level) then
                            brightness[level] = true
                            record(item.id, "待确认", "已切到 " .. level .. "%，看屏幕亮度")
                        else
                            record(item.id, "失败", "背光 PWM 启动失败")
                        end
                    end)
                end
            else
                add(item.action, function() submit(item.arg) end)
            end
            if item.manual then
                for _, choice in ipairs({"通过", "异常"}) do
                    add(choice, function()
                        local result = results[item.id]
                        if result and result.state == "待确认" then
                            if item.id == "BL" and choice == "通过" and not (brightness[20] and brightness[40]) then
                                status:set_text("请先切换 20% 和 40% 两个档位")
                                return
                            end
                            record(item.id, choice == "通过" and "通过" or "失败", "已人工确认")
                        end
                    end)
                end
            end
        end,
        on_destroy = function()
            sys.unsubscribe(CHANGED, update)
            if previewed then lcd_drv.backlight_on() end
            if ctx then ctx.base:destroy(); ctx = nil end
        end,
    })
end

function M.open(touch_ready)
    if overview then return true end
    local ctx, ready
    local labels = {}
    local function update(id)
        if labels[id] then show_result(labels[id], id, false) end
    end
    local function draw()
        local gap, row_h = theme.dp(12), theme.dp(58)
        local wanted = #items * row_h + 2
        local card = theme.card(ctx.base, {x = ctx.x, y = ctx.y, w = ctx.w,
            h = math.min(ctx.h, wanted), scrollable = ctx.h < wanted, clip_corner = true})
        for i, item in ipairs(items) do
            local _, _, state = theme.row(card, {x = 0, y = 1 + (i - 1) * row_h, w = ctx.w - 2, h = row_h,
                text = item.name, sub = item.hint, icon = item.icon, right = "未测试", right_w = theme.dp(92),
                on_click = function() open_test(item) end})
            labels[item.id] = state
            update(item.id)
            if i < #items then
                theme.divider(card, {x = gap, y = i * row_h, w = ctx.w - 2 * gap})
            end
        end
    end
    overview = exwin.open({
        on_create = function()
            local subtitle = config.name .. "  |  " .. VERSION
                .. "  |  " .. (level == "line" and "产线测试" or "自检")
            if touch_ready == false then subtitle = subtitle .. " · 触摸未就绪" end
            ctx = theme.page({title = "功能测试", sub = subtitle, icon = "other_func",
                on_back = function() exwin.close(overview) end})
            draw()
            sys.subscribe(CHANGED, update)
            ready = true
        end,
        on_destroy = function()
            sys.unsubscribe(CHANGED, update)
            if ctx then ctx.base:destroy() end
            overview = nil
        end,
    })
    if not ready then exwin.close(overview) end
    return ready == true
end

sys.subscribe("OPEN_OTHER_FUNC_WIN", M.open)
return M
