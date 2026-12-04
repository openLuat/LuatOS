--[[
@module exfotawifi
@summary 通过合宙 IoT 平台升级 AirLink Wi-Fi 从机
@version 1.0.6
@date    2026.12.04
@author  魏健强
@usage
local exfotawifi = require("exfotawifi")
exfotawifi.request(function(code, reason)
    log.info("WiFi从机升级", code, reason)
end, {project_key = PRODUCT_KEY, slave_name = "LuatOS_Air8000S"})
]]
local exfotawifi = {}
local is_request = false
local iot_url = "http://iot.openluat.com/api/site/firmware_upgrade"

local function device_query(opts, version)
    local key = opts.project_key or _G.PRODUCT_KEY
    local name = opts.slave_name
    local host = hmeta.model() or ""
    if not name and host:match("^Air8000") then name = "LuatOS_Air8000S" end
    local imei = opts.imei
    if not imei then
        if host:match("^Air8101") then
            imei = wlan.getMac()
        elseif mobile and mobile.imei then
            imei = mobile.imei()
        elseif mcu and mcu.unique_id then
            imei = mcu.unique_id():toHex()
        end
    end
    if not key or key == "" or not name or name == "" or not imei or imei == "" then return nil end

    local mac = opts.slave_deviceid
    if not mac then
        if opts.id ~= nil then
            local status = airlink.status and airlink.status(opts.id)
            if status and status.sta_adapter and status.sta_adapter >= 0 and netdrv and netdrv.mac then
                mac = netdrv.mac(status.sta_adapter)
            end
        elseif host:match("^Air8000") and wlan and wlan.getMac then
            mac = wlan.getMac()
        end
    end
    if mac == "000000000000" then mac = nil end
    local encode = string.urlEncode
    return string.format("?project_key=%s&imei=%s&firmware_name=%s&slave_fota=1&slave_name=%s&slave_core_version=V0000&slave_version=%d&slave_deviceid=%s",
        encode(key), encode(imei), encode(opts.firmware_name or name), encode(name), version, encode(mac or ""))
end

local function platform_error(status, body)
    if body ~= "" then
        local parsed, message = pcall(json.decode, body)
        if parsed and type(message) == "table" and message.code then
            if tonumber(message.code) == 27 then return 4, "no_update" end
            return 4, "platform_" .. tostring(message.code)
        end
    end
    if status == -1 or status == -104 then return 1, "timeout" end
    if not status or status < 0 then return 3, "download_failed" end
    return 4, "http_" .. tostring(status)
end

local function open_package(dir, total)
    local path = dir .. "iot_wifi.bin"
    local ok, blocks, used, block_size, kind = io.fsstat(dir)
    -- /ram/ 未挂载时，VFS 可能返回根分区的统计值。
    if not ok or (dir == "/ram/" and kind ~= "ram") then return nil, "storage_unavailable" end
    if io.exists(path) then
        if not os.remove(path) then return nil, "storage_unavailable" end
        ok, blocks, used, block_size = io.fsstat(dir)
    end
    if not ok or block_size <= 0 then return nil, "storage_unavailable" end
    local free = (blocks - used) * 1.0 * block_size
    local reserve = 2 * block_size -- 文件系统元数据
    if kind == "ram" then
        -- RAM FS 的已用块只统计文件，网络和其他任务也占用系统堆。
        local heap, allocated = rtos.meminfo("sys")
        free = math.min(free, heap - allocated)
        reserve = math.max(reserve, 32 * 1024)
    end
    if free - reserve < total then return nil, "insufficient_space" end
    local file = io.open(path, "wb")
    if not file then return nil, "storage_unavailable" end
    -- 有些文件系统可以创建空文件，却不能写入数据。
    local written = file:write("\0")
    if not file:close() or not written or io.fileSize(path) ~= 1 then
        os.remove(path)
        return nil, "storage_write_failed"
    end
    file = io.open(path, "wb")
    if not file then
        os.remove(path)
        return nil, "storage_unavailable"
    end
    log.info("exfotawifi", "暂存文件", path, "包大小", total, "可用字节", free)
    return file, path
end

local function valid_package(path, name, size)
    if name ~= "LuatOS_Air6208" then return size >= 256 * 1024 end
    -- XT804 OTA 镜像由 64 字节头和应用数据组成，可能小于 BK 全量包。
    if size <= 64 then return false end
    local file = io.open(path, "rb")
    if not file then return false end
    local head = file:read(16)
    file:close()
    return head and #head == 16 and head:sub(1, 4) == "\x9F\xFF\xFF\xA0"
        and string.unpack("<I4", head, 13) == size - 64
end

