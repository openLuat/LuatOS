--[[
@module app_store_win
@summary 应用市场窗口，无状态设计，纯消息驱动
@version 1.0.4
@date 2026.04.14
@author 江访
@usage
本文件为应用市场窗口的UI实现，遵循无状态设计原则，核心功能为：

消息协议（订阅/发布）:
订阅: OPEN_APP_STORE_WIN              → 创建应用市场窗口
订阅: APP_STORE_LIST_UPDATED(apps, page_info) → 应用列表返回
订阅: APP_STORE_INSTALLED_UPDATED(new_installed) → 已安装列表更新
订阅: APP_STORE_PROGRESS(aid, percent, text) → 下载进度
订阅: APP_STORE_ACTION_DONE(aid, action, success) → 安装/卸载/更新完成
订阅: APP_STORE_ERROR(msg)            → 错误信息
订阅: APP_STORE_ICON_READY(aid, icon_path) → 图标下载完成

发布: APP_STORE_GET_LIST(category, sort, page, size, query) → 请求列表
发布: APP_STORE_SYNC_INSTALLED        → 同步已安装列表
发布: APP_STORE_INSTALL(aid, url, name, cat, sort)  → 安装应用
发布: APP_STORE_UNINSTALL(aid, cat, sort)            → 卸载应用
发布: APP_STORE_UPDATE(aid, url, name, cat, sort)    → 更新应用

1. 提供应用市场的用户界面，包括分类选择、排序、搜索、分页显示
2. 通过exapp模块获取应用列表和已安装应用信息
3. 处理用户操作（安装、卸载、更新应用）并发布相应消息
4. 订阅exapp模块的消息更新UI状态

本文件不维护任何应用数据状态，所有数据实时从exapp模块查询。
所有用户操作通过发布以下消息触发：
1. APP_STORE_GET_LIST  - 请求获取应用列表（携带category, sort, page, size, query）
2. APP_STORE_INSTALL   - 安装应用
3. APP_STORE_UNINSTALL - 卸载应用
4. APP_STORE_UPDATE    - 更新应用

订阅的消息包括：
1. APP_STORE_LIST_UPDATED      - 应用列表更新
2. APP_STORE_INSTALLED_UPDATED - 已安装应用更新
3. APP_STORE_PROGRESS          - 下载安装进度
4. APP_STORE_ACTION_DONE       - 应用操作完成
5. APP_STORE_ERROR             - 错误信息
6. APP_STORE_ICON_READY        - 图标下载完成

设计原则：
1. 无状态设计
2. 纯查询模式
3. 消息驱动
4. 及时刷新
]]
-- All variable and function names now use full readable names.
-- Layout variables defined in calc_layout().
-- Message callbacks: on_list_updated, on_installed_updated, on_progress, on_action_done, on_error, on_icon_ready
-- Containers: main_container, app_content_area, app_grid
-- State: current_category, current_sort, current_page, total_pages, has_more, current_query

--[[屏幕 / 内容区尺寸

宽屏有左栏时，screen_w 会被收窄成右侧内容区宽度（见 calc_layout），本文件所有几何都基于它。
写成**文件级 local** 而不是每次直接读全局，是为了让 calc_layout、create_ui 与各弹窗
共用同一个值（改动前它们都是各自直读全局 screen_w）。]]
local screen_w, screen_h = 480, 800

local window_id = nil
local main_container = nil
local search_input = nil
local search_keyboard = nil
local sort_select = nil
local category_buttons = {}
local current_category = "全部"
local current_sort = "total_download_desc"
local app_content_area = nil
local app_grid = nil
local page_label = nil
local prev_button = nil
local next_button = nil
local status_card = nil
local status_label = nil
local listing_pending = false

-- 布局参数
local top_height, sort_height, sidebar_width, available_area_height, pagination_bar_height, grid_area_height = 0, 0, 0, 0, 0, 0
local sort_bar_width = 0
local app_content_width, app_content_height = 0, 0
local app_grid_width, app_grid_height = 0, 0
local page_bar_width = 0
local sort_by = 0

-- theme 提前到布局参数之前 require：下面的字号/尺寸常量在模块加载期就要用它
local theme = require "ui_theme"

-- 主题令牌动态代理：换主题后自动取到新色值
-- （写成 local X = theme.C.y 会在 require 时固化，换肤不生效）
local CLR = theme.live()

local grid_margin = 8
local card_width, card_height = 0, 0
local grid_columns = 1
local icon_size = 0
local title_font_size = 0
local description_font_size = 0
local button_font_size = theme.fs("label")   -- 原为手算 math.floor(16 * density)
local info_font_size = 0
local max_description_lines = 2 -- 描述最大行数，动态计算

-- 按钮自适应参数
local card_button_height = theme.dp(32)      -- 原为手算 math.floor(32 * density)
local card_button_bottom_margin = 8
local current_page = 1
local total_pages = 0
local page_limit = 10
local has_more = false
local current_query = ""
local request_category = current_category  -- 最后一次请求的分类，用于过滤过期响应

-- 只保存UI状态，不保存业务数据
local local_installed_info = {}

-- 使用颜色
-- TabOS 深色玻璃态调色板（原浅色常量 → 主题令牌）
-- （theme 已在文件上方提前 require，此处不再重复）

local categories = { "全部", "已安装", "通信", "工具", "游戏", "工业", "健康" }
local pending_icon_updates = {}

-- 进度对话框相关
local progress_dialog = nil
local progress_bar = nil
local progress_label = nil

