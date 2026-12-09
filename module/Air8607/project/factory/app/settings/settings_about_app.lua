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
local M = {}

-- ==================== 设备信息 ====================
local device_info = {
    device_name = "Air8101",
    model = "--",
    version = "1.0.0",
    kernel = "--",
    unique_id = "--",
}
device_info.version = _G.VERSION

--[[设备型号短名：Air8607 / Air8607A / Air8607W

cfg.name 与 PROJECT 都是 "Engine_Air8607A_10inch_1024x600_000_V000" 这种 42 字符长名，
信息卡放不下（fit_value 会截成 "Engine_Air86..."），尾部的尺寸/版本段对用户也没意义。
取 "Engine_" 之后的型号段即可区分三款；主控芯片三者都是 Air1603，不能用 chip 代替。
优先读当前生效的配置（换 PROJECT 即跟着变），无配置时回退 PROJECT。]]
function M.model_name()
    local src = tostring((_G.project_config or {}).name or "")
    if src == "" then src = tostring(_G.PROJECT or "") end
    local short = src:match("Engine_([%w]+)_")
    if short then return short end
    -- 兜底：任意字符串里直接抓 Air8607 系列
    return src:match("(Air%d+%u?)") or "--"
end

--[[
@function get_device_info
@summary 获取设备信息（型号、唯一ID、固件版本、内核版本）
@return table 设备信息表
]]
local function get_device_info()
    -- 获取设备型号（短名 Air8607 / Air8607A / Air8607W，见 M.model_name）
    device_info.model = M.model_name()
    device_info.chip = (_G.project_config and _G.project_config.chip) or "--"
    -- 获取MCU唯一ID（原始格式和十六进制格式）
    local ok, unique_id = pcall(mcu.unique_id)
    if ok and unique_id then
        -- 设备 ID 直接显示十六进制格式，不再保留原始格式
        device_info.unique_id = unique_id:toHex()
    end
    -- 获取内核固件基础名称
    local ok2, firmware = pcall(rtos.firmware)
    if ok2 and firmware then
        -- 获取版本号信息，more=true 返回版本号数字
        local ok3, ver_str, ver_num = pcall(rtos.version, true)
        if ok3 then
            -- 拼接完整内核版本信息
            -- 格式: LuatOS-SoC_V2022_PC_1
            if firmware:find("LuatOS%-SoC") then
                -- firmware 已经包含前缀，直接拼接版本号
                device_info.kernel = firmware .. "_" .. tostring(ver_num)
            else
                -- 需要加上前缀
                device_info.kernel = firmware .. "_" .. tostring(ver_num)
            end
        else
            -- 获取版本号失败，只显示firmware
            device_info.kernel = firmware
        end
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
