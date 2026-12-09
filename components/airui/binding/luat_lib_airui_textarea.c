/*
@module  airui.textarea
@summary AIRUI Textarea 组件 Lua 绑定
@version 0.3.0
@date    2025.12.15
@tag     LUAT_USE_AIRUI
*/

#include "luat_base.h"
#include "luat_log.h"
#include "lua.h"
#include "lauxlib.h"
#include "../inc/luat_airui.h"
#include "../inc/luat_airui_component.h"
#include "../inc/luat_airui_binding.h"
#include "luat_malloc.h"

#define LUAT_LOG_TAG "airui.textarea"
#include "luat_log.h"

#define AIRUI_TEXTAREA_MT "airui.textarea"
#define AIRUI_KEYBOARD_MT "airui.keyboard"

/************************************************************************
 * Lua 接口定义
 ************************************************************************/

/**
 * 创建 Textarea 组件
 * @api airui.textarea(config)
 * @table config 配置表
 * @int config.x X 坐标，默认 0
 * @int config.y Y 坐标，默认 0
 * @int config.w 宽度，默认 ctx->width - x 或 200
 * @int config.h 高度，默认 120
 * @string config.mode 模式，"normal"（默认）或 "password"；password 模式下显示 `*`
 * @int config.max_len 最大字符数，默认 256
 * @string config.font 字体类型，传 "hzfont" 时启用 hzfont
 * @int config.font_size 字体大小，使用 hzfont 时生效
 * @int config.align 文本水平对齐，使用 `airui.TEXT_ALIGN_LEFT/CENTER/RIGHT`
 * @int config.align_vertical 文本垂直对齐，使用 `airui.TEXT_VALIGN_TOP/MIDDLE/BOTTOM`，默认顶部
 * @bool config.disabled 初始是否禁用输入，默认 false
 * @string config.text 初始文本
 * @string config.placeholder 占位提示
 * @function config.on_text_change 文本变更回调
 * @userdata config.keyboard 绑定已创建的 `airui.keyboard` userdata，用于重用共享键盘
 * @userdata config.parent 父对象，可选
 * @table config.style 样式表
 * @int config.style.radius 输入框圆角半径
 * @int config.style.font_size 输入框文字字号
 * @int config.style.bg_color 输入框背景颜色（0xRRGGBB）
 * @int config.style.text_color 输入框字体颜色（0xRRGGBB）
 * @return userdata Textarea 对象，失败返回 nil
 */
static int l_airui_textarea(lua_State *L) {
    airui_ctx_t *ctx = NULL;
    lua_getfield(L, LUA_REGISTRYINDEX, "airui_ctx");
    if (lua_type(L, -1) == LUA_TLIGHTUSERDATA) {
        ctx = (airui_ctx_t *)lua_touserdata(L, -1);
    }
    lua_pop(L, 1);

    if (ctx == NULL) {
        luaL_error(L, "airui not initialized, call airui.init() first");
        return 0;
    }

    luaL_checktype(L, 1, LUA_TTABLE);
    lv_obj_t *textarea = airui_textarea_create_from_config(L, 1);
    if (textarea == NULL) {
        lua_pushnil(L);
        return 1;
    }

    airui_push_component_userdata(L, textarea, AIRUI_TEXTAREA_MT);
    return 1;
}

/**
 * Textarea:set_text(text)
 * @api textarea:set_text(text)
 * @string text 文本内容
 * @return nil
 */
static int l_textarea_set_text(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    const char *text = luaL_checkstring(L, 2);
    airui_textarea_set_text(textarea, text);
    return 0;
}

/**
 * Textarea:get_text()
 * @api textarea:get_text()
 * @return string 当前文本
 */
static int l_textarea_get_text(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    const char *text = airui_textarea_get_text(textarea);
    lua_pushstring(L, text ? text : "");
    return 1;
}

/**
 * Textarea:set_cursor(pos)
 * @api textarea:set_cursor(pos)
 * @int pos 光标位置
 * @return nil
 */
static int l_textarea_set_cursor(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    uint32_t pos = (uint32_t)luaL_checkinteger(L, 2);
    airui_textarea_set_cursor(textarea, pos);
    return 0;
}

/**
 * Textarea:set_mode(mode)
 * @api textarea:set_mode(mode)
 * @string mode 模式，"normal" 或 "password"
 * @return nil
 */
static int l_textarea_set_mode(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    const char *mode = luaL_checkstring(L, 2);
    if (airui_textarea_set_mode(textarea, mode) != AIRUI_OK) {
        return luaL_error(L, "unsupported textarea mode: %s", mode);
    }
    return 0;
}

/**
 * Textarea:set_style(style)
 * @api textarea:set_style(style)
 * @table style 样式表
 * @int style.radius 输入框圆角半径
 * @int style.font_size 输入框文字字号
 * @int style.bg_color 输入框背景颜色（0xRRGGBB）
 * @int style.text_color 输入框字体颜色（0xRRGGBB）
 * @return nil
 */