-------------------------------------------------------------------------------
-- 布局计算
------------------------------------------------------------------------------
local function calc_layout()
    --[[先同步物理尺寸（含旋转），再收窄到内容区：
    宽屏有左栏时本页只占右侧，窄屏 content_fit 原样返回。
    收窄后，下方所有基于 screen_w 的比例式几何自动重新自适应。]]
    screen_w, screen_h = _G.screen_w or screen_w, _G.screen_h or screen_h
    screen_w, screen_h = theme.content_fit(screen_w, screen_h)

    -- 框架布局：从模板线性缩放
    -- 竖屏模板 480x854: top=68, sort=51, side=96, pagination_bar_height=55
    -- 横屏模板 854x480: top=38, sort=28, side=136, pagination_bar_height=40
    if is_landscape then
        local sy = screen_h / 480
        sort_height = math.max(36, math.floor(36 * sy))
        sidebar_width = math.floor(136 * screen_w / 854)
        pagination_bar_height = math.max(28, math.floor(40 * sy))
    else
        local sy = screen_h / 854
        sort_height = math.max(42, math.floor(42 * sy))
        sidebar_width = math.floor(96 * screen_w / 480)
        pagination_bar_height = math.floor(55 * sy)
    end
    sidebar_width = math.max(64, math.min(260, sidebar_width))
    sort_height = math.max(26, sort_height)
    pagination_bar_height = math.max(28, math.min(60, pagination_bar_height))

    -- 字体大小：按屏宽高缩放，下限 theme.FONT_MIN
    local bf = math.floor(screen_h / 40 * _G.density_scale)
    bf = math.max(theme.FONT_MIN, math.min(math.floor(24 * _G.density_scale), bf))
    title_font_size = math.max(theme.FS.caption, math.min(math.floor(26 * _G.density_scale), bf))
    description_font_size = math.max(theme.FONT_MIN,
        math.min(math.floor(22 * _G.density_scale), bf - math.floor(2 * _G.density_scale)))
    button_font_size = math.max(theme.FONT_MIN,
        math.min(math.floor(20 * _G.density_scale), bf - math.floor(2 * _G.density_scale)))
    info_font_size = button_font_size

    -- 图标大小
    if is_landscape then
        icon_size = math.max(math.floor(40 * _G.density_scale),
            math.min(math.floor(70 * _G.density_scale), math.floor(screen_h / 16 * _G.density_scale)))
    else
        icon_size = math.max(math.floor(40 * _G.density_scale),
            math.min(math.floor(70 * _G.density_scale), math.floor(screen_h / 14 * _G.density_scale)))
    end

    -- 区域尺寸
    top_height = theme.dp(56) + 2 * theme.page_margin()
    available_area_height = screen_h - top_height - sort_height
    grid_area_height = available_area_height - pagination_bar_height - grid_margin * 2

    sort_bar_width = screen_w
    app_content_width = screen_w - sidebar_width
    app_content_height = available_area_height
    app_grid_width = app_content_width - 2 * grid_margin
    app_grid_height = grid_area_height
    page_bar_width = app_content_width

    -- 网格列数（动态计算，最小卡片宽度乘以 density_scale 适配高密度屏）
    local mcw
    if is_landscape then
        mcw = math.max(math.floor(150 * _G.density_scale), math.floor(screen_w * 0.18 * _G.density_scale))
    else
        mcw = math.max(math.floor(150 * _G.density_scale), math.floor(screen_w * 0.30 * _G.density_scale))
    end
    mcw = math.max(math.floor(150 * _G.density_scale), math.min(math.floor(280 * _G.density_scale), mcw))

    grid_columns = math.max(1, math.floor(app_grid_width / mcw))

    -- 网格列数上限（原 screen_w < 480 的 2 列档随小屏支持一并移除，最低支持 480 宽）
    if screen_w < 720 then
        grid_columns = math.min(3, grid_columns)
    elseif screen_w < 1800 then
        grid_columns = math.min(4, grid_columns)
    else
        grid_columns = math.min(5, grid_columns)
    end

    if screen_w <= 480 and not is_landscape then
        grid_columns = 1
    end

    card_width = math.floor((app_grid_width - (grid_columns + 1) * grid_margin) / grid_columns)

    -- 卡片按钮高度
    card_button_height = math.max(math.floor(36 * _G.density_scale),
        math.min(math.floor(50 * _G.density_scale), math.floor(screen_h / 18 * _G.density_scale)))

    -- 卡片高度与描述行数
    local tlh = title_font_size + 4
    local ilh = info_font_size + 4
    local dlh = description_font_size + 4
    local desc_lines = 2

    local vpe = 12
    local bch = math.max(icon_size, tlh + ilh) + card_button_height + card_button_bottom_margin +
        vpe
    local ahd = grid_area_height - bch - grid_margin * 2

    if ahd >= dlh * 2 then
        desc_lines = 2
    elseif ahd >= dlh then
        desc_lines = 1
    else
        desc_lines = 0
    end

    local dh = description_font_size * desc_lines + (desc_lines > 0 and 8 or 0)
    card_height = math.floor(bch + dh)

    -- 确保卡片高度足够容纳内部布局：描述 + 间距 + 按钮
    local ioy = 15 + title_font_size + 6
    local dsy = ioy + info_font_size + 8
    local rh = dsy + dh + 4 + card_button_height + card_button_bottom_margin
    card_height = math.max(card_height, math.floor(rh))

    local rpp = math.max(1, math.floor(grid_area_height / (card_height + grid_margin)))
    page_limit = grid_columns * rpp

    max_description_lines = desc_lines

end

local function update_page_label()
    if not page_label then return end
    local text = tostring(current_page)
    if total_pages > 0 then
        text = text .. "/" .. total_pages
    else
        text = text .. "/?"
    end
    page_label:set_text(text)
