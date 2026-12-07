/**
 * @file luat_airui_input_sdl.c
 * @summary SDL2 输入驱动实现
 * @responsible SDL2 鼠标/触摸输入处理
 */

#include "luat_conf_bsp.h"

#if defined(LUAT_USE_AIRUI_SDL2)

#include "luat_airui.h"
#include "luat_airui_display_sdl_priv.h"
#include "luat_airui_component.h"
#include "luat_airui_conf.h"
#include "luat_lcd.h"
#include "luat_sdl2.h"
#include "luat_pcsim_host.h"
#include "luat_msgbus.h"
#include "luat_rtos.h"
#include "lvgl9/src/display/lv_display.h"
#include <SDL2/SDL.h>
#include <stdlib.h>
#include <string.h>
#include "lvgl9/src/widgets/label/lv_label.h"
#include "lvgl9/src/widgets/textarea/lv_textarea.h"

#define LUAT_LOG_TAG "airui_input_sdl"
#include "luat_log.h"

/* GBA 模拟器键盘支持 - 获取全局 GBA 上下文 */
#ifdef LUAT_USE_MGBA
#include "luat_mgba.h"
extern luat_mgba_t* luat_mgba_get_global_ctx(void);
#endif

/** SDL 输入驱动私有数据 */
typedef struct {
    int16_t last_x;
    int16_t last_y;
    bool left_button_down;
    bool touch_mouse;
    bool pending_release;
} sdl_input_data_t;

typedef struct {
    SDL_TouchID touch_id;
    SDL_FingerID finger_id;
    lv_point_t point;
    bool pressed;
} sdl_finger_t;

static sdl_finger_t g_fingers[AIRUI_SDL_FINGER_SLOTS];

/** 按键队列大小 */
#define AIRUI_KEYPAD_QUEUE_SIZE 32

/** 按键事件结构体 */
typedef struct {
    uint32_t key; // 按键值
    lv_indev_state_t state; // 按键状态
} airui_keypad_event_t;

static airui_keypad_event_t g_keypad_queue[AIRUI_KEYPAD_QUEUE_SIZE]; // 按键队列
static uint8_t g_keypad_head = 0; // 按键队列头
static uint8_t g_keypad_tail = 0; // 按键队列尾
static bool g_keypad_enabled = false; // 按键是否启用

static luat_rtos_timer_t g_sdl_sleep_pump_timer = NULL; // SDL 休眠泵定时器
static bool g_sdl_sleep_pump_posted = false; // SDL 休眠泵是否已投递

static bool sdl_input_use_upright_preview(void)
{
#if defined(AIRUI_SDL_UPRIGHT_PREVIEW) && AIRUI_SDL_UPRIGHT_PREVIEW
    return true;
#else
    return false;
#endif
}

static void sdl_input_get_preview_size(airui_ctx_t *ctx, uint16_t *preview_w, uint16_t *preview_h)
{
    if (preview_w == NULL || preview_h == NULL) {
        return;
    }

    *preview_w = ctx ? ctx->native_width : 0;
    *preview_h = ctx ? ctx->native_height : 0;

    if (ctx == NULL || ctx->display == NULL || !sdl_input_use_upright_preview()) {
        return;
    }

    *preview_w = (uint16_t)lv_display_get_horizontal_resolution(ctx->display);
    *preview_h = (uint16_t)lv_display_get_vertical_resolution(ctx->display);
}

static void sdl_input_preview_to_native(airui_ctx_t *ctx, int32_t *x, int32_t *y)
{
    if (ctx == NULL || x == NULL || y == NULL || ctx->display == NULL || !sdl_input_use_upright_preview()) {
        return;
    }

    int32_t src_x = *x;
    int32_t src_y = *y;

    switch (lv_display_get_rotation(ctx->display)) {
        case LV_DISPLAY_ROTATION_90:
            *x = src_y;
            *y = ctx->native_height - src_x - 1;
            break;
        case LV_DISPLAY_ROTATION_180:
            *x = ctx->native_width - src_x - 1;
            *y = ctx->native_height - src_y - 1;
            break;
        case LV_DISPLAY_ROTATION_270:
            *x = ctx->native_width - src_y - 1;
            *y = src_x;
            break;
        case LV_DISPLAY_ROTATION_0:
        default:
            break;
    }
}

static void sdl_release_fingers(void)
{
    for (size_t i = 0; i < AIRUI_SDL_FINGER_SLOTS; ++i) {
        g_fingers[i].pressed = false;
    }
}

