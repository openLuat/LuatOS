local storage = require "reader_storage"
local zip = require "reader_zip"
local library = { books = require "reader_books" }
local columns = { 13, 14, 16, 18, 20, 23 }
local index_limit = 512 * 1024
local installed_sources = {}

local function file_name(name)
    return type(name) == "string" and #name > 0 and #name <= 63 and utf8.len(name)
        and name ~= "." and name ~= ".." and not name:find("[/\\:%c]")
end

local function read_json(path, limit)
    local bytes = io.fileSize(path)
    if not bytes or bytes < 2 or bytes > limit then return end
    local data = io.readFile(path)
    if not data or #data ~= bytes then return end
    local ok, result = pcall(json.decode, data)
    if ok and type(result) == "table" then return result end
end

function library.title_exists(title)
    for _, book in ipairs(library.books) do
        if not book.hidden and book.title == title then return true end
    end
    return false
end

function library.installed(source)
    return source ~= nil and installed_sources[source] ~= nil
end

local function book_from_metadata(directory, meta)
    if type(meta.title) ~= "string" or not utf8.len(meta.title) or not file_name(meta.text) or not file_name(meta.index)
        or type(meta.hash) ~= "string" or type(meta.source) ~= "string" then return end
    local count, bytes = math.tointeger(meta.count), math.tointeger(meta.bytes)
    if not count or count < 1 or not bytes or bytes <= 0 then return end
    local body, index = directory .. meta.text, directory .. meta.index
    if io.fileSize(body) ~= bytes or not io.exists(index) then return end
    local cover = file_name(meta.cover) and directory .. meta.cover or nil
    -- Older installs cached a separately downloaded cover without setting meta.cover.
    if meta.cover == nil and (io.fileSize(directory .. ".platform.pbm") or 0) > 0 then cover = directory .. ".platform.pbm" end
    return {
        title = meta.title, path = body, directory = directory, index_path = index, chapter_count = count,
        text_bytes = bytes, text_hash = meta.hash, local_book = true, source = meta.source,
        ready = (io.fileSize(directory .. ".index-ready") or 0) > 0,
        cover_path = cover,
        archive_name = file_name(meta.archive) and meta.archive or nil,
    }
end