end

-------------------------------------------------------------------------------
-- 进度对话框
-------------------------------------------------------------------------------
local function close_progress_dialog()
    if progress_dialog then
        progress_dialog:destroy()
        progress_dialog = nil
        progress_bar = nil
        progress_label = nil
    end
end

local function show_progress_dialog(app_name)
    close_progress_dialog()
    --[[遮罩必须盖满整屏。

    本页的 screen_w/screen_h 已被 content_fit 收窄为「内容区」尺寸（宽屏下比整屏少一条左栏），
    而遮罩是挂在 airui.screen 上、坐标从 (0,0) 开始的 —— 用收窄后的宽度当遮罩尺寸，
    右侧就会漏出一条左栏宽度的区域没被遮住（用户报「下载应用的遮罩不是全屏」）。
    这里取全局的全屏尺寸，弹窗也随整屏居中。]]
    local full_w = _G.screen_w or screen_w
    local full_h = _G.screen_h or screen_h
    local msk = airui.container({
        parent = airui.screen,
        x = 0,
        y = 0,
        w = full_w,
        h = full_h,
        color = theme.C.black,
        color_opacity = 180,
    })
    local dlw = math.min(400, full_w - 80)
    local dlh = 160
    local dlx = (full_w - dlw) / 2
    local dly = (full_h - dlh) / 2
    local dlg = airui.container({
        parent = msk,
        x = dlx,
        y = dly,
        w = dlw,
        h = dlh,
        color = CLR.dialog,
        radius = theme.r("lg"),
        border_width = 1,
        border_color = CLR.line_soft
    })
    airui.label({
        parent = dlg,
        x = 20,
        y = 20,
        w = dlw - 40,
        h = 30,
        text = "正在安装 " .. (app_name or ""),
        font_size = title_font_size,
        color = CLR.t1,
        align = airui.TEXT_ALIGN_CENTER
    })
    local bar = airui.bar({
        parent = dlg,
        x = 20,
        y = 70,
        w = dlw - 40,
        h = 20,
        min = 0,
        max = 100,
        value = 0,
        bg_color = CLR.line_soft,
        indicator_color = CLR.primary,
        radius = theme.r("sm")
    })
    local tl = airui.label({
        parent = dlg,
        x = 20,
        y = 105,
        w = dlw - 40,
        h = 24,
        text = "准备下载...",
        font_size = description_font_size,
        color = CLR.t2,
        align = airui.TEXT_ALIGN_CENTER
    })
    progress_dialog = msk
    progress_bar = bar
    progress_label = tl
end

local function show_status_toast(action, app_name)
    local msg = ""
    if action == "install" then
        msg = (app_name or "应用") .. " 安装完成"
    elseif action == "uninstall" then
        msg = (app_name or "应用") .. " 卸载完成"
    elseif action == "update" then
        msg = (app_name or "应用") .. " 更新完成"
    else
        msg = "操作完成"
    end
    local toast_msg = airui.msgbox({
        w = math.min(400, screen_w - 80),
        h = math.floor(screen_h * 0.25),
        style = { text_font_size = button_font_size },
        title = "提示",
        text = msg,
        buttons = { "确定" },
        timeout = 1000,
        on_action = function(self, btn_label)
            if btn_label == "确定" then
                self:hide()
            end
            self:destroy()
        end
    })
    toast_msg:show()
end

-------------------------------------------------------------------------------
-- 图标更新
-------------------------------------------------------------------------------
local function on_icon_ready(app_id, icon_path)
    local entry = pending_icon_updates[app_id]
    if entry and entry.image_component then
        entry.image_component:set_src(icon_path)
    end
    pending_icon_updates[app_id] = nil
end