local function download_iot(opts, stage)
    if not socket.adapter() and not sys.waitUntil("IP_READY", 30000) then return 1, "network_timeout" end
    for attempt = 1, 30 do
        if airlink.ready(opts.id) then break end
        sys.wait(1000)
    end
    if not airlink.ready(opts.id) then return 5, "airlink_not_ready" end
    local version = airlink.sver(opts.id)
    if type(version) ~= "number" then return 5, "missing_slave_version" end
    local query = device_query(opts, version)
    if not query then return 5, "missing_device_info" end

    local fields, firmware, failure = {}, false, nil
    local received, reply = 0, ""
    local request = {url = iot_url .. query, timeout = (opts.timeout or 180000) / 1000, is_big_file = true}
    request.on_headers = function(status, headers)
        for k, v in pairs(headers) do fields[k:lower()] = v end
        local mime = (fields["content-type"] or ""):lower():match("^%s*([^;%s]+)")
        firmware = status == 200 and mime == "application/octet-stream"
        if not firmware then return true end
        local total = tonumber(fields["content-length"])
        if not total or total <= 0 or total ~= math.floor(total) then
            failure = "incomplete_package"
            return false
        end
        io.mkdir("/http_download/")
        for _, dir in ipairs({"/http_download/", "/ram/"}) do
            local file, result = open_package(dir, total)
            if file then
                stage.file, stage.path, failure = file, result, nil
                return true
            end
            log.warn("exfotawifi", dir, result)
            if result == "insufficient_space" or not failure then failure = result end
        end
        return false
    end
    request.callback = function(total, count, data)
        if not firmware then
            reply = reply .. data:sub(1, 4096 - #reply)
            return
        end
        if failure or count == 0 then return end
        received = received + count
        if total <= 0 or received > total then
            failure = "incomplete_package"
        elseif not stage.file:write(data) then
            failure = "storage_write_failed"
        end
    end
    local status = require("httpplus").request(request)
    if stage.file then
        if not stage.file:close() then failure = "storage_write_failed" end
        stage.file = nil
    end
    if failure then return 3, failure end
    if status ~= 200 or not firmware then return platform_error(status, reply) end
    local size = stage.path and io.fileSize(stage.path)
    if not size or size ~= received or size ~= tonumber(fields["content-length"])
        or not valid_package(stage.path, opts.slave_name, size) then
        return 3, "incomplete_package"
    end
    -- 平台在 OTA 文件名后追加时间戳；实例 SPI 升级需要目标版本。
    local filename = fields["content-disposition"] or ""
    local target_text = filename:match("_V(%d+)%.bin") or filename:match("_V(%d+)%.img")
    local target = tonumber(target_text)
    if target and target <= version then return 4, "no_update" end
    if not airlink.sfota(stage.path, opts.id, target) then return 3, "sfota_rejected" end
    return 0
end

local function run_request(callback, opts)
    local instance = opts.id
    local stage = {}
    local ok, code, reason = pcall(download_iot, opts, stage)
    if not ok or code ~= 0 then
        if stage.file then stage.file:close() end
        if stage.path then os.remove(stage.path) end
        is_request = false
        if not ok then
            log.error("exfotawifi", code)
            code, reason = 5, "request_error"
        end
        if callback then callback(code, reason) end
        return reason == "no_update", reason
    end
    -- sfota 到订阅之间没有让出 Lua 执行权；底层完成消息由消息循环派发。
    local timer
    local function done(result, failure, id)
        if instance ~= nil and id ~= instance then return end
        sys.unsubscribe("AIRLINK_SFOTA_DONE", done)
        os.remove(stage.path)
        is_request = false
        if timer then sys.timerStop(timer) end
        if callback then callback(result and 0 or 3, failure) end
    end
    sys.subscribe("AIRLINK_SFOTA_DONE", done)
    if callback then
        timer = sys.timerStart(function()
            -- 超时不代表底层已停止读文件；迟到的事件只清理，不重复回调。
            timer = nil
            local notify = callback
            callback = nil
            notify(1, "sfota_timeout")
        end, 300000)
    end
    return true, "accepted"
end

--[[
request()：在 task 中调用，使用 PRODUCT_KEY。返回 bool, reason；true 表示升级已受理或无更新。
request(cb, opts)：异步请求 IoT 从机升级。需支持 AIRLINK_SFOTA_DONE 的底层。
opts.project_key 默认 PRODUCT_KEY；opts.slave_name 为 LuatOS_型号（Air8000 主控默认 LuatOS_Air8000S）。
opts.firmware_name 默认同 slave_name。可覆盖主控标识 imei、从机 STA MAC slave_deviceid、
HTTP 超时 timeout（毫秒）；多实例主控用 id 指定目标 Wi-Fi 实例。
cb(code, reason)：0=收到刷写成功事件，1=超时，3=下载或刷写失败，4=平台未下发固件
（reason 为 no_update 表示无更新），5=参数、就绪状态或忙。刷写超时后需等底层结束或重启才能重试。
下载依赖支持 on_headers 的 httpplus。两处暂存目录均无法使用时，错误码 3 的原因包括
insufficient_space（空间不足）、storage_unavailable（目录不可用）或 storage_write_failed（写入失败）。
]]
function exfotawifi.request(callback, opts)
    if callback ~= nil and type(callback) ~= "function" then return false, "invalid_argument" end
    if opts ~= nil and type(opts) ~= "table" then
        if callback then callback(5, "invalid_argument") end
        return false, "invalid_argument"
    end
    if is_request then
        if callback then callback(5, "busy") end
        return false, "busy"
    end
    is_request = true
    if callback then
        sys.taskInit(run_request, callback, opts or {})
    else
        return run_request(nil, opts or {})
    end
end

function exfotawifi.version()
    return "202612040001"
end

log.debug("exfotawifi", "version -> " .. exfotawifi.version())
return exfotawifi