static int l_textarea_set_style(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    luaL_checktype(L, 2, LUA_TTABLE);
    if (airui_textarea_set_style(textarea, L, 2) != AIRUI_OK) {
        return luaL_error(L, "failed to update textarea style");
    }
    return 0;
}

/**
 * Textarea:set_align(align)
 * @api textarea:set_align(align)
 * @int align 文本对齐，使用 airui.TEXT_ALIGN_LEFT/CENTER/RIGHT
 * @return nil
 */
static int l_textarea_set_align(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    lv_text_align_t align = (lv_text_align_t)luaL_checkinteger(L, 2);
    if (airui_textarea_set_align(textarea, align) != AIRUI_OK) {
        return luaL_error(L, "unsupported textarea align: %d", (int)align);
    }
    return 0;
}

/**
 * 设置输入文字及占位文字的垂直对齐方式。
 * @api textarea:set_align_vertical(align)
 * @int align airui.TEXT_VALIGN_TOP/MIDDLE/BOTTOM
 * @return nil
 */
static int l_textarea_set_align_vertical(lua_State *L)
{
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    lua_Integer align = luaL_checkinteger(L, 2);
    if (align != AIRUI_TEXT_VALIGN_TOP && align != AIRUI_TEXT_VALIGN_MIDDLE &&
        align != AIRUI_TEXT_VALIGN_BOTTOM) {
        return luaL_argerror(L, 2, "expected TEXT_VALIGN_TOP, MIDDLE or BOTTOM");
    }
    if (airui_textarea_set_align_vertical(textarea, (airui_text_valign_t)align) != AIRUI_OK) {
        return luaL_error(L, "failed to set textarea vertical alignment");
    }
    return 0;
}

/**
 * Textarea:set_disabled(disabled)
 * @api textarea:set_disabled(disabled)
 * @boolean disabled 是否禁用输入
 * @return nil
 */
static int l_textarea_set_disabled(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    bool disabled = lua_toboolean(L, 2);
    if (airui_textarea_set_disabled(textarea, disabled) != AIRUI_OK) {
        return luaL_error(L, "failed to update textarea disabled state");
    }
    return 0;
}

/**
 * Textarea:set_on_text_change(callback)
 * @api textarea:set_on_text_change(callback)
 * @function callback 文本变化回调
 * @return nil
 */
static int l_textarea_set_on_change(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    luaL_checktype(L, 2, LUA_TFUNCTION);
    lua_pushvalue(L, 2);
    int ref = luaL_ref(L, LUA_REGISTRYINDEX);
    airui_textarea_set_on_text_change(textarea, ref);
    return 0;
}

/**
 * Textarea:attach_keyboard(keyboard)
 * @api textarea:attach_keyboard(keyboard)
 * @userdata keyboard Keyboard 对象
 * @return nil
 */
static int l_textarea_attach_keyboard(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    lv_obj_t *keyboard = airui_check_component(L, 2, AIRUI_KEYBOARD_MT);
    airui_textarea_attach_keyboard(textarea, keyboard);
    return 0;
}

/**
 * Textarea:get_keyboard()
 * @api textarea:get_keyboard()
 * @return userdata|null 当前绑定的 Keyboard
 */
static int l_textarea_get_keyboard(lua_State *L) {
    lv_obj_t *textarea = airui_check_component(L, 1, AIRUI_TEXTAREA_MT);
    lv_obj_t *keyboard = airui_textarea_get_keyboard(textarea);
    if (keyboard == NULL) {
        lua_pushnil(L);
        return 1;
    }
    airui_push_component_userdata(L, keyboard, AIRUI_KEYBOARD_MT);
    return 1;
}

/**
 * Textarea:destroy（手动销毁）
 */
static int l_textarea_destroy(lua_State *L) {
    return airui_component_destroy_userdata(L, 1, AIRUI_TEXTAREA_MT);
}

/**
 * 注册 Textarea 元表
 * @param L Lua 状态
 */
void airui_register_textarea_meta(lua_State *L) {
    luaL_newmetatable(L, AIRUI_TEXTAREA_MT);
    airui_component_set_metatable_gc(L);

    static const luaL_Reg functions[] = {
        {"set_text", l_textarea_set_text},
        {"get_text", l_textarea_get_text},
        {"set_cursor", l_textarea_set_cursor},
        {"set_mode", l_textarea_set_mode},
        {"set_style", l_textarea_set_style},
        {"set_align", l_textarea_set_align},
        {"set_align_vertical", l_textarea_set_align_vertical},
        {"set_disabled", l_textarea_set_disabled},
        {"set_on_text_change", l_textarea_set_on_change},
        {"attach_keyboard", l_textarea_attach_keyboard},
        {"get_keyboard", l_textarea_get_keyboard},
        {"destroy", l_textarea_destroy},
        {"is_destroyed", airui_component_is_destroyed},
        {NULL, NULL}
    };

    luaL_newlib(L, functions);
    lua_setfield(L, -2, "__index");
    lua_pop(L, 1);
}

/**
 * Textarea 创建函数（供主模块注册）
 */
int airui_textarea_create(lua_State *L) {
    return l_airui_textarea(L);
}