-------------------------------------------------------------------------------
-- UI 创建（顶部栏、排序栏、分类侧边栏、内容区、分页栏）
-------------------------------------------------------------------------------
local function create_ui()
main_container = theme.page_bg(airui.screen, screen_w, screen_h)

    local page_pad = theme.page_margin()
    local bar_w = screen_w - 2 * page_pad
    local tb = theme.header(main_container, {
        x = page_pad, y = page_pad, w = bar_w, title = "应用市场",
        on_back = function() if window_id then exwin.close(window_id) end end,
        title_px = theme.fs("h3"), right_w = math.floor(bar_w * 0.55),
    })
    local tih = theme.dp(36)
    local tiy = math.floor((theme.dp(56) - tih) / 2)
    local tir = math.floor(tih / 2)
    local search_btn_w = theme.dp(60)
    local search_x = math.floor(bar_w * 0.48)
    local sbwe = bar_w - search_x - search_btn_w - theme.dp(18)
    local sbhe = tih
    local sbg = theme.card(tb, {
        x = search_x, y = tiy, w = sbwe, h = sbhe, radius = theme.R.sm,
        color = theme.C.panel_hi, opa = theme.OPA.fill, border = theme.C.stroke,
    })
    -- 搜索框内容跟踪变量（避免焦点切换后 get_text 回滚到旧值）
    local search_text = ""
    local function sync_search_text()
        local t = (search_input and search_input:get_text()) or ""
        search_text = t
    end
    local function publish_get_list()
        sync_search_text()
        current_query = search_text
        request_category = current_category  -- 记录请求分类，用于过滤过期响应
        listing_pending = true
        if status_label then status_label:set_text("正在加载应用列表...") end
        if status_card then status_card:set_hidden(false) end
        sys.publish("APP_STORE_GET_LIST", current_category, current_sort, current_page, page_limit, current_query)
    end

    --[[键盘要显式挂到本页主容器上（默认会挂到屏幕根对象）。
    本页的 screen_w 已被 content_fit 收窄成内容区宽，挂在屏幕根上会变成
    「整屏底部居中」，与页面内容区错开一截；更麻烦的是它不随页面容器一起
    销毁，页面切走后键盘会留在屏幕上。配色走 theme.keyboard，跟随主题。]]
    --[[键盘统一规范（与 wifi 密码键盘一致）：
        parent 必须是「宽 = 内容区宽」的本页根容器 —— 拼音候选栏与输入预览框
        都由 C 侧建在键盘的父对象上、宽度取父宽的 100%（整屏宽就会左右超出键盘）；
        挂在屏幕根上还会变成「整屏底部居中」，与内容区错开且不随页面销毁。
        y 固定 0（相对父容器底部居中），高度统一 dp(200)，全部带 preview 输入预览条。]]
    search_keyboard = theme.keyboard({
        parent = main_container,
        x = 0, y = 0,
        w = screen_w, h = math.floor(200 * _G.density_scale),
        mode = "text",
        auto_hide = true,
        preview = true,
        on_commit = function(self)
            sync_search_text()
            self:hide()
        end,
    })
    search_input = theme.input({
        parent = sbg,
        x = 8,
        y = 2,
        w = sbwe - 16,
        h = sbhe - 4,
        placeholder = "搜索应用...",
        font_size = button_font_size,
        color = CLR.t1,
        keyboard = search_keyboard
    })
    airui.button({
        parent = tb,
        x = search_x + sbwe + theme.dp(5),
        y = tiy,
        w = search_btn_w,
        h = tih,
        text = "搜索",
        font_size = button_font_size,
        style = { bg_color = CLR.primary, pressed_bg_color = CLR.primary_deep, text_color = CLR.white, radius = tir, border_width = 0, pad = 4 },
        on_click = function()
            if search_keyboard then search_keyboard:hide() end
            current_page = 1
            publish_get_list()
        end
    })

    -- 排序栏
    local srb = airui.container({
        parent = main_container,
        x = 0,
        y = top_height,
        w = sort_bar_width,
        h = sort_height,
        color = CLR.surface, color_opacity = theme.OPA.glass, border_color = CLR.stroke, border_width = 1
    })
    local stbh = math.min(theme.dp(is_landscape and 30 or 32), sort_height - theme.dp(8))
    local stbr = math.floor(stbh / 2)
    sort_by = math.floor((sort_height - stbh) / 2)
    local sddx = math.floor(12 * _G.density_scale)
    local sort_dd_max = math.max(150, math.floor(150 * _G.density_scale))
    local sddw = math.min(sort_dd_max, math.floor((screen_w - sddx - 90) * 0.65))
    local srfx = sddx + sddw + 20
    if srfx + 70 > screen_w then
        sddw = math.floor(screen_w - sddx - 90)
        srfx = sddx + sddw + 10
    end
    sort_select = airui.dropdown({
        parent = srb,
        x = sddx,
        y = sort_by,
        w = sddw,
        h = stbh,
        options = { "推荐", "上传时间(旧)", "上传时间(新)", "热度", "下载量", "更新优先" },
        default_index = 0,
        font = "hzfont",
        font_size = math.max(theme.FONT_MIN, math.min(theme.fs("label"), stbh - theme.dp(10))),
        style = { bg_color = CLR.panel, border_color = CLR.line_soft, radius = stbr },
        on_change = function(self, idx, option_value)
            local sort_map = { "total_download_desc", "upload_time_asc", "upload_time_desc", "weekly_download_desc", "total_download_desc", "update_time_desc" }
            current_sort = sort_map[idx + 1] or "total_download_desc"
            current_page = 1
            publish_get_list()
        end
    })
    airui.button({
        parent = srb,
        x = math.max(srfx, screen_w - 78),
        y = sort_by,
        w = math.min(math.max(70, math.floor(button_font_size * 3)), screen_w - math.max(srfx, screen_w - 78) - 4),
        h = stbh,
        text = "刷新",
        font_size = button_font_size,
        style = { bg_color = CLR.line_soft, pressed_bg_color = CLR.line_soft, text_color = CLR.t1, radius = stbr, border_width = 1, border_color = CLR.line_soft },
        on_click = function()
            current_page = 1
            publish_get_list()
        end
    })

    -- 分类侧边栏
    local csb = airui.container({
        parent = main_container,
        x = 0,
        y = top_height + sort_height,
        w = sidebar_width,
        h = available_area_height,
        color = CLR.surface, color_opacity = theme.OPA.glass, border_color = CLR.stroke, border_width = 1
    })
    local cy = 16
    local cth = math.max(36, math.min(50, math.floor(screen_h / 20)))
    local ctr = math.min(24, math.floor(cth / 2))
    local ctw = sidebar_width - 20
    for i, cat in ipairs(categories) do
        local btn = airui.button({
            parent = csb,
            x = 10,
            y = cy,
            w = ctw,
            h = cth,
            text = cat,
            font_size = button_font_size,
            style = {
                bg_color = (cat == current_category) and CLR.primary or CLR.panel,
                pressed_bg_color = CLR.primary_deep,
                text_color = (cat == current_category) and CLR.white or CLR.t1,
                radius = ctr,
                border_width = 1,
                border_color = CLR.line_soft,
                pad = 0
            },
            on_click = function()
                if current_category == cat then return end
                current_category = cat
                for cat_idx, button_obj in ipairs(category_buttons) do
                    local is_active = (categories[cat_idx] == cat)
                    button_obj:set_style({
                        bg_color = is_active and CLR.primary or CLR.panel,
                        text_color = is_active and CLR.white or CLR.t1
                    })
                end
                current_page = 1
                -- 立即清空旧数据，避免切换标签时短暂显示上一分类的残留内容
                total_pages = 0
                has_more = false
                update_page_label()
                if app_grid then app_grid:destroy(); app_grid = nil end
                publish_get_list()
            end
        })
        category_buttons[i] = btn
        cy = cy + cth + 8
    end

    -- 右侧内容区
    app_content_area = airui.container({
        parent = main_container,
        x = sidebar_width,
        y = top_height + sort_height,
        w = app_content_width,
        h = app_content_height - pagination_bar_height,
        color = CLR.surface, color_opacity = 0,
        scrollable = true,
    })
    app_grid = airui.container({
        parent = app_content_area,
        x = grid_margin,
        y = grid_margin,
        w = app_grid_width,
        h = app_grid_height,
        color = CLR.surface, color_opacity = 0
    })
    status_card = theme.box(app_content_area, {
        x = grid_margin, y = grid_margin, w = app_grid_width, h = app_grid_height,
        color = CLR.surface, opa = theme.OPA.glass_hi, border = CLR.stroke_soft,
    })
    status_label = theme.label(status_card, {
        x = theme.dp(12), y = math.floor(app_grid_height * .42),
        w = app_grid_width - theme.dp(24), h = theme.dp(38),
        text = "正在加载应用列表...", px_size = theme.fs("label"),
        color = CLR.t2, align = airui.TEXT_ALIGN_CENTER,
    })
    theme.button(status_card, {
        x = math.floor((app_grid_width - theme.dp(112)) / 2),
        y = math.floor(app_grid_height * .42) + theme.dp(42),
        w = theme.dp(112), h = theme.dp(38), text = "重新加载",
        on_click = publish_get_list,
    })
    status_card:set_hidden(true)

    -- 分页栏
    local pbhe = pagination_bar_height
    local pgb = airui.container({
        parent = main_container,
        x = sidebar_width,
        y = screen_h - pagination_bar_height,
        w = screen_w - sidebar_width,
        h = pagination_bar_height,
        color = CLR.surface, color_opacity = theme.OPA.glass, border_color = CLR.stroke, border_width = 1
    })
    local pag_btn_w = math.max(70, math.floor(button_font_size * 3))
    local pvx = 16
    local pvw = pag_btn_w
    local nxw = pag_btn_w
    local nxx = page_bar_width - pag_btn_w - 16
    local lx = pvx + pvw + 4

    local pnbh = math.max(28, math.min(40, math.floor(pagination_bar_height * 0.8)))
    local pnby = math.floor((pagination_bar_height - pnbh) / 2)
    local pnr = math.floor(pnbh / 2)

    prev_button = airui.button({
        parent = pgb,
        x = pvx,
        y = pnby,
        w = pvw,
        h = pnbh,
        text = "上一页",
        font_size = math.max(theme.FONT_MIN, button_font_size - math.floor(4 * _G.density_scale)),
        style = { bg_color = CLR.primary, pressed_bg_color = CLR.primary_deep, text_color = CLR.white, radius = pnr, border_width = 0 },
        on_click = function()
            if current_page > 1 then
                current_page = current_page - 1
                publish_get_list()
                update_page_label()
            end
        end
    })
    next_button = airui.button({
        parent = pgb,
        x = nxx,
        y = pnby,
        w = nxw,
        h = pnbh,
        text = "下一页",
        font_size = math.max(theme.FONT_MIN, button_font_size - math.floor(4 * _G.density_scale)),
        style = { bg_color = CLR.primary, pressed_bg_color = CLR.primary_deep, text_color = CLR.white, radius = pnr, border_width = 0 },
        on_click = function()
            if has_more then
                current_page = current_page + 1
                publish_get_list()
                update_page_label()
            end
        end
    })
    page_label = airui.label({
        parent = pgb,
        x = lx,
        y = math.floor((pagination_bar_height - 30) / 2),
        w = screen_w - sidebar_width - nxw * 2 - 40,
        h = 30,
        text = "1/?",
        font_size = button_font_size,
        color = CLR.t2,
        align = airui.TEXT_ALIGN_CENTER
    })