local function register(book)
    if installed_sources[book.source] then return installed_sources[book.source] end
    installed_sources[book.source] = book
    library.books[#library.books + 1] = book
    return book
end

local function list_entries(directory)
    local all = {}
    if not io.dexist(directory) then return all end
    local offset = 0
    while true do
        local ok, entries = io.lsdir(directory, 50, offset)
        if not ok or type(entries) ~= "table" then return nil end
        for _, entry in ipairs(entries) do all[#all + 1] = entry end
        if #entries < 50 then return all end
        offset = offset + #entries
    end
end

local function clear_deleted_book(folder, archive_name)
    local prefix, hash = folder:match("^(.-)/books/b(%x+)/$")
    if not hash or #hash ~= 32 or (prefix ~= "" and prefix ~= "/little_flash") then return false end
    local downloads = prefix .. "/downloads/"
    local function matches(name)
        return file_name(name) and name:lower():match("%.zip$") and crypto.md5(downloads .. name) == hash
    end
    -- Earlier imports recorded the ZIP path only as part of the book directory's hash.
    if not matches(archive_name) then
        archive_name = nil
        local entries = list_entries(downloads)
        if not entries then return false end
        for _, entry in ipairs(entries) do
            if entry.type == 0 and matches(entry.name) then archive_name = entry.name; break end
        end
    end
    local entries = list_entries(folder)
    if not entries then return false end
    for _, entry in ipairs(entries) do
        if entry.type ~= 0 or not file_name(entry.name) then return false end
        if entry.name ~= ".deleting" and not os.remove(folder .. entry.name) then return false end
    end
    if archive_name and io.exists(downloads .. archive_name) and not os.remove(downloads .. archive_name) then return false end
    if not os.remove(folder .. ".deleting") then return false end
    io.rmdir(folder)
    return true
end

function library.remove(book)
    if not book.local_book then
        book.hidden = true
        return true
    end
    local index
    for id, entry in ipairs(library.books) do
        if entry == book then index = id; break end
    end
    if not index or not os.rename(book.directory .. ".book", book.directory .. ".deleting") then return nil end
    installed_sources[book.source] = nil
    table.remove(library.books, index)
    local ok, cleaned = pcall(clear_deleted_book, book.directory, book.archive_name)
    if not ok or not cleaned then
        log.warn("reader.library", "book cleanup pending", book.directory)
        return true, "已移除，文件待清理"
    end
    return true
end

local function load_book_volume(prefix)
    local directory = prefix .. "/books/"
    local folders = {}
    for _, entry in ipairs(list_entries(directory) or {}) do
        if entry.type == 1 and type(entry.name) == "string" and entry.name:match("^b%x+$") and #entry.name == 33 then
            folders[#folders + 1] = directory .. entry.name .. "/"
        end
    end
    table.sort(folders)
    for _, folder in ipairs(folders) do
        if storage.file_exists(folder .. ".deleting") then
            local meta = read_json(folder .. ".deleting", 2048)
            local ok, cleaned = pcall(clear_deleted_book, folder, meta and meta.archive)
            if not ok or not cleaned then log.warn("reader.library", "book cleanup pending", folder) end
        else
            local meta = read_json(folder .. ".book", 2048)
            local book = meta and book_from_metadata(folder, meta)
            if book then register(book) end
        end
    end
end

function library.load()
    local root = storage.download_root()
    if root ~= "/" then load_book_volume(root) end
    load_book_volume("")
end

local function write_marker(path, contents)
    local temp = path .. ".part"
    if io.writeFile(temp, contents) and os.rename(temp, path) then return true end
    os.remove(temp)
end

-- The BIN in the book ZIP contains 30 x 40 gray pixels (left pixel in the high nibble).
-- Scale and dither them once to the bookshelf's existing 44 x 58 binary PBM format.
local thresholds = {0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5}
local function cover_pbm(raw)
    local bytes = {"P4\n44 58\n"}
    for y = 0, 57 do
        local row = (y * 40 // 58) * 15
        local byte = 0
        for x = 0, 43 do
            local sx = x * 30 // 44
            local pair = raw:byte(row + sx // 2 + 1)
            local gray = sx % 2 == 0 and pair >> 4 or pair & 15
            local threshold = thresholds[(y % 4) * 4 + x % 4 + 1]
            if gray * 16 < threshold * 15 + 8 then byte = byte | (0x80 >> (x % 8)) end
            if x % 8 == 7 or x == 43 then
                bytes[#bytes + 1] = string.char(byte)
                byte = 0
            end
        end
    end
    return table.concat(bytes)
end

local function import_cover(directory, text_file, parts)
    local stem = text_file:sub(1, -5)
    for _, part in ipairs(parts) do
        if part.name:sub(1, -5) == stem and part.name:sub(-4):lower() == ".bin" and part.size == 600 then
            local raw = io.readFile(directory .. part.name)
            if raw and #raw == 600 and write_marker(directory .. ".cover.pbm", cover_pbm(raw)) then
                return ".cover.pbm"
            end
        end
    end
    return false
end

function library.import(archive, title, source, cooperate)
    if installed_sources[source] then return installed_sources[source] end
    local root = archive:match("^(/little_flash)/downloads/[^/]+$")
    if not root and not archive:match("^/downloads/[^/]+$") then return nil, "压缩包路径无效" end
    local names, expanded, parts = zip.inspect(archive, cooperate)
    if not names then return nil, "压缩包格式无效" end
    local index
    for _, name in ipairs(names) do
        if name:lower():match("%.index%.json$") then
            if index then return nil, "压缩包含多个索引" end
            index = name
        end
    end
    if not index then return nil, "找不到小说索引" end
    local ok, total, used, block = io.fsstat(root or "/")
    if not ok or expanded > (total - used - #names - 2) * block then return nil, "解压空间不足" end
    local books_dir = (root or "") .. "/books/"
    local directory = books_dir .. "b" .. crypto.md5(archive) .. "/"
    if storage.file_exists(directory .. ".book") or storage.file_exists(directory .. ".deleting") then return nil, "小说目录已被占用" end
    io.mkdir(books_dir)
    io.mkdir(directory)

    local imported, book = pcall(function()
        local extracted, reason = zip.extract(archive, directory, parts, cooperate)
        assert(extracted, reason or "解压失败")
        local data = assert(read_json(directory .. index, index_limit), "小说索引无法读取")
        assert(data.schema_version == 1 and file_name(data.text_file) and data.text_file:lower():match("%.txt$")
            and type(data.chapters) == "table" and #data.chapters > 0 and type(data.text_sha256) == "string"
            and #data.text_sha256 == 64 and data.text_sha256:match("^%x+$"), "小说索引格式错误")
        local cover = import_cover(directory, data.text_file, parts)
        local meta = { title = title, text = data.text_file, index = index, cover = cover, count = #data.chapters,
            bytes = data.text_bytes, hash = data.text_sha256:lower(), source = source, archive = archive:match("([^/]+)$") }
        local entry = assert(book_from_metadata(directory, meta), "正文和索引不匹配")
        assert(write_marker(directory .. ".book", json.encode(meta)), "书架保存失败")
        return entry
    end)
    if not imported then
        for _, name in ipairs(names) do os.remove(directory .. name) end
        os.remove(directory .. ".cover.pbm")
        io.rmdir(directory)
        log.warn("reader.library", "import failed", book)
        return nil, "导入失败"
    end
    return register(book)
end

local function check_rows(packed, count, chapter_bytes)
    local raw = miniz.uncompress(packed)
    if type(raw) ~= "string" or #raw ~= count * 6 or raw:sub(1, 6) ~= "\0\0\0\0\0\0" then return false end
    local offset, finish = 0, 0
    for at = 7, #raw, 6 do
        local step, _, size = string.unpack(">I4I1I1", raw, at)
        offset = offset + step
        if offset < finish or size >> 1 == 0 then return false end
        finish = offset + (size >> 1)
        if finish > chapter_bytes then return false end
    end
    return true
end

function library.prepare(book, yield_between_chapters, cache_only)
    if book.chapters then return true end
    local index = read_json(book.index_path, index_limit)
    if not index or index.schema_version ~= 1 or type(index.chapters) ~= "table"
        or #index.chapters ~= book.chapter_count then return nil, "索引无法读取" end
    local ready_file = book.directory .. ".index-ready"
    local stamp = book.text_hash .. ":" .. io.fileSize(book.index_path)
    local ready = book.ready and io.readFile(ready_file) == stamp and io.fileSize(book.path) == book.text_bytes
    if cache_only and not ready then return nil end
    if not ready then
        local digest = crypto.md_file("SHA256", book.path)
        if not digest or digest:lower() ~= book.text_hash then return nil, "正文校验失败" end
    end
    local previous_end = 0
    for _, chapter in ipairs(index.chapters) do
        if type(chapter) ~= "table" or type(chapter.title) ~= "string" or not utf8.len(chapter.title)
            or type(chapter.heading) ~= "string" or not utf8.len(chapter.heading) or type(chapter.line_counts) ~= "table"
            or type(chapter.line_index) ~= "table" then return nil, "章节索引无效" end
        local offset, length = math.tointeger(chapter.offset), math.tointeger(chapter.length)
        if not offset or not length or offset < previous_end or length <= 0 or length > book.text_bytes - offset then
            return nil, "章节位置无效"
        end
        chapter.offset, chapter.length = offset, length
        previous_end = offset + length
        for _, col in ipairs(columns) do
            local count = math.tointeger(chapter.line_counts[tostring(col)])
            local encoded = chapter.line_index[tostring(col)]
            if not count or count < 2 or count > length + 1 or type(encoded) ~= "string" then return nil, "分页索引无效" end
            chapter.line_counts[col] = count
            if not ready then
                local packed = crypto.base64_decode(encoded)
                if type(packed) ~= "string" or #packed == 0 or #packed > 32768
                    or not check_rows(packed, count, length) then return nil, "分页索引校验失败" end
            end
        end
        if not ready and yield_between_chapters then yield_between_chapters() end
    end
    if not ready then
        if storage.file_exists(ready_file) then os.remove(ready_file) end
        book.ready = write_marker(ready_file, stamp) == true
    end
    book.chapters = index.chapters
    return true
end

function library.line_index(book, chapter, width)
    if book.local_book then return crypto.base64_decode(chapter.line_index[tostring(width)]) end
    return chapter.line_index[width]
end

return library
