/**
 * @file luat_airui_textarea.c
 * @summary Textarea 组件实现
 * @responsible textarea 创建、文本控制、系统键盘焦点管理
 */

#include "luat_airui_component.h"
#include "luat_malloc.h"
#include "lua.h"
#include "lauxlib.h"
#include "lvgl9/src/misc/lv_text_private.h"
#include "lvgl9/src/widgets/textarea/lv_textarea.h"
#include "lvgl9/src/widgets/keyboard/lv_keyboard.h"
#include "lvgl9/src/misc/lv_event.h"
#include "lvgl9/src/core/lv_obj.h"
#include <string.h>
#include "luat_conf_bsp.h"
#include "luat_airui_binding.h"

#define LUAT_LOG_TAG "airui_textarea"
#include "luat_log.h"

#if defined(LUAT_USE_AIRUI_SDL2)
/**
 * 设置 SDL2 文本输入矩形区域,让中文输入法能够定位到焦点
 * @param ctx AIRUI 上下文
 * @param target 目标对象
 */
void airui_platform_sdl2_set_text_input_rect(airui_ctx_t *ctx, lv_obj_t *target);
#else
static inline void airui_platform_sdl2_set_text_input_rect(airui_ctx_t *ctx, lv_obj_t *target) {
    (void)ctx;
    (void)target;
}
#endif

static airui_ctx_t *airui_binding_get_ctx(lua_State *L_state);
static void airui_textarea_bind_shared_keyboard(lv_obj_t *target);
static void airui_textarea_apply_font(lv_obj_t *textarea, airui_text_font_state_t *font_state);
static void airui_textarea_apply_password_mode(lv_obj_t *textarea, bool enabled);
static int airui_textarea_apply_style_table(lv_obj_t *textarea, void *L, int idx);
static void airui_textarea_focus_cb(lv_event_t *e);
static void airui_textarea_valign_event_cb(lv_event_t *e);
static void airui_textarea_apply_valign(lv_obj_t *textarea);
static char *airui_textarea_dup_clipped_text(const char *text, uint32_t max_len, bool *truncated);
static int airui_textarea_apply_text_fast(lv_obj_t *textarea, const char *text);
static lv_obj_t *airui_textarea_get_valid_bound_keyboard(airui_textarea_data_t *data);

/**
 * 从 Lua 配置表创建 textarea
 * @api airui.textarea(config)
 * @param L Lua 状态
 * @param idx 配置表索引
 * @return lv_obj_t*，失败返回 NULL
 * @pre 传入参数为有效 table；ctx 已初始化
 */
