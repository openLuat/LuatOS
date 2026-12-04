/*
@module  airui
@summary AIRUI图像库 (LVGL 9.4) - 重构版本
@version 0.1.0
@date    2025.12.02
@tag     LUAT_USE_AIRUI
*/

#include "luat_base.h"
#include "luat_log.h"
#include "lua.h"
#include "lauxlib.h"
#include "rotable2.h"
#include "luat_malloc.h"
#include "../inc/luat_airui.h"
#include "../inc/luat_airui_component.h"
#include "../inc/luat_airui_binding.h"
#include "../inc/luat_airui_symbol.h"
#include "../inc/luat_airui_remote.h"
#include "lvgl9/src/themes/default/lv_theme_default.h"
#include "luat_conf_bsp.h"
#if defined(LUAT_USE_AIRUI_LUATOS)
#include "../src/platform/luatos/luat_airui_platform_luatos.h"
#include "luat_gpio.h"
#endif
#if defined(LUAT_USE_AIRUI_SDL2)
#include <SDL2/SDL.h>
#endif
#include <string.h>

#define LUAT_LOG_TAG "airui"
#include "luat_log.h"

// 全局上下文（单例模式）
static airui_ctx_t *g_ctx = NULL;

// 函数声明
static int l_airui_init(lua_State *L);
static int l_airui_deinit(lua_State *L);
#if defined(LUAT_USE_AIRUI_REMOTE)
static int l_airui_remote_start(lua_State *L);
static int l_airui_remote_capture_rgb(lua_State *L);
static int l_airui_remote_capture_jpeg(lua_State *L);
static int l_airui_remote_read(lua_State *L);
static int l_airui_remote_pointer(lua_State *L);
static int l_airui_remote_stop(lua_State *L);
#endif
static int l_airui_refresh(lua_State *L);
static int l_airui_full_refresh(lua_State *L);
static int l_airui_sleep(lua_State *L);
static int l_airui_wakeup(lua_State *L);
static int l_airui_set_rotation(lua_State *L);
static int l_airui_get_rotation(lua_State *L);
static int l_airui_status(lua_State *L);
static int l_airui_indev_bind_touch(lua_State *L);
static int l_airui_indev_bind_touch_deprecated(lua_State *L);
static int l_airui_device_bind_keypad(lua_State *L);
static int l_airui_keyboard_enable_system(lua_State *L);
static int l_airui_touch_subscribe(lua_State *L);
static int l_airui_touch_unsubscribe(lua_State *L);
static int l_airui_keypad_subscribe(lua_State *L);
static int l_airui_keypad_unsubscribe(lua_State *L);
static int l_airui_font_load(lua_State *L);
static int l_airui_version(lua_State *L);
static int l_airui_debug(lua_State *L);

// Button 模块声明
extern void airui_register_button_meta(lua_State *L);
extern int airui_button_create(lua_State *L);

// Label 模块声明
extern void airui_register_label_meta(lua_State *L);
extern int airui_label_create(lua_State *L);

// Image 模块声明
extern void airui_register_image_meta(lua_State *L);
extern int airui_image_create(lua_State *L);

// Map 模块声明
extern void airui_register_map_meta(lua_State *L);
extern int airui_map_create(lua_State *L);

// Container 模块声明
extern void airui_register_container_meta(lua_State *L);
extern int airui_container_create(lua_State *L);

// Bar 模块声明
extern void airui_register_bar_meta(lua_State *L);
extern int airui_bar_create(lua_State *L);

// Table 模块声明
extern void airui_register_table_meta(lua_State *L);
extern int airui_table_create(lua_State *L);

// TabView 模块声明
extern void airui_register_tabview_meta(lua_State *L);
extern int airui_tabview_create(lua_State *L);

// Win 模块声明
extern void airui_register_win_meta(lua_State *L);
extern int airui_win_create(lua_State *L);

// Dropdown 模块声明
extern void airui_register_dropdown_meta(lua_State *L);
extern int airui_dropdown_create(lua_State *L);

// Switch 模块声明
extern void airui_register_switch_meta(lua_State *L);
extern int airui_switch_create(lua_State *L);

// Msgbox 模块声明
extern void airui_register_msgbox_meta(lua_State *L);
extern int airui_msgbox_create(lua_State *L);

// Textarea 模块声明
extern void airui_register_textarea_meta(lua_State *L);
extern int airui_textarea_create(lua_State *L);

// Keyboard 模块声明
extern void airui_register_keyboard_meta(lua_State *L);
extern int airui_keyboard_create(lua_State *L);

// Lottie 模块声明
extern void airui_register_lottie_meta(lua_State *L);
extern int airui_lottie_create(lua_State *L);

// Slider 模块声明
extern void airui_register_slider_meta(lua_State *L);
extern int airui_slider_create(lua_State *L);

// AnimImg 模块声明
extern void airui_register_animimg_meta(lua_State *L);
extern int airui_animimg_create(lua_State *L);

// Video 模块声明
extern void airui_register_video_meta(lua_State *L);
extern int airui_video_create(lua_State *L);

// Chart 模块声明
extern void airui_register_chart_meta(lua_State *L);
extern int airui_chart_create(lua_State *L);

// Qrcode 模块声明
extern void airui_register_qrcode_meta(lua_State *L);
extern int airui_qrcode_create(lua_State *L);

// Spinner 模块声明
extern void airui_register_spinner_meta(lua_State *L);
extern int airui_spinner_create(lua_State *L);

// Shape 模块声明
extern void airui_register_shape_meta(lua_State *L);
extern int airui_shape_create(lua_State *L);

// CPU3D 模块声明
extern void airui_register_cpu3d_meta(lua_State *L);
extern int airui_cpu3d_create(lua_State *L);

// Checkbox 模块声明
extern void airui_register_checkbox_meta(lua_State *L);
extern int airui_checkbox_create(lua_State *L);

// NES 模块声明
extern void airui_register_nes_meta(lua_State *L);
extern int airui_nes_create(lua_State *L);

// GBC 模块声明
extern void airui_register_gbc_meta(lua_State *L);
extern int airui_gbc_create(lua_State *L);

// Camera 模块声明
#ifdef LUAT_USE_AIRUI_CAMERA
extern void airui_register_camera_meta(lua_State *L);
extern int airui_camera_create(lua_State *L);
#endif

