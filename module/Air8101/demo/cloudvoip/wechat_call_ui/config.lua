-- EVB_Air8101 V3.0 + AirLCD_1100 (10.1 inch, JD9165BA, 1024x600) + GT911.
-- GPIO 编号与模组封装 pin 编号不同；以下全部为 GPIO 编号。
return {
    width = 1024,
    height = 600,
    demo_mode = false,
    -- Manual demo keeps its existing private configuration path. Product
    -- packages select air8608 and contain no tc_iot_config.lua.
    provisioning_mode = "manual", -- manual | air8608
    stage = "call",
    onboarding = {
        backend_base_url = "https://wxvoip.luatos.com/api/twecall",
        voip_type = 2, -- 0 release, 1 development, 2 trial; match the official entry image.
        entry_image = "/luadb/miniprogram_entry.png",
    },
    -- 默认停用装饰波形，减少绘制负担，给触摸和真实通话留出 CPU。
    animations = false,
    wave_interval_ms = 250, -- 显式开启动画时限制为最多 4 次/秒。

    -- Luatools 与 PC 模拟器均将脚本/资源按文件名平铺至 /luadb/。
    asset_path = "/luadb/",
    font_path = "/luadb/wc_font.ttf",
    common_font_path = "/wc_common.ttf", -- ordinary filesystem; select the package's filesystem directory in Luatools

    lcd = {
        driver = "custom",
        power_pin = 55,
        backlight_pin = 8,
        reset_pin = 5,
        -- AirLCD_1100 RGB 时序，保持官方 10 寸屏配置。
        -- 需配合已修复 BK7258 同步脉宽检查及 RGB565 输出的底层固件。
        bpp = 16,
        hbp = 140,
        hspw = 20,
        hfp = 160,
        vbp = 20,
        vspw = 3,
        vfp = 12,
        -- 当前 SDK 的 50MHz 请求会降至 40MHz，低于屏规格的 41.4MHz 下限。
        -- 使用 LCD_54M 档，避免沿用旧 HX8282 固定时序/时钟。
        bus_speed = 54000000,
    },
    touch = {
        -- V3.0 的 I2C1 接 GPIO38/39；此处用软件 I2C，无需额外 pins JSON。
        scl_pin = 38,
        sda_pin = 39,
        delay_us = 5,
        reset_pin = 28,
        interrupt_pin = 7,
        direction = 0,
        swap_xy = 0,
    },
}
