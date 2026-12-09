--[[
@module  settings_about_app
@summary 关于设备业务逻辑层
@version 1.0
@date    2026.04.01
@author  江访
@usage
本模块为关于设备业务逻辑层，收集设备型号、唯一ID、内核固件全称与脚本项目版本号并上报。

「固件版本」按官方出厂固件的口径包含两部分：
  内核固件全称（rtos.firmware()，如 LuatOS-SoC_V2040_Air1602_13）
  脚本项目版本号（main.lua 的 VERSION，如 001.999.003，每次修改 +1）
设备型号从数据区读，不写死在界面里。

消息协议（订阅/发布）:
订阅: ABOUT_DEVICE_GET_INFO          → 查询设备信息
发布: ABOUT_DEVICE_INFO({model, core, version, ...}) → 设备信息返回值
]]
-- ==================== 设备信息 ====================
local config = require "air8607d_config"
local M = {}

--[[设备型号从数据区读，不要写死在界面里

优先级：fskv 数据区（出厂/产测可写 device_model）→ 脚本项目数据 _G.PROJECT
        → 配置兜底 config.name。
读到后与 config.name 核对：一致才算「确认正确」；不一致照常显示数据区的值并告警，
不掩盖问题，方便现场发现烧错型号。]]
function M.get_model()
    local fallback = tostring(_G.PROJECT or config.name or "Air8607D")
    local ok, stored = pcall(function()
        return _G.fskv and _G.fskv.get and _G.fskv.get("device_model")
    end)
    local model = fallback
    if ok and type(stored) == "string" and stored ~= "" then
        model = stored
    end
    if config.name and model ~= config.name then
        log.warn("about", "设备型号与项目配置不一致", model, config.name)
    else
        log.info("about", "设备型号确认", model)
    end
    return model
end

--[[内核固件全称：对应官方出厂固件版本表里的 LuatOS-SoC_Vxxxx_模组_编号。
优先 rtos.firmware()；老内核没有这个 API 时回落到 rtos.version() 拼出全称。]]
function M.get_core_firmware()
    local ok, full = pcall(function()
        if rtos.firmware then return rtos.firmware() end
    end)
    if ok and full and full ~= "" then return tostring(full) end
    local ok2, ver = pcall(rtos.version)
    if ok2 and ver then return "LuatOS-SoC_" .. tostring(ver) end
    return "--"
end

local device_info = {
    -- 原来写死成 "Air8101"（另一块板子的型号），是套模板时留下的；
    -- 设备名称默认值走 config.name，用户仍可在关于页自行修改并存 fskv。
    device_name = config.name,
    model = "--",
    core = "--",
    version = "--",
    unique_id = "--",
}
device_info.version = _G.VERSION or "--"
--[[
@function get_device_info
@summary 获取设备信息（型号、唯一ID、内核固件全称、脚本项目版本号）
@return table 设备信息表
]]
local function get_device_info()
    -- 设备型号（数据区）与内核固件全称（运行时）
    device_info.model = M.get_model()
    device_info.core = M.get_core_firmware()
    -- 获取MCU唯一ID（原始格式和十六进制格式）
    local ok, unique_id = pcall(mcu.unique_id)
    if ok and unique_id then
        -- 设备 ID 直接显示十六进制格式，不再保留原始格式
        device_info.unique_id = unique_id:toHex()
    end
    return device_info
end

-- ==================== 事件订阅 ====================
-- 订阅设备信息查询事件
sys.subscribe("ABOUT_DEVICE_GET_INFO", function()
    local info = get_device_info()
    sys.publish("ABOUT_DEVICE_INFO", info)
    log.info("settings_about", "上报设备信息")
end)

return M
