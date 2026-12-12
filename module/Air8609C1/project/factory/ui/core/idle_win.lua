--[[
@module  idle_win
@summary 桌面首页（TabOS 深色玻璃态）——状态栏 + 时钟卡 + 应用网格 + 底部 Dock
@version 2.5
@date    2026.10.29
@author  江访

消息协议（订阅/发布）:
订阅: OPEN_IDLE_WIN                             → 创建桌面窗口
订阅: STATUS_TIME_UPDATED(time,date,weekday)    → 刷新时钟
订阅: STATUS_SIGNAL_UPDATED(level)              → 刷新 4G 信号图标
订阅: STATUS_WIFI_SIGNAL_UPDATED(level)         → 刷新 WiFi 信号图标
订阅: APP_STORE_INSTALLED_UPDATED               → 应用列表变更，重建网格并刷新表头计数
订阅: BATTERY_STATUS({present,level,charging})  → 刷新电量条
订阅: AUTOSTART_SETTINGS_VALUE / AUTOSTART_CONFIG_CHANGED / AUTOSTART_PASSWORD_RESULT
订阅: FOTA_PROMPT_REBOOT / FOTA_PROMPT_DOWNLOAD
订阅: WEATHER_UPDATED({city,condition,temp,daily}) → 刷新天气卡（未接 API 前用占位数据）
订阅: VIDEO_FILE_CHANGED(path)                 → 全屏播放页里换了文件，同步「当前文件」
发布: REQUEST_STATUS_REFRESH / OPEN_xxx_WIN / OPEN_VIDEO_WIN / APP_STORE_UNINSTALL
      AUTOSTART_* / FOTA_*

=== 视觉说明 ===
采用 tablet-smart-home 设计语言：
  宽屏（≥560dp）左侧 104dp 玻璃导航栏，窄屏省略
  顶部状态栏 + 问候行 + 大时钟玻璃卡（右侧资料中心二维码）
  天气玻璃卡：左侧「天气图标 + 温度 + （地点|状况）单串」，右侧 3 天预报等宽三列
  中部应用网格玻璃卡（含分页器）+ 底部玻璃 Dock
  桌面内置播放器布局由 ui.desktop_video_layout 显式选择，默认不占用解码器资源

=== 播放器素材闸口（起播前必读）===
VP.start_play 是桌面播放器唯一入口，起播前有两道判断：
  1) 拦：超过该格式分辨率上限的真解不出来 —— HZV 1024×600
     （video_util.check_frame），任何路径都不起播，画面区给原因文案；
  2) 提：放不下画面区的照常播（裁着看）—— airui 播放器不支持缩放，控件被撑回
     素材原生尺寸、越出画面区，由舞台层 VP.stage 裁掉一圈。用户主动选文件时
     提一次「建议全屏播放」（VP.ask_fullscreen，另有「窗口播放」选项），
     开机起播与全屏返回不弹窗。
放得下的素材按帧原生尺寸居中摆放，不缩放、不裁剪。

=== 排版注意（改天气卡前必读）===
theme.label 内部有一行 `if fs < theme.FONT_MIN then fs = theme.FONT_MIN end`，
而 density_scale 在 10.1" 1024x600 上算得 0.64 → 被 max(1.0, ...) 抬回 1.0，
因此 theme.F.tiny/small/body 这三个令牌在本工程实机上全部退化为 15~19px。
=> 想要可靠的字号层级必须走 px_size；且行高 h 必须 >= 字号 + 3，否则字被裁切。
]]

local exnetif = require "exnetif"
local net_manager = require "net_manager"
local theme = require "ui_theme"
-- 播放器两块共用的底层：素材工具（帧尺寸口径 / 播放器创建）与文件选择弹窗。
-- 全屏播放页（ui/media/video_win.lua）用的是同一套，改口径只改模块。
local video_picker = require "video_picker"
local video_util = require "video_util"

local window_id = nil
local main_container = nil
local content_root = nil      -- 桌面内容区（时钟/天气/卡片/应用/Dock），被盖住时由 exwin 隐藏
local apps_card = nil
--[[播放器区域（画面 + 控制栏 + 文件选择器）的全部状态与函数

为什么挂到一张表上：Lua 每个函数内「同时活跃」的局部变量上限是 200 个
（LUAI_MAXVARS），而主块本身就是一个函数 —— 顶层每多一个 local 就永久占一个名额，
本文件已经顶到 201 个、直接编译不过。播放器这一组是完整的功能子系统，收进一张
局部表只占 1 个名额，也让「哪些东西属于播放器」一眼可见。
字段沿用原先的后缀命名（去掉前面的前缀），例如：
  VP.ctrl_h / VP.frame_h / VP.current_file / VP.start_play / VP.open_picker
跨窗口调用请走本文件已有的导出接口，别在别的窗口里直接碰这张表。]]
local VP = {}
VP.obj = nil                    -- 播放器对象（video_util.create_player 的 wrap_release 包装对象）
VP.is_playing = true            -- 播放状态
VP.is_loop = true               -- 循环状态
VP.ctrl_bar = nil               -- 控制栏句柄（theme.video_bar 的返回值，不是 LVGL 对象）
VP.ctrl_visible = true          -- 控制栏可见性
--[[播放/循环按钮与文件名标签不再各留一个引用，统一收进 VP.ctrl_bar

这三个引用原先各存一份，于是「状态变了要记得刷哪个控件」全靠人工对齐 ——
漏掉颜色是最常见的（此前只刷文字不刷底色，用户看到的就是「按钮颜色不随状态变化」）。
现在控制栏由 theme.video_bar 统一构建并自带 sync/set_file，
调用方只需要把状态喂进去（见 VP.start_play / VP.toggle_play / VP.toggle_loop），
底色、文字色、文案三者在同一处一起刷新。]]
local video_profile = (((_G.project_config or {}).media or {}).video or {})
VP.current_file = video_profile.default_file
VP.card_ref = nil             -- 视频卡片容器引用（供切换文件时使用）
VP.stage = nil                -- 画面舞台层：视频的父对象，先于控制栏创建（见 build_video_area）

-- 关键控件
local big_time_label, date_label, status_time_label
local clock_card = nil
local weather_card = nil
local status_time_slot = nil
local wifi_icon, mobile_icon, ethernet_icon
local wifi_icon_box, mobile_icon_box, ethernet_icon_box
local battery_bar, battery_label, battery_container

-- ==================== 布局参数（calc_layout 计算） ====================
local use_rail = false
local rail_w = 0
local pad = 12
local status_h = 28
local header_h = 0
local clock_h = 90
local dock_h = 60
local content_x = 0
local content_w = 0
local apps_y, apps_h = 0, 0
local weather_y, weather_h = 0, 0
local files_h = 0            -- 「文件管理」快捷条高度（竖屏形制，天气并入时钟卡后启用）
local apps_pad_y = 12
local apps_head_h = 26
local grid_cols = 4
local grid_gap = 10
local tile_w, tile_h = 96, 84
local tile_icon = 46
local apps_per_page = 12
local grid_rows = 2
local apps_page_count = 1
local apps_page_index = 1

-- 方案A：左侧视频 + 右侧信息列（横屏）
local col_gap = 10             -- 左右栏 / 右列卡片间距（设计稿 10）
VP.w = 480                     -- 视频区域宽度
VP.h = 270                     -- 视频区域高度（运行时由布局和素材尺寸更新）
VP.x = 0                       -- 视频卡左上角 X（绝对坐标，从内容区左缘算起）
VP.y = 0                       -- 视频卡左上角 Y（绝对坐标，从屏幕顶缘算起）
VP.frame_h = 0                 -- 视频画面高度（卡片高 - 控制栏高）
VP.ctrl_h = 48                 -- 视频控制栏高度（画面下方独立一行，不叠画面；calc_layout 按密度重算）
local right_x = 0              -- 右侧信息列起始 X
local right_w = 0              -- 右侧信息列宽度
VP.enabled = false             -- 是否启用横屏双列布局（由板型 UI 配置显式声明）

--[[方案B：竖屏播放器布局

纵向堆叠：状态栏 → 时钟 → 播放器（画面 + 独立控制栏）→ 已安装应用 → 底部 Dock。
**该布局不带天气卡**：天气卡那点高度让给了播放器的控制栏。
控制栏必须独占一行、不能压在画面上。素材走 airui.video 的 videoplayer 后端
（read_frame 非空，逐帧拉 RGB565 塞进 lv_image），确实是正常 LVGL 渲染，但被盖住是
两条层叠规则叠加（2026-11-07 按源码订正）——
· ① 同一父对象内后创建的子对象画在上面：只要画面与控制栏有重叠，谁后创建谁在上面；
· ② 视频不支持缩放，大素材被强行撑回原生尺寸、越出画面区，重叠面还会被放大。
两条叠加的结果就是按钮被盖掉，只能按几何避让（控制栏独占一行 + 弹窗挪出视频范围）。
与方案A互斥，由配置项 ui.desktop_video_layout 显式打开（原因见下方开关注释）。]]
VP.portrait = false

--[[播放器卡基准高度来自 config.media.video.default_frame_size

airui 播放器控件**不支持缩放**：请求尺寸与素材帧尺寸不一致时，控件会被强制改回素材尺寸
（components/airui/src/components/widgets/luat_airui_video.c:
 "scaling is not supported yet ... force reset widget size"）。
所以布局基准必须按素材原生高度留；卡片比素材矮不会「缩小画面」，只会把画面上下缘裁掉。]]
VP.BASE_H = tonumber(video_profile.default_frame_size and video_profile.default_frame_size.h) or 320

--[[桌面播放器由 profile 明确选择布局；留空时桌面不自动创建播放器。

横屏双列与竖屏堆叠布局都会占用解码器、PSRAM 和音频资源，必须由板型配置显式打开。]]
local clock_y = 0              -- 时钟卡 Y 坐标（VP.enabled 时与 VP.y 对齐）

local density_scale_val = _G.density_scale or 1.0

local status_cache = { time = "08:00", date = "1970-01-01", weekday = "星期四", mobile_level = -1, wifi_level = 0 }

-- 天气缓存：下面这组是**兜底初值**（联网拿到真数据前先显示，避免空格）。
-- 真实数据由 app/common/weather_app.lua 联网获取：
--   按出口 IP 自动定位城市 -> open-meteo 查天气 -> sys.publish("WEATHER_UPDATED", {...})
-- 本窗口创建时还会 sys.publish("WEATHER_REQUEST") 主动要一次，
--   因为天气数据可能先于窗口到达（订阅晚于发布就会丢首帧）
--
-- 缓存结构：
--   city/condition/temp        → 当前天气
--   daily[1..3]                → 未来三天预报，{ day = 标题, high = 最高温, low = 最低温 }
-- 天气图标放在 res/ 下（打包进 /luadb/），文件名见 WEATHER_STYLES 的 icon 字段：
--   weather_sunny.png / weather_cloudy.png / weather_overcast.png
--   weather_rain.png / weather_snow.png
-- 文件不在时不会留白：降级为自绘图标（晴天画光晕 + 四向光芒 + 日面）。
local weather_cache = {
    city = "上海",
    condition = "晴",
    temp = "26℃",   -- 用 ℃(U+2103) 而非 "°C"：固件内置字库不含 °(U+00B0)，℃ 确认可用
    daily = {
        { day = "明天",   high = 28, low = 21 },
        { day = "后天",   high = 25, low = 19 },
        { day = "大后天", high = 27, low = 20 },
    },
}

-- 自启应用状态（与 settings_auto_app 共享 fskv 数据源）
local auto_start_enabled = false
local auto_start_target = ""
local auto_start_has_password = false

local app_cards = {}
local all_apps = {}

-- 顶栏信号图标：能力（features）决定有没有这项功能，ui.show_* 决定要不要画在顶栏
local has_4g = _G.project_config and _G.project_config.features and _G.project_config.features.net_4g
    and _G.project_config.ui and _G.project_config.ui.show_4g_icon
local has_wifi = _G.project_config and _G.project_config.features and _G.project_config.features.wifi
    and _G.project_config.ui and _G.project_config.ui.show_wifi_icon
local has_battery = _G.project_config and _G.project_config.features and _G.project_config.features.battery
    and _G.project_config.ui and _G.project_config.ui.show_battery_icon

local has_eth = false
if _G.project_config then
    local cf = _G.project_config.network or {}
    for _, nc in ipairs(cf) do
        if nc.type and nc.type:find("eth", 1, true) then has_eth = true break end
    end
    if not has_eth then
        has_eth = _G.project_config.features and _G.project_config.features.ethernet
    end
end

local has_app_factory = _G.project_config and _G.project_config.features and _G.project_config.features.app_factory
    and _G.project_config.ui and _G.project_config.ui.show_app_factory
local has_ai_chat = _G.project_config and _G.project_config.features and _G.project_config.features.ai_chat
    and _G.project_config.ui and _G.project_config.ui.show_ai_chat
-- 网盘与「应用工厂 / AI 助手」同属可裁剪的大型内置应用：只渲染入口，窗口由 ui_main 按同一开关加载
local has_cloud_disk = _G.project_config and _G.project_config.features and _G.project_config.features.cloud_disk
    and _G.project_config.ui and _G.project_config.ui.show_cloud_disk
local has_other_func = _G.project_config and _G.project_config.features and _G.project_config.features.other_func
    and _G.project_config.ui and _G.project_config.ui.show_other_func
local chip_name = (_G.project_config and _G.project_config.chip) or ""
local model_suffix = chip_name:gsub("^Air", "")
local product_name = "合宙引擎主机" .. (model_suffix ~= "" and model_suffix or "")

-- 内置应用（同时出现在网格与底部 Dock）
local builtin_apps = {
    { name = "设置",     win = "SETTINGS",     icon = "settings",  dock = true },
    { name = "应用市场", win = "APP_STORE",    icon = "app_store", dock = true },
    { name = "文件管理", win = "FILE_MANAGER", icon = "file",      dock = true },
    { name = "视频",     win = "VIDEO",        icon = "video",      dock = false },
    -- 音乐入口复用现有 Air1103 音频测试业务，避免另起一套播放状态机。
    { name = "音乐",     win = "MUSIC",        icon = "music",      dock = false },
}
if has_app_factory then
    table.insert(builtin_apps, { name = "应用工厂", win = "APP_FACTORY", icon = "app_factory", dock = false })
end
if has_ai_chat then
    table.insert(builtin_apps, { name = "AI助手", win = "AI_CHAT", icon = "ai_chat", dock = false })
end
if has_cloud_disk then
    table.insert(builtin_apps, { name = "合宙网盘", win = "CLOUD_DISK", icon = "cloud_disk", dock = false })
end
if has_other_func then
    table.insert(builtin_apps, { name = "功能测试", win = "OTHER_FUNC", icon = "other_func", dock = true })
end

-- 竖屏首页的默认应用顺序与 portrait-os.html 对齐。业务窗口仍由现有
-- app_main/ui_main 的消息协议负责创建，桌面只保存入口定义。
local desktop_defaults = { "设置", "应用市场", "文件管理", "功能测试", "视频", "音乐" }

local function default_desktop_apps()
    local result = {}
    for _, name in ipairs(desktop_defaults) do
        for _, app in ipairs(builtin_apps) do
            if app.name == name then
                result[#result + 1] = {
                    name = app.name, win = app.win, icon = app.icon,
                    is_builtin = true, dock = app.dock,
                }
                break
            end
        end
    end
    return result
end

-- 前向声明（网格点击依赖上下文菜单，后者定义在后面）
local show_app_context_menu
-- 前向声明（一级菜单切换依赖左栏高亮更新器，后者定义在 build_rail 之后）
local set_rail_active

--[[当前激活的一级菜单（内置应用的 win 名）
nil = 桌面态（没有内置应用页打开）。仅用于左栏高亮与日志排查。]]
local active_menu = nil

--[[左栏「桌面」项的哨兵 key
桌面不是内置应用（不发布 OPEN_xxx_WIN），但它是与各内置应用互斥的一级菜单之一，
同样要参与左栏高亮，所以用一个不可能与 win 名冲突的 key 登记进 rail_items。]]
local DESKTOP_KEY = "__desktop"

--[[左栏项控件引用表：{ [win] = { hl = 选中底块 } }
build_rail 填充，set_rail_active 就地切换显隐，避免重建 rail 造成整条栏闪烁。]]
local rail_items = {}

--[[左栏容器本身的引用

v1 只记 rail_items（子项），重建左栏时若只清子项会留下一条空底色的旧栏压在新栏下面，
所以换肤就地重建时必须连容器一起销毁。]]
local rail_container = nil

--[[换肤时「就地重建左栏」的兜底定时器

必须是文件级 local，且声明位置要早于 on_destroy —— 否则 on_destroy 里的同名引用
会落到词法作用域之外、解析成全局变量，两处操作的不是同一个变量，
『销毁时停掉待触发的重建定时器』这条清理会静默失效。]]
local rail_rebuild_timer = nil

--[[失焦前的视频文件路径与暂停意图
桌面失焦时会销毁视频组件以释放硬解资源，回到桌面按此路径恢复播放。
resume_paused 记住失焦前是不是暂停态：恢复时建好组件立刻暂停，
回到的是暂停画面而不是黑屏（漏记暂停态会让「暂停→切页→回来」画面区永黑）。
play_pending = 建播动作还在释放窗口里排队（VP.obj 还没建出来）。]]
VP.resume_file = nil
VP.resume_paused = false
VP.play_pending = false

-- ==================== 布局计算 ====================

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