// 模块注册表
static const rotable_Reg_t reg_airui[] = {
    // 基础设置
    {"init", ROREG_FUNC(l_airui_init)},
    {"deinit", ROREG_FUNC(l_airui_deinit)},
#if defined(LUAT_USE_AIRUI_REMOTE)
    {"remote_start", ROREG_FUNC(l_airui_remote_start)},
    {"remote_capture_rgb", ROREG_FUNC(l_airui_remote_capture_rgb)},
    {"remote_capture_jpeg", ROREG_FUNC(l_airui_remote_capture_jpeg)},
    {"remote_read", ROREG_FUNC(l_airui_remote_read)},
    {"remote_pointer", ROREG_FUNC(l_airui_remote_pointer)},
    {"remote_stop", ROREG_FUNC(l_airui_remote_stop)},
#endif
    {"refresh", ROREG_FUNC(l_airui_refresh)},
    {"full_refresh", ROREG_FUNC(l_airui_full_refresh)},
    {"sleep", ROREG_FUNC(l_airui_sleep)},
    {"wakeup", ROREG_FUNC(l_airui_wakeup)},
    {"set_rotation", ROREG_FUNC(l_airui_set_rotation)},
    {"get_rotation", ROREG_FUNC(l_airui_get_rotation)},
    {"status", ROREG_FUNC(l_airui_status)},
    {"device_bind_touch", ROREG_FUNC(l_airui_indev_bind_touch)},
    {"device_bind_keypad", ROREG_FUNC(l_airui_device_bind_keypad)},
    {"keyboard_enable_system", ROREG_FUNC(l_airui_keyboard_enable_system)},
    {"touch_subscribe", ROREG_FUNC(l_airui_touch_subscribe)},
    {"touch_unsubscribe", ROREG_FUNC(l_airui_touch_unsubscribe)},
    {"keypad_subscribe", ROREG_FUNC(l_airui_keypad_subscribe)},
    {"keypad_unsubscribe", ROREG_FUNC(l_airui_keypad_unsubscribe)},
    {"font_load", ROREG_FUNC(l_airui_font_load)},
    {"debug", ROREG_FUNC(l_airui_debug)},
    {"version", ROREG_FUNC(l_airui_version)},
    // 废弃api接口说明，当前保持兼容，todo：后续2.0版本将删除
    {"indev_bind_touch", ROREG_FUNC(l_airui_indev_bind_touch_deprecated)}, // 废弃，使用 airui.device_bind_touch 替代
    // 组件注册
    {"button", ROREG_FUNC(airui_button_create)},
    {"label", ROREG_FUNC(airui_label_create)},
    {"image", ROREG_FUNC(airui_image_create)},
    {"map", ROREG_FUNC(airui_map_create)},
    {"container", ROREG_FUNC(airui_container_create)},
    {"bar", ROREG_FUNC(airui_bar_create)},
    {"table", ROREG_FUNC(airui_table_create)},
    {"tabview", ROREG_FUNC(airui_tabview_create)},
    {"win", ROREG_FUNC(airui_win_create)},
    {"dropdown", ROREG_FUNC(airui_dropdown_create)},
    {"switch", ROREG_FUNC(airui_switch_create)},
    {"msgbox", ROREG_FUNC(airui_msgbox_create)},
    {"textarea", ROREG_FUNC(airui_textarea_create)},
    {"keyboard", ROREG_FUNC(airui_keyboard_create)},
    {"lottie", ROREG_FUNC(airui_lottie_create)},
    {"slider", ROREG_FUNC(airui_slider_create)},
    {"animimg", ROREG_FUNC(airui_animimg_create)},
    {"video", ROREG_FUNC(airui_video_create)},
    {"chart", ROREG_FUNC(airui_chart_create)},
    {"qrcode", ROREG_FUNC(airui_qrcode_create)},
    {"spinner", ROREG_FUNC(airui_spinner_create)},
    {"shape", ROREG_FUNC(airui_shape_create)},
    {"cpu3d", ROREG_FUNC(airui_cpu3d_create)},
    {"checkbox", ROREG_FUNC(airui_checkbox_create)},
    {"nes", ROREG_FUNC(airui_nes_create)},
    {"gbc", ROREG_FUNC(airui_gbc_create)},
#ifdef LUAT_USE_AIRUI_CAMERA
    {"camera", ROREG_FUNC(airui_camera_create)},
#endif
    // 颜色格式常量
    {"COLOR_FORMAT_RGB565", ROREG_INT(AIRUI_COLOR_FORMAT_RGB565)},
    {"COLOR_FORMAT_ARGB8888", ROREG_INT(AIRUI_COLOR_FORMAT_ARGB8888)},
    // 休眠模式常量
    {"SLEEP_MODE_NONE", ROREG_INT(AIRUI_SLEEP_MODE_NONE)},
    {"SLEEP_MODE_LIGHT", ROREG_INT(AIRUI_SLEEP_MODE_LIGHT)},
    {"SLEEP_MODE_DEEP", ROREG_INT(AIRUI_SLEEP_MODE_DEEP)},
    // NES 按键常量
    {"NES_KEY_UP",     ROREG_INT(AIRUI_NES_KEY_UP)},
    {"NES_KEY_DOWN",   ROREG_INT(AIRUI_NES_KEY_DOWN)},
    {"NES_KEY_LEFT",   ROREG_INT(AIRUI_NES_KEY_LEFT)},
    {"NES_KEY_RIGHT",  ROREG_INT(AIRUI_NES_KEY_RIGHT)},
    {"NES_KEY_A",      ROREG_INT(AIRUI_NES_KEY_A)},
    {"NES_KEY_B",      ROREG_INT(AIRUI_NES_KEY_B)},
    {"NES_KEY_START",  ROREG_INT(AIRUI_NES_KEY_START)},
    {"NES_KEY_SELECT", ROREG_INT(AIRUI_NES_KEY_SELECT)},
    // GBC 按键常量
    {"GBC_KEY_UP",     ROREG_INT(AIRUI_GBC_KEY_UP)},
    {"GBC_KEY_DOWN",   ROREG_INT(AIRUI_GBC_KEY_DOWN)},
    {"GBC_KEY_LEFT",   ROREG_INT(AIRUI_GBC_KEY_LEFT)},
    {"GBC_KEY_RIGHT",  ROREG_INT(AIRUI_GBC_KEY_RIGHT)},
    {"GBC_KEY_A",      ROREG_INT(AIRUI_GBC_KEY_A)},
    {"GBC_KEY_B",      ROREG_INT(AIRUI_GBC_KEY_B)},
    {"GBC_KEY_START",  ROREG_INT(AIRUI_GBC_KEY_START)},
    {"GBC_KEY_SELECT", ROREG_INT(AIRUI_GBC_KEY_SELECT)},
    // 文本对齐常量 (和 lvgl 一致)
    {"TEXT_ALIGN_LEFT", ROREG_INT(LV_TEXT_ALIGN_LEFT)},
    {"TEXT_ALIGN_CENTER", ROREG_INT(LV_TEXT_ALIGN_CENTER)},
    {"TEXT_ALIGN_RIGHT", ROREG_INT(LV_TEXT_ALIGN_RIGHT)},
    {"TEXT_VALIGN_TOP", ROREG_INT(AIRUI_TEXT_VALIGN_TOP)},
    {"TEXT_VALIGN_MIDDLE", ROREG_INT(AIRUI_TEXT_VALIGN_MIDDLE)},
    {"TEXT_VALIGN_BOTTOM", ROREG_INT(AIRUI_TEXT_VALIGN_BOTTOM)},
    // TabView 对齐常量 (自己定义的常量)
    {"TABVIEW_PAD_ALL", ROREG_INT(AIRUI_TABVIEW_PAD_ALL)},
    {"TABVIEW_PAD_HOR", ROREG_INT(AIRUI_TABVIEW_PAD_HOR)},
    {"TABVIEW_PAD_VER", ROREG_INT(AIRUI_TABVIEW_PAD_VER)},
    {"TABVIEW_PAD_TOP", ROREG_INT(AIRUI_TABVIEW_PAD_TOP)},
    {"TABVIEW_PAD_BOTTOM", ROREG_INT(AIRUI_TABVIEW_PAD_BOTTOM)},
    {"TABVIEW_PAD_LEFT", ROREG_INT(AIRUI_TABVIEW_PAD_LEFT)},
    {"TABVIEW_PAD_RIGHT", ROREG_INT(AIRUI_TABVIEW_PAD_RIGHT)},
    // 事件常量 (和 lvgl 一致)
    {"EVENT_CLICKED", ROREG_INT(LV_EVENT_CLICKED)},
    {"EVENT_PRESSED", ROREG_INT(LV_EVENT_PRESSED)},
    {"EVENT_RELEASED", ROREG_INT(LV_EVENT_RELEASED)},
    {"EVENT_VALUE_CHANGED", ROREG_INT(LV_EVENT_VALUE_CHANGED)},
    // 触摸状态常量
    {"TP_DOWN", ROREG_INT(AIRUI_TOUCH_STATE_DOWN)},
    {"TP_HOLD", ROREG_INT(AIRUI_TOUCH_STATE_HOLD)},
    {"TP_UP", ROREG_INT(AIRUI_TOUCH_STATE_UP)},
    // PC模拟器键盘常量
    {"KEY_0", ROREG_INT(AIRUI_LUA_KEY_0)},
    {"KEY_1", ROREG_INT(AIRUI_LUA_KEY_1)},
    {"KEY_2", ROREG_INT(AIRUI_LUA_KEY_2)},
    {"KEY_3", ROREG_INT(AIRUI_LUA_KEY_3)},
    {"KEY_4", ROREG_INT(AIRUI_LUA_KEY_4)},
    {"KEY_5", ROREG_INT(AIRUI_LUA_KEY_5)},
    {"KEY_6", ROREG_INT(AIRUI_LUA_KEY_6)},
    {"KEY_7", ROREG_INT(AIRUI_LUA_KEY_7)},
    {"KEY_8", ROREG_INT(AIRUI_LUA_KEY_8)},
    {"KEY_9", ROREG_INT(AIRUI_LUA_KEY_9)},
    {"KEY_UP", ROREG_INT(AIRUI_LUA_KEY_UP)},
    {"KEY_DOWN", ROREG_INT(AIRUI_LUA_KEY_DOWN)},
    {"KEY_LEFT", ROREG_INT(AIRUI_LUA_KEY_LEFT)},
    {"KEY_RIGHT", ROREG_INT(AIRUI_LUA_KEY_RIGHT)},
    {"KEY_OK", ROREG_INT(AIRUI_LUA_KEY_OK)},
    {"KEY_BACK", ROREG_INT(AIRUI_LUA_KEY_BACK)},
    {"KEY_ESC", ROREG_INT(AIRUI_LUA_KEY_ESC)},
    // 图标常量
    AIRUI_SYMBOL_REG,
    {NULL, ROREG_INT(0)}
};