static void sdl_input_finger(airui_ctx_t *ctx, const SDL_TouchFingerEvent *event)
{
    sdl_finger_t *finger = NULL;
    sdl_finger_t *free_slot = NULL;
    for (size_t i = 0; i < AIRUI_SDL_FINGER_SLOTS; ++i) {
        sdl_finger_t *candidate = &g_fingers[i];
        if (candidate->pressed && candidate->touch_id == event->touchId &&
            candidate->finger_id == event->fingerId) {
            finger = candidate;
            break;
        }
        if (!candidate->pressed && !free_slot) {
            free_slot = candidate;
        }
    }
    if (!finger && event->type == SDL_FINGERDOWN) {
        finger = free_slot;
    }
    if (!finger) {
        return;
    }
    if (event->type == SDL_FINGERUP) {
        finger->pressed = false;
        return;
    }
    if (!(event->x >= 0.0f && event->x <= 1.0f && event->y >= 0.0f && event->y <= 1.0f)) {
        return;
    }

    uint16_t preview_w, preview_h;
    sdl_input_get_preview_size(ctx, &preview_w, &preview_h);
    if (preview_w == 0 || preview_h == 0) {
        return;
    }
    int32_t x = LV_MIN((int32_t)(event->x * preview_w), preview_w - 1);
    int32_t y = LV_MIN((int32_t)(event->y * preview_h), preview_h - 1);
    sdl_input_preview_to_native(ctx, &x, &y);
    finger->point.x = LV_CLAMP(0, x, ctx->native_width - 1);
    finger->point.y = LV_CLAMP(0, y, ctx->native_height - 1);
    finger->touch_id = event->touchId;
    finger->finger_id = event->fingerId;
    finger->pressed = true;
}

/** SDL2 按键映射配置 */
typedef struct {
    SDL_Keycode up;      /**< 上方向键 */
    SDL_Keycode down;    /**< 下方向键 */
    SDL_Keycode left;    /**< 左方向键 */
    SDL_Keycode right;   /**< 右方向键 */
    SDL_Keycode ok;      /**< 确认键 */
    SDL_Keycode back;    /**< 返回键 */
} sdl_keypad_cfg_t;

// 默认按键配置
static sdl_keypad_cfg_t g_keypad_cfg = {
    .up = SDLK_UP,      // 默认使用方向键
    .down = SDLK_DOWN,
    .left = SDLK_LEFT,
    .right = SDLK_RIGHT,
    .ok = SDLK_RETURN,
    .back = SDLK_BACKSPACE
};

// 按键队列推入
static bool airui_keypad_queue_push(uint32_t key, lv_indev_state_t state)
{
    uint8_t next = (uint8_t)((g_keypad_tail + 1) % AIRUI_KEYPAD_QUEUE_SIZE);
    if (next == g_keypad_head) {
        return false;
    }
    g_keypad_queue[g_keypad_tail].key = key;
    g_keypad_queue[g_keypad_tail].state = state;
    g_keypad_tail = next;
    return true;
}

// 按键队列弹出
static bool airui_keypad_queue_pop(lv_indev_data_t *data)
{
    if (data == NULL || g_keypad_head == g_keypad_tail) {
        return false;
    }
    data->key = g_keypad_queue[g_keypad_head].key;
    data->state = g_keypad_queue[g_keypad_head].state;
    g_keypad_head = (uint8_t)((g_keypad_head + 1) % AIRUI_KEYPAD_QUEUE_SIZE);
    return true;
}

// 通知触摸事件
static void airui_sdl_notify_touch_state(airui_ctx_t *ctx, bool button_down, bool down_event, bool up_event, lv_coord_t x, lv_coord_t y)
{
    airui_touch_point_t pt;

    if (ctx == NULL) {
        return;
    }

    if (button_down) {
        pt.state = (down_event || !ctx->touch_pressed) ? AIRUI_TOUCH_STATE_DOWN : AIRUI_TOUCH_STATE_HOLD;
        pt.x = x;
        pt.y = y;
        pt.track_id = 0;
        pt.timestamp = lv_tick_get();
        airui_touch_notify(ctx, &pt, 1);
        return;
    }

    if (up_event || ctx->touch_pressed) {
        pt.state = AIRUI_TOUCH_STATE_UP;
        pt.x = x;
        pt.y = y;
        pt.track_id = 0;
        pt.timestamp = lv_tick_get();
        airui_touch_notify(ctx, &pt, 1);
    }
}

// 将SDL按键映射为LVGL按键
static uint32_t sdl_map_to_lvgl_key(SDL_Keycode key)
{
    // LVGL的KEYPAD模式使用LV_KEY_NEXT和LV_KEY_PREV来移动焦点
    // 方向键需要转换为NEXT/PREV才能正确导航
    // 右和下 -> NEXT (下一个对象)
    // 左和上 -> PREV (上一个对象)
    
    if (key == g_keypad_cfg.right) {
        return LV_KEY_NEXT;  // 右方向键 -> 下一个
    }
    if (key == g_keypad_cfg.down) {
        return LV_KEY_NEXT;  // 下方向键 -> 下一个
    }
    if (key == g_keypad_cfg.left) {
        return LV_KEY_PREV;  // 左方向键 -> 上一个
    }
    if (key == g_keypad_cfg.up) {
        return LV_KEY_PREV;  // 上方向键 -> 上一个
    }
    if (key == g_keypad_cfg.ok || key == SDLK_KP_ENTER) {
        return LV_KEY_ENTER;
    }
    if (key == SDLK_ESCAPE) {
        return LV_KEY_ESC;
    }
    if (key == g_keypad_cfg.back) {
        return LV_KEY_BACKSPACE;
    }
    return 0;
}

