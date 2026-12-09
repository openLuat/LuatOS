--[[
@module xymb026
@summary 新一信息(Newbit) XY-MB026A BLE透传模块驱动
@version 1.0
@date    2026.12.09
@author  wendal
@usage
-- XY-MB026A 是 BLE 5.1 串口透传模块, 通过 UART 以 AT 指令配置, 蓝牙连接后自动进入透传模式
-- 默认参数: 波特率 9600, 名称 NB-(MAC), 广播间隔 200ms, 发射功率 0dbm, 透传服务 FFF0/FFF1(notify)/FFF2(write)
-- 注意: 上电或重启后模组会主动输出 +READY, 收到之前不要发送指令

local xymb026 = require("xymb026")

sys.taskInit(function()
    xymb026.setup({uart_id = 1, baud = 9600})
    sys.wait(200)
    log.info("ver", xymb026.getVer())
    log.info("mac", xymb026.getMac())
    log.info("name", xymb026.getName())
end)

-- 蓝牙连上/断开/收到透传数据, 通过 sys 消息通知
sys.subscribe("XYMB026_CONNECTED", function(typ, mac) log.info("ble connected", typ, mac) end)
sys.subscribe("XYMB026_DISCONNECTED", function(typ, mac) log.info("ble disconnected", typ, mac) end)
sys.subscribe("XYMB026_RX", function(data)
    log.info("ble rx", data)
    xymb026.write("echo:" .. data)   -- 透传回发
end)

sys.run()
]]

local xymb026 = {}

-- 波特率索引表, 与模组 AT+UART 参数一致
local BAUDS = {[0]=9600, 14400, 19200, 38400, 57600, 115200, 230400}

-- 发射功率索引表(dbm), 与模组 AT+TXPOWER 参数一致
local TXPOWERS = {[0]=10, 8, 6, 4, 2, 0, -2, -5, -10, -16}

local uart_id = 1
local baud = 9600
local debug_on = false

local rxbuf = ""            -- 串口接收缓存
local at_busy = false       -- AT 指令单发令牌
local at_expect = nil       -- 当前指令期待的响应前缀, 如 "MAC" / "NAME" / nil(等OK/ERROR)
local at_result = nil       -- 当前指令解析出的响应内容
local flush_timer = nil     -- 透传数据冲刷定时器
local ready_flag = false    -- 收到过 +READY

xymb026.connected = false   -- 蓝牙连接状态, 由 +CONNECTED/+DISCONNECTED URC 维护

local AT_DONE = "XYMB026_AT_DONE"

local function dlog(...)
    if debug_on then log.info("xymb026", ...) end
end

-- 收到一行完整数据时的 URC 处理, 返回 true 表示已按 URC 处理
local function handle_urc(line)
    if line:sub(1, 6) == "+READY" then
        ready_flag = true
        sys.publish("XYMB026_READY")
        return true
    end
    if line:sub(1, 11) == "+CONNECTED:" then
        local typ, mac = line:sub(12):match("(%d),%s*(%x+)")
        xymb026.connected = true
        sys.publish("XYMB026_CONNECTED", tonumber(typ), mac)
        return true
    end
    if line:sub(1, 14) == "+DISCONNECTED:" then
        local typ, mac = line:sub(15):match("(%d),%s*(%x+)")
        xymb026.connected = false
        sys.publish("XYMB026_DISCONNECTED", tonumber(typ), mac)
        return true
    end
    return false
end

-- AT 模式下的一行响应处理
local function handle_at_line(line)
    dlog("at line", line)
    if handle_urc(line) then return end
    if line == "OK" then
        at_result = at_result or true
        sys.publish(AT_DONE, true)
        return
    end
    if line == "ERROR" then
        sys.publish(AT_DONE, false)
        return
    end
    -- +XXX: value 形式
    local key, val = line:match("^%+(%u+):%s*(.*)$")
    if key then
        if at_expect and key == at_expect then
            at_result = val
            sys.publish(AT_DONE, true)
        else
            dlog("unmatched resp", key, val)
        end
    end
end

