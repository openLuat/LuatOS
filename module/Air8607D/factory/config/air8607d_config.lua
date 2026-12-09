-- AIR8607D V0，第 3～12 页。pin 是 Lua GPIO 编号，physical 是 U6 焊盘编号。
return {
    name = "Air8607D",
    chip = "Air1602",
    features = {sd_card = true, speaker = true, other_func = true},
    ui = {show_storage_settings = true, show_video_area = true, show_other_func = true},

    --[[功能测试档位：客户版烧 "customer"，产线版烧 "line"

    两档**测的项目完全相同**，区别只在文案：
      customer  每一项都写清「要准备什么 / 怎么点 / 什么算通过」，用大白话
      line      同一批项目，引导换成原始技术说明（工装接法、波特率、脉冲参数）

    不按档位隐藏项目——客户机器出问题时要能自己定位是哪一路，藏起来只能返厂。]]
    selftest_level = "customer",

    --[[桌面播放器：开机自动播放

    autoplay  true  = 开机自动找 /luadb 下的视频并起播，客户不用手动选
              false = 保持空态，由用户点「选择」

    boot_file 指定文件时优先用它（存在才用），例如 "/luadb/boot.hzv"；
              不填则扫描 /luadb 根目录，按文件名排序取第一个视频。

    注意：mp4 会先检查音轨采样率，22050 Hz 会让 DAC 驱动起播 168 ms 后复位，
    这种素材会被自动跳过（日志里有 "音轨采样率不安全" 的告警），
    需要先转成 16 kHz 或去掉音轨。]]
    video = {
        autoplay = true,
        -- 开机视频。HZV 是 MJPEG 容器，模拟器和真机都能播；
        -- mp4 依赖 mplayer，PC 模拟器跑不了，所以开机素材统一用 HZV。
        boot_file = "/luadb/boot.hzv",
    },

    hw = {
        lcd = {
            -- 50 针 RGB 接口。面板型号和时序采用 1024×600 工装屏配置。
            model = "lcd_display_rgb",
            screen_size = 10,
            params = {
                interface = "rgb", pin_rst = 15, w = 1024, h = 600,
                hbp = 140, hspw = 20, hfp = 160,
                vbp = 20, vspw = 3, vfp = 12, pclk_hz = 50000000,
            },
            font = {size = 20},
            backlight = {pwm_ch = 3, pwm_freq = 10000, level = 70},
        },
        tp = {
            model = "gt911", -- TP1 电容屏用 gt911。U12 确认装配 NS2009 时改为 ns2009。
            params = {port = 1, pin_rst = 72, pin_int = 51, w = 1024, h = 600},
        },
        audio = {model = "dac", pa_ctrl = 73, pa_on_level = 1, pa_delay = 200, play_vol = 70},
    },

    storage = {
        sd_card = {spi_id = 1, pin_cs = 8, power = 74, speed = 10000000},
    },
    --[[rs485.manual_de：方向脚由谁控制

    false = UART 内置 485 自动方向（默认）
    true  = 由 Lua 显式控制 DE（收/发切换自己管）
            用于「能发出去、但收不到」的情况：实测出现过这种单向不通，
            怀疑驱动切接收的时机或电平不对，改成软件控制可以先试这条路。
            改完要重新烧录生效。]]
    rs485 = {uart_id = 1, baud = 9600, power = 14, de = 64, manual_de = true},
    rs232 = {uart_id = 2, baud = 9600, power = 23},
    -- J8 八位绿色端子，正对插口从左到右 1～8 格：1～6 为输入，7=GND2，8=VCC。
    -- 界面文案一律按「第 N 格」称呼，这里的 INn / Xn+ 只用于和原理图对照。
    inputs = {
        {physical = 45, pin = 22}, -- 第 1 格 IN1 / X1+ / OUT1
        {physical = 46, pin = 56}, -- 第 2 格 IN2 / X2+ / OUT2
        {physical = 60, pin = 6},  -- 第 3 格 IN3 / X3+ / OUT3
        {physical = 61, pin = 5},  -- 第 4 格 IN4 / X4+ / OUT4
        {physical = 62, pin = 4},  -- 第 5 格 IN5 / X5+ / OUT5
        {physical = 63, pin = 49}, -- 第 6 格 IN6 / X6+ / OUT6
    },
    --[[伺服接口：hz/count 给产线（工装量波形，100 个 @1kHz 正好 100ms）
    hz_client/count_client 给客户（2000 个 @2kHz = 1 秒，接驱动器能看清电机转 2 圈）]]
    servo = {direction = 57, pulse = 65, pwm = 1, hz = 1000, count = 100,
             hz_client = 2000, count_client = 2000},
    buzzer = {pin = 40, pwm = 2, hz = 2700, count = 540},
}