LUAMOD_API int luaopen_airui(lua_State *L) {
    // 注册各组件元表
    airui_register_button_meta(L);
    airui_register_label_meta(L);
    airui_register_image_meta(L);
    airui_register_map_meta(L);
    airui_register_container_meta(L);
    airui_register_bar_meta(L);
    airui_register_table_meta(L);
    airui_register_tabview_meta(L);
    airui_register_win_meta(L);
    airui_register_dropdown_meta(L);
    airui_register_switch_meta(L);
    airui_register_msgbox_meta(L);
    airui_register_textarea_meta(L);
    airui_register_keyboard_meta(L);
    airui_register_lottie_meta(L);
    airui_register_slider_meta(L);
    airui_register_animimg_meta(L);
    airui_register_video_meta(L);
    airui_register_chart_meta(L);
    airui_register_qrcode_meta(L);
    airui_register_spinner_meta(L);
    airui_register_shape_meta(L);
    airui_register_cpu3d_meta(L);
    airui_register_checkbox_meta(L);
    airui_register_nes_meta(L);
    airui_register_gbc_meta(L);
#ifdef LUAT_USE_AIRUI_CAMERA
    airui_register_camera_meta(L);
#endif
    // 注册模块函数
    luat_newlib2(L, reg_airui);
    return 1;
}

/**
 * 初始化 AIRUI
 * @api airui.init(width, height, color_format)
 * @int width 屏幕宽度，默认 480
 * @int height 屏幕高度，默认 320
 * @int color_format 颜色格式，可选，默认 RGB565
 *                   可用值：airui.COLOR_FORMAT_RGB565（嵌入式，节省内存）
 *                          airui.COLOR_FORMAT_ARGB8888（默认，高质量）
 * @return bool 成功返回 true，失败返回 false
 */