--[[网格几何（由可用宽度驱动）

竖屏播放器布局要在纵向分支里先算出「已安装应用卡至少要多高」，才能把上面剩下的
空间全部让给播放器，所以这段必须能提前独立调用，不能只写在 calc_layout 末尾。]]
local function calc_grid_metrics(gw)
    local inner_w = gw - 2 * apps_pad_y
    tile_icon = clamp(math.floor(screen_h * 0.062 * density_scale_val), 36, 82)
    -- 图标上下间距 + 两行名称 + 底部安全边距，分页行数随磁贴高度重新计算。
    local name_fs = clamp(math.floor(screen_h * 0.02), theme.FONT_MIN, 18)
    tile_h = tile_icon + theme.dp(14) + 2 * (name_fs + 3) + 2
    apps_head_h = ((_G.project_config or {}).ui or {}).home_show_heading
        and clamp(math.floor(screen_h * 0.045), 24, 30) or 0
    grid_gap = clamp(math.floor(screen_w * 0.010), 6, 12)

    local min_tile_w = math.floor(math.max(72, tile_icon * 2.1))
    local configured_cols = (_G.project_config or {}).ui
        and _G.project_config.ui.home_grid_columns
    grid_cols = clamp(tonumber(configured_cols)
        or math.floor((inner_w + grid_gap) / (min_tile_w + grid_gap)), 2, 6)
    tile_w = math.floor((inner_w - (grid_cols - 1) * grid_gap) / grid_cols)
end

local function calc_layout()
    local sw, sh = screen_w, screen_h
    -- 最低支持 480×800 / 800×480：小屏机型（480×272 / 320×480 等）的紧凑布局已移除

    use_rail = (sw >= 560) and (sw > sh)
    rail_w = use_rail and clamp(math.floor(104 * density_scale_val), 60, math.floor(sw * 0.18)) or 0

    pad = clamp(math.floor(math.min(sw, sh) * 0.021), 6, 18)
    status_h = clamp(math.floor(sh * 0.045), 28, 60)
    header_h = 0
    dock_h = clamp(math.floor(sh * 0.09), 72, 112)
    local dock_name_fs = math.max(theme.FONT_MIN, theme.dp(theme.F.tiny))
    dock_h = math.max(dock_h, 28 + theme.dp(14) + 2 * (dock_name_fs + 3) + 4)

    content_x = rail_w
    content_w = sw - rail_w

    -- 播放器控制栏高度（两种布局共用；竖屏时它独占画面下方的一行，不压画面）
    VP.ctrl_h = clamp(math.floor(sh * 0.060), 48, 56)

    -- 桌面视频会占用解码器、PSRAM 与音频通路，布局由板型显式开启，
    -- 不因换上宽屏而自动启动视频或隐式要求硬解能力。
    local desktop_video_layout = (_G.project_config or {}).ui
        and _G.project_config.ui.desktop_video_layout
    VP.enabled = desktop_video_layout == "landscape" and sw > sh
    VP.portrait = desktop_video_layout == "portrait" and sh > sw and (not VP.enabled)

    if VP.enabled then
        --[[ 方案A（设计稿 1024x600）：
             左列 = 视频 480 x 全高（576）；右列 406，从上到下：
             状态栏 36 -> 时钟 110 -> 天气 68 -> 应用网格（剩余高度）。
             左右栏间距 10，内容区四周 padding 12。]]
        local inner_w = content_w - 2 * pad

        -- 左列：视频铺满内容区高度，顶部与右列状态栏齐平
        -- 坐标改存绝对值（此前是「相对 pad 的偏移」，由 build_video_area 再加 pad）
        VP.x = pad
        VP.y = pad
        VP.w = clamp(math.floor(inner_w * 0.535), 320, math.floor(inner_w * 0.60))
        VP.h = sh - 2 * pad

        -- 右列
        right_x = VP.w + col_gap
        right_w = inner_w - VP.w - col_gap
        if right_w < 200 then right_w = 200 end

        -- 右列纵向：状态栏只在信息列内（不再横跨整屏）
        status_h = clamp(math.floor(sh * 0.060), 28, 40)     -- 设计稿 36
        clock_h = clamp(math.floor(sh * 0.183), 84, 120)     -- 设计稿 110
        weather_h = clamp(math.floor(sh * 0.113), 52, 80)    -- 设计稿 68

        local ry = pad + status_h + col_gap
        ry = ry + clock_h + col_gap
        weather_y = ry
        ry = ry + weather_h + col_gap
        apps_y = ry
        apps_h = sh - ry - pad
        if apps_h < 84 then apps_h = 84 end
    else
        -- 原始布局（窄屏 / 竖屏）
        clock_h = clamp(math.floor(sh * 0.19), 180, 250)
        -- 竖屏形制：天气并入时钟卡右半，独立天气卡不出；这块高度给「文件管理」条
        weather_h = 0
        local ui_cfg = (_G.project_config or {}).ui or {}
        files_h = ui_cfg.show_desktop_file_shortcut
            and clamp(math.floor(sh * 0.085), 64, 88) or 0
        -- 竖屏播放器布局不带天气卡：这块高度让给播放器的独立控制栏（见下方方案B）
        if VP.portrait then weather_h = 0 end

        local y = pad + status_h + pad
        y = y + clock_h + pad
        weather_y = y
        -- weather_h = 0（竖屏播放器布局）时不要再占一格「卡片 + 间距」，
        -- 否则时钟与下面那张卡之间会平白多出 pad —— 竖屏播放器布局那 10px 要留给应用卡。
        if weather_h > 0 then y = y + weather_h + pad end
        if files_h > 0 then y = y + files_h + pad end
        if sh > sw then y = y + math.floor(sh * 0.035) end
        apps_y = y
        if use_rail then
            apps_h = sh - y - pad
        else
            apps_h = sh - y - dock_h - pad
        end
        if apps_h < 84 then apps_h = 84 end

        --[[方案B（竖屏）：时钟下方插入通栏播放器（画面 + 独立控制栏）

        纵向预算（480×854 实测，density 1.05）：
        状态栏 36 + 时钟 150 + 播放器 364（画面 320 + 控制栏 44）+ 应用卡 158 + Dock 96。
        播放器与应用卡各拿刚需（应用卡刚需 = 表头 30 + 内边距 24 + 1 行 89 + 分页器余量 4 = 147），
        **剩下的纵向空间全部给 Dock（内置应用栏）** —— 以前反过来：应用卡当「剩余空间池」，
        Dock 被通用公式的 clamp 卡死在 72，于是应用卡白留 40+ px、Dock 又偏矮。
        行数由 apps_h 反推，屏幕更高会自动多一行（2 行 ≈ 240 高）。]]
        if VP.portrait then
            calc_grid_metrics(content_w - 2 * pad)

            --[[高度预算

            player_h     = 画面原生高 + 控制栏高：播放器卡的理想高度（再多也不能超，否则
                           画面与控制栏之间会露出黑边）
            apps_need_h  = 表头 + 上下内边距 + 分页器余量 + 1 行（含行间距）：应用卡舒适高度
            apps_floor_h = 去掉行间距那 6px 的下限：实际渲染 1 行只要这么多，
                           播放器不够高时可以借到这里]]
            local player_h = VP.BASE_H + VP.ctrl_h
            local apps_need_h  = apps_head_h + apps_pad_y * 2 + 4 + (tile_h + grid_gap)
            local apps_floor_h = apps_need_h - grid_gap

            local video_top = apps_y            -- 时钟卡下方（该布局没有天气卡）

            --[[Dock（内置应用栏）反向驱动

            刚需先摆好：播放器拿 player_h、应用卡拿 apps_need_h，中间各留一个 pad。
            由此推出来的「Dock 上沿」以上的部分就是 Dock 能用的全部高度，再夹进
            [dock_base, dock_max]：
              · 下限 = 通用公式算出的值 —— 别的竖屏机型只会更松，不会因这次改动变挤
              · 上限 = 96 —— 再高就只是个空横条（icon_size 到 42 已封顶，不会再变大）]]
            local dock_base = dock_h
            local dock_top = video_top + player_h + pad + apps_need_h + pad
            dock_h = (sh - pad) - dock_top
            local dock_max = clamp(math.floor(sh * 0.115), 64, 96)
            if dock_max < dock_base then dock_max = dock_base end
            if dock_h > dock_max then dock_h = dock_max end
            if dock_h < dock_base then dock_h = dock_base end

            local bottom = sh - dock_h - pad    -- 应用卡下沿 = Dock 上沿
            local room = bottom - video_top - pad   -- 播放器 + 应用卡 能用的总高（已扣中间间距）

            -- 应用卡先拿舒适高度，剩下的给播放器（播放器吃完 player_h 就不再要）
            VP.h = room - apps_need_h
            if VP.h > player_h then VP.h = player_h end

            -- 播放器不够理想高度时，从应用卡的舒适余量里借，最多借到 1 行下限
            if VP.h < player_h then
                local spare = room - apps_floor_h
                if spare > VP.h then
                    VP.h = player_h < spare and player_h or spare
                end
            end
            -- 极端压缩兜底：宁可裁掉一些画面，也别让按钮消失
            if VP.h < VP.ctrl_h + 96 then VP.h = VP.ctrl_h + 96 end

            VP.w = content_w                 -- 通栏：素材原生宽 480，两边留 pad 会各裁掉 10px
            VP.x = 0
            VP.y = video_top

            apps_y = video_top + VP.h + pad
            apps_h = bottom - apps_y
            if apps_h < apps_floor_h then apps_h = apps_floor_h end
        end
    end

    -- 网格参数（宽度驱动的部分统一走 calc_grid_metrics，竖屏分支里已提前算过一次）
    -- 注意：calc_grid_metrics 内部会再减掉左右内边距，这里要传「卡片宽度」。
    -- 以前多减了一次 2*apps_pad_y，瓦片行比卡片窄 24px、右侧白留一条（老 bug）。
    local grid_w = VP.enabled and right_w or (content_w - 2 * pad)
    calc_grid_metrics(grid_w)

    local grid_avail = apps_h - apps_head_h - apps_pad_y * 2 - 28
    grid_rows = math.floor((grid_avail + grid_gap) / (tile_h + grid_gap))
    if grid_rows < 1 then grid_rows = 1 end
    local capacity = (_G.project_config or {}).ui
        and tonumber(_G.project_config.ui.home_page_capacity)
    if capacity and capacity > 0 then
        grid_rows = math.min(grid_rows, math.max(1, math.floor(capacity / grid_cols)))
    end
    local fitted_tile_h = math.floor((grid_avail - (grid_rows - 1) * grid_gap) / grid_rows)
    if fitted_tile_h > tile_h then tile_h = fitted_tile_h end
    apps_per_page = math.max(1, grid_cols * grid_rows)

    --[[把左栏几何暴露给 ui_theme：其余页面据此把自己渲染到右侧内容区，左栏因此始终可见。
    窄屏 rail_w = 0 → shell.enabled = false → 所有页面回到整屏铺满的既有行为，
    窄屏表现与改造前完全一致。]]
    theme.shell.enabled = use_rail
    theme.shell.rail_w  = rail_w
end

-- ==================== 工具函数 ====================

local function dialog_style()
    return {
        bg_color = theme.C.dialog, header_bg_color = theme.C.dialog, content_bg_color = theme.C.dialog,
        title_text_color = theme.C.t1, radius = theme.r("lg"),
        title_align = airui.TEXT_ALIGN_CENTER,
        header_height = math.floor(46 * density_scale_val), content_pad = 0,
    }
end

-- ==================== 弹窗避让（视频区） ====================

--[[弹窗落位：视频区启用时把弹窗摆到视频之外的空闲区，返回 { x, y, w, h }

为什么不能靠 z-order：视频控件不支持缩放，大素材被强行撑回原生尺寸、越出画面区；
而同一父对象内后创建的子对象画在上面（LVGL 的层叠规则）。居中弹窗与越出的那圈画面
必然重叠，谁后建谁在上 —— 于是「要么挡住画面、要么被画面盖住」，只能按几何避开。
落位要点：
  · 横屏双列（VP.enabled）：收进右列，宽度收到右列宽；右列几何（right_x / right_w）由
    calc_layout 统一算好，这里只复用，不再抄一份公式；
  · 竖屏通栏（VP.portrait）：视频占满宽度没有「右边」，改放避让矩形外面积最大的空闲带
    （与 ui/media/video_picker.lua 的 place_avoiding 同一算法：右 / 左 / 下 / 上四块里挑最大的居中）；
  · 没有视频区：返回 nil，交给 auto_center 居中（airui.win 还要把 auto_center 置回 true）。
避让矩形取整张视频卡片（含控制栏），比只算画面区稳。
@return table|nil { x, y, w, h }；nil = 无需避让]]
local function place_dialog(w, h)
    if not (VP.enabled or VP.portrait) then return nil end
    local m = clamp(math.floor(8 * density_scale_val), 4, 16)
    if VP.enabled then
        local dh = math.min(h, screen_h - 2 * m)
        local y = clamp(math.floor((screen_h - dh) / 2), m, screen_h - m - dh)
        return { x = content_x + pad + right_x, y = y,
                 w = math.min(w, right_w), h = dh }
    end
    local ax0, ay0 = content_x + VP.x, VP.y
    local ax1, ay1 = ax0 + VP.w, ay0 + VP.h
    local rects = {
        { x = ax1 + m, y = m, w = screen_w - m - (ax1 + m), h = screen_h - 2 * m },   -- 右
        { x = m, y = m, w = ax0 - 2 * m, h = screen_h - 2 * m },                      -- 左
        { x = m, y = ay1 + m, w = screen_w - 2 * m, h = screen_h - m - (ay1 + m) },   -- 下
        { x = m, y = m, w = screen_w - 2 * m, h = ay0 - 2 * m },                      -- 上
    }
    local best, best_area = nil, 0
    for _, r in ipairs(rects) do
        if r.w > 0 and r.h > 0 and r.w * r.h > best_area then best, best_area = r, r.w * r.h end
    end
    if not best then return nil end
    local dw, dh = math.min(w, best.w), math.min(h, best.h)
    return {
        x = best.x + math.floor((best.w - dw) / 2),
        y = best.y + math.floor((best.h - dh) / 2),
        w = dw, h = dh,
    }
end

-- ==================== 上下文 UI 管理 ====================

local context_keyboard = nil
local context_keyboard_host = nil   -- 键盘专用宿主容器（见 make_dark_keyboard），须与键盘同生共死
local context_verify_win = nil
local context_password_win = nil
local context_menu_win = nil
local action_confirm_box = nil

local function destroy_context_ui()
    if context_keyboard then pcall(context_keyboard.destroy, context_keyboard); context_keyboard = nil end
    if context_keyboard_host then pcall(context_keyboard_host.destroy, context_keyboard_host); context_keyboard_host = nil end
    if context_verify_win then pcall(context_verify_win.destroy, context_verify_win); context_verify_win = nil end
    if context_password_win then pcall(context_password_win.destroy, context_password_win); context_password_win = nil end
    if context_menu_win then pcall(context_menu_win.destroy, context_menu_win); context_menu_win = nil end
    if action_confirm_box then pcall(action_confirm_box.destroy, action_confirm_box); action_confirm_box = nil end
end

local function show_info_box(title, text, buttons, on_action)
    local dw = math.min(math.floor(screen_w * 0.82), 460)
    local dh = math.floor(screen_h * 0.26)
    local pos = place_dialog(dw, dh)      -- 视频区启用时挪出视频范围，给 x/y 后 msgbox 不再居中
    local box = airui.msgbox({
        w = pos and pos.w or dw,
        h = pos and pos.h or dh,
        x = pos and pos.x,
        y = pos and pos.y,
        style = { text_font_size = math.max(16, math.floor(16 * density_scale_val)) },
        title = title, text = text, buttons = buttons,
        on_action = on_action,
    })
    box:show()
    return box
end

-- ==================== 应用网格 ====================

--[[一级菜单（内置应用）统一切换入口

所有进入内置应用的入口（应用网格、左栏 rail、底部 dock）都必须走这里，
不要各自直接 sys.publish —— 否则会漏掉「回收旧菜单」这一步，窗口栈会随切换次数持续堆积。

切换是「先开新页、再回收旧页」，但回收**不在本函数里做**，而是交给
exwin.begin_menu_switch 登记事务、由 exwin 在新页面创建完成后收尾。原因：
sys.publish 只是把消息压入全局队列（script/corelib/sys.lua:524），真正的分发在
sys.run() 的下一轮 dispatch，而本轮结束时会先渲染一帧。若在本函数内先清后开，
那一帧渲染的就是被清空后裸露的桌面 —— 表现为切页时先闪一下 idle_win 再进新页面。
登记事务后，回收发生在「新页已挂在屏幕最上层」之后，旧菜单被完全遮挡，无闪烁。

设置 → iot 这类「同一个一级菜单内部的跳转」不走这里，它们仍用各自的 sys.publish，
因此不会被回收；只有点左栏/网格/dock 切换到另一个一级菜单时才会连带销毁。]]
local function open_builtin(win)
    local host = theme.shell.host_id
    local leaf = exwin.children_of(host)[1]   -- 一级菜单互斥，宿主至多有一个直接子窗口

    --[[已经停在目标一级菜单里：只需退回该菜单的根（回收它的后代），菜单页本身不重建。
    这样既不会闪烁，也保住了页面内的滚动位置与已填写的内容。]]
    if active_menu == win and leaf then
        if exwin.has_children(leaf) then
            exwin.close_children_of(leaf)
        end
        return
    end

    exwin.begin_menu_switch(host)   -- 登记切换事务：新页归属 host，旧页由 exwin 在新页创建后回收
    set_rail_active(win)
    local event = (win == "AUDIO_TEST") and "OPEN_AUDIO_TEST_WIN"
        or (win == "MUSIC") and "OPEN_MUSIC_WIN"
        or ("OPEN_" .. win .. "_WIN")
    sys.publish(event)
