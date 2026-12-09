--[[
@module  settings_config_app
@summary 设置配置管理模块（fskv 持久化）
@version 1.0
@date    2026.04.02
@author  江访
@usage
本模块管理应用配置参数，使用fskv进行持久化存储。

消息协议（订阅/发布）:
订阅: CONFIG_GET_DEVICE_NAME          → 查询设备名称
订阅: CONFIG_SET_DEVICE_NAME(name)    → 设置设备名称
订阅: STORAGE_PRIORITY_GET            → 查询存储优先级
订阅: STORAGE_PRIORITY_SET(list)      → 设置存储优先级
发布: CONFIG_DEVICE_NAME_VALUE(name)  → 设备名称返回值
发布: CONFIG_CHANGED(key, value)      → 配置项变更通知
发布: STORAGE_PRIORITY_VALUE(list)    → 存储优先级返回值
发布: STORAGE_PRIORITY_CHANGED(list)  → 存储优先级变更通知

功能：
1. 开机自动初始化fskv
2. 管理设备名称等配置参数
3. 提供配置参数的读取和保存接口
]]

-- ==================== 配置常量 ====================

-- 配置项键名
local CONFIG_KEYS = {
    DEVICE_NAME      = "device_name",
    IOT_ACCOUNT      = "iot_account",
    IOT_PASSWORD     = "iot_password",
    IOT_NICKNAME     = "iot_nickname",
    IOT_LOGIN_TIME   = "iot_login_time",
    STORAGE_PRIORITY = "storage_priority",
}

-- 默认值（不在此处定义，动态生成）
-- 注意：默认值通过 get_default_device_name() 函数动态获取

-- ==================== 局部变量 ====================

-- fskv初始化状态
local fskv_initialized = false

-- ==================== 私有函数 ====================

--[[
@function get_default_device_name
@summary 获取默认设备名称（动态拼接模组型号 + 后缀）
@return string 默认设备名称
]]
local function get_default_name()
    -- 旧版按主控芯片拼成「合宙引擎主机1602」，那是套模板留下的名字，
    -- 既不是本机型号，还和关于页的「设备型号 Air8607D」对不上。
    -- 默认名直接用整机型号；用户仍可在关于页自行改名。
    local cfg = _G.project_config or {}
    return cfg.name or _G.PROJECT or "Air8607D"
end

--[[
@function init_fskv
@summary 初始化 fskv，如未初始化则设置默认值
@return boolean 初始化是否成功
]]
local function init_fskv()
    if fskv_initialized then
        return true
    end

    local result = fskv.init()
    if result then
        fskv_initialized = true
        log.info("settings_config", "fskv初始化成功")

        -- 初始化默认值；顺带把旧版模板名（合宙引擎主机 / 合宙引擎主机1602）
        -- 纠正成整机型号，否则老机器 FSKV 里存着旧值，重烧后仍显示别的名字。
        -- 用户自己改过的名字不动。
        local default_name = get_default_name()
        local value = fskv.get(CONFIG_KEYS.DEVICE_NAME)
        if type(value) ~= "string" or value == "" or value:match("^合宙引擎主机%d*$") then
            fskv.set(CONFIG_KEYS.DEVICE_NAME, default_name)
            log.info("settings_config", "设置默认值", CONFIG_KEYS.DEVICE_NAME, default_name)
        end
        -- 旧优先级里若还存着外挂 Flash，直接重写，避免 exapp 也读到不存在的位置
        local pri = fskv.get(CONFIG_KEYS.STORAGE_PRIORITY)
        if type(pri) == "string" and (pri:find("little_flash") or pri:find("nand_flash")) then
            fskv.set(CONFIG_KEYS.STORAGE_PRIORITY, '["sd_tf","internal"]')
            log.info("settings_config", "清理旧存储优先级", pri)
        end

        return true
    else
        log.error("settings_config", "fskv初始化失败")
        return false
    end
end

--[[
@function get_config
@summary 获取配置值
@param key 配置键名
@param default_value 默认值（可选）
@return any 配置值
]]
local function get_config(key, default_value)
    if not fskv_initialized then
        log.warn("settings_config", "fskv未初始化，尝试初始化")
        if not init_fskv() then
            return default_value or ""
        end
    end

    local value = fskv.get(key)
    if value == nil then
        value = default_value or ""
    end
    return value
