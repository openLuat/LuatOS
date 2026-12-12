local outlines = require "misans_pos"

local misans = {}
local cache_limit = 512
local caches, blanks, metrics = {}, {}, {}
local codes
local initialized

local function blank(size, width)
    local bytes = size * ((width + 7) // 8)
    if not blanks[bytes] then blanks[bytes] = string.rep("\0", bytes) end
    return blanks[bytes]
end

local function locate(code, size, width, gray)
    codes = codes or assert(miniz.uncompress(outlines.codes), "Invalid MiSans outline index")
    local first, last = 0, #codes // 2 - 1
    while first <= last do
        local index = (first + last) // 2
        local candidate = string.unpack(">I2", codes, index * 2 + 1)
        if candidate == code then
            if not metrics[size] then
                metrics[size] = assert(miniz.uncompress(outlines[size]), "Invalid MiSans positioning data")
            end
            local x, y, advance = string.unpack("i1i1i1", metrics[size], index * 3 + 1)
            return x + (width - advance) // 2, y
        elseif candidate < code then
            first = index + 1
        else
            last = index - 1
        end
    end
    return (width - gray.width) // 2, (size - gray.height) // 2
end

local function coordinate(pos, offset, source_size, target_size)
    -- The renderer leaves a one-pixel margin around the outline.
    if source_size > target_size + 2 then
        return 1 + pos * (source_size - 2) // target_size
    end
    local placed = math.min(math.max(-1, offset), target_size - source_size + 1)
    return pos - placed
end

local function placement(gray, code, size, width)
    local x, y = locate(code, size, width, gray)
    local columns = {}
    for col = 0, width - 1 do columns[col] = coordinate(col, x, gray.width, width) end
    return columns, y
end

local function monochrome(gray, code, size, width)
    local columns, y = placement(gray, code, size, width)
    local source_width, source_height = gray.width, gray.height
    local pixels = gray:toStr()
    local row_format = ">I" .. ((width + 7) // 8)
    local pad_bits = (-width) & 7
    local rows = {}
    for row = 0, size - 1 do
        local source_y = coordinate(row, y, source_height, size)
        local bits = 0
        if source_y >= 0 and source_y < source_height then
            local row_offset = source_y * source_width + 1
            for col = 0, width - 1 do
                local source_x = columns[col]
                if source_x >= 0 and source_x < source_width and pixels:byte(row_offset + source_x) > 128 then
                    bits = bits | (1 << (width - 1 - col + pad_bits))
                end
            end
        end
        rows[#rows + 1] = string.pack(row_format, bits)
    end
    return table.concat(rows)
end

function misans.init()
    if not initialized then
        if not hzfont or not hzfont.getBitmap or not hzfont.init(nil, hzfont.HZFONT_CACHE_256 or 256) then
            return false
        end
        initialized = true
        log.info("reader.font", "MiSans Demibold", "on demand")
    end
    return true
end

local function read_bitmap(code, size)
    if not misans.init() then return nil, "Unable to load built-in MiSans Demibold" end
    return hzfont.getBitmap(utf8.char(code), size)
end

-- Return the same aligned glyph cell as glyph(), with one coverage byte per pixel.
function misans.coverage(code, size, resample)
    local width = code < 128 and size // 2 or size
    if code == 32 or code == 0x3000 then return string.rep("\0", size * width), width end
    local gray, reason = read_bitmap(code, size)
    if not gray then return nil, width, reason end
    local columns, y = placement(gray, code, size, width)
    local pixels = gray:toStr()
    if resample then
        local larger, large_reason = read_bitmap(code, size * 2)
        if not larger then return nil, width, large_reason end
        pixels = resample(pixels, gray.width, gray.height, larger)
    end
    local samples = {}
    for row = 0, size - 1 do
        local source_y = coordinate(row, y, gray.height, size)
        local row_offset = source_y * gray.width + 1
        for col = 0, width - 1 do
            local source_x = columns[col]
            local alpha = 0
            if source_y >= 0 and source_y < gray.height and source_x >= 0 and source_x < gray.width then
                alpha = pixels:byte(row_offset + source_x)
            end
            samples[#samples + 1] = string.char(alpha)
        end
    end
    return table.concat(samples), width
end

function misans.render(code, size)
    local width = code < 128 and size // 2 or size
    if code == 32 or code == 0x3000 then return blank(size, width), width end
    local gray, reason = read_bitmap(code, size)
    if not gray then return nil, width, reason end
    return monochrome(gray, code, size, width), width
end

function misans.glyph(code, size)
    local cache = caches[size]
    if not cache then
        cache = { glyphs = {}, order = {}, index = 1 }
        caches[size] = cache
    end
    local entry = cache.glyphs[code]
    if entry then return entry.bytes, entry.width end

    local bits, width, reason = misans.render(code, size)
    if bits then
        entry = { bytes = bits, width = width }
    else
        entry = { bytes = blank(size, size), width = size }
        if reason ~= "glyph not found" then return entry.bytes, entry.width end
    end
    local previous = cache.order[cache.index]
    if previous then cache.glyphs[previous] = nil end
    cache.glyphs[code], cache.order[cache.index] = entry, code
    cache.index = cache.index % cache_limit + 1
    return entry.bytes, entry.width
end

return misans