static uint32_t sdl_map_to_airui_key(SDL_Keycode key)
{
    switch (key) {
        case SDLK_KP_0: return SDLK_0;
        case SDLK_KP_1: return SDLK_1;
        case SDLK_KP_2: return SDLK_2;
        case SDLK_KP_3: return SDLK_3;
        case SDLK_KP_4: return SDLK_4;
        case SDLK_KP_5: return SDLK_5;
        case SDLK_KP_6: return SDLK_6;
        case SDLK_KP_7: return SDLK_7;
        case SDLK_KP_8: return SDLK_8;
        case SDLK_KP_9: return SDLK_9;
        case SDLK_KP_ENTER: return SDLK_RETURN;
        default: return (uint32_t)key;
    }
}

/**
 * 将字符串转换为SDL_Keycode
 * @param key_name 按键名称（如 "w", "up", "return", "space" 等）
 * @return SDL_Keycode，如果无法识别则返回0
 */
static SDL_Keycode sdl_string_to_keycode(const char *key_name)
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
    if (strcmp(key_name, "shift") == 0) return SDLK_LSHIFT;
    if (strcmp(key_name, "ctrl") == 0) return SDLK_LCTRL;
    if (strcmp(key_name, "alt") == 0) return SDLK_LALT;
    
    return 0;
}

// 绑定SDL2按键
void airui_platform_sdl2_bind_keypad(bool enable)
{
    g_keypad_enabled = enable;
    if (!enable) {
        g_keypad_head = 0;
        g_keypad_tail = 0;
    }
}

/**
 * 配置SDL2按键映射
 * @param cfg 按键配置，如果为NULL则使用默认配置
 */
void airui_platform_sdl2_bind_keypad_cfg(const void *cfg_ptr)
{
    if (cfg_ptr != NULL) {
        // 从Lua绑定层传递的结构体
        typedef struct {
            int up;
            int down;
            int left;
            int right;
            int ok;
            int back;
        } sdl_keypad_cfg_lua_t;
        
        const sdl_keypad_cfg_lua_t *cfg = (const sdl_keypad_cfg_lua_t *)cfg_ptr;
        g_keypad_cfg.up = (SDL_Keycode)cfg->up;
        g_keypad_cfg.down = (SDL_Keycode)cfg->down;
        g_keypad_cfg.left = (SDL_Keycode)cfg->left;
        g_keypad_cfg.right = (SDL_Keycode)cfg->right;
        g_keypad_cfg.ok = (SDL_Keycode)cfg->ok;
        g_keypad_cfg.back = (SDL_Keycode)cfg->back;
        LLOGD("SDL2 keypad config: up=%d down=%d left=%d right=%d ok=%d back=%d",
              g_keypad_cfg.up, g_keypad_cfg.down, g_keypad_cfg.left, 
              g_keypad_cfg.right, g_keypad_cfg.ok, g_keypad_cfg.back);
    } else {
        // 重置为默认配置
        g_keypad_cfg.up = SDLK_UP;
        g_keypad_cfg.down = SDLK_DOWN;
        g_keypad_cfg.left = SDLK_LEFT;
        g_keypad_cfg.right = SDLK_RIGHT;
        g_keypad_cfg.ok = SDLK_RETURN;
        g_keypad_cfg.back = SDLK_BACKSPACE;
    }
    g_keypad_enabled = true;
}

/**
 * 清除当前 SDL 预编辑文本（如果存在）
 */
void airui_system_keyboard_clear_preedit(airui_ctx_t *ctx)
{
    lv_obj_t *keyboard = NULL;

    if (ctx == NULL || ctx->focused_textarea == NULL || ctx->system_keyboard_preedit_len <= 0) {
        if (ctx != NULL && ctx->focused_textarea != NULL) {
            ctx->system_keyboard_preedit_pos = (int32_t)lv_textarea_get_cursor_pos(ctx->focused_textarea);
            ctx->system_keyboard_preedit_active = false;
            keyboard = airui_textarea_get_keyboard(ctx->focused_textarea);
            if (keyboard != NULL) {
                airui_keyboard_set_system_preedit_state(keyboard, false, 0, 0);
            }
        }
        return;
    }

    lv_obj_t *textarea = ctx->focused_textarea;
    lv_textarea_set_cursor_pos(textarea, ctx->system_keyboard_preedit_pos);
    int32_t len = ctx->system_keyboard_preedit_len;
    ctx->system_keyboard_preedit_len = 0;
    ctx->system_keyboard_preedit_active = false;

    for (int32_t i = 0; i < len; ++i) {
        lv_textarea_delete_char_forward(textarea);
    }

    ctx->system_keyboard_preedit_pos = (int32_t)lv_textarea_get_cursor_pos(textarea);
    keyboard = airui_textarea_get_keyboard(textarea);
    if (keyboard != NULL) {
        airui_keyboard_set_system_preedit_state(keyboard, false, 0, 0);
    }
}

/**
 * 插入或更新 SDL 预编辑文本
 */
