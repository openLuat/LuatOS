--[[
@module  network_airlink
@summary airlink多网融合模块（Air1601 + Air6208，AirLink over UART）
@version 1.0
@date    2026.12.11
@usage
本demo演示的核心功能为（与 Air1601_Air6205_uart 一致）：
1. 初始化 Air6208 外挂 WiFi 网络连接（AirLink over UART）。
2. Air1601 与对端设备进行数据交互（sdata / ping / statistics）。
3. 通过 HTTP GET 请求测试网络连接情况。

与 6205 参考版的差异只在"建链那一段的接口"，由固件决定，不是设计选择：
- 6205 版走 legacy 的 exnetif.set_priority_order({airlink_wifi=...})，
  内部使用 airlink.init/config/start。
- 本机固件开启了 LUAT_USE_AIRLINK_INSTANCE，luat_airlink_start() 第一行
  就 return -1，airlink.start() 是静默失败，所以必须用
  airlink.setup(id, {...})，再按 exnetif 的顺序补
  wlan.init() / wlan.connect() / 等 IP。两套方式不能混用。
- 权威依据：components/airlink/INSTANCE_GUIDE.md 第 3.4 节给出的
  drv="air6208" + MODE_UART + uart_id=2 + baudrate=2000000 组合。

接线（以本机实物板丝印为准，2026-12-10 真机跑通）：
    1601 GPIO22 (TX) --> 6208 RX2 (J3-12)
    1601 GPIO23 (RX) <-- 6208 TX2 (J3-11)
    GND             <-> 6208 GND
6208 侧只有 UART2 能做 AirLink，波特率被从机固件写死 2 Mbps。
官方文档示例里的 TX3/RX3 是模组 UART3，与 AirLink 无关；
本机 GPIO22/23 实测对应 uart_id=2（自环扫描确认），不要改成 3。
]]

--============================================================
-- 配置区
--============================================================

local LINK_ID        = 0             -- airlink 实例 ID，与 UART/SPI 编号无关
local UART_ID        = 2             -- 6208 只有 UART2 能做 AirLink，固定填 2
local UART_BAUD      = 2000000       -- 6208 固件写死 2 Mbps，不能改小

-- 出厂默认连工厂路由器 HJ（仓库内其它出厂工程的既定约定）
-- 现场热点不同时，只改这两行；6208 仅支持 2.4G，不支持 5G
local WIFI_SSID      = "HJ"
local WIFI_PASSWORD  = "HJ@88888"

local SDATA_INTERVAL = 1000          -- sdata 发送间隔，ms
local PING_INTERVAL  = 20000         -- airlink ping 间隔，ms
local HTTP_URL       = "https://httpbin.luatos.com/bytes/2048"
local HTTP_INTERVAL  = 10000         -- HTTP 请求间隔，ms

-- 链路握手成功后锁存。ready() 的判据是"最近 2 秒收到过对端命令"，会抖动，
-- 不能拿来当长期闸门；锁存后用 link_ok 控制后续任务。
local link_ok = false

--============================================================
-- 一、初始化网络（对应 6205 版的 init_airlink_net）
--============================================================

local function init_airlink_net()
    -- 1) 建链：实例模式接口，setup 会配置主控 UART，无需再 uart.setup()
    local ok, rc = airlink.setup(LINK_ID, {
        drv      = "air6208",
        mode     = airlink.MODE_UART,
        uart_id  = UART_ID,
        baudrate = UART_BAUD,
    })
    log.info("airlink", "setup", tostring(ok), "rc=" .. tostring(rc))
    if not ok then
        log.error("airlink", "建链失败，检查固件是否支持实例模式及 UART 传输")
        return
    end

    -- 2) 等链路就绪（6208 会在 1~2 秒内回 devinfo），一旦等到就锁存
    for _ = 1, 100 do
        if airlink.ready(LINK_ID) then
            link_ok = true
            break
        end
        sys.wait(100)
    end
    log.info("airlink", "链路状态", tostring(link_ok))
    if not link_ok then
        log.error("airlink", "等链路超时(10s)，跳过 WiFi/HTTP；检查接线后给 6208 断电上电，再 RESET 1601")
        return
    end

    -- 3) 初始化 WiFi 并连接路由器（等同 exnetif 内部的做法）
    wlan.init()
    sys.wait(1000)
    log.info("WiFi名称:", WIFI_SSID)
    if not wlan.connect(WIFI_SSID, WIFI_PASSWORD) then
        log.error("WiFi连接失败")
        return
    end
    log.info("airlink_wifi初始化完成")