static int l_airui_init(lua_State *L) {
#if defined(LUAT_USE_PLCUI) && defined(LUAT_USE_AIRUI_SDL2)
    // 当前plcui和airui不能同时使用，避免冲突
    lua_getfield(L, LUA_REGISTRYINDEX, "plcui_active");
    bool plcui_active = lua_toboolean(L, -1) != 0;
    lua_pop(L, 1);
    if (plcui_active) {
        LLOGE("deinitialize plcui before initializing airui");
        lua_pushboolean(L, 0);
        return 1;
    }
#endif

    if (g_ctx != NULL) {
        LLOGE("airui already initialized");
        lua_pushboolean(L, 0);
        return 1;
    }
    
    int w = luaL_optinteger(L, 1, 480);
    int h = luaL_optinteger(L, 2, 320);
    
    // 获取颜色格式参数，默认为RGB565
    lv_color_format_t color_format = (lv_color_format_t)luaL_optinteger(L, 3, AIRUI_COLOR_FORMAT_RGB565);
    
    // 验证颜色格式是否有效，需要和lvgl的颜色格式对应（只支持 RGB565 和 ARGB8888）
    if (color_format != AIRUI_COLOR_FORMAT_RGB565 && 
        color_format != AIRUI_COLOR_FORMAT_ARGB8888) {
        LLOGE("airui.init: invalid color format %d, using RGB565", color_format);
        color_format = AIRUI_COLOR_FORMAT_RGB565;
    }
    
    // 分配上下文
    g_ctx = luat_heap_malloc(sizeof(airui_ctx_t));
    if (g_ctx == NULL) {
        lua_pushboolean(L, 0);
        return 1;
    }
    
    // 创建上下文（自动选择平台驱动）
    int ret = airui_ctx_create(g_ctx, NULL);
    if (ret != 0) {
        luat_heap_free(g_ctx);
        g_ctx = NULL;
        lua_pushboolean(L, 0);
        return 1;
    }
    
    // 存储 Lua 主线程状态，避免协程结束导致悬空指针
    lua_rawgeti(L, LUA_REGISTRYINDEX, LUA_RIDX_MAINTHREAD);
    g_ctx->L = lua_tothread(L, -1);
    lua_pop(L, 1);
    
    // 将上下文存储到注册表
    lua_pushlightuserdata(L, g_ctx);
    lua_setfield(L, LUA_REGISTRYINDEX, "airui_ctx");
    
    // 初始化 AIRUI（使用指定的颜色格式）
    ret = airui_init(g_ctx, w, h, color_format);
    if (ret != 0) {
        airui_ctx_create(g_ctx, NULL);  // 清理
        luat_heap_free(g_ctx);
        g_ctx = NULL;
#if defined(LUAT_USE_PLCUI) && defined(LUAT_USE_AIRUI_SDL2)
        lua_pushnil(L);
        lua_setfield(L, LUA_REGISTRYINDEX, "airui_ctx");
#endif
        lua_pushboolean(L, 0);
        return 1;
    }
    
    lua_pushboolean(L, 1);
    return 1;
}

/**
 * 反初始化 AIRUI
 * @api airui.deinit()
 * @return nil
 */
static int l_airui_deinit(lua_State *L) {
    (void)L;
    
    if (g_ctx != NULL) {
        airui_deinit(g_ctx);
        luat_heap_free(g_ctx);
        g_ctx = NULL;
        
        // 清除注册表中的上下文
        lua_pushnil(L);
        lua_setfield(L, LUA_REGISTRYINDEX, "airui_ctx");
    }
    
    return 0;
}

#if defined(LUAT_USE_AIRUI_REMOTE)
static int l_airui_remote_error(lua_State *L, int error) {
    lua_pushnil(L);
    lua_pushinteger(L, error);
    return 2;
}

/**
 * 启动 AirUI 远控
 * @api airui.remote_start()
 * @return bool|nil 成功返回 true，失败返回 nil 和错误码
 */
static int l_airui_remote_start(lua_State *L) {
    int ret = airui_remote_start(g_ctx);
    if (ret != AIRUI_OK) {
        return l_airui_remote_error(L, ret);
    }
    lua_pushboolean(L, true);
    return 1;
}

static int l_airui_remote_capture_frame(lua_State *L, bool jpeg) {
    lua_Integer scale = luaL_checkinteger(L, 1);
    lua_Integer previous = luaL_optinteger(L, 2, 0);
    if (g_ctx == NULL || g_ctx->remote == NULL || airui_is_sleeping(g_ctx)) {
        return l_airui_remote_error(L, AIRUI_ERR_NOT_INITIALIZED);
    }
    if (scale < 0 || (uint64_t)scale > UINT32_MAX || previous < 0 || (uint64_t)previous > UINT32_MAX) {
        return l_airui_remote_error(L, AIRUI_ERR_INVALID_PARAM);
    }

    airui_remote_capture_info_t info;
    int ret = jpeg ? airui_remote_capture_jpeg(g_ctx, (uint32_t)scale, (uint32_t)previous, &info)
                   : airui_remote_capture_rgb(g_ctx, (uint32_t)scale, (uint32_t)previous, &info);
    if (ret != AIRUI_OK) {
        return l_airui_remote_error(L, ret);
    }
    lua_pushinteger(L, info.frame_id);
    lua_pushinteger(L, info.width);
    lua_pushinteger(L, info.height);
    lua_pushinteger(L, info.len);
    lua_pushinteger(L, info.screen_width);
    lua_pushinteger(L, info.screen_height);
    return 6;
}

/**
 * 采集已提交的 RGB565 画面
 * @api airui.remote_capture_rgb(scale, previous_frame_id)
 * @int 降采样因子，支持 1、2、4
 * @int 上一次收到的帧编号，可选，默认 0，切换格式时传 0
 * @return int|nil 帧编号、宽、高、RGB565 字节数、屏幕宽、屏幕高。帧编号相同时字节数为 0，失败返回 nil 和错误码
 */
static int l_airui_remote_capture_rgb(lua_State *L) {
    return l_airui_remote_capture_frame(L, false);
}

/**
 * 缓存一帧 JPEG 预览，返回值与 remote_capture_rgb 相同，len 为 JPEG 字节数
 * @api airui.remote_capture_jpeg(scale, previous)
 * @int 缩小倍率，1、2 或 4
 * @int 已显示帧序号，可省略
 * @return int|nil 帧号，失败返回 nil 和错误码
 * @return int 宽度
 * @return int 高度
 * @return int JPEG 字节数，画面未更新时为 0
 * @return int 屏幕原始宽度
 * @return int 屏幕原始高度
 */
static int l_airui_remote_capture_jpeg(lua_State *L) {
    return l_airui_remote_capture_frame(L, true);
}

/**
 * 分片读取已缓存的 RGB565 或 JPEG 画面
 * @api airui.remote_read(frame_id, offset, len)
 * @int 帧编号
 * @int 字节偏移，从 0 开始
 * @int 读取字节数
 * @return string|nil 像素数据，失败返回 nil 和错误码
 */
