local bitmap = require "reader_bitmap"
local service = require "reader_service"
local storage = require "reader_storage"
local zip = require "reader_zip"

local fonts = {}
local built_in = { key = "hzfont", name = "hzfont 内置字库", detail = "固件内置" }
local downloaded, by_key = {}, {}
local max_bitmap_bytes = 6 + 0xffff * 34

local function prefix(root)
    return root == "/" and "" or root
end

local function file_revision(file)
    return file.sha256 or "uri:" .. file.size .. ":" .. file.uri
end

local function file_key(file)
    return crypto.md5("font:" .. file.id .. ":" .. file_revision(file)):lower()
end

function fonts.same_platform_file(left, right)
    return left.id == right.id and file_revision(left) == file_revision(right)
end

local function register(key, meta, path, checked)
    local item = { key = key, name = meta.name:gsub("%.[Zz][Ii][Pp]$", ""), size = meta.size, sha256 = meta.sha256,
        format = meta.format, path = path, checked = checked }
    by_key[key] = item
    downloaded[#downloaded + 1] = item
    return item
end

local function load_volume(root)
    local directory = prefix(root) .. "/fonts/"
    if not io.dexist(directory) then return end
    local offset = 0
    repeat
        local ok, entries = io.lsdir(directory, 32, offset)
        if not ok or type(entries) ~= "table" then return end
        for _, entry in ipairs(entries) do
            local key = entry.type == 0 and entry.name:match("^f(%x+)%.json$")
            if key and #key == 32 and not by_key[key] then
                local stem = directory .. "f" .. key
                local bytes = io.fileSize(stem .. ".json")
                if bytes and bytes > 0 and bytes <= 2048 then
                    local decoded, meta = pcall(function() return json.decode(io.readFile(stem .. ".json")) end)
                    local path = stem .. ".bin"
                    if decoded and type(meta) == "table" and type(meta.name) == "string" and utf8.len(meta.name)
                        and type(meta.size) == "number" and meta.size > 0 and io.fileSize(path) == meta.size
                        and type(meta.sha256) == "string" and #meta.sha256 == 64 and meta.sha256:match("^%x+$")
                        and meta.format == "RP16" then
                        register(key, meta, path)
                    end
                end
            end
        end
        offset = offset + #entries
    until #entries < 32
end

function fonts.load()
    downloaded, by_key = {}, { hzfont = built_in }
    local root = storage.download_root()
    if root ~= "/" then load_volume(root) end
    load_volume("/")
    log.info("reader.font", "installed fonts loaded", #downloaded)
end

function fonts.local_list()
    local list = {}
    if bitmap.hzfont() then list[#list + 1] = built_in end
    for _, item in ipairs(downloaded) do list[#list + 1] = item end
    return list
end

function fonts.installed(file)
    return by_key[file_key(file)]
end

function fonts.remove(item)
    if not item or not item.path or by_key[item.key] ~= item then
        return false, "无法删除该字体"
    end
    if io.exists(item.path) and not os.remove(item.path) then
        return false, "字库文件删除失败"
    end
    local marker = item.path:gsub("%.bin$", ".json")
    if io.exists(marker) and not os.remove(marker) then
        return false, "字库记录删除失败"
    end
    by_key[item.key] = nil
    for i, entry in ipairs(downloaded) do
        if entry == item then table.remove(downloaded, i); break end
    end
    return true
end

local function file_hash(path)
    local ok, digest = pcall(crypto.md_file, "SHA256", path)
    if ok and type(digest) == "string" then return digest:lower() end
end

function fonts.open(key)
    local item = by_key[key]
    if not item then return false, "找不到本机字库" end
    if item == built_in then
        local source = bitmap.hzfont()
        if source then return true, source end
        return false, "hzfont 字库不可用"
    end
    if io.fileSize(item.path) ~= item.size then return false, "字库文件无法读取" end
    if not item.checked then
        if file_hash(item.path) ~= item.sha256 then return false, "字库校验失败" end
        item.checked = true
    end
    local source, reason = bitmap.open(item.path, item.format)
    return source ~= nil, source or reason
end

local function fits_storage(root, bytes)
    local valid, total, used, block = io.fsstat(root)
    return valid and bytes <= (total - used - 1) * block
end

function fonts.install(file, on_progress, on_stage, cooperate)
    local key = file_key(file)
    if by_key[key] then return by_key[key] end
    local root = storage.download_root()
    local directory = prefix(root) .. "/fonts/"
    local stem = directory .. "f" .. key
    local path, marker = stem .. ".bin", stem .. ".json"
    local unpacked = stem .. ".raw"
    local member = stem .. ".member"
    local extract_dir = stem .. ".tmp"
    local native_member
    local partial_marker = marker .. ".part"
    io.mkdir(directory)
    os.remove(path) -- An interrupted installation has no registered metadata.
    os.remove(marker)
    os.remove(unpacked)
    os.remove(member)
    local saved, result = service.download_file(file, root, stem .. ".part", path, on_progress)
    if not saved then return nil, result end
    local ok, item = pcall(function()
        on_stage("校验下载包")
        local digest
        if file.sha256 then
            digest = assert(file_hash(path), "字库校验失败")
            assert(digest == file.sha256, "字库校验失败")
        end
        local input = path
        if file.format == "ZIP" then
            on_stage("解压字库")
            local names, expanded, parts = zip.inspect(path, cooperate, 1)
            assert(names and #names == 1 and names[1]:lower():match("%.bin$") and expanded >= 40
                and expanded <= max_bitmap_bytes, "字体ZIP格式错误")
            assert(fits_storage(root, expanded), "字体空间不足")
            -- Keep large packages cooperative; use the native inflater for small single-font ZIPs.
            if miniz.unzip and expanded <= 256 * 1024 and file.size <= 256 * 1024 then
                native_member = extract_dir .. "/" .. names[1]
                io.mkdir(extract_dir)
                if miniz.unzip(path, extract_dir .. "/", false, 30000, 0)
                    and io.fileSize(native_member) == expanded then input = native_member end
            end
            if input == path then
                local extracted, err = zip.extract_file(path, parts[1], member, cooperate, function(done)
                    on_stage("解压字库", done * 100 // expanded)
                end)
                if not extracted then log.warn("reader.font", "ZIP extraction failed", err) end
                assert(extracted, "字体ZIP解压失败")
                input = member
            end
        end
        local source, reason = bitmap.open(input)
        assert(source, reason)
        local bytes = source.data_start + source.count * 32
        local expanded, unpack_error = true
        if source.blocks then
            if fits_storage(root, bytes) then
                on_stage("转换字库", 0)
                expanded, unpack_error = bitmap.unpack(source, unpacked, cooperate, function(done, total)
                    on_stage("转换字库", done * 100 // total)
                end)
            else
                expanded, unpack_error = false, "字体空间不足"
            end
        end
        bitmap.close(source)
        assert(expanded, unpack_error)
        on_stage("保存字库")
        if source.blocks then input = unpacked end
        if input ~= path then
            assert(io.fileSize(input) == bytes, "字库长度错误")
            assert(os.remove(path) and os.rename(input, path), "字库保存失败")
            digest = nil
        end
        digest = digest or assert(file_hash(path), "字库校验失败")
        local meta = { name = file.name, size = bytes, sha256 = digest, format = "RP16" }
        assert(io.writeFile(partial_marker, json.encode(meta)) and os.rename(partial_marker, marker), "字库保存失败")
        return register(key, meta, path, true)
    end)
    if native_member then os.remove(native_member); io.rmdir(extract_dir) end
    os.remove(member)
    if ok then return item end
    os.remove(partial_marker)
    os.remove(unpacked)
    os.remove(path)
    log.warn("reader.font", "install failed", item)
    return nil, (tostring(item):match("([^:]+)$") or "安装失败"):match("^%s*(.-)%s*$")
end

return fonts
