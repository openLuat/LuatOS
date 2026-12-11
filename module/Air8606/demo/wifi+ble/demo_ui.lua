local ui = {}
local state_label, message_label, detail_title, detail_label

local function label(parent, x, y, w, h, size, color, text)
    return airui.label({
        parent = parent, x = x, y = y, w = w, h = h,
        size = size, color = color, text = text,
    })
end

function ui.init(select_mode)
    local page = airui.container({x = 0, y = 0, w = 1024, h = 600, color = 0xEFF4F6})
    label(page, 32, 27, 520, 52, 32, 0x173448, "Air8606  无线切换")
    local function button(x, name, mode, color)
        airui.button({
            parent = page, x = x, y = 20, w = 148, h = 58, text = name, size = 24,
            style = {bg_color = color, text_color = 0xFFFFFF, radius = 10},
            on_click = function() select_mode(mode) end,
        })
    end
    button(678, "Wi-Fi", "wifi", 0x116466)
    button(842, "BLE", "ble", 0x315A90)
    local status = airui.container({
        parent = page, x = 32, y = 104, w = 374, h = 464, color = 0xFFFFFF, radius = 12,
    })
    label(status, 24, 22, 320, 36, 20, 0x486071, "当前状态")
    state_label = label(status, 24, 78, 328, 64, 28, 0x173448, "正在启动")
    message_label = label(status, 24, 164, 324, 264, 20, 0x304E5C, "")
    local detail = airui.container({
        parent = page, x = 426, y = 104, w = 566, h = 464, color = 0xFFFFFF, radius = 12,
    })
    detail_title = label(detail, 24, 22, 520, 44, 24, 0x173448, "")
    detail_label = label(detail, 24, 84, 516, 354, 20, 0x304E5C, "")
end

function ui.status(title, message)
    state_label:set_text(title)
    message_label:set_text(message or "")
    log.info("wifi_ble", title, message or "")
end

function ui.details(title, text)
    detail_title:set_text(title)
    detail_label:set_text(text)
end

return ui
