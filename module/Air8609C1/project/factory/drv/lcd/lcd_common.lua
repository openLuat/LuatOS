--[[
@module  lcd_common
@summary LCD/TP 驱动加载 + AirUI 分段初始化 + 密度缩放 + 背光控制（所有平台共用）
@version 1.2
@date    2026.10.16
@author  江访

=== 执行流程 ===

require 即执行，以下按顺序发生：

  1. 读 _G.project_config.hw.lcd / hw.tp → 获取驱动 model 名和 params 参数
  2. require(lcd_model) / require(tp_model) → 动态加载对应的 LCD/TP 驱动模块
  3. 构建全局接口：
     _G.lcd_drv.hw_init()          → lcd_model.init(params)   [LCD 硬件初始化]
     _G.lcd_drv.airui_init()       → M.airui_init(cfg)        [airui.init + 旋转/尺寸/密度]
     _G.lcd_drv.airui_core_init()  → M.airui_core_init(cfg)   [字体加载等核心初始化]
     _G.lcd_drv.init()             → hw_init + airui_init + airui_core_init  [一步到位（兼容）]
     _G.lcd_drv.backlight_on()     → M.backlight_on(cfg)      [背光开启]
     _G.tp_drv.init()              → tp_model.init(params)    [触摸芯片初始化，仅首次生效]

=== 关键设计决策 ===

1. 驱动去平台化：不硬编码 LCD/TP 型号，根据 project_config.hw.lcd.model 动态 require。
   同款 GT911 触摸芯片在 Air8000W 用 I2C0，在 Air1602 用 I2C1，仅 params 不同

2. AirUI 初始化拆两段：airui_init（airui.init 引擎 + 旋转/尺寸/密度）→
   airui_core_init（字体加载等核心初始化）。boot_ui 用第一段先点亮 logo，
   字体是初始化中最重的一步（读字库建 cache），延后到 logo 展示期间执行

3. 密度缩放基于 PPI 比值：基准 5寸 480×800 ≈ 187 PPI，实际 PPI = sqrt(w²+h²) / screen_size，
   density_scale = 实际PPI / 基准PPI，最小 1.0（低分辨率屏不做缩小）

4. 双字体路径：有 font.path → 从文件系统加载 .ttf（Air8101），无 path → 使用固件内置字库（其余平台）

5. RGB 帧缓冲：统一走 display.init 分配 FrameBuffer（配置里不再设帧缓冲开关），
   不再需要 lcd.setupBuff / autoFlush 手动管理
]]

local M = {}

-- 面板物理分辨率。
-- ⚠ 优先取 config 的 params.w/h，**不要**优先信 display.getSize()：
--   F101 上 display.getSize() 返回的是**绘制缓冲**尺寸而非面板尺寸（draw_buf 是
--   按脏区刷新的局部缓冲，720×1280 屏的 buf 是 720×85），照它初始化 airui 会得到
--   720×85 的画面 —— 屏幕只画出一条，就是「显示异常」。
--   display.getSize() 只在 config 没给尺寸时兜底。
local function screen_get_size(cfg)
    local p = cfg and cfg.params
    if p and p.w and p.h and p.w > 0 and p.h > 0 then
        return p.w, p.h
    end
    if display and display.getSize then
        local dw, dh = display.getSize()
        if dw and dw > 0 and dh and dh > 0 then
            return dw, dh
        end
    end
    return 800, 480
end

--[[
airui.init 引擎初始化（不含字体）：airui.init + 屏幕旋转 + 逻辑分辨率 + 密度缩放
logo 绘制依赖本段产出的 _G.screen_w/h，字体与页面加载依赖 density_scale
@param table cfg  config.hw.lcd 配置（含 font, rotation, screen_size, backlight）
@return boolean  true=成功, false(或nil)=airui.init 失败
]]
function M.airui_init(cfg)
    -- 获取物理分辨率并初始化 AirUI。真机 AirUI(LUATOS) 依赖 display.init 已注册的 FB。
    local w, h = screen_get_size(cfg)
    local r = airui.init(w, h)
    -- -- 开启调试模式
    -- airui.debug(true)
    if not r then
        log.error("lcd_common", "airui.init 失败")
        return r
    end

    -- 屏幕旋转（0=正常, 90/180/270 度旋转），必须在画 logo 之前定方向
    local rotation = cfg.rotation or 0
    airui.set_rotation(rotation)
    log.info("lcd_common", "airui version: " .. airui.version())

    -- 计算逻辑分辨率（考虑旋转后的宽高交换）
    local rot = airui.get_rotation()
    local pw, ph = screen_get_size(cfg)
    if rot == 0 or rot == 180 then
        _G.screen_w, _G.screen_h = pw, ph -- 正常方向
    else
        _G.screen_h, _G.screen_w = pw, ph -- 90/270度旋转后宽高互换
    end
    _G.is_landscape = (_G.screen_w > _G.screen_h)

    -- 像素密度缩放（基准: 5寸 480×800 ≈ 187 PPI）
    -- 公式: density_scale = 实际PPI / 基准PPI = (sqrt(w²+h²) / screen_size) / 186.6
    -- 结果 ≥1.0，高分辨率屏放大 UI，低分辨率屏保持原始大小
    _G.screen_size = cfg.screen_size or 5.0
    local dp = math.sqrt(_G.screen_w * _G.screen_w + _G.screen_h * _G.screen_h)
    local bp = 186.6                                   -- 基准 PPI（5寸 480×800）
    _G.density_scale = (dp / _G.screen_size) / bp
    _G.density_scale = math.max(1.0, _G.density_scale) -- 低分辨率屏不做缩小
    log.info("lcd_common", string.format("screen %dx%d size=%.1f\" density=%.2f",
        _G.screen_w, _G.screen_h, _G.screen_size, _G.density_scale))

    return true
