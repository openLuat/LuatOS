-- 切换到本示例前，在 main.lua 中注释 require "mobile_test" 和 require "sim_switch_test"。
-- 可选填写卡片上的有效 AID，以演示逻辑通道。留空时只演示基本通道。
local aid_hex = nil

sys.taskInit(function()
    if not mobile or not mobile.csim then
        log.error("apdu", "当前固件未启用 SIM APDU")
        return
    end

    local sim_ready = false
    for _ = 1, 10 do
        local sim_id = mobile.simid()
        if (sim_id == 0 or sim_id == 1) and mobile.simPin(sim_id) then
            sim_ready = true
            break
        end
        sys.wait(1000)
    end
    if not sim_ready then
        log.error("apdu", "当前 SIM 卡尚未就绪")
        return
    end

    local select_mf = "00A4000C023F00"
    -- 双卡单待设备的首位 index 固定为整数 0，APDU 访问当前激活的 SIM。
    local response, err = mobile.csim(0, select_mf)
    log.info("apdu", "CSIM SELECT MF", response, err)

    if not aid_hex then
        return
    end
    local channel
    channel, err = mobile.ccho(0, aid_hex)
    if not channel then
        log.error("apdu", "CCHO", err)
        return
    end

    response, err = mobile.cgla(0, channel, select_mf)
    log.info("apdu", "CGLA SELECT MF", response, err)

    local closed
    closed, err = mobile.cchc(0, channel)
    log.info("apdu", "CCHC", closed, err)
end)
