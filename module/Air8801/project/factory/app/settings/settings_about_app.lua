--[[
@module  settings_about_app
@summary 关于设备业务逻辑层
@version 1.0
@date    2026.04.01
@author  江访
@usage
本模块为关于设备业务逻辑层，收集设备型号、唯一ID、固件版本、内核版本等信息并上报。

消息协议（订阅/发布）:
订阅: ABOUT_DEVICE_GET_INFO          → 查询设备信息
发布: ABOUT_DEVICE_INFO({core, script, ...}) → 设备信息返回值
]]
-- ==================== 设备信息 ====================
local device_info = {
    device_name = (_G.project_config or {}).name or "Air8801",
    model = "K8801",
    version = "1.0.0",
    kernel = "--",
    unique_id = "--",
}
device_info.version = _G.VERSION
--[[
@function get_device_info
@summary 获取设备信息（型号、唯一ID、固件版本、内核版本）
@return table 设备信息表
]]
local function get_device_info()
    -- 设备型号：完整整机型号（K8801_232_RTP_7_1024x600_1），与桌面状态栏同一个值
    local cfg = _G.project_config or {}
    device_info.model = cfg.name or _G.PROJECT or "--"
    -- 获取MCU唯一ID（原始格式和十六进制格式）
    local ok, unique_id = pcall(mcu.unique_id)
    if ok and unique_id then
        -- 设备 ID 直接显示十六进制格式，不再保留原始格式
        device_info.unique_id = unique_id:toHex()
    end
    -- 内核固件名：统一走 config.kernel_firmware_name()（与设置主页同一个值）
    local kernel = cfg.kernel_fw
    if type(cfg.kernel_firmware_name) == "function" then
        local ok2, name = pcall(cfg.kernel_firmware_name)
        if ok2 and type(name) == "string" and name ~= "" then kernel = name end
    end
    device_info.kernel = kernel or "--"
    return device_info
end

-- ==================== 事件订阅 ====================
-- 订阅设备信息查询事件
sys.subscribe("ABOUT_DEVICE_GET_INFO", function()
    local info = get_device_info()
    sys.publish("ABOUT_DEVICE_INFO", info)
    log.info("settings_about", "上报设备信息")
end)
