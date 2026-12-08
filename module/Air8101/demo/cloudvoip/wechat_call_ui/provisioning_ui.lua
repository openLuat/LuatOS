-- AirUI onboarding screens. Actions run outside LVGL callbacks because a new
-- screen may destroy the button that generated the event.
local M = {}
local root, options, subtitle
local H = {bg=0xF5F4EE, card=0xFFFFFF, ink=0x263B38, muted=0x71827C,
    green=0x2D7764, line=0xDAE5DD}

local function defer(fn)
    return function() sys.timerStart(fn, 1) end
end

local function label(text, x, y, w, size, height)
    return airui.label({parent=root, x=x, y=y, w=w, h=height or size+14,
        text=text, font="hzfont", font_size=size, color=H.ink})
end

local function button(text, x, y, w, fn, primary)
    airui.container({parent=root, x=x, y=y, w=w, h=54, radius=14,
        color=primary and H.green or H.card, border_color=H.line, border_width=1})
    airui.label({parent=root, text=text, x=x, y=y+15, w=w, h=30,
        align=airui.TEXT_ALIGN_CENTER, font="hzfont", font_size=17,
        color=primary and 0xFFFFFF or H.ink})
    airui.button({parent=root, x=x, y=y, w=w, h=54,
        style={bg_opa=0, border_width=0, pad=0}, on_click=defer(fn)})
end

local function page(title, text)
    M.close()
    if options.on_provisioning_visibility then options.on_provisioning_visibility(true) end
    root = airui.container({x=0, y=0, w=options.width, h=options.height, color=H.bg})
    label("Air8608 · 微信通话", 42, 24, 900, 19)
    if options.touch_warning then label(options.touch_warning, 330, 26, 436, 17) end
    label(title, 42, 80, 940, 28)
    subtitle = label(text or "", 44, 132, 920, 17, 70)
end

function M.init(config) options = config end
function M.close()
    if root then root:destroy(); root = nil end
    subtitle = nil
    if options and options.on_provisioning_visibility then options.on_provisioning_visibility(false) end
end
function M.visible() return root ~= nil end
function M.set_text(text) if subtitle then subtitle:set_text(text) end end

function M.message(title, text, actions, open_face)
    page(title, text)
    if open_face then button("人脸测试", 790, 18, 180, open_face) end
    local step = actions and #actions > 3 and math.floor((options.width - 88) / #actions) or 304
    for i, action in ipairs(actions or {}) do
        button(action[1], 44+(i-1)*step, 490, step-18, action[2], i==1)
    end
end

local function bssid_text(value)
    if type(value) ~= "string" or value == "" then return "--" end
    if #value == 6 then return (value:gsub(".", function(c) return string.format("%02X", c:byte()) end)) end
    return value:gsub("[^%x]", ""):upper()
end

function M.network_label(network, index)
    local name = network.ssid
    local coverage = require("font_coverage")
    local known = options.common_font_loaded and coverage.common or coverage.fixed
    local ok, display = pcall(function()
        if type(name) ~= "string" or name == "" then return nil end
        local parts = {}
        local count = 0
        for _, cp in utf8.codes(name) do
            count = count + 1
            if count > 26 then parts[#parts+1] = "..."; break end
            parts[#parts+1] = known(cp) and utf8.char(cp) or "?"
        end
        return table.concat(parts)
    end)
    -- Only the display string changes; selection retains network.ssid verbatim.
    name = ok and display or "网络 " .. tostring(index)
    return name .. "  [" .. bssid_text(network.bssid) .. "]  " .. tostring(network.rssi or "--") .. " dBm"
end

function M.networks(items, offset, select, rescan, hidden, back)
    page("选择 Wi-Fi", "请选择要连接的网络，缺字显示 ?。")
    for i=1,4 do
        local index, network = offset+i, items[offset+i]
        if network then
            button(M.network_label(network, index), 44, 204+(i-1)*63, 930,
                function() select(network) end)
        end
    end
    if #items == 0 then label("未找到网络，请重试或手动输入。", 44, 240, 900, 19) end
    button("重新扫描", 44, 490, 165, rescan)
    button("隐藏网络", 226, 490, 165, hidden)
    button("返回", 408, 490, 165, back)
    if offset > 0 then
        button("上一页", 608, 490, 165, function() M.networks(items, offset-4, select, rescan, hidden, back) end)
    end
    if offset+4 < #items then
        button("下一页", 790, 490, 165, function() M.networks(items, offset+4, select, rescan, hidden, back) end)
    end
end

function M.credentials(network, submit, back)
    local original_ssid = network and network.ssid
    page("连接 Wi-Fi", original_ssid and M.network_label(network, 1) or "输入隐藏网络名称和密码。")
    local keyboard = airui.keyboard({parent=root, x=0, y=0, w=options.width, h=236,
        mode="text", font_size=20, auto_hide=false})
    local ssid
    if not original_ssid then
        ssid = airui.textarea({parent=root, x=44, y=208, w=585, h=50,
            placeholder="网络名称", max_len=32, font="hzfont", font_size=20, keyboard=keyboard})
    end
    local password = airui.textarea({parent=root, x=44, y=original_ssid and 208 or 270, w=585, h=50,
        placeholder="密码（开放网络可留空）", max_len=64, mode="password",
        font="hzfont", font_size=20, keyboard=keyboard})
    keyboard:set_target(ssid or password)
    local function connect()
        local name = original_ssid or ssid:get_text()
        local secret = password:get_text()
        if type(name) ~= "string" or #name == 0 or #name > 32 or name:find("[%z\r\n]") then
            M.set_text("网络名称须为 1 到 32 字节，请重新输入。")
            return
        end
        if #secret > 64 or secret:find("[%z\r\n]") then M.set_text("密码格式无效，请重新输入。"); return end
        submit(name, secret)
    end
    button("连接", 690, 208, 262, connect, true)
    button("返回", 690, 275, 262, back)
end

function M.entry(next_step, back)
    local manual = options.onboarding.open_existing_miniprogram
    page("第一步：打开微信小程序", manual and "请从微信最近使用的小程序打开对应体验版，再点击下一步。" or
        "使用微信扫一扫打开小程序，再点击设备屏幕上的下一步。")
    local path = options.onboarding.entry_image
    local file = type(path) == "string" and io.open(path, "rb") or nil
    if file then
        file:close()
        airui.image({parent=root, src=path, x=352, y=205, w=280, h=280, fit="contain"})
    elseif not manual then
        label("小程序入口尚未配置，请联系管理员。", 160, 280, 780, 22)
    end
    button("已打开小程序，下一步", 44, 514, 440, next_step, true)
    button("返回", 514, 514, 440, back)
end

function M.qr(content, expires, next_step, back)
    page("第二步：扫码添加设备", "在小程序点击“扫码添加设备”，扫描下方二维码并确认。")
    airui.qrcode({parent=root, x=350, y=203, size=280, data=content,
        dark_color=0x000000, light_color=0xFFFFFF, quiet_zone=true})
    label("二维码有效至 " .. os.date("%H:%M", expires), 650, 300, 340, 17)
    button("查看开通进度", 44, 514, 440, next_step, true)
    button("返回", 514, 514, 440, back)
end

return M
