# K8902 电子工牌出厂工程 · 业务版

> 本工程适用于 Air8902 V0 电子工牌。设备上电后直接进入工牌业务模式，支持通过 EBOOK 平台换图、PSM+ 待机、OTA 和电量上报。

## 一、已支持的硬件型号

| 产品 | 主控 | 显示屏 | 联网方式 |
| --- | --- | --- | --- |
| K8902 电子工牌（Air8902 V0） | Air780EHM | JD7601，3.7 英寸六色墨水屏，480 × 720 像素竖屏 | 4G，使用可联网的 SIM 卡 |

| 硬件功能 | LuatOS 配置 |
| --- | --- |
| 墨水屏数据总线 | SPI0，20 MHz，Mode 0。GPIO8 为 CS，GPIO9 为 MOSI，GPIO11 为 SCLK |
| 墨水屏控制 | GPIO10 为 DC，GPIO2 为 RST，GPIO1 为 BUSY，GPIO22 控制屏电源 |
| 工牌侧键 | `gpio.PWR_KEY`，低电平按下 |
| USB 插拔检测 | `gpio.WAKEUP1` 检测 VBUS |
| 外置看门狗 | GPIO24 喂狗。24 小时维护周期对应 Air153D 长周期档 |

## 二、演示效果

1. 首次正常开机时，工牌显示内置默认图。
2. 打开 [EBOOK 平台](https://ebook.luatos.com/)，选择「K8902 工牌」。用工牌背面的设备码进入图库，也可通过合宙 IoT 账号登录，按页面提示确认设备。
3. 将图片上传并设为当前图。标准六色要求 480 × 720 像素的竖版 JPG 或 PNG，多级色彩由网页等比缩放并居中留边。短按工牌侧键，等待 4G 取图和全屏刷新完成。
4. 刷新结束后画面继续显示。拔掉 USB 后，工牌在空闲时进入 PSM+ 待机。

## 三、架构概览

### 目录结构

~~~text
code/
├── main.lua             # 业务入口、项目名和脚本版本
├── gallery.lua          # 设备码、平台取图、屏幕、按键与低功耗
├── gallery_fota.lua     # OTA 查询、下载及重启协调
├── gallery_cloud.lua    # 电池电压采集与 AirCloud 上报
├── libs/
│   ├── libfota3.lua     # 合宙 OTA 扩展库
│   ├── excloud.lua      # AirCloud 扩展库
│   ├── exepd_ist7601.lua # Fast 双相刷新驱动
│   ├── exmtn.lua        # excloud 依赖
│   └── httpplus.lua     # excloud 依赖
└── res/
    └── default_badge.bin # 内置六色工牌图
~~~

### 功能模块

| 模块 | 运行逻辑 |
| --- | --- |
| 设备码 | 正常开机完成启动维护后，请求平台 `/generate`。`prod` 固定为 `K8902`，`imei` 取自 `hmeta.devid()`，成功时将 `value.code` 打印到 `gallery.device_code` 日志。 |
| 平台取图 | 短按侧键后，通过 4G 调用平台 `/list`，使用 `hmeta.devid()` 作为 `code`，请求 `type=badge`、`page=1`、`size=3`。设备取 `records[1].uri`，加上 `https://api.luatos.com` 后下载。 |
| 刷屏 | 设备将点阵下载至 RAM 临时文件。172,800 字节的点阵使用标准六色全刷，345,600 字节的点阵使用常规 Fast 双相。Fast 点阵在送屏时转正 180°。刷新成功后记录状态，关闭屏电源后继续保留画面。 |
| 默认图 | 正常开机时，若暂无刷屏记录，则从 `/luadb/default_badge.bin` 读取内置图。平台没有当前图或本次下载失败时，已有画面会保留。 |
| 低功耗 | USB 拔出后，设备空闲时进入 PSM+。短按侧键唤醒并恢复 4G 取图。插入 USB 可唤醒设备，USB 接入期间保持常规模式。 |
| 定时维护 | 正常开机时喂狗一次，之后每 24 小时维护一次，PSM+ 期间由 2 号深度休眠定时器唤醒。每轮通过 GPIO24 喂狗、用 `libfota3` 检查 OTA，并通过 `excloud` 上报电池电压，单位为 mV。 |
| 按键电量上报 | 释放侧键后安排一次电量上报，短按触发的刷屏在上报前执行。电量数据提交后等待 TCP 发送队列排空，再关闭连接。 |

## 四、演示软件环境

| 项目 | 配置 |
| --- | --- |
| 项目名 | `Air8902` |
| 脚本版本 | `001.999.002`，以 `main.lua` 中的 `VERSION` 为准 |
| 底层固件 | Air780EHM V2058 114（64 位） |
| Lua | Lua 5.3，64 位整数 |
| 下载工具 | Luatools |

## 五、烧录步骤

1. 在 Luatools 中选择 Air780EHM V2058 114 底包，使用 `module/Air8902/factory/code` 作为脚本源目录，入口为 `main.lua`。
2. 将 `code/` 下的 Lua 脚本和 `code/libs/` 下的配套扩展库一并加入项目。把 `code/res/default_badge.bin` 加入资源，设备端读取路径为 `/luadb/default_badge.bin`。
3. 通过 USB 烧录。上电后查看日志，确认出现「进入工牌业务模式」，再按第二节步骤验证平台换图。

## 六、故障排除

| 现象 | 检查项 |
| --- | --- |
| 短按侧键后画面没有更新 | 确认平台已设置当前图、SIM 卡可以访问 4G，再查看 `gallery` 日志里的 `gallery list failed` 或 `powerkey_refresh`。 |
| 下载完成但未刷屏 | 查看 `invalid image size` 或 `fast display` 日志，核对平台是否返回 172,800 字节六色点阵或 345,600 字节 Fast 双相点阵。 |
| 首次开机未显示默认图 | 检查资源是否打包，以及日志是否出现 `open picture`。已有刷屏记录时，正常开机会保留屏幕现有画面。 |
| 接 USB 后设备保持唤醒 | USB 接入期间保持常规模式。拔线后等当前刷屏或维护任务结束，查看是否出现 `enter PSM+`。 |
