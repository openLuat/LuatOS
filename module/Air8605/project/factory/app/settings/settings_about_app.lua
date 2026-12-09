--[[
@module  settings_about_app
@summary 关于设备业务逻辑层
@version 2.0
@date    2026.12.09
@author  江访
@usage
本模块为关于设备业务逻辑层，收集设备型号、唯一ID、主控芯片、固件版本、屏幕分辨率并上报。

字段口径（与 Air8607C1 固件设置页一致，设备名称已按需求不再展示）：
  设备型号   OTP 校准区 PROD= 优先（出厂写入）→ PROJECT 推导（…→Air8605M）→ 工程配置名
  设备ID     mcu.unique_id() 十六进制大写
  主控芯片   rtos.bsp() / hmeta.model() 读硬件（工程配置名只作兜底）
  固件版本   一行两项：内核:LuatOS-SoC_V1034_Air1602_102 脚本:001.999.xxx
  屏幕分辨率 实际屏幕宽高（整屏，不取收窄后的内容区）

消息协议（订阅/发布）:
订阅: ABOUT_DEVICE_GET_INFO                               → 查询设备信息
发布: ABOUT_DEVICE_INFO({model, unique_id, chip, firmware, ...}) → 设备信息返回值
]]
-- ==================== 设备信息 ====================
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

local function trim(s)
    return (tostring(s or ""):match("^%s*(.-)%s*$"))
end

-- ==================== 设备型号（读硬件） ====================
--[[
读取 OTP 校准区里的产品型号（prodmeta 扩展库的 PROD= 项，出厂时写入）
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
    prod = trim(prod)
    if #prod == 0 then return nil end
    return prod
end

--[[
PROJECT 推导：Engine_Air8605M_10inch_1024x600_000_4G_V000 → Air8605M
校准区没写 PROD 时，工程名里的机型段就是本机对外型号（PROJECT 本身不改）
@return string|nil 设备型号
]]
local function project_model()
    local prod = trim(_G.PROJECT)
    if #prod == 0 then return nil end
    return prod:match("(Air%d+[WMB]?)")
end

-- ==================== 主控芯片（读硬件） ====================
--[[
按优先级从硬件读取主控芯片（取到第一个有效值即返回）
  rtos.bsp()    → SoC 型号，与内核包名口径一致（Air1602），最可靠
  hmeta.model() → 模组名，可能带变体后缀（Air1602_10in1），截到第一个 _ 之前
工程配置里的芯片名只作兜底：硬件能读到时不用配置名。
@return string|nil 芯片型号, string|nil 读到的原始值, string|nil 命中的接口名
]]
local function read_chip()
    local probes = {
        { tag = "rtos.bsp",    fn = function() return rtos and rtos.bsp and rtos.bsp() end },
        { tag = "hmeta.model", fn = function() return hmeta and hmeta.model and hmeta.model() end },
    }
    for _, p in ipairs(probes) do
        local ok, raw = pcall(p.fn)
        if ok and type(raw) == "string" then
            local chip = trim(raw):match("^([%w%-]+)")
            if chip and chip ~= "" and chip ~= "PC" then
                return chip, raw, p.tag
            end
        end
    end
    return nil
end

--[[
@function get_device_info
@summary 获取设备信息（型号、唯一ID、主控芯片、固件版本、屏幕分辨率）
@return table 设备信息表
]]
local function get_device_info()
    -- 设备型号：校准区 PROD= 优先，读不到按 PROJECT 推导，最后回退工程配置名（避免空白）
    local calib_model = read_calib_model()
    if calib_model then
        device_info.model = calib_model
        log.info("settings_about", "设备型号(校准区)", calib_model)
    else
        device_info.model = project_model() or (_G.project_config and _G.project_config.name) or "--"
        log.warn("settings_about", "校准区无 PROD，回退", device_info.model)
    end
    -- 主控芯片：读硬件；硬件接口全不可用时才用工程配置兜底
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
    -- 内核版本：LuatOS-SoC_<V版本>_<主控>，形如 LuatOS-SoC_V1034_Air1602
    -- 不带尾部补丁号（_102）与 .soc 扩展名：界面上只展示到主控为止
    -- 不用 rtos.firmware() 原串拼主控：部分底包会带板型段（…_Air8607C1_A），与底包文件名不一致
    local ok2, firmware = pcall(rtos.firmware)
    if ok2 and type(firmware) == "string" and #firmware > 0 then
        local fw = trim(firmware):gsub("%.soc$", "")
        fw = fw:gsub("_%d+$", "")          -- 去掉尾部 _102 这类固件类型号
        device_info.kernel = fw
    end
    -- 固件版本：内核与脚本合成一行（空格分隔），界面上与「固件版本」同排展示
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