void airui_system_keyboard_set_preedit(airui_ctx_t *ctx, const char *text)
{
    lv_obj_t *keyboard = NULL;

    if (ctx == NULL || ctx->focused_textarea == NULL) {
        return;
    }

    ctx->system_keyboard_preedit_active = true;
    lv_obj_t *textarea = ctx->focused_textarea;
    // sdl完整返回预编辑文字，所以需要清空重填
    airui_system_keyboard_clear_preedit(ctx);

    if (text == NULL || text[0] == '\0') {
        return;
    }

    ctx->system_keyboard_preedit_pos = (int32_t)lv_textarea_get_cursor_pos(textarea);
    lv_textarea_add_text(textarea, text);
    ctx->system_keyboard_preedit_len = (int32_t)(lv_textarea_get_cursor_pos(textarea) - ctx->system_keyboard_preedit_pos);
    keyboard = airui_textarea_get_keyboard(textarea);
    if (keyboard != NULL) {
        airui_keyboard_set_system_preedit_state(
            keyboard,
            true,
            ctx->system_keyboard_preedit_pos,
            ctx->system_keyboard_preedit_len);
    }
    LLOGD("airui_system_keyboard_set_preedit: system_keyboard_preedit_len=%d", ctx->system_keyboard_preedit_len);
}

/**
 * 处理 SDL 键盘输入事件，将其转化为 LVGL 预编辑、按键或文本事件
 * @param event SDL 事件指针
 * @param ctx airui 上下文
 * @param dispatch_normal_input 是否走完整的正常输入分发路径（队列、系统键盘、mGBA、文本输入），用于区分休眠和正常模式在tp事件分发
 */
static void sdl_process_keyboard_event(const SDL_Event *event, airui_ctx_t *ctx, bool dispatch_normal_input)
{
    if (event == NULL || ctx == NULL) {
        return;
    }

    // LLOGD("sdl_process_keyboard_event: event->type=%d", event->type);

    switch (event->type) {
    case SDL_KEYUP:
    case SDL_KEYDOWN: {
        lv_indev_state_t key_state = (event->type == SDL_KEYDOWN) ? LV_INDEV_STATE_PRESSED : LV_INDEV_STATE_RELEASED;
        uint32_t keypad_key = sdl_map_to_lvgl_key(event->key.keysym.sym);
        uint32_t airui_key = sdl_map_to_airui_key(event->key.keysym.sym);
        
        // 通知 Lua 键盘订阅回调（传递原始 SDL keycode）
        airui_keypad_notify(ctx, airui_key, key_state == LV_INDEV_STATE_PRESSED, lv_tick_get());
        
        if (dispatch_normal_input && g_keypad_enabled && keypad_key != 0) {
            airui_keypad_queue_push(keypad_key, key_state);
        }

#ifdef LUAT_USE_MGBA
        /* GBA 模拟器键盘输入处理 */
        if (dispatch_normal_input) {
            luat_mgba_t* gba_ctx = luat_mgba_get_global_ctx();
            if (gba_ctx) {
                luat_mgba_handle_key_event(gba_ctx, event->key.keysym.scancode, event->type == SDL_KEYDOWN);
            }
        }
#endif

        if (!dispatch_normal_input || event->type != SDL_KEYDOWN) {
            break;
        }

        // 系统键盘映射（给 textarea 文本编辑使用）
        uint32_t lv_key = 0;
        switch (event->key.keysym.sym) {
        case SDLK_BACKSPACE:
            lv_key = LV_KEY_BACKSPACE;
            break;
        case SDLK_RETURN:
        case SDLK_KP_ENTER:
            lv_key = LV_KEY_ENTER;
            break;
        case SDLK_ESCAPE:
            lv_key = LV_KEY_ESC;
            break;
        default:
            break;
        }
        if (lv_key != 0) {
            airui_system_keyboard_post_key(ctx, lv_key, true);
        }
        break;
    }
    case SDL_TEXTEDITING:
        if (dispatch_normal_input) {
            airui_system_keyboard_set_preedit(ctx, event->edit.text);
        }
        break;
    case SDL_TEXTINPUT:
        if (dispatch_normal_input) {
            airui_system_keyboard_clear_preedit(ctx);
            airui_system_keyboard_post_text(ctx, event->text.text);
        }
        break;
    default:
        break;
    }
}

/**
 * 处理 SDL 窗口事件（被动模式）
 * @param ctx airui 上下文
 * @param event SDL 事件指针
 * @param display_data SDL 显示数据
 * @param window SDL 窗口
 */
