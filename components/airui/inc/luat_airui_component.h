/**
 * @file luat_airui_component.h
 * @summary AIRUI 组件基类接口
 * @responsible 组件元数据、事件绑定、配置表解析
 */

#ifndef AIRUI_COMPONENT_H
#define AIRUI_COMPONENT_H

#ifdef __cplusplus
extern "C" {
#endif

#include "luat_airui.h"
#include "luat_airui_input_session.h"
#include "luat_airui_input_coordinator.h"

typedef struct airui_component_ref airui_component_ref_t;

/*********************
 *      DEFINES
 *********************/

/** 组件元类型 */
#define AIRUI_BUTTON_MT "airui.button"
#define AIRUI_LABEL_MT "airui.label"
#define AIRUI_IMAGE_MT "airui.image"
#define AIRUI_MAP_MT "airui.map"
#define AIRUI_WIN_MT "airui.win"
#define AIRUI_DROPDOWN_MT "airui.dropdown"
#define AIRUI_SWITCH_MT "airui.switch"
#define AIRUI_MSGBOX_MT "airui.msgbox"
#define AIRUI_CONTAINER_MT "airui.container"
#define AIRUI_BAR_MT "airui.bar"
#define AIRUI_TABLE_MT "airui.table"
#define AIRUI_TABVIEW_MT "airui.tabview"
#define AIRUI_TEXTAREA_MT "airui.textarea"
#define AIRUI_KEYBOARD_MT "airui.keyboard"
#define AIRUI_LOTTIE_MT "airui.lottie"
#define AIRUI_SLIDER_MT "airui.slider"
#define AIRUI_ANIMIMG_MT "airui.animimg"
#define AIRUI_VIDEO_MT "airui.video"
#define AIRUI_CHART_MT "airui.chart"
#define AIRUI_QRCODE_MT "airui.qrcode"
#define AIRUI_SPINNER_MT "airui.spinner"
#define AIRUI_SHAPE_MT "airui.shape"
#define AIRUI_CPU3D_MT "airui.cpu3d"
#define AIRUI_CHECKBOX_MT "airui.checkbox"
#define AIRUI_NES_MT "airui.nes"
#define AIRUI_GBC_MT "airui.gbc"
#define AIRUI_CAMERA_MT "airui.camera"

/** 组件类型 */
typedef enum {
    AIRUI_COMPONENT_BUTTON = 1,
    AIRUI_COMPONENT_LABEL,
    AIRUI_COMPONENT_IMAGE,
    AIRUI_COMPONENT_WIN,
    AIRUI_COMPONENT_DROPDOWN,
    AIRUI_COMPONENT_SWITCH,
    AIRUI_COMPONENT_MSGBOX,
    AIRUI_COMPONENT_CONTAINER,
    AIRUI_COMPONENT_BAR,
    AIRUI_COMPONENT_TABLE,
    AIRUI_COMPONENT_TABVIEW,
    AIRUI_COMPONENT_TEXTAREA,
    AIRUI_COMPONENT_KEYBOARD,
    AIRUI_COMPONENT_LOTTIE,
    AIRUI_COMPONENT_ANIMIMG,
    AIRUI_COMPONENT_VIDEO,
    AIRUI_COMPONENT_CHART,
    AIRUI_COMPONENT_QRCODE,
    AIRUI_COMPONENT_SPINNER,
    AIRUI_COMPONENT_SHAPE,
    AIRUI_COMPONENT_CHECKBOX,
    AIRUI_COMPONENT_NES,
    AIRUI_COMPONENT_GBC,
    AIRUI_COMPONENT_CAMERA,
    AIRUI_COMPONENT_SLIDER,
    AIRUI_COMPONENT_MAP,
    AIRUI_COMPONENT_CPU3D
} airui_component_type_t;

/** Video 格式 */
#define AIRUI_VIDEO_STATUS_EOF 1

typedef enum {
    AIRUI_VIDEO_FORMAT_AUTO = 0,
    AIRUI_VIDEO_FORMAT_MJPG,
    AIRUI_VIDEO_FORMAT_AVI_MJPG,
    AIRUI_VIDEO_FORMAT_MP4_H264,
    AIRUI_VIDEO_FORMAT_HZV,
} airui_video_format_t;

/** Video 后端 */
typedef enum {
    AIRUI_VIDEO_BACKEND_AUTO = 0,
    AIRUI_VIDEO_BACKEND_VIDEOPLAYER,
    AIRUI_VIDEO_BACKEND_FFMPEG,
    AIRUI_VIDEO_BACKEND_PLATFORM,
    AIRUI_VIDEO_BACKEND_MPLAYER,
} airui_video_backend_t;

/** Video 解码模式 */
typedef enum {
    AIRUI_VIDEO_DECODE_SW = 0,
    AIRUI_VIDEO_DECODE_HW = 1,
} airui_video_decode_mode_t;

/** Video 实际呈现统计 */
typedef struct {
    uint64_t total_frames;
    float fps;
    uint64_t audio_pts_ms;
    uint64_t video_pts_ms;
    int32_t av_delta_ms;
    uint32_t dropped_frames;
    uint32_t audio_underruns;
    uint8_t clock_mode;
    airui_video_decode_mode_t decode_mode;
    bool playing;
} airui_video_stats_t;

/** TabView 对齐常量 */
typedef enum {
    AIRUI_TABVIEW_PAD_ALL = 0,
    AIRUI_TABVIEW_PAD_HOR,
    AIRUI_TABVIEW_PAD_VER,
    AIRUI_TABVIEW_PAD_TOP,
    AIRUI_TABVIEW_PAD_BOTTOM,
    AIRUI_TABVIEW_PAD_LEFT,
    AIRUI_TABVIEW_PAD_RIGHT,
    AIRUI_TABVIEW_PAD_MAX
} airui_tabview_pad_method_t;

/** Table 自动跳转 / 跑马灯滚动控制动作 */
typedef enum {
    AIRUI_TABLE_SCROLL_ACTION_START = 0,
    AIRUI_TABLE_SCROLL_ACTION_PAUSE,
    AIRUI_TABLE_SCROLL_ACTION_RESUME,
    AIRUI_TABLE_SCROLL_ACTION_STOP,
} airui_table_scroll_action_t;

/** 事件类型 */
typedef enum {
    AIRUI_EVENT_CLICKED = 0,
    AIRUI_EVENT_PRESSED,
    AIRUI_EVENT_RELEASED,
    AIRUI_EVENT_VALUE_CHANGED,
    AIRUI_EVENT_ACTION,
    AIRUI_EVENT_READY,
    AIRUI_EVENT_CLOSE,
    AIRUI_EVENT_COMPLETE,
    AIRUI_EVENT_LONG_PRESSED,
    AIRUI_EVENT_MAX
} airui_event_type_t;

/**********************
 *      TYPEDEFS
 *********************/

/**
 * 组件元数据
 */
struct airui_component_meta {
    lv_obj_t *obj;                      /**< LVGL 对象指针 */
    airui_ctx_t *ctx;                /**< 上下文引用 */
    airui_component_ref_t *ref;      /**< 共享 Lua 引用 */
    
    // 回调引用（Lua registry）
    int callback_refs[AIRUI_CALLBACK_MAX];  /**< 事件回调引用数组 */

    // 简单点击/长按在抬起时统一判定的内部状态是否已安装
    bool release_select_dispatch_installed;
    
    // 组件类型
    uint8_t component_type;
    
    // 私有数据
    void *user_data;
    void (*user_data_free)(void *user_data);
};

/**
 * 组件私有数据释放回调
 */
typedef void (*airui_component_user_data_free_cb_t)(void *user_data);

/**
 * 通用文本字体状态
 */
typedef struct {
    uint16_t hzfont_size;
    bool prefer_hzfont;
    bool use_hzfont;
} airui_text_font_state_t;

/**
 * Bar 私有数据，用于管理进度文字 label
 */
typedef struct {
    lv_obj_t *progress_label;
    bool show_progress_text;
    bool progress_text_color_set;
    lv_color_t progress_text_color;
    uint16_t progress_text_font_size;
    char progress_text_format[32];
} airui_bar_data_t;

/**
 * Msgbox 私有数据
 */
typedef struct {
    lv_timer_t *timeout_timer;
} airui_msgbox_data_t;

/**
 * 文本垂直对齐。LVGL 的 text_align 只有水平方向。
 */
typedef enum {
    AIRUI_TEXT_VALIGN_TOP = 0,
    AIRUI_TEXT_VALIGN_MIDDLE,
    AIRUI_TEXT_VALIGN_BOTTOM,
} airui_text_valign_t;

/**
 * Label 私有数据
 */
typedef struct {
    airui_text_font_state_t font;
    airui_text_valign_t valign;
    int32_t pad_top_base;
    bool valign_busy;
} airui_label_data_t;

/**
 * Button 私有数据
 */
typedef struct {
    lv_obj_t *text_label;
    airui_text_font_state_t font;
} airui_button_data_t;

/**
 * Textarea 私有数据
 */
typedef struct {
    lv_obj_t *keyboard;
    airui_text_font_state_t font;
    airui_text_valign_t valign;
    int32_t pad_top_base;
    bool valign_busy;
} airui_textarea_data_t;

/* airui_input_composing_type_t and airui_input_session_t
   are now defined in luat_airui_input_session.h */

/**
 * Keyboard 私有数据
 */
typedef struct airui_keyboard_data {
    lv_obj_t *target;
    lv_obj_t *ime;   /**< LVGL 词库对象，可能为 lv_ime_pinyin */
    bool auto_hide; /**< Keyboard 是否自动跟随 textarea 焦点显示/隐藏 */
    bool auto_hide_indev_hooked; /**< 是否已注册全局指针按下兜底回调 */
    uint16_t font_size; /**< Keyboard hzfont 字号 */
    bool preview_enabled; /**< 是否启用输入预览框 */
    int32_t preview_height; /**< 预览框固定高度（像素） */
    lv_color_t bg_color; /**< 背景颜色 */
    void *preview_runtime; /**< 预览框运行态数据（内部使用） */
    airui_input_session_t session;
    airui_input_coordinator_t coord; /**< 输入协调器 */
} airui_keyboard_data_t;

/**********************
 * GLOBAL PROTOTYPES
 **********************/

/**
 * 分配组件元数据
 * @param ctx 上下文指针
 * @param obj LVGL 对象指针
 * @param component_type 组件类型
 * @return 元数据指针，失败返回 NULL
 */
airui_component_meta_t *airui_component_meta_alloc(
    airui_ctx_t *ctx,
    lv_obj_t *obj,
    airui_component_type_t component_type);

int airui_component_get_pos(lv_obj_t *obj, int32_t *x, int32_t *y);
int airui_component_set_pos(lv_obj_t *obj, int32_t x, int32_t y);
int airui_component_move(lv_obj_t *obj, int32_t dx, int32_t dy);

/**
 * 释放组件元数据
 * @param meta 元数据指针
 * @pre-condition meta 必须非空
 * @post-condition 元数据及关联资源已释放
 */
void airui_component_meta_free(airui_component_meta_t *meta);

/**
 * 设置组件私有数据及释放器
 */
void airui_component_meta_set_user_data(
    airui_component_meta_t *meta,
    void *user_data,
    airui_component_user_data_free_cb_t user_data_free);

/**
 * 捕获配置表中的回调函数
 * @param L Lua 状态
 * @param idx 配置表在栈中的索引
 * @param key 回调函数键名（如 "on_click"）
 * @return Lua registry 引用，未找到返回 LUA_NOREF
 */
int airui_component_capture_callback(void *L, int idx, const char *key);

/**
 * 调用 Lua 回调函数
 * @param meta 组件元数据
 * @param event_type 事件类型
 * @param L Lua 状态
 * @pre-condition meta 必须非空
 */
void airui_component_call_callback(
    airui_component_meta_t *meta,
    airui_event_type_t event_type,
    void *L);

/**
 * 调用 Msgbox Action 回调（额外传递按钮文本）
 */
void airui_component_call_action_callback(
    airui_component_meta_t *meta,
    const char *action_text);

/**
 * 绑定组件事件
 * @param meta 组件元数据
 * @param event_type 事件类型
 * @param callback_ref Lua 回调引用
 * @return 0 成功，<0 失败
 */
int airui_component_bind_event(
    airui_component_meta_t *meta,
    airui_event_type_t event_type,
    int callback_ref);

/**
 * 仅更新回调引用，不绑定 LVGL 原生事件。
 * 供需要自定义点击/长按判定时使用。
 */
int airui_component_set_callback_ref(
    airui_component_meta_t *meta,
    airui_event_type_t event_type,
    int callback_ref);

/**
 * 为简单可点击对象安装“按下计时、抬起判定短按/长按”的内部分发。
 */
int airui_component_enable_release_select_dispatch(airui_component_meta_t *meta);

/**
 * 释放组件所有回调引用
 * @param meta 组件元数据
 * @param L Lua 状态
 */
void airui_component_release_callbacks(airui_component_meta_t *meta, void *L);

/**
 * 从配置表读取整数字段
 * @param L Lua 状态
 * @param idx 配置表索引
 * @param key 字段名
 * @param default_value 默认值
 * @return 整数值
 */
int airui_marshal_integer(void *L, int idx, const char *key, int default_value);

/**
 * 从配置表读取整数字段，并向下取整
 * @param L Lua 状态
 * @param idx 配置表索引
 * @param key 字段名
 * @param default_value 默认值
 * @return 整数值
 */
int airui_marshal_floor_integer(void *L, int idx, const char *key, int default_value);
/**
 * 获取表字段的长度（仅支持数组）
 */
int airui_marshal_table_length(void *L, int idx, const char *key);

/**
 * 在表字段中获取指定位置的字符串
 */
const char *airui_marshal_table_string_at(void *L, int idx, const char *key, int position);


/**
 * 从配置表读取布尔字段
 * @param L Lua 状态
 * @param idx 配置表索引
 * @param key 字段名
 * @param default_value 默认值
 * @return 布尔值
 */
bool airui_marshal_bool(void *L, int idx, const char *key, bool default_value);

/**
 * 从配置表读取字符串字段
 * @param L Lua 状态
 * @param idx 配置表索引
 * @param key 字段名
 * @param default_value 默认值
 * @return 字符串指针（内部字符串，不需要释放），未找到返回 default_value
 */
const char *airui_marshal_string(void *L, int idx, const char *key, const char *default_value);

/**
 * 从配置表读取颜色字段（仅支持整型 Hex）
 * @param L Lua 状态
 * @param idx 配置表索引
 * @param key 字段名
 * @param out 颜色输出
 * @return true 成功解析，false 未指定或类型错误
 */
bool airui_marshal_color(void *L, int idx, const char *key, lv_color_t *out);

/**
 * 从配置表按需读取整数字段
 * @param L Lua 状态
 * @param idx 配置表索引
 * @param key 字段名
 * @param out 整数输出
 * @return true 成功读取，false 未指定或类型错误
 */
bool airui_marshal_integer_opt(void *L, int idx, const char *key, int *out);

/**
 * 从配置表读取渐变方向
 * @param L Lua 状态
 * @param idx 配置表索引
 * @param key 字段名
 * @param out 方向输出，接受 "none"/"ver"/"hor" 或 0/1/2
 * @return true 成功读取，false 未指定或取值无效
 */
bool airui_marshal_grad_dir(void *L, int idx, const char *key, lv_grad_dir_t *out);

/**
 * 规范化透明度到 LVGL 可用范围
 * @param opacity 输入透明度
 * @return 归一化后的透明度
 */
lv_opa_t airui_marshal_opacity(int opacity);

/**
 * 从配置表读取父对象
 * @param L Lua 状态
 * @param idx 配置表索引
 * @return LVGL 父对象指针，未指定返回 NULL
 */
lv_obj_t *airui_marshal_parent(void *L, int idx);

/**
 * 从配置表读取点坐标（用于 pivot 等）
 * @param L Lua 状态
 * @param idx 配置表索引
 * @param key 字段名
 * @param out 输出点坐标
 * @return true 成功读取，false 未找到或格式错误
 */
bool airui_marshal_point(void *L, int idx, const char *key, lv_point_t *out);

/**
 * 从 LVGL 对象获取元数据
 * @param obj LVGL 对象指针
 * @return 元数据指针，未找到返回 NULL
 */
airui_component_meta_t *airui_component_meta_get(lv_obj_t *obj);

/**
 * 通用文本字体辅助
 */
void airui_text_font_state_init(airui_text_font_state_t *state, uint16_t font_size);
void airui_text_font_read_config(airui_text_font_state_t *state, void *L, int idx);
void airui_text_font_apply_to_obj(lv_obj_t *text_obj, airui_text_font_state_t *state);
void airui_text_font_attach(lv_obj_t *text_obj, airui_text_font_state_t *state);
int airui_text_font_apply_hzfont(lv_obj_t *obj, int font_size, lv_style_selector_t selector);

/**
 * Button 组件：从配置表创建
 */
lv_obj_t *airui_button_create_from_config(void *L, int idx);
int airui_button_set_text(lv_obj_t *btn, const char *text); //设置按钮文本
const char *airui_button_get_text(lv_obj_t *btn); //获取按钮文本
int airui_button_set_disabled(lv_obj_t *btn, bool disabled); //设置按钮失活状态
int airui_button_set_on_click(lv_obj_t *btn, int callback_ref); //设置点击回调
int airui_button_set_on_pressed(lv_obj_t *btn, int callback_ref); //设置按下回调
int airui_button_set_on_released(lv_obj_t *btn, int callback_ref); //设置抬起回调
int airui_button_set_on_long_press(lv_obj_t *btn, int callback_ref); //设置长按回调
int airui_button_set_style(lv_obj_t *btn, void *L, int idx); //按样式表设置按钮样式
int airui_button_set_stype(lv_obj_t *btn, void *L, int idx); //按样式表设置按钮样式

/**
 * Label 组件：从配置表创建
 */
lv_obj_t *airui_label_create_from_config(void *L, int idx);
int airui_label_set_text(lv_obj_t *label, const char *text); //设置标签文本
const char *airui_label_get_text(lv_obj_t *label); //获取标签文本
int airui_label_set_text_color(lv_obj_t *label, lv_color_t color); //设置标签颜色
int airui_label_set_font_size(lv_obj_t *label, int font_size); //设置标签字号
int airui_label_set_text_align(lv_obj_t *label, lv_text_align_t align); //设置标签水平对齐
int airui_label_set_text_align_vertical(lv_obj_t *label, airui_text_valign_t align); //设置标签垂直对齐

/**
 * Dropdown 组件创建
 */
lv_obj_t *airui_dropdown_create_from_config(void *L, int idx);
int airui_dropdown_set_options(lv_obj_t *dropdown, void *L, int idx);
int airui_dropdown_set_selected(lv_obj_t *dropdown, int index); //设置下拉框选中项
int airui_dropdown_get_selected(lv_obj_t *dropdown); //获取下拉框选中项
int airui_dropdown_set_on_change(lv_obj_t *dropdown, int callback_ref); //设置改变回调
int airui_dropdown_set_style(lv_obj_t *dropdown, void *L, int idx); //按样式表设置下拉框样式

/**
 * Switch 组件创建
 */
lv_obj_t *airui_switch_create_from_config(void *L, int idx);
int airui_switch_set_state(lv_obj_t *sw, bool checked); //设置开关状态
bool airui_switch_get_state(lv_obj_t *sw); //获取开关状态
int airui_switch_set_on_change(lv_obj_t *sw, int callback_ref); //设置改变回调

/**
 * Container 组件创建
 */
lv_obj_t *airui_container_create_from_config(void *L, int idx);
int airui_container_set_color(lv_obj_t *container, uint32_t color, int opacity); //设置背景颜色和可选透明度（0-255）
int airui_container_set_hidden(lv_obj_t *container, bool hidden); //设置隐藏状态
int airui_container_open(lv_obj_t *container); //显示并置顶容器
int airui_container_set_border_color(lv_obj_t *container, uint32_t color, int width); //设置边框颜色+宽度
int airui_container_set_on_click(lv_obj_t *container, int callback_ref); //设置点击回调
int airui_container_set_on_long_press(lv_obj_t *container, int callback_ref); //设置长按回调
int airui_container_get_pos(lv_obj_t *container, int32_t *x, int32_t *y); //获取容器位置
int airui_container_set_pos(lv_obj_t *container, int32_t x, int32_t y); //设置容器绝对位置
int airui_container_move(lv_obj_t *container, int32_t dx, int32_t dy); //按偏移量移动容器
int airui_container_destroy(lv_obj_t *container); //销毁容器及关联资源

/**
 * Bar 组件创建
 */
lv_obj_t *airui_bar_create_from_config(void *L, int idx);
int airui_bar_set_value(lv_obj_t *bar, lv_coord_t value, bool animated); //设置当前值
int airui_bar_set_range(lv_obj_t *bar, lv_coord_t min, lv_coord_t max); //设置范围
int airui_bar_set_indicator_color(lv_obj_t *bar, lv_color_t color); //设置进度颜色
int airui_bar_set_bg_color(lv_obj_t *bar, lv_color_t color); //设置背景颜色
int airui_bar_get_value(lv_obj_t *bar); //获取当前值
int airui_bar_set_progress_text_format(lv_obj_t *bar, const char *format); //设置进度文字格式
int airui_bar_set_progress_text_color(lv_obj_t *bar, lv_color_t color); //设置进度文字颜色
int airui_bar_set_progress_text_font_size(lv_obj_t *bar, int font_size); //设置进度文字字号

/**
 * Spinner 组件创建
 */
lv_obj_t *airui_spinner_create_from_config(void *L, int idx);
int airui_spinner_set_style(lv_obj_t *spinner, void *L, int idx); //按样式表设置 spinner 样式
int airui_spinner_set_anim_params(lv_obj_t *spinner, uint32_t duration, uint32_t arc_angle); //设置 spinner 动画参数

/**
 * Table 组件创建
 */
lv_obj_t *airui_table_create_from_config(void *L, int idx);
int airui_table_set_style(lv_obj_t *table, void *L, int idx); //按样式表设置表格样式
int airui_table_set_cell_style(lv_obj_t *table, bool is_row, uint16_t index, void *L, int idx); //按行或列设置单元格样式
int airui_table_set_cell_text(lv_obj_t *table, uint16_t row, uint16_t col, const char *text); //设置单元格文本
const char *airui_table_get_cell_text(lv_obj_t *table, uint16_t row, uint16_t col); //获取单元格文本
int airui_table_set_col_width(lv_obj_t *table, uint16_t col, lv_coord_t width); //调整列宽   
int airui_table_set_row_height(lv_obj_t *table, uint16_t row, lv_coord_t height); //调整行高
int airui_table_set_border_color(lv_obj_t *table, lv_color_t color); //设置边框颜色
int airui_table_insert(lv_obj_t *table, bool is_row, uint16_t index); //插入空白行/列
int airui_table_insert_row(lv_obj_t *table, uint16_t row); //插入空白行
int airui_table_insert_col(lv_obj_t *table, uint16_t col); //插入空白列
int airui_table_remove(lv_obj_t *table, bool is_row, uint16_t index, uint16_t count); //移除行/列

int airui_table_auto_jump_scroll_control(lv_obj_t *table,
                                         airui_table_scroll_action_t action,
                                         uint32_t interval,
                                         bool loop,
                                         bool anim,
                                         uint16_t step,
                                         uint16_t focus_col); //控制按行跳转滚动
int airui_table_auto_marquee_scroll_control(lv_obj_t *table,
                                            airui_table_scroll_action_t action,
                                            uint32_t interval,
                                            bool loop,
                                            uint16_t speed); //控制跑马灯滚动
int airui_table_set_on_cell_click(lv_obj_t *table, int callback_ref); //设置单元格点击回调
void airui_table_scroll_row_into_view(lv_obj_t *table, uint32_t row, bool animated, bool align_top); //滚动到指定行
int airui_table_merge_cells(lv_obj_t *table, uint16_t row, uint16_t col, uint16_t colspan, bool center); //水平合并单元格，center 为 true 时文字自动居中
int airui_table_unmerge_cells(lv_obj_t *table, uint16_t row, uint16_t col, uint16_t colspan); //取消水平合并

/**
 * TabView 组件创建
 */
lv_obj_t *airui_tabview_create_from_config(void *L, int idx);
int airui_tabview_set_active(lv_obj_t *tabview, uint32_t idx); //激活某页
lv_obj_t *airui_tabview_add_tab(lv_obj_t *tabview, const char *title); //追加标签页并返回页容器
int airui_tabview_remove_tab(lv_obj_t *tabview, uint32_t idx); //删除指定标签页
uint32_t airui_tabview_get_tab_count(lv_obj_t *tabview); //获取标签页数量
lv_obj_t *airui_tabview_get_content(lv_obj_t *tabview, int idx); //获取某页容器
void airui_tabview_release_data(airui_component_meta_t *meta); //释放内部页容器数据

/**
 * Msgbox 组件
 */
lv_obj_t *airui_msgbox_create_from_config(void *L, int idx);
int airui_msgbox_set_style(lv_obj_t *msgbox, void *L, int idx);
int airui_msgbox_set_on_action(lv_obj_t *msgbox, int callback_ref); //设置消息框按钮回调
int airui_msgbox_show(lv_obj_t *msgbox); //显示消息框
int airui_msgbox_hide(lv_obj_t *msgbox); //隐藏消息框
lv_timer_t *airui_msgbox_release_user_data(airui_component_meta_t *meta); //释放消息框用户数据（定时器等）

/**
 * Image 组件
 */
lv_obj_t *airui_image_create_from_config(void *L, int idx);
int airui_image_set_src(lv_obj_t *img, const char *src); //设置图片源
int airui_image_set_pivot(lv_obj_t *img, int x, int y); //设置旋转中心点
int airui_image_set_rotation(lv_obj_t *img, int rotation); //设置旋转角度，0.1度单位
int airui_image_set_zoom(lv_obj_t *img, int zoom); //设置缩放比例
int airui_image_set_fit(lv_obj_t *img, const char *fit); //设置图片内容适配模式：center/contain/cover/stretch
int airui_image_set_opacity(lv_obj_t *img, int opacity); //设置透明度

/**
 * Qrcode 组件
 */
lv_obj_t *airui_qrcode_create_from_config(void *L, int idx);
int airui_qrcode_set_data(lv_obj_t *qrcode, const void *data, size_t len); //设置二维码内容
int airui_qrcode_set_size(lv_obj_t *qrcode, int size); //设置二维码尺寸
int airui_qrcode_set_colors(lv_obj_t *qrcode, lv_color_t dark_color, lv_color_t light_color); //设置二维码前景/背景色
int airui_qrcode_set_quiet_zone(lv_obj_t *qrcode, bool enable); //设置静区开关

/**
 * Win 组件
 */
lv_obj_t *airui_win_create_from_config(void *L, int idx);
int airui_win_set_title(lv_obj_t *win, const char *title); //设置窗口标题
const char *airui_win_get_title(lv_obj_t *win); //获取窗口标题
int airui_win_add_content(lv_obj_t *win, lv_obj_t *child); //添加子组件到内容容器
int airui_win_set_style(lv_obj_t *win, void *L, int idx); //按样式表设置窗口样式

/**
 * Textarea组件
 */
lv_obj_t *airui_textarea_create_from_config(void *L, int idx);
int airui_textarea_set_style(lv_obj_t *textarea, void *L, int idx); //按样式表设置 textarea 样式
int airui_textarea_set_align(lv_obj_t *textarea, lv_text_align_t align); //设置文本对齐
int airui_textarea_set_align_vertical(lv_obj_t *textarea, airui_text_valign_t align);
int airui_textarea_set_disabled(lv_obj_t *textarea, bool disabled); //设置禁用状态
int airui_textarea_set_text(lv_obj_t *textarea, const char *text); //设置文本内容
const char *airui_textarea_get_text(lv_obj_t *textarea); //获取文本内容
int airui_textarea_set_mode(lv_obj_t *textarea, const char *mode); //设置模式，normal/password
int airui_textarea_set_cursor(lv_obj_t *textarea, uint32_t pos); //设置光标位置
int airui_textarea_set_on_text_change(lv_obj_t *textarea, int callback_ref); //设置文本改变回调
int airui_textarea_attach_keyboard(lv_obj_t *textarea, lv_obj_t *keyboard); //关联键盘
int airui_textarea_detach_keyboard(lv_obj_t *textarea, lv_obj_t *keyboard); //解绑键盘；keyboard为NULL时清空当前绑定
lv_obj_t *airui_textarea_get_keyboard(lv_obj_t *textarea); //获取关联键盘

/**
 * Keyboard组件
 */
lv_obj_t *airui_keyboard_create_from_config(void *L, int idx);
int airui_keyboard_set_target(lv_obj_t *keyboard, lv_obj_t *textarea); //设置目标组件
int airui_keyboard_show(lv_obj_t *keyboard); //显示键盘
int airui_keyboard_hide(lv_obj_t *keyboard); //隐藏键盘
int airui_keyboard_set_on_commit(lv_obj_t *keyboard, int callback_ref); //设置提交回调
int airui_keyboard_set_layout(lv_obj_t *keyboard, const char *layout); //设置键盘布局
int airui_keyboard_set_bg_color(lv_obj_t *keyboard, lv_color_t color); //设置键盘背景颜色
int airui_keyboard_set_style(lv_obj_t *keyboard, void *L, int idx); //按样式表设置按键样式
int airui_keyboard_set_system_preedit_state(lv_obj_t *keyboard, bool active, int32_t pos, int32_t len);
void airui_keyboard_detach_auto_hide_target(lv_obj_t *keyboard, airui_keyboard_data_t *data);

/**
 * 键盘内部渲染 API (供 coordinator 调用)
 */
void airui_keyboard_apply_visibility(lv_obj_t *keyboard, airui_keyboard_data_t *data, bool visible);

/**
 * Lottie组件
 */
lv_obj_t *airui_lottie_create_from_config(void *L, int idx);
int airui_lottie_play(lv_obj_t *lottie);
int airui_lottie_pause(lv_obj_t *lottie);
int airui_lottie_stop(lv_obj_t *lottie);
int airui_lottie_set_src_file(lv_obj_t *lottie, const char *path);
int airui_lottie_set_src_data(lv_obj_t *lottie, const void *data, size_t size);
int airui_lottie_set_loop(lv_obj_t *lottie, bool loop);
int airui_lottie_set_speed(lv_obj_t *lottie, float speed);
int airui_lottie_set_progress(lv_obj_t *lottie, float progress);
int airui_lottie_destroy(lv_obj_t *lottie);

/**
 * Slider组件
 */
lv_obj_t *airui_slider_create_from_config(void *L, int idx);
int airui_slider_set_value(lv_obj_t *slider, int32_t value, bool animated);
int airui_slider_set_range(lv_obj_t *slider, int32_t min, int32_t max);
int airui_slider_set_style(lv_obj_t *slider, void *L, int idx);
int airui_slider_get_value(lv_obj_t *slider);
int airui_slider_destroy(lv_obj_t *slider);

/**
 * AnimImg组件
 */
lv_obj_t *airui_animimg_create_from_config(void *L, int idx);
int airui_animimg_play(lv_obj_t *animimg);
int airui_animimg_pause(lv_obj_t *animimg);
int airui_animimg_stop(lv_obj_t *animimg);
int airui_animimg_set_src(lv_obj_t *animimg, void *L, int idx);
int airui_animimg_destroy(lv_obj_t *animimg);

/**
 * Video组件
 */
lv_obj_t *airui_video_create_from_config(void *L, int idx);
int airui_video_play(lv_obj_t *video);
int airui_video_pause(lv_obj_t *video);
int airui_video_stop(lv_obj_t *video);
int airui_video_destroy(lv_obj_t *video);
int airui_video_get_stats(lv_obj_t *video, airui_video_stats_t *stats);

/**
 * Chart组件
 */
lv_obj_t *airui_chart_create_from_config(void *L, int idx);
int airui_chart_set_y_axis_from_config(lv_obj_t *chart, uint32_t axis_index, void *L, int idx);
int airui_chart_set_series_config(lv_obj_t *chart, uint32_t series_index, void *L, int idx);
int airui_chart_set_values(lv_obj_t *chart, const int32_t *values, uint32_t count);
int airui_chart_push_value(lv_obj_t *chart, int32_t value);
int airui_chart_set_series_values(lv_obj_t *chart, uint32_t series_index, const int32_t *values, uint32_t count);
int airui_chart_push_series_value(lv_obj_t *chart, uint32_t series_index, int32_t value);
int airui_chart_clear(lv_obj_t *chart, int32_t value);
int airui_chart_set_range(lv_obj_t *chart, int32_t min, int32_t max);
int airui_chart_set_point_count(lv_obj_t *chart, uint32_t count);
int airui_chart_set_type(lv_obj_t *chart, lv_chart_type_t type);
int airui_chart_set_update_mode(lv_obj_t *chart, lv_chart_update_mode_t mode);
int airui_chart_set_bar_gap(lv_obj_t *chart, int32_t group_gap, int32_t series_gap);
int airui_chart_set_bar_radius(lv_obj_t *chart, int32_t radius);
int airui_chart_set_line_color(lv_obj_t *chart, lv_color_t color);
int airui_chart_set_series_color(lv_obj_t *chart, uint32_t series_index, lv_color_t color);
int airui_chart_set_series_name(lv_obj_t *chart, uint32_t series_index, const char *name);
int airui_chart_add_series(lv_obj_t *chart, lv_color_t color, const char *name);
int airui_chart_remove_series(lv_obj_t *chart, uint32_t series_index);
int airui_chart_remove_last_series(lv_obj_t *chart);
int airui_chart_set_axis_config(lv_obj_t *chart, bool is_x, bool enable, int32_t min, int32_t max, uint32_t ticks, const char *unit);
int airui_chart_set_legend_enabled(lv_obj_t *chart, bool enable);
int airui_chart_set_fill_fade(lv_obj_t *chart, bool enable, const lv_color_t *color, int opa_start, int opa_end);

/**
 * Checkbox 组件
 */
lv_obj_t *airui_checkbox_create_from_config(void *L, int idx);
int airui_checkbox_set_checked(lv_obj_t *cb, bool checked);
bool airui_checkbox_get_checked(lv_obj_t *cb);
int airui_checkbox_set_text(lv_obj_t *cb, const char *text);
const char *airui_checkbox_get_text(lv_obj_t *cb);
int airui_checkbox_set_on_change(lv_obj_t *cb, int callback_ref);
int airui_checkbox_set_style(lv_obj_t *cb, void *L, int idx);

/**
 * Shape组件
 */
lv_obj_t *airui_shape_create_from_config(void *L, int idx);
int airui_shape_set_items(lv_obj_t *shape, void *L, int idx);
int airui_shape_add_item(lv_obj_t *shape, void *L, int idx);
int airui_shape_clear(lv_obj_t *shape);
int airui_shape_get_count(lv_obj_t *shape);
int airui_shape_set_hidden(lv_obj_t *shape, bool hidden);

#if defined(LUAT_USE_AIRUI_CPU3D) && LUAT_USE_AIRUI_CPU3D
/** CPU3D 组件，CPU 三维模型显示 */
lv_obj_t *airui_cpu3d_create_from_config(airui_ctx_t *ctx, void *L, int idx);
void airui_cpu3d_set_rotation(lv_obj_t *obj, int32_t pitch, int32_t yaw);
int airui_cpu3d_set_zoom(lv_obj_t *obj, int32_t zoom);
int airui_cpu3d_get_zoom(lv_obj_t *obj);
int airui_cpu3d_set_part_offset(lv_obj_t *obj, int32_t index, int32_t x, int32_t y, int32_t z);
int airui_cpu3d_set_part_visible(lv_obj_t *obj, int32_t index, bool visible);
void airui_cpu3d_set_wireframe(lv_obj_t *obj, bool enabled);
#endif

/**
 * NES 组件（NES 模拟器嵌入式播放）
 */
lv_obj_t *airui_nes_create_from_config(void *L, int idx);
int airui_nes_destroy(lv_obj_t *nes);
int airui_nes_set_key(lv_obj_t *nes, int key, int pressed);

#define AIRUI_NES_KEY_UP     1
#define AIRUI_NES_KEY_DOWN   2
#define AIRUI_NES_KEY_LEFT   3
#define AIRUI_NES_KEY_RIGHT  4
#define AIRUI_NES_KEY_A      5
#define AIRUI_NES_KEY_B      6
#define AIRUI_NES_KEY_START  7
#define AIRUI_NES_KEY_SELECT 8

/**
 * GBC 组件（GBC 模拟器嵌入式播放）
 */
lv_obj_t *airui_gbc_create_from_config(void *L, int idx);
int airui_gbc_destroy(lv_obj_t *gbc);
int airui_gbc_set_key(lv_obj_t *gbc, int key, int pressed);

#define AIRUI_GBC_KEY_UP     1
#define AIRUI_GBC_KEY_DOWN   2
#define AIRUI_GBC_KEY_LEFT   3
#define AIRUI_GBC_KEY_RIGHT  4
#define AIRUI_GBC_KEY_A      5
#define AIRUI_GBC_KEY_B      6
#define AIRUI_GBC_KEY_START  7
#define AIRUI_GBC_KEY_SELECT 8

/**
 * Camera 组件（摄像头预览，lv_image + 双 framebuffer RGB565 模式）
 */
lv_obj_t *airui_camera_create_from_config(void *L, int idx);
int airui_camera_set_fit(lv_obj_t *camera, const char *fit); /* center/contain/cover/stretch */
int airui_camera_set_rotation(lv_obj_t *camera, int rotation); /* 0/90/180/270，顺时针 */
int airui_camera_start(lv_obj_t *camera);
int airui_camera_stop(lv_obj_t *camera);
int airui_camera_destroy(lv_obj_t *camera);
int airui_camera_push_frame(lv_obj_t *camera, const uint8_t *rgb565, uint16_t w, uint16_t h);
void airui_camera_register_target(lv_obj_t *camera);
void airui_camera_unregister_target(void);
lv_obj_t *airui_camera_get_target(void);

#ifdef __cplusplus
}
#endif

#endif /* AIRUI_COMPONENT_H */

