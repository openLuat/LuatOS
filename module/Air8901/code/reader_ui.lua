local lcd = require "st7305"
local reader_bitmap = require "reader_bitmap"
local library = require "reader_library"
local books = library.books
local service = require "reader_service"
local fonts = require "reader_fonts"
local network = require "reader_network"
local keys = require "reader_keys"

local ui = {}
local W, H = lcd.w, lcd.h
local rotation
local nav_top, nav_hit_top, footer_y
local font_sizes = { 16, 18, 20 }
local line_gaps = { 6, 8, 10 }
local nav_labels = { "书架", "找书", "字体", "我的" }
local nav_pages = { "shelf", "catalog", "fonts", "account" }
local menu_top = { chapters = 80 }
local shelf_rows, chapter_rows
local file_list_top, file_row_height = 74, 45
local file_page_top, file_page_size
local chapter_list_top, chapter_row_height, chapter_cache_size = 108, 48, 24
local cover_width, cover_height = 44, 58
local cover_header = "P4\n44 58\n"
local cover_size = #cover_header + ((cover_width + 7) // 8) * cover_height
local back_width, back_height = 80, 68
local reader_body_top, previous_top = 40, 70
local reader_touch_bottom, page_flip_width
local track_left, track_right = 90, W - 91
local font_preview_directions = { 1, -1 }
local page_prefetch_depth = 2
local screensavers = { "river", "reading", "moon", "alley" }
local screensaver_idle_ms = 5 * 60 * 1000
local state, store, hits, page, book_id, layout, page_index, menu, draw
local saver_frame
local idle_resume, last_activity
local menu_cache, flushed_frame, flushed_menu_top
local tab_frames = {}
local access, load_guest_access, load_guest_files
local guest_files, guest_downloading
local download_row
local font_view, active_font, load_font_files
local shelf = {}
local shelf_start, chapter_start
local clock_text, signal_bars, status_tick
local battery_percent
local reader_frames, prefetch_buffer, prefetch_job = {}, nil, nil
local page_turn_direction = 1
local reader_job, shown_frame, shown_index, save_pending_page
local settings_changed_at, settings_job
local font_previews, font_preview_job = {}, nil
local update_prompt, pending_update, update_painted_at
local shutdown_prompt

local function configure_rotation(turn)
    rotation = turn
    lcd.set_rotation(turn)
    W, H = lcd.w, lcd.h
    nav_top, footer_y = H - 40, H - 24
    nav_hit_top = nav_top - (W > H and 24 or 6)
    menu_top.shortcuts, menu_top.settings = H - 80, H - 128
    shelf_rows, chapter_rows = (nav_top - 76) // 71, (H - chapter_list_top) // chapter_row_height
    file_page_top = nav_hit_top - 40
    file_page_size = (file_page_top - file_list_top) // file_row_height
    reader_touch_bottom, page_flip_width = footer_y, W * 28 // 100
    track_right = W - 91
end

