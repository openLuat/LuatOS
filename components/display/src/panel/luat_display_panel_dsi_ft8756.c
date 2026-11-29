/* FT8756 MIPI-DSI 面板静态参数（M-05120M40I，720x1280）
 *
 * 只描述面板自身：有效区域、时序、DSI 接口参数、初始化命令序列。
 * 复位、背光、电源控制由调用方负责，本文件不引用任何平台符号。
 * 面板实例注册在面板查找表（panels[] 与 binding 的 panel_regs[]）中，
 * 调用方通过连接器类型或面板名查找后使用。
 */
#include "luat_base.h"
#include "luat_display_panel_comm.h"

#ifdef LUAT_USE_MIPI_INF
#include "luat_rtos.h"


#define LUAT_LOG_TAG "ft8756"
#include "luat_log.h"


#define panel_dsi_send_seq(panel, ...) do {                         \
        static const unsigned char d[] = { __VA_ARGS__ };           \
        int ret;                                                    \
        ret = dsi_panel_send_sequence(panel, d, DISPLAY_ARRAY_SIZE(d));     \
        if (ret < 0)                                                \
            return ret;                                             \
    } while (0)


/*初始化面板
  参考工程只发送 DCS 0x11/0x29，没有屏厂初始化序列；时序为试用参数*/
static int panel_init(struct luat_display_panel *panel) 
{
    /*使用默认的复位，如果复位时序不对，请使用自定义的*/
    luat_display_panel_reset(panel);

    panel_dsi_send_seq(panel, 0x11);
    luat_rtos_task_sleep(120);
    panel_dsi_send_seq(panel, 0x29);
    luat_rtos_task_sleep(20);

    return 0;
}

/*关闭面板*/
static int panel_deinit(struct luat_display_panel *panel) 
{
    (void)panel;
    return 0;
}

/*控制面板*/
static int panel_ctrl(struct luat_display_panel *panel, enum display_ctrl_cmd cmd, void *arg)
{
    return luat_display_panel_ctrl(panel, cmd, arg);
}

/*DSI面板操作接口*/
static struct luat_display_panel_funcs panel_funcs_dsi = {
    .panel_init     = panel_init,
    .panel_deinit   = panel_deinit,
    .panel_ctrl     = panel_ctrl,
};

/*屏幕窗口*/
struct luat_display_rect ft8756_screen = {
    .x = 0,
    .y = 0,
    .w = 720,
    .h = 1280,
};

/*时序参数*/
struct luat_display_timing ft8756_timing = {
    .pclk_hz = 64116000,

    .hactive = 720,
    .hfp = 32,
    .hbp = 40,
    .hspw = 20,

    .vactive = 1280,
    .vfp = 12,
    .vbp = 20,
    .vspw = 4,
};

/*DSI接口参数*/
struct panel_dsi ft8756_dsi = {
    .mode = DSI_MOD_VID_PULSE,
    .format = DSI_FMT_RGB888,
    .lane_num = 4,
};

/*对DSI面板的描述*/
struct luat_display_panel dsi_panel_ft8756 = {
    .name = "FT8756",
    .desc = "dsi",
    .connector_type = LUAT_DISPLAY_CONNECTOR_MIPI,
    .dsi = &ft8756_dsi,
    .panel_funcs = &panel_funcs_dsi,
    .timing = &ft8756_timing,
    .screen_win = &ft8756_screen,
};


#endif /* LUAT_USE_MIPI_INF */
