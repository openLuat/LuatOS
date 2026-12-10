# K8901 反射屏阅读器出厂工程 · 业务版

> 适用于 Air8901 V1 开发板。正常上电后直接进入书架，可阅读预装书籍，通过 EBOOK 平台下载小说和字体，也可将屏保设为壁纸或电子表。

## 一、已支持的硬件型号

| 产品 | 主控 | 显示屏 | 联网方式 |
| --- | --- | --- | --- |
| K8901 阅读器（Air8901 V1） | Air780EHM | ST7305，4.2 英寸单色反射屏，300 × 400 像素 | 4G，需可联网的 SIM |

| 硬件功能 | LuatOS 配置 |
| --- | --- |
| LCD | SPI0，20 MHz；GPIO8 为 CS，GPIO28 为 DC/RS，GPIO25 为复位，GPIO23 控制 LCD 供电 |
| CST836U 触摸 | I²C 地址 `0x15`，GPIO18 为 SCL，GPIO19 为 SDA，GPIO20/`gpio.WAKEUP3` 接 TP_INT。GPIO26 为复位，GPIO27 控制 TP 供电 |
| 实体按键 | PowerKey 接 `gpio.PWR_KEY`。KEY+ 接 `gpio.WAKEUP0`，KEY− 接 GPIO22，阅读时配置为 `gpio.WAKEUP5`，可在 Mode 1 下响应 |
| 板载 Flash | 普冉 PY25Q128HA，16 MiB，SPI1，2 MHz。GPIO12 为 CS，GPIO21 控制供电，LittleFS 挂载到 `/little_flash` |
| USB 与看门狗 | `gpio.WAKEUP1` 检测 USB VBUS，GPIO24 经板上电路给 Air153D 喂狗 |

## 二、演示效果