end

--[[
字体加载等核心初始化（初始化中最重的一步，boot_ui 延后到 logo 展示期间调用）
双路径：文件系统 .ttf（Air8101）vs 固件内置字库（其余平台）
@param table cfg  config.hw.lcd 配置（font 字段）
]]
function M.airui_core_init(cfg)
    local font_cfg = cfg.font or {}
    if font_cfg.path then
        -- 从文件系统加载 TTF 字体（如 "/MiSans_gb2312.ttf"）
        airui.font_load({
            type       = font_cfg.type or "hzfont",
            path       = font_cfg.path,
            size       = font_cfg.size or 20,
            cache_size = font_cfg.cache_size or 1024,
            antialias  = font_cfg.antialias or 1,
            global     = font_cfg.global,
        })
    else
        -- 使用固件编译时内置的汉字字库（更快，不占文件系统空间）
        airui.font_load({
            type       = font_cfg.type or "hzfont",
            size       = font_cfg.size or 16,
            cache_size = font_cfg.cache_size or 1024,
            antialias  = font_cfg.antialias or 1,
        })
    end
end

--[[
开启背光（背光点亮的唯一收口，boot_ui 在 logo 首帧上屏后调用）
支持两种模式:
  PWM 模式: backlight = { pwm_ch, pwm_freq } — 通过 PWM 通道调节亮度
  GPIO 模式: backlight = { gpio_bl } — 通过 GPIO 直接控制亮灭（不支持调光）
背光使能脚取值优先级: backlight.gpio_bl > params.pin_bl
  （params.pin_bl 已由 lcd_display_rgb.init 压低延后，此处点亮，防 RGB 残影闪屏）
PWM 初始占空比取 backlight.level（settings_disp_app 从 fskv 恢复/写回的亮度值），
无记录时默认 100%
@param table cfg  hw.lcd 配置（含 backlight 与 params）
]]
function M.backlight_on(cfg)
    local bl = cfg.backlight or {}
    -- 背光使能 GPIO：显式 gpio_bl 优先，否则回落到 params.pin_bl
    local gpio_pin = bl.gpio_bl or (cfg.params and cfg.params.pin_bl)
    if gpio_pin and not bl.pwm_ch then
        -- GPIO 背光模式: 设置 GPIO 为输出高电平，不支持亮度调节
        gpio.setup(gpio_pin, 1)
        gpio.set(gpio_pin, 1)
        log.info("lcd_common", "背光已开启 gpio=" .. gpio_pin)
    else
        -- PWM 背光模式（默认）；GPIO 使能 + PWM 调光的组合板先拉使能脚
        if gpio_pin then
            gpio.setup(gpio_pin, 1)
            gpio.set(gpio_pin, 1)
        end
        local ch = bl.pwm_ch or 0
        local freq = bl.pwm_freq or 1000
        -- 占空比取 backlight.level（settings_disp_app 从 fskv 恢复/写回的亮度），无记录默认 100%
        local duty = bl.level or 100
        local ok
        if pwm and bl.pwm_preinitialized then
            ok = pwm.setDuty(ch, duty)
        else
            ok = pwm and pwm.setup(ch, freq, duty) and pwm.start(ch)
        end
        bl.pwm_active = ok == true
        bl.pwm_preinitialized = nil
        if not ok then
            if bl.gpio_fallback then gpio.setup(bl.gpio_fallback, 1) end
            log.warn("lcd_common", "背光 PWM 启动失败", ch)
            return false
        end
        log.info("lcd_common", "背光已开启 ch=" .. ch .. " freq=" .. freq .. " duty=" .. duty)
    end
