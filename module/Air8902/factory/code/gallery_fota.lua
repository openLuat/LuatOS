local M = {}
local TAG = "gallery.fota"
local PROJECT_KEY = "08yy9G6ra4mze7hyVYTbC5MALbDBJBYD"
local STATUS_EVENT = "AIR8902_FOTA_STATUS"
local STATE_FILE = "/fota_state.json"
local CHECK_TIMEOUT = 65000
local PHASE_TIMEOUT = {checking = 125000, new_version = CHECK_TIMEOUT}
local TERMINAL = {
    no_new_version = true, check_fail = true, download_fail = true,
    rebooting = true,
}
local libfota3

function M.check_once(before_reboot)
    if PROJECT_KEY == "" then
        log.info(TAG, "未配置合宙 IoT 项目密钥")
        return
    end

    local adapter = socket.LWIP_GP
    socket.dft(adapter)
    local pending_report = not libfota3 and io.exists(STATE_FILE)
    if not libfota3 then libfota3 = require("libfota3") end

    if pending_report then
        -- 等官方库接管上次升级记录，再发起新的检查。
        for _ = 1, 65 do
            if not io.exists(STATE_FILE) then break end
            sys.waitUntil(STATUS_EVENT, 1000)
        end
        if io.exists(STATE_FILE) then
            log.warn(TAG, "previous OTA result still pending")
            return "timeout"
        end
    end
    local last_status
    libfota3.config({
        project_key = PROJECT_KEY,
        script_name = PROJECT,
        script_version = VERSION,
        auto = false,
        on_confirm = function(action, _, confirm)
            if action == "reboot" and before_reboot then before_reboot() end
            confirm(true)
        end,
        on_status = function(status, message, percent)
            if status == "network_fail" and last_status == status then return end
            last_status = status
            if status == "downloading" and percent and percent % 10 ~= 0 then return end
            log.info(TAG, status, message, percent)
            if PHASE_TIMEOUT[status] or status == "download_start" or TERMINAL[status] then
                sys.publish(STATUS_EVENT, status)
            end
        end,
    })
    libfota3.check_update()

    local timeout = CHECK_TIMEOUT
    while true do
        local received, status = sys.waitUntil(STATUS_EVENT, timeout)
        if not received then
            log.warn(TAG, "OTA check timed out")
            return "timeout"
        end
        if TERMINAL[status] then return status end
        -- 开始下载后由官方库的 HTTP 超时和终态处理，升级包写入时不能休眠。
        timeout = PHASE_TIMEOUT[status]
    end
end

return M
