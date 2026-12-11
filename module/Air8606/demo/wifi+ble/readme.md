# Air8606W 触屏切换 Wi-Fi 与 BLE

上电后，板载 Air6205 扫描 2.4 GHz 热点并连接指定网络。点击屏幕右上角的 **BLE**，开发板结束 Wi-Fi 连接，开始蓝牙广播。点击 **Wi-Fi**，开发板结束广播或断开手机，重新扫描并联网。模式由触屏手动切换。

## 硬件与固件

- 适用 Air8606W1～W5，使用 Air1602 主控、U3 位的 Air6205 和 1024×600 RGB / GT911 触屏。Air6205 通过 SPI2 与主控通信，片选、就绪和复位分别使用 GPIO4、GPIO42 和 GPIO43。[Air8606 硬件手册，第 7、11、19 节](https://docs.openluat.com/air8606/)
- Air1602 使用带 AirUI、WLAN 和 AirLink 蓝牙支持的配套固件。合宙的 Air160x V1032 支持 AirLink BLE。Air6205 也需要支持 Bluetooth RPC 的 SPI 配套固件。合宙发布的 Air6205 V1032 对应 Wi-Fi V32，并启用了 AirLink RPC。[合宙固件发行记录](https://gitee.com/openLuat/LuatOS/releases)

## 烧录与验证

1. 在 `config.lua` 中填写 `WIFI_SSID` 和 `WIFI_PASSWORD`。SSID 留空时只扫描，开放热点的密码留空。热点名按 UTF-8 字节匹配，包括大小写及全角、半角标点。[热点配置](config.lua)
2. 在 Luatools 的 Air1602 工程中加入本目录全部 8 个 `.lua` 文件，入口为 `main.lua`，选择主控串口并下载。启动日志应显示 `air8606_wifi_ble 1.0.1`，随后输出 `air6205 AirLink sver` 和从机上报的版本号。[Luatools 使用说明](https://docs.openluat.com/common/Luatools/)
3. 上电后查看屏幕上的热点列表和信号强度，连接成功后左侧显示「Wi-Fi 已联网」和分配到的 IPv4 地址。同名热点优先使用本次扫描中信号最强的 BSSID。点击 **Wi-Fi** 可重新扫描和连接。
4. 点击 **BLE**，等屏幕显示「BLE 广播中」。在手机 BLE 调试工具中连接 `Air8606-BLE`，打开服务 `FA00`，先订阅 `EA01` 的 Notify，再向 `EA02` 用文本格式写入 `hello`。手机应在 `EA01` 收到同样的 5 个字节，板上显示接收字节数。
5. 保持手机连接并点击 **Wi-Fi**，确认手机断开、屏幕重新显示热点和 IP。再次点击 **BLE** 可重新连接。若由手机主动断开，板子留在 BLE 模式并恢复广播。

## 根据日志定位故障

| 屏幕或 Luatools 日志 | 检查方法 |
| --- | --- |
| `热点关联超时` | 查看 `wifi.sta 连接` 对应的 SSID、BSSID、RSSI，以及后续的 `DISCONNECTED` 原因码。核对目标 2.4 GHz 热点的认证方式和密码。 |
| `Wi-Fi 已关联` 后出现 `获取 IP 超时` | 已观察到热点关联，请检查路由器的 DHCP 是否启用、地址池是否有可用地址。 |
| `peer does not support Bluetooth RPC` | 查看同次启动的 `AirLink sver` 和 `ble.init`。若重试后仍报错，核对 **U3 Air6205** 固件的 SPI 和 Bluetooth RPC 支持。官方 Air6205 V1032 对应上报值 32。 |

如需更新从机，在 USB2 枚举的串口中用目标日志确认 Air6205 的 DBG 口，通过 Luatools「下载固件」单独写入与该板 SPI 通道匹配的 Air6205 量产包。重新上电后先核对 `AirLink sver`，再测试 BLE。合宙提供了 V1032 公版下载，烧录前请核对所用板型的配套说明。[Air6205 V1032 公版固件](https://cdn18.luatos.com/files/Air6205/LuatOS_Air6205/netdrv_1.0.5_LuatOS-SoC_V1032_Air6205.soc) · [Air8606 下载接口，第 19.2 节](https://docs.openluat.com/air8606/)