1. **打开书架。** 正常开机后点预装书《我的物联网大学》进入正文。短按 KEY+ 翻下一页，KEY− 翻上一页；也可以点正文两侧或左右滑动翻页。
2. **调整阅读版式。** 点正文中央打开菜单，可切换章节、浏览目录、拖动进度条。进入「阅读设置」可调整字号、行距，或向左、向右旋转 90°。再次打开书籍时会恢复阅读进度。
3. **下载小说和字体。** 进入「我的 → 如何上传文件」，用手机扫码，或在电脑上打开 EBOOK 平台并输入设备显示的访问码。上传后在「找书」下载小说，或在「字体 → 平台」下载字库。安装后的字体可在「字体 → 本机」预览、使用和删除。[EBOOK 平台](https://ebook.luatos.com/)
4. **体验屏保。** 在「我的 → 屏保设置」选择壁纸或电子表。拔掉 USB，连续空闲 5 分钟后进入所选屏保。单击 PowerKey 或接回 USB 可唤醒；电子表模式唤醒后回到原界面，壁纸模式从 PSM+ 唤醒后重新进入书架。
5. **关机。** 在书架或正文等非屏保界面按住 PowerKey 满 3 秒，出现「关机／取消」弹窗。点「关机」会在文件写入和阅读进度保存完成后关机；点「取消」回到原界面。

## 三、架构概览

### 目录结构

~~~text
factory/
├── code/
│   ├── main.lua            # 启动入口、任务调度与状态保存
│   ├── reader_*.lua        # 阅读器业务模块
│   ├── st7305.lua           # 显示驱动
│   ├── panel_touch.lua      # 触摸驱动
│   ├── misans_pos.lua       # 字形定位数据
│   └── res/                 # 预装书正文、封面、屏保壁纸及二维码许可
└── readme.md               # 工程说明、使用方法与烧录步骤
~~~

### 功能模块

| 模块 | 运行逻辑 |
| --- | --- |
| 书架与阅读 | 显示封面和章节进度，支持置顶、删除、目录跳转、横竖屏排版和相邻页预取。预装书可从书架隐藏，下载书可清理本地文件。[阅读界面](code/reader_ui.lua) · [书库](code/reader_library.lua) |
| 平台与字体 | 用 `prod=K8901` 和 IMEI 获取设备访问码。小说 ZIP 内含正文和章节索引；同名 `.bin` 封面随包导入，缺少封面时显示占位框。字体按文件头识别 RP16 或 RPZ2，校验、安装后可离线使用。[平台接口](code/reader_service.lua) · [字体管理](code/reader_fonts.lua) |
| 显示与屏保 | 阅读时使用 HPM 32 Hz。默认壁纸从四张内置图中随机选取，写入后保持 LCD 供电并以 LPM 1 Hz 扫描。电子表在壁纸上叠加时间和日期，每分钟更新时钟所在的行，跨日更新日期。[显示驱动](code/st7305.lua) |
| 电源与唤醒 | 正常开机先保持 Mode 0 约 10 秒，再切到 Mode 1。USB 接入期间保持当前页面。进入屏保时关闭 TP 和 Flash，壁纸使用 PSM+，电子表使用 Mode 1。两者均支持按键或 USB 唤醒。[电源管理](code/reader_power.lua) · [存储管理](code/reader_storage.lua) |
| 网络、电量与维护 | 平台页面和后台请求按需联网，空闲的离线页面请求飞行模式。设备通过 SNTP 校时，状态栏显示信号、时间和电池百分比。正常开机及每 24 小时维护时向 AirCloud 上报电池电压（mV）；深度定时器支持 PSM+ 期间唤醒喂狗。[网络管理](code/reader_network.lua) · [电量上报](code/reader_cloud.lua) · [看门狗](code/reader_wdt.lua) |
| FOTA | 正常开机和每 24 小时维护时安排检查。屏保期间到期的检查推迟到退出屏保后执行。发现新版时显示版本号和确认弹窗；点「是」后下载并显示进度，完成后自动重启；点「否」跳过本次升级。[升级流程](code/reader_fota.lua) |

## 四、演示软件环境

| 项目 | 配置 |
| --- | --- |
| 项目名和脚本版本 | `Air8901`，`001.999.000`，以 [main.lua](code/main.lua) 为准 |
| 底层固件 | [Air780EHM V2058 119](core/LuatOS-SoC_V2058_Air780EHM_119.soc)，HZFONT + BIG_SCRIPT，脚本分区 1024 KiB |
| Lua | Lua 5.3，64 位整数 |
| 烧录工具 | Luatools 或 LuatOS CLI |
| 官方扩展库 | `excloud.lua`、`exmtn.lua`、`httpplus.lua`、`libfota3.lua` |

## 五、烧录步骤

1. 在 Luatools 中选择 `LuatOS-SoC_V2058_Air780EHM_119.soc`，将 `code/` 下的 Lua 文件加入脚本，入口为 `main.lua`。
2. 从 LuatOS 官方仓库的 `script/libs/` 提取上表四个扩展库，原样加入本次构建。CLI 打包时将它们放在临时依赖目录。将 `code/res/` 内全部文件按原文件名加入脚本镜像根目录，设备端路径例如 `/luadb/iot_university.txt`、`/luadb/saver-river.bin`。
3. 用 USB 数据线连接开发板并烧录。若运行中的设备因 Mode 1 未显示下载口，按住 BOOT，轻按并松开 RESET，再松开 BOOT，让工具识别下载口。
4. 复位后在开机调试窗口查看日志。应出现 `I/user.reader boot 001.999.000`、`init ok HPM 32 Hz`、`external mounted /little_flash` 和 `CST836U configured`。正常业务启动后显示书架。

## 六、故障排除

| 现象 | 检查项 |
| --- | --- |
| 上电后能看到串口，稍后消失 | 正常开机约 10 秒后进入 Mode 1，USB 日志口可能随之消失。需要重新烧录时，按第五节进入下载模式。 |
| 一直未进入屏保 | 确认已拔掉 USB，并从最后一次操作起等待 5 分钟。下载、写入或升级确认弹窗会推迟进入屏保。 |
| 点击屏保没有反应 | 屏保期间 TP 已断电，用 PowerKey 单击或插入 USB 唤醒。 |
| 小说下载后没有封面或未上架 | 无封面时显示占位框。未上架时检查空间、正文 TXT 和章节索引 `*.index.json`；要显示封面，将与正文同名的 `.bin` 一起放进 ZIP。 |
| 下载空间不足或重启后看不到外置存储里的内容 | 查看启动日志是否挂载 `/little_flash`。挂载失败时会回退到内部存储，可先检查 SPI1 和 Flash 供电。 |
| 启动日志显示 `FIRSTTEST` | 当前目录的业务入口直接加载阅读器。请核对烧录时选用的 `main.lua` 和脚本镜像是否来自本目录。 |
