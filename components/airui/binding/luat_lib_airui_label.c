/*
@module  airui.label
@summary AIRUI Label 组件 Lua 绑定
@version 0.1.0
@date    2025.12.02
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
#include <string.h>

#define LUAT_LOG_TAG "airui.label"
#include "luat_log.h"

// 元表名称
#define AIRUI_LABEL_MT "airui.label"

/**
 * 创建 Label 组件
 * @api airui.label(config)
 * @table config 配置表
 * @int config.x X 坐标，默认 0
 * @int config.y Y 坐标，默认 0
 * @int config.w 宽度，默认 100
 * @int config.h 高度，默认 40
 * @int config.color 颜色，默认 0x000000
 * @int config.font_size 字号，默认 14
 * @string config.font 字体类型，当前支持 "hzfont"，不传时使用默认字体
 * @string config.text 文本内容，可选
 * @int config.align 水平对齐，支持 airui.TEXT_ALIGN_LEFT/CENTER/RIGHT，默认左对齐
 * @int config.align_vertical 垂直对齐，支持 airui.TEXT_VALIGN_TOP/MIDDLE/BOTTOM，默认顶部
 * @string config.symbol 符号，可选
 * @function config.on_click 点击回调函数，可选
 * @function config.on_long_press 长按回调函数，按住>=400ms后在抬起时触发，可选
 * @userdata config.parent 父对象，可选，默认当前屏幕
 * @return userdata Label 对象
 */
static int l_airui_label(lua_State *L) {
    // 检查上下文是否已初始化（从注册表获取）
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
    
    lv_obj_t *label = airui_label_create_from_config(L, 1);
    if (label == NULL) {
        lua_pushnil(L);
        return 1;
    }
    
    airui_push_component_userdata(L, label, AIRUI_LABEL_MT);
    return 1;
}

/**
 * Label:set_text(text)
 * @api label:set_text(text)
 * @string text 文本内容
 * @return nil
 */
static int l_label_set_text(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    const char *text = luaL_checkstring(L, 2);
    airui_label_set_text(label, text);
    return 0;
}

/**
 * Label:set_symbol(symbol)
 * @api label:set_symbol(symbol)
 * @string symbol 符号内容
 * @return nil
 */
static int l_label_set_symbol(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    const char *symbol = luaL_checkstring(L, 2);
    if (symbol == NULL) {
        return 0;
    }
    airui_label_set_text(label, symbol);
    return 0;
}

/**
 * Label:set_color(color)
 * @api label:set_color(color)
 * @int color 十六进制颜色值，如 0xff0000
 */
static int l_label_set_color(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    uint32_t color = (uint32_t)luaL_checkinteger(L, 2);
    airui_label_set_text_color(label, lv_color_hex(color));
    return 0;
}

/**
 * Label:set_font_size(size)
 * @api label:set_font_size(size)
 * @int size 字号（对齐到可用字体）
 */
static int l_label_set_font_size(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    int font_size = (int)luaL_checkinteger(L, 2);
    if (font_size <= 0) {
        luaL_error(L, "font_size must be positive");
        return 0;
    }
    airui_label_set_font_size(label, font_size);
    return 0;
}

/**
 * Label:set_align(align)
 * @api label:set_align(align)
 * @int align 对齐方式，支持 airui.TEXT_ALIGN_LEFT/CENTER/RIGHT
 */
static int l_label_set_align(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    int v = (int)luaL_checkinteger(L, 2);
    lv_text_align_t align = LV_TEXT_ALIGN_LEFT;
    if (v == (int)LV_TEXT_ALIGN_LEFT || v == (int)LV_TEXT_ALIGN_CENTER || v == (int)LV_TEXT_ALIGN_RIGHT) {
        align = (lv_text_align_t)v;
    }
    airui_label_set_text_align(label, align);
    return 0;
}

/**
 * Label:set_align_vertical(align)
 * @api label:set_align_vertical(align)
 * @int align 垂直对齐，支持 airui.TEXT_VALIGN_TOP/MIDDLE/BOTTOM
 */
static int l_label_set_align_vertical(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    int v = (int)luaL_checkinteger(L, 2);
    airui_text_valign_t align = AIRUI_TEXT_VALIGN_TOP;
    if (v == (int)AIRUI_TEXT_VALIGN_TOP || v == (int)AIRUI_TEXT_VALIGN_MIDDLE || v == (int)AIRUI_TEXT_VALIGN_BOTTOM) {
        align = (airui_text_valign_t)v;
    }
    airui_label_set_text_align_vertical(label, align);
    return 0;
}

/**
 * Label:set_on_click(callback)
 * @api label:set_on_click(callback)
 * @function callback 点击回调
 * @return nil
 */