end

-------------------------------------------------------------------------------
-- 渲染应用卡片（新布局：名称 → 信息行 → 描述 → 按钮）
-------------------------------------------------------------------------------
local function render_apps(apps, has_more_pages)
    listing_pending = false
    if status_card then status_card:set_hidden(true) end
    has_more = has_more_pages
    update_page_label()

    if app_grid then app_grid:destroy() end

    -- 空列表时显示提示（避免切换分类后残留旧数据）
    if #apps == 0 then
        app_grid = airui.container({
            parent = app_content_area,
            x = grid_margin,
            y = grid_margin,
            w = app_grid_width,
            h = grid_area_height,
            color = CLR.surface, color_opacity = 0
        })
        local empty_text = (current_category == "已安装") and "暂未安装应用" or "暂无应用"
        airui.label({
            parent = app_grid,
            x = 0, y = math.floor(grid_area_height / 2) - 30,
            w = app_grid_width, h = 60,
            text = empty_text,
            font_size = 18,
            color = CLR.t2,
            align = airui.TEXT_ALIGN_CENTER
        })
        update_page_label()
        return
    end

    local row_count = math.ceil(#apps / grid_columns)
    local needed_grid_height = math.max(grid_area_height, row_count * (card_height + grid_margin) + grid_margin + 10)
    app_grid = airui.container({
        parent = app_content_area,
        x = grid_margin,
        y = grid_margin,
        w = app_grid_width,
        h = needed_grid_height,
        color = CLR.surface, color_opacity = 0
    })

    local ia = exapp.list_installed()
    local bh = card_button_height
    local bbm = card_button_bottom_margin
    local by = card_height - bh - bbm

    for idx, app in ipairs(apps) do
        local installed_flag = local_installed_info[tostring(app.aid)]
        if installed_flag then app.installed = true end

        local col = (idx - 1) % grid_columns
        local row = math.floor((idx - 1) / grid_columns)
        local x = col * (card_width + grid_margin) + grid_margin
        local y = row * (card_height + grid_margin) + grid_margin

        local card = airui.container({
            parent = app_grid,
            x = x,
            y = y,
            w = card_width,
            h = card_height,
            color = theme.C.surface, color_opacity = theme.OPA.glass,
            border_color = theme.C.stroke, border_width = 1,
            radius = theme.r("lg"),
            border_width = 1,
            border_color = CLR.line_soft
        })

        -- 图标
        local isc = "/luadb/img.png"
        if app.icon_path and io.exists(app.icon_path) then
            isc = app.icon_path
        end

        airui.image({
            parent = card, x = 12, y = 12, w = icon_size, h = icon_size, src = isc
        })

        -- 应用名称
        local ny = 15
        airui.label({
            parent = card,
            x = icon_size + 20,
            y = ny,
            w = card_width - icon_size - 28,
            h = title_font_size + 4,
            text = app.title or app.name or "未知",
            font_size = title_font_size,
            color = CLR.t1
        })

        -- 信息行：大小和下载量（格式：XXKB | 下载 xx次）
        local ioy = ny + title_font_size + 6
        local osz = tonumber(app.origin_size_kb) or 0
        local szt = (osz > 0) and (math.floor(osz) .. "KB") or "未知"
        local tdl = tonumber(app.total_downloads) or 0
        local dlt = (tdl > 0) and tostring(math.floor(tdl)) or "0"
        -- 原格式用了 "↓"(U+2193)，内置字库不含该字形，改成文字"下载"
        local ift = string.format("%s | 下载 %s次", szt, dlt)
        airui.label({
            parent = card,
            x = icon_size + 20,
            y = ioy,
            w = card_width - icon_size - 28,
            h = info_font_size + 4,
            text = ift,
            font_size = info_font_size,
            color = CLR.t2
        })

        -- 应用描述（动态行数）
        if max_description_lines > 0 then
            local dsy = ioy + info_font_size + 8
            local dh = description_font_size * max_description_lines + (max_description_lines > 0 and 8 or 0)
            airui.label({
                parent = card,
                x = 12,
                y = dsy,
                w = card_width - 24,
                h = dh,
                text = app.desc or "",
                font_size = description_font_size,
                color = CLR.t2
            })
        end

        -- 按钮（安装/更新/卸载）
        if app.installed then
            if app.has_update then
                local bw = math.min(70, (card_width - 36) / 2)
                airui.button({
                    parent = card,
                    x = 12,
                    y = by,
                    w = bw,
                    h = bh,
                    text = "更新",
                    font_size = button_font_size,
                    style = { bg_color = CLR.primary, pressed_bg_color = CLR.primary_deep, text_color = CLR.white, radius = theme.r("lg"), border_width = 0 },
                    on_click = function()
                        local msg_box = airui.msgbox({
                            w = math.min(math.floor(screen_w * 0.78), screen_w - 20),
                            h = math.max(math.floor(screen_h * 0.28), 120),
                            style = { text_font_size = button_font_size },
                            title = "确认更新",
                            text = "是否更新应用 " .. (app.title or app.name) .. "？",
                            buttons = { "确定", "取消" },
                            on_action = function(self, btn_label)
                                if btn_label == "确定" then
                                    show_progress_dialog(app.title or app.name)
                                    sys.publish("APP_STORE_UPDATE", tostring(app.aid), app.url, app.title or app.name, current_category, current_sort)
                                end
                                self:hide()
                            end
                        })
                        msg_box:show()
                    end
                })
                airui.button({
                    parent = card,
                    x = 12 + bw + 12,
                    y = by,
                    w = bw,
                    h = bh,
                    text = "卸载",
                    font_size = button_font_size,
                    style = { bg_color = CLR.rose, pressed_bg_color = CLR.rose, text_color = CLR.white, radius = theme.r("lg"), border_width = 0 },
                    on_click = function()
                        local msg_box = airui.msgbox({
                            w = math.min(math.floor(screen_w * 0.78), screen_w - 20),
                            h = math.max(math.floor(screen_h * 0.28), 120),
                            style = { text_font_size = button_font_size },
                            title = "确认卸载",
                            text = "是否卸载应用 " .. (app.title or app.name) .. "？",
                            buttons = { "确定", "取消" },
                            on_action = function(self, btn_label)
                                if btn_label == "确定" then
                                    sys.publish("APP_STORE_UNINSTALL", tostring(app.aid), current_category, current_sort)
                                end
                                self:hide()
                            end
                        })
                        msg_box:show()
                    end
                })
            else
                local bw = math.min(80, card_width - 24)
                airui.button({
                    parent = card,
                    x = 12,
                    y = by,
                    w = bw,
                    h = bh,
                    text = "卸载",
                    font_size = button_font_size,
                    style = { bg_color = CLR.rose, pressed_bg_color = CLR.rose, text_color = CLR.white, radius = theme.r("lg"), border_width = 0 },
                    on_click = function()
                        local msg_box = airui.msgbox({
                            w = math.min(math.floor(screen_w * 0.78), screen_w - 20),
                            h = math.max(math.floor(screen_h * 0.28), 120),
                            style = { text_font_size = button_font_size },
                            title = "确认卸载",
                            text = "是否卸载应用 " .. (app.title or app.name) .. "？",
                            buttons = { "确定", "取消" },
                            on_action = function(self, btn_label)
                                if btn_label == "确定" then
                                    sys.publish("APP_STORE_UNINSTALL", tostring(app.aid), current_category, current_sort)
                                end
                                self:hide()
                            end
                        })
                        msg_box:show()
                    end
                })
            end
        else
            local bw = math.min(80, card_width - 24)
            airui.button({
                parent = card,
                x = 12,
                y = by,
                w = bw,
                h = bh,
                text = "安装",
                font_size = button_font_size,
                style = { bg_color = CLR.primary, pressed_bg_color = CLR.primary_deep, text_color = CLR.white, radius = theme.r("lg"), border_width = 0 },
                on_click = function()
                    local msg_box = airui.msgbox({
                        w = math.min(400, screen_w - 80),
                        h = math.floor(screen_h * 0.28),
                        style = { text_font_size = button_font_size },
                        title ="确认安装",
                        text = "是否安装应用 " .. (app.title or app.name) .. "？",
                        buttons = { "确定", "取消" },
                        on_action = function(self, btn_label)
                            if btn_label == "确定" then
                                show_progress_dialog(app.title or app.name)
                                sys.publish("APP_STORE_INSTALL", tostring(app.aid), app.url, app.title or app.name, current_category, current_sort)
                            end
                            self:hide()
                        end
                    })
                    msg_box:show()
                end
            })
        end
    end
end

-------------------------------------------------------------------------------
-- 消息回调
-------------------------------------------------------------------------------
local function on_installed_updated(new_installed)
    for app_id_str, _ in pairs(new_installed) do
        local_installed_info[app_id_str] = true
    end
end

local function on_list_updated(apps, page_info)
    if request_category ~= current_category then return end
    local hn = false
    local tn = current_page
    local tl = 0
    if type(page_info) == "table" then
        if type(page_info.page) == 'number' then
            current_page = page_info.page
        end
        if type(page_info.total_pages) == 'number' then
            tn = page_info.total_pages
        elseif type(page_info.total_pages) == 'number' then
            tn = page_info.total_pages
        end
        if type(page_info.total) == 'number' then
            tl = page_info.total
        end
        if page_info.has_more ~= nil then
            hn = (page_info.has_more == true)
        else
            hn = (current_page < tn)
        end
    end

    has_more = hn
    if type(tn) ~= "number" then
        tn = 1
    end
    total_pages = math.max(tn, 1)
    update_page_label()

    local ia = exapp.list_installed()

    for _, app in ipairs(apps) do
        local app_id_str = tostring(app.aid)
        local cached_status = local_installed_info[app_id_str]
        if cached_status ~= nil then
            app.installed = cached_status
            if cached_status and ia[app_id_str] then
                local info = ia[app_id_str]
                if info and info.path then
                    app.path = info.path
                    app.icon_path = info.icon_path
                end
            end
        else
            if ia[app_id_str] then
                app.installed = true
                local info = ia[app_id_str]
                if info and info.path then
                    app.path = info.path
                    app.icon_path = info.icon_path
                end
            else
                app.installed = false
            end
        end
    end
    if current_category == "已安装" then
        local filtered = {}
        for _, app in ipairs(apps) do
            if app.installed then
                table.insert(filtered, app)
            end
        end
        if #filtered == 0 then
            -- 区分真空中与过期响应：原始apps非空但全部未安装 = 来自"全部"分类的过期HTTP响应
            if #apps > 0 then
                return  -- 丢弃过期响应
            end
            render_apps({}, false)
            return
        end
        apps = filtered
        -- 以实际已安装数量计算分页，而非服务端返回的 total
        local ia = exapp.list_installed()
        local installed_cnt = 0
        for _ in pairs(ia) do installed_cnt = installed_cnt + 1 end
        total_pages = math.max(1, math.ceil(installed_cnt / page_limit))
        has_more = (current_page < total_pages)
    end
    render_apps(apps, has_more)
end

local function on_progress(app_id, download_percent, status_text)
    if progress_bar and progress_label then
        progress_bar:set_value(download_percent)
        progress_label:set_text(status_text or string.format("下载进度 %d%%", download_percent))
        if download_percent >= 100 then
            progress_label:set_text("解压完成，请稍候...")
        end
    end
end

local function on_action_done(app_id, action, success)
    close_progress_dialog()

    if success then
        local app_name = nil
        local ia = exapp.list_installed()
        if ia[app_id] then
            app_name = ia[app_id].cn_name or ia[app_id].name
        end

        local apps, more = exapp.get_current_list()
        if apps then
            local app_index = nil
            for i, app in ipairs(apps) do
                if tostring(app.aid) == app_id then
                    app_index = i
                    break
                end
            end

            if app_index then
                if action == "install" then
                    apps[app_index].installed = true
                    apps[app_index].has_update = false
                elseif action == "update" then
                    apps[app_index].has_update = false
                    apps[app_index].installed = true
                elseif action == "uninstall" then
                    apps[app_index].installed = false
                end
            end

            if current_category == "已安装" then
                local filtered = {}
                for _, app in ipairs(apps) do
                    if app.installed then
                        table.insert(filtered, app)
                    end
                end
                if #filtered > 0 then
                    render_apps(filtered, false)
                else
                    render_apps({}, false)
                end
            else
                render_apps(apps, more)
            end
        end

        show_status_toast(action, app_name)

        local key = tostring(app_id)
        if action == "install" and success then
            local_installed_info[key] = true
        elseif action == "uninstall" and success then
            local_installed_info[key] = false
        end

        -- 操作后调整分页：安装/卸载可能导致当前页超出总页数（如最后一页清空）
        if success then
            if current_category == "已安装" then
                local ia = exapp.list_installed()
                local installed_cnt = 0
                for _ in pairs(ia) do installed_cnt = installed_cnt + 1 end
                total_pages = math.max(1, math.ceil(installed_cnt / page_limit))
                if current_page > total_pages then
                    current_page = total_pages
                end
                has_more = current_page < total_pages
            end
            update_page_label()
        end

        -- 后台用当前页码重新请求服务端数据，不跳回第1页
        sys.publish("APP_STORE_GET_LIST", current_category, current_sort, current_page, page_limit, current_query)
    end
end

local error_box = nil

local function close_error_box()
    if error_box then
        local box = error_box
        error_box = nil
        box:destroy()
    end
end

local function on_error(error_msg)
    close_progress_dialog()
    if listing_pending then
        listing_pending = false
        if status_label then status_label:set_text("加载失败，请检查网络后重试") end
        if status_card then status_card:set_hidden(false) end
        log.warn("app_store_win", "应用列表加载失败", tostring(error_msg))
        return
    end
    close_error_box()
    error_box = airui.msgbox({
        w = math.min(400, screen_w - 80),
        h = math.floor(screen_h * 0.28),
        style = { text_font_size = button_font_size },
        title = "错误",
        text = error_msg,
        buttons = { "确定" },
        timeout = 5000,
        on_action = function(self, btn_label)
            if btn_label == "确定" then
                self:hide()
            end
            error_box = nil
            self:destroy()
        end
    })
    error_box:show()
end

-------------------------------------------------------------------------------
-- 窗口生命周期
-------------------------------------------------------------------------------
local function on_create()
    calc_layout()
    create_ui()

    -- 每次进入应用市场时重置存储校准标记，
    -- 使首次 get_app_list 重新读取各存储剩余空间，清零幽灵占用
    exapp.reset_storage_calibration()

    sys.subscribe("APP_STORE_LIST_UPDATED", on_list_updated)
    sys.subscribe("APP_STORE_PROGRESS", on_progress)
    sys.subscribe("APP_STORE_ERROR", on_error)
    sys.subscribe("APP_STORE_ACTION_DONE", on_action_done)
    sys.subscribe("APP_STORE_INSTALLED_UPDATED", on_installed_updated)
    sys.subscribe("APP_STORE_ICON_READY", on_icon_ready)

    listing_pending = true
    if status_label then
        status_label:set_text(socket.localIP() and "正在加载应用列表..." or "尚未联网，正在等待网络")
        status_card:set_hidden(false)
    end
    sys.publish("APP_STORE_SYNC_INSTALLED")
    -- 延迟200ms加载数据，让LVGL窗口渲染先完成
    sys.timerStart(function()
        sys.publish("APP_STORE_GET_LIST", current_category, current_sort, current_page, page_limit, current_query)
    end, 200)
    -- 网络未就绪时等IP_READY后再重试（先检查是否已有IP，避免无效等待）
    sys.taskInit(function()
        -- 已有 IP 则直接发请求
        if socket.localIP() then
            sys.publish("APP_STORE_GET_LIST", current_category, current_sort, current_page, page_limit, current_query)
            return
        end
        -- 否则等待 IP_READY，超时缩减到 10s
        local ok = sys.waitUntil("IP_READY", 10000)
        if ok then
            sys.publish("APP_STORE_GET_LIST", current_category, current_sort, current_page, page_limit, current_query)
        end
    end)
end

local function on_destroy()
    sys.unsubscribe("APP_STORE_LIST_UPDATED", on_list_updated)
    sys.unsubscribe("APP_STORE_PROGRESS", on_progress)
    sys.unsubscribe("APP_STORE_ERROR", on_error)
    sys.unsubscribe("APP_STORE_ACTION_DONE", on_action_done)
    sys.unsubscribe("APP_STORE_INSTALLED_UPDATED", on_installed_updated)
    sys.unsubscribe("APP_STORE_ICON_READY", on_icon_ready)

    close_progress_dialog()
    close_error_box()
    if search_keyboard then search_keyboard:destroy() end
    status_card, status_label = nil, nil
    listing_pending = false
    if main_container then main_container:destroy() end

    -- 复位搜索和分类状态，下次进入从默认开始
    current_category = "全部"
    current_sort = "total_download_desc"
    current_page = 1
    current_query = ""
    local_installed_info = {}
end

-- 换肤：打脏标记，等本页重新回到前台时重建（换肤当下本页在窗口栈下层，不打扰栈顺序）
local mark_theme_dirty, take_theme_dirty = theme.dirty_flag()
sys.subscribe("UI_THEME_CHANGED", mark_theme_dirty)

local function on_get_focus()
    if take_theme_dirty() then
        local keep_id = window_id
        on_destroy()
        on_create()
        window_id = keep_id
    end

    local apps, more = exapp.get_current_list()
    if apps then
        if current_category == "已安装" then
            local ia = exapp.list_installed()
            local filtered = {}
            for _, app in ipairs(apps) do
                local app_id_str = tostring(app.aid)
                if ia[app_id_str] then
                    app.installed = true
                    table.insert(filtered, app)
                end
            end
            if #filtered == 0 then
                return
            end
            render_apps(filtered, false)
        else
            render_apps(apps, more)
        end
    end
end

local function on_lose_focus()
    local_installed_info = {}
end

local function open_handler()
    window_id = exwin.open({
        on_create = on_create,
        on_destroy = on_destroy,
        on_get_focus = on_get_focus,
        on_lose_focus = on_lose_focus,
    })
end

sys.subscribe("OPEN_APP_STORE_WIN", open_handler)
