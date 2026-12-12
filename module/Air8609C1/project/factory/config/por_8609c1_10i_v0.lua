--[[
@module  config.por_8609c1_10i_v0
@summary Air8609C1 + Air8609W 10.1寸 800x1280 DSI触摸屏(FT8201V)配置文件
@version 1.0
@date    2026.12.10
@author  江访
@usage
所有 boolean 字段只写 = true 表示开启，不写即视为关闭（无需写 = false）
字段语义与填写规则见 template.lua。

注意：
1. 主控 Air8609C1，SoC 为 F101S4（32 MiB PSRAM）。固件必须按 F101S4 构建。
2. 屏是 **FDi101WX3-SP40-B01V 10.1 寸 FT8201V 模组**，通过 FPC 转接线接在 Air8609C1 上。
   参考 examples/air8609c1_test/fdi101wx3_sp40_b01v/README.md（含 2026-12-09 实测记录）。
3. **原生分辨率 800×1280**（不是 1024×600）。MIPI DSI 4 lane / RGB888 / 非突发同步脉冲模式。
   时序表在固件的具名面板驱动 `luat_display_panel_dsi_ft8201v.c` 里（屏厂 FT8201V-H CSOT
   10.1 DP60 LV IIC V01 + Gamma 2.2），所以 config 只传 panel 名，不重复给时序。
   实测：dphy clk 456MHz → 像素时钟约 76MHz，约 59.37Hz（规格书典型 77MHz / 60Hz）。

5. 触摸是 **FT8201V**（不是 FT8756）：I2C1（port=1），7 位地址 0x38，**最多 10 指**。
   TP-SDA = TWI1 SDA / PD9，TP-SCL = TWI1 SCL / PD8
   TP-INT = GPIO1 / PA1（下降沿），TP-RST = GPIO0 / PA0（低有效）
6. ⚠ **初始化顺序与 FT8756 相反**：这块屏是 display.init → tp.init（示例实测可用）；
   FT8756 那类 TDDI 必须触摸在前。顺序由 `hw.tp.init_before_lcd` 控制，这里写 false。
   display.init 之前要把 TP_RST 拉高、init 之后释放（pre_init_gpio / post_init_gpio）。
7. 自行构建时，同级 LuatOS 需含 FT8201V 触摸驱动（commit e5070a8d0）。
8. 屏端触摸接口电平 1.8V；模组的 LCD 复位与触摸信号亦为 1.8V。
9. 其余外设（Air6205 / UVC / 双 RS485 / Air1103 / TF SDIO0）与 7 寸 profile 同一块核心板。
]]

return {
    timezone = 32, -- 中国标准时间 UTC+8
    -- ===== 顶层信息 =====
    name = "Portrait_Air8609C1_10inch_800x1280_000_V000", -- {类型}_{芯片}_{尺寸}_{分辨率}_{版本}
    chip = "F101S4",
    baseboard = "Air8609W + FDi101WX3-SP40-B01V 10.1寸",

    -- ===== 引脚功能复用 =====
    pins = {
        -- { pin = ?, func = "TWI1_SCL" },  -- PD8，TP-SCL
        -- { pin = ?, func = "TWI1_SDA" },  -- PD9，TP-SDA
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
        -- 屏幕: FDi101WX3 10.1寸 800×1280 DSI（FT8201V 模组）
        lcd = {
            model = "lcd_display_rgb", -- params 透传给 display.init
            params = {
                panel = "ft8201v",     -- 具名面板驱动，时序在固件 panel 表里，此处不给时序
                id = 0,
                interface = "dsi",     -- MIPI DSI，4 lane，RGB888，非突发同步脉冲模式
                pin_rst = 2,           -- LCD 复位 = GPIO2
                w = 800,               -- 原生分辨率
                h = 1280,
                -- display.init 之前拉高 TP_RST、init 之后释放该引脚（交给 tp.init 重新配置）
                pre_init_gpio = { { pin = 0, level = 1 } },
                post_init_gpio = { { pin = 0 } },
            },
            screen_size = 10.1,            -- 10.1 寸
            font = { size = 28 },          -- 示例用 28 号 hzfont
            backlight = {
                pwm_ch = 4, pwm_freq = 1000, gpio_fallback = 3,
            },
        },

        -- 触摸: FT8201V，I2C1，最多 10 指
        tp = {
            model = "tp_ft8201v",
            -- ⚠ 这块屏显示先于触摸（与 FT8756 相反）
            init_before_lcd = false,
            params = {
                port = 1,              -- I2C1
                pin_rst = 0,           -- TP-RST = GPIO0 / PA0，低有效
                pin_int = 1,           -- TP-INT = GPIO1 / PA1，下降沿
                int_type = tp.FALLING,
                w = 800,
                h = 1280,
                tp_num = 10,           -- 最多十指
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
    features = {
        wifi = true,
        sd_card = true,
        other_func = true,
        iot = true,
        fota = true,
        cloud_disk = true,
        app_factory = true,
        ai_chat = true,
        -- 本板无硬件支撑，不写即关闭：
        --   battery / nes / usb_hid / sip / wdt / nand_flash / net_4g / ethernet / buzzer / file_transfer
    },

    -- ===== 网络（按优先级从高到低）=====
    network = {
        {
            type = "wifi_airlink_spi", -- Air6205 外挂 WiFi，airlink SPI
            link_id = 0,
            spi_id = 1,
            cs_pin = 24,
            rdy_pin = 51,
            speed = 2000000,              -- Air8609W 硬件测试工程验证值 2 MHz
            reset_pin = 28,
            reset_high_ms = 50,
            ready_delay_ms = 1000,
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
    storage = {
        sd_card = {
            mount = "sdio0",
            power_pin = 50,
        },
    },

    -- ===== NES 实体按键（预留）=====
    -- 本板无实体按键，features.nes 暂不开。
    -- nes_keys = {
    --     up = 0, down = 0, left = 0, right = 0,
    --     a = 0, b = 0, select = 0, start = 0,
    -- },

    -- ===== UI 显示控制（只写 = true 的项）=====
    ui = {
        home_grid_columns = 4,
        home_page_capacity = 16,
        boot_backlight_delay_ms = 80,
        show_brightness_slider = true,
        show_storage_settings = true,
        show_other_func = true,
        show_wifi_icon = true,
        show_iot = true,
        show_fota = true,
        show_cloud_disk = true,
        show_app_factory = true,
        show_ai_chat = true,
        show_autostart = true,
        show_camera_preview = true,
        show_board_tests = true,
    },
}