static int l_label_set_on_click(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    luaL_checktype(L, 2, LUA_TFUNCTION);

    lua_pushvalue(L, 2);
    int ref = luaL_ref(L, LUA_REGISTRYINDEX);

    airui_component_meta_t *meta = airui_component_meta_get(label);
    if (meta != NULL) {
        if (airui_component_enable_release_select_dispatch(meta) != AIRUI_OK ||
            airui_component_set_callback_ref(meta, AIRUI_EVENT_CLICKED, ref) != AIRUI_OK) {
            luaL_unref(L, LUA_REGISTRYINDEX, ref);
            return luaL_error(L, "failed to enable label click dispatch");
        }
    } else {
        luaL_unref(L, LUA_REGISTRYINDEX, ref);
    }

    return 0;
}

/**
 * Label:set_on_long_press(callback)
 * @api label:set_on_long_press(callback)
 * @function callback 长按回调，按住>=400ms后在抬起时触发
 * @return nil
 */
static int l_label_set_on_long_press(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    luaL_checktype(L, 2, LUA_TFUNCTION);

    lua_pushvalue(L, 2);
    int ref = luaL_ref(L, LUA_REGISTRYINDEX);

    airui_component_meta_t *meta = airui_component_meta_get(label);
    if (meta != NULL) {
        if (airui_component_enable_release_select_dispatch(meta) != AIRUI_OK ||
            airui_component_set_callback_ref(meta, AIRUI_EVENT_LONG_PRESSED, ref) != AIRUI_OK) {
            luaL_unref(L, LUA_REGISTRYINDEX, ref);
            return luaL_error(L, "failed to enable label long press dispatch");
        }
    } else {
        luaL_unref(L, LUA_REGISTRYINDEX, ref);
    }

    return 0;
}

/**
 * Label:get_text()
 * @api label:get_text()
 * @return string 文本内容
 */
static int l_label_get_text(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    const char *text = airui_label_get_text(label);
    if (text != NULL) {
        lua_pushstring(L, text);
    } else {
        lua_pushstring(L, "");
    }
    return 1;
}

/**
 * Label:get_pos()
 * @api label:get_pos()
 * @return int x X 坐标
 * @return int y Y 坐标
 */
static int l_label_get_pos(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    int32_t x = 0;
    int32_t y = 0;
    if (airui_component_get_pos(label, &x, &y) != AIRUI_OK) {
        return luaL_error(L, "invalid label");
    }
    lua_pushinteger(L, x);
    lua_pushinteger(L, y);
    return 2;
}

/**
 * Label:set_pos(x, y)
 * @api label:set_pos(x, y)
 * @int x X 坐标
 * @int y Y 坐标
 */
static int l_label_set_pos(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    int32_t x = (int32_t)luaL_checkinteger(L, 2);
    int32_t y = (int32_t)luaL_checkinteger(L, 3);
    if (airui_component_set_pos(label, x, y) != AIRUI_OK) {
        return luaL_error(L, "invalid label");
    }
    return 0;
}

/**
 * Label:move(dx, dy)
 * @api label:move(dx, dy)
 * @int dx X 方向偏移量
 * @int dy Y 方向偏移量
 */
static int l_label_move(lua_State *L) {
    lv_obj_t *label = airui_check_component(L, 1, AIRUI_LABEL_MT);
    int32_t dx = (int32_t)luaL_checkinteger(L, 2);
    int32_t dy = (int32_t)luaL_checkinteger(L, 3);
    if (airui_component_move(label, dx, dy) != AIRUI_OK) {
        return luaL_error(L, "invalid label");
    }
    return 0;
}

/**
 * Label:destroy（手动销毁）
 */
static int l_label_destroy(lua_State *L) {
    return airui_component_destroy_userdata(L, 1, AIRUI_LABEL_MT);
}

/**
 * 注册 Label 元表
 * @param L Lua 状态
 */
void airui_register_label_meta(lua_State *L) {
    luaL_newmetatable(L, AIRUI_LABEL_MT);
    airui_component_set_metatable_gc(L);
    
    // 设置方法表
    static const luaL_Reg methods[] = {
        {"set_text", l_label_set_text},
        {"set_symbol", l_label_set_symbol},
        {"set_color", l_label_set_color},
        {"set_font_size", l_label_set_font_size},
        {"set_align", l_label_set_align},
        {"set_align_vertical", l_label_set_align_vertical},
        {"set_on_click", l_label_set_on_click},
        {"set_on_long_press", l_label_set_on_long_press},
        {"get_text", l_label_get_text},
        {"get_pos", l_label_get_pos},
        {"set_pos", l_label_set_pos},
        {"move", l_label_move},
        {"destroy", l_label_destroy},
        {"is_destroyed", airui_component_is_destroyed},
        {NULL, NULL}
    };
    
    luaL_newlib(L, methods);
    lua_setfield(L, -2, "__index");
    
    lua_pop(L, 1);
}

/**
 * Label 创建函数（供主模块注册）
 */
int airui_label_create(lua_State *L) {
    return l_airui_label(L);
}