local function width(text, size)
    local pixels = 0
    for _, code in utf8.codes(text) do
        pixels = pixels + (code < 128 and size // 2 or size)
    end
    return pixels
end

local function text_at(text, x, y, size, black, right, source)
    if source == nil then source = active_font end
    right = math.min(right or W, W)
    local native = x >= 0 and y >= 0 and y + size <= H
    local items, position = {}, x
    for _, code in utf8.codes(text) do
        local advance = code < 128 and size // 2 or size
        if position + advance > right then break end
        local data = reader_bitmap.glyph(code, size, native, source)
        items[#items + 1] = { data = data, width = advance }
        position = position + advance
    end
    if native then return lcd.native_bitmap_line(items, x, y, black ~= false, size) end
    if lcd.bitmap_line(items, x, y, size, black ~= false) then return end
    for _, item in ipairs(items) do
        lcd.bitmap(item.data, x, y, item.width, size, black ~= false)
        x = x + item.width
    end
end

local function text_center(text, x, y, w, h, size, black, source)
    text_at(text, x + math.max(0, (w - width(text, size)) // 2), y + (h - size) // 2, size, black, x + w, source)
end

local function show_renamed_title(text, pixels, size)
    if width(text, size) <= pixels then return text end
    local stem, suffix = text:match("^(.-)(%(%d+%)[^()]*)$")
    if not suffix then return text end
    local limit, used = pixels - width("..." .. suffix, size), 0
    local last = 0
    for at, code in utf8.codes(stem) do
        used = used + (code < 128 and size // 2 or size)
        if used > limit then break end
        last = (utf8.offset(stem, 2, at) or #stem + 1) - 1
    end
    return stem:sub(1, last) .. "..." .. suffix
end

local function content_box()
    local w = math.min(W - 24, 328)
    return (W - w) // 2, w
end

local function target(x, y, w, h, action)
    if action then hits[#hits + 1] = { x = x, y = y, w = w, h = h, action = action } end
end

local function hit_at(x, y)
    for _, area in ipairs(hits) do
        if x >= area.x and x < area.x + area.w and y >= area.y and y < area.y + area.h then return area end
    end
end

local function button(label, x, y, w, h, action, selected)
    if selected then lcd.fill(x, y, w, h, true) else lcd.rect(x, y, w, h, true) end
    text_center(label, x, y, w, h, 16, not selected)
    if action then target(x, y, w, h, action) end
end

local function save()
    if store then store(state) end
end

local function close_font_preview()
    local preview = font_view.preview
    if preview then reader_bitmap.close(preview.source) end
    font_view.preview = nil
end

function ui.close_fonts_for_shutdown()
    close_font_preview()
    reader_bitmap.close(active_font)
    active_font = nil
end

local function navigate(destination)
    local previous = page
    page, menu = destination, nil
    if previous == "upload" and destination ~= "upload" then access = nil end
    if destination ~= "catalog" then guest_files, download_row = nil, nil end
    if previous == "fonts" and destination ~= "fonts" then
        close_font_preview()
        font_view.platform, font_view.progress_row = nil, nil
    end
    if destination ~= "reader" then
        settings_changed_at, settings_job = nil, nil
        font_previews, font_preview_job = {}, nil
        reader_job, shown_frame, shown_index, save_pending_page = nil, nil, nil, nil
        prefetch_job = nil
        if previous == "reader" and rotation ~= state.rotation then
            configure_rotation(state.rotation)
            layout, reader_frames, menu_cache, flushed_frame = nil, {}, {}, nil
        end
    end
    if destination == "shelf" then shelf_start = 1 end
    if destination ~= "shelf" then shelf.drawn_frame, shelf.sheet_top = nil, nil end
    network.set_page(destination)
    if previous == destination then return end
    if destination == "catalog" then load_guest_files(1) end
    if destination == "fonts" then load_font_files(1) end
    if destination == "upload" then load_guest_access() end
end

local function top_bar()
    lcd.icon_signal(12, 10, signal_bars, true)
    text_at(clock_text, 40, 10, 16)
    local battery_text = battery_percent and battery_percent .. "%" or "--%"
    local battery_x = W - 12 - width(battery_text, 16)
    lcd.icon_battery(W - 12 - width("100%", 16) - 29, 12, battery_percent, true)
    text_at(battery_text, battery_x, 10, 16)
    lcd.hline(0, 31, W, true)
end

local function account_detail()
    return page == "upload" or page == "saver_settings"
end

local function navigation()
    for i, label in ipairs(nav_labels) do
        local destination = nav_pages[i]
        local left, right = (i - 1) * W // #nav_pages, i * W // #nav_pages
        button(label, left, nav_top, right - left, 40, nil, page == destination or destination == "account" and account_detail())
    end
end

local function has_tab_bar()
    return page == "shelf" and not shelf.dialog or page == "catalog" or page == "fonts" or page == "account" or account_detail()
end

local function tab_at(x, y, extra)
    if not has_tab_bar() or x < 0 or x >= W or y < nav_hit_top - (extra or 0) or y >= H then return end
    for i, destination in ipairs(nav_pages) do
        if x < i * W // #nav_pages then return destination end
    end
end

local function on_shelf(id)
    local book = books[id]
    return book and not book.hidden
        and (id == 1 or book.preloaded == true or book.local_book or state.downloaded[tostring(id)] == true)
end

local function shelf_books()
    local available, by_path, pinned = {}, {}, {}
    for id, book in ipairs(books) do
        if on_shelf(id) then by_path[book.path] = id end
    end
    for _, path in ipairs(state.pinned_books) do
        local id = by_path[path]
        if id and not pinned[id] then
            available[#available + 1], pinned[id] = id, true
        end
    end
    local recent = state.recent
    if on_shelf(recent) and not pinned[recent] then
        available[#available + 1] = recent
    end
    for id in ipairs(books) do
        if id ~= recent and not pinned[id] and on_shelf(id) then available[#available + 1] = id end
    end
    return available, pinned
end

local function chapter_for_page(index, for_layout)
    for_layout = for_layout or layout
    local chapter_id = #for_layout.starts - 1
    while chapter_id > 1 and index < for_layout.starts[chapter_id] do chapter_id = chapter_id - 1 end
    return chapter_id
end

local function chapter_index(for_layout, chapter_id)
    if for_layout.reflow and for_layout.reflow.chapter == chapter_id then
        return for_layout.reflow.records
    end
    if for_layout.index_chapter ~= chapter_id then
        local chapter = books[for_layout.book].chapters[chapter_id]
        local packed = library.line_index(books[for_layout.book], chapter, for_layout.columns)
        local deltas = assert(miniz.uncompress(packed), "Invalid TXT line index")
        local count = chapter.line_counts[for_layout.columns]
        assert(#deltas == 6 * count, "Truncated TXT line index")
        local bytes, chars, records = 0, 0, {}
        for line = 1, count do
            local byte_step, char_step, size = string.unpack(">I4I1I1", deltas, (line - 1) * 6 + 1)
            bytes, chars = bytes + byte_step, chars + char_step
            records[line] = string.pack(">I4I4I1", bytes, chars, size)
        end
        for_layout.index_chapter, for_layout.index_bytes = chapter_id, table.concat(records)
    end
    return for_layout.index_bytes
end

local function line_record(records, line)
    -- Offset in the chapter, character offset for bookmarks, length and indent.
    return string.unpack(">I4I4I1", records, (line - 1) * 9 + 1)
end

local function bookmark_byte(records, line)
    -- The chapter heading is synthetic and can share byte zero with the first paragraph.
    if line == 1 then return -1 end
    return (line_record(records, line))
end

local function read_excerpt(book, chapter, offset, length)
    local file = io.open(book.path, "rb")
    if not file then return end
    local text
    if file:seek("set", chapter.offset + offset) then text = file:read(length) end
    file:close()
    if text and #text == length then return text end
end

local function first_line(for_layout, chapter_id, index)
    local anchor = for_layout.anchor
    if anchor and chapter_id == anchor.chapter and index >= anchor.page then
        return anchor.line + (index - anchor.page) * for_layout.rows
    end
    return (index - for_layout.starts[chapter_id]) * for_layout.rows + 1
end

local function page_for_line(for_layout, chapter_id, line)
    local anchor = for_layout.anchor
    if anchor and chapter_id == anchor.chapter and line >= anchor.line then
        return anchor.page + (line - anchor.line) // for_layout.rows
    end
    return for_layout.starts[chapter_id] + (line - 1) // for_layout.rows
end

local function page_at(index, for_layout)
    for_layout = for_layout or layout
    local chapter_id = chapter_for_page(index, for_layout)
    local book = books[for_layout.book]
    local chapter = book.chapters[chapter_id]
    local records = chapter_index(for_layout, chapter_id)
    local first = first_line(for_layout, chapter_id, index)
    local last = index + 1 < for_layout.starts[chapter_id + 1]
        and first_line(for_layout, chapter_id, index + 1) - 1 or #records // 9
    local _, bookmark = line_record(records, first)
    local entry = { chapter = chapter_id, offset = bookmark, lines = {} }
    if first == 1 then
        entry.lines[1] = { text = chapter.heading, indent = false }
        first = 2
    end
    if first > last then return entry end

    local start = line_record(records, first)
    local finish, _, last_length = line_record(records, last)
    local length = finish + (last_length >> 1) - start
    local text = read_excerpt(book, chapter, start, length)
    if not text then
        entry.lines[#entry.lines + 1] = { text = "正文读取失败", indent = false }
        return entry
    end
    for line = first, last do
        local offset, _, size = line_record(records, line)
        local position = offset - start
        local row = text:sub(position + 1, position + (size >> 1))
        entry.lines[#entry.lines + 1] = { text = utf8.len(row) and row or "正文编码错误", indent = size & 1 ~= 0 }
    end
    return entry
end

local function matches_settings(candidate)
    return candidate and candidate.book == book_id
        and candidate.font_setting == state.font and candidate.spacing_setting == state.spacing
end

local function create_layout(font_setting, spacing_setting, anchor_chapter, anchor_line, reflow)
    local size = font_sizes[font_setting]
    local row_height = size + line_gaps[spacing_setting]
    local rows = (H - 82) // row_height
    local columns = (W - 32) // size
    local next_layout = { book = book_id, rows = rows, columns = columns, row_height = row_height, size = size,
        font_setting = font_setting, spacing_setting = spacing_setting, starts = { 1 }, reflow = reflow }
    local book = books[book_id]
    anchor_line = math.tointeger(anchor_line)
    for chapter_id, chapter in ipairs(book.chapters) do
        local count = reflow and reflow.chapter == chapter_id and #reflow.records // 9 or chapter.line_counts[columns]
        local pages = (count + rows - 1) // rows
        if chapter_id == anchor_chapter and anchor_line
            and anchor_line >= 1 and anchor_line <= count and (anchor_line - 1) % rows ~= 0 then
            -- End the preceding page above the retained first line.
            local preceding = (anchor_line + rows - 2) // rows
            next_layout.anchor = { chapter = chapter_id, line = anchor_line, page = next_layout.starts[chapter_id] + preceding }
            pages = preceding + (count - anchor_line + rows) // rows
        end
        next_layout.starts[chapter_id + 1] = next_layout.starts[chapter_id] + pages
    end
    next_layout.total = next_layout.starts[#next_layout.starts] - 1
    return next_layout
end

local function page_from_position(for_layout)
    local position = state.positions[books[for_layout.book].path]
    if not position then return 1 end
    local chapter = math.max(1, math.min(#for_layout.starts - 1, position.chapter))
    local low, high = for_layout.starts[chapter], for_layout.starts[chapter + 1] - 1
    local index = low
    local records = chapter_index(for_layout, chapter)
    while low <= high do
        local mid = (low + high) // 2
        local line = first_line(for_layout, chapter, mid)
        local _, offset = line_record(records, line)
        local at_or_before
        if math.type(position.byte) == "integer" then
            at_or_before = bookmark_byte(records, line) <= position.byte
        else
            at_or_before = offset <= position.offset
        end
        if at_or_before then
            index, low = mid, mid + 1
        else
            high = mid - 1
        end
    end
    return index
end

local function line_at_offset(records, target, use_bytes)
    local low, high, found = 1, #records // 9, 1
    while low <= high do
        local mid = (low + high) // 2
        local byte, character = line_record(records, mid)
        if (use_bytes and byte or character) <= target then
            found, low = mid, mid + 1
        else
            high = mid - 1
        end
    end
    return found
end

local closing_marks = { [0x3001] = true, [0x3002] = true, [0xff0c] = true, [0xff1a] = true, [0xff1f] = true }

local function reflow_at_byte(for_layout, chapter_id, byte)
    if byte < 0 then return 1 end
    local records = chapter_index(for_layout, chapter_id)
    local line = line_at_offset(records, byte, true)
    local start, character, size = line_record(records, line)
    if byte <= start or byte >= start + (size >> 1) then return line end
    local last = line
    while last < #records // 9 do
        local _, _, next_size = line_record(records, last + 1)
        if next_size & 1 ~= 0 then break end
        last = last + 1
    end
    local finish, _, last_size = line_record(records, last)
    local book = books[for_layout.book]
    local text = read_excerpt(book, book.chapters[chapter_id], start, finish + (last_size >> 1) - start)
    if not text or not utf8.len(text) then return line end
    local cut = byte - start + 1
    local prefix_chars = utf8.len(text, 1, cut - 1)
    if not prefix_chars or text:byte(cut) & 0xc0 == 0x80 then return line end

    -- Keep prior rows and rewrap the rest of this paragraph from the selected character.
    local offsets, codepoints = {}, {}
    for index, code in utf8.codes(text:sub(cut)) do
        offsets[#offsets + 1], codepoints[#codepoints + 1] = index, code
    end
    offsets[#offsets + 1] = #text - cut + 2
    local packed = { records:sub(1, (line - 1) * 9),
        string.pack(">I4I4I1", start, character, (cut - 1) * 2 + (size & 1)) }
    local first = 1
    while first <= #codepoints do
        local following = math.min(#codepoints + 1, first + for_layout.columns)
        if closing_marks[codepoints[following]] then following = following - 1 end
        packed[#packed + 1] = string.pack(">I4I4I1", byte + offsets[first] - 1,
            character + prefix_chars + first - 1, (offsets[following] - offsets[first]) * 2)
        first = following
    end
    packed[#packed + 1] = records:sub(last * 9 + 1)
    return line + 1, { chapter = chapter_id, byte = byte, records = table.concat(packed) }
end

local function position_byte(for_layout, chapter_id, position)
    if math.type(position.byte) == "integer" then return position.byte end
    if position.offset == 0 then return -1 end
    local records = chapter_index(for_layout, chapter_id)
    local line = line_at_offset(records, position.offset, false)
    local start, character, size = line_record(records, line)
    if character == position.offset then return bookmark_byte(records, line) end
    local book = books[for_layout.book]
    local text = read_excerpt(book, book.chapters[chapter_id], start, size >> 1)
    local at = text and utf8.offset(text, position.offset - character + 1)
    return at and start + at - 1 or bookmark_byte(records, line)
end

local function layout_from_byte(next_layout, chapter, byte)
    if byte < 0 then return next_layout, next_layout.starts[chapter] end
    local line, reflow = reflow_at_byte(next_layout, chapter, byte)
    local result = create_layout(next_layout.font_setting, next_layout.spacing_setting, chapter, line, reflow)
    result.index_chapter, result.index_bytes = next_layout.index_chapter, next_layout.index_bytes
    return result, page_for_line(result, chapter, line)
end

local function saved_layout()
    local position = state.positions[books[book_id].path]
    local anchor = position and position.anchor
    local portrait_columns = (lcd.panel_w - 32) // font_sizes[state.font]
    local columns = (W - 32) // font_sizes[state.font]
    if type(anchor) == "table" and anchor.font == state.font and (anchor.columns or portrait_columns) == columns then
        local reflow
        if math.type(anchor.reflow_byte) == "integer" and books[book_id].chapters[anchor.chapter] then
            local base = create_layout(state.font, state.spacing)
            local _, adjusted = reflow_at_byte(base, anchor.chapter, anchor.reflow_byte)
            reflow = adjusted
        end
        return create_layout(state.font, state.spacing, anchor.chapter, anchor.line, reflow)
    end
    local next_layout = create_layout(state.font, state.spacing)
    if position and math.type(position.byte) == "integer" then
        local chapter = math.max(1, math.min(#next_layout.starts - 1, position.chapter))
        return (layout_from_byte(next_layout, chapter, position.byte))
    end
    return next_layout
end

local function layout_at_bookmark()
    local next_layout = create_layout(state.font, state.spacing)
    local position = state.positions[books[book_id].path]
    if not position then return next_layout end
    local chapter = math.max(1, math.min(#next_layout.starts - 1, position.chapter))
    return layout_from_byte(next_layout, chapter, position_byte(next_layout, chapter, position))
end

local function layout_anchor(for_layout)
    local anchor = for_layout.anchor
    local reflow = for_layout.reflow
    if anchor or reflow then
        return { chapter = anchor and anchor.chapter or reflow.chapter, line = anchor and anchor.line,
            font = for_layout.font_setting, columns = for_layout.columns, reflow_byte = reflow and reflow.byte }
    end
end

local function repaginate()
    if not matches_settings(layout) then
        layout = saved_layout()
        reader_frames, prefetch_job = {}, nil
        font_previews, font_preview_job = {}, nil
    end
    page_index = page_from_position(layout)
end

local function rotate_reader(step)
    configure_rotation((rotation + step) % 4)
    menu, menu_cache, flushed_frame = nil, {}, nil
    reader_frames, prefetch_job = {}, nil
    reader_job, shown_frame, shown_index, save_pending_page = nil, nil, nil, true
    settings_changed_at, settings_job = nil, nil
    font_previews, font_preview_job = {}, nil
    layout, page_index = layout_at_bookmark()
    page_index = page_index or page_from_position(layout)
end

local function enter_book(id)
    tab_frames.shelf = nil
    page_turn_direction = 1
    book_id = id
    state.recent = id
    local key = books[id].path
    state.recent_path = key
    state.positions[key] = state.positions[key] or { chapter = 1, offset = 0 }
    repaginate()
    navigate("reader")
    save()
end

local function open_book(id)
    local book = books[id]
    shelf.error = nil
    tab_frames.shelf = nil
    if not book.local_book or book.chapters then return enter_book(id) end
    if book.ready then
        local ok, loaded = pcall(library.prepare, book, nil, true)
        if ok and loaded then return enter_book(id) end
        book.ready = false
    end
    navigate("book_loading")
    shelf.loading = { book = book, frame = 0, tick = mcu.ticks() }
    sys.taskInit(function()
        sys.wait(1)
        local ok, loaded, reason = pcall(library.prepare, book, function() sys.wait(1) end)
        shelf.loading = nil
        if ok and loaded then
            enter_book(id)
        else
            log.warn("reader.library", "open failed", ok and reason or loaded)
            shelf.error = ok and reason or "小说加载失败"
            navigate("shelf")
        end
        draw()
    end)
end

local function set_page(index)
    if index < 1 or index > layout.total or index == page_index then return end
    page_turn_direction = index > page_index and 1 or -1
    page_index = index
    reader_job, save_pending_page = nil, true
    settings_job = nil
    font_previews, font_preview_job = {}, nil
end

local function load_saver_frame()
    local entropy = crypto and crypto.trng and crypto.trng(1)
    local byte = entropy and entropy:byte(1)
    local index = byte and byte % #screensavers + 1 or math.random(#screensavers)
    local name = screensavers[index]
    local file = io.open("/luadb/saver-" .. name .. ".bin", "rb")
    if not file then
        log.warn("reader.screensaver", "missing", name)
        return
    end
    local packed = file:read("*a")
    file:close()
    local ok, frame = pcall(miniz.uncompress, packed)
    if ok and type(frame) == "string" and #frame == lcd.panel_w * lcd.panel_h // 8 then
        log.info("reader.screensaver", name)
        return frame
    end
    log.warn("reader.screensaver", "invalid bitmap", name)
end

local function format_clock(time)
    if time < 1577836800 then return "--:--" end
    return os.date("%H:%M", time)
end

do
    -- Both lines use built-in glyphs, including while external Flash is off.
    local function draw_line(value, scale, y, first, rows)
        -- SPI rows are packed in pairs; include the one-pixel outline on both edges.
        local top, bottom = y - 2, y + 16 * scale + 2
        if first then
            rows = lcd.snapshot_rows(top, bottom)
        else
            lcd.restore_rows(top, rows)
        end
        if value then
            local x = W - 18 - #value * 8 * scale
            lcd.text(value, x - 1, y, false, scale)
            lcd.text(value, x + 1, y, false, scale)
            lcd.text(value, x, y - 1, false, scale)
            lcd.text(value, x, y + 1, false, scale)
            lcd.text(value, x, y, true, scale)
        end
        if not first then lcd.flush_rows(top, bottom) end
        return rows
    end

    function ui.refresh_clock(first)
        local now = os.time()
        local minute = format_clock(now)
        local date = minute ~= "--:--" and os.date("%Y-%m-%d", now) or nil
        if first or minute ~= idle_resume.minute then
            idle_resume.clock_rows = draw_line(minute, 3, 18, first, idle_resume.clock_rows)
            idle_resume.minute = minute
        end
        if first or date ~= idle_resume.date then
            idle_resume.date_rows = draw_line(date, 2, 72, first, idle_resume.date_rows)
            idle_resume.date = date
        end
        if first then lcd.flush() end
        return (60 - now % 60) * 1000
    end
end

local function resume_page()
    lcd.set_low_refresh(false)
    page, menu = idle_resume.page, idle_resume.menu
    if rotation ~= idle_resume.rotation then configure_rotation(idle_resume.rotation) end
    idle_resume, saver_frame, flushed_frame, shelf.drawn_frame = nil, nil, nil, nil
    last_activity = nil
    network.set_page(page)
    log.info("reader.screensaver", "resumed", page, "HPM 32 Hz")
end

local function draw_saver()
    lcd.restore(saver_frame)
    target(0, 0, W, H, resume_page)
end

function ui.wake_saver()
    if page == "saver" then
        resume_page()
        draw()
    end
end

local function read_book_cover(book)
    local filename = book.cover_path
    if not filename then
        if book.local_book then return end
        filename = book.path:gsub("%.[Tt][Xx][Tt]$", ".pbm")
    end
    local file = io.open(filename, "rb")
    if not file then return end
    local data = file:read(cover_size + 1)
    file:close()
    if data and #data == cover_size and data:sub(1, #cover_header) == cover_header then
        return data:sub(#cover_header + 1)
    end
end

local function draw_shelf_sheet()
    local dialog = shelf.dialog
    local y, half = H - 136, (W - 48) // 2
    local book = dialog.book
    hits = {}
    lcd.fill(0, y, W, H - y, false)
    lcd.hline(0, y, W, true)
    text_at(show_renamed_title(book.title, W - 32, 20), 16, y + 15, 20, true, W - 16)
    lcd.hline(16, y + 46, W - 32, true)
    if dialog.deleting then
        text_at("正在删除...", 16, y + 65, 16)
        return y
    end

    local function dismiss() shelf.dialog = nil end
    target(0, 0, W, y, dismiss)
    if not dialog.confirm then
        local pinned
        for index, path in ipairs(state.pinned_books) do
            if path == book.path then pinned = index; break end
        end
        button(pinned and "取消置顶" or "置顶", 16, y + 58, half, 52, function()
            if pinned then table.remove(state.pinned_books, pinned)
            else table.insert(state.pinned_books, 1, book.path) end
            shelf.dialog, tab_frames.shelf, shelf_start = nil, nil, 1
            save()
        end)
        button("删除", W - 16 - half, y + 58, half, 52, function() dialog.confirm = true end)
        return y
    end

    text_at(book.local_book and "删除小说和下载文件？" or "将预装书从书架移除？", 16, y + 56, 16)
    button("确认删除", 16, y + 79, half, 42, function()
        dialog.deleting = true
        sys.taskInit(function()
            sys.wait(1)
            local ok, removed, reason = pcall(library.remove, book)
            shelf.dialog, tab_frames.shelf = nil, nil
            if ok and removed then
                if not book.local_book then state.hidden_books[book.path] = true end
                state.positions[book.path] = nil
                for index = #state.pinned_books, 1, -1 do
                    if state.pinned_books[index] == book.path then table.remove(state.pinned_books, index) end
                end
                if state.recent_path == book.path then state.recent_path = nil end
                state.recent = 1
                if state.recent_path then
                    for id, entry in ipairs(books) do
                        if entry.path == state.recent_path then state.recent = id; break end
                    end
                end
                shelf_start = math.min(shelf_start, math.max(1, #shelf_books() - shelf_rows + 1))
                layout, reader_frames, prefetch_job = nil, {}, nil
                shelf.error = reason
                save()
            else
                shelf.error = "删除失败"
                log.warn("reader.library", "delete failed", ok and reason or removed)
            end
            draw()
        end)
    end, true)
    button("取消", W - 16 - half, y + 79, half, 42, dismiss)
    return y
end

local function draw_shelf()
    text_at(shelf.error or "我的书架", 12, 44, 20)
    local available, pinned = shelf_books()
    if #available == 0 then text_center("书架暂无小说", 12, 76, W - 24, nav_top - 76, 16) end
    for index = shelf_start, math.min(#available, shelf_start + shelf_rows - 1) do
        local id = available[index]
        local book = books[id]
        local y = 76 + (index - shelf_start) * 71
        local position = state.positions[book.path]
        local cover = read_book_cover(book)
        if cover then
            lcd.bitmap(cover, 12, y, cover_width, cover_height, true)
        else
            lcd.rect(12, y, cover_width, cover_height, true)
        end
        text_at(show_renamed_title(book.title, W - 125, 20), 69, y + 5, 20, true, W - 56)
        local badge_x = W - 104
        text_at(string.format("%d章/%d章", position and position.chapter or 0, book.chapter_count or #book.chapters),
            69, y + 34, 16, true, pinned[id] and badge_x - 6 or W - 56)
        if pinned[id] then
            lcd.fill(badge_x, y + 32, 44, 20, true)
            text_center("置顶", badge_x, y + 32, 44, 20, 16, false)
        end
        target(12, y, W - 68, 64, function() open_book(id) end)
        for dot = -1, 1 do lcd.fill_circle(W - 29, y + 31 + dot * 8, 2, true) end
        target(W - 56, y, 44, 64, function()
            shelf.dialog = { book = book }
            if shelf.error then shelf.error, tab_frames.shelf = nil, nil end
        end)
    end
    navigation()
end

local function draw_book_loading_spinner()
    local x, y = W // 2, H // 2 - 24
    lcd.fill(x - 16, y - 16, 32, 32, false)
    for index, shape in ipairs({ { 0, -11 }, { 11, 0 }, { 0, 11 }, { -11, 0 } }) do
        local current = (index - 1) == shelf.loading.frame
        lcd.fill_circle(x + shape[1], y + shape[2], current and 3 or 1, true)
    end
    return y - 16, y + 16
end

local function draw_book_loading()
    draw_book_loading_spinner()
    text_center("加载中...", 0, H // 2, W, 24, 16)
    text_center(shelf.loading.book.title, 12, H // 2 + 26, W - 24, 24, 16)
end

do
    local account_slice_ms = 8
    local function account_checkpoint()
        local started = mcu.ticks()
        return function()
            local now = mcu.ticks()
            if now - started >= account_slice_ms or now < started then
                sys.wait(1)
                started = mcu.ticks()
            end
        end
    end

    local function warm_account_glyphs(info, request)
        local checkpoint = account_checkpoint()
        local labels = "版本 方式一电脑端手动输入网址填访问码方式二手机端扫码跳转正在生成二维码...，"
        local details = (VERSION or "") .. labels .. info.manual_url .. info.number
        for _, item in ipairs({ { 20, "如何上传文件" }, { 16, details } }) do
            for _, code in utf8.codes(item[2]) do
                if page ~= "upload" or access ~= request then return end
                reader_bitmap.glyph(code, item[1], true, active_font)
                checkpoint()
            end
        end
    end

    load_guest_access = function()
        local previous = access
        if previous and (previous.pending or previous.qr_pending) then return end
        local request = { pending = true }
        access = request
        sys.taskInit(function()
            sys.wait(1)
            if access ~= request then return end
            local ok, info, reason = pcall(service.guest_access)
            if access ~= request then return end
            if ok and info then warm_account_glyphs(info, request) end
            if access ~= request then return end
            request.pending, request.dirty = false, true
            if not ok or not info then
                request.error = ok and type(reason) == "string" and reason or "获取访问方式失败"
                return
            end
            request.info = info
            if not info.url then
                request.qr_error = "二维码暂不可用"
                return
            end
            if previous and previous.matrix and previous.info.url == info.url then
                request.matrix = previous.matrix
                return
            end

            request.qr_pending = true
            sys.wait(1)
            if access ~= request then return end
            local started = mcu.ticks()
            local encoded, success, matrix = pcall(function()
                return require("reader_qrencode").qrcode(info.url, nil, nil, account_checkpoint())
            end)
            if access ~= request then return end
            request.qr_pending, request.dirty = false, true
            if encoded and success and type(matrix) == "table" then
                request.matrix = matrix
                log.info("reader.guest", "QR generated", "modules", #matrix, "ms", mcu.ticks() - started)
            else
                request.qr_error = "二维码生成失败"
            end
        end)
    end
end

load_guest_files = function(index)
    local dialog = { current = index, pending = true }
    guest_files = dialog
    local size = file_page_size
    sys.taskInit(function()
        sys.wait(1)
        if guest_files ~= dialog then return end
        local ok, result, reason = pcall(service.guest_files, index, size)
        if guest_files ~= dialog then return end
        guest_files = ok and result or nil
        if not guest_files then
            guest_files = { current = index, error = ok and reason or "文件列表获取失败" }
        end
        draw()
    end)
end

local function start_guest_download(file, name, title)
    guest_downloading = file
    file.progress, file.error = 0, nil
    sys.taskInit(function()
        sys.wait(1)
        local ok, saved, path = true, true, file.archive
        if not path then
            ok, saved, path = pcall(service.guest_download, file, name, function(total, received)
                local expected = type(total) == "number" and total > 0 and total or file.size
                if expected > 0 and type(received) == "number" and received >= 0 then
                    file.progress = math.max(file.progress, math.min(99, math.floor(received * 100 / expected)))
                end
            end)
        end
        if ok and saved and service.is_book_archive(name) then
            file.archive, file.download_name, file.book_title = path, name, title
            file.importing = true
            if guest_files then draw() end
            sys.wait(1)
            local imported, book, reason = pcall(library.import, path, title, file.source or "uri:" .. file.uri,
                function() sys.wait(1) end)
            saved, path = imported and book ~= nil, imported and reason or "导入失败"
            file.importing = nil
            if saved then
                tab_frames.shelf, shelf.drawn_frame = nil, nil
            end
        end
        guest_downloading = nil
        file.saved = ok and saved
        file.error = not file.saved and (ok and path or "下载失败，请重试") or nil
        if guest_files and guest_files.files then
            for _, listed in ipairs(guest_files.files) do
                if listed ~= file and service.same_download(file, listed) then
                    listed.saved, listed.error, listed.archive = file.saved, file.error, file.archive
                    listed.download_name, listed.book_title = file.download_name, file.book_title
                end
            end
        end
        download_row = nil
        if guest_files or file.saved and page == "shelf" then draw() end
    end)
end

local function download_guest_file(file)
    if file.archive then return start_guest_download(file, file.download_name, file.book_title) end
    local name, title = service.download_name(file.name)
    if not name then
        file.error = "无法生成保存文件名"
    elseif name ~= file.name then
        guest_files.confirmation = { file = file, name = name, title = title }
    else
        start_guest_download(file, name, title)
    end
end

local size_units = { "B", "KB", "MB", "GB", "TB", "PB", "EB" }

local function file_size(amount)
    local unit = 1
    while amount >= 1024 and unit < #size_units do
        amount, unit = amount / 1024, unit + 1
    end
    local formatted = unit == 1 and tostring(amount) or string.format("%.1f", amount):gsub("%.0$", "")
    return formatted .. " " .. size_units[unit]
end

local function draw_file_pages(current, pages, change)
    if pages <= 1 then return end
    local y = file_page_top
    button("上一页", 18, y, 91, 36, current > 1 and function() change(current - 1) end or nil)
    text_center(current .. "/" .. pages, 110, y, W - 220, 36, 16)
    button("下一页", W - 109, y, 91, 36, current < pages and function() change(current + 1) end or nil)
end

local function draw_catalog()
    local dialog = guest_files
    download_row = nil
    navigation()
    text_at("文件列表", 18, 44, 20)
    if dialog.confirmation then
        local item = dialog.confirmation
        local x, w = content_box()
        local y = (H - 152) // 2
        lcd.rect(x, y, w, 152, true)
        text_center("本地已有同名，是否继续下载？", x + 4, y + 9, w - 8, 24, 16)
        text_center("继续下载将重命名为", x + 4, y + 36, w - 8, 22, 16)
        text_center(show_renamed_title(item.name, w - 8, 16), x + 4, y + 62, w - 8, 26, 16)
        local half = (w - 32) // 2
        button("继续下载", x + 10, y + 98, half, 40, function()
            dialog.confirmation = nil
            start_guest_download(item.file, item.name, item.title)
        end, true)
        button("取消", x + w - half - 10, y + 98, half, 40, function() dialog.confirmation = nil end)
        return
    end
    if dialog.pending or dialog.error then
        text_at(dialog.error or "正在获取文件列表", 18, 85, 16, true, W - 18)
        if dialog.error then
            button("重试", 18, 114, 85, 36, function() load_guest_files(dialog.current) end)
        end
        return
    end
    if #dialog.files == 0 then text_at("暂无文件", 18, 85, 16) end
    for row, file in ipairs(dialog.files) do
        local y = file_list_top + (row - 1) * file_row_height
        lcd.hline(18, y, W - 36, true)
        text_at(file.name, 18, y + 5, 16, true, W - 108)
        local active = guest_downloading and service.same_download(file, guest_downloading) and guest_downloading
        local importing = active and active.importing
        local detail = importing and "正在上架" or file.error or file_size(file.size)
        text_at(detail, 18, y + 24, 16, true, W - 108)
        local saved = file.saved or service.is_book_archive(file.name) and library.installed(file.source)
        local label = (saved or importing) and "已下载" or active and active.progress .. "%" or file.error and "重试" or "下载"
        button(label, W - 98, y + 4, 80, 36, not saved and not guest_downloading and function() download_guest_file(file) end or nil)
        if active and not importing then
            download_row = { y = y + 4, percent = active.progress, dialog = dialog, job = active }
        end
    end
    draw_file_pages(dialog.current, dialog.pages, load_guest_files)
end

local font_list_top, font_row_height = 112, 42

local function font_page_size()
    return (file_page_top - font_list_top) // font_row_height
end

load_font_files = function(index)
    local request = { current = index, pending = true }
    font_view.platform = request
    local size = font_page_size()
    sys.taskInit(function()
        sys.wait(1)
        if font_view.platform ~= request then return end
        local ok, list, reason = pcall(service.font_files, index, size)
        if font_view.platform ~= request then return end
        font_view.platform = ok and list or { current = index, error = ok and reason or "字体列表获取失败" }
        if font_view.remote and not font_view.preview then draw() end
    end)
end

local function open_font_preview(item)
    local preview = { item = item, pending = true }
    font_view.preview = preview
    sys.taskInit(function()
        sys.wait(1)
        if font_view.preview ~= preview then return end
        local called, ok, source = pcall(fonts.open, item.key)
        if font_view.preview ~= preview then
            if called and ok then reader_bitmap.close(source) end
            return
        end
        preview.pending = false
        if called and ok then
            preview.source = source
        else
            preview.error = called and source or "字库无法预览"
        end
        draw()
    end)
end

local function set_reader_font(key, source)
    reader_bitmap.close(active_font)
    active_font, state.reader_font = source, key
    tab_frames, menu_cache, flushed_frame = {}, {}, nil
    reader_frames, prefetch_job = {}, nil
    save()
end

local function use_font(preview)
    set_reader_font(preview.item.key, preview.source)
    preview.source = nil
    close_font_preview()
end

local function start_font_download(file)
    local job = { file = file, progress = 0 }
    font_view.download, font_view.failure = job, nil
    sys.taskInit(function()
        sys.wait(1)
        local ok, installed, reason = pcall(fonts.install, file, function(total, bytes)
            local expected = type(total) == "number" and total > 0 and total or file.size
            if type(bytes) == "number" and bytes >= 0 then
                job.progress = math.max(job.progress, math.min(99, math.floor(bytes * 100 / expected)))
            end
        end, function(stage, percent)
            local changed = job.stage ~= stage or (job.progress == nil) ~= (percent == nil)
            job.stage, job.progress = stage, percent
            if changed then
                log.info("reader.font", stage, file.name)
                if page == "fonts" and font_view.remote and not font_view.preview then draw() end
                sys.wait(1)
            end
        end, function() sys.wait(1) end)
        font_view.download, font_view.progress_row = nil, nil
        if ok and installed then
            log.info("reader.font", "installed", installed.name, installed.size)
        else
            log.warn("reader.font", "install failed", ok and reason or installed)
            font_view.failure = { file = file, message = ok and reason or "字库下载失败" }
        end
        if page == "fonts" and not font_view.preview then draw() end
    end)
end

local function draw_font_preview(preview)
    local x, w = content_box()
    local y = 74
    text_at(preview.item.name, x, y, 16, true, x + w)
    if preview.removing then
        local half = (w - 12) // 2
        text_center(preview.error or "删除这款本机字体？", x, y + 36, w, 32, 16)
        button("取消", x, file_page_top, half, 36, close_font_preview)
        button("确认删除", x + w - half, file_page_top, half, 36, function()
            if state.reader_font == preview.item.key then
                local ok, source = fonts.open("hzfont")
                if not ok then preview.error = source; return end
                set_reader_font("hzfont", source)
            end
            local ok, reason = fonts.remove(preview.item)
            if ok then
                close_font_preview()
            else
                preview.error = reason
            end
        end)
        return
    end
    if preview.pending or preview.error then
        text_center(preview.error or "正在加载字库...", x, y + 32, w, 56, 16)
    else
        local sample_font = preview.source or false
        text_center("空山不见人 但闻人语响", x, y + 28, w, 28, 20, true, sample_font)
        text_center("春风又绿江南岸", x, y + 56, w, 28, 18, true, sample_font)
        text_center("Aa Bb 123", x, y + 84, w, 25, 16, true, sample_font)
    end
    local button_width = (w - 12) // 2
    local enabled = state.reader_font == preview.item.key
    local ready = not preview.pending and not preview.error and not enabled
    button("返回", x, file_page_top, button_width, 36, close_font_preview)
    button(enabled and "使用中" or "使用", x + w - button_width, file_page_top, button_width, 36,
        ready and function() use_font(preview) end or nil, ready)
end

local function draw_font_list()
    font_view.progress_row = nil
    navigation()
    text_at("字体", 18, 44, 20)
    if font_view.preview then return draw_font_preview(font_view.preview) end

    local remote = font_view.remote
    local half = (W - 48) // 2
    button("本机", 18, 71, half, 34, function() font_view.remote = false end, not remote)
    button("平台", W - 18 - half, 71, half, 34, function() font_view.remote = true end, remote)
    local entries, current, pages, first, last, change
    if remote then
        local request = font_view.platform
        if request.pending or request.error then
            text_at(request.error or "正在获取字体列表...", 18, font_list_top + 12, 16, true, W - 18)
            if request.error then
                button("重试", 18, font_list_top + 41, 91, 36, function() load_font_files(request.current) end)
            end
            return
        end
        entries, current, pages, change = request.files, request.current, request.pages, load_font_files
        first, last = 1, #entries
        if last == 0 then text_at("暂无平台字体", 18, font_list_top + 12, 16) end
    else
        entries = fonts.local_list()
        local size = font_page_size()
        pages = math.max(1, (#entries + size - 1) // size)
        current = math.min(font_view.local_page, pages)
        first, last = (current - 1) * size + 1, math.min(current * size, #entries)
        change = function(index) font_view.local_page = index end
    end
    for index = first, last do
        local file = entries[index]
        local installed = remote and fonts.installed(file) or not remote and file
        local job, failure = font_view.download, font_view.failure
        local active = remote and job and fonts.same_platform_file(job.file, file)
        local failed = remote and failure and fonts.same_platform_file(failure.file, file)
        local detail = file.detail or file_size(file.size)
        local y = font_list_top + (index - first) * font_row_height
        local removable = not remote and file.path
        local preview_x = removable and W - 144 or W - 98
        lcd.hline(18, y, W - 36, true)
        text_at(file.name, 18, y + 3, 16, true, preview_x - 10)
        text_at(active and job.stage or failed and failure.message or remote and installed and "已安装" or detail,
            18, y + 22, 16, true, preview_x - 10)
        if installed then
            button(state.reader_font == installed.key and "使用中" or "预览", preview_x, y + 3, removable and 64 or 80, 36,
                function() open_font_preview(installed) end)
            if removable then
                button("删除", W - 72, y + 3, 54, 36, function()
                    font_view.preview = {item = file, removing = true}
                end)
            end
        elseif active then
            button(job.progress and job.progress .. "%" or job.stage, W - 98, y + 3, 80, 36)
            if job.progress then font_view.progress_row = { y = y + 3, percent = job.progress, job = job } end
        else
            button(failed and "重试" or "下载", W - 98, y + 3, 80, 36,
                not job and function() start_font_download(file) end or nil)
        end
    end
    draw_file_pages(current, pages, change)
end

local function guest_text(text, x, y, right)
    local first, pixels = 1, 0
    for offset, code in utf8.codes(text) do
        local advance = code < 128 and 8 or 16
        if pixels + advance > right - x then
            text_at(text:sub(first, offset - 1), x, y, 16, true, right)
            first, pixels, y = offset, 0, y + 19
        end
        pixels = pixels + advance
    end
    text_at(text:sub(first), x, y, 16, true, right)
    return y + 19
end

local function draw_guest_qr(top, left, right, bottom)
    local matrix = access.matrix
    if not matrix then
        if access.qr_pending then
            text_at("正在生成二维码...", left, top, 16, true, right)
            return
        end
        text_at(access.qr_error, left, top, 16, true, right)
        button("重试", left, top + 27, 100, 36, load_guest_access)
        return
    end
    local modules, border = #matrix, 4
    local total = modules + border * 2
    local available = right - left
    local scale = math.min(available, bottom - top) // total
    if scale < 1 then
        text_at("二维码过大", left, top, 16)
        return
    end
    local x = left + (available - total * scale) // 2 + border * scale
    local y = top + border * scale
    lcd.qr_bitmap(matrix, x, y, scale)
end

local views = { saver = draw_saver, shelf = draw_shelf, catalog = draw_catalog, fonts = draw_font_list,
    book_loading = draw_book_loading }

function views.account()
    navigation()
    local x, w = content_box()
    text_at("我的", x, 44, 20)
    local function entry(label, detail, y, destination)
        lcd.rect(x, y, w, 48, true)
        text_at(label, x + 12, y + 15, 18)
        text_at(detail, x + w - width(detail, 16) - 12, y + 16, 16)
        target(x, y, w, 48, function() navigate(destination) end)
    end
    entry("如何上传文件", ">", 78, "upload")
    entry("屏保设置", state.saver_style == "clock" and "电子表 >" or "壁纸 >", 138, "saver_settings")
    if VERSION then text_center("版本 " .. VERSION, x, nav_hit_top - 24, w, 20, 16) end
end

local function account_heading(title)
    button("返回", 12, 36, 62, 36, function() navigate("account") end)
    text_at(title, 88, 44, 20)
end

function views.saver_settings()
    navigation()
    account_heading("屏保设置")
    local x, w = content_box()
    local function choice(label, style, y)
        button(label, x, y, w, 44, function()
            if state.saver_style ~= style then
                state.saver_style = style
                if store then store(state, true) end
            end
        end, state.saver_style == style)
    end
    choice("壁纸", "wallpaper", 82)
    choice("电子表", "clock", 136)
    text_at(state.saver_style == "clock" and "壁纸上显示时间和日期" or "空闲后显示壁纸", x, 192, 16)
end

function views.upload(content_only)
    local x, w = 12, W - 24
    local right = x + w
    local footer = nav_hit_top
    if not content_only then navigation() end
    account_heading("如何上传文件")
    if access then access.dirty = false end
    if not access or access.pending then
        text_at("加载中...", x, 85, 16)
        return
    end
    if access.error then
        text_at(access.error, x, 85, 16)
        button("重试", x, 114, 100, 36, load_guest_access)
        return
    end

    local info = access.info
    local landscape = W > H
    local method_top = 79
    local qr_left = landscape and right - 168 or x
    local manual_right = landscape and qr_left - 8 or right
    text_at("方式一 电脑端", x, method_top, 16, true, manual_right)
    text_at("手动输入网址，填入访问码", x, method_top + 19, 16, true, manual_right)
    local y, value_x = method_top + 42, x + 56
    text_at("网址", x, y, 16)
    y = guest_text(info.manual_url, value_x, y, manual_right) + 4
    text_at("访问码", x, y, 16)
    y = guest_text(info.number, value_x, y, manual_right)
    local scan_title = "方式二 手机端扫码跳转"
    if landscape then
        lcd.fill(qr_left - 5, method_top, 1, footer - method_top - 5, true)
        text_at(scan_title, qr_left, method_top, 16, true, right)
        draw_guest_qr(method_top + 20, qr_left, right, footer - 4)
    else
        lcd.hline(x, y + 4, w, true)
        text_at(scan_title, x, y + 13, 16)
        draw_guest_qr(y + 33, x, right, footer - 4)
    end
end

local function jump_chapter(chapter)
    set_page(layout.starts[chapter])
    menu = nil
end

local function seek_progress(x)
    local distance = math.max(0, math.min(track_right - track_left, x - track_left))
    set_page(1 + math.floor(distance * (layout.total - 1) / (track_right - track_left) + 0.5))
end

local function in_progress_area(x, y)
    return x >= track_left - 8 and x < track_right + 9 and y >= menu_top.shortcuts - 6 and y < H - 42
end

local function use_settings_frame(next_layout, index, frame)
    save_pending_page = true
    layout, page_index = next_layout, index
    reader_frames = { [index] = frame }
end

local function change_setting(key, index)
    if state[key] == index then return end
    if reader_job then
        reader_job, save_pending_page = nil, nil
        page_index = shown_index or page_index
    end
    state[key] = index
    settings_job, prefetch_job = nil, nil
    if key == "font" then
        local frame = reader_frames[page_index]
        if frame and layout.spacing_setting == state.spacing then
            font_previews[layout.font_setting] = { layout = layout, index = page_index, frame = frame }
        end
        local preview = font_previews[index]
        if preview then
            use_settings_frame(preview.layout, preview.index, preview.frame)
        elseif font_preview_job and font_preview_job.layout.font_setting == index then
            settings_job = font_preview_job
        end
        font_preview_job = nil
    else
        font_previews, font_preview_job = {}, nil
    end
    settings_changed_at = not matches_settings(layout) and mcu.ticks() or nil
    save()
end

local function chapter_bar(total, finger_y)
    if total <= chapter_rows then return end
    local top, height = chapter_list_top + 6, H - chapter_list_top - 14
    local thumb = math.max(16, height * chapter_rows // total)
    local travel = height - thumb
    if finger_y then
        local distance = math.max(0, math.min(travel, finger_y - top - thumb // 2))
        return 1 + (distance * (total - chapter_rows) + travel // 2) // travel
    end
    local thumb_top = top + travel * (chapter_start - 1) // (total - chapter_rows)
    return top, height, thumb_top, thumb
end

local function draw_chapter_list(chapter_id, rows_only)
    local chapters = books[book_id].chapters
    local track_top, track_height, thumb_top, thumb_height = chapter_bar(#chapters)
    local gutter = track_top and 24 or 0
    local cache = menu_cache.chapter_rows
    if not cache or cache.book ~= book_id then
        cache = { book = book_id, blank = {} }
        menu_cache.chapter_rows = cache
    end
    if rows_only then
        lcd.fill(0, chapter_list_top, W, H - chapter_list_top, false)
    else
        text_at("目录", 12, 83, 20)
        button("返回", W - 82, 82, 70, 24)
    end
    local header_top = menu_top.chapters - 6
    target(W - 100, header_top, 100, chapter_list_top - header_top, function() menu = "shortcuts" end)
    for index = chapter_start, math.min(#chapters, chapter_start + chapter_rows - 1) do
        local top = chapter_list_top + (index - chapter_start) * chapter_row_height
        local selected = index == chapter_id
        local slot = index % chapter_cache_size
        local row = cache[slot]
        if row and row.index == index and row.selected == selected and row.pixels then
            lcd.restore_rows(top, row.pixels)
        else
            local chapter = chapters[index]
            local label = chapter.heading or string.format("第 %d 章 · %s", index, chapter.title)
            local y = top + 5
            if selected then lcd.fill(12, y, W - 24 - gutter, 37, true)
            else lcd.rect(12, y, W - 24 - gutter, 37, true) end
            text_at(label, 20, y + 10, 16, not selected, W - 20 - gutter)
            cache[slot] = { index = index, selected = selected, pixels = lcd.snapshot_rows(top, top + chapter_row_height) }
        end
        target(0, top, W - gutter, chapter_row_height, function() jump_chapter(index) end)
    end
    if track_top then
        lcd.vline(W - 13, track_top, track_height, true)
        lcd.fill(W - 16, thumb_top, 7, thumb_height, true)
        target(W - gutter, chapter_list_top, gutter, H - chapter_list_top, function(_, y)
            chapter_start = chapter_bar(#chapters, y)
        end)
    end
end

local function flush_chapter_list(first)
    if W < H then return lcd.flush_rows(first, H) end
    if first < chapter_list_top then lcd.flush_rows(first, chapter_list_top) end
    local cache = menu_cache.chapter_rows
    local y = chapter_list_top
    for index = chapter_start, chapter_start + chapter_rows - 1 do
        local row = cache[index % chapter_cache_size]
        lcd.flush_rows(y, y + chapter_row_height, row and row.index == index and row or cache.blank)
        y = y + chapter_row_height
    end
    if y < H then lcd.flush_rows(y, H) end
end

local function draw_reader_menu()
    local top = menu_top[menu]
    local menu_index = reader_job and shown_index or page_index
    local chapter_id = chapter_for_page(menu_index)
    local key
    if menu == "settings" then
        key = state.font .. ":" .. state.spacing
    end
    local cached = key and menu_cache[menu]
    if cached and cached.key == key then
        lcd.restore_rows(top, cached.pixels)
        for _, area in ipairs(cached.hits) do hits[#hits + 1] = area end
        return
    end
    local first_hit = #hits + 1
    lcd.fill(0, top, W, H - top, false)
    lcd.hline(0, top, W, true)
    if menu == "chapters" then
        draw_chapter_list(chapter_id)
    elseif menu == "settings" then
        local split = (W + 48) // 2
        local rotation_height = H - 81 - top
        text_at("旋转", 12, top + 13, 16)
        button("向左90°", 58, top + 6, split - 61, 30)
        button("向右90°", split + 3, top + 6, W - split - 15, 30)
        target(46, top - 6, split - 46, rotation_height, function() rotate_reader(1) end)
        target(split, top - 6, W - split, rotation_height, function() rotate_reader(-1) end)
        lcd.hline(12, H - 87, W - 24, true)
        text_at("字号", 12, H - 75, 16)
        button("A-", 58, H - 83, 69, 31)
        target(46, H - 87, 100, 41, state.font > 1 and function() change_setting("font", state.font - 1) end)
        text_center(tostring(font_sizes[state.font]), 130, H - 83, W - 221, 31, 16)
        button("A+", W - 81, H - 83, 69, 31)
        target(W - 100, H - 87, 100, 41,
            state.font < #font_sizes and function() change_setting("font", state.font + 1) end)
        lcd.hline(12, H - 46, W - 24, true)
        text_at("行距", 12, H - 32, 16)
        local gap_width = (W - 66) // 3
        for index, label in ipairs({ "紧凑", "标准", "宽松" }) do
            local x = 58 + (index - 1) * gap_width
            local left = index == 1 and 46 or x - 2
            local right = index == 3 and W or x + gap_width - 2
            button(label, x, H - 40, gap_width - 4, 31, nil, state.spacing == index)
            target(left, H - 46, right - left, 46, function() change_setting("spacing", index) end)
        end
    else
        button("上一章", 12, H - 74, 63, 30)
        button("下一章", W - 75, H - 74, 63, 30)
        target(0, top - 6, track_left - 8, 44, chapter_id > 1 and function() jump_chapter(chapter_id - 1) end)
        target(track_right + 9, top - 6, W - track_right - 9, 44,
            chapter_id < #books[book_id].chapters and function() jump_chapter(chapter_id + 1) end)
        local marker = track_left + (track_right - track_left) * (menu_index - 1) // math.max(1, layout.total - 1)
        lcd.hline(track_left, H - 59, track_right - track_left + 1, true)
        lcd.fill_circle(marker, H - 59, 4, true)
        target(track_left - 8, top - 6, track_right - track_left + 17, 44, seek_progress)
        button("目录", 12, H - 38, W // 2 - 15, 31)
        target(0, H - 42, W // 2, 42, function()
            chapter_start = math.max(1, math.min(chapter_id, #books[book_id].chapters - chapter_rows + 1))
            font_preview_job = nil
            menu = "chapters"
        end)
        button("阅读设置", W // 2 + 3, H - 38, W // 2 - 15, 31)
        target(W // 2, H - 42, W - W // 2, 42, function() menu = "settings" end)
    end
    if key then
        local pixels = lcd.snapshot_rows(top, H)
        if pixels then
            local areas = {}
            for index = first_hit, #hits do areas[#areas + 1] = hits[index] end
            menu_cache[menu] = { key = key, pixels = pixels, hits = areas }
        end
    end
end

local function chapter_number(number)
    local digits = { [0] = "零", "一", "二", "三", "四", "五", "六", "七", "八", "九" }
    local units = { [0] = "", "十", "百", "千" }
    local decimal = tostring(number)
    if #decimal > 4 then return decimal end
    local parts, pending_zero = {}, false
    for index = 1, #decimal do
        local digit = tonumber(decimal:sub(index, index))
        local exponent = #decimal - index
        if digit == 0 then
            pending_zero = true
        else
            if pending_zero then parts[#parts + 1] = "零" end
            if not (digit == 1 and index == 1 and exponent == 1) then parts[#parts + 1] = digits[digit] end
            parts[#parts + 1] = units[exponent]
            pending_zero = false
        end
    end
    return table.concat(parts)
end

local function in_back_area(x, y)
    return x >= 0 and x < back_width and y >= 0 and y < back_height
end

local function draw_reader_titles(entry, index, for_layout)
    local book = books[for_layout.book]
    local chapter = book.chapters[entry.chapter]
    local title = index > for_layout.starts[entry.chapter]
        and (chapter.heading or ("第" .. chapter_number(entry.chapter) .. "章 " .. chapter.title)) or book.title
    text_at("<", 14, 8, 16)
    text_at(title, 40, 8, 16, true, W - 12)
    text_at(string.format("%d / %d", index, for_layout.total), 12, footer_y, 16)
end

local function reader_line_y(index, for_layout)
    return 42 + (index - 1) * for_layout.row_height
end

local function draw_reader_line(line, index, for_layout)
    local size = for_layout.size
    text_at(line.text, 16 + (line.indent and size * 2 or 0), reader_line_y(index, for_layout), size, true, W)
end

local function trim_reader_frames()
    for index in pairs(reader_frames) do
        if math.abs(index - page_index) > page_prefetch_depth then reader_frames[index] = nil end
    end
end

local function previous_reader_line(job, row)
    local previous = job.previous_layout
    if not previous then return end
    local chapter = job.entry.chapter
    local line = first_line(job.layout, chapter, job.index) + row - 1
    local source_index = page_for_line(previous, chapter, line)
    local frame = job.previous_frames[source_index]
    if frame then
        return frame, reader_line_y(line - first_line(previous, chapter, source_index) + 1, previous)
    end
end

local function draw_reader_fragment(job)
    if job.fragment_draw then
        if not lcd.draw_native_rows(job.fragment_draw, 3) then return false end
        job.fragment_draw = nil
        return true
    end
    local line = job.entry.lines[job.line]
    local size = job.layout.size
    local at = job.fragment_at or 1
    local x = 16 + (line.indent and size * 2 or 0)
    local next_at = utf8.offset(line.text, 5, at)
    local part = line.text:sub(at, next_at and next_at - 1 or -1)
    local items = job.fragment_items or {}
    local position = job.fragment_x or x
    for _, code in utf8.codes(part) do
        local advance = code < 128 and size // 2 or size
        if position + advance > W then break end
        items[#items + 1] = { data = reader_bitmap.glyph(code, size, true, active_font), width = advance }
        position = position + advance
    end
    if next_at and next_at <= #line.text then
        job.fragment_items, job.fragment_at, job.fragment_x = items, next_at, position
        return false
    end
    job.fragment_items, job.fragment_at, job.fragment_x = nil, nil, nil
    job.fragment_draw = lcd.prepare_native_line(items, x, reader_line_y(job.line, job.layout), true, size)
    return job.fragment_draw == nil
end

local function advance_frame(job)
    local finished, frame
    lcd.with_frame_buffer(prefetch_buffer, function()
        local started = mcu.ticks()
        local budget = (job.requested_at or job.layout.size == 16) and 14 or 8
        repeat
            local complete_line = true
            if job.line == 0 then
                lcd.clear(false)
                draw_reader_titles(job.entry, job.index, job.layout)
            else
                local frame, source_y = previous_reader_line(job, job.line)
                if not frame or not lcd.copy_frame_rows(frame, source_y,
                    reader_line_y(job.line, job.layout), job.layout.size) then
                    job.reuse_all = false
                    if job.layout.size == 16 then
                        draw_reader_line(job.entry.lines[job.line], job.line, job.layout)
                    else
                        complete_line = draw_reader_fragment(job)
                    end
                end
            end
            if complete_line then job.line = job.line + 1 end
            finished = job.line > #job.entry.lines
        until finished or (not job.reuse_all and mcu.ticks() - started >= budget)
        if finished then frame = lcd.snapshot() end
    end)
    return finished, frame
end

local function advance_prefetch()
    local finished, frame = advance_frame(prefetch_job)
    if finished then
        reader_frames[prefetch_job.index] = frame
        prefetch_job = nil
    end
end

local function settings_destination(font_setting)
    local chapter = chapter_for_page(page_index)
    local line = first_line(layout, chapter, page_index)
    if font_setting == layout.font_setting then
        local reflow = layout.reflow and layout.reflow.chapter == chapter and layout.reflow or nil
        local next_layout = create_layout(font_setting, state.spacing, chapter, line, reflow)
        next_layout.index_chapter, next_layout.index_bytes = layout.index_chapter, layout.index_bytes
        return next_layout, page_for_line(next_layout, chapter, line)
    end
    local next_layout = create_layout(font_setting, state.spacing)
    return layout_from_byte(next_layout, chapter, bookmark_byte(chapter_index(layout, chapter), line))
end

local function new_settings_job(font_setting)
    local next_layout, index = settings_destination(font_setting)
    local job = { layout = next_layout, index = index, entry = page_at(index, next_layout), line = 0 }
    if font_setting == layout.font_setting then
        job.previous_layout, job.previous_frames = layout, reader_frames
        job.reuse_all = true
        for row = 1, #job.entry.lines do
            if not previous_reader_line(job, row) then
                job.reuse_all = false
                break
            end
        end
    end
    return job
end

local function advance_font_preview()
    if not font_preview_job then
        for _, direction in ipairs(font_preview_directions) do
            local font = state.font + direction
            if font_sizes[font] and not font_previews[font] then
                prefetch_buffer = prefetch_buffer or lcd.new_frame_buffer()
                if not prefetch_buffer then return end
                prefetch_job = nil
                font_preview_job = new_settings_job(font)
                return
            end
        end
        return
    end

    local finished, frame = advance_frame(font_preview_job)
    if finished then
        font_preview_job.frame = frame
        font_previews[font_preview_job.layout.font_setting] = font_preview_job
        font_preview_job = nil
    end
end

local function log_applied_settings(started)
    log.info("reader.settings", "font", layout.size, "row_height", layout.row_height,
        "applied_ms", mcu.ticks() - started)
end

local function apply_pending_settings()
    local started = settings_changed_at
    if not settings_job then
        prefetch_buffer = prefetch_buffer or lcd.new_frame_buffer()
        if not prefetch_buffer then
            settings_changed_at = nil
            local next_layout, index = settings_destination(state.font)
            use_settings_frame(next_layout, index)
            return started
        end
        settings_job = new_settings_job(state.font)
    end
    local finished, frame = advance_frame(settings_job)
    if not finished then return end
    use_settings_frame(settings_job.layout, settings_job.index, frame)
    settings_job, settings_changed_at = nil, nil
    return started
end

local function commit_page()
    if not save_pending_page then return end
    save_pending_page = nil
    local chapter = chapter_for_page(page_index)
    local records = chapter_index(layout, chapter)
    local line = first_line(layout, chapter, page_index)
    local _, offset = line_record(records, line)
    state.positions[books[book_id].path] = {
        chapter = chapter, offset = offset, byte = bookmark_byte(records, line), anchor = layout_anchor(layout),
    }
    tab_frames.shelf = nil
    save()
end

local function prepare_reader_frame()
    if reader_frames[page_index] then return true end
    if reader_job then return false end
    prefetch_buffer = prefetch_buffer or lcd.new_frame_buffer()
    if not prefetch_buffer then return true end
    if prefetch_job and prefetch_job.index == page_index then
        reader_job = prefetch_job
    else
        reader_job = { layout = layout, index = page_index, line = 0 }
    end
    reader_job.requested_at, prefetch_job = mcu.ticks(), nil
    return false
end

function ui.has_pending_page()
    return reader_job ~= nil
end

function ui.has_pending_work()
    return not update_prompt and (reader_job ~= nil or settings_changed_at ~= nil)
end

function ui.writing_files()
    local stage = (pending_update or update_prompt or {}).stage
    return guest_downloading or (font_view and font_view.download)
        or (shelf.dialog and shelf.dialog.deleting)
        or stage == "progress" or stage == "ready" or stage == "reboot"
end

local function next_prefetch_page()
    local previous = page_index - page_turn_direction
    for step = 1, page_prefetch_depth do
        local index = page_index + step * page_turn_direction
        if index >= 1 and index <= layout.total and not reader_frames[index] then return index end
        if step == 1 and previous >= 1 and previous <= layout.total and not reader_frames[previous] then
            return previous
        end
    end
end

function ui.prefetch()
    if update_prompt or page ~= "reader" then return end
    if reader_job then
        local job = reader_job
        if not job.entry then
            local started = mcu.ticks()
            job.entry = page_at(job.index, job.layout)
            if mcu.ticks() - started >= 8 then return end
        end
        local finished, frame = advance_frame(job)
        if finished then
            reader_frames[job.index], reader_job = frame, nil
            draw()
            log.info("reader.page", "visible", job.index, "ms", mcu.ticks() - job.requested_at)
        end
        return
    end
    if settings_changed_at then
        local applied = apply_pending_settings()
        if applied then
            draw()
            log_applied_settings(applied)
        end
        return
    end
    if menu == "settings" or menu == "shortcuts" then return advance_font_preview() end
    if menu then return end
    local index = next_prefetch_page()
    if prefetch_job and (prefetch_job.layout ~= layout or prefetch_job.index ~= index) then prefetch_job = nil end
    if not index then return advance_font_preview() end
    if not prefetch_job then
        prefetch_buffer = prefetch_buffer or lcd.new_frame_buffer()
        if not prefetch_buffer then return end
        prefetch_job = { layout = layout, index = index, entry = page_at(index), line = 0 }
    end
    advance_prefetch()
    return true
end

local function reader_targets()
    local function previous() set_page(page_index - 1) end
    target(0, previous_top, back_width, reader_touch_bottom - previous_top, previous)
    target(back_width, reader_body_top, page_flip_width - back_width, reader_touch_bottom - reader_body_top, previous)
    target(page_flip_width, reader_body_top, W - 2 * page_flip_width, reader_touch_bottom - reader_body_top, function() menu = "shortcuts" end)
    target(W - page_flip_width, reader_body_top, page_flip_width, reader_touch_bottom - reader_body_top, function() set_page(page_index + 1) end)
end

local function draw_reader()
    trim_reader_frames()
    local available = prepare_reader_frame()
    local remove_overlay = shown_frame and shown_frame == flushed_frame and flushed_menu_top < footer_y
    if not available and not menu and not remove_overlay then
        reader_targets()
        return false
    end
    if available then
        if reader_frames[page_index] then
            lcd.restore(reader_frames[page_index])
        else
            local entry = page_at(page_index)
            lcd.clear(false)
            draw_reader_titles(entry, page_index, layout)
            for index, line in ipairs(entry.lines) do draw_reader_line(line, index, layout) end
            reader_frames[page_index] = lcd.snapshot()
        end
        shown_frame, shown_index = reader_frames[page_index], page_index
        commit_page()
    elseif shown_frame then
        lcd.restore(shown_frame)
    else
        lcd.clear(false)
    end
    text_at(clock_text, W - 12 - width(clock_text, 16), footer_y, 16)
    if menu then draw_reader_menu() else reader_targets() end
    return true
end

views.reader = draw_reader

local function draw_prompt()
    local started = mcu.ticks()
    shelf.drawn_frame = nil
    local x, w = content_box()
    local y = (H - 124) // 2
    local stage = update_prompt and update_prompt.stage
    local percent = update_prompt and update_prompt.percent
    hits = {}
    lcd.fill(x, y, w, 124, false)
    lcd.rect(x, y, w, 124, true)
    if shutdown_prompt then
        local half = (w - 44) // 2
        shutdown_prompt.visible = true
        if shutdown_prompt.confirmed then
            text_center("正在关机", x, y, w, 124, 16)
        else
            text_center("是否关机？", x, y + 12, w, 46, 16)
            button("关机", x + 16, y + 70, half, 40, function()
                shutdown_prompt.confirmed = true
                shutdown_prompt.shutdown()
            end)
            button("取消", x + 28 + half, y + 70, half, 40, function()
                shutdown_prompt = nil
                last_activity = mcu.ticks()
            end)
        end
    elseif stage == "confirm" then
        text_center("发现新版本 " .. update_prompt.version .. "，是否升级？", x + 6, y + 12, w - 12, 46, 16)
        local choose = update_prompt.choose
        local half = (w - 44) // 2
        button("是", x + 16, y + 70, half, 40, function()
            update_prompt = { stage = "progress" }
            choose(true)
        end, true)
        button("否", x + 28 + half, y + 70, half, 40, function()
            update_prompt = nil
            last_activity = mcu.ticks()
            choose(false)
        end)
    elseif stage == "failed" then
        text_center("升级失败", x, y + 12, w, 46, 16)
        button("关闭", x + 16, y + 70, w - 32, 40, function() update_prompt = nil end)
    else
        local message = "正在下载升级包..."
        if stage == "ready" then message = "升级包已就绪"
        elseif stage == "reboot" then message = "正在重启..."
        elseif percent == 100 then message = "正在校验升级包..." end
        text_center(message, x, y + 15, w, 44, 16)
        local bar_width = w - 85
        lcd.rect(x + 16, y + 75, bar_width, 16, true)
        if percent then
            local filled = (bar_width - 4) * percent // 100
            if filled > 0 then lcd.fill(x + 18, y + 77, filled, 12, true) end
            text_center(percent .. "%", x + w - 60, y + 75, 44, 16, 16)
        end
    end
    local rendered = mcu.ticks()
    lcd.flush_rows(y, y + 124)
    update_painted_at = mcu.ticks()
    flushed_frame = nil
    return shutdown_prompt and "shutdown" or "update", rendered - started, update_painted_at - rendered
end

function ui.is_interactive()
    return page ~= nil and page ~= "saver" and not shutdown_prompt
end

function ui.request_shutdown(shutdown)
    if not ui.is_interactive() then return end
    shutdown_prompt = { shutdown = shutdown }
    keys.set_active(false)
end

function ui.set_update(prompt)
    pending_update = prompt
    if prompt then keys.set_active(false) end
end

draw = function()
    if shutdown_prompt then return end
    keys.set_active(page == "reader" and menu == nil and not update_prompt and not pending_update)
    if update_prompt or (page == "saver" and not saver_frame) then return end
    local started = mcu.ticks()
    local key = page == "shelf" and shelf_start
    local frame = key and tab_frames[page]
    local rendered_view
    if frame and frame.key == key then
        hits = frame.hits
        lcd.restore(frame.pixels)
    else
        hits = {}
        if page ~= "reader" then lcd.clear(false) end
        rendered_view = views[page]()
        frame = nil
        if key then
            local pixels = lcd.snapshot()
            if pixels then
                frame = { key = key, pixels = pixels, hits = hits, header = {}, body = {} }
                tab_frames[page] = frame
            end
        end
    end
    if has_tab_bar() or page == "shelf" then top_bar() end
    local shelf_refresh, sheet_top
    if page == "shelf" then
        if shelf.dialog then sheet_top = draw_shelf_sheet() end
        if frame and frame == shelf.drawn_frame then
            shelf_refresh = sheet_top or shelf.sheet_top
        end
        shelf.drawn_frame, shelf.sheet_top = frame, sheet_top
    end
    local rendered = mcu.ticks()
    if rendered_view == false then return page, rendered - started, 0 end
    local top = menu and menu_top[menu] or footer_y
    if page == "reader" and menu == "chapters" then
        local first = 0
        if shown_frame and shown_frame == flushed_frame then
            first = flushed_menu_top == top and chapter_list_top or math.min(flushed_menu_top, top)
        end
        flush_chapter_list(first)
    elseif page == "reader" and shown_frame and shown_frame == flushed_frame then
        lcd.flush_rows(math.min(flushed_menu_top, top), H)
    elseif shelf_refresh then
        lcd.flush_rows(shelf_refresh, H)
    elseif sheet_top then
        lcd.flush()
    elseif frame and W > H then
        lcd.flush_rows(0, 36, frame.header)
        lcd.flush_rows(36, H, frame.body)
    else
        lcd.flush()
    end
    flushed_frame, flushed_menu_top = page == "reader" and shown_frame or nil, top
    return page, rendered - started, mcu.ticks() - rendered
end

local function valid_option(value, default)
    return font_sizes[value] and value or default
end

function ui.start(saved, persist)
    if font_view then close_font_preview() end
    reader_bitmap.close(active_font)
    font_view = { local_page = 1 }
    fonts.load()
    saved = type(saved) == "table" and saved or {}
    local saved_font_size = saved.font_face == "hzfont"
        or saved.font_face == "reader_bitmap16" or saved.font_face == "chillbitmap16"
    local saved_rotation = math.tointeger(saved.rotation) or 0
    state = {
        saver_style = saved.saver_style == "clock" and "clock" or "wallpaper",
        font = valid_option(saved_font_size and saved.font, 1),
        font_face = "hzfont",
        reader_font = "hzfont",
        spacing = valid_option(saved.spacing, 2),
        rotation = saved_rotation >= 0 and saved_rotation < 4 and saved_rotation or 0,
        recent = books[saved.recent] and saved.recent or 1,
        recent_path = saved.recent_path,
        positions = type(saved.positions) == "table" and saved.positions or {},
        downloaded = type(saved.downloaded) == "table" and saved.downloaded or {},
        hidden_books = type(saved.hidden_books) == "table" and saved.hidden_books or {},
        pinned_books = type(saved.pinned_books) == "table" and saved.pinned_books or {},
    }
    -- Older firmware used the Chinese resource filename as the shelf and bookmark key.
    local old_path, new_path = "/luadb/我的物联网大学.txt", "/luadb/iot_university.txt"
    for _, entries in ipairs({state.positions, state.hidden_books}) do
        if entries[new_path] == nil then entries[new_path] = entries[old_path] end
        entries[old_path] = nil
    end
    if state.recent_path == old_path then state.recent_path = new_path end
    for i, path in ipairs(state.pinned_books) do
        if path == old_path then state.pinned_books[i] = new_path end
    end
    local font_key = saved.reader_font or state.reader_font
    local restored, source = fonts.open(font_key)
    if not restored and font_key ~= state.reader_font then
        font_key = state.reader_font
        restored, source = fonts.open(font_key)
    end
    state.reader_font = restored and font_key or nil
    active_font = restored and source or nil
    if state.recent_path then
        state.recent = 1
        for id, book in ipairs(books) do
            if book.path == state.recent_path then state.recent = id; break end
        end
    elseif books[state.recent] then
        state.recent_path = books[state.recent].path
    end
    saver_frame, idle_resume, last_activity = nil, nil, nil
    configure_rotation(state.rotation)
    store = persist
    menu_cache, tab_frames, flushed_frame = {}, {}, nil
    update_prompt, pending_update, update_painted_at = nil, nil, nil
    access, guest_files, guest_downloading = nil, nil, nil
    download_row, shelf = nil, {}
    shelf_start, chapter_start = 1, 1
    clock_text = format_clock(os.time())
    signal_bars, status_tick = 0, nil
    layout, reader_frames, prefetch_job = nil, {}, nil
    for _, book in ipairs(books) do
        if not book.local_book then book.hidden = state.hidden_books[book.path] == true end
        if book.preloaded then log.info("reader.books", book.title, #book.chapters) end
    end
    navigate("shelf")
    draw()
end

function ui.tap(x, y)
    if shutdown_prompt and not shutdown_prompt.visible then return end
    if shutdown_prompt or update_prompt or (shelf.dialog and page ~= "saver") then
        local area = hit_at(x, y)
        if not area then return end
        area.action()
        if shutdown_prompt or update_prompt then return draw_prompt() end
        return draw()
    end
    if page == "reader" and in_back_area(x, y) then
        navigate("shelf")
        log.info("reader.touch", "back to shelf")
        return draw()
    end
    local tab = tab_at(x, y)
    if tab then
        navigate(tab)
        return draw()
    end
    local area = hit_at(x, y)
    if not area and page == "reader" and menu and y < menu_top[menu] then
        menu = nil
        font_preview_job = nil
        return draw()
    end
    if not area then return end
    area.action(x, y)
    local applied = settings_changed_at and layout.font_setting == state.font and apply_pending_settings()
    local view, draw_ms, spi_ms = draw()
    if applied then log_applied_settings(applied) end
    return view, draw_ms, spi_ms
end

local function scroll_rows(start, total, visible, dy, row_height)
    local step = math.max(1, math.abs(dy) // row_height)
    local requested = start + (dy < 0 and step or -step)
    return math.max(1, math.min(requested, total - visible + 1))
end

local function scroll_directory(requested)
    if requested == chapter_start then return page, 0, 0 end
    chapter_start = requested
    if not shown_frame or shown_frame ~= flushed_frame or flushed_menu_top ~= menu_top.chapters then return draw() end
    local started = mcu.ticks()
    hits = {}
    draw_chapter_list(chapter_for_page(shown_index), true)
    local rendered = mcu.ticks()
    flush_chapter_list(chapter_list_top)
    return page, rendered - started, mcu.ticks() - rendered
end

function ui.gesture(x0, y0, x, y, tracking)
    local dx, dy = x - x0, y - y0
    local ax, ay = math.abs(dx), math.abs(dy)
    if shutdown_prompt or update_prompt or (shelf.dialog and page ~= "saver") then
        if not tracking and math.max(ax, ay) <= 24 then
            local area = hit_at(x0, y0)
            if area and area == hit_at(x, y) then return ui.tap(x0, y0) end
        end
        return
    end
    if page == "reader" and in_back_area(x0, y0) then
        local distance = math.max(ax, ay)
        if not tracking and (distance <= 24 or (distance <= 32 and in_back_area(x, y))) then
            return ui.tap(x0, y0)
        end
        return
    end
    if page == "reader" and menu == "chapters" then
        local total = #books[book_id].chapters
        if total > chapter_rows and (tracking == 3 or tracking ~= 2 and x0 >= W - 24 and y0 >= chapter_list_top) then
            if tracking == 1 and ay < 4 then return end
            local requested = chapter_bar(total, y)
            if tracking == 3 and requested == chapter_start then return end
            local view, drawn, flushed = scroll_directory(requested)
            return view, drawn, flushed, 3
        end
        if (y0 >= chapter_list_top or tracking == 2) and ay >= 30 and ay > ax then
            return scroll_directory(scroll_rows(chapter_start, total, chapter_rows, dy, chapter_row_height))
        end
    end
    if tracking then return end
    local reader_body = page == "reader" and not menu
    local tab = tab_at(x0, y0)
    if tab then
        if ax <= 32 and ay <= 32 and tab == tab_at(x, y, 4) then
            return ui.tap(x0, y0)
        end
        if y0 >= nav_top or math.max(ax, ay) <= 32 then return end
    end
    if page == "reader" and menu then
        if menu == "shortcuts" and ax >= 12 and ax > ay and in_progress_area(x0, y0) then
            seek_progress(x)
            return draw()
        end
        local area = hit_at(x0, y0)
        if area and math.max(ax, ay) <= 24 then
            if area == hit_at(x, y) then return ui.tap(x0, y0) end
            return
        end
    end
    local on_reader_text = reader_body and y0 >= reader_body_top and y0 < reader_touch_bottom
    local in_menu_area = on_reader_text and x0 >= page_flip_width and x0 < W - page_flip_width
    local swipe_distance = in_menu_area and 40 or 24
    if on_reader_text and ax >= swipe_distance and ax * 4 >= ay * 5 then
        set_page(page_index + (dx < 0 and 1 or -1))
        return draw()
    elseif in_menu_area and math.max(ax, ay) <= 32 then
        return ui.tap(x0, y0)
    elseif math.max(ax, ay) < (reader_body and 20 or 12) then
        return ui.tap(x0, y0)
    elseif page == "shelf" and y0 >= 32 and y0 < nav_top and ay >= 30 and ay > ax then
        shelf_start = scroll_rows(shelf_start, #shelf_books(), shelf_rows, dy, 71)
        return draw()
    end
end

local function refresh_status_bar()
    lcd.fill(0, 0, W, 32, false)
    top_bar()
    lcd.flush_rows(0, 32)
end

local function refresh_download(now, row, job)
    if not row or not job or row.job ~= job or job.progress == row.percent
        or row.painted_at and now - row.painted_at < 200 then return end
    local y = row.y
    row.percent, row.painted_at = job.progress, now
    lcd.fill(W - 96, y + 2, 76, 32, false)
    text_center(row.percent .. "%", W - 98, y, 80, 36, 16)
    lcd.flush_rows(y, y + 36)
end

function ui.reset_idle_timer()
    last_activity = nil
end

function ui.turn_by_key(step)
    if page ~= "reader" or menu or update_prompt or pending_update or shutdown_prompt then return end
    last_activity = mcu.ticks()
    local index = page_index + step
    if index < 1 or index > layout.total then return end
    set_page(index)
    draw()
end

function ui.update(now, touch_active, allow_saver)
    if shutdown_prompt then
        if not shutdown_prompt.visible and not touch_active then draw_prompt() end
        return
    end
    if page == "saver" then
        if not pending_update then
            if state.saver_style == "clock" then ui.refresh_clock() end
            return state.saver_style
        end
        ui.wake_saver()
    end
    if pending_update and not touch_active and (update_prompt or not reader_job) then
        local same_progress = update_prompt and update_prompt.stage == "progress"
            and pending_update.stage == "progress" and pending_update.percent ~= 100
        if not same_progress or now - update_painted_at >= 250 then
            update_prompt, pending_update = pending_update, nil
            draw_prompt()
        end
    end
    local busy = update_prompt or pending_update or guest_downloading or font_view.download
        or shelf.loading or (shelf.dialog and shelf.dialog.deleting)
        or reader_job or settings_changed_at
        or (page == "upload" and access and (access.pending or access.qr_pending))
        or (page == "catalog" and guest_files and guest_files.pending)
        or (page == "fonts" and ((font_view.platform and font_view.platform.pending)
            or (font_view.preview and font_view.preview.pending)))
    if not allow_saver then
        last_activity = nil
    elseif touch_active or busy or not last_activity or now < last_activity then
        last_activity = now
    elseif now - last_activity >= screensaver_idle_ms then
        saver_frame = load_saver_frame()
        if not saver_frame and state.saver_style == "wallpaper" then
            last_activity = now
            return
        end
        idle_resume = { page = page, menu = menu, rotation = rotation }
        keys.set_active(false)
        if rotation % 2 ~= 0 then configure_rotation(rotation - 1) end
        page, menu = "saver", nil
        network.set_page(page)
        if state.saver_style == "clock" then
            hits = {}
            target(0, 0, W, H, resume_page)
            if saver_frame then lcd.restore(saver_frame) else lcd.clear(false) end
            ui.refresh_clock(true)
        else
            draw()
        end
        saver_frame = nil
        lcd.set_low_refresh(true)
        log.info("reader.screensaver", "idle", idle_resume.page, state.saver_style, "LPM 1 Hz")
        return state.saver_style
    end
    if update_prompt then return end
    if shelf.loading and page == "book_loading" then
        if now - shelf.loading.tick >= 400 then
            shelf.loading.frame, shelf.loading.tick = (shelf.loading.frame + 1) % 4, now
            lcd.flush_rows(draw_book_loading_spinner())
        end
        return
    end
    if not touch_active then
        if page == "upload" and access and access.dirty then
            hits = {}
            lcd.fill(0, 32, W, nav_top - 32, false)
            views.upload(true)
            lcd.flush_rows(32, nav_top)
        elseif page == "catalog" and download_row and download_row.dialog == guest_files then
            refresh_download(now, download_row, guest_downloading)
        elseif page == "fonts" then
            refresh_download(now, font_view.progress_row, font_view.download)
        end
    end
    if status_tick and now >= status_tick and now - status_tick < 2000 then return end
    status_tick = now
    local current_time = format_clock(os.time())
    local csq = mobile and mobile.csq and mobile.csq() or 0
    local bars = csq >= 1 and csq <= 31 and math.min(4, (csq + 7) // 8) or 0
    if current_time ~= clock_text or bars ~= signal_bars then
        local clock_changed = current_time ~= clock_text
        clock_text, signal_bars = current_time, bars
        if page == "reader" then
            if clock_changed then draw() end
        else
            refresh_status_bar()
        end
    end
end

function ui.idle_wait_ms(now)
    if shutdown_prompt then return 200 end
    if page == "saver" then
        if state.saver_style == "clock" then return (60 - os.time() % 60) * 1000 end
        return nil
    end
    if update_prompt or pending_update or guest_downloading or font_view.download or shelf.loading
        or page == "upload" and access and (access.pending or access.qr_pending or access.dirty) then
        return 200
    end
    local status_due = (status_tick or now) + 2000
    local saver_due = (last_activity or now) + screensaver_idle_ms
    return math.max(1, math.min(2000, status_due - now, saver_due - now))
end

function ui.set_battery(percent)
    if percent == battery_percent then return end
    battery_percent = percent
    if not shutdown_prompt and not update_prompt and page and page ~= "saver" and page ~= "reader" then refresh_status_bar() end
end

return ui
