--[[
@module  config.por_8609c1_5i_v0
@summary Air8609C1 + Air8609W 5寸 720x1280 DSI触摸屏(FT8756 TDDI)配置文件
@version 1.0
@date    2026.12.10
@author  江访
@usage
所有 boolean 字段只写 = true 表示开启，不写即视为关闭（无需写 = false）
字段语义与填写规则见 template.lua。

注意：
1. 主控 Air8609C1，SoC 为 F101S4（32 MiB PSRAM）。固件必须按 F101S4 构建，
   F101S3 镜像的 FARD PSRAM 字段为 0，会被 loader 以 BAD_IMAGE 拒绝。
2. LCD 是 DSI 720×1280 竖屏，pclk 64.116 MHz。复用 lcd_display_rgb 驱动，
   params.interface = "dsi" 透传给 display.init("custom", ...)；面板初始化序列走 custom_cmds。
3. 触摸 FT8756 是 **TDDI**（显示与触摸同一颗芯片），走 I2C1（port=1），从机地址 0x4b。
   TP_RST = GPIO0，TP_INT = GPIO1。

4. 底板 J31 CAN1 使用 CAN1 控制器，收发器使能与 J14 USB 供电共用 GPIO11，
   由 F101 C 驱动独占管理；UVC 与 CAN1 不能同时启用。
5. 网络是 Air6205 外挂模组，走 airlink SPI1@2MHz：CS=GPIO24、RDY=GPIO51、RESET=GPIO28。
6. TF 卡走 **SDIO0**（不是 SPI），power_pin = GPIO50。storage.sd_card 的 SPI 形式不适用，
   本工程在 drv/periph 扩 SDIO 挂载路径。
7. UVC 摄像头走原生 USB Host；J14 上电由 pm.power 控制。使用 J1 供电并拔掉 USB2，
   出图档/旋转角待实测补齐。
8. 音频 Air1103 挂在 UART2（hw.audio.model = "air1103"）。
9. RS485 两路：J20 = UART4 / DE=GPIO58，J23 = UART3 / DE=GPIO70，57600。
10. 底板有 10 个功能键，经电阻网络共用 GPADC；它们不是 NES 方向/动作键，features.nes 不开。
    无电池/充电 IC，features.battery 不开。
    无外置硬件看门狗，features.wdt 不开。
    UVC 与 USB HID 共用 USB Host 与供电轨，本期默认 UVC，features.usb_hid 不开。
    SIP 本期不做，features.sip 不开。
]]

