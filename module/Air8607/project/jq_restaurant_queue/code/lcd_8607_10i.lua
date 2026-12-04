--[[
@module  lcd_8607_10i
@summary Air8607 10 寸 RGB 屏（1024x600，免初始化 IC）显示初始化扩展库
@version 1.0.0
@usage
local ok, info = require("lcd_8607_10i").setup({ pin_rst = 15 })

本文件只做显示 IC 初始化：复位 + RGB 时序 + 帧缓冲，不碰供电 / 背光 / 触摸。
双后端自动适配：优先 display 核心库，固件不支持时降级 lcd 核心库。

对外接口：
1、setup(params)  显示初始化，返回 ok, info
2、info()         查询已初始化的屏幕信息
3、version()      扩展库版本号

== 为什么单独一份而不是复用 script/libs ==
依赖裁剪模式会把工程 code 目录 + 脚本库一起打包，不同目录出现同名脚本容易被剔除或告警，
所以这里用一个本工程独有的文件名。
]]

local M = {}

local VERSION = "202609101200"

-- 10 寸 1024x600 RGB 免序列面板的固有参数（时序为实测正常值：总量 1344x635 @50MHz）
local IC = {
    ic          = "RGB-1024x600-10i",
    w           = 1024,
    h           = 600,
    hbp         = 140,
    hspw        = 20,
    hfp         = 160,
    vbp         = 20,
    vspw        = 3,
    vfp         = 12,
    bus_speed   = 50000000,
}

M.defaults = {
    pin_rst     = 15,      -- LCD 复位脚
    screen_size = 10.0,    -- 物理尺寸（英寸）
    rotation    = 0,
}

local state = { inited = false, params = nil }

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

local function do_init(p)
    local backend, lib = pick_backend()
    if not backend then
        log.error("lcd_8607_10i", "固件缺少 display 与 lcd 库，无法初始化屏幕")
        return false, "no display/lcd lib in firmware"
    end

    if backend == "display" then
        local cfg = {
            id        = 0,              -- airui 固定挂 display id 0
            interface = "rgb",
            w         = p.w,   h = p.h,
            hbp       = p.hbp, hspw = p.hspw, hfp = p.hfp,
            vbp       = p.vbp, vspw = p.vspw, vfp = p.vfp,
            pclk_hz   = p.bus_speed,
            pin_rst   = p.pin_rst,
        }
        local ok, err = lib.init("custom", cfg)
        if not ok then
            return false, "display.init 失败: " .. tostring(err)
        end
        return true, "display"
    end

    -- lcd 后端降级路径（老固件）
    local cfg = {
        port       = rawget(lib, "RGB") or 0x22,
        w          = p.w,   h = p.h,
        hbp        = p.hbp, hspw = p.hspw, hfp = p.hfp,
        vbp        = p.vbp, vspw = p.vspw, vfp = p.vfp,
        bus_speed  = p.bus_speed,
        pin_rst    = p.pin_rst,
        direction  = rot_to_direction(p.rotation),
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
    local p = {
        w = IC.w, h = IC.h,
        hbp = IC.hbp, hspw = IC.hspw, hfp = IC.hfp,
        vbp = IC.vbp, vspw = IC.vspw, vfp = IC.vfp,
        bus_speed = IC.bus_speed,
    }
    for k, v in pairs(M.defaults) do p[k] = v end
    if opts then
        for k, v in pairs(opts) do p[k] = v end
    end
    p.rotation = p.rotation or 0
    return p
end

--[[显示初始化
@param table|nil params 可覆盖 pin_rst / screen_size / rotation / bus_speed / 时序
@return boolean ok, table|string info
]]
function M.setup(params)
    if state.inited then
        log.warn("lcd_8607_10i", "重复初始化，返回已缓存状态")
        return true, state.params
    end
    local p = resolve_params(params)
    local ok, backend = do_init(p)
    if not ok then return false, backend end

    state.inited = true
    state.params = {
        backend = backend, w = p.w, h = p.h,
        screen_size = p.screen_size, ic = IC.ic,
    }
    log.info("lcd_8607_10i", string.format("显示初始化完成 backend=%s %dx%d",
        backend, p.w, p.h))
    return true, state.params
end

function M.info()
    return state.params
end

function M.version()
    return VERSION
end

return M
