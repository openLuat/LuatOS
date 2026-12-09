--[[
@module  settings_about_app
@summary 关于设备业务逻辑层
@version 1.2
@date    2026.12.09
@author  江访
@usage
本模块为关于设备业务逻辑层，收集设备型号、唯一ID、固件版本、主控芯片、屏幕分辨率并上报。

消息协议（订阅/发布）:
订阅: ABOUT_DEVICE_GET_INFO          → 查询设备信息
发布: ABOUT_DEVICE_INFO({model, unique_id, firmware, ...}) → 设备信息返回值
]]
-- ==================== 设备信息 ====================
-- 字段与固件「设置/关于」页一致：设备型号 / 设备ID / 主控芯片 / 固件版本 / 屏幕分辨率
-- 设备名称已按需求移除（不再展示、不再上报）
-- 设备型号取自 OTP 校准区（prodmeta PROD=）；主控芯片读硬件元数据
-- 固件版本一行展示两项：内核:LuatOS-SoC_V1034_Air1101 脚本:001.999.xxx
local device_info = {
    model = "--",
    version = "1.0.0",
    kernel = "--",
    firmware = "--",
    unique_id = "--",
    chip = "--",
    screen = "--",
}
device_info.version = _G.VERSION or device_info.version

--[[
读取 OTP 校准区里的产品型号（prodmeta 扩展库的 PROD= 项）
固件未编入 otp 库、校准区未写入、或值为空时返回 nil，由调用方回退
@return string|nil 设备型号
]]
local function read_calib_model()
    local ok, prodmeta = pcall(require, "prodmeta")
    if not ok or type(prodmeta) ~= "table" then
        log.warn("settings_about", "prodmeta 不可用", prodmeta)
        return nil
    end
    local ok2, prod = pcall(prodmeta.get, "PROD")
    if not ok2 or type(prod) ~= "string" then return nil end
    prod = prod:match("^%s*(.-)%s*$")
    if #prod == 0 then return nil end
    return prod
end

-- ==================== 主控芯片（读硬件） ====================
-- 主控芯片一律从硬件元数据读取，不取工程配置。Air1101 属 Air160X 系列，
-- 硬件层有多种叫法，统一归一化成对外型号（与内核包名
-- LuatOS-SoC_V1034_Air1101_102.soc 里的主控段一致）：
--   rtos.bsp()    → 平台名，可能是 Air1101 也可能是 Air1601
--   hmeta.model() → 模组名，Air1601 / Air1602
--   hmeta.chip()  → 原始芯片，CCM4211
local CHIP_ALIAS = {
    CCM4211 = "Air1101",
    Air1601 = "Air1101",
    Air1602 = "Air1101",
    Air1103 = "Air1101",
}

--[[芯片名归一化：命中别名表返回对外型号，否则原样返回；空串返回 nil]]
local function normalize_chip(raw)
    if type(raw) ~= "string" then return nil end
    raw = raw:match("^%s*(.-)%s*$")
    if #raw == 0 or raw == "PC" then return nil end
    return CHIP_ALIAS[raw] or CHIP_ALIAS[raw:match("^([%w]+)")] or raw
end

--[[
按优先级从硬件读取主控芯片（取到第一个有效值即返回）
@return string|nil 归一化后的对外型号, string|nil 读到的原始值, string|nil 命中的接口名
]]
local function read_chip()
    local probes = {
        { tag = "rtos.bsp",    fn = function() return rtos and rtos.bsp and rtos.bsp() end },
        { tag = "hmeta.model", fn = function() return hmeta and hmeta.model and hmeta.model() end },
        { tag = "hmeta.chip",  fn = function() return hmeta and hmeta.chip and hmeta.chip() end },
    }
    for _, p in ipairs(probes) do
        local ok, raw = pcall(p.fn)
        if ok and type(raw) == "string" then
            local chip = normalize_chip(raw)
            if chip then return chip, raw, p.tag end
        end
    end
    return nil
end

--[[
@function get_device_info
@summary 获取设备信息（型号、唯一ID、固件版本、主控芯片、屏幕分辨率）
@return table 设备信息表
]]
local function get_device_info()
    -- 设备型号：校准区 PROD= 优先，读不到才回退工程配置（配置名只作兜底，避免显示空白）
    local calib_model = read_calib_model()
    if calib_model then
        device_info.model = calib_model
        log.info("settings_about", "设备型号(校准区)", calib_model)
    else
        device_info.model = (_G.project_config and _G.project_config.name) or "--"
        log.warn("settings_about", "校准区无 PROD，回退工程配置", device_info.model)
    end
    -- 主控芯片：读硬件后归一化；硬件接口全不可用时才用工程配置兜底
    local chip_read, chip_raw, chip_from = read_chip()
    if chip_read then
        device_info.chip = chip_read
        log.info("settings_about", "主控芯片(读取)", chip_read,
            "原始", tostring(chip_raw), "接口", tostring(chip_from))
    else
        device_info.chip = (_G.project_config and _G.project_config.chip) or "--"
        log.warn("settings_about", "硬件芯片信息读取失败，回退工程配置", device_info.chip)
    end
    -- 屏幕分辨率：取实际屏幕参数，未初始化时回退工程配置（整屏宽高，不取收窄后的内容区）
    local lcd = _G.project_config and _G.project_config.hw and _G.project_config.hw.lcd
    local sw = _G.screen_w or (lcd and lcd.params and lcd.params.w) or 0
    local sh = _G.screen_h or (lcd and lcd.params and lcd.params.h) or 0
    if sw > 0 and sh > 0 then
        device_info.screen = string.format("%d × %d", sw, sh)
    end
    -- 获取MCU唯一ID（原始格式和十六进制格式）
    local ok, unique_id = pcall(mcu.unique_id)
    if ok and unique_id then
        -- 设备 ID 直接显示十六进制格式（与固件同为大写），不再保留原始格式
        device_info.unique_id = unique_id:toHex():upper()
    end
    -- 内核版本：LuatOS-SoC_<V版本>_<主控>，形如 LuatOS-SoC_V1034_Air1101
    -- 只显示版本号与主控，不带补丁号（_102）和 .soc 扩展名
    -- 不用 rtos.firmware() 原串：部分底包会带板型段（…_Air8607C1_A），与底包文件名不一致
    -- 平台段用上面读到的芯片型号（Air1101），与内核包名口径一致
    local ok2, firmware = pcall(rtos.firmware)
    local ok3, ver_str = pcall(rtos.version, true)
    local soc = device_info.chip
    if soc == "--" or soc == "" then soc = nil end
    if ok3 and ver_str and soc then
        device_info.kernel = string.format("LuatOS-SoC_%s_%s", ver_str, soc)
    elseif ok2 and firmware then
        -- 兜底：拿固件原串，剥掉 .soc 扩展名与尾部补丁号
        local fw = tostring(firmware):gsub("%.soc$", "")
        fw = fw:gsub("_%d+$", "")
        device_info.kernel = fw
    end
    -- 固件版本：内核与脚本合成一行（空格分隔），界面上与「固件版本」同排右对齐展示
    device_info.firmware = string.format("内核:%s 脚本:%s",
        tostring(device_info.kernel), tostring(device_info.version))
    return device_info
end

-- ==================== 事件订阅 ====================
-- 订阅设备信息查询事件
sys.subscribe("ABOUT_DEVICE_GET_INFO", function()
    local info = get_device_info()
    sys.publish("ABOUT_DEVICE_INFO", info)
    log.info("settings_about", "上报设备信息")
end)
