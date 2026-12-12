## 功能模块介绍

**Air1601**

1、main.lua：主程序入口，负责项目版本定义、看门狗初始化（超时9秒，每3秒喂狗）、加载 network_airlink 模块并启动系统调度

2、network_airlink.lua：AirLink 多网融合模块，核心功能包括：

   - 用实例接口 `airlink.setup(0, {...})` 建立 AirLink over UART 链路（UART2，2 Mbps）
   - 定时发送设备信息（BSP型号、当前时间）给对端 Air6208 模块
   - 每 20 秒用 `airlink.ping` 探测一次链路往返时延
   - 通过 HTTP GET 请求（间隔10秒）测试网络连通性
   - 订阅 AIRLINK_SDATA 事件接收对端数据

**Air6208**

模块内部已经烧录好官方 AirLink 从机固件（V1001，no-VM，不跑 Lua 脚本），只需接线供电即可，无需烧录任何脚本。

## 演示功能概述

本 demo 演示 Air1601 通过 AirLink over UART 外挂 Air6208 WiFi 模块实现联网功能，同时演示链路双向数据交互。

Air1601 相关资料参考：[Air1601/Air1602固件和Demo](https://docs.openluat.com/air1601/luatos/)

AirLink 通信协议说明参考：[AirLink协议介绍](https://docs.openluat.com/protocols/airlink/)

Air6208 相关资料参考：[Air6208固件版本](https://docs.openluat.com/air6208/product/firmware/)

AirLink 实例接口说明参考：仓库内 `components/airlink/INSTANCE_GUIDE.md` 第 3.4 节

## 演示硬件环境

1、Air1601 开发板 + Air6208 核心板各一块

2、TYPE-C USB 数据线两根（一根用于 Air1601 烧录脚本和日志打印，一根用于 Air6208 供电和日志打印）

Air1601 与 Air6208 AirLink over UART 连接方式如下：

| Air1601          | Air6208        | 说明                    |
| ---------------- | -------------- | ----------------------- |
| GPIO22 (TX)      | RX2 (J3-12)    | 主控发送接从机接收      |
| GPIO23 (RX)      | TX2 (J3-11)    | 主控接收接从机发送      |
| GND              | GND            | 必须共地                |

6208 侧只有 UART2 能做 AirLink（从机日志 `AirLink UART ready: UART2 @ 2000000`）。官方资料里的 TX3/RX3 属于模组 UART3，与 AirLink 无关。

## 演示软件环境

1、[LuaTools软件烧录工具](https://docs.openluat.com/common/Luatools/)

2、Air1601 内核固件：[LuatOS-SoC_V1034_Air1601_101.soc](https://docs.openluat.com/air1601/luatos/)，已开启 `LUAT_USE_AIRLINK_INSTANCE`，支持 `airlink.setup` 实例接口

3、Air6208 官方 AirLink 从机固件 [LuatOS-SoC_V1032_AIR6208.soc](https://docs.openluat.com/air6208/product/firmware/)（内部版本串 V1001），no-VM，不带 Lua 脚本

4、脚本目录：`Air1601_Air6208_uart/Air1601`（`main.lua` + `network_airlink.lua`）

## 演示核心步骤

1、按上表搭建硬件环境，两块板都通电

2、修改 `network_airlink.lua` 中的 `WIFI_SSID` / `WIFI_PASSWORD`（默认工厂路由器 `HJ` / `HJ@88888`，现场不同就改这两行）

3、Luatools 的脚本目录指到 `Air1601` 这一层，点「仅下载脚本」。若弹出「缺少库文件 / 是否添加默认库文件」点「取消」

   ⚠️ 不要点「全量下载底层+脚本」，避免把 6208 的 `.soc` 刷进 1601

4、每次重烧脚本后：**6208 断电 → 上电，再 RESET 1601**（Luatools 只自动重启 1601，从机 ARQ 会话会卡在旧状态）

5、启动设备，观察日志输出。Air1601 正常连接后日志示例：

```text
[I/user.main] Air1601_Air6208_airlink_wifi 001.999.000
[I/user.airlink] setup true rc=0
[I/user.airlink] 链路状态 true
[I/user.WiFi名称:] HJ
[I/user.airlink_wifi初始化完成]
[I/user.发送数据给对端设备] Air1601 xxx 当前airlink状态 true
[I/user.sdata入队] true
[I/user.ping] ok=true rtt=19ms echo=p
[I/user.网卡状态] true
[I/user.发起HTTP GET请求] https://httpbin.luatos.com/bytes/2048
[I/user.HTTP请求成功] 响应码 200 响应体长度 2048
```

6208 侧日志出现 `airlink ARQ2 ready ...`、`统计信息` 收发包数开始增长、`Tx drop: no active transport` 消失，即表示从机已看到主机。

## 硬件引脚说明

本 demo 使用的引脚配置：

| 功能            | Air1601      | Air6208     | 说明                       |
| --------------- | ------------ | ----------- | -------------------------- |
| AirLink UART TX | GPIO22       | RX2         | 交叉连接，8N1               |
| AirLink UART RX | GPIO23       | TX2         | 交叉连接，8N1               |
| 共地            | GND          | GND         | 必须接                     |

本机 GPIO22/23 实测对应 `uart_id = 2`（uart 自环扫描确认），**不要改成 3**。

## 注意事项

1、Air6208 仅支持 2.4G WiFi，不支持 5G WiFi

2、UART 波特率由 6208 从机固件写死 **2000000**，不能降速；`airlink.setup` 会自动配置主控 UART，无需再调用 `uart.setup()`

3、当前固件是 AirLink 实例模式，必须用 `airlink.setup(id, {...})`；旧接口 `airlink.start()` 在实例固件下静默返回 -1，表现为一直握手不上。`components/airlink/INSTANCE_GUIDE.md` 第 3.4 节给出的 6208 UART 配置与本 demo 一致

4、`airlink.ready()` 的判据是「最近 2 秒收到过对端命令」，会抖动，**不能当发送闸门**；脚本用 `link_ok` 锁存握手结果。判断双向通信请看 `ping ok=true`，`sdata入队 true` 只代表本机入队成功

5、6208 量产从机不会主动回 `AIRLINK_SDATA`，属正常现象，`AIRLINK_SDATA` 订阅为与 6205 参考版保持一致而保留

6、6208 全程不烧任何 Lua 脚本；每次重烧 1601 脚本后都要给 6208 断电上电，再 RESET 1601