lv_obj_t *airui_textarea_create_from_config(void *L, int idx)
{
    if (L == NULL) {
        return NULL;
    }

    lua_State *L_state = (lua_State *)L;
    airui_ctx_t *ctx = airui_binding_get_ctx(L_state);
    if (ctx == NULL) {
        return NULL;
    }

    // 将 textarea 插入指定 parent，未指定时使用当前 lv_scr_act
    lv_obj_t *parent = airui_marshal_parent(L, idx);
    if (parent == NULL) {
        parent = lv_scr_act();
    }

    // 解析布局相关字段
    int x = airui_marshal_floor_integer(L, idx, "x", 0);
    int y = airui_marshal_floor_integer(L, idx, "y", 0);
    int w = airui_marshal_floor_integer(L, idx, "w", ctx->width > 0 ? ctx->width - x : 200);
    int h = airui_marshal_floor_integer(L, idx, "h", 120);
    const char *mode = airui_marshal_string(L, idx, "mode", NULL);
    int max_len = airui_marshal_integer(L, idx, "max_len", 256);
    const char *text = airui_marshal_string(L, idx, "text", NULL);
    const char *placeholder = airui_marshal_string(L, idx, "placeholder", NULL);
    int align = 0;
    bool has_align = airui_marshal_integer_opt(L, idx, "align", &align);
    int align_vertical = AIRUI_TEXT_VALIGN_TOP;
    bool has_align_vertical = airui_marshal_integer_opt(L, idx, "align_vertical", &align_vertical);

    lv_obj_t *textarea = lv_textarea_create(parent);
    if (textarea == NULL) {
        return NULL;
    }

    // 应用布局与文本约束
    lv_obj_set_pos(textarea, x, y);
    lv_obj_set_size(textarea, w, h);
    lv_obj_set_style_pad_top(textarea, 2, LV_PART_MAIN);
    lv_obj_set_style_pad_bottom(textarea, 2, LV_PART_MAIN);

    // 默认普通模式；显式配置后可切换到密码模式
    if (mode != NULL) {
        if (airui_textarea_set_mode(textarea, mode) != AIRUI_OK) {
            LLOGW("textarea.mode 不支持: %s, 使用 normal", mode);
        }
    }
    else if (airui_marshal_bool(L, idx, "password_mode", false)) {
        (void)airui_textarea_set_mode(textarea, "password");
    }

    if (max_len > 0) {
        lv_textarea_set_max_length(textarea, max_len);
    }
    if (placeholder != NULL && placeholder[0] != '\0') {
        lv_textarea_set_placeholder_text(textarea, placeholder);
    }

    lua_getfield(L_state, idx, "style");
    if (lua_type(L_state, -1) == LUA_TTABLE) {
        (void)airui_textarea_apply_style_table(textarea, L_state, lua_gettop(L_state));
    }
    lua_pop(L_state, 1);

    if (has_align) {
        (void)airui_textarea_set_align(textarea, (lv_text_align_t)align);
    }

    if (text != NULL) {
        airui_textarea_apply_text_fast(textarea, text);
        lv_textarea_set_cursor_pos(textarea, 0);
        lv_obj_scroll_to_y(textarea, 0, LV_ANIM_OFF);
    }

    airui_component_meta_t *meta = airui_component_meta_alloc(
        ctx, textarea, AIRUI_COMPONENT_TEXTAREA);
    if (meta == NULL) {
        lv_obj_delete(textarea);
        return NULL;
    }

    // 文本布局先于焦点回调更新，系统键盘可以读取新光标位置。
    lv_obj_add_event_cb(textarea, airui_textarea_valign_event_cb, LV_EVENT_VALUE_CHANGED, textarea);
    lv_obj_add_event_cb(textarea, airui_textarea_valign_event_cb, LV_EVENT_SIZE_CHANGED, textarea);
    lv_obj_add_event_cb(textarea, airui_textarea_valign_event_cb, LV_EVENT_STYLE_CHANGED, textarea);
    lv_obj_t *label = lv_textarea_get_label(textarea);
    lv_obj_add_event_cb(label, airui_textarea_valign_event_cb, LV_EVENT_STYLE_CHANGED, textarea);

    // 监听 focus 事件依次同步系统键盘焦点
    lv_obj_add_event_cb(textarea, airui_textarea_focus_cb, LV_EVENT_FOCUSED, NULL);
    lv_obj_add_event_cb(textarea, airui_textarea_focus_cb, LV_EVENT_DEFOCUSED, NULL);
    lv_obj_add_event_cb(textarea, airui_textarea_focus_cb, LV_EVENT_PRESSED, NULL);
    lv_obj_add_event_cb(textarea, airui_textarea_focus_cb, LV_EVENT_CLICKED, NULL);
    lv_obj_add_event_cb(textarea, airui_textarea_focus_cb, LV_EVENT_VALUE_CHANGED, NULL);
    lv_obj_add_event_cb(textarea, airui_textarea_focus_cb, LV_EVENT_DELETE, NULL);

    airui_textarea_data_t *data = (airui_textarea_data_t *)luat_heap_calloc(1, sizeof(airui_textarea_data_t));
    if (data == NULL) {
        airui_component_meta_free(meta);
        lv_obj_delete(textarea);
        return NULL;
    }
    data->pad_top_base = lv_obj_get_style_pad_top(textarea, LV_PART_MAIN);
    airui_text_font_state_init(&data->font, 0);
    airui_text_font_read_config(&data->font, L, idx);
    airui_component_meta_set_user_data(meta, data, luat_heap_free);
    airui_textarea_apply_font(textarea, &data->font);
    (void)airui_textarea_apply_style_table(textarea, L_state, idx);
    if (has_align_vertical) {
        (void)airui_textarea_set_align_vertical(textarea, (airui_text_valign_t)align_vertical);
    }

    // 绑定 Lua on_text_change 回调
    int callback_ref = airui_component_capture_callback(L, idx, "on_text_change");
    if (callback_ref != LUA_NOREF) {
        airui_component_bind_event(meta, AIRUI_EVENT_VALUE_CHANGED, callback_ref);
    }

    // 可选的虚拟键盘配置：创建/绑定并自动 attach
    lua_getfield(L_state, idx, "keyboard");
    if (lua_isuserdata(L_state, -1)) {
        airui_component_ud_t *ud = (airui_component_ud_t *)lua_touserdata(L_state, -1);
        lv_obj_t *keyboard = airui_component_userdata_obj(ud);
        airui_component_meta_t *kbd_meta = airui_component_meta_get(keyboard);
        if (kbd_meta == NULL || kbd_meta->component_type != AIRUI_COMPONENT_KEYBOARD) {
            LLOGW("keyboard绑定组件对象不是键盘");
        }
        else {
            airui_keyboard_set_target(keyboard, textarea);
            airui_textarea_attach_keyboard(textarea, keyboard);
        }
    }else{
        LLOGW("不存在keyboard绑定组件对象，请先创建键盘对象");
    }
    lua_pop(L_state, 1);

    if (airui_marshal_bool(L, idx, "disabled", false)) {
        (void)airui_textarea_set_disabled(textarea, true);
    }

    return textarea;
}


