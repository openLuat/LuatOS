## Air8000S Wi-Fi 从机 IoT 升级

本例在 Air8000 主控上运行。主控联网、AirLink 就绪后，使用从机当前的 `airlink.sver()` 向合宙 IoT 平台检查更新。有更新时同一次 GET 直接下载全量包，校验长度后交给 `airlink.sfota()`；平台返回无更新或刷写失败时不重启。

### 实机测试

1. 准备 Air8000 开发板、天线、USB 线和可联网的 SIM 卡。主控底层需支持 `AIRLINK_SFOTA_DONE`（Air8000 V2017 起）。
2. 在 IoT 项目中上传 `LuatOS_Air8000S_V<目标版本>.bin`，固件名选 `LuatOS_Air8000S`，开启允许升级和 AirLink 从机升级，并将测试设备纳入升级范围。目标版本须高于设备当前的 `airlink.sver()`。
3. 将该项目的 key 填到 `main.lua` 的 `PRODUCT_KEY`。用 LuaTools 将 `main.lua`、`check_wifi.lua` 以及仓库 `script/libs/` 中的 `exfotawifi.lua`、`httpplus.lua` 下载到主控。
4. 观察串口。收到刷写成功事件后示例会重启主控；重启后检查 `AIRLINK_READY` 日志中的 `version`，或等 `airlink.ready()` 后读 `airlink.sver()`，确认等于目标版本。

下载时按本次响应的 `Content-Length` 检查暂存空间。优先写 `/http_download/iot_wifi.bin`；目录不可写或空间不足时尝试 `/ram/iot_wifi.bin`，同时检查系统剩余堆内存。两处都不可用时返回错误码 `3`，不发起刷写。

平台限制每台设备每 10 分钟请求一次。复核刷写结果只需本地读版本，不必立即再请求平台。回调错误码及原因见 `script/libs/exfotawifi.lua` 的 `request` 说明。
