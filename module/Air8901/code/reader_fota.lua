local update = {}
local network = require "reader_network"
local libfota3
local pending_boot_report
local installing = false

function update.installing()
    return installing
end
local project_key = "JDvLgfOgVL7ASlcFFCXCm175mWXyJVp8"

local function load_ota()
    -- The library schedules its check and boot reports as separate tasks.
    -- Count each task until it exits, including reports still retrying.
    local ota_sys = setmetatable({
        taskInit = function(run, ...) return sys.taskInit(network.request, run, ...) end,
    }, { __index = sys })
    -- Keep V2058 compatibility scoped to this instance of the official libfota3.
    local function seconds()
        local sec, usec = mcu.ticks2(0)
        return sec + usec / 1000000
    end
    local write_started
    local ota_fota = setmetatable({
        file = function(...)
            local ok, err, cache = fota.file(...)
            write_started = seconds()
            return ok, err, cache
        end,
        isDone = function()
            if write_started and seconds() - write_started >= 120 then return false, false end
            return fota.isDone()
        end,
    }, { __index = fota })
    local ota_http = { request = function(method, url, ...)
        -- This revision matches an IMEI using regex syntax in a Lua pattern.
        -- Use the IMEI parameter for the reader's 15-digit cellular identifier.
        if method == "GET" then
            url = url:gsub("(/turnkey_fota)%?mac=(%d+)&", function(path, id)
                return path .. (#id == 15 and "?imei=" or "?mac=") .. id .. "&"
            end, 1)
        end
        return http.request(method, url, ...)
    end }
    local ota_log = setmetatable({
        info = function(tag, event, ...)
            if event == "check" or event == "download" then return log.info(tag, event) end
            return log.info(tag, event, ...)
        end,
        error = function(tag, event, ...)
            if event == "check json parse failed" then return log.error(tag, event) end
            return log.error(tag, event, ...)
        end,
    }, { __index = log })
    local env = setmetatable({
        sys = ota_sys, http = ota_http, fota = ota_fota, log = ota_log,
        os = setmetatable({clock = seconds}, {__index = os}),
        hmeta = setmetatable({devid = hmeta and hmeta.devid or mobile.imei}, {__index = hmeta}),
    }, { __index = _G })
    local chunk, reason = loadfile("/luadb/libfota3.luac", "b", env)
    if not chunk then chunk, reason = loadfile("/luadb/libfota3.lua", "t", env) end
    if not chunk then return nil, reason end
    return chunk()
end

function update.start(show)
    sys.taskInit(network.request, function()
        if not network.wait_online() then
            log.warn("reader.fota", "network unavailable")
            return
        end

        socket.sntp()
        if os.time() < 1577836800 then sys.waitUntil("NTP_UPDATE", 30000) end

        if not libfota3 then
            local reason
            pending_boot_report = io.exists("/fota_state.json")
            libfota3, reason = load_ota()
            if not libfota3 then
                log.warn("reader.fota", "library load failed", reason)
                return
            end
        end
        -- The library reports the previous upgrade before its state file can be reused.
        if pending_boot_report then
            for _ = 1, 65 do
                if not io.exists("/fota_state.json") then break end
                sys.wait(1000)
            end
            pending_boot_report = io.exists("/fota_state.json")
            if pending_boot_report then
                log.warn("reader.fota", "previous upgrade report pending")
                return
            end
        end
        local offline_polls = 0
        libfota3.config({
            project_key = project_key,
            auto = false,
            on_confirm = function(action, info, confirm)
                if action == "download" then
                    if type(info.version) ~= "string" or not utf8.len(info.version) or not info.version:find("%S") then
                        log.warn("reader.fota", "invalid version")
                        confirm(false)
                        return
                    end
                    show({ stage = "confirm", version = info.version, choose = function(accept)
                        installing = accept
                        confirm(accept)
                    end })
                elseif action == "reboot" and installing then
                    require("reader_cloud").wait_idle()
                    confirm(true)
                else
                    confirm(false)
                end
            end,
            on_status = function(stage, _, percent)
                if stage == "network_fail" then
                    offline_polls = offline_polls + 1
                    if offline_polls < 60 then return end
                end
                offline_polls = 0
                if stage ~= "downloading" then log.info("reader.fota", stage) end
                if not installing then return end
                if stage == "download_start" then
                    show({ stage = "progress" })
                elseif stage == "downloading" then
                    show({ stage = "progress", percent = math.max(0, math.min(100, percent)) })
                elseif stage == "download_done" then
                    show({ stage = "ready", percent = 100 })
                elseif stage == "rebooting" then
                    show({ stage = "reboot", percent = 100 })
                elseif stage == "download_fail" or stage == "network_fail" or stage == "check_fail" then
                    installing = false
                    show({ stage = "failed" })
                end
            end,
        })
        libfota3.check_update()
    end)
end

return update