end

--[[回到桌面态（左栏底部「桌面」入口）

与 open_builtin 对称，但不开新页面：只清掉当前一级菜单的整棵子树。
close_children_of 末尾会结算一次焦点，idle 的 on_get_focus 随即把高亮切回「桌面」，
所以这里不必再手动调 set_rail_active。已在桌面态时直接返回，省掉一次无谓的焦点结算。]]
local function go_desktop()
    if active_menu == nil then return end
    exwin.close_children_of(theme.shell.host_id)
end

local function tile_bind_click(app)
    if app.is_builtin then
        open_builtin(app.win)
    else
        exapp.open(app.path)
    end
end

-- AirUI handles horizontal release gestures for the application pages.
local app_tab_view = nil
local single_app_page = nil
local page_dots = {}
local apps_top_inset = 0
-- 前置声明：render_grid_pages 的 set_on_change 闭包在它定义之前就要引用，
-- 不前置会捕获到全局的 nil，滑动翻页时直接报错。
local update_pager

local function select_page(index)
    apps_page_index = index + 1
    update_pager()
    if clock_card then clock_card:set_hidden(index ~= 0) end
    if weather_card then weather_card:set_hidden(index ~= 0) end
end

local function build_page_indicator()
    local dot_size, touch_w = 8, 28
    local count = apps_page_count
    local total_w = count * touch_w
    local card_w = VP.enabled and right_w or (content_w - 2 * pad)
    local start_x = math.floor((card_w - total_w) / 2)
    local y = apps_top_inset + apps_h - 26
    for i = 1, count do
        local index = i - 1
        local function go_to_page()
            app_tab_view:set_active(index)
            select_page(index)
        end
        local hit = theme.box(apps_card, {
            x = start_x + index * touch_w, y = y,
            w = touch_w, h = 24, opa = 0,
            on_click = go_to_page,
        })
        local dot = theme.box(hit, {
            x = math.floor((touch_w - dot_size) / 2), y = 8,
            w = dot_size, h = dot_size, radius = dot_size,
            color = i == apps_page_index and theme.C.primary or theme.C.stroke_soft,
            opa = i == apps_page_index and 255 or 180, border_w = 0,
            on_click = go_to_page,
        })
        page_dots[i] = {hit = hit, dot = dot}
    end
end

