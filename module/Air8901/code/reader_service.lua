local service = {}
local guest_config = require "reader_guest_config"
local storage = require "reader_storage"
local library = require "reader_library"
local network = require "reader_network"
local guest_origin = "https://api.luatos.com"
local guest_endpoint = guest_origin .. "/iot/eink/open_api/"
local download_dir, download_part = "/downloads/", "/.reader-download.part"
local download_active

local function guest_qr_url(value)
    if type(value) ~= "string" then return nil, type(value) end
    local url = value:match("^%s*(.-)%s*$")
    if url == "" then return nil, "empty" end
    if url:find("%c") then return nil, "control character" end

    local lower = url:lower()
    local scheme, authority = lower:match("^(https?)://([^/?#]+)")
    if scheme and not authority:find("%s") then
        local absolute = scheme .. url:sub(#scheme + 1)
        return (absolute:gsub(" ", "%%20")), "absolute"
    end

    local relative = url:sub(1, 2) == "//"
    local host = (relative and lower:sub(3) or lower):match("^([^/?#]+)")
    if host and (host == "luatos.com" or host:match("^[a-z0-9][a-z0-9.-]*%.luatos%.com$")) then
        local encoded = url:gsub(" ", "%%20")
        if relative then return "https:" .. encoded, "scheme-relative" end
        return "https://" .. encoded, "bare host"
    end
    return nil, relative and "scheme-relative host" or "unsupported form"
end

local function guest_request(method, url, data, options)
    return network.request(function()
        if not network.wait_online() then return nil, "网络未连接" end

        local headers = data and { ["Content-Type"] = "application/json" }
        return http.request(method, url, headers, data and json.encode(data), options).wait()
    end)
end

local function guest_value(action, data)
    local label = data.type == "font" and "字体接口" or "平台接口"
    local status, headers, body = guest_request("POST", guest_endpoint .. action, data, { timeout = 10000 })
    if status == nil then return nil, headers end
    if type(status) ~= "number" or status < 200 or status >= 300 or type(body) ~= "string" then
        log.warn("reader.guest", "request status", status)
        return nil, action == "generate" and "获取访问方式失败" or "文件列表获取失败"
    end

    local decoded, response = pcall(json.decode, body)
    if not decoded or type(response) ~= "table" then
        log.warn("reader.guest", "invalid JSON", "http", status)
        return nil, label .. "回包解析失败"
    end

    if response.code ~= 0 and response.code ~= "0" then
        local code = tonumber(response.code)
        log.warn("reader.guest", action, "application code", code or type(response.code))
        if code then return nil, label .. "错误码 " .. tostring(code) end
        return nil, label .. "状态码无效"
    end

    local value = response.value
    if type(value) ~= "table" then
        log.warn("reader.guest", "invalid value type", type(value))
        return nil, "访问数据格式错误"
    end
    return value, status
end

local function device_imei()
    local imei = mobile.imei()
    if type(imei) == "string" and imei:match("^%d+$") then return imei end
end

function service.guest_access()
    local imei = device_imei()
    if not imei then return nil, "无法获取设备号" end
    local value, status = guest_value("generate", { prod = "K8901", imei = imei })
    if not value then return nil, status end
    local number = value.code
    if type(number) == "number" and number >= 0 and number <= 9007199254740991 and number % 1 == 0 then
        number = string.format("%.0f", number)
    elseif type(number) == "string" then
        number = number:match("^%s*(.-)%s*$")
    end
    local url, url_form = guest_qr_url(value.url)
    if type(number) ~= "string" or not number:match("^[A-Za-z0-9][A-Za-z0-9 ]*$") then
        log.warn("reader.guest", "invalid access code", "type", type(number), "QR URL form", url_form)
        return nil, "访问码格式错误"
    end
    if url then
        log.info("reader.guest", "response decoded", "http", status, "QR URL form", url_form)
    else
        log.warn("reader.guest", "manual access available", "QR URL form", url_form)
    end
    return { manual_url = guest_config.manual_url, url = url, number = number }
end

local function valid_file_name(name)
    return type(name) == "string" and #name > 0 and #name <= 255 and utf8.len(name)
        and name ~= "." and name ~= ".." and not name:find("[/\\:%c]")
end

local function saved_file(name, prefix)
    local local_path = download_dir .. name
    return storage.file_exists(local_path) or (prefix ~= "" and storage.file_exists(prefix .. local_path))
end

function service.is_book_archive(name)
    return name:lower():match("%.zip$") ~= nil
end

function service.same_download(left, right)
    return left == right or type(left.source) == "string" and left.source == right.source
end

local function fit_name(stem, limit)
    if #stem <= limit then return stem end
    local cut = utf8.offset(stem, 0, limit + 1)
    return stem:sub(1, cut - 1)
end

function service.download_name(name)
    if not valid_file_name(name) then return nil end
    local stem, extension = name:match("^(.+)(%.[^%.]+)$")
    stem, extension = stem or name, extension or ""
    if #extension >= 60 then return nil end
    local root = storage.download_root()
    local prefix = root == "/" and "" or root
    local is_archive = service.is_book_archive(name)
    for number = 0, 4096 do
        local suffix = number == 0 and "" or "(" .. number .. ")"
        local limit = 63 - #extension - #suffix
        if limit < 1 then return nil end
        local title = fit_name(stem, limit) .. suffix
        local candidate = title .. extension
        if valid_file_name(candidate) and not saved_file(candidate, prefix)
            and not (is_archive and library.title_exists(title)) then return candidate, title end
    end
end

local function list_files(file_type, page, size)
    local imei = device_imei()
    if not imei then return nil, "无法获取设备号" end
    local value, reason = guest_value("list", { code = imei, type = file_type, page = page, size = size })
    if not value then return nil, reason end
    local current, pages = math.tointeger(value.current), math.tointeger(value.pages)
    if not current or not pages or type(value.records) ~= "table" or #value.records > size then
        return nil, "文件列表格式错误"
    end
    return { current = math.max(1, current), pages = math.max(1, pages), files = {} }, value.records
end

function service.guest_files(page, size)
    local list, records = list_files("txt", page, size)
    if not list then return nil, records end
    local files = list.files
    local root = storage.download_root()
    local prefix = root == "/" and "" or root
    for _, record in ipairs(records) do
        local valid = type(record) == "table" and valid_file_name(record.name)
        local bytes = valid and math.tointeger(record.size)
        if not bytes or bytes < 0 then return nil, "文件记录格式错误" end
        local source = (type(record.id) == "string" or type(record.id) == "number") and "id:" .. tostring(record.id)
            or type(record.uri) == "string" and "uri:" .. record.uri
        local saved
        if service.is_book_archive(record.name) then
            saved = library.installed(source)
        else
            saved = saved_file(record.name, prefix)
        end
        files[#files + 1] = { name = record.name, size = bytes, uri = record.uri, source = source, saved = saved }
    end
    log.info("reader.guest", "file list decoded", "page", list.current, "count", #files)
    return list
end

local function valid_download_uri(uri)
    return type(uri) == "string" and uri:match("^/[^/]") and not uri:find("[\\%s%c#]")
end

function service.font_files(page, size)
    local list, records = list_files("font", page, size)
    if not list then return nil, records end
    for _, record in ipairs(records) do
        if type(record) ~= "table" or not valid_file_name(record.name) then return nil, "字体名称格式错误" end
        local id, bytes = record.id, math.tointeger(record.size)
        local hash, format, uri = record.sha256, record.format, record.uri
        if not valid_download_uri(uri) then return nil, "字体文件格式错误" end
        local path = uri:match("^[^?]+")
        if format == nil and (record.name:lower():match("%.zip$") or path:lower():match("%.zip$")) then
            format = "ZIP"
        end
        if type(id) ~= "string" or #id > 80 or not id:match("^[%w_.%-]+$")
            or not bytes or bytes < 8 or bytes > 2240 * 1024
            or hash ~= nil and (type(hash) ~= "string" or #hash ~= 64 or not hash:match("^%x+$"))
            or (format ~= nil and format ~= "RP16" and format ~= "RPZ2" and format ~= "ZIP") then return nil, "字体文件格式错误" end
        list.files[#list.files + 1] = {
            id = id, name = record.name:gsub("%.[Zz][Ii][Pp]$", ""), size = bytes, sha256 = hash and hash:lower(), format = format, uri = uri,
        }
    end
    log.info("reader.font", "platform list decoded", "page", list.current, "count", #list.files)
    return list
end

function service.download_file(file, root, part, path, on_progress)
    if download_active then return nil, "已有文件在下载" end
    local size = math.tointeger(file.size)
    if not size or size < 0 then return nil, "文件大小无效" end
    local uri = file.uri
    if not valid_download_uri(uri) then
        return nil, "文件链接无效"
    end
    if storage.file_exists(path) then return nil, "同名文件已保存" end
    os.remove(part)
    local ok, total, used, block = io.fsstat(root)
    if not ok then return nil, "存储不可用" end
    if size > (total - used - 1) * block then return nil, "设备空间不足" end
    download_active = true
    local called, status, reason, bytes = pcall(guest_request, "GET", guest_origin .. uri, nil,
        { timeout = 60000, dst = part, callback = on_progress })
    download_active = false
    if called and status == 200 and bytes == size and io.fileSize(part) == bytes
        and not storage.file_exists(path) and os.rename(part, path) then
        log.info("reader.guest", "file downloaded", "bytes", bytes, "storage", root)
        return true, path
    end
    os.remove(part)
    return nil, called and status == nil and reason or "下载失败，请重试"
end

function service.guest_download(file, name, on_progress)
    name = name or file.name
    if not valid_file_name(name) then return nil, "文件名无效" end
    if #name > 63 then return nil, "文件名过长" end
    local root = storage.download_root()
    local prefix = root == "/" and "" or root
    if saved_file(name, prefix) then return nil, "同名文件已保存" end
    local directory = prefix .. download_dir
    io.mkdir(directory)
    return service.download_file(file, root, prefix .. download_part, directory .. name, on_progress)
end

return service