return {
    timezone = 32, -- 中国标准时间 UTC+8
    -- ===== 顶层信息 =====
    -- PROJECT_MAP 使用旧 7inch 标识保持 FOTA 与已发布项目兼容；设备信息按实际 5 寸屏显示。
    name = "Portrait_Air8609C1_5inch_720x1280_000_V000",
    chip = "F101S4",                                      -- 主控 SoC
    baseboard = "Air8609W",

    -- ===== 引脚功能复用 =====
    -- 待补：I2C1 / UART / SPI 的 pin mux 明细（现有 device_profile 未记录）
    pins = {
        -- { pin = ?, func = "I2C1_SCL" },  -- FT8756 SCL
        -- { pin = ?, func = "I2C1_SDA" },  -- FT8756 SDA
    },

    -- ===== GPIO 上电时序 =====
    -- 非网络外设的固定上电时序。Air6205 复位在 net_manager 配置 SPI 前执行，
    -- 使用 network[].reset_pin 与 reset/ready 延时，保证复位紧邻 AirLink 握手。
    power_on = {
        { pin = 50, level = 1 },          -- SD_EN 拉高，TF 卡供电（SDIO0）
        { pin = 10, level = 0 },          -- AUDIOPA_EN 先关闭 Air1103 3.3V，audio_hw.setup 时按时序上电
    },

    -- ===== 硬件配置 =====
    hw = {
        -- 屏幕: DSI 5寸 720×1280 竖屏；背光 PA3/PWM3
        lcd = {
            model = "lcd_display_rgb", -- params 透传给 display.init("custom", ...)，interface 可填 dsi
            rotation = 180,             -- 5寸 720×1280 模组安装方向倒置，UI 与触摸统一旋转 180°
            params = {
                interface = "dsi",     -- DSI 接口
                pin_rst = 2,           -- 面板复位
                w = 720,
                h = 1280,
                pclk_hz = 64116000,    -- 像素时钟（h_total 812 × v_total 1316 → 60 Hz）
                hspw = 20,
                hbp = 40,
                hfp = 32,
                vspw = 4,
                vbp = 20,
                vfp = 12,
                -- 面板初始化序列，由 display.init 内部发送
                custom_cmds = {
                    {0x11, delay = 120},
                    {0x29, delay = 20},
                },
            },
            screen_size = 5.0,             -- 实际物理尺寸，决定 UI 密度缩放
            font = { size = 24 },          -- hzfont 基准字号
            backlight = {
                pwm_ch = 4, pwm_freq = 1000, gpio_fallback = 3,
            },
        },

        -- 触摸: FT8756 TDDI，I2C1
        tp = {
            model = "tp_ft8756",
            -- ⚠ FT8756(TDDI) 必须触摸初始化在显示之前，否则上电后等约 5.3 秒触摸才有反应
            init_before_lcd = true,
            params = {
                port = 1,              -- I2C 端口 1
                pin_rst = 0,           -- TP_RST = GPIO0
                pin_int = 1,           -- TP_INT = GPIO1
                int_type = tp.FALLING, -- 下降沿触发
                w = 720,
                h = 1280,
                tp_num = 5,            -- 5 点
            },
        },

        -- 音频: Air1103 语音模组（UART2）
        audio = {
            model = "air1103",
            uart_id = 2,
            audio_mode = "new",
            call_i2s = false,
            wait_ready_ms = 6000,
            power_pin = 10,
            power_off_level = 0,
            power_on_level = 1,
            power_cycle_ms = 100,
            power_settle_ms = 100,
        },
        -- Air8609W1 的十个功能键共用 F101S4 GPADC 输入，不是 GPIO 键矩阵。
        keys = {
            model = "gpadc_ladder",
            adc_channel = 0,
            button_count = 10,
            input_max_mv = 1800,
            min_delta_mv = 20,
            long_press_ms = 1000,
        },
    },

    -- 媒体解码能力由 SoC/固件配置声明，通用播放器不假定所有板都支持硬解。
    media = {
        video = {
            decode_modes = { "hw", "sw" },
            max_frame_size = { hzv = { w = 1024, h = 600 } },
            default_frame_size = { w = 480, h = 320 },
        },
    },

    -- ===== 功能开关（只写 = true 的项）=====
    -- 外设（RS485 / UVC / 音频）不在这里重复声明，看 peripherals[] 与 hw.audio
    features = {
        wifi = true,           -- Air6205（与 network 中 wifi_airlink_spi 对应）
        sd_card = true,        -- TF 卡（SDIO0，storage 段走 SDIO 形式）
        other_func = true,     -- 功能测试入口（peripherals 外设清单）
        iot = true,            -- IoT 账号登录（需联网）
        fota = true,           -- 固件在线升级（需联网）
        cloud_disk = true,     -- 合宙网盘（需联网 + IoT 账号）
        app_factory = true,    -- 应用工厂（录音生成 APP，需 Air1103）
        ai_chat = true,        -- AI 聊天助手（SSE + TTS，需联网 + Air1103）
        -- 以下本板无硬件支撑，不写即关闭：
        --   battery  ← 无电池/充电 IC
        --   nes      ← 无实体按键（需 nes_keys）
        --   usb_hid  ← 与 UVC 共用 USB Host，本期默认 UVC
        --   sip      ← 本期不做
        --   wdt      ← 无外置硬件看门狗
        --   nand_flash / net_4g / ethernet / buzzer / file_transfer
    },

    -- ===== NES 实体按键（预留）=====
    -- 底板功能键是 GPADC 电阻梯，不是 NES 方向/动作键，features.nes 暂不开。
    -- 接了独立 GPIO 游戏按键的型号把 features.nes = true 打开，
    -- 并按下表登记键位（键值是 gpio 编号，动作由 nes_app 消费）。
    -- nes_keys = {
    --     up = 0, down = 0, left = 0, right = 0,
    --     a = 0, b = 0, select = 0, start = 0,
    -- },

    -- ===== 网络（按优先级从高到低）=====
    network = {
        {
            type = "wifi_airlink_spi", -- Air6205 外挂 WiFi，airlink SPI
            link_id = 0,
            spi_id = 1,                -- SPI1
            cs_pin = 24,               -- CS = GPIO24
            rdy_pin = 51,              -- RDY = GPIO51
            speed = 2000000,           -- Air8609W 硬件测试工程验证值 2 MHz
            reset_pin = 28,            -- Air6205 RESET
            reset_high_ms = 50,
            ready_delay_ms = 1000,     -- 释放复位后等待从机启动
        },
    },

    -- ===== 外设清单（other_func 功能测试入口用）=====
    peripherals = {
        {
            type = "audio",
            id = "air1103",
            name = "Air1103 录音回放",
            record_seconds = 5,
        },
        {
            type = "uvc",
            id = "uvc1",
            name = "USB 摄像头",
            title = "摄像头",
            -- F101 的 J14/GPIO11 供电由 USB Host C 驱动经 pm.power 管理。
            -- 出图档与旋转角待实测补齐
            -- w = 720, h = 1280, rotation = 0,
        },
        {
            type = "uart",
            id = "rs232_j25",
            name = "RS232 J25",
            title = "串口",
            uart_id = 5,          -- UART5 / PE4-TX / PE5-RX，经板载 RS232 收发器
            baud = 57600,
            databits = 8,
            parity = "N",
            stopbits = 1,
            test_data = "J25 RS232",
        },
        {
            type = "can",
            id = "can1_j31",
            name = "CAN1 J31",
            title = "CAN",
            can_id = 1,
            bitrate = 500000,
            tx_id = 0x601,
            test_data = "W1 CAN",
            -- CAN 收发器使能脚由 F101 CAN 驱动按板级 route 管理。
        },
        {
            type = "rs485",
            id = "485_1",
            name = "RS485 J20",
            title = "RS485-1",
            uart_id = 4,
            de_pin = 58,
            baud = 57600,
        },
        {
            type = "rs485",
            id = "485_2",
            name = "RS485 J23",
            title = "RS485-2",
            uart_id = 3,
            de_pin = 70,
            baud = 57600,
        },
    },

    -- ===== 存储设备: TF 卡（SDIO0，非 SPI）=====
    -- factory_new 的 storage.sd_card 只有 SPI 形式（spi_id/pin_cs），
    -- 本板走 SDIO，故用 mount 形式，由 drv/periph 扩展支持。
    storage = {
        sd_card = {
            mount = "sdio0",       -- SDIO0 控制器
            power_pin = 50,        -- SD_EN = GPIO50（power_on 已拉高）
        },
    },

    -- ===== UI 显示控制（只写 = true 的项）=====
    ui = {
        home_grid_columns = 4,
        home_page_capacity = 16,
        boot_backlight_delay_ms = 80,
        show_brightness_slider = true,
        show_storage_settings = true,   -- 设置页存储空间入口
        show_other_func = true,         -- 桌面显示"功能测试"图标
        show_wifi_icon = true,          -- 状态栏 WiFi 图标
        show_iot = true,                -- 设置页 IoT 入口
        show_fota = true,               -- 设置页固件升级入口
        show_cloud_disk = true,         -- 桌面网盘入口
        show_app_factory = true,        -- 桌面应用工厂入口
        show_ai_chat = true,            -- 桌面 AI 助手入口
        show_autostart = true,          -- 设置页"后装APP自启"
        show_camera_preview = true,     -- 功能测试里出 UVC 摄像头条目（本板有 UVC）
        show_board_tests = true,        -- Air8609W1 的红外、GPADC 按键、RTC 与接口巡检
        -- 不写 desktop_video_layout：桌面不自动创建内嵌播放器，用户通过「视频」应用选择素材。

    },
}