/**
 * 从 Lua 注册表获取 AIRUI 上下文
 * @pre Lua 已调用 airui.init 并保存 ctx
 * @return airui_ctx_t* 或 NULL
 */
static airui_ctx_t *airui_binding_get_ctx(lua_State *L_state) {
    if (L_state == NULL) {
        return NULL;
    }

    airui_ctx_t *ctx = NULL;
    lua_getfield(L_state, LUA_REGISTRYINDEX, "airui_ctx");
    if (lua_type(L_state, -1) == LUA_TLIGHTUSERDATA) {
        ctx = (airui_ctx_t *)lua_touserdata(L_state, -1);
    }
    lua_pop(L_state, 1);
    return ctx;
}

/**
 * 尝试将已有共享键盘绑定到当前 textarea
 */
static void airui_textarea_bind_shared_keyboard(lv_obj_t *target)
{
    if (target == NULL) {
        return;
    }

    airui_component_meta_t *meta = airui_component_meta_get(target);
    if (meta == NULL || meta->user_data == NULL) {
        return;
    }

    airui_textarea_data_t *data = (airui_textarea_data_t *)meta->user_data;
    lv_obj_t *keyboard = airui_textarea_get_valid_bound_keyboard(data);
    if (data == NULL || keyboard == NULL) {
        return;
    }

    // 焦点变化时重新绑定到当前 textarea，保持自动隐藏逻辑一致
    airui_keyboard_set_target(keyboard, target);
}

static lv_obj_t *airui_textarea_get_valid_bound_keyboard(airui_textarea_data_t *data)
{
    if (data == NULL || data->keyboard == NULL) {
        return NULL;
    }

    if (!lv_obj_is_valid(data->keyboard)) {
        data->keyboard = NULL;
        return NULL;
    }

    return data->keyboard;
}

static void airui_textarea_apply_font(lv_obj_t *textarea, airui_text_font_state_t *font_state)
{
    lv_obj_t *label;

    if (textarea == NULL || font_state == NULL || !font_state->prefer_hzfont || font_state->hzfont_size == 0) {
        return;
    }

    label = lv_textarea_get_label(textarea);
    if (label != NULL) {
        airui_text_font_attach(label, font_state);
        airui_text_font_apply_to_obj(label, font_state);
    }
    (void)airui_text_font_apply_hzfont(textarea, font_state->hzfont_size,
        ((lv_style_selector_t)LV_PART_TEXTAREA_PLACEHOLDER | LV_STATE_DEFAULT));
}

static void airui_textarea_apply_password_mode(lv_obj_t *textarea, bool enabled)
{
    if (textarea == NULL) {
        return;
    }

    if (enabled) {
        lv_textarea_set_password_bullet(textarea, "*");
    }
    lv_textarea_set_password_mode(textarea, enabled);
}

