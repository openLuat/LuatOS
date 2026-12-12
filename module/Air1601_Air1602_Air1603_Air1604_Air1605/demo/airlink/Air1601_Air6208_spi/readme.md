## 功能模块介绍

**Air1601**

1、main.lua：主程序入口，负责项目版本定义、看门狗初始化（超时9秒，每3秒喂狗）、加载 network_airlink 模块并启动系统调度

2、network_airlink.lua：AirLink 多网融合模块，核心功能包括：

   - 用实例接口 `airlink.setup(0, {...})` 建立 AirLink over SPI 链路（HSPI 主机，SPI2，1 MHz）
   - 定时发送设备信息（BSP型号、当前时间）给对端 Air6208 模块
   - 每 20 秒用 `airlink.ping` 探测一次链路往返时延
   - 通过 HTTP GET 请求（间隔10秒）测试网络连通性
   - 订阅 AIRLINK_SDATA 事件接收对端数据

**Air6208**

模块内部已经烧录好官方 AirLink 从机固件（V1001，no-VM，不跑 Lua 脚本），只需接线供电即可，无需烧录任何脚本。从机走 HSPI 从机协议，主机侧必须用 `airlink.MODE_HSPI_MASTER`。

## 演示功能概述

本 demo 演示 Air1601 通过 AirLink over SPI（HSPI）外挂 Air6208 WiFi 模块实现联网功能，同时演示链路双向数据交互。

Air1601 相关资料参考：[Air1601/Air1602固件和Demo](https://docs.openluat.com/air1601/luatos/)

AirLink 通信协议说明参考：[AirLink协议介绍](https://docs.openluat.com/protocols/airlink/)

Air6208 相关资料参考：[Air6208固件版本](https://docs.openluat.com/air6208/product/firmware/)

AirLink 实例接口说明参考：仓库内 `components/airlink/INSTANCE_GUIDE.md` 第 3.4 节

## 演示硬件环境

1、Air1601 开发板 + Air6208 核心板各一块

2、TYPE-C USB 数据线两根（一根用于 Air1601 烧录脚本和日志打印，一根用于 Air6208 供电和日志打印）

Air1601 与 Air6208 AirLink over SPI 连接方式如下（6208 板上丝印带 `SPI_` 前缀）：

| Air1601      | Air6208      | 说明                    |
| ------------ | ------------ | ----------------------- |
| SPI2_CLK     | SPI_CLK      | SPI时钟，主机输出       |
| SPI2_MOSI    | SPI_MOSI     | 主出从入，同名直连      |
| SPI2_MISO    | SPI_MISO     | 主入从出，同名直连      |
| GPIO4        | SPI_CS       | 片选，主机输出          |
| GND          | GND          | 必须共地                |

6208 板上还引出 `RDY` 和 `IRQ`，但 HSPI 靠读寄存器判断就绪、不接 IRQ 走轮询，**两根都不用接**；`CEN` / `VBAT` 也不用接（两块板各自 USB 供电）。

## 演示软件环境

1、[LuaTools软件烧录工具](https://docs.openluat.com/common/Luatools/)

2、Air1601 内核固件：[LuatOS-SoC_V1034_Air1601_101.soc](https://docs.openluat.com/air1601/luatos/)，已开启 `LUAT_USE_AIRLINK_INSTANCE` 且**现成固件已编译 `LUAT_USE_AIRLINK_HSPI_MASTER`**，无需重新出 .soc

3、Air6208 官方 AirLink 从机固件 [LuatOS-SoC_V1032_AIR6208.soc](https://docs.openluat.com/air6208/product/firmware/)（内部版本串 V1001），no-VM，不带 Lua 脚本；启动日志有 `HSPI ready INTEN=0x00000003`

4、脚本目录：`Air1601_Air6208_spi/Air1601`（`main.lua` + `network_airlink.lua`）

## 演示核心步骤

1、按上表搭建硬件环境，两块板都通电

2、修改 `network_airlink.lua` 中的 `WIFI_SSID` / `WIFI_PASSWORD`（默认工厂路由器 `HJ` / `HJ@88888`，现场不同就改这两行）

3、Luatools 的脚本目录指到 `Air1601` 这一层，点「仅下载脚本」。若弹出「缺少库文件 / 是否添加默认库文件」点「取消」

   ⚠️ 不要点「全量下载底层+脚本」，避免把 6208 的 `.soc` 刷进 1601

4、每次重烧脚本后：**6208 断电 → 上电，再 RESET 1601**（Luatools 只自动重启 1601，从机会话会卡在旧状态）

5、启动设备，观察日志输出。Air1601 正常连接后日志示例：

```text
[I/user.main] Air1601_Air6208_airlink_spi 001.999.000
[I/user.airlink] setup HSPI true rc=0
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

底层日志还会出现 `spi_set_config 398:spi2 目标速度1000000 实际速度937500` 和 `luat_airlink_hspi HOST INT enable done`，属正常。6208 侧 `Tx drop: no active transport` 消失、`统计信息` 收发包数开始增长即表示从机已看到主机。

## 硬件引脚说明

本 demo 使用的 Air1601 引脚配置：

| 功能         | 引脚        | 说明                             |
| ------------ | ----------- | -------------------------------- |
| SPI2_CLK     | 板丝印同名  | 接 6208 SPI_CLK                  |
| SPI2_MOSI    | 板丝印同名  | 接 6208 SPI_MOSI                 |
| SPI2_MISO    | 板丝印同名  | 接 6208 SPI_MISO                 |
| HSPI CS      | GPIO4       | 软件控制的普通 GPIO，接 6208 SPI_CS |

CS 是软件 GPIO，源码注释里 1601 可用的 CS 引脚为 4/8/37；换脚时同步改 `network_airlink.lua` 的 `SPI_CS`。

## 注意事项

1、Air6208 仅支持 2.4G WiFi，不支持 5G WiFi

2、**必须用 `airlink.MODE_HSPI_MASTER`，不能用普通 `MODE_SPI_MASTER`**：6208 从机是 XT804 的 HSPI 寄存器协议，普通 SPI 帧模式实测报「数据长度错误 tlen=...」。6205 参考 demo 的 `GPIO13/RDY`、`GPIO12/WIFI_EN` 接法属于 6205，**不能照搬到 6208**

3、当前固件是 AirLink 实例模式，必须用 `airlink.setup(id, {...})`；旧接口 `airlink.start()` 在实例固件下静默返回 -1，表现为一直握手不上。`cs` 必须显式配置，HSPI 不传 `rdy`

4、`airlink.ready()` 的判据是「最近 2 秒收到过对端命令」，会抖动，**不能当发送闸门**；脚本用 `link_ok` 锁存握手结果。判断双向通信请看 `ping ok=true`，`sdata入队 true` 只代表本机入队成功

5、6208 量产从机不会主动回 `AIRLINK_SDATA`，属正常现象，`AIRLINK_SDATA` 订阅为与 6205 参考版保持一致而保留

6、6208 全程不烧任何 Lua 脚本；每次重烧 1601 脚本后都要给 6208 断电上电，再 RESET 1601