static int l_airui_remote_read(lua_State *L) {
    lua_Integer frame_id = luaL_checkinteger(L, 1);
    lua_Integer offset = luaL_checkinteger(L, 2);
    lua_Integer len = luaL_checkinteger(L, 3);
    if (frame_id < 0 || (uint64_t)frame_id > UINT32_MAX ||
        offset < 0 || (uint64_t)offset > SIZE_MAX || len <= 0 || (uint64_t)len > SIZE_MAX) {
        return l_airui_remote_error(L, AIRUI_ERR_INVALID_PARAM);
    }

    const uint8_t *data;
    int ret = airui_remote_read(g_ctx, (uint32_t)frame_id, (size_t)offset, (size_t)len, &data);
    if (ret != AIRUI_OK) {
        return l_airui_remote_error(L, ret);
    }
    lua_pushlstring(L, (const char *)data, (size_t)len);
    return 1;
}

/**
 * 提交一个远程指针事件
 * @api airui.remote_pointer(kind, x, y)
 * @int 事件类型，1 按下、2 移动、3 抬起、4 取消
 * @int 屏幕原始坐标 x，取消时可省略
 * @int 屏幕原始坐标 y，取消时可省略
 * @return bool|nil 成功入队或取消返回 true，失败返回 nil 和错误码
 */
static int l_airui_remote_pointer(lua_State *L) {
    lua_Integer kind = luaL_checkinteger(L, 1);
    if (g_ctx == NULL || g_ctx->remote == NULL) {
        return l_airui_remote_error(L, AIRUI_ERR_NOT_INITIALIZED);
    }

    lua_Integer x = 0;
    lua_Integer y = 0;
    if (kind != AIRUI_REMOTE_POINTER_CANCEL) {
        x = luaL_checkinteger(L, 2);
        y = luaL_checkinteger(L, 3);
    }
    if (kind < AIRUI_REMOTE_POINTER_DOWN || kind > AIRUI_REMOTE_POINTER_CANCEL ||
        x < 0 || x > INT32_MAX || y < 0 || y > INT32_MAX) {
        return l_airui_remote_error(L, AIRUI_ERR_INVALID_PARAM);
    }

    int ret = airui_remote_pointer(g_ctx, (airui_remote_pointer_kind_t)kind, (int32_t)x, (int32_t)y);
    if (ret != AIRUI_OK) {
        return l_airui_remote_error(L, ret);
    }
    lua_pushboolean(L, true);
    return 1;
}

/**
 * 停止并释放 AirUI 远控
 * @api airui.remote_stop()
 * @return nil
 */
static int l_airui_remote_stop(lua_State *L) {
    (void)L;
    airui_remote_stop(g_ctx);
    return 0;
}
#endif

/**
 * 刷新 LVGL 显示（执行定时器处理）
 * @api airui.refresh()
 * @return nil
 */
static int l_airui_refresh(lua_State *L) {
    (void)L;
    
    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized, call airui.init() first");
        return 0;
    }
    
    return luaL_error(L,
        "airui.refresh() 已在 AirUI 1.2.0 后移除；AirUI 已改为自动刷新，请删除该调用");
}

/**
 * 强制全屏刷新 AIRUI
 * @api airui.full_refresh()
 * @return bool 成功返回 true，失败返回 false
 */
static int l_airui_full_refresh(lua_State *L) {
    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized, call airui.init() first");
        return 0;
    }

    lua_pushboolean(L, airui_full_refresh(g_ctx) == 0 ? 1 : 0);
    return 1;
}

/**
 * 休眠 AIRUI
 * @api airui.sleep(opts)
 * @table opts 可选配置
 * @int|string opts.mode 可选，休眠模式，支持 airui.SLEEP_MODE_LIGHT / airui.SLEEP_MODE_DEEP，或 "light" / "deep"
 * @bool opts.power_down_lcd 休眠时是否关闭 LCD 背光，默认 true
 * @note 默认进入深度睡眠
 * @return bool 成功返回 true，失败返回 false
 */
static airui_sleep_mode_t airui_lua_parse_sleep_mode(lua_State *L, int idx) {
    if (lua_isinteger(L, idx)) {
        int mode = lua_tointeger(L, idx);
        if (mode == AIRUI_SLEEP_MODE_LIGHT || mode == AIRUI_SLEEP_MODE_DEEP) {
            return (airui_sleep_mode_t)mode;
        }
        return AIRUI_SLEEP_MODE_NONE;
    }

    if (lua_isstring(L, idx)) {
        const char *mode = lua_tostring(L, idx);
        if (mode != NULL) {
            if (strcmp(mode, "light") == 0) {
                return AIRUI_SLEEP_MODE_LIGHT;
            }
            if (strcmp(mode, "deep") == 0) {
                return AIRUI_SLEEP_MODE_DEEP;
            }
        }
    }

    return AIRUI_SLEEP_MODE_NONE;
}

static int l_airui_sleep(lua_State *L) {
    bool power_down_lcd = true;
    airui_sleep_mode_t sleep_mode = AIRUI_SLEEP_MODE_DEEP;

    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized, call airui.init() first");
        return 0;
    }

    if (lua_istable(L, 1)) {
        lua_getfield(L, 1, "power_down_lcd");
        if (!lua_isnil(L, -1)) {
            power_down_lcd = lua_toboolean(L, -1) ? true : false;
        }
        lua_pop(L, 1);

        lua_getfield(L, 1, "mode");
        if (!lua_isnil(L, -1)) {
            sleep_mode = airui_lua_parse_sleep_mode(L, -1);
            if (sleep_mode == AIRUI_SLEEP_MODE_NONE) {
                return luaL_error(L, "invalid airui.sleep mode, use 'light' or 'deep'");
            }
        }
        lua_pop(L, 1);
    }

    g_ctx->sleep_power_down_lcd = power_down_lcd;
    lua_pushboolean(L, airui_sleep_ex(g_ctx, sleep_mode) == 0 ? 1 : 0);
    return 1;
}

/**
 * 唤醒 AIRUI
 * @api airui.wakeup(opts)
 * @table opts 可选配置
 * @bool opts.auto_refresh 唤醒后是否自动刷新，默认 true
 * @return bool 成功返回 true，失败返回 false
 */
static int l_airui_wakeup(lua_State *L) {
    bool auto_refresh = true;

    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized, call airui.init() first");
        return 0;
    }

    if (lua_istable(L, 1)) {
        lua_getfield(L, 1, "auto_refresh");
        if (!lua_isnil(L, -1)) {
            auto_refresh = lua_toboolean(L, -1) ? true : false;
        }
        lua_pop(L, 1);
    }

    lua_pushboolean(L, airui_wakeup(g_ctx, auto_refresh) == 0 ? 1 : 0);
    return 1;
}