static void sdl_process_window_event_passive(airui_ctx_t *ctx, const SDL_Event *event,
                                             sdl_display_data_t *display_data, SDL_Window *window)
{
#if !defined(_WIN32)
    if (event == NULL || display_data == NULL || window == NULL || event->type != SDL_WINDOWEVENT) {
        return;
    }

    if (event->window.windowID != SDL_GetWindowID(window)) {
        return;
    }

    if (event->window.event == SDL_WINDOWEVENT_SIZE_CHANGED && !display_data->reuse_lcd) {
        if (display_data->adjusting_window_size) {
            display_data->adjusting_window_size = 0;
            display_data->last_window_w = event->window.data1;
            display_data->last_window_h = event->window.data2;
        } else {
            int request_w = event->window.data1;
            int request_h = event->window.data2;
            uint16_t preview_w = 0;
            uint16_t preview_h = 0;
            sdl_input_get_preview_size(ctx, &preview_w, &preview_h);
            if (preview_w > 0 && preview_h > 0) {
                int adjusted_w = request_w;
                int adjusted_h = request_h;
                int delta_w = abs(request_w - display_data->last_window_w);
                int delta_h = abs(request_h - display_data->last_window_h);

                if (display_data->last_window_w == 0 || display_data->last_window_h == 0 || delta_w >= delta_h) {
                    adjusted_h = (int)(((int64_t)adjusted_w * preview_h + preview_w / 2) / preview_w);
                } else {
                    adjusted_w = (int)(((int64_t)adjusted_h * preview_w + preview_h / 2) / preview_h);
                }

                if (adjusted_w > 0 && adjusted_h > 0 && (adjusted_w != request_w || adjusted_h != request_h)) {
                    display_data->adjusting_window_size = 1;
                    display_data->last_window_w = adjusted_w;
                    display_data->last_window_h = adjusted_h;
                    SDL_SetWindowSize(window, adjusted_w, adjusted_h);
                }
            }
        }
    }
#else
    (void)ctx;
    (void)event;
    (void)display_data;
    (void)window;
#endif
}

/**
 * 处理 SDL 事件（被动模式）
 * @param L Lua 状态
 * @param ptr 上下文指针
 * @return 处理结果
 */
static int sdl_input_pump_events_passive_msg_handler(lua_State *L, void *ptr)
{
    (void)L;
    airui_ctx_t *ctx = (airui_ctx_t *)ptr;
    sdl_display_data_t *display_data = ctx ? (sdl_display_data_t *)ctx->platform_data : NULL;
    SDL_Window *window = NULL;
    SDL_Event event;

    g_sdl_sleep_pump_posted = false;

    if (ctx == NULL || display_data == NULL) {
        return 0;
    }

    window = display_data->window;
    if (window == NULL && display_data->reuse_lcd) {
        luat_sdl2_pump_events();
        return 0;
    }

    luat_pcsim_host_poll();
    while (SDL_PollEvent(&event)) {
        if (event.type == SDL_QUIT) {
            LLOGI("SDL_QUIT received during sleep, shutting down");
            SDL_StopTextInput();
            airui_deinit(ctx);
            exit(0);
        }

        if (event.type == SDL_WINDOWEVENT) {
            sdl_process_window_event_passive(ctx, &event, display_data, window);
        } else if (event.type == SDL_KEYDOWN || event.type == SDL_KEYUP || event.type == SDL_TEXTINPUT || event.type == SDL_TEXTEDITING) {
            sdl_process_keyboard_event(&event, ctx, false);
        }
    }

    return 0;
}

/**
 * 处理 SDL 事件（被动模式）
 * @param param 上下文指针
 */
static void sdl_input_pump_events_passive(LUAT_RT_CB_PARAM)
{
    airui_ctx_t *ctx = (airui_ctx_t *)param;

    if (ctx == NULL || g_sdl_sleep_pump_posted) {
        return;
    }

    rtos_msg_t msg = {
        .handler = sdl_input_pump_events_passive_msg_handler,
        .ptr = ctx,
        .arg1 = 0,
        .arg2 = 0
    };

    if (luat_msgbus_put(&msg, 0) == 0) {
        g_sdl_sleep_pump_posted = true;
    }
}

/**
 * SDL2 输入驱动读取指针数据
 * @param ctx 上下文指针
 * @param data 输入数据（输出）
 * @return true 有数据，false 无数据
 */