static int airui_textarea_apply_style_table(lv_obj_t *textarea, void *L, int idx)
{
    lua_State *L_state = (lua_State *)L;
    int value;
    lv_obj_t *label;

    if (textarea == NULL || L_state == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    idx = lua_absindex(L_state, idx);
    if (!lua_istable(L_state, idx)) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    if (airui_marshal_integer_opt(L_state, idx, "radius", &value)) {
        lv_obj_set_style_radius(textarea, value < 0 ? 0 : value,
            (lv_style_selector_t)LV_PART_MAIN | LV_STATE_DEFAULT);
    }

    if (airui_marshal_integer_opt(L_state, idx, "bg_color", &value)) {
        lv_obj_set_style_bg_color(textarea, lv_color_hex((uint32_t)value),
            (lv_style_selector_t)LV_PART_MAIN | LV_STATE_DEFAULT);
        lv_obj_set_style_bg_opa(textarea, LV_OPA_COVER,
            (lv_style_selector_t)LV_PART_MAIN | LV_STATE_DEFAULT);
    }

    if (airui_marshal_integer_opt(L_state, idx, "font_size", &value) && value > 0) {
        (void)airui_text_font_apply_hzfont(textarea, value,
            (lv_style_selector_t)LV_PART_MAIN | LV_STATE_DEFAULT);
        label = lv_textarea_get_label(textarea);
        if (label != NULL) {
            (void)airui_text_font_apply_hzfont(label, value,
                (lv_style_selector_t)LV_PART_MAIN | LV_STATE_DEFAULT);
        }
        (void)airui_text_font_apply_hzfont(textarea, value,
            (lv_style_selector_t)LV_PART_TEXTAREA_PLACEHOLDER | LV_STATE_DEFAULT);
    }

    if (airui_marshal_integer_opt(L_state, idx, "text_color", &value)) {
        lv_obj_set_style_text_color(textarea, lv_color_hex((uint32_t)value),
            (lv_style_selector_t)LV_PART_MAIN | LV_STATE_DEFAULT);
    }

    return AIRUI_OK;
}

int airui_textarea_set_mode(lv_obj_t *textarea, const char *mode)
{
    if (textarea == NULL || mode == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    if (strcmp(mode, "normal") == 0 || strcmp(mode, "text") == 0) {
        airui_textarea_apply_password_mode(textarea, false);
        return AIRUI_OK;
    }

    if (strcmp(mode, "password") == 0) {
        airui_textarea_apply_password_mode(textarea, true);
        return AIRUI_OK;
    }

    return AIRUI_ERR_INVALID_PARAM;
}

int airui_textarea_set_style(lv_obj_t *textarea, void *L, int idx)
{
    lua_State *L_state = (lua_State *)L;

    if (textarea == NULL || L_state == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    idx = lua_absindex(L_state, idx);
    if (!lua_istable(L_state, idx)) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    return airui_textarea_apply_style_table(textarea, L_state, idx);
}

int airui_textarea_set_align(lv_obj_t *textarea, lv_text_align_t align)
{
    if (textarea == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    if (align != LV_TEXT_ALIGN_LEFT && align != LV_TEXT_ALIGN_CENTER && align != LV_TEXT_ALIGN_RIGHT) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    lv_textarea_set_align(textarea, align);
    return AIRUI_OK;
}

static int32_t airui_textarea_valign_height(lv_obj_t *textarea, lv_obj_t *label, int32_t width)
{
    int32_t label_h = lv_obj_get_height(label);
    if (lv_label_get_text(label)[0]) {
        return label_h;
    }

    const char *text = lv_textarea_get_placeholder_text(textarea);
    lv_part_t part = LV_PART_TEXTAREA_PLACEHOLDER;
    const lv_font_t *font = lv_obj_get_style_text_font(textarea, part);
    const lv_font_t *label_font = lv_obj_get_style_text_font(label, LV_PART_MAIN);
    int32_t line_h = label_font ? lv_font_get_line_height(label_font) : 0;
    if (!text || !text[0] || !font) {
        return line_h;
    }

    lv_point_t size;
    lv_text_get_size(&size, text, font,
        lv_obj_get_style_text_letter_space(textarea, part),
        lv_obj_get_style_text_line_space(textarea, part),
        width, lv_textarea_get_one_line(textarea) ? LV_TEXT_FLAG_EXPAND : LV_TEXT_FLAG_NONE);
    return LV_MAX(size.y, line_h);
}

static void airui_textarea_apply_valign(lv_obj_t *textarea)
{
    airui_component_meta_t *meta = airui_component_meta_get(textarea);
    airui_textarea_data_t *data = meta ? meta->user_data : NULL;
    if (!data || data->valign_busy) {
        return;
    }

    int32_t pad = data->pad_top_base;
    int32_t current_pad = lv_obj_get_style_pad_top(textarea, LV_PART_MAIN);
    if (data->valign == AIRUI_TEXT_VALIGN_TOP && current_pad == pad) {
        return;
    }

    data->valign_busy = true;
    lv_obj_update_layout(textarea);
    current_pad = lv_obj_get_style_pad_top(textarea, LV_PART_MAIN);
    int32_t extra = 0;
    lv_obj_t *label = lv_textarea_get_label(textarea);
    int32_t width = lv_obj_get_content_width(textarea);
    int32_t height = lv_obj_get_content_height(textarea) + current_pad - pad;
    if (label && width > 0 && height > 0 && data->valign != AIRUI_TEXT_VALIGN_TOP) {
        extra = LV_MAX(0, height - airui_textarea_valign_height(textarea, label, width));
        pad += data->valign == AIRUI_TEXT_VALIGN_MIDDLE ? extra / 2 : extra;
    }

    if (pad != current_pad) {
        lv_obj_set_style_pad_top(textarea, pad, LV_PART_MAIN);
        lv_obj_update_layout(textarea);
    }
    if (extra > 0) {
        /* LVGL can start a caret scroll using the padding from before the text change. */
        lv_obj_scroll_to_y(textarea, 0, LV_ANIM_OFF);
    } else if (pad != current_pad && label && height > 0) {
        lv_point_t cursor;
        lv_label_get_letter_pos(label, lv_textarea_get_cursor_pos(textarea), &cursor);
        const lv_font_t *font = lv_obj_get_style_text_font(label, LV_PART_MAIN);
        int32_t line_h = font ? lv_font_get_line_height(font) : 0;
        int32_t scroll = lv_obj_get_scroll_top(textarea);
        int32_t bottom = cursor.y + line_h;
        if (cursor.y < scroll) {
            scroll = cursor.y;
        } else if (bottom > scroll + height) {
            scroll = bottom - height;
        }
        lv_obj_scroll_to_y(textarea, LV_MAX(0, scroll), LV_ANIM_OFF);
    }
    data->valign_busy = false;
}

static void airui_textarea_valign_event_cb(lv_event_t *e)
{
    airui_textarea_apply_valign(lv_event_get_user_data(e));
}

int airui_textarea_set_align_vertical(lv_obj_t *textarea, airui_text_valign_t align)
{
    if (textarea == NULL ||
        (align != AIRUI_TEXT_VALIGN_TOP && align != AIRUI_TEXT_VALIGN_MIDDLE &&
         align != AIRUI_TEXT_VALIGN_BOTTOM)) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    airui_component_meta_t *meta = airui_component_meta_get(textarea);
    if (!meta || meta->component_type != AIRUI_COMPONENT_TEXTAREA || !meta->user_data) {
        return AIRUI_ERR_INVALID_PARAM;
    }
    airui_textarea_data_t *data = meta->user_data;
    data->valign = align;
    airui_textarea_apply_valign(textarea);
    return AIRUI_OK;
}

int airui_textarea_set_disabled(lv_obj_t *textarea, bool disabled)
{
    airui_component_meta_t *meta;
    lv_obj_t *keyboard;

    if (textarea == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    if (!disabled) {
        lv_obj_clear_state(textarea, LV_STATE_DISABLED);
        return AIRUI_OK;
    }

    lv_obj_add_state(textarea, LV_STATE_DISABLED);

    keyboard = airui_textarea_get_keyboard(textarea);
    if (keyboard != NULL) {
        airui_keyboard_set_target(keyboard, NULL);
        airui_keyboard_hide(keyboard);
    }

    meta = airui_component_meta_get(textarea);
    if (meta != NULL && meta->ctx != NULL && airui_ctx_get_focused_textarea(meta->ctx) == textarea) {
        airui_ctx_set_focused_textarea(meta->ctx, NULL);
    }

    if (lv_obj_has_state(textarea, LV_STATE_FOCUSED)) {
        lv_obj_clear_state(textarea, LV_STATE_FOCUSED);
    }

    return AIRUI_OK;
}

/**
 * 焦点事件回调：维护当前系统键盘应该写入的 textarea
 */
static void airui_textarea_focus_cb(lv_event_t *e)
{
    if (e == NULL) {
        return;
    }

    // 获取事件目标和关联元数据
    lv_obj_t *target = lv_event_get_target(e);
    airui_component_meta_t *meta = airui_component_meta_get(target);
    if (meta == NULL || meta->ctx == NULL) {
        return;
    }

    lv_event_code_t code = lv_event_get_code(e);
    if (lv_obj_has_state(target, LV_STATE_DISABLED) &&
        code != LV_EVENT_DEFOCUSED &&
        code != LV_EVENT_DELETE) {
        return;
    }

    switch (code) {
        case LV_EVENT_FOCUSED:
            // 获得焦点时设置当前焦点 textarea 到上下文
            airui_ctx_set_focused_textarea(meta->ctx, target);
#if defined(LUAT_USE_AIRUI_SDL2)
            airui_platform_sdl2_set_text_input_rect(meta->ctx, target);
#endif
            airui_textarea_bind_shared_keyboard(target);
            break;
        case LV_EVENT_DEFOCUSED:
            // 失去焦点时，仅当当前焦点是本控件才置空
            if (airui_ctx_get_focused_textarea(meta->ctx) == target) {
#if defined(LUAT_USE_AIRUI_SDL2)
                airui_system_keyboard_clear_preedit(meta->ctx);
#endif
                airui_ctx_set_focused_textarea(meta->ctx, NULL);
            }
            break;
        case LV_EVENT_PRESSED:
            // 按下时强制设置当前 textarea 为焦点
            airui_ctx_set_focused_textarea(meta->ctx, target);
            if (!lv_obj_has_state(target, LV_STATE_FOCUSED)) {
                // 如果还没有 FOCUSED 状态，则添加该状态
                lv_obj_add_state(target, LV_STATE_FOCUSED);
            }
#if defined(LUAT_USE_AIRUI_SDL2)
            airui_platform_sdl2_set_text_input_rect(meta->ctx, target);
#endif
            airui_textarea_bind_shared_keyboard(target);
            break;
        case LV_EVENT_CLICKED:
            // 点击时，如果未处于 FOCUSED 状态，主动设为 FOCUSED 并发送 LV_EVENT_FOCUSED 事件
            if (!lv_obj_has_state(target, LV_STATE_FOCUSED)) {
                lv_obj_add_state(target, LV_STATE_FOCUSED);
                lv_obj_send_event(target, LV_EVENT_FOCUSED, NULL);
            }
#if defined(LUAT_USE_AIRUI_SDL2)
            airui_platform_sdl2_set_text_input_rect(meta->ctx, target);
#endif
            airui_textarea_bind_shared_keyboard(target);
            break;
        case LV_EVENT_VALUE_CHANGED:
#if defined(LUAT_USE_AIRUI_SDL2)
            // LLOGD("LV_EVENT_VALUE_CHANGED: system_keyboard_preedit_len=%d", meta->ctx->system_keyboard_preedit_len);
            if (!meta->ctx->system_keyboard_preedit_active) {
                airui_platform_sdl2_set_text_input_rect(meta->ctx, target);
            }
#endif
            break;
        case LV_EVENT_DELETE:
        {
            airui_textarea_data_t *data = (airui_textarea_data_t *)meta->user_data;
            lv_obj_t *keyboard = airui_textarea_get_valid_bound_keyboard(data);
            if (keyboard != NULL) {
                airui_keyboard_set_target(keyboard, NULL);
            }
            if (airui_ctx_get_focused_textarea(meta->ctx) == target) {
#if defined(LUAT_USE_AIRUI_SDL2)
                airui_system_keyboard_clear_preedit(meta->ctx);
#endif
                airui_ctx_set_focused_textarea(meta->ctx, NULL);
            }
            break;
        }
        default:
            break;
    }
}

// 剪切文本
static char *airui_textarea_dup_clipped_text(const char *text, uint32_t max_len, bool *truncated)
{
    uint32_t char_len;
    uint32_t byte_len;
    char *clipped;

    if (truncated != NULL) {
        *truncated = false;
    }

    if (text == NULL || max_len == 0) {
        return NULL;
    }

    char_len = lv_text_get_encoded_length(text);
    if (char_len <= max_len) {
        return NULL;
    }

    if (truncated != NULL) {
        *truncated = true;
    }

    byte_len = lv_text_encoded_get_byte_id(text, max_len);
    clipped = (char *)luat_heap_malloc(byte_len + 1);
    if (clipped == NULL) {
        return NULL;
    }

    memcpy(clipped, text, byte_len);
    clipped[byte_len] = '\0';
    return clipped;
}

// 快速应用文本
static int airui_textarea_apply_text_fast(lv_obj_t *textarea, const char *text)
{
    uint32_t max_len;
    const char *accepted_chars;
    const char *text_to_set;
    char *clipped_text;
    bool truncated;

    if (textarea == NULL || text == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    max_len = lv_textarea_get_max_length(textarea);
    accepted_chars = lv_textarea_get_accepted_chars(textarea);
    if (accepted_chars != NULL && accepted_chars[0] != '\0') {
        lv_textarea_set_text(textarea, text);
        return AIRUI_OK;
    }

    truncated = false;
    clipped_text = airui_textarea_dup_clipped_text(text, max_len, &truncated);
    if (truncated && clipped_text == NULL) {
        lv_textarea_set_text(textarea, text);
        return AIRUI_OK;
    }
    text_to_set = clipped_text != NULL ? clipped_text : text;

    if (max_len > 0) {
        lv_textarea_set_max_length(textarea, 0);
    }
    lv_textarea_set_text(textarea, text_to_set);
    if (max_len > 0) {
        lv_textarea_set_max_length(textarea, max_len);
    }

    if (clipped_text != NULL) {
        luat_heap_free(clipped_text);
    }
    return AIRUI_OK;
}

/**
 * 设置 textarea 内容
 * @param textarea LVGL textarea
 * @param text 新文本
 */
int airui_textarea_set_text(lv_obj_t *textarea, const char *text)
{
    if (textarea == NULL || text == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    return airui_textarea_apply_text_fast(textarea, text);
}

/**
 * 获取 textarea 当前文本
 */
const char *airui_textarea_get_text(lv_obj_t *textarea)
{
    if (textarea == NULL) {
        return NULL;
    }
    return lv_textarea_get_text(textarea);
}

/**
 * 设置光标位置
 */
int airui_textarea_set_cursor(lv_obj_t *textarea, uint32_t pos)
{
    if (textarea == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    lv_textarea_set_cursor_pos(textarea, pos);
    return AIRUI_OK;
}

/**
 * 绑定文本变化回调
 * @param callback_ref Lua 函数 registry 引用
 */
int airui_textarea_set_on_text_change(lv_obj_t *textarea, int callback_ref)
{
    if (textarea == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    airui_component_meta_t *meta = airui_component_meta_get(textarea);
    if (meta == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    return airui_component_bind_event(meta, AIRUI_EVENT_VALUE_CHANGED, callback_ref);
}

/**
 * 绑定虚拟键盘，当键盘按钮按下时同步输入
 */
int airui_textarea_attach_keyboard(lv_obj_t *textarea, lv_obj_t *keyboard)
{
    if (textarea == NULL || keyboard == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    // 将 keyboard 联动到本 textarea，并同步 AirUI 内部 target
    airui_keyboard_set_target(keyboard, textarea);

    // 读取已有 metadata，便于存储 keyboard 指针
    airui_component_meta_t *meta = airui_component_meta_get(textarea);
    if (meta == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    airui_textarea_data_t *data = (airui_textarea_data_t *)meta->user_data;
    if (data == NULL) {
        data = (airui_textarea_data_t *)luat_heap_calloc(1, sizeof(airui_textarea_data_t));
        if (data == NULL) {
            return AIRUI_ERR_NO_MEM;
        }
        data->pad_top_base = lv_obj_get_style_pad_top(textarea, LV_PART_MAIN);
        airui_component_meta_set_user_data(meta, data, luat_heap_free);
    }
    data->keyboard = keyboard;
    return AIRUI_OK;
}

int airui_textarea_detach_keyboard(lv_obj_t *textarea, lv_obj_t *keyboard)
{
    if (textarea == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    airui_component_meta_t *meta = airui_component_meta_get(textarea);
    if (meta == NULL || meta->user_data == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    airui_textarea_data_t *data = (airui_textarea_data_t *)meta->user_data;
    if (data == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }

    if (keyboard == NULL || data->keyboard == keyboard || !lv_obj_is_valid(data->keyboard)) {
        data->keyboard = NULL;
    }

    return AIRUI_OK;
}

/**
 * 查询绑定的虚拟键盘
 */
lv_obj_t *airui_textarea_get_keyboard(lv_obj_t *textarea)
{
    if (textarea == NULL) {
        return NULL;
    }

    airui_component_meta_t *meta = airui_component_meta_get(textarea);
    if (meta == NULL || meta->user_data == NULL) {
        return NULL;
    }

    airui_textarea_data_t *data = (airui_textarea_data_t *)meta->user_data;
    return airui_textarea_get_valid_bound_keyboard(data);
}