end

--[[
@function set_config
@summary 设置配置值并发布变更事件
@param key 配置键名
@param value 配置值
@return boolean 是否设置成功
]]
local function set_config(key, value)
    if not fskv_initialized then
        log.warn("settings_config", "fskv未初始化，尝试初始化")
        if not init_fskv() then
            return false
        end
    end

    local result = fskv.set(key, value)
    if result then
        log.info("settings_config", "配置已保存", key, value)
        -- 发布配置变更事件
        sys.publish("CONFIG_CHANGED", key, value)
    else
        log.error("settings_config", "配置保存失败", key)
    end
    return result
end

-- ==================== 设备名称相关接口 ====================

--[[
@function get_device_name
@summary 获取设备名称
@return string 设备名称
]]
local function get_device_name()
    return get_config(CONFIG_KEYS.DEVICE_NAME)
end

--[[
@function set_device_name
@summary 设置设备名称
@param name 设备名称
@return boolean 是否设置成功
]]
local function set_device_name(name)
    return set_config(CONFIG_KEYS.DEVICE_NAME, name)
end

-- ==================== 事件处理 ====================

-- 订阅获取设备名称事件
sys.subscribe("CONFIG_GET_DEVICE_NAME", function()
    local device_name = get_device_name()
    sys.publish("CONFIG_DEVICE_NAME_VALUE", device_name)
    log.info("settings_config", "上报设备名称", device_name)
end)

-- 订阅设置设备名称事件
sys.subscribe("CONFIG_SET_DEVICE_NAME", function(name)
    if name and #name > 0 then
        set_device_name(name)
    else
        log.warn("settings_config", "设置设备名称失败，名称无效")
    end
end)

-- ==================== 存储优先级 ====================

-- 本板只有 TF 卡和内置文件系统；旧 FSKV 里可能还存着外挂 Flash 的优先级，
-- 读写两侧都过滤一次，界面永远不会再冒出「外挂Flash」。
local ALLOWED_STORAGE = { sd_tf = true, internal = true }
local DEFAULT_PRIORITY = { "sd_tf", "internal" }
local function filter_priority(list)
    local out, seen = {}, {}
    for _, key in ipairs(list or {}) do
        if ALLOWED_STORAGE[key] and not seen[key] then
            out[#out + 1] = key
            seen[key] = true
        end
    end
    -- 缺哪个补哪个：界面上永远是两个真实存在的位置
    for _, key in ipairs(DEFAULT_PRIORITY) do
        if not seen[key] then
            out[#out + 1] = key
            seen[key] = true
        end
    end
    return out
end

-- 订阅获取存储优先级事件
sys.subscribe("STORAGE_PRIORITY_GET", function()
    local priority_str = get_config(CONFIG_KEYS.STORAGE_PRIORITY)
    local priority_list = {}
    if priority_str and priority_str ~= "" then
        local ok, parsed = pcall(json.decode, priority_str)
        if ok and type(parsed) == "table" then
            priority_list = parsed
        end
    end
    priority_list = filter_priority(priority_list)
    sys.publish("STORAGE_PRIORITY_VALUE", priority_list)
    log.info("settings_config", "上报存储优先级", json.encode(priority_list))
end)

-- 订阅设置存储优先级事件
sys.subscribe("STORAGE_PRIORITY_SET", function(priority_list)
    if type(priority_list) ~= "table" or #priority_list == 0 then
        log.warn("settings_config", "无效的存储优先级配置")
        return
    end
    -- 过滤掉不存在的外挂 Flash，避免下次上电又被读回来
    priority_list = filter_priority(priority_list)
    local ok = set_config(CONFIG_KEYS.STORAGE_PRIORITY, json.encode(priority_list))
    if ok then
        log.info("settings_config", "存储优先级已更新", json.encode(priority_list))
        sys.publish("STORAGE_PRIORITY_CHANGED", priority_list)
    end
end)

init_fskv()
