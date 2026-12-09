# 引擎主机出厂工程 · Air8607D（功能自检版）

> Air8607D 单板的出厂脚本工程：主控 Air1602，10 寸 1024×600 RGB 屏 + GT911 电容触摸，随内核固件一起烧录。
> 开机自动播放带声音的视频后进入桌面，桌面提供系统设置和「功能测试」入口。功能测试共 10 项：屏幕、触摸、声音、提示音、亮度、内存卡、串口 RS232、485 通信、六路输入、伺服接口；客户版按一步一句话引导操作，产线版显示原始数据。
> 本文件说明这个脚本工程本身——目录结构、配置、启动链路、自检项、设备信息、烧录与常见问题，可随脚本包单独交付。

---

## 一、出厂型号与版本

| 主控 | 底板 | 屏 | 板上外设 | PROJECT | 软件版本 |
| --- | --- | --- | --- | --- | --- |
| Air1602 | Air8607D V0 | 10 寸 1024×600 RGB + GT911 电容触摸 | 隔离六路输入、隔离 RS485、RS232、伺服接口、TF 卡、DAC 喇叭与蜂鸣器 | `Air8607D` | `001.999.003` |

- `PROJECT` 与 `VERSION` 定义在 `main.lua`。`VERSION` 沿用本系列 `001.999.00X` 编号，**每次改脚本 +1**（其它机型注释里写的是 FOTA 比对，本工程未启用 FOTA，仅作版本标识）。
- 本工程只有一块板，设备型号从**数据区**读（`fskv` 的 `device_model` → `_G.PROJECT` → `config.name`）并与配置核对；不像其它机型那样在 `core/platform_loader.lua` 里做 `PROJECT_MAP` 多型号映射，因此 `PROJECT` 用短名即可。
- 共 47 个 Lua 文件 + `res/` 资源，总量约 3 MB。

---

## 二、演示环境

**硬件**

- Type-C 数据线 ×1、Air8607D 整机 ×1、24V 直流电源
- 按要测的项目准备：TF 卡、一根导线、USB 转 485 模块、伺服驱动器与电机（不需要全部备齐，没条件测的项目可跳过）

**软件**

