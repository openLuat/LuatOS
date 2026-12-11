/*
这是PC模拟器的配置文件!!!
不是模组的配置文件!!!
*/
#ifndef LUAT_CONF_BSP
#define LUAT_CONF_BSP

#include "stdint.h"

#define LUAT_BSP_PC 1 // 定义平台标识符，供代码中使用

#define LUAT_BSP_VERSION "V2040"
// PC模拟器: Lua VM退出后1秒重启, 无需等15秒
#define LUAT_EXIT_REBOOT_DELAY 1000
// #define LUAT_CONF_USE_LIBSYS_SOURCE 1
#define LUAT_USE_CMDLINE_ARGS 1
// 启用64位虚拟机
// #define LUAT_CONF_VM_64bit
#define LUAT_RTOS_API_NOTOK 1
// #define LUAT_RET void
#define LUAT_RT_RET_TYPE	void
#define LUAT_RT_CB_PARAM void *param
#define LWIP_NUM_SOCKETS 64

#define LUA_USE_VFS_FILENAME_OFFSET 1

#define LUAT_USE_FS_VFS 1

#define LUAT_USE_VFS_INLINE_LIB 1

#define LUAT_COMPILER_NOWEAK 1

#define LUAT_USE_LOG_ASYNC_THREAD 0

#define LUAT_USE_NETWORK 1
#define LUAT_USE_SNTP 1
#define LUAT_USE_TLS  1
#define LUAT_USE_MOCKAPI 1

#define LUAT_USE_NETDRV 1
#define LUAT_USE_NETDRV_IP_CAPTURE 1
#define LUAT_USE_NETDRV_NAPT 1
#define LUAT_USE_NETDRV_CH390H 1
#define LUAT_USE_NETDRV_OPENVPN 1
#define LUAT_USE_NETDRV_WG 1
#define LUAT_USE_NETDRV_L2TP 1
#define LUAT_USE_NETDRV_IPSEC 1
#define LUAT_USE_NETDRV_LWIP_ARP 1
// netdrv IPv6 能力(netdrv.ipv6 / 链路本地地址自动生成 / IPv6 就绪判定)
// 按 LuatOS 惯例: 定义即启用, 注释掉即关闭
#define LUAT_USE_NETDRV_IPV6 1

// ICMP (用于 netdrv.ping 联调 LWIP 层拦截的测试)
#define LUAT_USE_ICMP 1

#define LUAT_USE_AIRLINK 1
#define LUAT_USE_AIRLINK_INSTANCE 1
#define LUAT_USE_AIRLINK_SPI_MASTER 1
#define LUAT_USE_AIRLINK_UART 1
#define LUAT_USE_AIRLINK_RPC 1
#define LUAT_USE_AIRLINK_MULTI_TRANSPORT 1
#define LUAT_USE_AIRLINK_LOOPBACK 1

#define LUAT_USE_AIRLINK_EXEC_SDATA 1
#define LUAT_USE_AIRLINK_EXEC_GPIO  1
#define LUAT_USE_AIRLINK_EXEC_UART  1
#define LUAT_USE_AIRLINK_EXEC_WLAN  1
#define LUAT_USE_AIRLINK_EXEC_PM    1
#define LUAT_USE_AIRLINK_EXEC_PING  1
#define LUAT_USE_AIRLINK_EXEC_SDATA 1
// #define LUAT_USE_AIRLINK_DRV_BLUETOOTH 1
#define LUAT_USE_AIRLINK_DRV_GPIO  1
#define LUAT_USE_AIRLINK_DRV_UART  1
#define LUAT_USE_AIRLINK_DRV_WLAN  1
#define LUAT_USE_AIRLINK_DRV_PM    1
#define LUAT_USE_AIRLINK_DRV_SDATA 1
#define LUAT_USE_AIRLINK_DRV_BLUETOOTH 1