/**
 * 设置 AIRUI 显示旋转
 * @api airui.set_rotation(rotation)
 * @int rotation 旋转角度，仅支持 0/90/180/270
 * @return bool 成功返回 true，失败返回 false
 */
static int l_airui_set_rotation(lua_State *L) {
    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized, call airui.init() first");
        return 0;
    }

    int rotation = luaL_checkinteger(L, 1);
    lua_pushboolean(L, airui_display_set_rotation(g_ctx, (uint16_t)rotation) == AIRUI_OK ? 1 : 0);
    return 1;
}

/**
 * 获取 AIRUI 当前显示旋转
 * @api airui.get_rotation()
 * @return int 当前旋转角度，0/90/180/270
 */
static int l_airui_get_rotation(lua_State *L) {
    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized, call airui.init() first");
        return 0;
    }

    lua_pushinteger(L, airui_display_get_rotation(g_ctx));
    return 1;
}

/**
 * 获取 AIRUI 当前状态
 * @api airui.status()
 * @return table 状态表，包含 rotation/w/h/sleeping/sleep_mode
 */
static int l_airui_status(lua_State *L) {
    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized, call airui.init() first");
        return 0;
    }

    lua_createtable(L, 0, 5);

    lua_pushinteger(L, airui_display_get_rotation(g_ctx));
    lua_setfield(L, -2, "rotation");

    lua_pushinteger(L, g_ctx->width);
    lua_setfield(L, -2, "w");

    lua_pushinteger(L, g_ctx->height);
    lua_setfield(L, -2, "h");

    lua_pushboolean(L, airui_is_sleeping(g_ctx) ? 1 : 0);
    lua_setfield(L, -2, "sleeping");

    lua_pushinteger(L, airui_get_sleep_mode(g_ctx));
    lua_setfield(L, -2, "sleep_mode");

    return 1;
}

/**
 * 绑定触摸输入配置到 LuatOS 平台
 * @api airui.device_bind_touch(tp_cfg)
 * @userdata tp_cfg luat_tp_config_t*（lightuserdata）
 * @return bool 绑定是否成功
 */
static int l_airui_indev_bind_touch(lua_State *L) {
#if defined(LUAT_USE_AIRUI_LUATOS)
    luat_tp_config_t *tp_cfg = (luat_tp_config_t *)lua_touserdata(L, 1);
    if (tp_cfg == NULL) {
        LLOGE("device_bind_touch tp_cfg is NULL");
        lua_pushboolean(L, 0);
        return 1;
    }

    /* 保存到平台绑定，供初始化时同步 */
    airui_platform_luatos_bind_tp(tp_cfg);

    /* 如果上下文已存在且平台数据已分配，运行时也同步一份 */
    if (g_ctx && g_ctx->platform_data) {
        luatos_platform_data_t *data = (luatos_platform_data_t *)g_ctx->platform_data;
        data->tp_config = tp_cfg;
    }

    LLOGD("device_bind_touch bind %p", tp_cfg);
    lua_pushboolean(L, 1);
    return 1;
// SDL2 路径：SDL 输入已经通过事件轮询获取，无需绑定 TP
#elif defined(LUAT_USE_AIRUI_SDL2)
    (void)L;
    LLOGI("device_bind_touch ignored on SDL2 (mouse/SDL events used)");
    lua_pushboolean(L, 1);
    return 1;
#else
    (void)L;
    LLOGE("device_bind_touch unsupported on this platform");
    lua_pushboolean(L, 0);
    return 1;
#endif
}

static int l_airui_indev_bind_touch_deprecated(lua_State *L) {
    (void)L;
    return luaL_error(L,
        "airui.indev_bind_touch() 已在 AirUI 1.2.0 后移除；请改用 airui.device_bind_touch(...)");
}

#if defined(LUAT_USE_AIRUI_LUATOS)
static int airui_read_keypad_pin_field(lua_State *L, int idx, const char *key)
{
    int pin = -1;

    lua_getfield(L, idx, key);
    if (lua_isinteger(L, -1)) {
        pin = (int)lua_tointeger(L, -1);
    }
    lua_pop(L, 1);

    if (pin >= 0) {
        return pin;
    }

    lua_getfield(L, idx, "pins");
    if (lua_istable(L, -1)) {
        lua_getfield(L, -1, key);
        if (lua_isinteger(L, -1)) {
            pin = (int)lua_tointeger(L, -1);
        }
        lua_pop(L, 1);
    }
    lua_pop(L, 1);

    return pin;
}

static uint8_t airui_read_keypad_pull_mode(lua_State *L, int idx)
{
    uint8_t pull = LUAT_GPIO_PULLUP;
    lua_getfield(L, idx, "pull");
    if (lua_isinteger(L, -1)) {
        pull = (uint8_t)lua_tointeger(L, -1);
    } else if (lua_isstring(L, -1)) {
        const char *mode = lua_tostring(L, -1);
        if (mode != NULL) {
            if (strcmp(mode, "default") == 0) {
                pull = LUAT_GPIO_DEFAULT;
            } else if (strcmp(mode, "pulldown") == 0) {
                pull = LUAT_GPIO_PULLDOWN;
            } else {
                pull = LUAT_GPIO_PULLUP;
            }
        }
    }
    lua_pop(L, 1);
    return pull;
}
#endif

#if defined(LUAT_USE_AIRUI_SDL2)
/**
 * 将字符串转换为SDL_Keycode（辅助函数）
 */
static int sdl_string_to_keycode(const char *key_name)
{
    if (key_name == NULL) {
        return 0;
    }
    
    // 方向键
    if (strcmp(key_name, "up") == 0) return SDLK_UP;
    if (strcmp(key_name, "down") == 0) return SDLK_DOWN;
    if (strcmp(key_name, "left") == 0) return SDLK_LEFT;
    if (strcmp(key_name, "right") == 0) return SDLK_RIGHT;
    
    // 字母键
    if (strlen(key_name) == 1 && key_name[0] >= 'a' && key_name[0] <= 'z') {
        return SDLK_a + (key_name[0] - 'a');
    }
    if (strlen(key_name) == 1 && key_name[0] >= 'A' && key_name[0] <= 'Z') {
        return SDLK_a + (key_name[0] - 'A');
    }
    
    // 数字键
    if (strlen(key_name) == 1 && key_name[0] >= '0' && key_name[0] <= '9') {
        return SDLK_0 + (key_name[0] - '0');
    }
    
    // 特殊键
    if (strcmp(key_name, "return") == 0 || strcmp(key_name, "enter") == 0) return SDLK_RETURN;
    if (strcmp(key_name, "space") == 0) return SDLK_SPACE;
    if (strcmp(key_name, "escape") == 0 || strcmp(key_name, "esc") == 0) return SDLK_ESCAPE;
    if (strcmp(key_name, "backspace") == 0) return SDLK_BACKSPACE;
    if (strcmp(key_name, "tab") == 0) return SDLK_TAB;
    
    return 0;
}