local function render_grid_pages()
    if not apps_card then return end
    for _, indicator in ipairs(page_dots) do indicator.hit:destroy() end
    page_dots = {}
    if app_tab_view then app_tab_view:destroy(); app_tab_view = nil end
    if single_app_page then single_app_page:destroy(); single_app_page = nil end
    app_cards = {}

    local gw = VP.enabled and right_w or (content_w - 2 * pad)
    local inner_w = gw - 2 * apps_pad_y
    local page_h = apps_top_inset + apps_h - apps_head_h - apps_pad_y * 2 - 28
    apps_page_count = math.max(1, math.ceil(#all_apps / apps_per_page))
    local function build_page(container, start_idx, top_inset)
        for i = 1, apps_per_page do
            local idx = start_idx + i - 1
            if idx > #all_apps then break end
            local app = all_apps[idx]
            local col = (i - 1) % grid_cols
            local row = math.floor((i - 1) / grid_cols)
            local long_handler = nil
            if not app.is_builtin then
                long_handler = function() show_app_context_menu(app) end
            end
            local tile = theme.tile(container, {
                x = col * (tile_w + grid_gap), y = top_inset + row * (tile_h + grid_gap),
                w = tile_w, h = tile_h,
                icon = app.icon, icon_size = tile_icon, text = app.name, opa = 6,
                name_lines = 2,
                px_size = clamp(math.floor(screen_h * 0.02), theme.FONT_MIN, 18),
                text_color = theme.C.t2,
                on_click = function() tile_bind_click(app) end,
                on_long_press = long_handler,
            })
            if not app.is_builtin then
                app_cards[app.path] = { container = tile, name = app.name }
                if auto_start_enabled and auto_start_target == app.path then
                    tile:set_color(theme.C.amber, 40)
                end
            end
        end
    end

    if apps_page_count == 1 then
        single_app_page = theme.box(apps_card, {
            x = apps_pad_y, y = apps_head_h + apps_pad_y, w = inner_w, h = page_h, opa = 0,
        })
        -- 首页已经有全屏壁纸。再给应用页铺一张独立壁纸会在视口右边留下接缝，
        -- 也会让图标像被单独装进一块矩形背景里。
        build_page(single_app_page, 1, apps_top_inset)
        select_page(0)
        return
    end

    local tabs = {}
    for i = 1, apps_page_count do tabs[i] = "" end

    app_tab_view = airui.tabview({
        parent = apps_card,
        x = apps_pad_y, y = apps_head_h + apps_pad_y,
        w = inner_w, h = page_h,
        tabs = tabs, switch_mode = "jump",
        page_style = {
            tabbar_size = 0,
            pad = { method = airui.TABVIEW_PAD_ALL, value = 0 },
            bg_opa = 0,
        },
    })

    build_page_indicator()
    for pi = 1, apps_page_count do
        local container = app_tab_view:get_content(pi - 1)
        if container then
            build_page(container, (pi - 1) * apps_per_page + 1, pi == 1 and apps_top_inset or 0)
        end
    end

    if apps_page_index > apps_page_count then apps_page_index = apps_page_count end
    if apps_page_index < 1 then apps_page_index = 1 end
    app_tab_view:set_on_change(function(_, index) select_page(index) end)
    app_tab_view:set_active(apps_page_index - 1)
    select_page(apps_page_index - 1)
end

update_pager = function()
    local has_apps = (#all_apps > 0)
    for i, indicator in ipairs(page_dots) do
        indicator.hit:set_hidden(not has_apps)
        indicator.dot:set_color(i == apps_page_index and theme.C.primary or theme.C.stroke_soft,
            i == apps_page_index and 255 or 180)
    end
end

-- ==================== 加载外部应用 ====================

local function load_external_apps()
    local installed = {}
    local installed_apps = exapp.list_installed()
    for app_dir, info in pairs(installed_apps or {}) do
        local is_builtin_flag = false
        for _, b in ipairs(builtin_apps) do
            if info.cn_name == b.name then is_builtin_flag = true break end
        end
        if not is_builtin_flag then
            installed[#installed + 1] = {
                id = app_dir,
                name = info.cn_name or app_dir,
                icon = info.icon_path or "/luadb/img.png",
                is_builtin = false,
                path = info.path,
                install_time = info.install_time,
            }
        end
    end
    table.sort(installed, function(a, b)
        if a.install_time == b.install_time then return a.name < b.name end
        if a.install_time == nil then return false end
        if b.install_time == nil then return true end
        return a.install_time < b.install_time
    end)

    all_apps = {}
    -- 竖屏首页按 HTML 原型把默认应用放进滑动网格。宽屏保留
    -- factory_new 的左侧一级菜单布局，避免改变现有横屏页面逻辑。
    if not use_rail then
        for _, a in ipairs(default_desktop_apps()) do
            all_apps[#all_apps + 1] = a
        end
    end
    for _, a in ipairs(installed) do
        all_apps[#all_apps + 1] = a
    end
    render_grid_pages()
end

-- ==================== 自启状态 ====================

local function request_auto_start_state()
    sys.publish("AUTOSTART_SETTINGS_GET")
end

local function on_auto_start_settings(data)
    if not data then return end
    auto_start_enabled = data.enabled
    auto_start_target = data.target or ""
    auto_start_has_password = data.has_password
    for app_path, card in pairs(app_cards) do
        if card.container then
            if auto_start_enabled and app_path == auto_start_target then
                card.container:set_color(theme.C.amber, 40)
            else
                card.container:set_color(theme.C.surface, 0)
            end
        end
    end
end

-- ==================== 卸载应用 ====================

local pending_uninstall

local function on_uninstall_done(id, action, ok, reason)
    if action ~= "uninstall" or id ~= pending_uninstall then return end
    pending_uninstall = nil
    if not ok and apps_card and not action_confirm_box then
        action_confirm_box = show_info_box("卸载失败", reason or "请检查应用存储后重试。", { "确定" },
            function(box)
                action_confirm_box = nil
                box:destroy()
            end)
    end
end

local function handle_uninstall_app(app)
    if not app.id or pending_uninstall then return end
    local app_name = app.name or "未知"
    local dw = math.min(math.floor(screen_w * 0.80), 400)
    local dh = math.floor(screen_h * 0.25)
    local pos = place_dialog(dw, dh)      -- 视频区启用时挪出视频范围
    action_confirm_box = airui.msgbox({
        w = pos and pos.w or dw,
        h = pos and pos.h or dh,
        x = pos and pos.x,
        y = pos and pos.y,
        style = { text_font_size = math.max(16, math.floor(16 * density_scale_val)) },
        title = "确认卸载", text = "确定要卸载 " .. app_name .. " 吗？",
        buttons = { "确定", "取消" },
        on_action = function(self, btn_label)
            self:destroy()
            action_confirm_box = nil
            if btn_label == "确定" then
                pending_uninstall = app.id
                sys.publish("APP_STORE_UNINSTALL", app.id)
            end
        end
    })
    action_confirm_box:show()
end

-- ==================== 密码验证 / 设置弹窗 ====================

local function make_dark_keyboard()
    --[[键盘同样要避让视频区（居中弹窗那套避让对它不适用：键盘是贴底的）：
        横屏把整块键盘挪进右列（宿主容器跟着右列走）；竖屏视频通栏没有「右边」，而键盘的
        y 语义是「距父容器底部的偏移」（0 = 贴底，只能取负往上挪、没法下移），只能压 h 让它
        待在视频带以下。]]
    local kx, kw = 0, screen_w
    local kh = math.floor(200 * density_scale_val)
    if VP.enabled then
        kx = content_x + pad + right_x
        kw = right_w
    elseif VP.portrait then
        local room = screen_h - (VP.y + VP.h) - math.floor(8 * density_scale_val)
        if kh > room then kh = math.max(room, 120) end
    end

    --[[键盘专用宿主容器：让「键盘的父对象宽 == 键盘宽」（横屏即右列宽）

    两个附属件的真实宽度来源（2026-11-07 逐条对 C 源码核对，别再笼统记成「都取父宽」）：
      · 拼音候选栏 cand_panel —— 确实取父宽。lv_ime_pinyin.c:547-549 把它建在键盘下、宽高
        写死 LV_PCT(100) / LV_PCT(8)；随后 lv_ime_pinyin_set_keyboard() 第 436 行把它改挂到
        **键盘的父对象**上（与键盘平级）。LV_PCT 是样式里的百分比标记、不是定死的像素，
        每次 lv_obj_refr_size 都按「当时的父对象内容宽」重新解析（lv_obj_pos.c:95-106），
        所以最终宽度 = 父对象内容宽。父宽一旦不等于键盘宽，候选栏就比键盘宽，又按
        OUT_TOP_MID 贴键盘居中（lv_ime_pinyin.c:438），左右同时溢出。
      · 输入预览框 preview_ta / container —— 与父宽无关。C 侧按**键盘自身宽度**设
        （luat_airui_keyboard.c:384-390 的 lv_obj_get_width(keyboard)），再 OUT_TOP_MID 贴
        键盘顶（同文件 398 行）。键盘挪去哪它跟去哪，本身不用管。
    直接挂本页根容器时，候选栏会按整屏宽铺开：横屏键盘只占右列，候选栏居中贴键盘后
    左半截压到视频带上、右半截越出屏幕，正是要避开硬件视频层却反而撞上去。

    宿主高度必须把「键盘 + 输入预览条 + 拼音候选栏」整段圈进去：LVGL 默认把子对象裁到父
    对象边界（lv_refr.c:140-148，未开 LV_OBJ_FLAG_OVERFLOW_VISIBLE 时子对象一律裁到父矩形），
    而候选栏画在键盘上方、超出宿主矩形就会被整条裁没。候选栏高 = 宿主高的 8%
    （lv_ime_pinyin.c:549 写死 LV_PCT(8)），输入预览条高取 C 侧默认 preview_height=40，故按
    (kh + 40) / 0.88 反解，留 12% 余量兜住取整。

    键盘 x 不是绝对坐标：lv_keyboard 构造里 lv_obj_align(obj, LV_ALIGN_BOTTOM_MID)
    （lv_keyboard.c:451），此后 x / y 都是相对「父内容区底部居中」的偏移
    （lv_obj_pos.c:685-688：x += pw/2 - w/2、y += ph - h）。宿主宽恰好等于键盘宽时
    x = 0 正好落在宿主左缘，也就是右列左缘。

    风险（已知，Lua 侧没法根除，只能收窄影响面）：宿主是 lv_obj，构造时自带
    LV_OBJ_FLAG_CLICKABLE + SCROLLABLE（lv_obj.c:573-578），而 airui.container 不暴露改标志
    的接口（theme.box 传 scrollable / clip_corner 也不生效），所以宿主矩形内的触摸会被它
    吞掉、落不到下面的右列控件上。两处收窄：① 矩形只取键盘带、不铺满右列；② 与键盘同生
    共死，destroy_context_ui 一起销毁，密码弹窗一关就不再挡。]]
    local host_h = math.ceil((kh + 40) / 0.88)          -- 40 = C 侧 preview_height 默认值
    context_keyboard_host = theme.box(main_container, {
        x = kx, y = screen_h - host_h, w = kw, h = host_h,
    })

    return theme.keyboard({
        parent = context_keyboard_host,
        x = 0, y = 0,
        w = kw, h = kh,
        mode = "text", auto_hide = true, preview = true,
        on_commit = function(self) self:hide() end,
    })
end

local function show_password_verify_popup(title_str, on_confirm, on_cancel)
    destroy_context_ui()
    local d = density_scale_val
    local win_w = math.floor(screen_w * 0.80)
    local header_h = math.floor(46 * d)
    local pad_in = math.floor(16 * d)
    local input_h = math.floor(44 * d)
    local btn_h = math.floor(40 * d)
    local label_h = math.floor(22 * d)
    local gap = math.floor(12 * d)
    local win_h = header_h + pad_in * 2 + label_h + gap + input_h + gap + btn_h

    --[[视频区启用时挪出视频范围（居中弹窗会跟越出画面区的视频抢位置，谁后建谁在上）。
        airui.win 的 auto_center 会覆盖 x/y，给了坐标就必须把它关掉。]]
    local pos = place_dialog(win_w, win_h)
    if pos then
        -- 可用高度比原计划矮时等比压缩内边距与控件高，别让按钮被裁出窗口
        if pos.h < win_h then
            local s = (pos.h - header_h) / (win_h - header_h)
            pad_in  = math.max(math.floor(pad_in * s), 6)
            label_h = math.max(math.floor(label_h * s), 15)
            gap     = math.max(math.floor(gap * s), 4)
            input_h = math.max(math.floor(input_h * s), 28)
            btn_h   = math.max(math.floor(btn_h * s), 28)
        end
        win_w, win_h = pos.w, pos.h
    end

    context_keyboard = make_dark_keyboard()

    local win = airui.win({
        parent = airui.screen, title = title_str,
        w = win_w, h = win_h, close_btn = false, auto_center = (pos == nil),
        x = pos and pos.x, y = pos and pos.y,
        style = dialog_style(),
        on_close = function()
            destroy_context_ui()
            if on_cancel then on_cancel() end
        end,
    })
    context_verify_win = win

    theme.label(win, { x = pad_in, y = pad_in, w = win_w - 2 * pad_in, h = label_h,
        text = "请输入密码", size = theme.F.body, color = theme.C.t2, align = airui.TEXT_ALIGN_CENTER })

    local pwd_input = theme.input({
        parent = win, x = pad_in, y = pad_in + label_h + gap,
        w = win_w - 2 * pad_in, h = input_h,
        text = "", placeholder = "请输入密码", max_len = 16,
        font_size = math.max(16, math.floor(18 * d)), keyboard = context_keyboard,
    })

    local by = pad_in + label_h + gap + input_h + gap
    local btn_w = math.floor((win_w - 2 * pad_in - gap) / 2)
    theme.ghost_button(win, { x = pad_in, y = by, w = btn_w, h = btn_h, text = "取消",
        on_click = function() destroy_context_ui(); if on_cancel then on_cancel() end end })
    theme.button(win, { x = pad_in + btn_w + gap, y = by, w = btn_w, h = btn_h, text = "确定",
        on_click = function()
            local pwd = pwd_input:get_text() or ""
            destroy_context_ui()
            if on_confirm then on_confirm(pwd) end
        end })
end

local function show_password_set_popup(on_confirm, on_cancel)
    destroy_context_ui()
    local d = density_scale_val
    local win_w = math.floor(screen_w * 0.80)
    local header_h = math.floor(46 * d)
    local pad_in = math.floor(16 * d)
    local input_h = math.floor(44 * d)
    local btn_h = math.floor(40 * d)
    local label_h = math.floor(22 * d)
    local gap = math.floor(10 * d)
    local win_h = header_h + pad_in * 2 + label_h + gap + input_h + gap + btn_h

    --[[视频区启用时挪出视频范围（居中弹窗会跟越出画面区的视频抢位置，谁后建谁在上）。
        airui.win 的 auto_center 会覆盖 x/y，给了坐标就必须把它关掉。]]
    local pos = place_dialog(win_w, win_h)
    if pos then
        -- 可用高度比原计划矮时等比压缩内边距与控件高，别让按钮被裁出窗口
        if pos.h < win_h then
            local s = (pos.h - header_h) / (win_h - header_h)
            pad_in  = math.max(math.floor(pad_in * s), 6)
            label_h = math.max(math.floor(label_h * s), 15)
            gap     = math.max(math.floor(gap * s), 4)
            input_h = math.max(math.floor(input_h * s), 28)
            btn_h   = math.max(math.floor(btn_h * s), 28)
        end
        win_w, win_h = pos.w, pos.h
    end

    context_keyboard = make_dark_keyboard()

    local win = airui.win({
        parent = airui.screen, title = "设置自启密码",
        w = win_w, h = win_h, close_btn = false, auto_center = (pos == nil),
        x = pos and pos.x, y = pos and pos.y,
        style = dialog_style(),
        on_close = function()
            destroy_context_ui()
            if on_cancel then on_cancel() end
        end,
    })
    context_password_win = win

    theme.label(win, { x = pad_in, y = pad_in, w = win_w - 2 * pad_in, h = label_h,
        text = "新密码（留空则清除密码）", size = theme.F.body, color = theme.C.t2 })

    local new_pwd_input = theme.input({
        parent = win, x = pad_in, y = pad_in + label_h + gap,
        w = win_w - 2 * pad_in, h = input_h,
        text = "", placeholder = "请输入新密码或留空", max_len = 16,
        font_size = math.max(16, math.floor(18 * d)), keyboard = context_keyboard,
    })

    local by = pad_in + label_h + gap + input_h + gap
    local btn_w = math.floor((win_w - 2 * pad_in - gap) / 2)
    theme.ghost_button(win, { x = pad_in, y = by, w = btn_w, h = btn_h, text = "取消",
        on_click = function() destroy_context_ui(); if on_cancel then on_cancel() end end })
    theme.button(win, { x = pad_in + btn_w + gap, y = by, w = btn_w, h = btn_h, text = "保存",
        on_click = function()
            local new_pwd = new_pwd_input:get_text() or ""
            destroy_context_ui()
            if on_confirm then on_confirm(new_pwd) end
        end })
end

-- ==================== 自启流程 ====================

local function handle_set_auto_start(app)
    if auto_start_has_password then
        show_password_verify_popup("验证密码以设置自启", function(pwd)
            sys.publish("AUTOSTART_SET_TARGET_AND_ENABLE", app.path, pwd)
        end)
    else
        local dw = math.min(math.floor(screen_w * 0.80), 420)
        local dh = math.floor(screen_h * 0.28)
        local pos = place_dialog(dw, dh)      -- 视频区启用时挪出视频范围
        action_confirm_box = airui.msgbox({
            w = pos and pos.w or dw,
            h = pos and pos.h or dh,
            x = pos and pos.x,
            y = pos and pos.y,
            style = { text_font_size = math.max(16, math.floor(16 * density_scale_val)) },
            title = "设为自启应用",
            text = "确认将 " .. (app.name or "未知") .. " 设为开机自启吗？\n\n无密码保护的应用可被任意取消自启。",
            buttons = { "直接开启", "设置密码", "取消" },
            on_action = function(self, btn_label)
                self:destroy()
                action_confirm_box = nil
                if btn_label == "直接开启" then
                    sys.publish("AUTOSTART_SET_TARGET_AND_ENABLE", app.path, "")
                elseif btn_label == "设置密码" then
                    show_password_set_popup(function(new_password)
                        sys.publish("AUTOSTART_SET_PASSWORD", "", new_password or "")
                        sys.publish("AUTOSTART_SET_TARGET_AND_ENABLE", app.path, new_password or "")
                    end)
                end
            end
        })
        action_confirm_box:show()
    end
end

local function handle_cancel_auto_start(app)
    if auto_start_has_password then
        show_password_verify_popup("验证密码以取消自启", function(pwd)
            sys.publish("AUTOSTART_SET_ENABLED", false, pwd)
        end)
    else
        sys.publish("AUTOSTART_SET_ENABLED", false, "")
    end
end

-- ==================== 长按上下文菜单 ====================

show_app_context_menu = function(app)
    destroy_context_ui()
    local d = density_scale_val
    local is_auto = auto_start_enabled and (auto_start_target == app.path)
    local win_w = math.floor(screen_w * 0.62)
    local header_h = math.floor(46 * d)
    local pad_in = math.floor(16 * d)
    local item_h = math.floor(42 * d)
    local item_gap = math.floor(8 * d)
    local icon_size = math.floor(44 * d)
    local gap = math.floor(10 * d)
    local cancel_h = math.floor(40 * d)
    local auto_h = math.floor(20 * d)     -- 「已设为开机自启」那行提示的高度

    local items = {}
    if is_auto then
        items = { { text = "取消自启动", color = theme.C.amber, action = "cancel_auto" },
                  { text = "卸载应用",   color = theme.C.rose,  action = "uninstall" } }
    else
        items = { { text = "设为自启",   color = theme.C.amber, action = "set_auto" },
                  { text = "卸载应用",   color = theme.C.rose,  action = "uninstall" } }
    end

    local auto_label_h = is_auto and (auto_h + gap) or 0
    local win_h = header_h + pad_in * 2 + icon_size + gap + auto_label_h
        + #items * (item_h + item_gap) + gap + cancel_h

    --[[视频区启用时挪出视频范围（居中弹窗会跟越出画面区的视频抢位置，谁后建谁在上）；
        airui.win 的 auto_center 会覆盖 x/y，给了坐标就必须把它关掉。]]
    local pos = place_dialog(win_w, win_h)
    if pos then
        --[[可用高度比原计划矮（竖屏视频带以下就那么点高）时等比压缩内边距与条目高，
            压完再按实算一遍高度 —— 宁可挤一点也不让「取消」按钮被裁出窗口。]]
        if pos.h < win_h then
            local s = (pos.h - header_h) / (win_h - header_h)
            pad_in    = math.max(math.floor(pad_in * s), 6)
            item_h    = math.max(math.floor(item_h * s), 26)
            item_gap  = math.max(math.floor(item_gap * s), 3)
            icon_size = math.max(math.floor(icon_size * s), 24)
            gap       = math.max(math.floor(gap * s), 4)
            cancel_h  = math.max(math.floor(cancel_h * s), 26)
            auto_h    = math.max(math.floor(auto_h * s), 14)
            auto_label_h = is_auto and (auto_h + gap) or 0
            win_h = math.min(pos.h, header_h + pad_in * 2 + icon_size + gap + auto_label_h
                + #items * (item_h + item_gap) + gap + cancel_h)
        end
        win_w = pos.w
    end

    local win = airui.win({
        parent = airui.screen, title = app.name or "未知",
        w = win_w, h = win_h, close_btn = true, auto_center = (pos == nil),
        x = pos and pos.x, y = pos and pos.y,
        style = dialog_style(),
        on_close = function() context_menu_win = nil end,
    })
    context_menu_win = win

    local y = pad_in
    theme.image(win, { src = app.icon, x = math.floor((win_w - icon_size) / 2), y = y,
        w = icon_size, h = icon_size })
    y = y + icon_size + gap

    if is_auto then
        -- 原文本 "● 已设为开机自启" 里的 "●"(U+25CF) 内置字库不含该字形，去掉该字符；
        -- 状态语义改由琥珀色承担（弹窗内居中的单行提示，加圆点会导致定位依赖文字实测宽度）
        theme.label(win, { x = pad_in, y = y, w = win_w - 2 * pad_in, h = auto_h,
            text = "已设为开机自启", size = theme.F.body, color = theme.C.amber,
            align = airui.TEXT_ALIGN_CENTER })
        y = y + auto_h + gap
    end

    for _, item in ipairs(items) do
        theme.ghost_button(win, {
            x = pad_in, y = y, w = win_w - 2 * pad_in, h = item_h,
            text = item.text, fg = item.color,
            on_click = function()
                destroy_context_ui()
                if item.action == "set_auto" then handle_set_auto_start(app)
                elseif item.action == "cancel_auto" then handle_cancel_auto_start(app)
                elseif item.action == "uninstall" then handle_uninstall_app(app) end
            end,
        })
        y = y + item_h + item_gap
    end

    y = y + gap
    theme.ghost_button(win, { x = pad_in, y = y, w = win_w - 2 * pad_in, h = cancel_h,
        text = "取消", on_click = function() destroy_context_ui() end })
end

local function on_auto_start_password_result(success, msg)
    if not success then
        action_confirm_box = show_info_box("提示", msg or "操作失败", { "确定" },
            function(self) self:destroy(); action_confirm_box = nil end)
    end
end

-- ==================== 重复应用检测 ====================

local STORAGE_LABELS = {
    internal = "内置文件系统", sd_tf = "SD/TF卡",
    little_flash = "外挂Flash", nand_flash = "外挂Flash",
}

local function check_duplicates()
    local dup, dup_count = exapp.list_duplicates()
    if dup_count == 0 then return end
    local idx = 0
    local app_list = {}
    for app_name, entries in pairs(dup) do
        idx = idx + 1
        app_list[idx] = { app_name = app_name, entries = entries }
    end
    log.warn("idle_win", "duplicate apps detected:", dup_count)

    local function format_size(kb)
        if not kb or kb == 0 then return "未知" end
        if kb >= 1024 then return string.format("%.1f MB", kb / 1024) end
        return math.floor(kb) .. " KB"
    end

    local current = 0
    local function process_next()
        current = current + 1
        if current > #app_list then load_external_apps() return end
        local item = app_list[current]
        local entries = item.entries
        local cn_name = entries[1].cn_name or item.app_name
        local lines = {}
        local buttons = {}
        for _, entry in ipairs(entries) do
            local label = STORAGE_LABELS[entry.storage_type] or entry.storage_type
            lines[#lines + 1] = label .. "：" .. format_size(entry.origin_size_kb)
            buttons[#buttons + 1] = "保留" .. label
        end
        lines[#lines + 1] = ""
        lines[#lines + 1] = "未保留的副本将被自动删除。"
        local dw = math.min(math.floor(screen_w * 0.85), 480)
        local dh = math.floor(screen_h * 0.40)
        local pos = place_dialog(dw, dh)      -- 视频区启用时挪出视频范围
        local box = airui.msgbox({
            w = pos and pos.w or dw,
            h = pos and pos.h or dh,
            x = pos and pos.x,
            y = pos and pos.y,
            style = { text_font_size = math.max(16, math.floor(16 * density_scale_val)) },
            title = "重复应用",
            text = "应用：" .. cn_name .. "\n\n" .. table.concat(lines, "\n"),
            buttons = buttons,
            on_action = function(self, btn_label)
                self:destroy()
                for _, entry in ipairs(entries) do
                    local label = STORAGE_LABELS[entry.storage_type] or entry.storage_type
                    if btn_label == "保留" .. label then
                        local ok, err = exapp.resolve_duplicate(item.app_name, entry.storage_type)
                        if not ok then
                            log.warn("idle_win", "resolve_duplicate failed:", item.app_name, err)
                            show_info_box("操作失败", err or "未知错误", { "确定" },
                                function(b) b:destroy(); process_next() end)
                            return
                        end
                        process_next()
                        return
                    end
                end
                process_next()
            end
        })
        box:show()
    end
    process_next()
end

-- ==================== 安装更新 ====================

local app_rebuild_pending = false
local app_cache_dirty = false

local function on_installed_updated()
    app_cache_dirty = true
    if not app_rebuild_pending then
        app_rebuild_pending = true
        sys.timerStart(function()
            app_rebuild_pending = false
            if app_cache_dirty then
                app_cache_dirty = false
                load_external_apps()
            end
        end, 500)
    end
end

-- ==================== FOTA 升级弹窗 ====================

local function fota_msgbox(title, text, buttons, on_ok_label, ok_event)
    local dw = math.min(math.floor(screen_w * 0.80), 420)
    local dh = math.floor(screen_h * 0.25)
    local pos = place_dialog(dw, dh)      -- 视频区启用时挪出视频范围
    local box = airui.msgbox({
        w = pos and pos.w or dw,
        h = pos and pos.h or dh,
        x = pos and pos.x,
        y = pos and pos.y,
        style = { text_font_size = math.max(16, math.min(20, math.floor(screen_h * 0.026))) },
        title = title, text = text, buttons = buttons,
        on_action = function(self, btn_label)
            self:destroy()
            if btn_label == on_ok_label then sys.publish(ok_event) end
        end
    })
    box:show()
end

local function show_fota_reboot_prompt(message)
    if _G._fota_settings_open then return end
    fota_msgbox("固件更新", message or "升级包已下载完成，是否重启设备进行升级？",
        { "稍后重启", "立即重启" }, "立即重启", "FOTA_CONFIRM_REBOOT")
end

local function show_fota_download_prompt(message)
    if _G._fota_settings_open then return end
    fota_msgbox("固件更新", message or "检测到新版本，是否下载升级？",
        { "取消", "开始下载" }, "开始下载", "FOTA_DOWNLOAD_START")
end

-- ==================== 状态刷新 ====================

local function update_time_date(time_str, date_str, weekday_str)
    if time_str then status_cache.time = time_str end
    if date_str then status_cache.date = date_str end
    if weekday_str then status_cache.weekday = weekday_str end
    if big_time_label then big_time_label:set_text(status_cache.time) end
    if date_label then date_label:set_text(status_cache.weekday .. " | " .. status_cache.date) end
    if status_time_label then status_time_label:set_text(status_cache.time) end
end

local function update_wifi_icon(level)
    -- 图标只有 wifixinhao0-5 六张：0=断开（带斜杠），1-5=信号格。
    -- 越界会拼出不存在的文件名，set_src 失败就保留原图，表现为"图标不动"。
    level = tonumber(level)
    if not level then return end
    if level < 0 then level = 0 elseif level > 5 then level = 5 end
    status_cache.wifi_level = level
    if wifi_icon then wifi_icon:set_src("/luadb/wifixinhao" .. level .. ".png") end
end

local function update_mobile_icon(level)
    if level == nil then return end
    status_cache.mobile_level = level
    if mobile_icon then
        local ii
        if level == -1 then ii = 6 elseif level == 1 then ii = 5 else ii = level - 1 end
        mobile_icon:set_src("/luadb/4Gxinhao" .. ii .. ".png")
    end
end

local function update_ethernet_icon(state)
    if not ethernet_icon then return end
    if state == 1 then ethernet_icon:set_src("/luadb/ethernet.png")
    elseif state == 2 then ethernet_icon:set_src("/luadb/ethernet_link_down.png")
    else ethernet_icon:set_src("/luadb/ethernet_fault.png") end
end

--[[
按网络开关显隐顶栏网络图标
airui.image 没有 hide/open/set_hidden，显隐只能作用在外层透明容器上
]]
local function apply_net_icons()
    local list = net_manager.list_networks()
    if not list or #list == 0 then return end
    local group_on = { wifi = false, eth = false, ["4g"] = false }
    for _, item in ipairs(list) do
        if item.enabled then group_on[item.group] = true end
    end
    if wifi_icon_box then wifi_icon_box:set_hidden(not group_on.wifi) end
    if mobile_icon_box then mobile_icon_box:set_hidden(not group_on["4g"]) end
    if ethernet_icon_box then ethernet_icon_box:set_hidden(not group_on.eth) end
end

--[[
创建顶栏网络图标：外层透明容器承载显隐，内层 image 承载 set_src
]]
local function make_net_icon(parent, src, x, y, size)
    local box = theme.box(parent, { x = x, y = y, w = size, h = size })
    local img = theme.image(box, { src = src, x = 0, y = 0, w = size, h = size })
    return box, img
end

-- ==================== 电池充电动画 ====================

local charge_anim_timer = nil
local charge_anim_value = 0
local charge_anim_active = false

local function stop_charge_anim()
    if charge_anim_timer then sys.timerStop(charge_anim_timer); charge_anim_timer = nil end
    charge_anim_active = false
end

local function start_charge_anim()
    stop_charge_anim()
    charge_anim_value = 0
    charge_anim_active = true
    charge_anim_timer = sys.timerLoopStart(function()
        if not battery_bar then stop_charge_anim() return end
        charge_anim_value = charge_anim_value + 4
        if charge_anim_value > 100 then charge_anim_value = 0 end
        battery_bar:set_value(charge_anim_value)
    end, 100)
end

local function on_status_battery(data)
    if not data or not battery_bar or not battery_label then return end
    local level = data.level or 0
    if not data.present then
        stop_charge_anim()
        battery_bar:set_value(0)
        battery_label:set_text("--")
        return
    end
    battery_label:set_text(level .. "%")
    if data.charging then
        battery_bar:set_indicator_color(theme.C.green)
        if not charge_anim_active then start_charge_anim() end
    else
        stop_charge_anim()
        battery_bar:set_value(level)
        if level < 20 then battery_bar:set_indicator_color(theme.C.rose)
        elseif level < 50 then battery_bar:set_indicator_color(theme.C.amber)
        else battery_bar:set_indicator_color(theme.C.green) end
    end
end

-- ==================== 页面构建 ====================

local function build_rail(parent)
    -- 每次重建都重置引用表：旧控件随 main_container 一并销毁，留着就是悬空引用
    rail_items = {}
    if not use_rail then return end
    --[[左栏底色读 theme.C.rail_bg，不再借用 theme.C.white
    （借用 white 的后果见 ui_theme.lua 的 M.C.rail_bg 注释）]]
    rail_container = theme.box(parent, { x = 0, y = 0, w = rail_w, h = screen_h,
        color = theme.C.rail_bg, opa = theme.OPA.rail })
    local rail = rail_container

    -- 品牌图片直接显示，不叠加卡片底色或内缩。
    local bs = clamp(math.floor(rail_w * 0.42), 32, 44)
    theme.image(rail, {
        icon = "brand",
        x = math.floor((rail_w - bs) / 2), y = pad, w = bs, h = bs,
    })

    -- 内置应用快捷入口（替代原导航项）
    local iw = math.floor(rail_w * 0.90)
    local gap = math.floor(6 * density_scale_val)            -- 设计稿 6
    --[[项高按数量自适应：内置应用项 + 底部「桌面」项都要落在栏内。
    溢出的控件会顶出父容器，而 LVGL 容器天生带 SCROLLABLE，一溢出整条左栏就会长出滑动条。]]
    local ih = clamp(math.floor(screen_h * 0.087), 46, 56)   -- 设计稿 52
    local top = pad + bs + pad
    local fit_h = math.floor((screen_h - pad - top - #builtin_apps * gap) / (#builtin_apps + 1))
    if fit_h < ih then ih = clamp(fit_h, 32, 56) end
    local y = top

    for _, b in ipairs(builtin_apps) do
        local item = theme.card(rail, {
            x = math.floor((rail_w - iw) / 2), y = y, w = iw, h = ih,
            radius = theme.R.md,
            color = theme.C.surface, opa = 0,
            on_click = function() open_builtin(b.win) end,
        })
        --[[选中态底块：必须**先于**图标与文字创建，才能落在 z 序最底层、不遮挡它们。
        默认隐藏，由 set_rail_active 切换显隐（就地改属性，不重建 rail）。
        底块自身不挂 on_click，点击会冒泡到 item 上。]]
        local hl = theme.box(item, {
            x = 0, y = 0, w = iw, h = ih,
            color = theme.C.amber, opa = theme.OPA.rail_active, radius = theme.R.md,
        })
        pcall(function() hl:set_hidden(true) end)
        rail_items[b.win] = { hl = hl }
        -- 重建后按当前激活项恢复高亮（换肤重建 / 从内置应用返回时都需要）
        if active_menu == b.win then
            pcall(function() hl:set_hidden(false) end)
        end

        local isz = math.floor(ih * 0.42)
        theme.image(item, { icon = b.icon, placeholder = true, x = math.floor((iw - isz) / 2),
            y = math.floor(ih * 0.18), w = isz, h = isz })
        theme.label(item, {
            x = 0, y = math.floor(ih * 0.56), w = iw, h = ih - math.floor(ih * 0.56),
            text = b.name, px_size = clamp(math.floor(screen_h * 0.018), theme.FONT_MIN, 20),
            --[[左栏标签读 t2 而不是 t3

            左栏底色是「rail_bg 叠在主题 bg 上」的合成色，比纯 bg 亮一档；
            t3 是弱文字档，在两套玻璃主题的合成左栏上只有 2.3 / 2.9:1（低于 3:1 下限）。
            t2 在全部 9 套主题的左栏上都 ≥ 4.6:1，而且左栏标签本就是主导航文案，
            语义上对应「次级文字」而非「弱文字」。]]
            color = theme.C.black, align = airui.TEXT_ALIGN_CENTER,
        })
        y = y + ih + gap
    end

    --[[底部「桌面」入口（设计稿里这个位置是用户头像，换成导航项更实用）：
    它不发布 OPEN_xxx_WIN，只负责把当前一级菜单的整棵子树清掉、回桌面态。

    固定在栏底，与内置应用之间留出空白做视觉分隔。放不下就跳过。]]
    local home_y = screen_h - pad - ih
    if y <= home_y then
        local item = theme.card(rail, {
            x = math.floor((rail_w - iw) / 2), y = home_y, w = iw, h = ih,
            radius = theme.R.md,
            color = theme.C.surface, opa = 0,
            on_click = go_desktop,
        })
        -- 选中底块必须先于图标/文字创建，才落在 z 序最底层（与内置应用项同一套约定）
        local hl = theme.box(item, {
            x = 0, y = 0, w = iw, h = ih,
            color = theme.C.amber, opa = theme.OPA.rail_active, radius = theme.R.md,
        })
        pcall(function() hl:set_hidden(true) end)
        rail_items[DESKTOP_KEY] = { hl = hl }
        if active_menu == nil then
            pcall(function() hl:set_hidden(false) end)
        end

        local isz = math.floor(ih * 0.42)
        -- desktop.png 尚未提供时按占位块绘制（与品牌块、应用项同一套兜底）
        theme.image(item, { icon = "desktop", placeholder = true, x = math.floor((iw - isz) / 2),
            y = math.floor(ih * 0.18), w = isz, h = isz })
        theme.label(item, {
            x = 2, y = math.floor(ih * 0.56), w = iw - 4, h = ih - math.floor(ih * 0.56),
            text = "桌面", px_size = clamp(math.floor(screen_h * 0.018), theme.FONT_MIN, 20),
            color = theme.C.black, align = airui.TEXT_ALIGN_CENTER,
        })
    else
        log.warn("idle_win", "左栏放不下「桌面」入口（内置应用过多），已跳过")
    end

end

--[[更新左栏一级菜单高亮

@param win string|nil 当前激活的内置应用 win 名；nil = 桌面态

桌面态不是「没有任何高亮」，而是高亮栏底的「桌面」项 —— 一级菜单里始终恰好有一项
处于选中态，用户才能一眼看出自己停在哪一层。
只切换选中底块的显隐，不重建 rail —— 重建会让整条左栏闪一下，
而且 rail 重建时机应由 idle 重新获得焦点（换肤）决定，不该由一次点击触发。]]
set_rail_active = function(win)
    active_menu = win
    local target = win or DESKTOP_KEY
    for k, ref in pairs(rail_items) do
        if ref.hl then
            pcall(function() ref.hl:set_hidden(k ~= target) end)
        end
    end
end

local function build_status_bar(parent)
    -- 方案A：宽屏时状态栏只落在右侧信息列内（与左侧视频同高起点），不再横跨整屏
    local bar_x = VP.enabled and (content_x + pad + right_x) or (content_x + pad)
    local bar_w = VP.enabled and right_w or (content_w - 2 * pad)
    local isz = math.floor(status_h * 0.62)
    local icon_y = math.floor((status_h - isz) / 2)
    local gap = clamp(math.floor(8 * density_scale_val), 6, 12)
    local time_fs = theme.fs("label")
    local time_h = time_fs + 4
    local time_w = math.max(theme.dp(66), math.floor(time_fs * 3.3))
    status_time_slot = theme.label(parent, {
        x = bar_x + math.floor((bar_w - time_w) / 2),
        y = pad + math.floor((status_h - time_h) / 2),
        w = time_w, h = time_h,
        text = status_cache.time, px_size = time_fs,
        color = theme.C.t1, align = airui.TEXT_ALIGN_CENTER,
    })
    status_time_label = status_time_slot
    local rx = bar_w

    if has_battery then
        local bw = math.floor(54 * density_scale_val)
        local bh = math.max(math.floor(status_h * 0.58), theme.fs("caption") + 3)
        rx = rx - bw - gap
        battery_container = theme.box(parent, {
            x = bar_x + rx, y = pad + math.floor((status_h - bh) / 2), w = bw, h = bh,
            color = theme.C.black, opa = 0, radius = bh,
        })
        battery_bar = airui.bar({
            parent = battery_container, x = 0, y = 0, w = bw, h = bh,
            min = 0, max = 100, value = 0,
            indicator_color = theme.C.green, bg_color = theme.C.stroke_soft, radius = bh,
        })
        battery_label = theme.label(battery_container, {
            x = 0, y = 0, w = bw, h = bh, text = "--",
            px_size = math.max(16, math.floor(11 * density_scale_val)),
            color = theme.C.t1, align = airui.TEXT_ALIGN_CENTER,
        })
    end

    if has_eth then
        rx = rx - isz - gap
        ethernet_icon_box, ethernet_icon = make_net_icon(parent,
            "/luadb/ethernet_link_down.png", bar_x + rx, pad + icon_y, isz)
    end
    if has_4g then
        rx = rx - isz - gap
        mobile_icon_box, mobile_icon = make_net_icon(parent,
            "/luadb/4Gxinhao6.png", bar_x + rx, pad + icon_y, isz)
    end
    if has_wifi then
        rx = rx - isz - gap
        wifi_icon_box, wifi_icon = make_net_icon(parent,
            "/luadb/wifixinhao0.png", bar_x + rx, pad + icon_y, isz)
    end
end

-- 前置声明：build_clock_card 要在下面三个定义之前引用它们，
-- 不前置会捕获到全局的 nil（与 update_pager 那次同类问题）。
local WEATHER_STYLES, WEATHER_STYLE_DEFAULT, weather_ui
local function build_clock_card(parent)
    -- 方案A：时钟卡是右列第 2 块（状态栏下方），不再与视频同高起点
    local cx = VP.enabled and (content_x + pad + right_x) or (content_x + pad)
    local cw = VP.enabled and right_w or (content_w - 2 * pad)
    local y = VP.enabled and (pad + status_h + col_gap) or (pad + status_h + pad)
    local card = theme.card(parent, {
        x = cx, y = y, w = cw, h = clock_h,
        color = theme.C.surface, opa = theme.STYLE.dark and 185 or 146,
    })
    clock_card = card

    -- 内部度量：全部由卡片高度推导，保证「英雄字 + 日期」与右侧二维码都不被裁切
    local pad_in = clamp(math.floor(clock_h * 0.10), 16, 26)
    local hero = clamp(math.floor(clock_h * 0.40), 72, 112)
    local fs_date = clamp(math.floor(clock_h * 0.11), 22, 30)
    local date_h = fs_date + 4
    local gap = math.floor(4 * density_scale_val)
    local left_w = math.floor(cw / 2) - 2 * pad_in
    local text_block_h = hero + gap + date_h
    local text_y = math.floor((clock_h - text_block_h) / 2)

    big_time_label = theme.label(card, {
        x = pad_in, y = text_y, w = left_w, h = hero + 2,
        text = status_cache.time, px_size = hero, color = theme.C.t1, align = airui.TEXT_ALIGN_CENTER,
    })
    date_label = theme.label(card, {
        x = pad_in, y = text_y + hero + gap, w = left_w, h = date_h,
        text = status_cache.weekday .. " | " .. status_cache.date,
        px_size = fs_date, color = theme.C.t2, align = airui.TEXT_ALIGN_CENTER,
    })

    -- ========== 右侧：天气（图标 + 温度 + 地点|状况）==========
    -- 按现有竖屏工程的桌面形制：左时钟/日期、右天气，中间一条竖分隔线。
    -- 原先是「资料中心 + 二维码」，这里换成天气；独立的 weather 卡不再出（weather_h 已置 0）。
    local mid_x = math.floor(cw * 0.50)
    theme.box(card, {
        x = mid_x, y = pad_in, w = 2, h = clock_h - pad_in * 2,
        color = theme.C.divider, opa = theme.OPA.divider, radius = 0,
    })

    local wx = mid_x + math.floor(18 * density_scale_val)
    local ww = cw - wx - pad_in
    local fs_temp = clamp(math.floor(clock_h * 0.34), 28, 52)   -- 温度（英雄字）
    local fs_info = clamp(math.floor(clock_h * 0.15), theme.FONT_MIN, 24)  -- 地点|状况
    local icon_sz = clamp(math.floor(clock_h * 0.30), 32, 56)

    local st = WEATHER_STYLES[weather_cache.condition] or WEATHER_STYLE_DEFAULT
    local icon_x = wx
    local icon_y = pad_in + math.floor((clock_h - pad_in * 2 - icon_sz) / 2)
    weather_ui.icon_img = theme.image(card, {
        x = icon_x, y = icon_y, w = icon_sz, h = icon_sz, icon = st.icon,
    })

    local tx = icon_x + icon_sz + math.floor(10 * density_scale_val)
    local tw = cw - tx - pad_in
    local block_h = (fs_temp + 3) + math.floor(4 * density_scale_val) + (fs_info + 3)
    local ty = pad_in + math.floor((clock_h - pad_in * 2 - block_h) / 2)
    if ty < pad_in then ty = pad_in end

    weather_ui.temps[1] = theme.label(card, {
        x = tx, y = ty, w = tw, h = fs_temp + 3,
        -- weather_cache.temp 已带量纲（初值 "26℃"，数据源在 :2053 也会补 ℃），
        -- 这里不能再拼一次，否则显示成 "26℃℃"。
        text = tostring(weather_cache.temp or ""),
        px_size = fs_temp, color = theme.C.t1, align = airui.TEXT_ALIGN_LEFT,
    })
    weather_ui.icon_text = theme.label(card, {
        x = tx, y = ty + (fs_temp + 3) + math.floor(4 * density_scale_val), w = tw, h = fs_info + 3,
        text = (weather_cache.city or "") .. "  " .. (weather_cache.condition or ""),
        px_size = fs_info, color = theme.C.t2, align = airui.TEXT_ALIGN_LEFT,
    })
end

-- 「文件管理」快捷条：图标 + 标题 + 说明 + 打开按钮。
-- 现有竖屏工程桌面有这一条，factory_new 没有，按竖屏形制补上。
local function build_files_row(parent)
    if files_h <= 0 then return end
    local fx = VP.enabled and (content_x + pad + right_x) or (content_x + pad)
    local fw = VP.enabled and right_w or (content_w - 2 * pad)
    local card = theme.card(parent, {
        x = fx, y = weather_y, w = fw, h = files_h,
    })
    local pad_in = clamp(math.floor(files_h * 0.18), 10, 16)
    local icon_sz = clamp(math.floor(files_h * 0.68), 32, 56)
    theme.image(card, {
        x = pad_in, y = math.floor((files_h - icon_sz) / 2),
        w = icon_sz, h = icon_sz, icon = "file",
    })

    local tx = pad_in + icon_sz + math.floor(12 * density_scale_val)
    local fs_t = clamp(math.floor(files_h * 0.30), theme.FONT_MIN, 24)
    local fs_d = clamp(math.floor(files_h * 0.22), theme.FONT_MIN, 19)
    local btn_w = clamp(math.floor(fw * 0.17), 84, 120)
    local tw = fw - tx - pad_in - btn_w - math.floor(12 * density_scale_val)

    theme.label(card, {
        x = tx, y = pad_in, w = tw, h = fs_t + 3,
        text = "文件管理", px_size = fs_t, color = theme.C.t1, align = airui.TEXT_ALIGN_LEFT,
    })
    theme.label(card, {
        x = tx, y = pad_in + (fs_t + 3) + math.floor(2 * density_scale_val), w = tw, h = fs_d + 3,
        text = "浏览内置文件和 TF 卡", px_size = fs_d, color = theme.C.t2, align = airui.TEXT_ALIGN_LEFT,
    })

    local btn_h = clamp(math.floor(files_h * 0.52), 36, 52)
    theme.button(card, {
        x = fw - pad_in - btn_w, y = math.floor((files_h - btn_h) / 2),
        w = btn_w, h = btn_h, text = "打开",
        on_click = function() open_builtin("file_manager") end,
    })
end

local function build_apps_card(parent)
    local ax = VP.enabled and (content_x + pad + right_x) or (content_x + pad)
    local aw = VP.enabled and right_w or (content_w - 2 * pad)
    apps_top_inset = screen_h > screen_w and not VP.portrait and not VP.enabled
        and math.max(0, apps_y - (pad * 2 + status_h)) or 0
    apps_card = theme.box(parent, {
        x = ax, y = apps_y - apps_top_inset, w = aw, h = apps_h + apps_top_inset,
        color = theme.C.black, opa = 0, border_w = 0,
    })
    update_pager()
end

local function build_dock(parent)
    local dock_y = screen_h - pad - dock_h
    local dock = theme.box(parent, {
        x = content_x + pad, y = dock_y, w = content_w - 2 * pad, h = dock_h,
        color = theme.C.black, opa = 0, border_w = 0,
    })

    local items = {}
    for _, b in ipairs(builtin_apps) do
        if b.dock then items[#items + 1] = b end
    end
    local n = #items
    if n == 0 then return end

    local inner_w = content_w - 2 * pad
    local iw = clamp(math.floor(inner_w / (n + 1)), 56, 86)
    local total = n * iw
    local sx = math.floor((inner_w - total) / 2)
    local icon_size = clamp(math.floor(dock_h * 0.68), 48, 76)
    local inset = math.min(theme.dp(8), sx)
    theme.card(dock, {
        x = sx - inset, y = math.floor((dock_h - icon_size) / 2) - theme.dp(5),
        w = total + 2 * inset, h = icon_size + theme.dp(10), radius = theme.R.lg,
        color = theme.C.surface, opa = theme.STYLE.dark and 170 or 112, border = theme.C.stroke_soft,
    })

    for i, it in ipairs(items) do
        local win = it.win
        local tile = theme.card(dock, {
            x = sx + (i - 1) * iw, y = math.floor((dock_h - icon_size) / 2),
            w = iw, h = icon_size, opa = 0, border_w = 0,
            on_click = function() open_builtin(win) end,
        })
        theme.image(tile, {
            x = math.floor((iw - icon_size) / 2), y = 0,
            w = icon_size, h = icon_size, icon = it.icon,
        })
    end
end

-- ==================== 网络事件（以太网图标） ====================

local function on_netdrv_status(net_type)
    if net_type == "Ethernet" or net_type == "8101SPIETH" or net_type == "ETHUSER1" then
        update_ethernet_icon(1)
    end
end

local function on_ip_ready(ip, adapter)
    if adapter == socket.LWIP_ETH or adapter == socket.LWIP_USER1 then
        update_ethernet_icon(1)
    end
end

local function on_ip_lose(adapter)
    if adapter == socket.LWIP_ETH or adapter == socket.LWIP_USER1 then
        update_ethernet_icon(2)
    end
end

-- ==================== 天气卡片 ====================

-- 天气卡控件引用（WEATHER_UPDATED 到达时整卡重建，避免文本变长后撑破固定宽度）
weather_ui = { days = {}, temps = {} }

-- 状况 → 图标资源名 + 强调色（缺图时用该色做兜底色块，与 theme.tile 的兜底约定一致）
WEATHER_STYLES = {
    ["晴"]   = { icon = "weather_sunny",    tint = theme.C.amber },
    ["多云"] = { icon = "weather_cloudy",   tint = theme.C.cyan_light },
    ["阴"]   = { icon = "weather_overcast", tint = theme.C.t2 },
    ["雨"]   = { icon = "weather_rain",     tint = theme.C.cyan },
    ["雪"]   = { icon = "weather_snow",     tint = theme.C.t1 },
}
WEATHER_STYLE_DEFAULT = { icon = "weather_cloudy", tint = theme.C.amber }

--[[解析天气图标资源：存在才返回路径（theme.image 传 src 时不做存在性校验，
--   直接给不存在的路径会得到一片空白），否则返回 nil + 兜底色。
--   走 theme.icon() 而不是自己拼 "/luadb/..png"：图标目录由 ui_theme.ICON_DIR 统一
--   决定，自己拼路径在目录约定变化时会静默失联（还会绕过它的存在性缓存）。]]
local function weather_icon_path(condition)
    local st = WEATHER_STYLES[condition] or WEATHER_STYLE_DEFAULT
    local path, exists = theme.icon(st.icon)
    if exists and path then return path, st.tint end
    return nil, st.tint
end

--[[单日预报 → 展示文本，如 28/21
不带度数符号：列宽在 480×854 上只有 76px，且符号依赖字体支持；
当前温度已用 ℃ 标明量纲，预报列头有日名，语义不丢。]]
local function fmt_daily_temp(fc)
    if not fc or fc.high == nil or fc.low == nil then return "--" end
    return fc.high .. "/" .. fc.low
end

--[[地点|状况 → 单串文本
用 ASCII 的 "|" 而不是 "·"(U+00B7)：内置字库不含 U+00B7。
整串交给一个 label 渲染，两个词的间距只取决于 "|" 自身宽度；
后续接真实天气数据时同样走这里拼接，不会再各摆各的坐标。]]
local function weather_info_text()
    local city = weather_cache.city or ""
    local cond = weather_cache.condition or ""
    if city == "" then return cond end
    if cond == "" then return city end
    return city .. "|" .. cond
end

--[[天气图标资源缺失时的自绘兜底
晴天：光晕 + 四向光芒 + 日面。LVGL 的容器不能旋转，斜向光芒画不出来，只取上下左右。
其余状况：色调圆角块 + 状况首字（string.sub 取 1..3 字节即首个汉字）。
不用「实色方块」兜底：浅色主题下那会变成一块看不出语义的色斑。
（theme.box 会把 radius 按密度放大，但 LVGL 会把半径夹到短边的一半，
  所以给一个超过 size/2 的值等价于画整圆。）]]
local function draw_weather_fallback(parent, x, y, size, condition, tint)
    if condition ~= "晴" then
        local ph = theme.card(parent, {
            x = x, y = y, w = size, h = size,
            radius = theme.R.md, color = tint, opa = 40, border = tint, border_w = 1,
        })
        theme.label(ph, {
            x = 0, y = 0, w = size, h = size,
            text = string.sub(condition or "", 1, 3),
            px_size = clamp(math.floor(size * 0.50), 16, 22),
            color = tint, align = airui.TEXT_ALIGN_CENTER,
        })
        return
    end

    theme.box(parent, {
        x = x, y = y, w = size, h = size,
        radius = math.floor(size / 2), color = tint, opa = 32,
    })
    local rw = math.max(2, math.floor(size * 0.08))
    local rl = math.max(3, math.floor(size * 0.16))
    local rr = math.floor(rw / 2)
    local cx = x + math.floor(size / 2)
    local cy = y + math.floor(size / 2)
    theme.box(parent, { x = cx - rr, y = y, w = rw, h = rl, radius = rr, color = tint, opa = 255 })
    theme.box(parent, { x = cx - rr, y = y + size - rl, w = rw, h = rl, radius = rr, color = tint, opa = 255 })
    theme.box(parent, { x = x, y = cy - rr, w = rl, h = rw, radius = rr, color = tint, opa = 255 })
    theme.box(parent, { x = x + size - rl, y = cy - rr, w = rl, h = rw, radius = rr, color = tint, opa = 255 })
    local core = math.floor(size * 0.50)
    theme.box(parent, {
        x = x + math.floor((size - core) / 2), y = y + math.floor((size - core) / 2),
        w = core, h = core, radius = math.floor(core / 2), color = tint, opa = 255,
    })
end

local function build_weather_card(parent)
    if weather_h <= 0 then return end
    local wx = VP.enabled and (content_x + pad + right_x) or (content_x + pad)
    local card_w = VP.enabled and right_w or (content_w - 2 * pad)
    local card = theme.card(parent, {
        x = wx, y = weather_y, w = card_w, h = weather_h,
        on_click = function()
            sys.publish("WEATHER_REFRESH_REQUEST", "桌面天气卡点击")
        end,
    })
    weather_card = card
    weather_ui.icon_img = nil
    weather_ui.icon_text = nil
    weather_ui.days = {}
    weather_ui.temps = {}

    -- ========== 内部度量：全部由卡片高度推导，保证文字不被裁切 ==========
    -- 字号走 px_size 显式给像素值（绕开 theme 的 16px 字号下限歧义），
    -- 行高统一取「字号 + 3」（hzfont 行高 = 字号 + 3）。
    local pad_in = clamp(math.floor(weather_h * 0.15), 8, 12)
    local content_h = weather_h - 2 * pad_in
    local line_gap = clamp(math.floor(weather_h * 0.04), 2, 4)
    local fs_info = clamp(math.floor(content_h * 0.26), theme.FONT_MIN, 18)             -- 地点|状况
    local fs_fc = math.min(clamp(math.floor(content_h * 0.26), theme.FONT_MIN, 16), fs_info)  -- 预报（次级）
    local fs_temp = clamp(math.floor(content_h * 0.60), 20, 34)             -- 当前温度（英雄字）
    -- 必要时压缩温度字号，确保「温度 + 地点|状况」两行加间距不超出内容高度
    local max_temp_fs = content_h - fs_info - line_gap - 6
    if fs_temp > max_temp_fs then fs_temp = math.max(16, max_temp_fs) end

    local temp_h = fs_temp + 3
    local info_h = fs_info + 3
    local fc_h = fs_fc + 3

    -- ========== 左侧：天气图标 + 温度 + 地点|状况 ==========
    local icon_sz = clamp(math.floor(content_h * 0.85), 24, 40)
    local icon_x = pad_in
    local icon_y = pad_in + math.floor((content_h - icon_sz) / 2)

    -- 设计稿 .weather-icon：图标带琥珀半透明底块（图标资源缺失时色块也保留）
    theme.card(card, {
        x = icon_x, y = icon_y, w = icon_sz, h = icon_sz,
        radius = theme.R.sm, color = theme.C.amber, opa = 46, border_w = 0,
    })

    -- 图标优先：/luadb/weather_*.png（文件名见 WEATHER_STYLES 的 icon 字段）
    local wicon_path, wtint = weather_icon_path(weather_cache.condition)
    if wicon_path then
        weather_ui.icon_img = theme.image(card, {
            src = wicon_path, x = icon_x, y = icon_y, w = icon_sz, h = icon_sz,
        })
    else
        draw_weather_fallback(card, icon_x, icon_y, icon_sz, weather_cache.condition, wtint)
    end

    -- 温度（英雄字）在上、「地点|状况」在下，整块在内容区垂直居中
    local gap = clamp(math.floor(weather_h * 0.10), 8, 14)
    local text_x = icon_x + icon_sz + gap
    local temp_w = clamp(math.floor(card_w * 0.13), 76, 140)
    local info_w = clamp(math.floor(card_w * 0.24), 128, 240)
    local block_w = math.max(temp_w, info_w)
    local block_h = temp_h + line_gap + info_h
    local block_y = pad_in + math.floor((content_h - block_h) / 2)

    weather_ui.temp = theme.label(card, {
        x = text_x, y = block_y, w = block_w, h = temp_h,
        text = weather_cache.temp or "--", px_size = fs_temp,
        color = theme.C.t1, align = airui.TEXT_ALIGN_LEFT,
    })

    -- 「地点|状况」整串由一个 label 渲染。
    -- 旧写法是「城市 label + 1px 竖线 + 状况 label」三个控件按算出来的坐标摆位，
    -- 城市名一长两个词之间就被撑得很开；拼成单串后间距只由 "|" 自身宽度决定。
    local info_y = block_y + temp_h + line_gap
    weather_ui.info = theme.label(card, {
        x = text_x, y = info_y, w = block_w, h = info_h,
        text = weather_info_text(), px_size = fs_info,
        color = theme.C.t3, align = airui.TEXT_ALIGN_LEFT,
    })

    local left_w = text_x + block_w

    -- ========== 右侧：未来几天预报（等宽列 + 列间细分隔线） ==========
    -- 先按剩余宽度均分列宽，再夹到 72~200；若放不下 day_count 列就逐列递减，
    -- 这样 320 宽的 4 寸竖屏也不会溢出卡片（退化到只显示 1 天，甚至只留当前天气）。
    local gap_fc = clamp(math.floor(card_w * 0.012), 8, 18)
    local right_edge = card_w - pad_in
    local fc_zone_x = left_w + gap_fc * 2 + 1
    local min_col = 72
    local day_count = 3
    while day_count > 0 and (right_edge - fc_zone_x - (day_count - 1) * gap_fc) < day_count * min_col do
        day_count = day_count - 1
    end

    if day_count > 0 then
        local day_col = math.floor((right_edge - fc_zone_x - (day_count - 1) * gap_fc) / day_count)
        if day_col > 200 then day_col = 200 end
        local fc_total = day_count * day_col + (day_count - 1) * gap_fc
        local fc_x = right_edge - fc_total
        if fc_x < fc_zone_x then fc_x = fc_zone_x end

        -- 分区竖线：把「当前天气」与「未来预报」两块在视觉上分开。
        -- 走 theme.divider（令牌色 + 令牌不透明度）—— 原来写死「白 + 固定透明度」，
        -- 浅色主题的卡片本身就是白的，这条线会整根消失。
        local div_h = clamp(math.floor(content_h * 0.72), 20, 44)
        theme.divider(card, {
            x = fc_x - gap_fc, y = pad_in + math.floor((content_h - div_h) / 2),
            w = 1, h = div_h,
        })

        local fc_block_h = fc_h * 2 + line_gap
        local fc_y = pad_in + math.floor((content_h - fc_block_h) / 2)
        for i = 1, day_count do
            local col_x = fc_x + (i - 1) * (day_col + gap_fc)
            local fc = weather_cache.daily and weather_cache.daily[i]
            weather_ui.days[i] = theme.label(card, {
                x = col_x, y = fc_y, w = day_col, h = fc_h,
                text = (fc and fc.day) or "--", px_size = fs_fc, color = theme.C.t3,
                align = airui.TEXT_ALIGN_CENTER,
            })
            weather_ui.temps[i] = theme.label(card, {
                x = col_x, y = fc_y + fc_h + line_gap, w = day_col, h = fc_h,
                text = fmt_daily_temp(fc), px_size = fs_fc, color = theme.C.t1,
                align = airui.TEXT_ALIGN_CENTER,
            })
            if i < day_count then
                theme.divider(card, {
                    x = col_x + day_col + math.floor(gap_fc / 2), y = fc_y + 2,
                    w = 1, h = fc_block_h - 4,
                })
            end
        end
    end
end

--[[天气数据更新（WEATHER_UPDATED）：写入缓存后刷新天气区

竖屏形制下天气并入时钟卡右半，独立天气卡不出（weather_h=0），
build_weather_card 会直接 return —— 所以值必须写回 build_clock_card
建的那几个控件（temps[1] 温度 / icon_text 地点|状况 / icon_img 图标），
否则只改了缓存，屏上永远是兜底初值。
独立天气卡（横屏 weather_h>0 时才存在）仍走整卡重建：
温度/状况文本长度、图标资源都可能变化，重建比逐控件 set_text 更稳。]]
local function on_weather_updated(data)
    if type(data) ~= "table" then return end
    if data.city then weather_cache.city = data.city end
    if data.condition then weather_cache.condition = data.condition end
    if data.temp ~= nil then
        -- 数值温度补 ℃ 单位；字符串则原样透传（由数据源决定格式）
        weather_cache.temp = (type(data.temp) == "number") and (data.temp .. "℃") or tostring(data.temp)
    end
    if type(data.daily) == "table" then weather_cache.daily = data.daily end
    -- 日志放在赋值后：这里打印的才是真写进控件的值（放前面只能证明收到了事件）
    log.info("idle_win", "首页天气已刷新", tostring(weather_cache.city),
        tostring(weather_cache.condition), tostring(weather_cache.temp))

    if weather_ui then
        if weather_ui.temps and weather_ui.temps[1] then
            weather_ui.temps[1]:set_text(tostring(weather_cache.temp or ""))
        end
        if weather_ui.icon_text then
            weather_ui.icon_text:set_text((weather_cache.city or "") .. "  " .. (weather_cache.condition or ""))
        end
        -- theme.image 在图标缺失时返回 nil，所以 icon_img 一定是判空后才有的 image 对象
        local icon_path = weather_icon_path(weather_cache.condition)
        if weather_ui.icon_img and icon_path then
            pcall(weather_ui.icon_img.set_src, weather_ui.icon_img, icon_path)
        end
    end

    if not main_container then return end
    if weather_card then pcall(weather_card.destroy, weather_card); weather_card = nil end
    pcall(build_weather_card, main_container)
end

-- ==================== 视频区域（方案A：左侧视频 + 右侧信息列） ====================

-- 视频控制：显示/隐藏控制栏
-- 旧版在播放时起 3 秒定时器把控制栏藏起来，用户看到的是「播放一会儿按钮就没了」；
-- 设计稿 .ctrl-bar 是常驻的，所以这里只做显隐，不再自动隐藏。
-- 注意 VP.ctrl_bar 是 theme.video_bar 返回的**句柄**，真正的容器在句柄的 .ctrl 上。
function VP.show_ctrl()
    if not VP.ctrl_bar then return end
    VP.ctrl_bar.ctrl:set_hidden(false)
    VP.ctrl_visible = true
end

--[[隐藏控制栏

原本挂在控制栏最右侧的 X 按钮上。那个按钮已改成「全屏 / 窗口」的形态切换键
（见 build_video_area），所以现在没有入口会调到这里 —— 保留函数是为了让
「点画面唤出控制栏」那条路径仍有配对的显隐状态（show_ctrl / hide_ctrl 是同一套状态的
两个方向），删掉反而容易让后来者以为控制栏本来就不可隐藏。]]
function VP.hide_ctrl()
    if not VP.ctrl_bar then return end
    VP.ctrl_bar.ctrl:set_hidden(true)
    VP.ctrl_visible = false
end

--[[把「播放 / 循环」两个状态同步到控制栏

为什么不各自 set_text：按钮的**底色也要跟着状态变** —— 播放中 = 绿、暂停 = 中性，
循环 = 琥珀、单次 = 中性。只改文案不改底色，用户看到的就是「按钮颜色不随状态变化」。
theme.video_bar 把文案、底色、文字色收在一次 sync 里，这里只负责喂状态与文件名
（底色取的是主题令牌，所以换肤后调这里同样能拿到新皮肤的颜色）。]]
local function sync_ctrl()
    if not VP.ctrl_bar then return end
    if VP.current_file then
        VP.ctrl_bar:set_file(VP.current_file:match("([^/]+)$") or VP.current_file)
    end
    VP.ctrl_bar:sync(VP.is_playing, VP.is_loop)
end

-- 视频控制：停止并释放视频组件
function VP.stop()
    if VP.obj then
        pcall(function() VP.obj:stop() end)
        pcall(function() VP.obj:destroy() end)
        VP.obj = nil
    end
end

--[[媒体素材工具已下沉到 ui/media/video_util.lua

这份口径（容器魔数嗅探 / 帧尺寸读取 / 播放器创建）桌面播放器与全屏播放页都要用，
而 airui 播放器**不支持缩放** —— 帧尺寸读错不会「拉伸画面」，只会让控件溢出容器、
把画面裁掉一块。同一份口径只能有一处实现，否则两个页面的裁切行为会不一致。
]]

--- 读素材帧尺寸；读不到时使用 config.media.video.default_frame_size。
--- 回退值必须与布局基准一致：给错不会「拉伸画面」，只会让控件溢出卡片、把画面切掉一块。
local function media_frame_size(path)
    local size = video_profile.default_frame_size or {}
    return video_util.frame_size(path,
        tonumber(size.w) or math.floor(screen_w * 0.66),
        tonumber(size.h) or (VP.portrait and VP.BASE_H or math.floor(screen_h * 0.30)))
end

--[[素材是否放得进桌面画面区（只作「要不要提示全屏」的判据，不拦起播）

放不下的素材在窗口里只能**裁着播**：airui 播放器不支持缩放，控件被撑回素材原生尺寸、
越出画面区，由舞台层（VP.stage）裁掉一圈。裁着播是原有行为、不算坏，
但看不全，所以用户主动选文件时提一次「建议全屏播放」（VP.ask_fullscreen）。

FIT_SLOP 是布局取整余量，吸收容器和像素取整带来的 1~2px 差异。]]
VP.FIT_SLOP = 8
function VP.fits(vw, vh)
    if not vw or not vh then return true end    -- 读不到尺寸：不预判
    return (vw <= VP.w + VP.FIT_SLOP) and (vh <= VP.frame_h + VP.FIT_SLOP)
end

--- 清掉画面区里的空态提示（起播成功后调用）
function VP.clear_empty()
    if not VP.empty_labels then return end
    for i = 1, #VP.empty_labels do
        pcall(function() VP.empty_labels[i]:destroy() end)
    end
    VP.empty_labels = nil
end

--[[画面区空态：没有视频在播时的提示（三角 + 文案，居中）

触发点：画面区建好后没有素材、起播被拒（超过该格式分辨率上限）、播放器创建失败。
文案可传，缺省是设计稿那句「点击选择视频文件」。
原先它是 build_video_area 里的内嵌函数，「起播被拒」那条路够不着 ——
提到 VP 上让两处共用（本文件顶层 local 名额已满，见 VP 定义处注释）。]]
function VP.show_empty(text)
    if not VP.stage then return end
    VP.clear_empty()
    VP.empty_labels = {}
    local d = density_scale_val
    local function add_label(y, h, str, px)
        VP.empty_labels[#VP.empty_labels + 1] = theme.label(VP.stage, {
            x = 0, y = y, w = VP.w, h = h,
            text = str, px_size = px,
            color = theme.C.t3, align = airui.TEXT_ALIGN_CENTER,
        })
    end
    add_label(math.floor(VP.frame_h / 2) - math.floor(26 * d), math.max(35, math.floor(34 * d)),
              ">", math.floor(32 * d))
    add_label(math.floor(VP.frame_h / 2) + math.floor(10 * d), math.floor(22 * d),
              text or "点击选择视频文件", math.max(theme.FONT_MIN, math.floor(13 * d)))
end

--[[放不下的素材：提示全屏播放（只在用户主动选文件时弹）

全屏播放页按素材尺寸居中，窗口里空间不足时由容器裁切。
两个按钮都是「真动作」，没有「取消」：「窗口播放」就是照常在桌面里播（裁着看），
所以点错了也不会白选一次文件。「全屏播放」确认后才动播放状态（VP.stop / current_file /
resume_file），保证另一个选项不受影响。]]
function VP.ask_fullscreen(path, vw, vh)
    local name = path:match("([^/]+)$") or path
    action_confirm_box = show_info_box("全屏播放", string.format(
        "%s（%d×%d）超出桌面播放器画面区（%d×%d），建议全屏播放；也可留在窗口里裁着看。",
        name, vw or 0, vh or 0, VP.w, VP.frame_h),
        { "全屏播放", "窗口播放" },
        function(self, btn_label)
            self:destroy()
            action_confirm_box = nil
            if btn_label == "全屏播放" then
                -- 进全屏前释放桌面的解码资源（硬解链路是单实例），退出后按 resume_file 收尾
                VP.stop()
                VP.current_file = path
                VP.resume_file = path
                VP.resume_paused = false
                VP.is_playing = true
                VP.open_fullscreen()
            else
                VP.play_window(path)
            end
        end)
end

--- 单按钮提示框（只告知，不做选择）：起播被拒时用，例如「无法播放」
function VP.alert(title, text)
    action_confirm_box = show_info_box(title, text, { "知道了" }, function(self)
        self:destroy()
        action_confirm_box = nil
    end)
end

--[[在舞台层里创建视频对象（统一走 airui.video 的 videoplayer 后端）

唯一的创建点是 VP.play_window：创建统一走 video_util.create_player，
本函数只负责把素材帧尺寸折算成画面矩形。挂 VP 表而不是文件级 local：
本文件顶层局部变量名额已顶到上限（见 VP 定义处注释）。

@param file_path string 素材路径
@param parent    舞台层（缺省 VP.stage）
@return 播放器对象或 nil（空态 UI 由调用方处理）]]
function VP.create_video(file_path, parent)
    --[[从容器头读取实际帧尺寸，widget 必须严格匹配否则 airui 报缩放错误。
    这里**不做缩放**：素材帧尺寸直接当控件尺寸，居中摆放（放不下时上下/左右等量越出），
    越出部分由舞台层（VP.stage）裁掉一圈 —— airui 播放器不支持缩放，裁是唯一选项。]]
    local vw, vh = media_frame_size(file_path)
    local vx_off = math.floor((VP.w - vw) / 2)
    local vy_off = math.floor((VP.frame_h - vh) / 2)

    return video_util.create_player(file_path, {
        --[[挂 stage 而不是 video_card：本文件里「重建视频」的路径不止一条
        （换文件 / 切循环 / 重播 / 全屏返回），它们只重建 VP.obj、不重建控制栏。
        直接挂 video_card 的话，重建出来的视频会排到控制栏之后把它盖住。]]
        parent = parent or VP.stage,
        x = vx_off, y = vy_off, w = vw, h = vh,
        loop = VP.is_loop,
        --[[单次播完（loop=false 读到 EOF）：组件回调把状态翻回「已停」，
        控制栏文案/底色跟着刷。循环模式下不会触发。]]
        on_complete = function()
            VP.is_playing = false
            sync_ctrl()
        end,
    })
end

--[[起播素材（桌面播放器的唯一入口）

两件事，顺序不能换：
  1) 拦：超过该格式分辨率上限的素材**真解不出来**，任何路径都不起播
     （video_util.check_frame，HZV 1024×600）；
  2) 提：放不下画面区的素材照样播（裁着看），但用户主动选文件时提一次
     「建议全屏播放」（VP.ask_fullscreen）。

ask = true 表示「用户刚选的文件」：(1) 超上限时弹 VP.alert 且**不动现有播放**，
(2) 放不下画面区时弹 VP.ask_fullscreen；ask 不传（开机起播 / 全屏返回的恢复起播）不弹窗。

@param file_path   string   素材路径
@param ask         boolean  用户主动选文件时传 true
@param keep_paused boolean  建好组件立刻暂停（失焦恢复的暂停态）
]]
function VP.start_play(file_path, ask, keep_paused)
    log.info("idle_win", "video_start_play", file_path, "ask=", ask and 1 or 0)

    -- 格式分辨率上限：超出的是真解不出来，不是「显示得下不下」的问题
    local ok, vw, vh, _fmt, reason = video_util.check_frame(file_path)
    if not ok then
        if ask then
            VP.alert("无法播放", reason or "无法播放该文件")
            return                      -- 不动现有播放
        end
        VP.stop()
        VP.current_file = file_path
        VP.show_empty(reason or "无法播放该文件")
        VP.is_playing = false
        sync_ctrl()
        return
    end

    if not vw or not vh then
        vw, vh = video_util.frame_size(file_path, frame_size.w or 480, frame_size.h or 320)
    end

    -- 画面区放不下：照常播（舞台层裁切），用户主动选的提示一次全屏
    if ask and not VP.fits(vw, vh) then
        VP.ask_fullscreen(file_path, vw, vh)
        return
    end

    VP.play_window(file_path, keep_paused)
end

---真正起播：在桌面画面区里播，素材居中摆放、超出部分由舞台层裁掉
---这里只做「停旧 + 排队」，真正建播放器在 VP.create_now：停掉的那一路播放器
---音频会话要 400~530ms 才释放完，建新会话必须让过这段窗口（收口在 video_util）
function VP.play_window(file_path, keep_paused)
    VP.stop()

    VP.current_file = file_path
    -- 建播要过释放窗口（≤700ms），这期间失焦会被 cancel_pending 丢掉：
    -- 先把恢复意图（含暂停意图）记下，回来才不会黑屏
    VP.resume_file = file_path
    VP.resume_paused = keep_paused and true or false
    VP.play_pending = true

    if not VP.card_ref then
        log.warn("idle_win", "video_start_play: no video card ref")
        VP.play_pending = false
        return
    end

    video_util.after_release(function() VP.create_now(file_path, keep_paused) end)
end

---建播放器本体（由 VP.play_window 在释放窗口结束后调用，也可能是延后一轮才到这里）
function VP.create_now(file_path, keep_paused)
    VP.play_pending = false
    -- 延后期间桌面可能已被销毁（on_destroy 清掉 card_ref / stage），到这里再判一次
    local video_card = VP.card_ref
    if not video_card then
        log.warn("idle_win", "video create: no video card ref")
        return
    end

    -- 循环交回组件（loop 参数）。旧版是「每 3 秒 stop+play」手动重播，
    -- 会把正在解码的视频硬重启，画面就停在半路 —— 用户报的「播放卡住」。
    -- 几何折算见 VP.create_video
    VP.obj = VP.create_video(file_path, VP.stage or video_card)

    VP.is_playing = (VP.obj ~= nil)
    if VP.is_playing then
        VP.clear_empty()                -- 起播成功，清掉空态提示
    else
        VP.show_empty("无法播放该文件")
    end
    -- 恢复暂停态：建好组件立刻暂停，回到的是暂停画面而不是黑屏。
    -- 暂停必须落在建播完成点上（start_play 经 after_release 异步到这里）
    if VP.obj and keep_paused then
        pcall(function() VP.obj:pause() end)
        VP.is_playing = false
        log.info("idle_win", "video create paused", file_path)
    end
    -- 控制栏只喂状态：文案（暂停/播放）与底色（绿/中性）由 video_bar 一起刷
    sync_ctrl()
    VP.show_ctrl()

    -- 音轨在 HZV 容器内，由 videoplayer 自己送出（见 video_util），这里不再管声音。

    log.info("idle_win", "video play", file_path, "ok=", VP.obj ~= nil, "loop=", VP.is_loop)
end

-- 视频控制：播放/暂停切换
function VP.toggle_play()
    if not VP.obj then return end
    if VP.is_playing then
        pcall(function() VP.obj:pause() end)
        VP.is_playing = false
        sync_ctrl()
    else
        pcall(function() VP.obj:play() end)
        VP.is_playing = true
        sync_ctrl()
        VP.show_ctrl()
    end
end

-- 视频控制：重播
function VP.restart()
    if VP.current_file then
        VP.start_play(VP.current_file)
    end
end

-- 视频控制：切换循环
-- loop 只在创建组件时生效（HZV 也一样），所以切完标志位重建一次组件
function VP.toggle_loop()
    VP.is_loop = not VP.is_loop
    -- 文案（循环/单次）与底色（琥珀/中性）一起刷
    sync_ctrl()
    if VP.current_file and VP.obj then
        VP.start_play(VP.current_file)
    end
end

-- ==================== 文件选择器 / 全屏入口 ====================

--[[弹窗本体已下沉到 ui/media/video_picker.lua

桌面播放器与全屏播放页（ui/media/video_win.lua）共用同一套弹窗：存储设备快捷行（当前设备
点亮）、返回上一级、文件列表。复制两份意味着修一个 bug 要改两遍。
这里只保留「选中之后怎么办」以及桌面特有的两个动作：换文件、进全屏。]]

--- 打开文件选择器（默认从当前文件所在目录开始，省得每次从根目录点进去）
--- @param string|nil start_path 指定起始目录；不传则取当前文件所在目录
function VP.open_picker(start_path)
    local start = start_path
    if not start then
        start = (VP.current_file and VP.current_file:match("^(.+/)")) or "/"
    end
    -- 避让矩形=视频卡片，弹窗不遮播放区
    local avoid = nil
    if VP.enabled or VP.portrait then
        avoid = { x = content_x + VP.x, y = VP.y, w = VP.w, h = VP.h }
    end
    video_picker.open({
        start_path = start,
        sw = screen_w, sh = screen_h,
        avoid = avoid,
        -- 用户主动选的文件：超格式上限弹「无法播放」、放不下画面区弹「建议全屏播放」，故传 ask
        on_pick = function(path) VP.start_play(path, true) end,
    })
end

--- 关闭文件选择器（窗口销毁时兜底：弹窗可能还开着）
function VP.close_picker()
    video_picker.close()
end

--- 进入全屏播放页
--- 把当前文件带过去，全屏页从同一个素材接着播；退出后桌面按 VIDEO_FILE_CHANGED 同步
function VP.open_fullscreen()
    log.info("idle_win", "video btn: fullscreen", VP.current_file)
    sys.publish("OPEN_VIDEO_WIN", VP.current_file)
end

--[[全屏播放页里换了文件 → 同步「当前文件」

桌面此刻已失焦（on_lose_focus 已经把自己的播放器停掉并销毁了），所以这里只更新记录、
不起播；等退出全屏、桌面重新拿到焦点时，由 on_get_focus 按 resume_file 起播。

把选择结果提前记下来（而不是等退出时再补一次），是为了避免「先按旧文件起了播、
再销毁重建一次」的二次解码 —— BK72xx 的硬解链路是单实例资源，白重启一次代价不小。]]
local function on_video_file_changed(path)
    if type(path) ~= "string" or path == "" then return end
    if VP.current_file == path then return end
    VP.current_file = path
    -- 记进 resume_file，回桌面时恢复起播（全屏里是播着看的，回来不保持暂停）
    VP.resume_file = path
    VP.resume_paused = false
    -- 桌面在前台时（理论上不会走到这里，因为只有全屏页会发这条消息）立即切过去
    if VP.obj then VP.start_play(path) end
end

-- 方案A：左列视频卡片（铺满内容区高度）+ 卡片底部常驻控制栏
local function build_video_area(parent, keep_paused)
    if not VP.enabled and not VP.portrait then return end

    -- 只使用板型配置声明的默认素材，不对资源分区或演示文件名作假设。
    if not (VP.current_file and io.exists(VP.current_file)) then
        VP.current_file = nil
        local configured_file = video_profile.default_file
        if type(configured_file) == "string" and configured_file ~= "" and io.exists(configured_file) then
            VP.current_file = configured_file
        end
    end

    -- 方案A（横屏）：左列 = 视频卡片铺满内容区高度，控制栏占卡片底部一行（设计稿 .ctrl-bar）
    -- 方案B（竖屏）：时钟下方的通栏播放器，控制栏同样独占底部一行，不压画面
    -- VP.x / VP.y 是绝对坐标，不要再叠 pad（横屏分支已把 pad 算进 VP.x/VP.y）
    local vx = content_x + VP.x
    local vy = VP.y
    local ctrl_h = VP.ctrl_h      -- calc_layout 按屏幕高算好：1024x600 横屏 48，480x854 竖屏 56
    if ctrl_h < 48 then ctrl_h = 48 end

    -- 视频卡片（直接放 parent，不套 wrapper，避免 LVGL 渲染异常）
    local video_card = theme.card(parent, {
        x = vx, y = vy, w = VP.w, h = VP.h,
        color = theme.C.black, opa = 255, radius = theme.R.md, border_w = 0,
        --[[子组件按卡片圆角裁剪

        控制栏是贴底、等宽的方形子容器，它的两个直角会盖住卡片的圆角，
        卡片下方就冒出两个方角（用户报「播放器下面的按钮容器外部有两个白色的方角」）。
        打开 clip_corner 让控制栏被卡片圆角裁掉，等价于设计稿里父容器的 overflow:hidden。]]
        clip_corner = true,
        on_click = function() VP.show_ctrl() end,   -- 控制栏被 X 收起后，点画面可再唤出
    })
    VP.card_ref = video_card

    --[[画面高度：两种布局都是「卡片高 - 控制栏高」，控制栏独占卡片底部一行、不压画面。
    竖屏下卡片 = 画面原生 320 + 控制栏，画面正好占满上半部分、控制栏紧贴其下。

    控制栏绝不能叠在画面上，原因（2026-11-07 按源码订正）：
      · 视频确实是 lv_image（luat_airui_video.c 里 lv_image_set_src），走正常 LVGL 渲染，
        层级与父层裁剪都生效，被盖住是两条层叠规则叠加：
        ① LVGL 同一父对象内**后创建的子对象画在上面**；
        ② 视频不支持缩放，大素材会被强行撑回原生尺寸、越出画面区。
    两条一叠加，只要「重建视频」发生在控制栏之后，控制栏就会被盖住 ——
    这正是用户报的「全屏播放大尺寸 hzv、返回桌面后播放按钮被盖住」。
    结构性防止见下面 stage 的注释。]]
    VP.frame_h = VP.h - ctrl_h
    if VP.frame_h < 60 then VP.frame_h = 60 end

    --[[舞台层：画面（视频）的父对象，必须建在控制栏之前

    为什么视频不能直接挂在 video_card 下：本文件里「重建视频」的路径不止一条
    （换文件 / R 切循环 / |< 重播 / 全屏返回后的 on_get_focus），它们只重建 VP.obj、
    不重建控制栏。而 LVGL 同一父对象内后创建的子对象画在上面，重建出来的视频
    就会排到控制栏之后、把它盖住 —— 而且只有**素材大到越过控制栏**时才看得见
    （小素材不越界，看着一切正常），所以这个 bug 藏得很深。

    两层保护，任一层单独都够：
      1) 视频挂 stage 下 -> 重建只动 stage 内部，永远排在控制栏之前；
      2) stage 恰好是画面区（VP.w × VP.frame_h），LVGL 在没开 OVERFLOW_VISIBLE 时
         一律把子对象裁到父对象边界 -> 素材再大也越不出画面区、碰不到控制栏。
         这一点很关键：airui 视频不支持缩放，首帧会把控件尺寸强行改回素材原生尺寸
         （luat_airui_video.c），大素材必然越界。

    stage 用 airui.shape：C 端去掉了 CLICKABLE / SCROLLABLE，透明无边框 pad=0，
    是纯裁剪容器（airui.container 永远可滚动，控件一越界就画滚动条）。
    卡片的圆角仍会生效：clip_corner 走 lv_refr 的子树渲染路径（lv_obj_refr 逐子递归），
    孙对象（视频）一样被裁到卡片圆角，不会在卡片四角冒出方角。]]
    VP.stage = airui.shape({
        parent = video_card, x = 0, y = 0, w = VP.w, h = VP.frame_h,
    })

    --[[起播（含空态兜底）统一走 VP.start_play：起播被拒（超过该格式分辨率上限 /
    超出画面区）会在画面区里给出原因文案，不弹窗打断开机。
    空态 UI 见 VP.show_empty（原先这里是内嵌的 show_empty_state，起播被拒那条路够不着）。]]
    if VP.current_file and io.exists(VP.current_file) then
        VP.start_play(VP.current_file, nil, keep_paused)
    else
        VP.show_empty("选择视频文件开始播放")
    end

    --[[控制栏（视频卡片底部，半透明深底）

    整条控制栏交给 theme.video_bar —— 与全屏播放页（video_win）共用同一段代码，
    所以「播放 | 循环 | 选择 | 全屏」的排列、按钮尺寸、间距、配色策略两处完全一致，
    不会再各自漂移（此前全屏页把返回键摆在最左、这里把全屏键摆在最右，方向感相反）。

    暂停按钮使用青色，播放按钮使用绿色；循环开启时淡色标记，四个按钮均无边框。
    四个按钮保留中文，文字色按底色亮度自动取深/浅。

    控制栏贴着视频卡片底部，圆角交给卡片自己，这里传 0。]]
    VP.ctrl_bar = theme.video_bar(video_card, {
        x = 0, y = VP.frame_h, w = VP.w, h = ctrl_h,
        radius = 0,
        playing = VP.is_playing,
        loop = VP.is_loop,
        file_text = VP.current_file:match("([^/]+)$") or "",
        mode_text = "全屏",
        on_play = VP.toggle_play,
        on_loop = VP.toggle_loop,
        on_pick = function()
            log.info("idle_win", "video btn: open file picker")
            VP.open_picker()
        end,
        on_mode = VP.open_fullscreen,
    })

    VP.show_ctrl()
    log.info("idle_win", "video area built", VP.w, "x", VP.h, "frame", VP.frame_h)
end

-- ==================== 窗口生命周期 ====================

local timer_handler = nil

local function on_create()
    log.info("idle_win", "on_create begin")
    calc_layout()
    -- 重建时 build_video_area 会自行起播（暂停意图随 keep_paused 传进去，
    -- 换肤回来才不会把用户的暂停顶掉），不需要 on_get_focus 再恢复一次
    local keep_paused = VP.resume_paused and true or false
    VP.resume_file, VP.resume_paused = nil, false
    VP.play_pending = false

    main_container = theme.page_bg(airui.screen, screen_w, screen_h)

    --[[内容区单独一层，登记为窗口根。
    以前是 theme.bind_root(main_container, { keep_visible = use_rail }) ——
    keep_visible 是**整个根控件**级别的语义（sync_root_visibility 里
    `want = (w == top) or (w.keep_visible == true)`，为真就永不隐藏），
    而左栏只是 main_container 的一个子控件，于是时钟/天气/卡片/应用网格
    全被一起钉成「被盖住也显示」，切到任何页面都会从底下透出来，
    表现成「WiFi 连接页看着像桌面」。现在只把内容区登记为窗口根。]]
    content_root = theme.box(main_container, {
        x = 0, y = 0, w = screen_w, h = screen_h, color = theme.C.black, opa = 0,
    })
    theme.bind_root(content_root)

    --[[左栏必须在 content_root **之后**创建：airui 里后创建的兄弟控件画在上层，
    content_root 是全屏容器，若先建左栏会被它整块盖住 —— 现象是左栏和其它按钮
    全都点不动、只有 content_root 里最后画的那个按钮还点得动。]]
    build_rail(main_container)   -- 左栏：不登记进窗口根，被盖住时保持可见

    build_apps_card(content_root)
    build_status_bar(content_root)
    build_clock_card(content_root)
    pcall(build_weather_card, content_root)  -- pcall 防止天气卡片报错阻断后续构建
    pcall(build_video_area, content_root, keep_paused)    -- 方案A：左侧视频区域

    pcall(build_files_row, content_root)
    load_external_apps()
    if not use_rail then build_dock(content_root) end

    update_time_date(status_cache.time, status_cache.date, status_cache.weekday)
    update_wifi_icon(status_cache.wifi_level)
    update_mobile_icon(status_cache.mobile_level)
    -- exwin 用 pcall 执行 on_create，这里报错会被吞掉并连带跳过后面的事件订阅，单独兜住
    if not pcall(apply_net_icons) then
        log.error("idle_win", "网络图标显隐刷新失败")
    end

    timer_handler = sys.timerLoopStart(function()
        update_time_date(status_cache.time, status_cache.date, status_cache.weekday)
    end, 1000)

    sys.subscribe("STATUS_TIME_UPDATED", update_time_date)
    if has_4g then sys.subscribe("STATUS_SIGNAL_UPDATED", update_mobile_icon) end
    if has_wifi then sys.subscribe("STATUS_WIFI_SIGNAL_UPDATED", update_wifi_icon) end
    -- 状态事件是即时的、错过就没了：订阅建立后主动要一次当前状态。
    -- 否则 WiFi 在桌面创建之前就连上，之后等级不再变化（status_src_app 只在
    -- 等级变化时才发布），图标会一直停在创建时的初值 wifixinhao0（断开态）。
    sys.publish("REQUEST_STATUS_REFRESH")
    sys.subscribe("APP_STORE_INSTALLED_UPDATED", on_installed_updated)
    sys.subscribe("APP_STORE_ACTION_DONE", on_uninstall_done)
    sys.subscribe("WEATHER_UPDATED", on_weather_updated)
    if has_battery then sys.subscribe("BATTERY_STATUS", on_status_battery) end
    sys.subscribe("AUTOSTART_SETTINGS_VALUE", on_auto_start_settings)
    sys.subscribe("AUTOSTART_CONFIG_CHANGED", request_auto_start_state)
    sys.subscribe("AUTOSTART_PASSWORD_RESULT", on_auto_start_password_result)
    sys.subscribe("VIDEO_FILE_CHANGED", on_video_file_changed)
    sys.subscribe("FOTA_PROMPT_REBOOT", show_fota_reboot_prompt)
    sys.subscribe("FOTA_PROMPT_DOWNLOAD", show_fota_download_prompt)
    sys.subscribe("NET_CONFIG_CHANGED", apply_net_icons)

    if has_eth then
        sys.subscribe("EXLIB_NETDRV_NETWORK_STATUS", on_netdrv_status)
        sys.subscribe("IP_READY", on_ip_ready)
        sys.subscribe("IP_LOSE", on_ip_lose)
    end

    request_auto_start_state()
    sys.publish("REQUEST_STATUS_REFRESH")
    -- 请求天气：天气数据可能先于本窗口到达（订阅晚于发布就会丢首帧），
    -- 用请求-应答让天气服务把当前数据立即回发一次
    sys.publish("WEATHER_REQUEST")
    sys.timerStart(check_duplicates, 1200)

    log.info("idle_win", string.format("桌面构建完成 %dx%d rail=%d cols=%d rows=%d apps=%d video=%s",
        screen_w, screen_h, rail_w, grid_cols, grid_rows, #all_apps,
        VP.enabled and "two-col" or (VP.portrait and "portrait" or "off")))
end

local function on_destroy()
    log.info("idle_win", "on_destroy")
    if timer_handler then sys.timerStop(timer_handler); timer_handler = nil end
    stop_charge_anim()
    -- 停止并释放视频播放组件
    if VP.obj then
        pcall(function() VP.obj:stop() end)
        pcall(function() VP.obj:destroy() end)
        VP.obj = nil
    end
    -- 定时器可能晚于 on_destroy 触发，队列里的建播放器动作必须先丢掉
    video_util.cancel_pending()
    sys.unsubscribe("STATUS_TIME_UPDATED", update_time_date)
    if has_4g then sys.unsubscribe("STATUS_SIGNAL_UPDATED", update_mobile_icon) end
    if has_wifi then sys.unsubscribe("STATUS_WIFI_SIGNAL_UPDATED", update_wifi_icon) end
    sys.unsubscribe("APP_STORE_INSTALLED_UPDATED", on_installed_updated)
    sys.unsubscribe("APP_STORE_ACTION_DONE", on_uninstall_done)
    pending_uninstall = nil
    sys.unsubscribe("WEATHER_UPDATED", on_weather_updated)
    if has_battery then sys.unsubscribe("BATTERY_STATUS", on_status_battery) end
    sys.unsubscribe("AUTOSTART_SETTINGS_VALUE", on_auto_start_settings)
    sys.unsubscribe("AUTOSTART_CONFIG_CHANGED", request_auto_start_state)
    sys.unsubscribe("AUTOSTART_PASSWORD_RESULT", on_auto_start_password_result)
    sys.unsubscribe("VIDEO_FILE_CHANGED", on_video_file_changed)
    sys.unsubscribe("FOTA_PROMPT_REBOOT", show_fota_reboot_prompt)
    sys.unsubscribe("FOTA_PROMPT_DOWNLOAD", show_fota_download_prompt)
    sys.unsubscribe("NET_CONFIG_CHANGED", apply_net_icons)
    if has_eth then
        sys.unsubscribe("EXLIB_NETDRV_NETWORK_STATUS", on_netdrv_status)
        sys.unsubscribe("IP_READY", on_ip_ready)
        sys.unsubscribe("IP_LOSE", on_ip_lose)
    end
    destroy_context_ui()

    content_root = nil
    if main_container then main_container:destroy(); main_container = nil end
    big_time_label = nil; date_label = nil; status_time_label = nil
    status_time_slot = nil; clock_card = nil
    wifi_icon = nil; mobile_icon = nil; ethernet_icon = nil
    wifi_icon_box = nil; mobile_icon_box = nil; ethernet_icon_box = nil
    battery_bar = nil; battery_label = nil; battery_container = nil
    page_dots = {}
    apps_card = nil
    app_tab_view, single_app_page = nil, nil
    app_tab_view = nil
    -- 必须与上面同一约定：去抖定时器可能晚于 on_destroy 触发，
    -- 悬空引用会让 update_pager 在已销毁的控件上调方法
    weather_card = nil
    weather_ui = { days = {}, temps = {} }
    VP.obj = nil
    VP.card_ref = nil
    VP.stage = nil
    VP.ctrl_bar = nil
    VP.close_picker()
    app_cards = {}
    all_apps = {}
    -- 左栏随 main_container 一起被销毁，引用必须跟着清掉：
    -- 换肤重建的兜底定时器可能晚于 on_destroy 触发，悬空引用会去 destroy 已销毁的控件
    rail_container = nil
    if rail_rebuild_timer then sys.timerStop(rail_rebuild_timer); rail_rebuild_timer = nil end
    window_id = nil
end

--[[换肤要做两件事

1) 打脏标记：等桌面重新回到前台时整屏重建。
   换肤在设置页发起，此刻桌面在窗口栈下层，整屏重建会打乱焦点顺序。

2) 立即就地重建左栏。
   改造后左栏是**常驻可见**的 —— 上层页面只占右侧内容区，用户在主题页点一下
   就正盯着左栏看。只做 (1) 的话左栏要等用户回到桌面才会换色，当下看起来就是
   「主题改不动左侧内置应用区域」。所以这里不等焦点，直接重建 rail。

只重建 rail 而不是整屏：桌面右区此刻被上层页面完全遮住，重建它纯属浪费，
而且整屏重建会顺带重启视频解码（见 on_lose_focus）。]]
local mark_theme_dirty, take_theme_dirty = theme.dirty_flag()

local function rebuild_rail_now()
    rail_rebuild_timer = nil
    -- 桌面已销毁，或处于窄屏（本就没有左栏）时什么都不做
    if not main_container or not window_id or not use_rail then return end
    if rail_container then
        pcall(function() rail_container:destroy() end)
        rail_container = nil
    end
    -- rail_items 由 build_rail 内部重置，active_menu 的选中态也在其中恢复
    pcall(build_rail, main_container)
end

local function on_theme_changed()
    mark_theme_dirty()
    -- 延迟到本轮事件派发结束再动控件：换肤是在主题卡片的点击回调里发起的，
    -- 在回调栈上销毁容器不安全。40ms 远小于人眼可辨的延迟，观感上就是「立刻」。
    if not rail_rebuild_timer then
        rail_rebuild_timer = sys.timerStart(rebuild_rail_now, 40)
    end
end
sys.subscribe("UI_THEME_CHANGED", on_theme_changed)

local function on_get_focus()
    if take_theme_dirty() then
        -- on_destroy 会注销全部订阅与定时器并清空控件引用，on_create 重新建立，
        -- 二者成对调用即可完整重绘（桌面窗口本身不关闭，window_id 需保留）
        local keep_id = window_id
        on_destroy()
        on_create()
        window_id = keep_id
        -- on_destroy 会把 window_id 置 nil，重建后必须重新登记宿主 id，
        -- 否则下一次切一级菜单时 close_children_of 拿不到 id、清场会静默失效
        theme.shell.host_id = window_id
    end
    -- 桌面重新获得焦点 = 压在它上面的窗口都已被关闭 → 清除左栏一级菜单高亮
    set_rail_active(nil)
    -- 失焦时释放掉的视频在这里恢复（音视频一起从头播，避免音画错位）。
    -- 暂停态同样要恢复（建好组件立刻暂停）：此前只恢复「失焦前在播」的，
    -- 暂停后切页回来恢复路径整段跳过、画面区只剩黑色卡片（用户报的永黑）
    if VP.resume_file and not VP.obj and not VP.play_pending then
        local f, paused = VP.resume_file, VP.resume_paused
        VP.resume_file, VP.resume_paused = nil, false
        log.info("idle_win", "video resume", f, "paused=", paused)
        pcall(VP.start_play, f, nil, paused)
    end
    update_time_date(status_cache.time, status_cache.date, status_cache.weekday)
    load_external_apps()
    request_auto_start_state()
    sys.publish("WEATHER_REQUEST")
    if not timer_handler then
        timer_handler = sys.timerLoopStart(function()
            update_time_date(status_cache.time, status_cache.date, status_cache.weekday)
        end, 1000)
    end
end

local function on_lose_focus()
    if timer_handler then sys.timerStop(timer_handler); timer_handler = nil end
    stop_charge_anim()
    --[[失焦即释放视频解码资源

    桌面被内置应用页盖住之后，视频若继续播放会一直占着硬件解码器与帧缓冲
    （480x270 单帧约 253KB，双缓冲近 506KB —— 很可能是全应用最大的一笔单体分配）。
    AirUI 视频组件只认自己的 playing 状态、没有任何「被遮挡」判断，必须在这里显式处理。

    这里选择销毁而不是 pause()：exaudio 没有可靠的续播接口，只暂停画面而音乐继续会音画错位；
    整组销毁、回到桌面时按记录的文件重新起播（见 on_get_focus），音视频一起从头开始、观感一致。
    代价是回到桌面要重新解码起播，换来的是失焦期间不占解码资源。]]
    if VP.obj then
        -- 记账不看 is_playing：它只表示「是否在播」，不表示「要不要画面」。
        -- 暂停态漏记的话，回桌面的恢复条件永远不成立，画面区永黑
        if VP.current_file then
            VP.resume_file = VP.current_file
            VP.resume_paused = not VP.is_playing
        end
        log.info("idle_win", "video release", tostring(VP.resume_file), "paused=", VP.resume_paused)
        pcall(function() VP.obj:stop() end)
        pcall(function() VP.obj:destroy() end)
        VP.obj = nil
    end
    -- 失焦后桌面不在前台，队列里排着的建播放器动作直接丢掉；
    -- 释放窗口本身保留（这次销毁照样要等它释放完，回桌面时才不会抢）
    video_util.cancel_pending()
    VP.play_pending = false
end

local function open_handler()
    window_id = exwin.open({
        -- 桌面是最底层的一级菜单宿主，显式声明为顶层窗口（owner = nil），
        -- 不随开窗瞬间的栈顶变化而归属于别的窗口
        owner = false,
        on_create = on_create,
        on_destroy = on_destroy,
        on_lose_focus = on_lose_focus,
        on_get_focus = on_get_focus,
    })
    -- 暴露宿主 id：切一级菜单时 close_children_of 需要它来清场
    theme.shell.host_id = window_id
end

sys.subscribe("OPEN_IDLE_WIN", open_handler)
