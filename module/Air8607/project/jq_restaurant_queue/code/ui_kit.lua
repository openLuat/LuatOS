--[[
@module  ui_kit
@summary AirUI 控件封装（容器 / 文本 / 按钮 / 进度条）+ 写属性缓存
@version 1.0.0
@usage
只使用 AirUI 实际存在的接口（依据 components/airui/binding/ 下的 Lua 绑定）：
  容器 airui.container：x y w h color color_opacity radius border_color border_width
                        on_click on_long_press
  文本 airui.label    ：x y w h text font_size color align on_click
  按钮 airui.button   ：x y w h text font_size style on_click
  进度 airui.bar      ：x y w h min max value radius bg_color indicator_color
  图形 airui.shape    ：x y w h items

== 三条必须记住的约束 ==
1) 容器默认带 CLICKABLE 标志（lv_obj_create 的默认行为），点击不会向父控件冒泡。
   所以"整张卡片可点"时，卡片里的装饰容器也要用 K.hit() 绑同一个回调，
   否则点到色条 / 徽标上就没反应。label 反而默认不可点，点击会穿透到父容器。
2) label / bar / shape 没有 set_hidden，只有容器能隐藏。需要整块隐藏时把控件
   塞进容器里隐藏容器；本工程用它做"暂停蒙层"和"提示条底色"。
3) 容器没有 set_size，只有 set_pos / set_color / set_border_color。
   进度类动画要么用 bar:set_value()，要么用 set_pos 移位。

== 写属性前先比对旧值 ==
1024x600 RGB 屏是纯软件渲染，LVGL 每次 set 都会 invalidate 一块区域、
下一个刷新周期就得重绘。无谓的 set 就是"点一下卡一下"的根源。
K.xxx 全部把上次写入的值记在弱键表里，值没变就一次 LVGL 调用都不发。
注意：airui 控件是 userdata，不能往上挂字段（obj.x = 1 会报
"attempt to index a airui.container value"），所以只能放弱键表。
]]

local C = require "config"
local T = C.T
local K = {}

-- ==================== 内部状态 ====================
local state = setmetatable({}, { __mode = "k" })

local function rec(obj)
    local r = state[obj]
    if r == nil then
        r = {}
        state[obj] = r
    end
    return r
end

local function safe(obj, method, ...)
    if not obj or type(obj[method]) ~= "function" then return end
    local ok, err = pcall(obj[method], obj, ...)
    if not ok then
        log.warn(C.LOG_TAG, "ui", method, err)
    end
end

-- ==================== 兜底整屏刷新 ====================
-- 真机固件的脏区刷新出过"控件 set 不报错但屏幕不动"的情况，
-- 打开 C.DEBUG_FULL_REFRESH 后所有写入只打脏标记，由 80ms 定时器合并成一次整屏刷新。
-- 不能每次 set 都调 full_refresh —— 一次点击有十几处 set，会变成十几帧全屏重绘。
local dirty = false
local flush_started = false
local warned_no_api = false

local function do_full_refresh()
    if airui and type(airui.full_refresh) == "function" then
        local ok, err = pcall(airui.full_refresh)
        if not ok then log.warn(C.LOG_TAG, "full_refresh", err) end
    elseif not warned_no_api then
        warned_no_api = true
        log.warn(C.LOG_TAG, "airui.full_refresh 不存在，兜底刷新无法生效")
    end
end

function K.mark_dirty()
    if not C.DEBUG_FULL_REFRESH then return end
    dirty = true
    if not flush_started then
        flush_started = true
        sys.timerLoopStart(function()
            if not dirty then return end
            dirty = false
            do_full_refresh()
        end, 80)
    end
end

function K.flush()
    if not C.DEBUG_FULL_REFRESH then return end
    dirty = false
    do_full_refresh()
end

-- ==================== 属性写入 ====================
function K.hide(obj, on)
    if not obj then return end
    on = on and true or false
    local r = rec(obj)
    if r.hidden == on then return end
    r.hidden = on
    safe(obj, "set_hidden", on)
    K.mark_dirty()
end

function K.settxt(obj, s)
    if not obj then return end
    s = (s ~= nil) and tostring(s) or ""
    local r = rec(obj)
    if r.text == s then return end
    r.text = s
    safe(obj, "set_text", s)
    K.mark_dirty()
end

-- 文字色（label:set_color）/ 底色（container:set_color(color, opacity)）
function K.setcolor(obj, color, opa)
    if not obj or not color then return end
    opa = opa or 255
    local r = rec(obj)
    if r.color == color and r.opa == opa then return end
    r.color, r.opa = color, opa
    safe(obj, "set_color", color, opa)
    K.mark_dirty()
end

function K.moveto(obj, x, y)
    if not obj then return end
    x, y = math.floor(x), math.floor(y)
    local r = rec(obj)
    if r.x == x and r.y == y then return end
    r.x, r.y = x, y
    safe(obj, "set_pos", x, y)
    K.mark_dirty()
end

-- 容器描边（container:set_border_color(color, width)）
function K.border(obj, color, w)
    if not obj or not color then return end
    local r = rec(obj)
    if r.border == color and r.bw == w then return end
    r.border, r.bw = color, w
    safe(obj, "set_border_color", color, w)
    K.mark_dirty()