// #define LV_HOR_RES_MAX          (2000)
// #define LV_VER_RES_MAX          (2000)
// #define LV_COLOR_DEPTH          32

// #define LV_COLOR_16_SWAP   0
#define LUAT_LCD_COLOR_DEPTH 16
#define LUAT_USE_LVGL_SDL2 1
#define LUAT_USE_LCD_SDL2 1
#define LUAT_USE_LCD_CUSTOM_DRAW 1
// #define LV_MEM_CUSTOM 1
// #define LV_USE_LOG 1
// #define LUAT_LV_DEBUG 1

#define MQTT_RECV_BUF_LEN_MAX (32*1024)

//----------------------------
// 外设,按需启用, 最起码启用uart和wdt库
#define LUAT_USE_UART 1
#define LUAT_USE_GPIO 1
#define LUAT_USE_I2C  1
#define LUAT_USE_SPI  1
#define LUAT_USE_ADC  1
#define LUAT_USE_PWM  1
#define LUAT_USE_WDT  1
#define LUAT_USE_PM  1
#define LUAT_USE_MCU  1
#define LUAT_USE_RTC 1
#define LUAT_USE_CAN 1
#define LUAT_USE_OTP 1
#define LUAT_USE_MOBILE 1
#define LUAT_USE_MOBILE_RFA 1
#define LUAT_USE_SMS 1
#define LUAT_USE_WLAN 1
#define LUAT_USE_CAMERA 1

#define LUAT_USE_IOTAUTH 1
#define LUAT_USE_MINIZ 1
#define LUAT_USE_GMSSL 1

#define LUAT_USE_I2S  1
#define LUAT_USE_MEDIA 1
#define LUAT_USE_AUDIO 1
#define LUAT_USE_AUDIO_V2 1
#define LUAT_SUPPORT_AMR 1
#define LUAT_SUPPORT_SPEEX 1
#define LUAT_USE_AUDIO_G711 1
// LUAT_SUPPORT_G729 不在此定义：由 bsp/pc/xmake.lua 按 luatos-ext-components/g729
// 目录存在性（或 LUAT_USE_CODEC_G729 环境变量）检测结果注入
// LUAT_SUPPORT_G722 同理：由 luatos-ext-components/libg722
// 目录存在性（或 LUAT_USE_CODEC_G722 环境变量）检测结果注入
// LUAT_SUPPORT_OPUS 同理：由 luatos-ext-components/opus 目录存在性检测结果注入
// （LUAT_OPUS_MODE=off 可强制关闭，默认 full；目录缺失时不定义该宏）
#define LUAT_USE_AUDIO_DTMF 1
#define LUAT_USE_VOIP 1
// 桥接模式：PCM 走 voip.pcmIn/pcmOut，不碰本地音频设备。PC 上开着它，
// 才能在无 Air1103 硬件、无板载 codec 的情况下跑通外置语音芯片的对接逻辑。
#define LUAT_USE_VOIP_BRIDGE 1
#define LUAT_USE_RECORD 1

//----------------------------
// 常用工具库, 按需启用, cjson和pack是强烈推荐启用的
#define LUAT_USE_CRYPTO  1
#define LUAT_USE_CJSON  1
#define LUAT_USE_ZBUFF  1
#define LUAT_USE_PACK  1
#define LUAT_USE_LIBGNSS  1
#define LUAT_USE_FS  1
// #define LUAT_USE_SENSOR  1
#define LUAT_USE_SFUD  1
#define LUAT_USE_LITTLE_FLASH 1
#define LUAT_USE_PGFS_COMPONENT 1
#define LUAT_USE_TFS_COMPONENT  1
#define LUAT_USE_TFS_STRESS_DIAG 1
// #define LUAT_USE_STATEM 1
// 性能测试
#define LUAT_USE_COREMARK 1
// #define LUAT_USE_IR 1
// FSKV库提供fdb库的兼容API, 目标是替代fdb库
#define LUAT_USE_FSKV 1
#define LUAT_CONF_FSKV_CUSTOM 1
// FFT 库开关
#define LUAT_USE_FFT 1
// #define LUAT_USE_I2CTOOLS 1
// #define LUAT_USE_LORA 1
#define LUAT_USE_LORA2 1
// lora2 是否支持 FSK/GFSK 调制，默认开启以保持兼容；不需要时注释掉可节省 flash
#define LUAT_USE_LORA2_FSK 1
// #define LUAT_USE_MAX30102 1
// #define LUAT_USE_MLX90640 1
#define LUAT_USE_YMODEM 1

