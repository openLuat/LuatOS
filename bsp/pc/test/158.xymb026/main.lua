--[[
XY-MB026A 实机验证脚本(PC 模拟器 + COM36)
阶段1: AT 查询全量
阶段2: AT 设置(可逆项) + 由 ble_verify.py 做广播扫描核对
阶段3: 透传回环 + 主动断连(配合 ble_verify.py)
]]
_G.sys = require("sys")

local xymb026 = require("xymb026")

local UART_ID = 36
local TEST_NAME = "XYMB026LUA"
local TEST_AMDATA = "0102030405"

local pass, fail = 0, 0
local function check(tag, cond, detail)
    if cond then
        pass = pass + 1
        log.info("CHECK", tag, "PASS", detail or "")
    else
        fail = fail + 1
        log.error("CHECK", tag, "FAIL", detail or "")
    end
end

sys.taskInit(function()
    xymb026.setup({uart_id = UART_ID, baud = 9600, debug = true})
    sys.wait(300)

    ---------------- 阶段1: 查询 ----------------
    local ver = xymb026.getVer()
    check("getVer", ver ~= nil, ver)
    if not ver then
        log.error("FATAL", "模组无响应, 请检查串口接线(重点: 适配器TX -> 模组RX)")
        os.exit(1)
    end
    local mac = xymb026.getMac()
    check("getMac", mac and #mac == 12, mac)
    local orig_name = xymb026.getName()
    check("getName", orig_name ~= nil, orig_name)
    local adv = xymb026.getAdv()
    check("getAdv", adv == 0 or adv == 1, adv)
    local baud_idx, baud_val = xymb026.getBaud()
    check("getBaud", baud_idx ~= nil, baud_idx and (baud_idx .. "=" .. tostring(baud_val)))
    local aintvl = xymb026.getAintvl()
    check("getAintvl", aintvl ~= nil, aintvl)
    local txp_idx, txp_dbm = xymb026.getTxpower()
    check("getTxpower", txp_idx ~= nil, txp_idx and (txp_idx .. "=" .. tostring(txp_dbm) .. "dbm"))
    local uuids = xymb026.getUuids()
    check("getUuids", uuids ~= nil, uuids)
    local uuidn = xymb026.getUuidn()
    check("getUuidn", uuidn ~= nil, uuidn)
    local uuidw = xymb026.getUuidw()
    check("getUuidw", uuidw ~= nil, uuidw)
    local orig_amdata = xymb026.getAmdata()
    check("getAmdata", orig_amdata ~= nil, orig_amdata)
    local dev = xymb026.getDev()
    log.info("CHECK", "getDev", "未连接时返回:", dev or "(nil/超时,属预期)")

    ---------------- 阶段2: 设置(可逆) ----------------
    check("setName", xymb026.setName(TEST_NAME) == true)
    local newname = xymb026.getName()
    check("getName after set", newname == TEST_NAME, newname)
    check("setAmdata", xymb026.setAmdata(TEST_AMDATA) == true)
    local am = xymb026.getAmdata()
    check("getAmdata after set", am and am:upper() == TEST_AMDATA, am)
    -- 名称/广播数据重启后才反映到广播包(实测: 不重启广播仍是旧值)
    check("reboot", xymb026.reboot(5000) == true)
    log.info("PHASE2_DONE", "广播名称已改为 " .. TEST_NAME .. " 并已重启, 等待 BLE 扫描核对")

    ---------------- 阶段3: 透传回环 ----------------
    sys.subscribe("XYMB026_RX", function(data)
        log.info("ble rx", data)
        xymb026.write("PONG:" .. data)
    end)
    log.info("PHASE3_WAIT_CONNECT", "等待 ble_verify.py 连接(60s 超时)")
    local ok_conn, ctyp, cmac = sys.waitUntil("XYMB026_CONNECTED", 60000)
    check("ble connected", ok_conn, cmac)
    if ok_conn then
        -- 等对端 GATT 发现+notify使能+写 FFF2; 收到后 subscribe 里回 PONG
        local ok_rx, rxdata = sys.waitUntil("XYMB026_RX", 20000)
        check("ble rx data", ok_rx, rxdata)
        sys.wait(1500)  -- 留时间让 PONG notify 送达对端
        local ok_disc = xymb026.disconn(1)
        log.info("CHECK", "disconn(1) 返回", ok_disc)
        local ok_urc = sys.waitUntil("XYMB026_DISCONNECTED", 5000)
        check("ble disconnected", ok_urc or not xymb026.connected)
    end

    ---------------- 阶段4: 恢复 ----------------
    if orig_name then xymb026.setName(orig_name) end
    if orig_amdata then xymb026.setAmdata(orig_amdata) end
    xymb026.reboot(5000)
    log.info("RESTORED", "名称与广播数据已恢复并重启生效")

    log.info("RESULT", "pass=" .. pass, "fail=" .. fail)
    print(fail == 0 and "XYMB026_TEST_PASS" or "XYMB026_TEST_FAIL")
    os.exit(fail == 0 and 0 or 1)
end)

sys.run()