end

--[[按钮样式（会重建样式对象，必须传 tag 做去重）
@param table style 只覆盖传入的键，未传的保持原值
@param any tag 状态标签，同一个 tag 重复调用直接返回
]]
function K.setstyle(obj, style, tag)
    if not obj or not style then return end
    if tag ~= nil then
        local r = rec(obj)
        if r.style_tag == tag then return end
        r.style_tag = tag
    end
    if type(obj.set_style) == "function" then
        pcall(obj.set_style, obj, style)
    end
    K.mark_dirty()
end

--[[给容器补点击（装饰容器会吃掉点击，必须一起绑）]]
function K.hit(obj, fn)
    if obj and fn and type(obj.set_on_click) == "function" then
        pcall(obj.set_on_click, obj, fn)
    end
    return obj
end

-- ==================== 容器 ====================
-- cfg = { parent, x, y, w, h, color, opa, radius, border, border_w, on_click, on_long_press }
function K.box(parent, cfg)
    cfg = cfg or {}
    return airui.container({
        parent        = parent or airui.screen,
        x             = cfg.x or 0,
        y             = cfg.y or 0,
        w             = cfg.w or 100,
        h             = cfg.h or 100,
        color         = cfg.color,          -- 不传 = 透明背景
        color_opacity = cfg.opa or 255,
        radius        = cfg.radius or 0,
        border_color  = cfg.border,         -- 不传 = 不画边框
        border_width  = cfg.border_w or 1,
        on_click      = cfg.on_click,
        on_long_press = cfg.on_long_press,
    })
end

-- ==================== 文本 ====================
-- cfg = { parent, x, y, w, h, text, size, color, align, on_click }
function K.text(parent, cfg)
    cfg = cfg or {}
    return airui.label({
        parent    = parent or airui.screen,
        x         = cfg.x or 0,
        y         = cfg.y or 0,
        w         = cfg.w or 100,
        h         = cfg.h or 20,
        text      = cfg.text or "",
        font_size = cfg.size or 16,
        color     = cfg.color or T.TEXT,
        align     = cfg.align or airui.TEXT_ALIGN_LEFT,
        on_click  = cfg.on_click,
    })
end

--[[在 h 高的行里做垂直居中
hzfont 的行高约等于字号 x 1.25，label 的文字是顶端对齐的，
所以手动补一个 (h - 行高) / 2 的偏移。
注意：下移多少，高度就要减掉多少，否则 label 底边会越出行框，
LVGL 判定 label 可滚动 → 文字上冒出一条滚动条。
cfg 与 K.text 相同，y 表示这一行的顶部。]]
function K.text_mid(parent, cfg)
    cfg = cfg or {}
    local size = cfg.size or 16
    local h = cfg.h or 20
    local dy = math.max(0, math.floor((h - size * 1.25) / 2))
    return K.text(parent, {
        x = cfg.x, y = (cfg.y or 0) + dy, w = cfg.w, h = h - dy,
        text = cfg.text, size = size, color = cfg.color,
        align = cfg.align, on_click = cfg.on_click,
    })
end

-- ==================== 按钮 ====================
--[[按钮样式表
cfg: bg 底色 / bg2 渐变底色 / fg 文字色 / opa / radius / border / border_w
     pressed 按下底色 / pressed_fg 按下文字色
]]
function K.btn_style(cfg)
    local bg = cfg.bg or T.CHIP
    local fg = cfg.fg or T.TEXT
    local style = {
        bg_color           = bg,
        bg_opa             = cfg.opa or 255,
        text_color         = fg,
        radius             = cfg.radius or 12,
        pad                = 0,
        border_color       = cfg.border or bg,
        border_width       = cfg.border_w or 0,
        pressed_bg_color   = cfg.pressed or bg,
        pressed_text_color = cfg.pressed_fg or fg,
    }
    if cfg.bg2 then
        style.bg_grad_color = cfg.bg2
        style.bg_grad_dir = "ver"
    end
    return style
end

-- cfg = { parent, x, y, w, h, text, size, bg, bg2, fg, opa, radius, border, border_w, pressed, pressed_fg, on_click }
function K.btn(parent, cfg)
    cfg = cfg or {}
    return airui.button({
        parent    = parent or airui.screen,
        x         = cfg.x or 0,
        y         = cfg.y or 0,
        w         = cfg.w or 120,
        h         = cfg.h or 44,
        text      = cfg.text or "",
        font_size = cfg.size or 16,
        style     = K.btn_style(cfg),
        on_click  = cfg.on_click,
    })
end

-- ==================== 进度条 ====================
function K.bar(parent, cfg)
    cfg = cfg or {}
    return airui.bar({
        parent          = parent or airui.screen,
        x               = cfg.x or 0,
        y               = cfg.y or 0,
        w               = cfg.w or 200,
        h               = cfg.h or 10,
        min             = cfg.min or 0,
        max             = cfg.max or 100,
        value           = cfg.value or 0,
        radius          = cfg.radius or 6,
        bg_color        = cfg.bg_color or T.ROW,
        indicator_color = cfg.indicator_color or T.A,
        border_width    = 0,
    })
end

return K
