-- 用 Air8000 122 号固件运行，读取当前激活的 SIM 卡，每项读取一次。
PROJECT = "mobile_apdu"
VERSION = "001.000.000"

local sys = require "sys"
local SIM_INDEX = 0 -- 双卡单待时固定为 0，访问当前激活的卡。
local USIM_AID = "A0000000871002" -- USIM AID 前缀，卡片要求完整 AID 时替换此值。

-- CSIM 和 CGLA 失败时返回 nil 和接口错误码。拿到卡片响应后，
-- 最后四个十六进制字符是 SW1SW2，9000 表示命令成功。
local function apdu_data(step, response, err)
    if not response then
        log.error("sim", step, "接口错误", err)
        return nil
    end
    local sw = response:sub(-4)
    if sw ~= "9000" then
        log.error("sim", step, "卡片状态", sw)
        return nil
    end
    return response:sub(1, -5) -- SELECT 成功时，这里可以是空字符串。
end

-- 卡内的号码每字节先存低半字节，再存高半字节。
local function swap_nibbles(hex)
    return (hex:gsub("(.)(.)", "%2%1"))
end

local function read_iccid()
    -- 基本通道上先选 MF（3F00），再选 EF.ICCID（2FE2）。
    if not apdu_data("CSIM SELECT MF", mobile.csim(SIM_INDEX, "00A4000C023F00")) then return end
    if not apdu_data("CSIM SELECT EF.ICCID", mobile.csim(SIM_INDEX, "00A4000C022FE2")) then return end

    local data = apdu_data("CSIM READ ICCID", mobile.csim(SIM_INDEX, "00B000000A")) -- 读 10 字节。
    if not data then return end
    local iccid = swap_nibbles(data):gsub("F+$", "")
    if #data ~= 20 or not iccid:match("^%d+$") then
        log.error("sim", "EF.ICCID 数据格式错误")
        return
    end
    log.info("sim", "ICCID", iccid)
end

local function read_imsi()
    -- CCHO 打开逻辑通道并选中 USIM 应用。成功返回通道号，失败返回 nil 和错误码。
    local channel, err = mobile.ccho(SIM_INDEX, USIM_AID)
    if not channel then
        log.error("sim", "CCHO", err)
        return
    end

    local data
    if channel > 3 then
        -- 此示例使用 1–3 号通道，122 号固件会把通道号填入 CGLA 的 CLA。
        log.error("sim", "示例仅使用逻辑通道 1–3", channel)
    elseif apdu_data("CGLA SELECT EF.IMSI", mobile.cgla(SIM_INDEX, channel, "00A4000C026F07")) then
        data = apdu_data("CGLA READ IMSI", mobile.cgla(SIM_INDEX, channel, "00B0000009")) -- 读 9 字节。
    end

    -- 只要打开过通道，读卡失败也要关闭。CCHC 成功返回 true，失败返回 nil 和错误码。
    local closed, close_err = mobile.cchc(SIM_INDEX, channel)
    if not closed then
        log.error("sim", "CCHC", close_err)
    end
    if not data then return end

    -- 首字节记录有效内容的字节数。交换半字节后去掉身份类型和奇偶标志，再去掉末尾填充 F。
    local bytes = tonumber(data:sub(1, 2), 16)
    if #data ~= 18 or not bytes or bytes < 1 or bytes > 8 then
        log.error("sim", "EF.IMSI 数据长度错误")
        return
    end
    local imsi = swap_nibbles(data:sub(3, 2 + bytes * 2)):sub(2):gsub("F+$", "")
    if not imsi:match("^%d+$") then
        log.error("sim", "EF.IMSI 数据格式错误")
        return
    end
    log.info("sim", "IMSI", imsi)
end

sys.taskInit(function()
    if not mobile or not mobile.csim then
        log.error("sim", "当前固件未启用 SIM APDU")
        return
    end

    -- APDU 在 sys 任务内发送，等 SIM 就绪即可，无需等待网络注册。
    for _ = 1, 10 do
        if mobile.simPin() then
            read_iccid()
            read_imsi()
            return
        end
        sys.wait(1000)
    end
    log.error("sim", "SIM 未就绪")
end)

sys.run()
