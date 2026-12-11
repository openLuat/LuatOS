--[[
@module  tp_ft8201v
@summary FT8201V 触摸控制器驱动（FDi101WX3 等 10 寸模组）
@version 1.0
@date    2026.12.10
@author  江访
@usage
传入底板接线参数，配置 I2C 后把触摸设备绑定到 AirUI。
params: { port, pin_rst, pin_int, int_type, i2c_speed, w, h, tp_num, i2c_polling }

接线（Air8609C1 · FDi101WX3-SP40-B01V，见
examples/air8609c1_test/fdi101wx3_sp40_b01v/README.md）：
  TP-SDA = TWI1 SDA / PD9      TP-SCL = TWI1 SCL / PD8
  TP-INT = GPIO1 / PA1，下降沿  TP-RST = GPIO0 / PA0，低有效
  I2C 7 位地址 0x38（驱动内固定），寄存器 0xA3/0x9F 读到 0x82/0xC1

与 FT8756 的差异：
1. **初始化顺序相反**：这块屏是 display.init → tp.init → airui.init（示例实测可用）。
   FT8756 那类 TDDI 必须触摸在前，见 drv/tp/tp_ft8756.lua 头部的硬约束。
   顺序由 config 的 hw.tp.init_before_lcd 决定，boot_ui 按它排。
2. 最多 **10 指**（FT8756 是 5 指），按触点 ID 解析，左上角为坐标原点。
3. 需要同级 LuatOS 含 FT8201V 触摸驱动（commit e5070a8d0）。

触摸芯片只初始化一次：init 重复调用直接返回已初始化的设备对象，不再碰 tp.init。
]]
local M = {}

local tp_device = nil
local touch_bound = false

local function bind_touch()
    if not touch_bound then
        if not airui.device_bind_touch(tp_device) then return false, "AirUI 触摸绑定失败" end
        touch_bound = true
        log.info("ft8201v", "READY", "初始化成功，已绑定 AirUI")
    end
    return tp_device
end

--[[硬件初始化：I2C + tp.init（不含 AirUI 绑定）
顺序由 boot_ui 按 config.hw.tp.init_before_lcd 决定，本模块不做先后假设。]]
function M.hw_init(params)
    if _G.is_pc or (_G.project_config and _G.project_config.chip == "PC") then return true end
    -- 内核只接受一次成功的 tp.init，绑定失败可以在这个句柄上重试。
    if tp_device then return true end

    local polling = params.i2c_polling
    if polling == nil then polling = true end
    if i2c.setup(params.port, params.i2c_speed or 0, polling) ~= 1 then
        return false, "I2C" .. tostring(params.port) .. " 初始化失败"
    end

    local tp_params = {
        port    = params.port,
        pin_rst = params.pin_rst,
        pin_int = params.pin_int,
        tp_num  = params.tp_num or 10,
    }
    if params.int_type then tp_params.int_type = params.int_type end
    if params.w then tp_params.w = params.w end
    if params.h then tp_params.h = params.h end

    -- 兜底：tp 未显式给 w/h 时，从 LCD 配置继承尺寸（见 tp_ft8756.lua 的说明）
    if not (tp_params.w and tp_params.h) then
        local lcd_cfg = _G.project_config and _G.project_config.hw
                        and _G.project_config.hw.lcd
        local lp = lcd_cfg and lcd_cfg.params
        if lcd_cfg and lcd_cfg.model == "lcd_display_rgb" and type(lp) == "table" then
            tp_params.w = tp_params.w or lp.w
            tp_params.h = tp_params.h or lp.h
            if tp_params.w and tp_params.h then
                log.info("ft8201v", "tp 尺寸未配置，继承 LCD:", tp_params.w, tp_params.h)
            else
                log.warn("ft8201v", "tp 尺寸缺失(w/h 为空)，触摸初始化必然失败，请检查 lcd/tp 配置")
            end
        end
    end

    tp_device = tp.init("ft8201v", tp_params)
    if not tp_device then
        return false, "FT8201V 探测或配置失败，见 ft8201v 日志"
    end
    return true
end

-- AirUI 绑定：必须在 airui.init 之后调
function M.bind()
    if _G.is_pc or (_G.project_config and _G.project_config.chip == "PC") then return true end
    if not tp_device then return false, "触摸尚未完成硬件初始化" end
    return bind_touch()
end

-- 兼容入口：硬件初始化 + 绑定一把梭
function M.init(params)
    local ok, err = M.hw_init(params)
    if not ok then return false, err end
    return M.bind()
end

return M