/**
 * 从Lua表读取按键配置（辅助函数）
 */
static int sdl_read_keypad_field(lua_State *L, int idx, const char *key, int default_val)
{
    int val = default_val;
    lua_getfield(L, idx, key);
    if (!lua_isnil(L, -1)) {
        if (lua_isstring(L, -1)) {
            const char *key_name = lua_tostring(L, -1);
            val = sdl_string_to_keycode(key_name);
        } else if (lua_isinteger(L, -1)) {
            val = (int)lua_tointeger(L, -1);
        }
    }
    lua_pop(L, 1);
    return val;
}
#endif

/**
 * 绑定按键输入配置
 * @api airui.device_bind_keypad(cfg)
 * @table cfg 配置表
 * @int|table cfg.up 或 cfg.pins.up
 * @int|table cfg.down 或 cfg.pins.down
 * @int|table cfg.left 或 cfg.pins.left
 * @int|table cfg.right 或 cfg.pins.right
 * @int|table cfg.ok 或 cfg.pins.ok
 * @int|table cfg.back 或 cfg.pins.back
 * @bool cfg.active_low 可选，默认 true
 * @string|int cfg.pull 可选，默认 "pullup"
 * @return bool 绑定是否成功
 */
static int l_airui_device_bind_keypad(lua_State *L) {
#if defined(LUAT_USE_AIRUI_LUATOS)
    luaL_checktype(L, 1, LUA_TTABLE);

    airui_luatos_keypad_cfg_t cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.up = airui_read_keypad_pin_field(L, 1, "up");
    cfg.down = airui_read_keypad_pin_field(L, 1, "down");
    cfg.left = airui_read_keypad_pin_field(L, 1, "left");
    cfg.right = airui_read_keypad_pin_field(L, 1, "right");
    cfg.ok = airui_read_keypad_pin_field(L, 1, "ok");
    cfg.back = airui_read_keypad_pin_field(L, 1, "back");
    cfg.active_low = airui_marshal_bool(L, 1, "active_low", true) ? 1 : 0;
    cfg.pull_mode = airui_read_keypad_pull_mode(L, 1);
    cfg.enabled = 1;

    airui_platform_luatos_bind_keypad(&cfg);

    if (g_ctx && g_ctx->platform_data) {
        luatos_platform_data_t *data = (luatos_platform_data_t *)g_ctx->platform_data;
        data->keypad_cfg = cfg;
    }

    LLOGD("device_bind_keypad bind luatos up=%d down=%d left=%d right=%d ok=%d back=%d active_low=%d pull=%d",
          cfg.up, cfg.down, cfg.left, cfg.right, cfg.ok, cfg.back, cfg.active_low, cfg.pull_mode);
    lua_pushboolean(L, 1);
    return 1;
#elif defined(LUAT_USE_AIRUI_SDL2)
    // SDL2按键配置结构
    typedef struct {
        int up;
        int down;
        int left;
        int right;
        int ok;
        int back;
    } sdl_keypad_cfg_t;
    
    extern void airui_platform_sdl2_bind_keypad(bool enable);
    extern void airui_platform_sdl2_bind_keypad_cfg(const void *cfg);
    
    sdl_keypad_cfg_t cfg = {0};
    bool has_cfg = false;
    
    // 读取配置（如果提供）
    if (lua_istable(L, 1)) {
        // 读取各个按键配置，如果存在则使用，否则使用默认值
        int up_val = sdl_read_keypad_field(L, 1, "up", 0);
        int down_val = sdl_read_keypad_field(L, 1, "down", 0);
        int left_val = sdl_read_keypad_field(L, 1, "left", 0);
        int right_val = sdl_read_keypad_field(L, 1, "right", 0);
        int ok_val = sdl_read_keypad_field(L, 1, "ok", 0);
        int back_val = sdl_read_keypad_field(L, 1, "back", 0);
        
        // 如果至少有一个配置项被设置，则应用配置
        if (up_val != 0 || down_val != 0 || left_val != 0 || right_val != 0 || ok_val != 0 || back_val != 0) {
            cfg.up = (up_val != 0) ? up_val : SDLK_UP;
            cfg.down = (down_val != 0) ? down_val : SDLK_DOWN;
            cfg.left = (left_val != 0) ? left_val : SDLK_LEFT;
            cfg.right = (right_val != 0) ? right_val : SDLK_RIGHT;
            cfg.ok = (ok_val != 0) ? ok_val : SDLK_RETURN;
            cfg.back = (back_val != 0) ? back_val : SDLK_BACKSPACE;
            has_cfg = true;
        }
    }
    
    // 应用配置
    if (has_cfg) {
        airui_platform_sdl2_bind_keypad_cfg(&cfg);
        LLOGD("device_bind_keypad SDL2 config: up=%d down=%d left=%d right=%d ok=%d back=%d",
              cfg.up, cfg.down, cfg.left, cfg.right, cfg.ok, cfg.back);
    } else {
        airui_platform_sdl2_bind_keypad(true);
        LLOGD("device_bind_keypad enabled on SDL2 (default: 0-9/Arrow/Enter/Backspace/Esc subscribe, Arrow/Enter/Backspace/Esc navigate)");
    }
    lua_pushboolean(L, 1);
    return 1;
#else
    (void)L;
    LLOGE("device_bind_keypad unsupported on this platform");
    lua_pushboolean(L, 0);
    return 1;
#endif
}

static int l_airui_keyboard_enable_system(lua_State *L) {
    bool enable = lua_toboolean(L, 1);
    airui_ctx_t *ctx = NULL;
    lua_getfield(L, LUA_REGISTRYINDEX, "airui_ctx");
    if (lua_type(L, -1) == LUA_TLIGHTUSERDATA) {
        ctx = (airui_ctx_t *)lua_touserdata(L, -1);
    }
    lua_pop(L, 1);

    if (ctx == NULL) {
        luaL_error(L, "airui not initialized");
        return 0;
    }

    int ret = airui_system_keyboard_enable(ctx, enable);
    lua_pushboolean(L, ret == AIRUI_OK);
    return 1;
}