| 用途 | 工具 |
| --- | --- |
| 固件烧录与日志 | [Luatools 下载调试工具](https://docs.openluat.com/air8000/luatos/common/download/) · [使用说明](https://docs.openluat.com/air8000/common/Luatools/) |
| 内核固件 | [Air1601 / Air1602 最新内核](https://docs.openluat.com/air1601/luatos/firmware/)，需带 `display`、`airui`、`tp`、`fatfs`、`fskv`、`otp` 与音频 DAC/TTS |
| PC 模拟 | LuatOS-Studio（PC 模拟器），按 1024×600 显示界面，用鼠标操作桌面与「功能测试」 |

调试口是板载 CH343K 的 Type-C，日志默认 6 Mbps。

---

## 三、架构概览

**启动链路**

```
main.lua          PROJECT / VERSION / sys / is_pc / _G.project_config
   └─ sys.taskInit → air8607d_board.init()（板级引脚上电）→ require "user_main"
user_main.lua     → boot_ui.start_user()
ui/boot_ui.lua    → 屏初始化 + LOGO + 背光 + 触摸 → 挂载 TF
                  → 加载设置 / 文件管理 / 主题等内置页面
                  → publish("OPEN_IDLE_WIN")
ui/idle_win.lua   → 桌面（含开机视频自动播放）
```

`is_pc` 由 `rtos.bsp() == "PC"` 判断；PC 模拟器跳过触摸初始化与 TF 挂载。屏驱动按 `project_config.hw.lcd.model` 动态加载，`drv/lcd/lcd_common.lua` 把 AirUI 初始化拆成 `airui_init` / `airui_core_init` 两段，并用 Lua 代理覆盖全局 `display`：`getSize()` 优先透传底层值，PC 上回退 `_G.screen_w/h`，其余字段原样透传。这两点与同系列出厂固件一致。

**目录结构**

| 路径 | 作用 |
| --- | --- |
| `main.lua` | 入口：项目名、脚本版本号、加载板级配置 |
| `user_main.lua` | 用户脚本入口，只负责拉起 `boot_ui` |
| `config/air8607d_config.lua` | **唯一的板级配置文件**：档位、视频、屏/触摸/音频参数、各外设引脚 |
| `drv/` | 底层驱动：`air8607d_board.lua`（上电初始化）、`air8607d_sd.lua`、`lcd/`、`tp/` |
| `app/selftest/` | `selftest_hw.lua` 单项硬件操作，`selftest_app.lua` 单任务串行排队执行器 |
| `app/settings/` | 设置页 / 关于页业务逻辑，设备型号从数据区读、版本号取 `_G.VERSION` |
| `app/common/` | 音频播放与状态栏 |
| `app/file_manager/` | 文件管理 |
| `ui/` | 页面：`idle_win`（桌面）、`air8607d_test_win`（功能测试）、`video_*` / `video_picker`、`boot_ui`、`ui_theme*` |
| `ui/settings/` | 设置、关于、存储顺序、时间、主题等页面 |
| `shared/` | 通用框架（`sys` / `exwin` / `exapp` / `exaudio` / `httpplus` 等），**一般不要改** |
| `res/` | 图标 PNG + 开机视频 `boot.hzv` |

与其它机型相比，本工程没有 `core/`、`config/template.lua`、`pcconf/`、`PROJECT_KEY` 与多型号配置表——单板工程不需要这些。

---

## 四、配置文件格式

所有硬件差异集中在 `config/air8607d_config.lua`，字段命名沿用同系列 `config/template.lua`（单板精简版，没有 `pins` / `power_on` / `peripherals` 多型号装配）。以下为关键字段示意，完整时序与参数见原文件：

```lua
return {
    name = "Air8607D",
    chip = "Air1602",
    features = { sd_card = true, speaker = true, other_func = true },
    ui = { show_storage_settings = true, show_video_area = true, show_other_func = true },

    selftest_level = "customer",     -- customer / line，两档测的项目相同，只换文案
    video = { autoplay = true, boot_file = "/luadb/boot.hzv" },

    hw = {
        lcd  = { model = "lcd_display_rgb", params = { w = 1024, h = 600, ... },
                 backlight = { pwm_ch = 3, level = 70 } },
        tp   = { model = "gt911", params = { port = 1, pin_rst = 72, pin_int = 51 } },
        audio = { model = "dac", pa_ctrl = 73, pa_on_level = 1 },
    },

    storage = { sd_card = { spi_id = 1, pin_cs = 8, power = 74 } },
    rs485 = { uart_id = 1, baud = 9600, power = 14, de = 64, manual_de = true },
    rs232 = { uart_id = 2, baud = 9600, power = 23 },
    inputs = { { pin = 22 }, { pin = 56 }, { pin = 6 }, { pin = 5 },
               { pin = 4 },  { pin = 49 } },  -- J8 从左到右第 1～6 格
    servo  = { direction = 57, pulse = 65, pwm = 1 },
    buzzer = { pin = 40, pwm = 2 },
}
```

| 配置 | 当前值 | 说明 |
| --- | --- | --- |
| `selftest_level` | `customer` | 客户版；产线烧 `line`，引导换成工装接法与原始参数 |
| `video.autoplay` / `boot_file` | `true` / `/luadb/boot.hzv` | 开机自动播放；改成 `false` 则保持空态由用户点「选择」 |
| `hw.lcd` | RGB 1024×600 / PWM3 背光 | 屏参、时序、背光亮度 |
| `hw.tp.model` | `gt911` | U12 实装 NS2009 兼容器件时改成 `ns2009`，功能测试页会多一项「触摸标定」 |
| `storage.sd_card` | SPI1 / CS8 / SD_EN74 | TF 卡供电由 SD_EN 控制 |
| `rs485.manual_de` | `true` | 方向脚 DE(GPIO64) 由脚本显式控制，用于「能发不能收」的现场问题 |
| `servo` | 产线 100@1kHz / 客户 2000@2kHz | 客户版脉冲更长，接驱动器能看清电机转动 |
| `inputs` | GPIO22/56/6/5/4/49 | 对应 J8 端子从左到右第 1～6 格 |

改引脚、屏参、档位、开机素材只动这一个文件；界面文案在 `ui/air8607d_test_win.lua`，硬件动作在 `app/selftest/selftest_hw.lua`。

---

## 五、功能模块

### 5.1 功能自检

`ui/air8607d_test_win.lua` 定义测试列表，`app/selftest/selftest_app.lua` 串行排队执行（`uart.setup` / `fatfs.mount` / `exaudio` 会 yield，不能在界面回调里直接调硬件），结果以 `AIR8607D_TEST_RESULT(id, reply)` 回灌界面。

共 **10 项**，NS2009 触摸配置下多一项「触摸标定」为 11 项：

- **开箱即可测（6 项）**：屏幕、触摸、声音、提示音、亮度、内存卡
- **需要简单准备（4 项）**：串口 RS232（短接 J11 的 2、3 脚）、485 通信（USB 转 485 或另一台 485 设备）、六路输入（24V 电源 + 一根导线）、伺服接口（按线号接 4 根线到驱动器看电机）

两档**不按档位隐藏项目**：客户机器出问题时也要能自己定位是哪一路。六路输入的界面文案一律按「J8 从左到右第几格」说，不出现 X1 / IN1 这类丝印代号；底层回包仍用 `DI,X1=1,...` 供产线工装解析。

### 5.2 设备信息与固件版本

- 设置页右侧「设备信息与固件版本」5 行：设备型号 / 主控芯片 / 内核固件全称 / 脚本项目版本号 / 屏幕分辨率
- 关于设备页 5 行：设备名称 / 设备型号 / 设备 ID / 内核固件全称 / 脚本项目版本号

| 项 | 取值 |
| --- | --- |
| 设备型号 | **数据区**：`fskv` 的 `device_model` → `_G.PROJECT` → `config.name`，与配置不一致时显示实际值并告警 |
| 主控芯片 | `rtos.bsp()` 运行时核对，PC 模拟器回落 `Air1602` |
| 内核固件全称 | `rtos.firmware()`（如 `LuatOS-SoC_V2040_Air1602_13`），老内核回落 `rtos.version()` |
| 脚本项目版本号 | `main.lua` 的 `VERSION`，即 `001.999.003` |
| 屏幕分辨率 | `display.getSize()` / `lcd.getSize()` 实测优先，按旋转换算，兜底 `1024 × 600` |

关于页另有「设备名称」（默认整机型号，用户可改并存 fskv）与「设备 ID」（`mcu.unique_id():toHex()`，芯片出厂唯一序列号，只读；PC 模拟器可能取不到）。

**与同系列出厂固件的口径差异**（本工程按老师给的 5 条要求调整过）：

| 通用出厂固件（Air8601～8607） | 本工程 |
| --- | --- |
| 关于页 7 行：设备名称 / 设备型号 / 设备ID / 固件版本 / 内核版本 / 主控芯片 / 屏幕分辨率 | 设置页 5 行 + 关于页 5 行，删除底板型号与短内核版本 |
| 型号取 `_G.project_config.name` | 型号从数据区读并与配置核对 |
| 「固件版本」直接显示 `_G.VERSION` | 拆成「内核固件全称」+「脚本项目版本号」两行 |
| 「内核版本」= `rtos.firmware() .. "_" .. rtos.version(true)` 的数字后缀 | 直接用 `rtos.firmware()` 全称，不再拼 `_PC_0` 之类后缀 |
| 主控芯片取 `project_config.chip` | `rtos.bsp()` 运行时核对 |

版本号口径参照 [Air8784 默认出厂固件](https://docs.openluat.com/air8784/software/default_factory_firmware/#4-air8784-sip) §11.3：固件版本 = 内核固件全称 + 脚本项目版本号。

### 5.3 桌面视频

`res/boot.hzv` 是 480×320、6 fps 的 MJPEG 容器，**自带 16 kHz 单声道音轨**，走 `videoplayer` 后端，PC 模拟器和真机都能播。

- 不要换回 `.mp4`：mp4 只走 `mplayer` 后端，PC 模拟器没编进去；起播前还会检查音轨采样率，只放行 8000 / 16000 Hz，22050 Hz 会让 DAC 驱动起播后整机复位。
- 换素材：`ffmpeg -i xx.mp4 -vf "fps=6,scale=480:320" -q:v 16 f_%05d.jpg` 导出 JPEG 帧，再按 HZV 容器格式（128 字节头 + HZPK 包）打包，音频转 16 kHz / 单声道 / 48 kbps MP3 后按时间片塞入。
- 进功能测试页再回桌面时，桌面失焦会销毁视频对象；`ui/idle_win.lua` 会留档并在回到桌面时自动重播（含 2 秒兜底补播），不要删这段恢复逻辑。

---

## 六、使用步骤

**烧录**：Luatools 选择 **Air1602 内核**，勾选「底层和脚本」，把本目录下**全部 `.lua`** 与 **`res/` 全部文件**下载到 `/luadb/`；勾选「添加默认 lib」，核对脚本包含 `sys`、`exwin`、`exapp`、`exaudio`、`httpplus`。

必须一起烧的资源：

| 文件 | 漏了会怎样 |
| --- | --- |
| `res/boot.hzv`（1.8 MB，含 16 kHz 音轨） | 桌面视频卡片空白、开机无声音 |
| `res/logo.png` | 开机 LOGO 不显示 |
| 其余 `*.png` | 桌面 / 设置 / 功能测试的图标缺失 |

**开机验收**：日志出现 `display.init OK`、`背光已开启 ch=3` → 进入桌面 → 开机视频自动播放且有声音 → 打开「功能测试」逐项点测 → 返回桌面，视频应自动从头播。

> 改完任何 `.lua` 都要**重新下载 / 重启模拟器**，并把 `VERSION` +1；板上跑的是旧脚本，界面没变化先怀疑没重烧。

---

## 七、故障排除

1. **开机视频黑屏或没声音**：先确认 `res/boot.hzv` 一起烧进去了、路径是 `/luadb/boot.hzv`；素材自带音轨，若用同名 `.mp3` 补音轨反而是旧方案。内核需同时打开 `LUAT_USE_HZV` 与 `LUAT_USE_AUDIO_V2`。
2. **翻过功能测试页之后视频不播了**：桌面失焦会销毁播放器，靠 `idle_win.lua` 的恢复逻辑重播；确认烧的是带该逻辑的最新脚本。
3. **改了界面文案但屏上没变**：没重新烧录 / 没重启模拟器，或 Studio 挂的不是本工程目录。
4. **485 能发不能收**：方向脚由 `rs485.manual_de = true` 交给脚本控制；先核对 S 端子 4=A、5=B、8=隔离地，电脑上串口速率 9600 8N1，且点完「发送 123」要马上在电脑上点发送（板子只等 2 秒）。
5. **六路输入刷新一直全是 1**：短接的导线要在点「刷新电平」时**保持连住**，碰一下就拿开读到的是 1。
6. **点「屏幕」测试闪回首页**：测试子页脚本报错会连带销毁桌面视频对象；先确认烧的是最新脚本，再按日志里的 `lcdtest ERR` 定位。