#define LUAT_USE_FATFS
#define LUAT_USE_FATFS_CHINESE 3

//----------------------------
// 高级功能, 推荐使用repl, shell已废弃
// #define LUAT_USE_SHELL 1
// #define LUAT_USE_DBG
// #define LUAT_USE_REPL 1
// 多虚拟机支持,实验性,一般不启用
// #define LUAT_USE_VMX 1
#define LUAT_USE_PROTOBUF 1

#define LUAT_USE_RSA 1
#define LUAT_USE_ICONV 1
#define LUAT_USE_BIT64 1
#define LUAT_USE_FASTLZ 1
#define LUAT_USE_SQLITE3 1
// #define LUAT_USE_ONEWIRE 1
// #define LUAT_USE_WS2812 1
#define LUAT_USE_XXTEA 1
// #define LUAT_USE_PROFILER 1
#define LUAT_USE_NDK 1

// #define LUAT_USE_ROSTR 1
#define LUAT_USE_VTOOL 1

#define LUAT_USE_MREPORT 1

#define LUAT_USE_MEMPROF 1

// 图片解码功能开关（高层控制）
#define LUAT_USE_JPG  1   // 启用 JPEG 解码支持（含 SW/HW 路径）
#define LUAT_USE_PNG  1   // 启用 PNG  解码支持（含 SW/HW 路径）
#define LUAT_USE_WEBP 1   // 启用 WebP 解码支持
// JPEG SW 解码器选择（仅指代是否编译 tjpgd 库，需配合 LUAT_USE_JPG）
// videoplayer 软解依赖 TJPGD，需在 GUI 块外启用
#define LUAT_USE_TJPGD

// 视频播放器(默认mjpeg播放)
#define LUAT_USE_VIDEOPLAYER 1
#define LUAT_USE_HZV 1
// 视频播放器支持mp4播放
// 注意: LUAT_USE_MP4PLAYER 由 xmake 控制（默认关闭, 仅 LUAT_USE_MP4PLAYER=y 时编译
// luatos-ext-components/mp4player；见 bsp/pc/xmake.lua）
// 请勿在此处硬编码，否则会导致编译配置与实际编译状态不一致
// #define LUAT_USE_MP4PLAYER 1



// U8G2 在 GUI/非 GUI PC 构建中都需要保留。
#define LUAT_USE_U8G2 1
// EINK 在 GUI/非 GUI PC 构建中均启用，供 func/eink/eink_basic 测试使用。
#define LUAT_USE_EINK 1

// TINY_EPD 。
#define LUAT_USE_TINY_EPD 1

#define LUAT_USE_WEBP 1

#define LUAT_USE_NES        1
#define NES_FRAME_SKIP      0
#define NES_COLOR_DEPTH     16
#define NES_COLOR_SWAP      0
#define NES_ENABLE_HEAVY_MAPPERS 1

#define LUAT_USE_GBC        1
#define GBC_FRAME_SKIP      0
#define GBC_COLOR_DEPTH     16
#define GBC_COLOR_SWAP      0
#define GBC_ROM_STREAM      1
#define GBC_ENABLE_SRAM_SAVE 0