// 订阅触摸事件
static int l_airui_touch_subscribe(lua_State *L) {
    int ref;
    int ret;

    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized");
        return 0;
    }

    luaL_checktype(L, 1, LUA_TFUNCTION);
    lua_pushvalue(L, 1);
    ref = luaL_ref(L, LUA_REGISTRYINDEX);
    ret = airui_touch_subscribe(g_ctx, L, ref);
    if (ret != AIRUI_OK) {
        luaL_unref(L, LUA_REGISTRYINDEX, ref);
        lua_pushboolean(L, 0);
        return 1;
    }

    lua_pushboolean(L, 1);
    return 1;
}

// 取消触摸事件订阅
static int l_airui_touch_unsubscribe(lua_State *L) {
    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized");
        return 0;
    }

    airui_touch_unsubscribe(g_ctx, L);
    return 0;
}

/**
 * 订阅键盘事件
 * @api airui.keypad_subscribe(callback)
 * @function callback 回调函数，参数: key(SDL keycode), pressed(bool), timestamp(int)
 * @return bool 成功返回 true，失败返回 false
 */
static int l_airui_keypad_subscribe(lua_State *L) {
    int ref;
    int ret;

    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized");
        return 0;
    }

    luaL_checktype(L, 1, LUA_TFUNCTION);
    lua_pushvalue(L, 1);
    ref = luaL_ref(L, LUA_REGISTRYINDEX);
    ret = airui_keypad_subscribe(g_ctx, L, ref);
    if (ret != AIRUI_OK) {
        luaL_unref(L, LUA_REGISTRYINDEX, ref);
        lua_pushboolean(L, 0);
        return 1;
    }

    lua_pushboolean(L, 1);
    return 1;
}

/**
 * 取消键盘事件订阅
 * @api airui.keypad_unsubscribe()
 * @return nil
 */
static int l_airui_keypad_unsubscribe(lua_State *L) {
    if (g_ctx == NULL) {
        luaL_error(L, "airui not initialized");
        return 0;
    }

    airui_keypad_unsubscribe(g_ctx, L);
    return 0;
}

/**
 * 加载字体
 * @api airui.font_load(config)
 * @table config 配置表
 * @string config.type 字体类型，"hzfont" 或 "bin"
 * @string config.path 字体路径，对于 "hzfont"，传 nil 则使用内置字库
 * @int config.size 可选，TTF 字体大小，默认 16
 * @int config.cache_size 可选，TTF 缓存数量，默认 1024
 * @int config.antialias 可选，TTF 抗锯齿等级，默认 -1（自动）；1=低，2=中，3=高
 * @bool config.load_to_psram 可选，是否将字体及缓存加载到 PSRAM（默认 false）
 * @bool config.global 可选，是否设为全局默认字体（默认 true）
 * @return userdata 字体指针
 */
static int l_airui_font_load(lua_State *L) {
    luaL_checktype(L, 1, LUA_TTABLE);
    const char *type = airui_marshal_string(L, 1, "type", NULL);
    if (type == NULL) {
        luaL_error(L, "font_load: config.type is required");
        return 0;
    }
    lv_font_t *font = NULL;
    bool set_global = airui_marshal_bool(L, 1, "global", true);

    if (strcmp(type, "hzfont") == 0) {
        const char *path = airui_marshal_string(L, 1, "path", NULL);
        uint16_t size = airui_marshal_integer(L, 1, "size", 16);
        uint32_t cache_size = airui_marshal_integer(L, 1, "cache_size", 1024);
        int antialias = airui_marshal_integer(L, 1, "antialias", -1);
        bool load_to_psram = airui_marshal_bool(L, 1, "load_to_psram", false);
        font = airui_font_hzfont_create(path, size, cache_size, antialias, load_to_psram);
        if (font == NULL) {
            LLOGE("font_load: failed to create hzfont");
            return 0;
        }
    } else if (strcmp(type, "bin") == 0) {
        const char *path = luaL_checkstring(L, 2);
        font = lv_binfont_create(path);
        if (font == NULL) {
            LLOGE("font_load: failed to create bin font");
            return 0;
        }
    } else {
        LLOGE("font_load: unsupported type %s", type);
        return 0;
    }

    if (font) {
        if (set_global) {
            // 设置为全局默认字体
            lv_obj_set_style_text_font(lv_screen_active(), font, 0);
            /* 更新主题字体 — 直接调用 init 原地重建 styles（不先 deinit，
             * 避免 theme 地址变化导致已有对象引用悬空） */
            if (lv_theme_default_is_inited()) {
                lv_theme_default_init(g_ctx->display,lv_palette_main(LV_PALETTE_BLUE),lv_palette_darken(LV_PALETTE_BLUE, 2),false,font);
            }
        }

        lua_pushlightuserdata(L, font);
        return 1;
    }else{
        LLOGE("font_load: failed to create font");
        return 0;
    }
    
    return 0;
}

/**
 * 调试开关与状态
 * @api airui.debug(enable)
 * @bool enable true 开启，false 关闭
 * @return bool|table
 */
static int l_airui_debug(lua_State *L) {
    int argc = lua_gettop(L);

    if (argc == 0) {
        lua_newtable(L);

        lua_pushboolean(L, g_ctx != NULL && g_ctx->debug_enabled);
        lua_setfield(L, -2, "enabled");

        lua_pushinteger(L, g_ctx != NULL ? g_ctx->debug_last_fps : 0);
        lua_setfield(L, -2, "fps");

        lua_pushinteger(L, g_ctx != NULL ? g_ctx->debug_last_mem_used_pct : 0);
        lua_setfield(L, -2, "mem_used_pct");

        lua_pushinteger(L, g_ctx != NULL ? g_ctx->debug_component_count : 0);
        lua_setfield(L, -2, "component_count");

        return 1;
    }

    bool enable = lua_toboolean(L, 1);

    if (g_ctx == NULL) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, "airui not initialized, call airui.init() first");
        return 2;
    }

    int ret = airui_debug_set_enabled(g_ctx, enable);
    if (ret != AIRUI_OK) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, airui_strerror((airui_err_t)ret));
        return 2;
    }

    lua_pushboolean(L, 1);
    return 1;
}

/**
 * 获取 AIRUI 库的版本号
 * @api airui.version()
 * @return string 当前版本（由 AIRUI_VERSION 提供）
 */
static int l_airui_version(lua_State *L) {
    lua_pushstring(L, AIRUI_VERSION);
    return 1;
}
