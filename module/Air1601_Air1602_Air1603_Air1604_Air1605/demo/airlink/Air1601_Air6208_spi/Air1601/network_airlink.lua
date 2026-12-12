--[[
@module  network_airlink
@summary airlink多网融合模块（Air1601 + Air6208，AirLink over SPI/HSPI）
@version 1.0
@date    2026.12.11
@usage
本demo演示的核心功能为（与 Air1601_Air6205_spi / Air1601_Air6208_uart 一致）：
1. 初始化 Air6208 外挂 WiFi 网络连接（AirLink over SPI）。
2. Air1601 与对端设备进行数据交互（sdata / ping / statistics）。
3. 通过 HTTP GET 请求测试网络连接情况。

与 6205 参考版的差异，由 6208 从机固件决定，不是设计选择：
- 6205 的 SPI 走标准 SPI 主机（MODE_SPI_MASTER，需接 RDY，20 MHz），
  由 legacy 的 exnetif.set_priority_order({airlink_wifi=...}) 内部配置。
- 6208 从机日志是 `HSPI ready INTEN=0x00000003`，走 XT804 的 HSPI
  寄存器协议，主机侧必须用 airlink.MODE_HSPI_MASTER，靠读寄存器判就绪，
  不接 RDY / IRQ；普通 MODE_SPI_MASTER 实测报「数据长度错误 tlen=...」，
  协议不匹配，不能用。
- 本机固件开启了 LUAT_USE_AIRLINK_INSTANCE，airlink.start() 静默返回 -1，
  所以必须用 airlink.setup(id, {...})，再按 exnetif 的顺序补
  wlan.init() / wlan.connect() / 等 IP。两套方式不能混用。
- 实测 setup HSPI true rc=0、ping ok=true rtt=19ms，说明现成固件已编译
  LUAT_USE_AIRLINK_HSPI_MASTER，无需重新出 .soc。
- 权威依据：components/airlink/INSTANCE_GUIDE.md 第 3.4 节的 6208 组合；
  第 9 节注明官方当时未完成 HSPI 实机验收，本 demo 的配置已由真机补齐。

接线（6208 板上丝印带 SPI_ 前缀，按官方 5.3 管脚定义图）：
    1601 SPI2_CLK  --> 6208 SPI_CLK
    1601 SPI2_MOSI --> 6208 SPI_MOSI
    1601 SPI2_MISO <-- 6208 SPI_MISO
    1601 GPIO4     --> 6208 SPI_CS
    GND            <-> GND
  6208 板上确实引出 RDY 和 IRQ，但 HSPI 不检查 RDY、不接 IRQ 走轮询，
  所以两根都不用接；CEN / VBAT 也不用接（两块板各自 USB 供电）。
]]

--============================================================
-- 配置区
--============================================================

local LINK_ID        = 0             -- airlink 实例 ID，与 UART/SPI 编号无关
local SPI_ID         = 2             -- 主控 SPI 控制器编号：SPI2
local SPI_CS         = 4             -- 主控片选 GPIO：GPIO4
local SPI_SPEED      = 1000000       -- 已验证速率，实际约 937500 Hz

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
    -- 1) 建链：实例模式接口，cs 必须显式配置；HSPI 不传 rdy
    local ok, rc = airlink.setup(LINK_ID, {
        drv    = "air6208",
        mode   = airlink.MODE_HSPI_MASTER,
        spi_id = SPI_ID,
        cs     = SPI_CS,
        speed  = SPI_SPEED,
    })
    log.info("airlink", "setup HSPI", tostring(ok), "rc=" .. tostring(rc))
    if not ok then
        log.error("airlink", "建链失败，检查固件是否编译 LUAT_USE_AIRLINK_HSPI_MASTER")
        return
    end

    -- 2) 等链路就绪，一旦等到就锁存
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
