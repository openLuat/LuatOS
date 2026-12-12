local ui = require "demo_ui"
local board = require "board"
local peripheral = {}
local name = "Air8606-BLE"
local service, tx, rx = string.fromHex("FA00"), string.fromHex("EA01"), string.fromHex("EA02")
local instructions = "设备  " .. name .. "\n服务  FA00\n\n1. 订阅 EA01 通知\n2. 向 EA02 写入文本\n3. 在 EA01 查看原样回传的数据"

local bt, device
local gatt_created, adv_created = false, false
local enabled, connected = false, false
local advertising = "off"
local adv_timer

local function cancel_timer()
    if adv_timer then sys.timerStop(adv_timer) end
    adv_timer = nil
end

local function advertise()
    cancel_timer()
    advertising = "starting"
    ui.status("BLE 启动广播", name)
    if not device:adv_start() then
        advertising = "off"
        ui.status("BLE 广播启动失败", "点 BLE 重试。")
        return
    end
    adv_timer = sys.timerStart(function()
        adv_timer = nil
        if enabled and advertising == "starting" then
            ui.status("BLE 广播未确认", "检查 Air6205 BLE 固件，点 BLE 重试。")
        end
    end, 6000)
end

local function on_event(dev, event, p)
    if dev ~= device then return end
    if event == ble.EVENT_ADV_START then
        advertising = "on"
        cancel_timer()
        if enabled then
            if not connected then ui.status("BLE 广播中", "在手机 BLE 工具中连接 " .. name) end
        else
            dev:adv_stop()
        end
    elseif event == ble.EVENT_ADV_STOP then
        advertising = "off"
    elseif event == ble.EVENT_CONN then
        connected, advertising = true, "off"
        cancel_timer()
        if enabled then
            ui.status("BLE 已连接", "订阅通知后，向 EA02 写入一段文本。")
        elseif dev.disconnect then
            dev:disconnect()
        end
    elseif event == ble.EVENT_DISCONN then
        connected, advertising = false, "off"
        if enabled then advertise() end
    elseif event == ble.EVENT_WRITE and enabled and connected and p and
        p.uuid_service == service and p.uuid_characteristic == rx and
        not p.uuid_descriptor and type(p.data) == "string" then
        local sent = dev:write_notify({uuid_service = service, uuid_characteristic = tx}, p.data)
        local preview = p.data:sub(1, 20)
        if preview:find("[^ -~]") then preview = preview:toHex() end
        if #p.data > 20 then preview = preview .. "…" end
        ui.status("BLE 已连接", string.format("收到 %d 字节\n%s\n\n%s", #p.data, preview,
            sent and "已发送回传通知" or "通知发送失败，请检查 EA01 订阅"))
    end
end

function peripheral.start(still_wanted)
    ui.details("手机收发", instructions)
    if not (bluetooth and bluetooth.init and ble) then
        ui.status("固件缺少 BLE", "请使用支持 AirLink BLE 的 Air1602 和 Air6205 配套固件。")
        return
    end
    local version = board.peer_version()
    ui.status("BLE 初始化中", "正在和 Air6205 建立蓝牙通信…")
    -- 复位后，第一帧可能先于 RPC 能力通告到达。用真实初始化结果判断，
    -- 不以版本号代替能力探测，缓存已成功创建的对象。
    for attempt = 1, 4 do
        if not still_wanted() then return end
        version = board.peer_version()
        if airlink.ready() then
            bt = bt or bluetooth.init()
            if bt then device = device or bt:ble(on_event) end
            if device then break end
        end
        log.warn("ble.init", "尝试", attempt, "AirLink sver", version,
            "阶段", bt and "bluetooth.ble" or "bluetooth.init")
        if attempt < 4 then sys.wait(1000) end
    end
    if not device then
        ui.status("BLE 初始化失败", string.format("Air6205 上报版本 %s。若日志提示不支持 Bluetooth RPC，请核对从机 SPI 固件 V1032（Wi-Fi V32）。", version))
        return
    end
    if not still_wanted() then return end
    gatt_created = gatt_created or device:gatt_create({
        service, {tx, ble.NOTIFY}, {rx, ble.WRITE | ble.WRITE_CMD},
    })
    if not gatt_created then
        ui.status("GATT 创建失败", "点 BLE 重试。")
        return
    end
    adv_created = adv_created or device:adv_create({
        addr_mode = ble.PUBLIC, channel_map = ble.CHNLS_ALL, intv_min = 120, intv_max = 160,
        adv_data = {{ble.FLAGS, string.char(0x06)}, {ble.COMPLETE_LOCAL_NAME, name}},
    })
    if not adv_created then
        ui.status("广播配置失败", "点 BLE 重试。")
        return
    end
    enabled = true
    advertise()
end

function peripheral.running()
    return enabled and (connected or advertising == "on" or adv_timer ~= nil)
end

function peripheral.stop()
    enabled = false -- 先禁止回传和断连重播，再向从机发送停止命令
    cancel_timer()
    if connected and device.disconnect then device:disconnect() end
    if advertising ~= "off" then device:adv_stop() end
    for _ = 1, 30 do
        if not connected and advertising == "off" then return true end
        sys.wait(100)
    end
    return not connected and advertising == "off"
end

-- 正常切换保留 GATT。仅在需要复位从机时先释放主控对象，防止用旧句柄。
function peripheral.release_for_reset()
    if not bt then return true end
    if not bt.deinit or not bt:deinit() then return false end
    bt, device = nil, nil
    gatt_created, adv_created = false, false
    connected, enabled, advertising = false, false, "off"
    return true
end

return peripheral