end

-- 用 Lua 代理覆盖全局 display.getSize()，因为 **C 侧的 display.getSize() 返回的不是面板尺寸**：
--
-- ⚠ F101 上它返回的是**绘制缓冲**（draw_buf）尺寸 —— LVGL 走 PARTIAL 模式、按脏区刷新，
--   720×1280 屏的 draw_buf 是 720×85。全树有 24 处页面代码各自调 display.getSize()
--   算屏宽高，拿到 720×85 就把整页塞进一个小容器（现象：「内容都在一个很小的容器里」）。
--   所以这里必须**优先返回 airui_init 算出的面板尺寸**（_G.screen_w/_G.screen_h），
--   C 侧的 getSize 只在它们无效时兜底。
--
-- 顺带兜 PC 模拟器：它跳过 display.init，display.getSize() 返回 0,0。
-- 其它字段/方法（init/getFbInfo/...）原样透传给 C 的 display 库。
do
    local orig_display = display
    local proxy = {}
    if orig_display then
        setmetatable(proxy, { __index = orig_display })
    end
    function proxy.getSize(...)
        -- 优先 airui_init 算出的面板尺寸（含旋转后的逻辑宽高）
        if _G.screen_w and _G.screen_w > 0 and _G.screen_h and _G.screen_h > 0 then
            return _G.screen_w, _G.screen_h
        end
        -- 兜底：C 侧返回值（可能是绘制缓冲尺寸，仅在还没初始化时用）
        if orig_display and orig_display.getSize then
            local w, h = orig_display.getSize(...)
            if w and w > 0 and h and h > 0 then
                return w, h
            end
        end
        return 800, 480
    end

    rawset(_G, "display", proxy)
end

-- ==================== 构建全局驱动接口（require 时自动执行） ====================
-- 读取 project_config，动态 require LCD/TP 驱动模块，构建 _G.lcd_drv / _G.tp_drv
-- 后续 boot_ui 通过这两个全局对象调用 hw_init / airui_init / airui_core_init /
-- backlight_on / init，不感知底层型号差异
do
    local cfg       = _G.project_config

    -- 动态加载驱动模块：根据配置中的 model 字段 require 对应 .lua 文件
    -- 例：cfg.hw.lcd.model = "lcd_display_rgb" → require "lcd_display_rgb"
    local lcd_model = require(cfg.hw.lcd.model)
    local tp_model  = require(cfg.hw.tp.model)

    -- LCD 驱动全局接口
    _G.lcd_drv      = {
        -- LCD 硬件初始化（FrameBuffer 分配、RGB 时序/IC 序列），不碰 airui
        hw_init = function()
            return lcd_model.init(cfg.hw.lcd.params)
        end,
        -- airui.init 引擎初始化（旋转/尺寸/密度），boot_ui 在 logo 前调用
        airui_init = function()
            return M.airui_init(cfg.hw.lcd)
        end,
        -- 字体加载等核心初始化，boot_ui 延后到 logo 展示期间调用
        airui_core_init = function()
            return M.airui_core_init(cfg.hw.lcd)
        end,
        -- 一步到位（兼容入口）：硬件 + airui.init + 字体
        init = function()
            local ok = lcd_model.init(cfg.hw.lcd.params)
            if ok then
                ok = M.airui_init(cfg.hw.lcd)
                if ok then
                    M.airui_core_init(cfg.hw.lcd)
                end
            end
            return ok
        end,
        backlight_on = function()
            M.backlight_on(cfg.hw.lcd)
        end,
    }

    -- TP 触摸驱动全局接口
    _G.tp_drv       = {
        init = function()
            -- 初始化触摸芯片（I2C 配置、中断引脚、分辨率映射）+ AirUI 绑定
            return tp_model.init(cfg.hw.tp.params)
        end,
        -- 触摸硬件初始化（I2C + tp.init），**不含** AirUI 绑定。
        -- FT8756（5寸 720×1280 TDDI）必须在 display.init 之前调这一段，
        -- 否则上电显示出来后要等约 5.3 秒触摸才有反应。见 drv/tp/tp_ft8756.lua 头部。
        hw_init = function()
            if tp_model.hw_init then return tp_model.hw_init(cfg.hw.tp.params) end
            return tp_model.init(cfg.hw.tp.params)
        end,
        -- AirUI 绑定，必须在 airui.init 之后调
        bind = function()
            if tp_model.bind then return tp_model.bind() end
            return true
        end,
    }
end

return M
