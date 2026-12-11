--[[
@module  tp_ft8756
@summary FT8756 触摸控制器驱动（TDDI，显示+触摸同芯片）
@version 1.0
@date    2026.12.10
@author  江访
@usage
传入底板接线参数，配置 I2C 后把触摸设备绑定到 AirUI。
params: { port, pin_rst, pin_int, int_type, i2c_speed, w, h, tp_num, i2c_polling }

FT8756 与 GT911 的差异：
1. **TDDI**：显示与触摸在同一颗芯片上，触摸走 I2C1，从机地址 0x4b（驱动内固定）。
   显示侧走 DSI（见 drv/lcd/lcd_display_rgb.lua），两者共用面板但总线不同。
2. 没有 GT911 那套「INT 电平选 7-bit 地址」的复位时序，也没有外部上拉重试，
   因此不需要 reset_hold_ms / rst_external_pullup 那套分支。
3. tp_num 最大 5（驱动内 FT8756_SLOTS = 5）。

触摸芯片只初始化一次：init 重复调用直接返回已初始化的设备对象，不再碰 tp.init。
]]
local M = {}

local tp_device = nil
local touch_bound = false

local function bind_touch()
    if not touch_bound then
        if not airui.device_bind_touch(tp_device) then return false, "AirUI 触摸绑定失败" end
        touch_bound = true
        log.info("ft8756", "READY", "初始化成功，已绑定 AirUI")
    end
    return tp_device
end

--[[硬件初始化：I2C + tp.init。
⚠ FT8756（5寸 720×1280 TDDI）的硬约束：**触摸初始化必须在显示初始化之前**，
   顺序反了会出现「上电显示出来后等约 5.3 秒触摸才有反应」。
   所以拆成 hw_init / bind 两段：hw_init 在 display.init 之前调，bind 在 airui.init 之后调。
   （airui.device_bind_touch 依赖 airui 已初始化，不能跟着一起前移。）]]
function M.hw_init(params)
    if _G.is_pc or (_G.project_config and _G.project_config.chip == "PC") then return true end
    -- 内核只接受一次成功的 tp.init，绑定失败可以在这个句柄上重试。
    if tp_device then return true end

    -- Keep the existing polling preference for BSPs that implement the option.
    local polling = params.i2c_polling
    if polling == nil then polling = true end
    if i2c.setup(params.port, params.i2c_speed or 0, polling) ~= 1 then
        return false, "I2C" .. tostring(params.port) .. " 初始化失败"
    end

    local tp_params = {
        port    = params.port,
        pin_rst = params.pin_rst,
        pin_int = params.pin_int,
        tp_num  = params.tp_num or 5,
    }
    if params.int_type then tp_params.int_type = params.int_type end
    if params.w then tp_params.w = params.w end
    if params.h then tp_params.h = params.h end

    -- 兜底：tp 未显式给 w/h 时，从 LCD 配置继承尺寸。
    -- LCD 驱动改用 display 库后不再调用 lcd.init("custom", ...) 注册内核默认 LCD 配置，
    -- 内核 luat_lcd_get_default() 取不到 w/h → tp 尺寸为 0 → input 适配器以 EINVAL 静默拒绝，
    -- 现象是「能读到寄存器但初始化失败」。
    if not (tp_params.w and tp_params.h) then
        local lcd_cfg = _G.project_config and _G.project_config.hw
                        and _G.project_config.hw.lcd
        local lp = lcd_cfg and lcd_cfg.params
        if lcd_cfg and lcd_cfg.model == "lcd_display_rgb" and type(lp) == "table" then
            tp_params.w = tp_params.w or lp.w
            tp_params.h = tp_params.h or lp.h
            if tp_params.w and tp_params.h then
                log.info("ft8756", "tp 尺寸未配置，继承 LCD:", tp_params.w, tp_params.h)
            else
                log.warn("ft8756", "tp 尺寸缺失(w/h 为空)，触摸初始化必然失败，请检查 lcd/tp 配置")
            end
        end
    end

    tp_device = tp.init("ft8756", tp_params)
    if not tp_device then
        return false, "FT8756 探测或配置失败，见 ft8756 日志"
    end
    return true
end

-- AirUI 绑定：必须在 airui.init 之后调（见 hw_init 头部的硬约束说明）
function M.bind()
    if _G.is_pc or (_G.project_config and _G.project_config.chip == "PC") then return true end
    if not tp_device then return false, "触摸尚未完成硬件初始化" end
    return bind_touch()
end

-- 兼容入口：硬件初始化 + 绑定一把梭（未拆分的老调用点用）
function M.init(params)
    local ok, err = M.hw_init(params)
    if not ok then return false, err end
    return M.bind()
end

return M
