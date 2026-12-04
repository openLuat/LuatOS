--[[
@module  check_wifi
@summary 远程升级wifi固件模块
@version 1.1
@date    2025.11.5
@author  拓毅恒
@usage
检查WiFi版本并自动升级
功能：检查当前Air8000模组的WiFi固件是否为最新版本，若不是则自动启动升级（需确保模组已经正常联网）。
注意：升级完毕后最好取消调用，防止后期版本升级过高导致程序使用不稳定。

本文件没有对外接口，直接在main.lua中require "check_wifi"就可以加载运行。
]]

local exfotawifi = require("exfotawifi")

if not PRODUCT_KEY or PRODUCT_KEY == "" then
    log.error("fotawifi", "请在 main.lua 配置 IoT 项目的 PRODUCT_KEY")
    return
end

exfotawifi.request(function(code, reason)
    if code == 0 then
        log.info("fotawifi", "WiFi 从机刷写完成，开始重启")
        sys.timerStart(pm.reboot, 100)
    elseif reason == "no_update" then
        log.info("fotawifi", "当前无需升级")
    else
        log.error("fotawifi", "WiFi 从机升级失败", code, reason)
    end
end, {slave_name = "LuatOS_Air8000S"})
