local font = {}
local glyphs_per_block = 512
local glyph_cache_size = 512
local blanks, scale_plans = {}, {}
local hzfont_source
local max_block_bytes = glyphs_per_block * 32 + 64
local panel_even, panel_odd, spread = {}, {}, {}
for byte = 0, 255 do
    local even, odd, expanded = 0, 0, 0
    for x = 0, 3 do
        even = (even << 1) | ((byte >> (7 - x * 2)) & 1)
        odd = (odd << 1) | ((byte >> (6 - x * 2)) & 1)
    end
    for x = 0, 7 do expanded = (expanded << 2) | (((byte >> (7 - x)) & 1) << 1) end
    panel_even[byte], panel_odd[byte], spread[byte] = even, odd, expanded
end

local function glyph_rows(panel, width)
    local groups = width // 4
    local format = ">I" .. (width // 8) .. "I" .. (width // 8)
    local rows = {}
    for start = 1, #panel, groups do
        local even, odd = 0, 0
        for i = start, start + groups - 1 do
            local byte = panel:byte(i)
            even = (even << 4) | panel_even[byte]
            odd = (odd << 4) | panel_odd[byte]
        end
        rows[#rows + 1] = string.pack(format, even, odd)
    end
    return table.concat(rows)
end

local function lookup(index, count, code)
    local first, last = 0, count - 1
    while first <= last do
        local middle = (first + last) // 2
        local value = string.unpack(">I2", index, middle * 2 + 1)
        if value == code then
            return middle
        elseif value < code then
            first = middle + 1
        else
            last = middle - 1
        end
    end
end

local function read_block(source, offset, length, expected)
    local file = source.file
    if not file:seek("set", offset) then return end
    local packed = file:read(length)
    if not packed or #packed ~= length then return end
    local ok, raw = pcall(miniz.uncompress, packed)
    if ok and type(raw) == "string" and #raw == expected then return raw end
end

local function custom_font(file, bytes, expected_format)
    assert(type(bytes) == "number" and bytes >= 8)
    local header = assert(file:read(6))
    local format, count = string.unpack(">c4I2", header)
    assert((format == "RP16" or format == "RPZ2") and (not expected_format or format == expected_format) and count > 0)
    local index = assert(file:read(count * 2))
    assert(#index == count * 2)
    local previous = -1
    for offset = 1, #index, 2 do
        local code = string.unpack(">I2", index, offset)
        assert(code > previous and (code < 0xD800 or code > 0xDFFF))
        previous = code
    end
    local source = { file = file, index = index, count = count, data_start = 6 + #index,
        cache = {}, cached_keys = {}, glyph_slot = 1 }
    if format == "RP16" then
        assert(bytes == source.data_start + count * 32)
        return source
    end

    local blocks, offset = {}, source.data_start
    for first = 0, count - 1, glyphs_per_block do
        assert(offset + 2 <= bytes and file:seek("set", offset))
        local length = string.unpack(">I2", assert(file:read(2)))
        local expected = math.min(glyphs_per_block, count - first) * 32
        offset = offset + 2
        assert(length > 0 and length <= max_block_bytes and offset + length <= bytes)
        blocks[#blocks + 1] = { offset = offset, length = length, expected = expected }
        offset = offset + length
    end
    assert(offset == bytes)
    source.blocks = blocks
    return source
end

function font.open(path, format)
    local file = io.open(path, "rb")
    if not file then return nil, "字库文件无法读取" end
    local ok, source = pcall(custom_font, file, io.fileSize(path), format)
    if ok then return source end
    file:close()
    return nil, "字库格式错误"
end

function font.close(source)
    if source and source.file then source.file:close() end
end

function font.unpack(source, path, cooperate, on_progress)
    local file = io.open(path, "wb")
    if not file then return false, "无法写入点阵字库" end
    local ok = pcall(function()
        assert(file:write(string.pack(">c4I2", "RP16", source.count) .. source.index))
        for index, block in ipairs(source.blocks) do
            local raw = assert(read_block(source, block.offset, block.length, block.expected))
            assert(file:write(raw))
            if on_progress then on_progress(index, #source.blocks) end
            cooperate()
        end
    end)
    local closed = file:close()
    return ok and closed ~= nil, "字库解压失败"
end

local function read_custom(source, code, source_width)
    local index = lookup(source.index, source.count, code)
    if not index or not source.file:seek("set", source.data_start + index * 32) then return end
    local bits = source.file:read(source_width * 2)
    return bits and #bits == source_width * 2 and bits or nil
end

function font.hzfont()
    if hzfont_source == nil then
        local ok, render = pcall(function()
            local mi = require "reader_misans"
            return mi.init() and mi.render
        end)
        hzfont_source = ok and render and { render = render, cache = {}, cached_keys = {}, glyph_slot = 1 } or false
        log.info("reader.font", "hzfont builtin", hzfont_source and "available" or "unavailable")
    end
    return hzfont_source or nil
end

local function axis(source, target)
    local points, centers, gaps = {}, {}, {}
    for i = 1, source do points[i] = (2 * i - 1) * target // (2 * source) end
    for i = 1, source - 1 do
        centers[i] = (points[i] + points[i + 1]) // 2
        gaps[i] = points[i + 1] - points[i] > 1
    end
    return points, centers, gaps
end

local function byte_map(pixels, shift)
    local values = {[0] = 0}
    for byte = 1, 255 do
        local bit = byte & -byte
        values[byte] = values[byte - bit] | (pixels[bit << shift] or 0)
    end
    return values
end

local function scale_plan(source_width, width, size)
    local key = size * 32 + width
    if scale_plans[key] then return scale_plans[key] end
    local columns, middle_x, gap_x = axis(source_width, width)
    local rows, middle_y, gap_y = axis(16, size)
    local stride = (width + 7) // 8
    local target, between, gaps = {}, {}, 0
    for x = 1, source_width do
        local bit = 1 << (source_width - x)
        target[bit] = 1 << (stride * 8 - 1 - columns[x])
        if middle_x[x] then between[bit] = 1 << (stride * 8 - 1 - middle_x[x]) end
        if gap_x[x] then gaps = gaps | bit end
    end
    local groups = (width + 3) // 4
    local plan = {
        rows = rows, middle_y = middle_y, gap_y = gap_y, gaps = gaps,
        dots_low = byte_map(target, 0), dots_high = byte_map(target, 8),
        mid_low = byte_map(between, 0), mid_high = byte_map(between, 8),
        input_format = ">I" .. (source_width // 8), output_format = ">I" .. stride,
        panel_format = ">I" .. groups, panel_shift = (6 - groups) * 8, pad_shift = (3 - stride) * 8,
    }
    scale_plans[key] = plan
    return plan
end

-- Move native dot centers onto the larger grid and fill only gaps between
-- connected dots. An unbroken horizontal or vertical stroke stays one pixel wide.
local function expanded_row(row, shift)
    local bits = row << shift
    return (spread[(bits >> 16) & 0xFF] << 32) | (spread[(bits >> 8) & 0xFF] << 16) | spread[bits & 0xFF]
end

local function to_native_rows(bits, width)
    local stride, groups = (width + 7) // 8, (width + 3) // 4
    local read = ">I" .. stride .. "I" .. stride
    local write = ">I" .. groups
    local pad, shift = (3 - stride) * 8, (6 - groups) * 8
    local pairs = {}
    for at = 1, #bits, stride * 2 do
        local even, odd = string.unpack(read, bits, at)
        even, odd = expanded_row(even, pad), expanded_row(odd, pad)
        pairs[#pairs + 1] = string.pack(write, (even | (odd >> 1)) >> shift)
    end
    return table.concat(pairs)
end

local function scale_glyph(native, source_width, width, size, panel)
    local plan = scale_plan(source_width, width, size)
    local dots_low, dots_high, mid_low, mid_high = plan.dots_low, plan.dots_high, plan.mid_low, plan.mid_high
    local gaps = plan.gaps
    local result = {}
    for y = 0, size - 1 do result[y] = 0 end
    local row, cursor = string.unpack(plan.input_format, native)
    for y = 1, 16 do
        local lower = 0
        if y < 16 then lower, cursor = string.unpack(plan.input_format, native, cursor) end
        local target_y = plan.rows[y]
        local horizontal = row & (row << 1) & gaps
        result[target_y] = result[target_y] | dots_low[row & 0xFF] | dots_high[row >> 8]
            | mid_low[horizontal & 0xFF] | mid_high[horizontal >> 8]
        if lower ~= 0 then
            local diagonal = (row & ~((row << 1) | lower) & (lower << 1))
                | ((row << 1) & ~(row | (lower << 1)) & lower)
            local middle_y = plan.middle_y[y]
            if plan.gap_y[y] then
                local vertical = row & lower
                result[middle_y] = result[middle_y] | dots_low[vertical & 0xFF] | dots_high[vertical >> 8]
            else
                diagonal = diagonal & gaps
            end
            result[middle_y] = result[middle_y] | mid_low[diagonal & 0xFF] | mid_high[diagonal >> 8]
        end
        row = lower
    end
    local packed = {}
    if panel then
        for y = 0, size - 1, 2 do
            local even = expanded_row(result[y], plan.pad_shift)
            local odd = expanded_row(result[y + 1], plan.pad_shift)
            packed[#packed + 1] = string.pack(plan.panel_format, (even | (odd >> 1)) >> plan.panel_shift)
        end
    else
        for y = 0, size - 1 do packed[y + 1] = string.pack(plan.output_format, result[y]) end
    end
    return table.concat(packed)
end

local function missing_glyph(code, size, native, width, source)
    if source and not source.render then
        local fallback = font.hzfont()
        if fallback then return font.glyph(code, size, native, fallback) end
    end
    local length = native and size // 2 * ((width + 3) // 4) or size * ((width + 7) // 8)
    if not blanks[length] then blanks[length] = string.rep("\0", length) end
    return blanks[length], width
end

function font.glyph(code, size, native, source)
    local width = code < 128 and size // 2 or size
    source = source or font.hzfont()
    if not source then return missing_glyph(code, size, native, width) end
    local key = (size << 22) | (native and (1 << 21) or 0) | code
    if source.cache[key] then return source.cache[key], width end
    local bits
    if source.render then
        bits = source.render(code, size)
        if bits and native then bits = to_native_rows(bits, width) end
    else
        local source_width = code < 128 and 8 or 16
        bits = read_custom(source, code, source_width)
        if bits then
            if not native or size > 16 then bits = glyph_rows(bits, source_width) end
            if size > 16 then bits = scale_glyph(bits, source_width, width, size, native) end
        end
    end
    if not bits then bits = missing_glyph(code, size, native, width, source) end
    local slot = source.glyph_slot
    local previous = source.cached_keys[slot]
    if previous then source.cache[previous] = nil end
    source.cached_keys[slot], source.cache[key] = key, bits
    source.glyph_slot = slot % glyph_cache_size + 1
    return bits, width
end

return font