static bool sdl_input_read_pointer(airui_ctx_t *ctx, lv_indev_t *indev, lv_indev_data_t *data)
{
    if (ctx == NULL || ctx->platform_data == NULL || data == NULL) {
        return false;
    }

    const airui_indev_udata_t *ud = lv_indev_get_user_data(indev);
    if (ud && ud->slot > 0 && ud->slot <= AIRUI_SDL_FINGER_SLOTS) {
        const sdl_finger_t *finger = &g_fingers[ud->slot - 1];
        data->point = finger->point;
        data->state = finger->pressed ? LV_INDEV_STATE_PRESSED : LV_INDEV_STATE_RELEASED;
        return finger->pressed;
    }
    
    /* platform_data 是显示驱动的 sdl_display_data_t，定义在 luat_airui_display_sdl_priv.h。 */
    sdl_display_data_t *display_data = (sdl_display_data_t *)ctx->platform_data;
    SDL_Window *window = display_data->window;
    if (window == NULL && display_data->reuse_lcd) {
        window = (SDL_Window *)luat_sdl2_get_window();
    }
    
    // 输入数据存储在静态变量中（因为 platform_data 已被显示驱动使用）
    static sdl_input_data_t input_data = {0};
    
    // 处理 SDL 事件
    SDL_Event event;
    bool has_event = false;
    bool mouse_down_event = false;
    bool mouse_up_event = false;
    int32_t sdl_x = 0, sdl_y = 0;
    
    if (input_data.pending_release) {
        input_data.left_button_down = false;
        input_data.pending_release = false;
        mouse_up_event = true;
        has_event = true;
        data->point.x = input_data.last_x;
        data->point.y = input_data.last_y;
        data->state = LV_INDEV_STATE_RELEASED;
        airui_sdl_notify_touch_state(ctx, false, false, true, data->point.x, data->point.y);
        return true;
    }

    luat_pcsim_host_poll();
    while (SDL_PollEvent(&event)) {
        if (event.type == SDL_FINGERDOWN || event.type == SDL_FINGERMOTION || event.type == SDL_FINGERUP) {
            if (window == NULL || event.tfinger.windowID == 0 ||
                event.tfinger.windowID == SDL_GetWindowID(window)) {
                sdl_input_finger(ctx, &event.tfinger);
            }
        } else if (event.type == SDL_WINDOWEVENT && event.window.event == SDL_WINDOWEVENT_FOCUS_LOST &&
                   window && event.window.windowID == SDL_GetWindowID(window)) {
            sdl_release_fingers();
        } else if (event.type == SDL_MOUSEMOTION) {
            sdl_x = event.motion.x;
            sdl_y = event.motion.y;
            has_event = true;
        } else if (event.type == SDL_MOUSEBUTTONDOWN) {
            if (event.button.button == SDL_BUTTON_LEFT) {
                input_data.left_button_down = true;
                input_data.touch_mouse = event.button.which == SDL_TOUCH_MOUSEID;
                mouse_down_event = true;
                sdl_x = event.button.x;
                sdl_y = event.button.y;
                has_event = true;
            }
        } else if (event.type == SDL_MOUSEBUTTONUP) {
            if (event.button.button == SDL_BUTTON_LEFT) {
                input_data.left_button_down = false;
                mouse_up_event = true;
                sdl_x = event.button.x;
                sdl_y = event.button.y;
                has_event = true;
            }
        } else if (event.type == SDL_QUIT) {
            /* 不要在 PollEvent 里面 SDL_Quit。Windows 会在拆 IME 时访问已释放的键盘状态。 */
            LLOGI("SDL_QUIT received, shutting down");
            SDL_StopTextInput();
            airui_deinit(ctx);
            exit(0);
        } else if (event.type == SDL_KEYDOWN || event.type == SDL_KEYUP || event.type == SDL_TEXTINPUT || event.type == SDL_TEXTEDITING) {
            sdl_process_keyboard_event(&event, ctx, true);
        }
#if !defined(_WIN32)
        else if (event.type == SDL_WINDOWEVENT && event.window.event == SDL_WINDOWEVENT_SIZE_CHANGED && window != NULL &&
                   event.window.windowID == SDL_GetWindowID(window)) {
            if (display_data->adjusting_window_size) {
                display_data->adjusting_window_size = 0;
                display_data->last_window_w = event.window.data1;
                display_data->last_window_h = event.window.data2;
            } else if (!display_data->reuse_lcd) {
                int request_w = event.window.data1;
                int request_h = event.window.data2;
                uint16_t preview_w = 0;
                uint16_t preview_h = 0;
                sdl_input_get_preview_size(ctx, &preview_w, &preview_h);
                if (preview_w > 0 && preview_h > 0) {
                    int adjusted_w = request_w;
                    int adjusted_h = request_h;
                    int delta_w = abs(request_w - display_data->last_window_w);
                    int delta_h = abs(request_h - display_data->last_window_h);

                    if (display_data->last_window_w == 0 || display_data->last_window_h == 0 || delta_w >= delta_h) {
                        adjusted_h = (int)(((int64_t)adjusted_w * preview_h + preview_w / 2) / preview_w);
                    } else {
                        adjusted_w = (int)(((int64_t)adjusted_h * preview_w + preview_h / 2) / preview_h);
                    }

                    if (adjusted_w > 0 && adjusted_h > 0 && (adjusted_w != request_w || adjusted_h != request_h)) {
                        display_data->adjusting_window_size = 1;
                        display_data->last_window_w = adjusted_w;
                        display_data->last_window_h = adjusted_h;
                        SDL_SetWindowSize(window, adjusted_w, adjusted_h);
                    }
                }
            }
        }
#endif
    }
    
    if (has_event) {
        // 获取 SDL 窗口的实际大小（逻辑大小，考虑高 DPI 缩放）
        int window_w = 0, window_h = 0;
        if (window != NULL) {
            SDL_GetWindowSize(window, &window_w, &window_h);
        }
        
        // 如果无法获取窗口大小，使用显示驱动的存储值
        if (window_w == 0 || window_h == 0) {
            window_w = display_data->width;
            window_h = display_data->height;
        }
        
        // 将 SDL 坐标先转换为面板原生坐标，再交给 LVGL 按 display rotation 处理
        int32_t lvgl_x, lvgl_y;
        
        uint16_t preview_w = 0;
        uint16_t preview_h = 0;
        sdl_input_get_preview_size(ctx, &preview_w, &preview_h);

        if (window_w > 0 && window_h > 0 && preview_w > 0 && preview_h > 0) {
            lvgl_x = (int32_t)((int64_t)sdl_x * preview_w / window_w);
            lvgl_y = (int32_t)((int64_t)sdl_y * preview_h / window_h);

            if (lvgl_x < 0) lvgl_x = 0;
            if (lvgl_x >= preview_w) lvgl_x = preview_w - 1;
            if (lvgl_y < 0) lvgl_y = 0;
            if (lvgl_y >= preview_h) lvgl_y = preview_h - 1;

            sdl_input_preview_to_native(ctx, &lvgl_x, &lvgl_y);

            if (lvgl_x < 0) lvgl_x = 0;
            if (lvgl_x >= ctx->native_width) lvgl_x = ctx->native_width - 1;
            if (lvgl_y < 0) lvgl_y = 0;
            if (lvgl_y >= ctx->native_height) lvgl_y = ctx->native_height - 1;
        } else {
            // 如果无法转换，直接使用 SDL 坐标（兼容性处理）
            lvgl_x = sdl_x;
            lvgl_y = sdl_y;
        }
        
        input_data.last_x = (int16_t)lvgl_x;
        input_data.last_y = (int16_t)lvgl_y;
    }

    if (mouse_down_event && mouse_up_event) {
        input_data.left_button_down = true;
        input_data.pending_release = true;
        mouse_up_event = false;
    }

    data->point.x = input_data.last_x;
    data->point.y = input_data.last_y;
    /* Keep the Lua mouse-touch notification, but SDL's synthetic mouse must
     * not duplicate the finger press already delivered by the touch slots. */
    data->state = input_data.left_button_down && !input_data.touch_mouse ?
                  LV_INDEV_STATE_PRESSED : LV_INDEV_STATE_RELEASED;
    airui_sdl_notify_touch_state(ctx, input_data.left_button_down, mouse_down_event, mouse_up_event,
                                 data->point.x, data->point.y);
    
    return has_event;
}

