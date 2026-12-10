local zip = {}

local function read_at(file, offset, size)
    if not file:seek("set", offset) then return end
    local data = file:read(size)
    if data and #data == size then return data end
end

local function entries(file, cooperate, min_entries)
    local length = assert(file:seek("end"))
    assert(length >= 22)
    local tail_offset = length - 22
    local tail = assert(read_at(file, tail_offset, 22))
    if tail:sub(1, 4) ~= "PK\5\6" or tail:sub(21, 22) ~= "\0\0" then
        tail_offset = math.max(0, length - 65557)
        local chunks = {}
        for offset = tail_offset, length - 1, 1024 do
            chunks[#chunks + 1] = assert(read_at(file, offset, math.min(1024, length - offset)))
            cooperate()
        end
        tail = table.concat(chunks)
    end
    local directory_at, directory_size, count
    for pos = #tail - 21, 1, -1 do
        if tail:sub(pos, pos + 3) == "PK\5\6" then
            local disk, start_disk, local_count, total, size, start, comment =
                string.unpack("<I2I2I2I2I4I4I2", tail, pos + 4)
            if pos + 21 + comment == #tail then
                assert(disk == 0 and start_disk == 0 and local_count == total and total >= min_entries and total <= 16)
                assert(start + size == tail_offset + pos - 1)
                directory_at, directory_size, count = start, size, total
                break
            end
        end
    end
    assert(count and directory_size >= 46 * count)
    local files, seen, entries_info, expanded = {}, {}, {}, 0
    local directory_start = directory_at
    local stop = directory_at + directory_size
    for index = 1, count do
        local h = assert(read_at(file, directory_at, 46))
        assert(h:sub(1, 4) == "PK\1\2")
        local flags, method = string.unpack("<I2I2", h, 9)
        local crc, compressed, size, name_size, extra, comment = string.unpack("<I4I4I4I2I2I2", h, 17)
        assert(flags & 1 == 0 and (method == 0 or method == 8) and name_size > 0 and name_size <= 63)
        assert(method ~= 0 or compressed == size)
        local name = assert(read_at(file, directory_at + 46, name_size))
        assert(utf8.len(name) and name ~= "." and name ~= ".." and not name:find("[/\\:%c]"))
        assert(not seen[name] and name:sub(1, 1) ~= ".")
        seen[name], files[index], expanded = true, name, expanded + size
        local header_at = string.unpack("<I4", h, 43)
        local local_header = assert(read_at(file, header_at, 30))
        assert(local_header:sub(1, 4) == "PK\3\4")
        local local_flags, local_method = string.unpack("<I2I2", local_header, 7)
        local local_name, local_extra = string.unpack("<I2I2", local_header, 27)
        assert(local_flags == flags and local_method == method and local_name == name_size)
        assert(read_at(file, header_at + 30, local_name) == name)
        local data_at = header_at + 30 + local_name + local_extra
        assert(data_at + compressed <= directory_start)
        entries_info[index] = { name = name, method = method, crc = crc, compressed = compressed,
            size = size, offset = data_at }
        directory_at = directory_at + 46 + name_size + extra + comment
        assert(directory_at <= stop)
        cooperate()
    end
    assert(directory_at == stop)
    return files, expanded, entries_info
end

local function no_yield() end

function zip.inspect(path, cooperate, min_entries)
    local file = io.open(path, "rb")
    if not file then return end
    local ok, files, expanded, parts = pcall(entries, file, cooperate or no_yield, min_entries or 2)
    file:close()
    if ok then return files, expanded, parts end
end

local function extract(path, parts, destination, cooperate, on_progress)
    cooperate = cooperate or no_yield
    local input = io.open(path, "rb")
    if not input then return nil, "ZIP read failed" end
    local output
    local ok, reason = pcall(function()
        for _, part in ipairs(parts) do
            assert(input:seek("set", part.offset), "ZIP seek failed")
            output = assert(io.open(destination(part.name), "wb"))
            local remaining, crc = part.compressed, 0xffffffff
            local written = 0
            local function read()
                if remaining == 0 then return end
                local count = math.min(1024, remaining)
                local data = input:read(count)
                assert(data and #data == count, "Truncated ZIP entry")
                remaining = remaining - count
                cooperate()
                return data
            end
            local function write(data)
                assert(output:write(data), "ZIP write failed")
                crc = crypto.crc32(data, crc, 0x04c11db7, 0) & 0xffffffff
                if on_progress then
                    written = written + #data
                    on_progress(written)
                end
                cooperate()
            end
            if part.method == 0 then
                while remaining > 0 do write(read()) end
            else
                require("reader_inflate").expand(read, write, part.size)
            end
            assert(remaining == 0 and (crc ~ 0xffffffff) == part.crc, "ZIP CRC mismatch")
            assert(output:close(), "ZIP close failed")
            output = nil
            cooperate()
        end
    end)
    if output then output:close() end
    input:close()
    if ok then return true end
    return nil, reason
end

function zip.extract(path, directory, parts, cooperate)
    return extract(path, parts, function(name) return directory .. name end, cooperate)
end

function zip.extract_file(path, part, output, cooperate, on_progress)
    return extract(path, { part }, function() return output end, cooperate, on_progress)
end

return zip