-- 把缓存里的数据按透传数据抛出
local function flush_data()
    if #rxbuf > 0 then
        dlog("rx data", #rxbuf)
        sys.publish("XYMB026_RX", rxbuf)
        rxbuf = ""
    end
end

-- 缓存以 + 开头但没等到完整行时的延时冲刷(避免透传数据里的单个 + 被卡住)
local function start_flush_timer()
    if flush_timer then return end
    flush_timer = sys.timerStart(function()
        flush_timer = nil
        if not at_busy then flush_data() end
    end, 200)
end

-- 是否是 URC 的(不完整)前缀
local function maybe_urc_prefix(s)
    local sigs = {"+READY", "+CONNECTED:", "+DISCONNECTED:"}
    for _, sig in ipairs(sigs) do
        if #s < #sig and sig:sub(1, #s) == s then return true end
    end
    return false
end

local function process_rx()
    while #rxbuf > 0 do
        if at_busy then
            -- AT 模式: 按行解析
            local nl = rxbuf:find("\n", 1, true)
            if not nl then return end
            local line = rxbuf:sub(1, nl):gsub("[%c]+$", "")
            rxbuf = rxbuf:sub(nl + 1)
            handle_at_line(line)
        else
            -- 非 AT 模式: 区分 URC 和透传数据
            if rxbuf:sub(1, 1) == "+" then
                local nl = rxbuf:find("\n", 1, true)
                if nl then
                    local line = rxbuf:sub(1, nl):gsub("[%c]+$", "")
                    rxbuf = rxbuf:sub(nl + 1)
                    if not handle_urc(line) then
                        sys.publish("XYMB026_RX", line)
                    end
                elseif maybe_urc_prefix(rxbuf) then
                    -- 可能是 URC 的片段(实测 +CONNECTED 会分包到达), 等后续数据
                    start_flush_timer()
                    return
                else
                    flush_data()
                end
            else
                flush_data()
            end
        end
    end
end

local function on_uart_recv(id, len)
    while true do
        local s = uart.read(id, 4096)
        if not s or #s == 0 then break end
        rxbuf = rxbuf .. s
    end
    process_rx()
end

--[[
发送 AT 指令并等待响应(协程内阻塞, 只能在 task 里调用)
@api xymb026.cmd(cmd, expect, timeout)
@string cmd 不带 \r\n 的指令内容, 如 "AT+NAME?"
@string expect 可选, 期待的响应 key(不含 + 和冒号), 如 "MAC"; 不传则等待 OK/ERROR
@number timeout 可选, 超时毫秒, 默认 1000
@return bool 是否成功
@return any 成功且 expect 有效时为响应值, 失败时为 nil/"ERROR"/"timeout"
@usage
local ok, ver = xymb026.cmd("AT+VER?", "VER")
]]
function xymb026.cmd(cmd, expect, timeout)
    while at_busy do sys.wait(20) end
    at_busy = true
    at_result = nil
    at_expect = expect
    local co = coroutine.running()
    sys.subscribe(AT_DONE, co)
    uart.write(uart_id, cmd .. "\r\n")
    local message = {sys.wait(timeout or 1000)}
    sys.unsubscribe(AT_DONE, co)
    at_expect = nil
    at_busy = false
    if message[1] == AT_DONE then
        if message[2] then
            return true, at_result
        end
        return false, "ERROR"
    end
    return false, "timeout"
end

--[[
初始化 xymb026 模块
@api xymb026.setup(opts)
@table opts 配置表: uart_id(默认1), baud(默认9600), debug(默认false)
@return nil
@usage
xymb026.setup({uart_id = 1, baud = 9600, debug = true})
]]
function xymb026.setup(opts)
    opts = opts or {}
    uart_id = opts.uart_id or 1
    baud = opts.baud or 9600
    debug_on = opts.debug and true or false
    rxbuf = ""
    uart.setup(uart_id, baud, 8, 1, uart.NONE)
    uart.on(uart_id, "receive", on_uart_recv)
end

--[[
等待模组 +READY(上电/重启提示)
@api xymb026.waitReady(timeout)
@number timeout 超时毫秒, 默认 3000
@return bool 收到返回 true
]]
function xymb026.waitReady(timeout)
    if ready_flag then return true end
    local ok = sys.waitUntil("XYMB026_READY", timeout or 3000)
    return ok
end

--==================== 查询类 ====================

--[[
查询软件版本
@api xymb026.getVer()
@return string 如 "V0.0.1", 失败返回 nil
]]
function xymb026.getVer()
    local ok, val = xymb026.cmd("AT+VER?", "VER")
    if ok then return val end
end

--[[
查询模组 MAC 地址
@api xymb026.getMac()
@return string 12 位 HEX 大写, 如 "C0D11FF2A02A", 失败返回 nil
]]
function xymb026.getMac()
    local ok, val = xymb026.cmd("AT+MAC?", "MAC")
    if ok then return val end
end

--[[
查询设备名称
@api xymb026.getName()
@return string 设备名称, 失败返回 nil
]]
function xymb026.getName()
    local ok, val = xymb026.cmd("AT+NAME?", "NAME")
    if ok then return val end
end

--[[
查询广播状态
@api xymb026.getAdv()
@return number 1=广播中 0=已关闭, 失败返回 nil
]]
function xymb026.getAdv()
    local ok, val = xymb026.cmd("AT+ADV?", "ADV")
    if ok then return tonumber(val) end
end

--[[
查询串口波特率
@api xymb026.getBaud()
@return number 波特率索引(0~6), 失败返回 nil
@return number 实际波特率, 如 9600
]]
function xymb026.getBaud()
    local ok, val = xymb026.cmd("AT+UART?", "UART")
    if ok then
        local idx = tonumber(val)
        return idx, BAUDS[idx]
    end
end

--[[
查询当前已连接的设备
@api xymb026.getDev()
@return string 如 "1,4851C5F87838" (类型,MAC), 未连接或失败返回 nil
]]
function xymb026.getDev()
    local ok, val = xymb026.cmd("AT+DEV?", "DEV")
    if ok and val and #val > 0 then return val end
end

--[[
查询广播间隔
@api xymb026.getAintvl()
@return number 广播间隔(毫秒), 失败返回 nil
]]
function xymb026.getAintvl()
    local ok, val = xymb026.cmd("AT+AINTVL?", "AINTVL")
    if ok then return tonumber(val) end
end

--[[
查询发射功率
@api xymb026.getTxpower()
@return number 功率索引(0~9), 失败返回 nil
@return number 实际功率 dbm
]]
function xymb026.getTxpower()
    local ok, val = xymb026.cmd("AT+TXPOWER?", "TXPOWER")
    if ok then
        local idx = tonumber(val)
        return idx, TXPOWERS[idx]
    end
end

--[[
查询 BLE 主服务 UUID
@api xymb026.getUuids()
@return string 如 "FFF0", 失败返回 nil
]]
function xymb026.getUuids()
    local ok, val = xymb026.cmd("AT+UUIDS?", "UUIDS")
    if ok then return val end
end

--[[
查询 BLE 读(notify)通道 UUID
@api xymb026.getUuidn()
@return string 如 "FFF1", 失败返回 nil
]]
function xymb026.getUuidn()
    local ok, val = xymb026.cmd("AT+UUIDN?", "UUIDN")
    if ok then return val end
end

--[[
查询 BLE 写通道 UUID
@api xymb026.getUuidw()
@return string 如 "FFF2", 失败返回 nil
]]
function xymb026.getUuidw()
    local ok, val = xymb026.cmd("AT+UUIDW?", "UUIDW")
    if ok then return val end
end

--[[
查询自定义广播数据
@api xymb026.getAmdata()
@return string HEX 字符串( Manufacturer Specific Data ), 失败返回 nil
]]
function xymb026.getAmdata()
    local ok, val = xymb026.cmd("AT+AMDATA?", "AMDATA")
    if ok then return val end
end

--==================== 设置类 ====================

--[[
设置设备名称, 立即生效
@api xymb026.setName(name)
@string name 不超过 20 字节
@return bool 成功返回 true
]]
function xymb026.setName(name)
    assert(type(name) == "string" and #name <= 20, "name must be string <= 20 bytes")
    return (xymb026.cmd("AT+NAME=" .. name))
end

--[[
设置广播状态, 立即生效, 复位重启后恢复广播
@api xymb026.setAdv(on)
@bool on true=开启广播 false=关闭广播
@return bool 成功返回 true
]]
function xymb026.setAdv(on)
    return (xymb026.cmd("AT+ADV=" .. (on and "1" or "0")))
end

--[[
设置串口波特率, 成功后本驱动会自动按新波特率重开串口
@api xymb026.setBaud(idx)
@number idx 0:9600/1:14400/2:19200/3:38400/4:57600/5:115200/6:230400, 也支持直接填波特率数值
@return bool 成功返回 true
]]
function xymb026.setBaud(idx)
    if BAUDS[idx] == nil then
        -- 尝试按实际波特率找索引
        for i = 0, 6 do
            if BAUDS[i] == idx then idx = i break end
        end
    end
    assert(BAUDS[idx] ~= nil, "invalid baud index")
    local ok = xymb026.cmd("AT+UART=" .. idx)
    if ok then
        baud = BAUDS[idx]
        sys.wait(100)
        uart.setup(uart_id, baud, 8, 1, uart.NONE)
        return true
    end
    return false
end

--[[
断开蓝牙连接
@api xymb026.disconn(mode)
@number mode 0=断开所有连接的从设备 1=主动断开与主机端设备的连接(模组做从机时用 1)
@return bool 成功返回 true
@return string 如 "1,4851C5F87838"
]]
function xymb026.disconn(mode)
    return xymb026.cmd("AT+DISCONN=" .. (mode or 1), "DISCONN")
end

--[[
修改广播间隔, 重启后生效
@api xymb026.setAintvl(ms)
@number ms 20~10000, 单位毫秒
@return bool 成功返回 true
]]
function xymb026.setAintvl(ms)
    assert(type(ms) == "number" and ms >= 20 and ms <= 10000, "aintvl must be 20~10000")
    return (xymb026.cmd("AT+AINTVL=" .. ms))
end

--[[
修改发射功率, 重启后生效
@api xymb026.setTxpower(idx)
@number idx 0:+10/1:+8/2:+6/3:+4/4:+2/5:0/6:-2/7:-5/8:-10/9:-16 dbm
@return bool 成功返回 true
]]
function xymb026.setTxpower(idx)
    assert(TXPOWERS[idx] ~= nil, "invalid txpower index")
    return (xymb026.cmd("AT+TXPOWER=" .. idx))
end

--[[
设置模组 MAC 地址, 重启后生效
@api xymb026.setMac(mac)
@string mac 12 位 HEX, 如 "C0D11FF2A02A"; 注意: 出厂复位(AT+RESET)不会恢复 MAC
@return bool 成功返回 true
]]
function xymb026.setMac(mac)
    assert(type(mac) == "string" and mac:match("^%x%x%x%x%x%x%x%x%x%x%x%x$"), "mac must be 12 hex chars")
    return (xymb026.cmd("AT+MAC=" .. mac))
end

local function set_uuid(key, uuid)
    assert(type(uuid) == "string" and uuid:match("^%x+$") and (#uuid == 4 or #uuid == 32),
        "uuid must be 16bit(4 hex) or 128bit(32 hex)")
    return (xymb026.cmd("AT+" .. key .. "=" .. uuid))
end

--[[
设置 BLE 主服务 UUID, 重启后生效
@api xymb026.setUuids(uuid)
@string uuid 16bit("FFF0") 或 128bit(32位hex)
@return bool 成功返回 true
]]
function xymb026.setUuids(uuid) return set_uuid("UUIDS", uuid) end

--[[
设置 BLE 读(notify)通道 UUID, 重启后生效
@api xymb026.setUuidn(uuid)
@string uuid 16bit("FFF1") 或 128bit(32位hex)
@return bool 成功返回 true
]]
function xymb026.setUuidn(uuid) return set_uuid("UUIDN", uuid) end

--[[
设置 BLE 写通道 UUID, 重启后生效
@api xymb026.setUuidw(uuid)
@string uuid 16bit("FFF2") 或 128bit(32位hex)
@return bool 成功返回 true
]]
function xymb026.setUuidw(uuid) return set_uuid("UUIDW", uuid) end

--[[
设置自定义广播数据(Manufacturer Specific Data)
@api xymb026.setAmdata(hex)
@string hex 0~29 字节的 HEX 字符串, 如 "3132333435" 表示 "12345"
@return bool 成功返回 true
]]
function xymb026.setAmdata(hex)
    assert(type(hex) == "string" and #hex % 2 == 0 and #hex <= 58 and hex:match("^%x*$"), "amdata must be 0~29 bytes hex")
    return (xymb026.cmd("AT+AMDATA=" .. hex))
end

--[[
模组重启, 成功后模组会输出 +READY
@api xymb026.reboot(timeout)
@number timeout 等待 +READY 的超时毫秒, 默认 3000
@return bool 成功返回 true
]]
function xymb026.reboot(timeout)
    ready_flag = false
    local ok = xymb026.cmd("AT+REBOOT=1")
    if ok then
        return xymb026.waitReady(timeout or 3000)
    end
    return false
end

--[[
恢复出厂设置, 重启后生效; 注意: MAC 地址修改后不可通过本指令恢复
@api xymb026.reset()
@return bool 成功返回 true
]]
function xymb026.reset()
    return (xymb026.cmd("AT+RESET=1"))
end

--==================== 透传 ====================

--[[
发送透传数据(蓝牙已连接时, 数据经 FFF1 通道发给对端; 未连接时模组会按 AT 解析, 一般不要用)
@api xymb026.write(data)
@string data 要发送的数据
@return bool 是否写入成功
@usage
sys.subscribe("XYMB026_RX", function(data) log.info("rx", data) end)  -- 接收透传数据
xymb026.write("hello")
]]
function xymb026.write(data)
    return uart.write(uart_id, data) == #data
end

return xymb026