/**
 * SDL2 输入驱动读取键盘数据
 * @param ctx 上下文指针
 * @param data 输入数据（输出）
 * @return true 有数据，false 无数据
 */
static bool sdl_input_read_keypad(airui_ctx_t *ctx, lv_indev_data_t *data)
{
    (void)ctx;
    if (!g_keypad_enabled) {
        return false;
    }
    return airui_keypad_queue_pop(data);
}

/**
 * SDL2 输入驱动校准
 * @param ctx 上下文指针
 * @param x X 坐标（输出）
 * @param y Y 坐标（输出）
 */
static void sdl_input_calibration(airui_ctx_t *ctx, int16_t *x, int16_t *y)
{
    // SDL 不需要校准
    (void)ctx;
    (void)x;
    (void)y;
}

/**
 * 休眠输入设备
 * @param ctx airui 上下文
 * @param mode 休眠模式
 * @return 处理结果
 */
static int sdl_input_suspend(airui_ctx_t *ctx, airui_sleep_mode_t mode)
{
    (void)ctx;
    sdl_release_fingers();

    if (mode != AIRUI_SLEEP_MODE_DEEP) {
        return AIRUI_OK;
    }

    g_keypad_head = 0;
    g_keypad_tail = 0;
    g_sdl_sleep_pump_posted = false;

    if (g_sdl_sleep_pump_timer == NULL) {
        if (luat_rtos_timer_create(&g_sdl_sleep_pump_timer) != 0) {
            LLOGW("failed to create SDL sleep pump timer");
            return AIRUI_ERR_PLATFORM_ERROR;
        }
    }

    if (luat_rtos_timer_start(g_sdl_sleep_pump_timer, 30, 1, sdl_input_pump_events_passive, ctx) != 0) {
        LLOGW("failed to start SDL sleep pump timer");
        luat_rtos_timer_delete(g_sdl_sleep_pump_timer);
        g_sdl_sleep_pump_timer = NULL;
        return AIRUI_ERR_PLATFORM_ERROR;
    }

    return AIRUI_OK;
}

static int sdl_input_resume(airui_ctx_t *ctx, airui_sleep_mode_t mode)
{
    (void)ctx;

    if (mode != AIRUI_SLEEP_MODE_DEEP) {
        return AIRUI_OK;
    }

    g_keypad_head = 0;
    g_keypad_tail = 0;
    g_sdl_sleep_pump_posted = false;

    if (g_sdl_sleep_pump_timer != NULL) {
        luat_rtos_timer_stop(g_sdl_sleep_pump_timer);
        luat_rtos_timer_delete(g_sdl_sleep_pump_timer);
        g_sdl_sleep_pump_timer = NULL;
    }

    return AIRUI_OK;
}

/**
 * SDL2 平台同步文本输入矩形给 SDL
 */
