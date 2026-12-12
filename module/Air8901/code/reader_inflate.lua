-- Raw DEFLATE reader for ZIP entries. The output callback writes small chunks
-- and can yield so slow Flash writes do not block the reader's touch loop.
local inflate = {}
local code_order = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }
local length_bases = { 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 }
local distance_bases = { 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577 }

local function huffman(lengths, count)
    local counts, next_code, tree, max = {}, {}, {}, 0
    for i = 1, count do
        local length = lengths[i] or 0
        if length > 0 then
            counts[length] = (counts[length] or 0) + 1
            max = math.max(max, length)
        end
    end
    local code = 0
    for length = 1, max do
        code = (code + (counts[length - 1] or 0)) << 1
        assert(code + (counts[length] or 0) <= 1 << length, "Invalid Huffman tree")
        next_code[length] = code
    end
    for i = 1, count do
        local length = lengths[i] or 0
        if length > 0 then
            local key = (1 << length) + next_code[length]
            tree[key] = i - 1
            next_code[length] = next_code[length] + 1
        end
    end
    return { codes = tree, max = max }
end

local fixed_literals, fixed_distances
local function fixed_trees()
    if not fixed_literals then
        local literals, distances = {}, {}
        for code = 0, 287 do
            literals[code + 1] = code < 144 and 8 or code < 256 and 9 or code < 280 and 7 or 8
        end
        for index = 1, 32 do distances[index] = 5 end
        fixed_literals, fixed_distances = huffman(literals, 288), huffman(distances, 32)
    end
    return fixed_literals, fixed_distances
end

local function symbol(tree, bits)
    local key = 1
    for _ = 1, tree.max do
        key = (key << 1) | bits(1)
        local result = tree.codes[key]
        if result then return result end
    end
    error("Invalid Huffman symbol")
end

local function dynamic_trees(bits)
    local literal_count, distance_count, code_count = bits(5) + 257, bits(5) + 1, bits(4) + 4
    assert(literal_count <= 286, "Invalid literal count")
    local lengths, all = {}, {}
    for index = 1, code_count do lengths[code_order[index] + 1] = bits(3) end
    local codes = huffman(lengths, 19)
    local total = literal_count + distance_count
    while #all < total do
        local value = symbol(codes, bits)
        if value <= 15 then
            all[#all + 1] = value
        else
            local n, repeated
            if value == 16 then
                repeated = assert(all[#all], "Missing repeated Huffman length")
                n = bits(2) + 3
            elseif value == 17 then
                n, repeated = bits(3) + 3, 0
            else
                n, repeated = bits(7) + 11, 0
            end
            assert(n <= total - #all, "Huffman lengths overflow")
            for _ = 1, n do all[#all + 1] = repeated end
        end
    end
    assert(all[257] and all[257] > 0, "Missing end-of-block code")
    local distances = {}
    for index = 1, distance_count do distances[index] = all[literal_count + index] end
    return huffman(all, literal_count), huffman(distances, distance_count)
end

function inflate.expand(read, write, expected)
    local input, cursor = "", 1
    local buffer, buffered = 0, 0
    local history, chunk, total = {}, {}, 0
    local function bits(count)
        while buffered < count do
            if cursor > #input then
                input, cursor = read(), 1
                assert(input and #input > 0, "Truncated DEFLATE entry")
            end
            buffer = buffer | input:byte(cursor) << buffered
            cursor, buffered = cursor + 1, buffered + 8
        end
        local result = buffer & ((1 << count) - 1)
        buffer, buffered = buffer >> count, buffered - count
        return result
    end
    local function emit(byte)
        assert(total < expected, "DEFLATE output exceeds declared size")
        history[(total & 0x7fff) + 1] = byte
        total = total + 1
        chunk[#chunk + 1] = string.char(byte)
        if #chunk == 1024 then
            write(table.concat(chunk))
            chunk = {}
        end
    end
    local final
    repeat
        final = bits(1)
        local kind = bits(2)
        if kind == 0 then
            buffer, buffered = 0, 0
            local length, complement = bits(16), bits(16)
            assert((length ~ complement) == 0xffff, "Invalid DEFLATE stored block")
            for _ = 1, length do emit(bits(8)) end
        else
            assert(kind == 1 or kind == 2, "Invalid DEFLATE block type")
            local literals, distances
            if kind == 1 then literals, distances = fixed_trees()
            else literals, distances = dynamic_trees(bits) end
            while true do
                local code = symbol(literals, bits)
                if code == 256 then break end
                if code < 256 then
                    emit(code)
                else
                    assert(code <= 285, "Invalid DEFLATE length")
                    local length_bits = code < 265 and 0 or code == 285 and 0 or 1 + (code - 265) // 4
                    local length = length_bases[code - 256] + bits(length_bits)
                    local distance_code = symbol(distances, bits)
                    assert(distance_code <= 29, "Invalid DEFLATE distance code")
                    local distance_bits = math.max(0, distance_code // 2 - 1)
                    local distance = distance_bases[distance_code + 1] + bits(distance_bits)
                    assert(distance <= total, "Invalid DEFLATE backward reference")
                    for _ = 1, length do emit(history[((total - distance) & 0x7fff) + 1]) end
                end
            end
        end
    until final == 1
    assert(total == expected and cursor > #input, "Incorrect DEFLATE entry size")
    if #chunk > 0 then write(table.concat(chunk)) end
end

return inflate
