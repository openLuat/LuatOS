--[[
@module  exd_air8607d_rgb
@summary Air8607D 10 寸 RGB 屏显示IC初始化扩展库（1024x600 免序列）
@version 1.0
@date    2026.11.26
@usage
移植自 module/Air8607/demo/servo_drv/code/exd_air8607_rgb.lua（Air8607A 工程已验证可用），
仅改名字与板级默认参数，初始化逻辑与屏参未变：
  · Air8607D 的 J9（50 针 0.5mm FPC）为 RGB565：LCD_R3~R7 / LCD_G2~G7 / LCD_B3~B7，
    无 SPI 初始化线，属免序列面板；
  · 显示使能用 J9.7 LCD_DISP = GPIO15（本板无独立 LCD RESET 网络）；
  · 背光 BL 走 PWM3（进 U20 JW1160 升压 CTRL），不在 J9 网络上；
  · LCD_3V3 由 U19(JW7809) 常开，AVDD/VGH/VGL 偏置常开，没有供电使能脚。

如果实装屏不是 1024x600 这块（或换了时序不同的面板），改下面 ic_info 的
hbp/hspw/hfp/vbp/vspw/vfp/bus_speed 即可，其余不用动。

对外接口 3 个：
1、exd_air8607d_rgb.setup(params)：显示初始化，返回 ok, info
2、exd_air8607d_rgb.info()：查询屏幕信息
3、exd_air8607d_rgb.version()：扩展库版本号

注意：本扩展库只负责显示 IC 初始化，不操作供电/背光引脚，不负责触摸初始化。
]]
local M = {}

local VERSION = "202611260000"

-- 显示 IC 固有参数（10寸 1024x600 RGB 免序列面板）
local ic_info = {
    ic = "RGB-1024x600-10i",
    core_model = { display = nil, lcd = nil },  -- 无内置型号，走 custom 免序列路径
    w = 1024, h = 600,
    hbp = 140, hspw = 20, hfp = 160, vbp = 20, vspw = 3, vfp = 12,
    bus_speed = 50000000,
    spi_init = false,  -- 免序列：无 SPI 寄存器初始化
}

-- 板级默认参数
M.defaults = {
    pin_rst = 15,        -- J9.7 LCD_DISP（显示使能）
    screen_size = 10.0,  -- 物理尺寸 10 英寸
    rotation = 0,
}

local state = { inited = false, backend = nil, params = nil }

local function pick_backend()
    local disp = rawget(_G, "display")
    if disp and disp.init then return "display", disp end
    local lcdx = rawget(_G, "lcd")
    if lcdx and lcdx.init then return "lcd", lcdx end
    return nil, nil
end

local function rot_to_direction(rotation)
    if rotation == 90 then return 1 end
    if rotation == 180 then return 2 end
    if rotation == 270 then return 3 end
    return 0
end

local function do_init(params)
    local backend, lib = pick_backend()
    if not backend then
        log.error("exd_air8607d_rgb", "固件缺少 display 与 lcd 库，无法初始化屏幕")
        return false, "no display/lcd lib in firmware"
    end
    if rtos.bsp() == "PC" then
        log.info("exd_air8607d_rgb", "PC 模拟器，跳过显示初始化")
        return true, "display"
    end
    if backend == "display" then
        local cfg = {
            id = 0,                       -- airui 固定挂 display id 0
            interface = "rgb",
            w = params.w, h = params.h,
            hbp = params.hbp, hspw = params.hspw, hfp = params.hfp,
            vbp = params.vbp, vspw = params.vspw, vfp = params.vfp,
            pclk_hz = params.bus_speed,
            pin_rst = params.pin_rst,
        }
        local ok, err = lib.init("custom", cfg)
        if not ok then
            return false, "display.init 失败: " .. tostring(err)
        end
        return true, "display"
    end
    -- lcd 后端降级路径
    local cfg = {
        port = rawget(lib, "RGB") or 0x22,
        w = params.w, h = params.h,
        hbp = params.hbp, hspw = params.hspw, hfp = params.hfp,
        vbp = params.vbp, vspw = params.vspw, vfp = params.vfp,
        bus_speed = params.bus_speed,
        pin_rst = params.pin_rst,
        direction = rot_to_direction(params.rotation),
    }
    local ok = lib.init("custom", cfg)
    if not ok then
        return false, "lcd.init 失败"
    end
    if lib.setupBuff then lib.setupBuff(nil, true) end
    if lib.autoFlush then lib.autoFlush(false) end
    return true, "lcd"
end

local function resolve_params(opts)
    local p = {}
    local info = ic_info
    p.w, p.h = info.w, info.h
    p.hbp, p.hspw, p.hfp = info.hbp, info.hspw, info.hfp
    p.vbp, p.vspw, p.vfp = info.vbp, info.vspw, info.vfp
    p.bus_speed = info.bus_speed
    p.spi_init = info.spi_init
    p.screen_size = info.screen_size
    p.core_model = info.core_model
    for k, v in pairs(M.defaults) do p[k] = v end
    if opts then for k, v in pairs(opts) do p[k] = v end end
    p.rotation = p.rotation or 0
    return p
end

--[[
显示初始化
@param table|nil params 可覆盖 pin_rst/screen_size/rotation/bus_speed 等
@return boolean ok, table|string info 成功返回 {backend,w,h,...}，失败返回错误描述
]]
function M.setup(params)
    if state.inited then
        log.warn("exd_air8607d_rgb", "重复初始化，直接返回已缓存状态")
        return true, state.params
    end
    local p = resolve_params(params)
    local ok, backend = do_init(p)
    if not ok then return false, backend end
    state.inited = true
    state.backend = backend
    state.params = { backend = backend, w = p.w, h = p.h, screen_size = p.screen_size, ic = ic_info.ic }
    log.info("exd_air8607d_rgb", string.format("显示初始化完成 backend=%s %dx%d", backend, p.w, p.h))
    return true, state.params
end

function M.info()
    return state.params
end

function M.version()
    return VERSION
end

return M