void airui_platform_sdl2_set_text_input_rect(airui_ctx_t *ctx, lv_obj_t *target) 
{
    // 基础参数和平台数据校验
    if (ctx == NULL || target == NULL || ctx->platform_data == NULL) {
        return;
    }

    sdl_display_data_t *display_data = (sdl_display_data_t *)ctx->platform_data;
    if (display_data == NULL) {
        return;
    }

    SDL_Window *window = display_data->window;
    if (window == NULL && display_data->reuse_lcd) {
        window = (SDL_Window *)luat_sdl2_get_window();
    }
    if (window == NULL) {
        return;
    }

    // 获取 LVGL 对象的屏幕坐标区域
    lv_area_t coords;
    lv_obj_get_coords(target, &coords);

    // 初始将 lvgl 区域转换为 SDL_Rect
    lv_area_t phy_coords = coords;
    if (ctx->display != NULL && !sdl_input_use_upright_preview()) {
        lv_display_rotate_area(ctx->display, &phy_coords);
    }

    SDL_Rect rect = {
        .x = phy_coords.x1,
        .y = phy_coords.y1,
        .w = lv_area_get_width(&phy_coords),
        .h = lv_area_get_height(&phy_coords)
    };

    // 获取窗口实际像素尺寸（窗口可缩放情况下）
    int window_w = display_data->width;
    int window_h = display_data->height;
    if (window != NULL) {
        SDL_GetWindowSize(window, &window_w, &window_h);
    }

    // 如果是文本区域，进一步精确到光标位置
    lv_point_t letter_pos = {0};
    lv_obj_t *label = lv_textarea_get_label(target);
    if (label != NULL) {
        // 获取当前光标在 label 内的字符 id
        uint32_t cp = lv_textarea_get_cursor_pos(target);
        // 获取 label 区域坐标
        lv_area_t label_coords;
        lv_obj_get_coords(label, &label_coords);
        // 查询某字符左上角相对 label 的偏移
        lv_label_get_letter_pos(label, cp, &letter_pos);
        lv_area_t caret_area;
        lv_area_set(&caret_area,
                    label_coords.x1 + letter_pos.x,
                    label_coords.y1 + letter_pos.y,
                    label_coords.x1 + letter_pos.x,
                    label_coords.y1 + letter_pos.y);
        if (ctx->display != NULL && !sdl_input_use_upright_preview()) {
            lv_display_rotate_area(ctx->display, &caret_area);
        }
        // 用 label 区域原点 + 字符偏移指定输入法聚焦位
        rect.x = caret_area.x1;
        rect.y = caret_area.y1;
        // 推荐一个典型大小，防止输入法候选窗太大（可微调）
        rect.w = 24;
        rect.h = 24;
    }

    // 按实际窗口尺寸缩放预览坐标
    uint16_t preview_w = 0;
    uint16_t preview_h = 0;
    sdl_input_get_preview_size(ctx, &preview_w, &preview_h);
    if (window_w > 0 && window_h > 0 && preview_w > 0 && preview_h > 0) {
        rect.x = (int32_t)((int64_t)rect.x * window_w / preview_w);
        rect.y = (int32_t)((int64_t)rect.y * window_h / preview_h);
        rect.w = (int32_t)((int64_t)rect.w * window_w / preview_w);
        rect.h = (int32_t)((int64_t)rect.h * window_h / preview_h);
    }

    // 防止宽/高为 0，输入法无法显示（设为最小 1）
    if (rect.w <= 0) {
        rect.w = 1;
    }
    if (rect.h <= 0) {
        rect.h = 1;
    }

    // 日志打印最终输入法矩形，并通知 SDL
    // LLOGD("airui_platform_sdl2_set_text_input_rect: rect=%d,%d,%d,%d", rect.x, rect.y, rect.w, rect.h);
    SDL_SetTextInputRect(&rect);
}

/** SDL2 输入驱动操作接口 */
static const airui_input_ops_t sdl_input_ops = {
    .read_pointer = sdl_input_read_pointer,
    .read_keypad = sdl_input_read_keypad,
    .calibration = sdl_input_calibration,
    .suspend = sdl_input_suspend,
    .resume = sdl_input_resume
};

/** 获取 SDL2 输入驱动操作接口 */
const airui_input_ops_t *airui_platform_sdl2_get_input_ops(void)
{
    return &sdl_input_ops;
}

/**
 * 初始化 SDL 输入驱动私有数据
 * @param ctx 上下文指针
 * @return 0 成功，<0 失败
 */
int airui_platform_sdl2_input_init(airui_ctx_t *ctx)
{
    if (ctx == NULL) {
        return AIRUI_ERR_INVALID_PARAM;
    }
    
    memset(g_fingers, 0, sizeof(g_fingers));

    sdl_input_data_t *input_data = malloc(sizeof(sdl_input_data_t));
    if (input_data == NULL) {
        return AIRUI_ERR_NO_MEM;
    }
    
    memset(input_data, 0, sizeof(sdl_input_data_t));
    
    // 注意：这里假设 platform_data 已经被显示驱动使用
    // 实际应该使用独立的字段，阶段一先简化处理
    // TODO: 在 ctx 中添加 input_data 字段
    
    return AIRUI_OK;
}

#endif /* LUAT_USE_AIRUI_SDL2 */