end

--============================================================
-- 二、数据交互（对应 6205 版的 airlink_sdata_Air6205）
--============================================================

local function airlink_sdata_Air6208()
    while 1 do
        -- os.date() 用的是未同步的 RTC，日志里显示 2020 年属正常，不影响功能
        local data = rtos.bsp() .. " " .. os.date()
        log.info("发送数据给对端设备", data, "当前airlink状态", airlink.ready(LINK_ID))
        -- sdata() 返回的是"是否成功入队"，不等于对端已收到；
        -- 双向通信请用下面的 ping 结果判断
        local enqueued = airlink.sdata(data)
        log.info("sdata入队", tostring(enqueued))
        sys.wait(SDATA_INTERVAL)
        log.info("ticks", mcu.ticks(), hmeta.chip(), hmeta.model(), hmeta.hwver())
        pcall(airlink.statistics, LINK_ID)
    end
end

-- airlink ping：对 AirLink 对端的回显探测，不是互联网 ICMP ping
-- 第三个参数是实例 ID；结果由 AIRLINK_PING_RESULT 事件返回
local function airlink_ping_task()
    sys.wait(3000)
    while true do
        if link_ok then
            local reqid = airlink.ping("p", 2000, LINK_ID)
            log.info("ping已发送", "reqid=" .. tostring(reqid))
        end
        sys.wait(PING_INTERVAL)
    end
end

--============================================================
-- 三、HTTP 连通性测试（对应 6205 版的 http_get_test）
--============================================================

local function http_get_test()
    while true do
        sys.wait(HTTP_INTERVAL)
        if not link_ok then
            -- 链路没建起来时不再刷 HTTP -8，避免把"链路故障"误读成"网络故障"
            log.info("链路未就绪，跳过HTTP测试")
        else
            log.info("网卡状态", netdrv.ready(socket.LWIP_STA))
            log.info("发起HTTP GET请求", HTTP_URL)
            local code, _, body = http.request("GET", HTTP_URL, nil, nil, {
                timeout = 9000,
                adapter = socket.LWIP_STA
            }).wait()
            if code == 200 then
                log.info("HTTP请求成功", "响应码", code, "响应体长度", body and #body)
                sys.publish("打印网卡信息", "succeeded")
            else
                log.error("HTTP请求失败", "错误码", code)
                sys.publish("打印网卡信息", "failed")
            end
        end
    end
end

--============================================================
-- 四、事件订阅（对应 6205 版）
--============================================================

-- 6208 量产从机是 no-VM 固件，不会主动回 AIRLINK_SDATA；
-- 订阅保留是为了与 6205 参考版功能一致，双向通信看 ping 结果。
local function airlink_sdata(data)
    log.info("收到AIRLINK_SDATA!!", data)
end
sys.subscribe("AIRLINK_SDATA", airlink_sdata)

sys.subscribe("AIRLINK_PING_RESULT", function(reqid, ok, value, echo)
    if ok then
        log.info("ping", "ok=true", "rtt=" .. tostring(value) .. "ms", "echo=" .. tostring(echo))
    else
        log.info("ping", "ok=false", tostring(value))
    end
end)

--============================================================
-- 五、启动入口
--============================================================

sys.taskInit(init_airlink_net)
sys.taskInit(airlink_sdata_Air6208)
sys.taskInit(airlink_ping_task)
sys.taskInit(http_get_test)
