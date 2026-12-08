# Air8101 / Air8608U 微信音视频通话

本示例通过腾讯 TWeCall 提供微信联系人同步、来电接听、主动拨号、双向语音和设备摄像头视频上行。联系人页可以修改本地备注。设备通过 HTTPS 连接配置中的业务后台，默认地址为 `https://wxvoip.luatos.com/api/twecall`。

## 硬件

| 板型 | 显示与触摸 | 摄像头 | 音频 |
| --- | --- | --- | --- |
| Air8101 V3.0 EVB | AirLCD_1100，1024×600 RGB，GT911 | USB H.264 摄像头 | 模拟麦克风与扬声器 |
| Air8608U V2.0 | AirLCD_1100，背光 GPIO8，GT911 接 TP1 | J2 接 AirCAMERA_1034，GPIO29 供电。人脸指令使用 UART2，TX GPIO31、RX GPIO30 | Air1103 接 UART1，TX GPIO0、RX GPIO1、GPIO6 使能 |

Air8608U 的本地人脸入口使用摄像头模组保存模板和识别编号。微信通话摄像头、来电铃声和板型设置由 `board_air8608u.lua` 选择。量产应用 062 在工厂工程的 `Air8608U/wx` 目录独立维护。

## 构建与烧录

将 LuatOS、luatos-ext-components、luatos-sdk-bk72xx-smp 放在同一个工作区。使用 BK SDK 的常规构建环境，将 `CI_REPOS_PATH` 指向该工作区，在 SDK 根目录执行以下命令。

```shell
python build_luatos_types.py Air8101 106
```

进入本示例目录。使用 Windows 版 luatools_py3 的编译工具，把构建出的普通 106 底包和脚本合成 Luatools 可下载的 SOC。以下命令中的路径可按实际位置替换。

```shell
python tools/package_air8608.py --board air8608u --base <普通106.soc> --luatools <luatools_py3目录> --output dist/product
```

默认生成使用随包小程序入口图的体验版。开发版和正式版分别指定 `--entry-environment development` 或 `release`，并用 `--entry-image <官方入口.png>` 传入对应版本的入口码。EVB 使用 `--board air8101-evb`。只准备脚本和资源时使用 `--sources-only`。复用独立产品的脚本包时可使用 `--scripts-zip <062_scripts.zip>`。

在 Luatools 中选择生成的 `.soc`。仅更新脚本时选择同一输出目录下 `luatools/` 中的全部文件。固定文字使用随脚本的字库，常用中文字库位于输出的 `filesystem/wc_common.ttf`，在设备普通文件系统中的路径为 `/wc_common.ttf`。更新已有设备时保留 FSKV；重新制作文件系统镜像时一并包含已有业务文件。

## 配置与使用

- **扫码开通**。产品配置使用 `provisioning_mode="air8608"`。先导入设备 STA MAC 白名单。设备配网并校时后，使用对应微信小程序扫码确认，绑定后按微信提示授权设备来电。重启时继续已确认的开通任务或使用保存的云身份。已有主人的设备凭据丢失时，由当前主人确认恢复。
- **手工配置**。示例源码默认使用 `manual`。从 `tc_iot_config.example.lua` 复制本机的 `tc_iot_config.lua`，填写设备凭据、Wi-Fi 和小程序配置。执行 `python tools/package_device_ui.py --device-config <本地配置.lua> --base <普通106.soc> --luatools <luatools_py3目录> --output dist/manual`。生成的手工包携带该设备凭据。
- **呼叫**。联系人列表来自当前设备的授权用户。可在屏端修改备注、选择联系人发起语音或视频。微信也可呼叫设备，设备响铃后可接听或拒接。语音来自双方，视频显示在手机端。