//--------------------------------------------------
// mGBA GBA模拟器
//--------------------------------------------------
// #define LUAT_USE_MGBA 1
#ifdef LUAT_USE_MGBA
// mGBA 配置文件
#define MGBA_CONFIG_FILE "mgba_config_luatos.h"
#endif

//--------------------------------------------------
// GUI相关
//--------------------------------------------------
// 这里需要从环境变量里启用,不能直接修改下面的宏
// #define LUAT_USE_GUI 1

#ifdef LUAT_USE_GUI
//---------------------

// TP 模块与PC触摸驱动
#define LUAT_USE_TP 1
#define LUAT_USE_TP_PC 1

// UI
// LCD  是彩屏, 若使用LVGL就必须启用LCD
#define LUAT_USE_LCD
// Display 核心库 (新一代显示抽象层)
#define LUAT_USE_DISPLAY 1
// hzfont 字体库支持
#define LUAT_USE_HZFONT 1
// Replace this define with LUAT_CONF_USE_HZFONT_BUILTIN_TTF for Demibold.
#define LUAT_CONF_USE_HZFONT_BUILTIN_REGULAR 1
// pinyin 拼音库支持
#define LUAT_USE_PINYIN 1
//---------------------
// U8G2
// 单色屏, 支持i2c/spi
// #define LUAT_USE_DISP

/**************FONT*****************/
// #define LUAT_USE_FONTS
/**********U8G2&LCD&EINK FONT*************/
#define USE_U8G2_OPPOSANSM_ENGLISH 1
#define USE_U8G2_OPPOSANSM8_CHINESE
#define USE_U8G2_OPPOSANSM10_CHINESE
#define USE_U8G2_OPPOSANSM12_CHINESE
#define USE_U8G2_OPPOSANSM16_CHINESE

#define LUAT_USE_AIRUI 1
#define LUAT_USE_AIRUI_SDL2 1

// 打开CPU3D组件
#define LUAT_USE_AIRUI_CPU3D 1

// 打开slider组件
#define LUAT_USE_AIRUI_SLIDER 1
#define LUAT_USE_PLCUI 1
#define LUAT_USE_PLCUI_SDL2 1

// plcui 使用 LVGL 自带的 Expat；直接编入程序，不从 DLL 导入。
#define LV_USE_XML 1
#define LV_USE_OBJ_NAME 1
#define XML_STATIC

#endif


// 注意这里是 LUAT_USE_WINDOWS
#if defined(_WIN32) || defined(__linux__) || defined(__APPLE__)
#define LUAT_USE_LWIP 1
// #define LUAT_USE_ULWIP 1
#define LUAT_USE_DNS 1
// 显式启用 netdrv 新 DNS 客户端. 未定义则走旧的 components/ethernet/common/dns_client.c.
// 该宏由公共头显式要求 BSP 声明, 不做默认值兜底(见 luat_netdrv_dns.h 的功能开关说明).
// 只有打开它, netdrv.CTRL_DNS / netdrv.dns_utest 才存在(PC 侧 utest 套件 testcase/utest/netdrv/dns_basic 依赖它).
#define LUAT_USE_NETDRV_DNS_CLIENT 1
// DNS 客户端的传输层选 POSIX(宿主 UDP socket), 由 bsp/pc 的 POSIX 适配层提供
// netdrv_dns_ctrl(). PC 上 components/network/adapter_lwip2/*.c 也会被编译, 但那条
// lwIP 传输在本 BSP 里没有 netif(不注册适配器), 若两边同时定义会重复符号, 故显式二选一.
// 详见 components/network/adapter_lwip2/net_lwip2_dns.h 里 netdrv_dns_ctrl 的说明.
#define LUAT_NETDRV_DNS_TRANSPORT_POSIX 1
#endif

#define LUAT_UART_MAX_DEVICE_COUNT 128
#define LUAT_USE_PSRAM 1

#ifndef LUAT_USE_LWIP
#undef LUAT_USE_MOBILE
#endif

#endif
