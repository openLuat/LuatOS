
/*
@module  camera
@summary 摄像头
@version 1.0
@date    2022.01.11
@demo camera
@tag LUAT_USE_CAMERA
*/
#include "lua.h"
#include "luat_base.h"
#include "luat_camera.h"
#include "luat_msgbus.h"
#include "luat_fs.h"
#include "luat_mem.h"
#include "luat_uart.h"
#include "luat_usb.h"
#include "luat_zbuff.h"
#define LUAT_LOG_TAG "camera"
#include "luat_log.h"

#define MAX_DEVICE_COUNT 2
#define MAX_USB_DEVICE_COUNT 1

typedef struct luat_camera_cb {
    int scanned;
    int raw_mode_function;
    luat_zbuff_t *zbuff[3];
} luat_camera_cb_t;
static luat_camera_cb_t camera_cbs[MAX_DEVICE_COUNT + MAX_USB_DEVICE_COUNT];
static uint64_t camera_idp = 0;

int l_camera_handler(lua_State *L, void* ptr) {
    rtos_msg_t* msg = (rtos_msg_t*)lua_topointer(L, -1);
    lua_pop(L, 1);
    int camera_id = msg->arg1;
    if (camera_id >= LUAT_CAMERA_TYPE_USB)
    {
        camera_id = MAX_DEVICE_COUNT + camera_id - LUAT_CAMERA_TYPE_USB;
    }
#if (defined TYPE_EC718) || (defined TYPE_EC718M)
    if (camera_cbs[0].scanned)
    {
    	camera_id = 0;
    }
    else if (camera_cbs[1].scanned)
    {
    	camera_id = 1;
    }
#endif
    if (camera_cbs[camera_id].scanned) {
        lua_geti(L, LUA_REGISTRYINDEX, camera_cbs[camera_id].scanned);
        if (lua_isfunction(L, -1)) {
            lua_pushinteger(L, camera_id);
            if (msg->ptr)
            {
                lua_pushlstring(L, (char *)msg->ptr,msg->arg2);
            }
            else if (msg->arg2 > 1)
            {
            	lua_pushinteger(L, msg->arg2);
            }
            else
            {
            	lua_pushboolean(L, msg->arg2);
            }
            lua_call(L, 2, 0);
        }
    }
#ifdef LUAT_USE_USB
    else if (camera_cbs[camera_id].raw_mode_function)
    {
        lua_geti(L, LUA_REGISTRYINDEX, camera_cbs[camera_id].raw_mode_function);
        if (lua_isfunction(L, -1)) {
        	usb_event_u u_event;
        	u_event.u32 = (uint32_t)msg->ptr;
        	lua_pushinteger(L, u_event.app_id);
        	switch (u_event.event)
        	{
        	case LUAT_CAMERA_FRAME_RX_DONE:
            	if (camera_cbs[camera_id].zbuff[u_event.frame_id])
            	{
            		camera_cbs[camera_id].zbuff[u_event.frame_id]->used = msg->arg2;
            	}
            	lua_pushinteger(L, LUAT_USB_EVENT_NEW_RX);
            	lua_pushinteger(L, u_event.frame_id);
            	break;
            case LUAT_CAMERA_SCAN_DECODE:
                lua_pushinteger(L, LUAT_USB_EVENT_NEW_RX);
                lua_pushstring(L, (char *)msg->arg2);
                break;
        	case LUAT_CAMERA_USB_CONNECT:
        		lua_pushinteger(L, LUAT_USB_EVENT_CONNECT);
        		lua_pushinteger(L, u_event.port_id);
                luat_usb_camera_ctrl_plane_get_all_info(u_event.app_id);
        		break;
        	case LUAT_CAMERA_USB_DISCONNECT:
        		lua_pushinteger(L, LUAT_USB_EVENT_DISCONNECT);
        		lua_pushinteger(L, u_event.port_id);
                luat_usb_camera_ctrl_plane_clear_all_info();
        		break;
        	case LUAT_CAMERA_FRAME_ERROR:
            	lua_pushinteger(L, LUAT_USB_EVENT_RX_ERROR);
            	lua_pushnil(L);
            	break;
        	case LUAT_CAMERA_FRAME_END:
        		lua_pushinteger(L, LUAT_USB_EVENT_ERROR_STOP);
            	lua_pushnil(L);
        		break;
        	default:
        		lua_pushnil(L);
        		lua_pushnil(L);
        		break;
        	}
            lua_call(L, 3, 0);
        }
    }
#endif
    lua_pushinteger(L, 0);
    return 1;
}

/*
初始化摄像头
@api    camera.init(InitReg_or_cspi_id, cspi_speed, mode, is_msb, rx_bit, seq_type, is_ddr, only_y, scan_mode, w, h)
@table/integer 如果是table,则是DVP摄像头的配置见demo/camera/dvp_camera,同时忽略后续参数;如果是数字,则是camera spi总线序号
@int camera spi总线速度
@int camera spi模式,0~3
@int 字节的bit顺序是否是msb,0否1是
@int 同时接收bit数,1,2,4
@int byte序列,0~1
@int 双边沿采样配置,0不启用,其他值根据实际SOC决定
@int 只接收Y分量，0不启用，1启用，扫码必须启用，否则会失败
@int 工作模式，camera.AUTO自动,camera.SCAN扫码
@int 摄像头宽度
@int 摄像头高度
@return int/false 成功返回camera_id，失败返回false
@usage
camera_id = camera.init(GC032A_InitReg)--屏幕输出rgb图像
--初始化后需要start才开始输出/扫码
camera.start(camera_id)--开始指定的camera
*/

static int l_camera_init(lua_State *L){
	int result;
    if (lua_istable(L, 1)) {
    	luat_camera_conf_t conf = {0};
    	conf.lcd_conf = luat_lcd_get_default();
        conf.stream = 1;
        lua_pushliteral(L, "zbar_scan");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.zbar_scan = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "draw_lcd");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.draw_lcd = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "i2c_id");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.i2c_id = luaL_checkinteger(L, -1);
        } else {
            conf.i2c_id = 0xFF;
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "i2c_addr");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.i2c_addr = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "pwm_id");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.pwm_id = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "pwm_period");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.pwm_period = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "pwm_pulse");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.pwm_pulse = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "sensor_width");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.sensor_width = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "sensor_height");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.sensor_height = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "color_bit");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.color_bit = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "id_reg");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.id_reg = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);
        lua_pushliteral(L, "id_value");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.id_value = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);

        lua_pushliteral(L, "id");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.id = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);

        lua_pushliteral(L, "usb_port");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.usb_port = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);

        lua_pushliteral(L, "stream");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.stream = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);

        lua_pushliteral(L, "async");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.async = luaL_checkinteger(L, -1);
        }
        lua_pop(L, 1);

        lua_pushliteral(L, "format");
        lua_gettable(L, 1);
        if (lua_isinteger(L, -1)) {
            conf.format_type = luaL_checkinteger(L, -1);
        } else {
            conf.format_type = LUAT_CAMERA_UVC_FORMAT_MJPEG;
        }
        lua_pop(L, 1);

        lua_pushliteral(L, "init_cmd");
        lua_gettable(L, 1);
        if (lua_istable(L, -1)) {
            conf.init_cmd_size = lua_rawlen(L, -1);
            conf.init_cmd = luat_heap_malloc(conf.init_cmd_size * sizeof(uint8_t));
            for (size_t i = 1; i <= conf.init_cmd_size; i++){
                lua_geti(L, -1, i);
                conf.init_cmd[i-1] = luaL_checkinteger(L, -1);
                lua_pop(L, 1);
            }
        }else if(lua_isstring(L, -1)){
            size_t len;
            int cmd;
            const char *fail_name = luaL_checklstring(L, -1, &len);
            FILE* fd = luat_fs_fopen(fail_name, "rb");
            conf.init_cmd_size = 0;
            if (fd){
                #define INITCMD_BUFF_SIZE 128
                char init_cmd_buff[INITCMD_BUFF_SIZE] ;
                conf.init_cmd = luat_heap_malloc(sizeof(uint8_t));
                while (1) {
                    memset(init_cmd_buff, 0, INITCMD_BUFF_SIZE);
                    int readline_len = luat_fs_readline(init_cmd_buff, INITCMD_BUFF_SIZE-1, fd);
                    if (readline_len < 1)
                        break;
                    if (memcmp(init_cmd_buff, "#", 1)==0){
                        continue;
                    }
                    char *token = strtok(init_cmd_buff, ",");
                    if (sscanf(token,"%x",&cmd) < 1){
                        continue;
                    }
                    conf.init_cmd_size = conf.init_cmd_size + 1;
                    conf.init_cmd = luat_heap_realloc(conf.init_cmd,conf.init_cmd_size * sizeof(uint8_t));
                    conf.init_cmd[conf.init_cmd_size-1]=cmd;
                    while( token != NULL ) {
                        token = strtok(NULL, ",");
                        if (sscanf(token,"%x",&cmd) < 1){
                            break;
                        }
                        conf.init_cmd_size = conf.init_cmd_size + 1;
                        conf.init_cmd = luat_heap_realloc(conf.init_cmd,conf.init_cmd_size * sizeof(uint8_t));
                        conf.init_cmd[conf.init_cmd_size-1]=cmd;
                    }
                }
                conf.init_cmd[conf.init_cmd_size]= 0;
                luat_fs_fclose(fd);
            }else{
                LLOGE("init_cmd fail open error");
            }
        }
        lua_pop(L, 1);
        result = luat_camera_init(&conf);
        if (result < 0) {
            if (conf.async) {
                camera_idp = luat_pushcwait(L);
                lua_pushboolean(L, 0);
                luat_pushcwait_error(L,1);
            }
            else {
                lua_pushboolean(L, 0);
            }
        } else {
            if (conf.async) {
                camera_idp = luat_pushcwait(L);
            } else {
                lua_pushinteger(L, result);
            }
        }

    } else if (lua_isinteger(L, 1)) {
    	luat_spi_camera_t conf = {0};
    	conf.lcd_conf = luat_lcd_get_default();
    	int cspi_id = lua_tointeger(L, 1);
    	int default_value = 24000000;
    	conf.camera_speed = lua_tointegerx(L, 2, &default_value);
    	default_value = 0;
    	conf.spi_mode = lua_tointegerx(L, 3, &default_value);
    	conf.is_msb = lua_tointegerx(L, 4, &default_value);
    	conf.is_two_line_rx = lua_tointegerx(L, 5, &default_value) - 1;
    	conf.seq_type = lua_tointegerx(L, 6, &default_value);
    	result = lua_tointegerx(L, 7, &default_value);
    	memcpy(conf.plat_param, &result, 4);
    	conf.only_y = lua_tointegerx(L, 8, &default_value);
    	int mode = lua_tointegerx(L, 9, &default_value);
    	default_value = 240;
    	conf.sensor_width = lua_tointegerx(L, 10, &default_value);
    	default_value = 320;
    	conf.sensor_height = lua_tointegerx(L, 11, &default_value);
    	luat_camera_init(NULL);
    	luat_camera_work_mode(cspi_id, mode);
    	result = luat_camera_setup(cspi_id, &conf, NULL, 0);

        if (result < 0) {
        	lua_pushboolean(L, 0);
        } else {
        	lua_pushinteger(L, result);
        }
    } else {
    	lua_pushboolean(L, 0);
    }

    return 1;
}

/**
注册摄像头事件回调
@api    camera.on(id, event, func)
@int camera id, camera 0写0, camera 1写1
@string 事件名称
@function 回调方法
@return nil 无返回值
@usage
camera.on(0, "scanned", function(id, event)
--id int camera id
--event 多种类型，详见下表
    print(id, event)
end)
camera.on(0, "usb_raw", function(app_id, event, param) -- 2026/4/6新增
--app_id int usb应用id
--event 多种类型，详见下表
--param 返回参数
    print(app_id, event)
end)
--[[

事件名称填 "scanned" 情况下, event可能出现的值有
  boolean型 false   摄像头没有正常工作，检查硬件和软件配置
  boolean型 true    拍照模式下拍照成功并保存完成，可以读取照片文件数据进一步处理，比如读出数据上传
  int型 原始图像大小 RAW模式下，采集完一帧图像后回调，回调值为图像数据大小，可以对传入的zbuff做进一步处理，比如读出数据上传
  string型  扫码结果 扫码模式下扫码成功一次，并且回调解码值，可以对回调值做进一步处理，比如打印到LCD上
事件名称填 "usb_raw" 情况下, event和param可能出现的值
  usb.EV_NEW_RX 	接收到新的一帧数据，param为zbuff序号，0~2，如果只设置了2个，就是0~1
  usb.EV_RX_ERR 	接收数据发生错误
  usb.EV_CONNECT	摄像头接入完成，param为hub port序号，1~15
  usb.EV_DISCONNECT 摄像头拔出，param为hub port序号，1~15
]]
*/
static int l_camera_on(lua_State *L) {
    int camera_id = luaL_checkinteger(L, 1);
    const char* event = luaL_checkstring(L, 2);
    if (camera_id >= LUAT_CAMERA_TYPE_USB)
    {
        camera_id = MAX_DEVICE_COUNT + camera_id - LUAT_CAMERA_TYPE_USB;
    }
    if (!strcmp("scanned", event)) {
        if (camera_cbs[camera_id].scanned != 0) {
            luaL_unref(L, LUA_REGISTRYINDEX, camera_cbs[camera_id].scanned);
            camera_cbs[camera_id].scanned = 0;
        }
        if (lua_isfunction(L, 3)) {
            lua_pushvalue(L, 3);
            camera_cbs[camera_id].scanned = luaL_ref(L, LUA_REGISTRYINDEX);
        }
    }
    if (!strcmp("usb_raw", event)) {
        if (camera_cbs[camera_id].raw_mode_function != 0) {
            luaL_unref(L, LUA_REGISTRYINDEX, camera_cbs[camera_id].raw_mode_function);
            camera_cbs[camera_id].raw_mode_function = 0;
        }
        if (lua_isfunction(L, 3)) {
            lua_pushvalue(L, 3);
            camera_cbs[camera_id].raw_mode_function = luaL_ref(L, LUA_REGISTRYINDEX);
        }
    }
    return 0;
}

/**
开始指定的camera
@api camera.start(id)
@int camera id,例如0
@return boolean 成功返回true,否则返回false
@usage
camera.start(0)
*/
static int l_camera_start(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    lua_pushboolean(L, luat_camera_start(id) == 0 ? 1 : 0);
    return 1;
}

/**
停止指定的camera
@api camera.stop(id)
@int camera id,例如0，如果是usb摄像头，而且用usb.stream方式打开的，则填写@int app_id usb应用id
@return boolean 成功返回true,否则返回false
@usage
camera.stop(0)
*/
static int l_camera_stop(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    lua_pushboolean(L, luat_camera_stop(id) == 0 ? 1 : 0);
    return 1;
}

/**
关闭指定的camera，释放相应的IO资源
@api camera.close(id)
@int camera id,例如0，如果是usb摄像头，而且用usb.stream方式打开的，则填写@int app_id usb应用id
@return boolean 成功返回true,否则返回false
@usage
camera.close(0)
*/
static int l_camera_close(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    lua_pushboolean(L, luat_camera_close(id) == 0 ? 1 : 0);
    return 1;
}

#ifndef LUAT_BSP_PC

LUAT_WEAK int luat_camera_setup(int id, luat_spi_camera_t *conf, void * callback, void *param) {
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_camera_capture(int id, uint8_t quality, const char *path) {
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_camera_capture_config(int id, uint16_t start_x, uint16_t start_y, uint16_t new_w, uint16_t new_h) {
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_camera_capture_in_ram(int id, uint8_t quality, void *buffer) {
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_camera_get_raw_start(int id, int w, int h, uint8_t *data, uint32_t max_len) {
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_camera_get_raw_again(int id) {
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_camera_video(int id, int w, int h, uint8_t uart_id) {
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_camera_preview(int id, uint8_t on_off){
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK void luat_camera_set_preview_data_callback(int id, luat_camera_frame_data_callback_t callback, void *user_data)
{
    (void)id;
    (void)callback;
    (void)user_data;
}

LUAT_WEAK void luat_camera_set_frame_data_callback(int id, luat_camera_frame_data_callback_t callback, void *user_data)
{
    (void)id;
    (void)callback;
    (void)user_data;
}


LUAT_WEAK int luat_camera_work_mode(int id, int mode){
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_camera_config(int id, int key, int value) {
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK void luat_camera_pwdn_pin(int id, uint8_t level) {
    LLOGD("not support yet");
    return;
}

LUAT_WEAK void luat_camera_reset_pin(int id, uint8_t level) {
    LLOGD("not support yet");
    return;
}

LUAT_WEAK int luat_camera_set_cache(int id, uint8_t **cache, uint8_t cache_num, uint32_t cache_len)
{
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_usb_camera_stream_on_off(uint8_t app_id, uint8_t on_off)
{
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_usb_camera_stream_set_config(uint8_t app_id, uint8_t format_type, uint16_t w, uint16_t h)
{
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_usb_camera_stream_set_config_by_index(uint8_t app_id, uint8_t format_index, uint8_t resolution_index)
{
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_usb_camera_stream_get_config_format_num(uint8_t app_id, uint8_t *format_num)
{
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_usb_camera_stream_get_config_resolution_num(uint8_t app_id, uint8_t format_index, uint8_t *format_type, uint8_t *resolution_num)
{
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_usb_camera_stream_get_config_info(uint8_t app_id, uint8_t format_index, uint8_t resolution_index, uint8_t *fps, uint16_t *w, uint16_t *h)
{
    LLOGD("not support yet");
    return -1;
}

LUAT_WEAK int luat_usb_camera_stream_set_min_data_len(uint8_t app_id, uint32_t min_data_len)
{
	return -1;
}

LUAT_WEAK int luat_usb_camera_stream_set_jump_frame_cnt(uint8_t app_id, uint8_t jump_frame_cnt)
{
	return -1;
}


LUAT_WEAK int luat_camera_scan(int id, uint32_t type, uint8_t on_off) {return -1;}

LUAT_WEAK int luat_camera_frame_callback_on_off(int id, uint8_t on_off) {return -1;}
#endif
/**
camera拍照
@api camera.capture(id, save_path, quality, x, y, w, h)
@int camera id,例如0
@string/zbuff/nil save_path,文件保存路径，空则写在上次路径里，默认是/capture.jpg，如果是zbuff，则将图片保存在buff内不写入文件系统
@int quality, jpeg压缩质量, 见下面的使用说明
@int x, 裁剪起始横坐标，从x列开始
@int y, 裁剪起始纵坐标，从y行开始
@int w, 裁剪后的宽度
@int h, 裁剪后的高度
@return boolean 成功返回true,否则返回false,真正完成后通过camera.on设置的回调函数回调接收到的长度
@usage
-- 保存到文件,质量为80
camera.capture(0, "/capture.jpg", 80)
-- 保存到内存文件系统
camera.capture(0, "/ram/123.jpg", 80)

-- 保存到zbuff,质量为80
camera.capture(0, buff, 80)

-- jpeg压缩质量,请使用 50 - 95 之间的数值
-- 为保持兼容性, 质量值1/2/3, 分别对应 90/95/99
*/
static int l_camera_capture(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    int quality = luaL_optinteger(L, 3, 1);
    if (luat_camera_capture_config(id, luaL_optinteger(L, 4, 0), luaL_optinteger(L, 5, 0), luaL_optinteger(L, 6, 0), luaL_optinteger(L, 7, 0)))
    {
    	lua_pushboolean(L, 0);
    	return 1;
    }
    if (lua_isstring(L, 2)){
    	const char* save_path = luaL_checkstring(L, 2);
    	lua_pushboolean(L, !luat_camera_capture(id, quality, save_path));
    } else {
    	luat_zbuff_t *buff = luaL_checkudata(L, 2, LUAT_ZBUFF_TYPE);
    	lua_pushboolean(L, !luat_camera_capture_in_ram(id, quality, buff));
    }
    return 1;
}

/**
camera输出视频流到USB，即将废弃，不要使用
@api camera.video(id, w, h, out_path)
@int camera id,例如0
@int 宽度
@int 高度
@int 输出路径，目前只能用虚拟串口0
@return boolean 成功返回true,否则返回false
@usage
camera.video(0, 320, 240, uart.VUART_0)
*/
static int l_camera_video(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    int w = luaL_optinteger(L, 2, 320);
    int h = luaL_optinteger(L, 3, 240);
    int param = luaL_optinteger(L, 4, LUAT_VUART_ID_0);
    lua_pushboolean(L, !luat_camera_video(id, w, h, param));
    return 1;
}


/**
启动camera输出原始数据到用户的zbuff缓存区，输出1fps后会停止，并通过camera.on设置的回调函数回调接收到的长度，如果需要再次输出，请调用camera.getRaw
@api camera.startRaw(id, w, h, buff)
@int camera id,例如0
@int 宽度
@int 高度
@zbuff 用于存放数据的缓存区，大小必须不小于w X h X 2 byte
@return boolean 成功返回true,否则返回false
@usage
camera.startRaw(0, 320, 240, buff)
*/
static int l_camera_start_raw(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    int w = luaL_optinteger(L, 2, 320);
    int h = luaL_optinteger(L, 3, 240);
    luat_zbuff_t *buff = luaL_checkudata(L, 4, LUAT_ZBUFF_TYPE);
    lua_pushboolean(L, !luat_camera_get_raw_start(id, w, h, buff->addr, buff->len));
    return 1;
}

/**
再次启动camera输出原始数据到用户的zbuff缓存区，输出1fps后会停止，并通过camera.on设置的回调函数回调接收到的长度，如果需要再次输出，请继续调用本API
@api camera.getRaw(id)
@int camera id,例如0
@return boolean 成功返回true,否则返回false
@usage
camera.getRaw(0)
*/
static int l_camera_get_raw(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    lua_pushboolean(L, !luat_camera_get_raw_again(id));
    return 1;
}

/**
启停camera预览功能，直接输出到LCD上，只有硬件支持的SOC可以运行，启动预览前必须调用lcd.int等api初始化LCD，预览时自动选择已经初始化过的lcd。
@api camera.preview(id, onoff)
@int camera id,例如0
@boolean true开启，false停止
@return boolean 成功返回true,否则返回false
@usage
camera.preview(1, true)
*/
static int l_camera_preview(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    uint8_t onoff = lua_toboolean(L, 2);
    lua_pushboolean(L, !luat_camera_preview(id, onoff));
    return 1;
}


/**
配置摄像头参数
@api camera.config(id, key, value)
@int camera id,例如0
@int 配置项的id
@int 配置项的值
@return nil 当前无返回值
@usage
-- 本函数于 2025.3.17 新增, 当前仅Air8101可用
camera.config(0, camera.CONF_H264_QP_INIT, 16)
camera.config(0, camera.CONF_H264_QP_I_MAX, 16)
camera.config(0, camera.CONF_H264_QP_P_MAX, 8)
camera.config(0, camera.CONF_H264_IMB_BITS, 3)
camera.config(0, camera.CONF_H264_PMB_BITS, 1)
*/
static int l_camera_config(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    int key = luaL_checkinteger(L, 2);
    int value = luaL_checkinteger(L, 3);
    int ret = luat_camera_config(id, key, value);
    lua_pushinteger(L, ret);
    return 1;
}

/**
对于无法用GPIO控制camera pwdn脚的平台，手动控制camera pwdn脚拉高或者拉低,2025/9/6启用
@api camera.pwdn_pin(id, level)
@int camera id,例如0
@int pwdn脚电平，1高电平，0低电平
@return nil
@usage
-- camera pwdn脚低电平
camera.pwdn_pin(camera_id, 0)
*/
static int l_camera_set_pwdn_pin(lua_State* L) {
	luat_camera_pwdn_pin(luaL_checkinteger(L, 1), luaL_optinteger(L, 2, 0));
    return 0;
}

/**
对于无法用GPIO控制camera reset脚的平台，手动控制camera reset脚拉高或者拉低,2025/9/6启用
@api camera.reset_pin(level)
@int camera id,例如0
@int reset脚电平，1高电平，0低电平
@return nil
@usage
-- camera reset脚高电平
camera.reset_pin(camera_id, 1)
*/
static int l_camera_set_reset_pin(lua_State* L) {
	luat_camera_reset_pin(luaL_checkinteger(L, 1), luaL_optinteger(L, 2, 1));
    return 0;
}

/**
camera输出数据流
@api camera.stream(id, app_id, jump_frame_cnt, min_data_len, frame_callback_enable, scan_enable)
@int camera id
@int app_id 如果是usb摄像头，则输入usb应用id，其他留空
@int 跳帧，针对USB摄像头，跳过N帧后上报，一般情况正常传输是摄像头最高帧率，如果脚本处理不过来，可以跳过N帧上报，默认是0，即不跳
@int 图像数据最小长度，针对USB摄像头ISO传输可能漏数据的情况，只有大于最小长度的图像帧会上报，默认是1KB
@boolean 是否开启帧数据回调，默认开启，false不开启，true开启
@boolean 是否开启扫码功能，默认不开启，false不开启，true开启
@int 扫码功能时解码器组合，见"SCAN_FMT_XXX",默认为SCAN_FMT_ALL，解码器在明确知道哪些码不用的情况下可以组合使用，减少解码时间
@return boolean 成功返回true,否则返回false
@usage
camera.stream(camera.USB, app_id)       --默认不跳帧
camera.stream(camera.USB, app_id, 1)    --跳过1帧上报
camera.stream(camera.USB, app_id, nil, nil, false, true)    --关闭帧数据回调，开启扫码功能
*/
static int l_camera_stream(lua_State *L) {
	int camera_id = luaL_checkinteger(L, 1);
    int app_id = luaL_optinteger(L, 2, -1);
    uint8_t jump_frame_cnt = luaL_optinteger(L, 3, 0);
    uint32_t min_data_len = luaL_optinteger(L, 4, 1*1024);
    uint8_t frame_callback_enable = 1;
    uint8_t scan_enable = 0;
    if (lua_isboolean(L, 5)) {
        frame_callback_enable = lua_toboolean(L, 5);
    }
    if (lua_isboolean(L, 6)) {
        scan_enable = lua_toboolean(L, 6);
    }
    uint32_t decode_type = luaL_optinteger(L, 7, LUAT_CAMERA_SCAN_CODE_ALL);
    uint8_t usb_mode = 0;
    if (camera_id >= LUAT_CAMERA_TYPE_USB)
    {
        camera_id = MAX_DEVICE_COUNT + camera_id - LUAT_CAMERA_TYPE_USB;
        usb_mode = 1;
    }

    if (usb_mode)
    {
    	luat_usb_camera_stream_set_jump_frame_cnt(app_id, jump_frame_cnt);
    	luat_usb_camera_stream_set_min_data_len(app_id, min_data_len);
        luat_camera_scan(camera_id, decode_type, scan_enable);
        luat_camera_frame_callback_on_off(camera_id, frame_callback_enable);
        lua_pushboolean(L, !luat_camera_start(app_id));

    }
    else
    {
#ifdef LUAT_USE_CAMERA_SCAN
    	luat_camera_scan(camera_id, decode_type, scan_enable);
#endif
    	lua_pushboolean(L, !luat_camera_start(camera_id));
    }
    return 1;
}

/**
配置camera输出数据流到用户指定的zbuff缓存区，需要输入2~3个zbuff，并通过camera.on设置的回调函数返回具体哪一个zbuff有数据 2026/4/5启用
@api camera.cache(id, app_id, buff0, buff1, buff2)
@id camera id
@app_id 如果是usb摄像头，则输入usb应用id，其他留空
@userdata zbuff0
@userdata zbuff1
@userdata zbuff2
@return boolean 成功返回true,否则返回false
@usage
buff0 = zbuff.create(1024*768*2)
buff1 = zbuff.create(1024*768*2)
buff2 = zbuff.create(1024*768*2)	--可以去掉，最少需要2个缓存
camera.cache(camera.USB, app_id, buff0, buff1, buff2)
*/
static int l_camera_cache(lua_State *L) {
	int camera_id = luaL_checkinteger(L, 1);
    int app_id = luaL_optinteger(L, 2, -1);
    uint8_t usb_mode = 0;
    if (camera_id >= LUAT_CAMERA_TYPE_USB)
    {
        camera_id = MAX_DEVICE_COUNT + camera_id - LUAT_CAMERA_TYPE_USB;
        usb_mode = 1;
    }
    luat_zbuff_t *zbuff[3] = {NULL, NULL, NULL};
    uint8_t *cache[3] = {NULL, NULL, NULL};
    uint8_t zbuff_num = 2;
    uint32_t max_size = 0;
    zbuff[0] = luaL_checkudata(L, 3, LUAT_ZBUFF_TYPE);
    cache[0] = zbuff[0]->addr;
    max_size = zbuff[0]->len;

    zbuff[1] = luaL_checkudata(L, 4, LUAT_ZBUFF_TYPE);
    cache[1] = zbuff[1]->addr;
    max_size = (max_size > zbuff[1]->len)?zbuff[1]->len:max_size;

    zbuff[2] = luaL_testudata(L, 5, LUAT_ZBUFF_TYPE);
    if (zbuff[2])
    {
    	cache[2] = zbuff[2]->addr;
    	max_size = (max_size > zbuff[2]->len)?zbuff[2]->len:max_size;
    	zbuff_num = 3;
    }
    if (usb_mode)
    {
        if (!luat_camera_set_cache(app_id, cache, zbuff_num, max_size))
        {
        	memcpy(camera_cbs[camera_id].zbuff, zbuff, 3 * sizeof(luat_zbuff_t *));
        	lua_pushboolean(L, 1);
        }
        else
        {
        	lua_pushboolean(L, 0);
        }
    }
    else
    {
        if (!luat_camera_set_cache(camera_id, cache, zbuff_num, max_size))
        {
        	memcpy(camera_cbs[camera_id].zbuff, zbuff, 3 * sizeof(luat_zbuff_t *));
        	lua_pushboolean(L, 1);
        }
        else
        {
        	lua_pushboolean(L, 0);
        }
    }
    return 1;
}

/**
获取USB摄像头图像参数，根据不同的配置项的id和参数值组合，有不同的返回值组合
@api camera.get_usb_config(app_id, key, param1, param2)
@int app_id usb应用id
@int 配置项的id，目前只有camera.CONF_UVC_FORMAT,camera.CONF_UVC_RESOLUTION
@int 参数1
@int 参数2
@return boolean 成功返回true,否则返回false
@return int value1
@return int value2
@return int value3
@usage
-- 本函数于 2026.4.5 新增, 当前仅Air1601可用
--配置项的id和参数值组合，及返回如下，第一个返回值固定是成功、失败，不再表述，从第二个返回值开始描述
--1、查询USB摄像头数据流有多少种类型
--通常返回1~3, value2和value3是nil
result,value1 = camera.get_usb_config(id, camera.CONF_UVC_FORMAT)
--2、查询USB摄像头某种数据流有多少种图像类型，param1在1~组合1的返回值里选
--通常返回数据流类型(0 原始图像，1 mjpg，2 h264), 图像类型数量1~12, value3是nil
result,value1,value2 = camera.get_usb_config(id, camera.CONF_UVC_FORMAT, 1)	--数据流1的数据流类型，及包含的图像类型数量
--3、查询USB摄像头某种数据流下某种图像类型的具体参数，param1选0~2(0 原始图像，1 mjpg，2 h264), param2在1~组合2的返回值图像类型数量里选
--返回值分别为帧率，图像宽，图像高
result,fps,w,h = camera.get_usb_config(id, camera.CONF_UVC_RESOLUTION, 1, 3)	--数据流1第4种图像类型的具体值
-- 打印所有支持的数据类型
local res, format_num, format_index, frame_num, frame_index, type, fps, w, h
res, format_num= camera.get_usb_config(camera_id, camera.CONF_UVC_FORMAT)
log.info("总共有", format_num, "种数据流格式")
for format_index = 1, format_num, 1 do
	res, type, frame_num = camera.get_usb_config(camera_id, camera.CONF_UVC_FORMAT, format_index)
	log.info("数据流序号", format_index, "数据流格式", type, "总共有", frame_num, "图像格式")
	for frame_index = 1, frame_num, 1 do
		res, fps, w, h = camera.get_usb_config(camera_id, camera.CONF_UVC_RESOLUTION, format_index, frame_index)
		log.info("图像格式序号", frame_index, "图像格式", type, "帧率", fps, "图像宽度", w, "图像高度", h)
	end
end
*/
static int l_camera_get_usb_config(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    int key = luaL_checkinteger(L, 2);
    int param1 = luaL_optinteger(L, 3, -1);
    int param2 = luaL_optinteger(L, 4, -1);
    int ret = -1;
    uint8_t _num, format_type, fps;
    uint16_t w, h;
    int value[3] = {-1,-1,-1};
    switch (key)
    {
    case LUAT_CAMERA_CONF_UVC_FORMAT:
    	if (param1 < 0)
    	{
    		ret = luat_usb_camera_stream_get_config_format_num(id, &_num);
    		if (!ret)
    		{
    			value[0] = _num;
    		}
    	}
    	else
    	{
    		ret = luat_usb_camera_stream_get_config_resolution_num(id, param1, &format_type, &_num);
    		if (!ret)
    		{
    			value[0] = format_type;
    			value[1] = _num;
    		}
    	}
    	break;
    case LUAT_CAMERA_CONF_UVC_RESOLUTION:
    	if ((param1 < 0) || (param2 < 0))
    	{
    		goto DONE;
    	}
		ret = luat_usb_camera_stream_get_config_info(id, param1, param2, &fps, &w, &h);
		if (!ret)
		{
			value[0] = fps;
			value[1] = w;
			value[2] = h;
		}
    	break;
    default:
    	break;
    }

DONE:
    lua_pushboolean(L, !ret);
    for(uint8_t i = 0; i < 3; i++)
    {
    	if (value[i] >= 0)
    	{
    		lua_pushinteger(L, value[i]);
    	}
    	else
    	{
    		lua_pushnil(L);
    	}
    }
    return 4;
}

/**
配置USB摄像头图像参数，根据不同的配置项的id和参数值组合，有不同的设置效果
@api camera.set_usb_config(app_id, key, param1, param2, param3)
@int app_id usb应用id
@int 配置项的id，目前只有camera.CONF_UVC_RESOLUTION
@int 参数1
@int 参数2
@int 参数3
@return boolean 成功返回true,否则返回false
@usage
-- 本函数于 2026.4.5 新增, 当前仅Air1601可用
--配置项的id和参数值组合如下
--1、设置USB摄像头使用的数据流和图像类型序号
result = camera.set_usb_config(id, camera.CONF_UVC_RESOLUTION, 1, 5)--配置USB摄像头使用数据流1下第6种图像类型
--2、设置USB摄像头使用的数据流类型，宽度，高度。注意，如果摄像头不支持，则启动会失败，建议先用get_usb_config查询一下
result = camera.set_usb_config(id, camera.CONF_UVC_RESOLUTION, camera.FORMAT_MJPG, 1024, 768)--配置USB摄像头使用mjpg方式，宽度1024，高度768
*/
static int l_camera_set_usb_config(lua_State *L) {
    int id = luaL_checkinteger(L, 1);
    int key = luaL_checkinteger(L, 2);
    int param1 = luaL_optinteger(L, 3, -1);
    int param2 = luaL_optinteger(L, 4, -1);
    int param3 = luaL_optinteger(L, 5, -1);
    int ret = -1;
    switch (key)
    {
    case LUAT_CAMERA_CONF_UVC_RESOLUTION:
    	if ((param1 < 0) || (param2 < 0))
    	{
    		break;
    	}
    	if (param3 < 0)
    	{
    		ret = luat_usb_camera_stream_set_config_by_index(id, param1, param2);
    	}
    	else
    	{
    		ret = luat_usb_camera_stream_set_config(id, param1, param2, param3);
    	}
    	break;
    }
    lua_pushboolean(L, !ret);
    return 1;
}

#if defined(LUAT_USE_UTEST) && defined(LUAT_USE_CAMERA_SCAN)
/**
对内存中的图像像素执行一次扫码解码（PC模拟器utest专用，需LUAT_USE_UTEST=y且启用camera scan的构建）
@api camera.utest_qr_decode(data, w, h, fmt, decode_type)
@string/userdata 像素数据，string 或 zbuff
@int 图像宽
@int 图像高
@int 像素格式，0=RGB565小端，1=8bit灰度，默认0
@int 码制组合，见 SCAN_FMT 相关常量，默认全部码制
@return string 解码成功返回内容字符串，未命中或失败返回nil
@usage
local frame = videoplayer.read_frame(player)
local str = camera.utest_qr_decode(frame.data, frame.width, frame.height)
*/
static int l_camera_utest_qr_decode(lua_State *L) {
    size_t data_len = 0;
    const char *data = NULL;
    luat_zbuff_t *zbuff = luaL_testudata(L, 1, LUAT_ZBUFF_TYPE);
    if (zbuff) {
        data = (const char *)zbuff->addr;
        data_len = zbuff->used ? zbuff->used : zbuff->len;
    } else {
        data = luaL_checklstring(L, 1, &data_len);
    }
    int w = luaL_checkinteger(L, 2);
    int h = luaL_checkinteger(L, 3);
    int fmt = luaL_optinteger(L, 4, 0);
    uint32_t decode_type = luaL_optinteger(L, 5, LUAT_CAMERA_SCAN_CODE_ALL);
    size_t need = (fmt == 1) ? ((size_t)w * h) : ((size_t)w * h * 2);
    if (w <= 0 || h <= 0 || data_len < need) {
        lua_pushnil(L);
        return 1;
    }
    size_t out_len = 4096;
    char *out = (char *)luat_heap_malloc(out_len);
    if (!out) {
        lua_pushnil(L);
        return 1;
    }
    int r = luat_camera_utest_decode((const uint8_t *)data, fmt, w, h, decode_type, out, out_len);
    if (r > 0) {
        lua_pushlstring(L, out, r);
    } else {
        lua_pushnil(L);
    }
    luat_heap_free(out);
    return 1;
}
#endif

/**
USB摄像头标准控制界面读取CT/PU参数 --本函数于 2026.10.23 新增, 当前仅Air1601可用
@api camera.ctrl_plane_get(app_id, param)
@int app_id usb应用id
@int param 参数名称，必须用camera.UVC_CT_XXX和camera.UVC_PU_XXX定义的常量
@return boolean 该项参数成功被读取返回true,无法读取返回false
@return boolean 该项参数是否可以读取 true是
@return boolean 该项参数是否可以写入 true是
@return boolean 该项参数当前是否会被自动模式锁定无法写入 true是，在写入前需要将对应的自动模式关闭
@return boolean 该项参数是否是取值范围 true是，只有是的情况下后续最大值，最小值和步进值才有意义
@return int 当前值
@return int 默认值
@return int 最小值
@return int 最大值
@return int 步进值
*/
static int l_camera_uvc_ctrl_plane_get(lua_State *L)
{
    luat_uvc_ctrl_param_t def_param = {0};
    luat_uvc_ctrl_param_t *param = luat_usb_camera_ctrl_plane_get(luaL_checkinteger(L, 1), luaL_checkinteger(L, 2));
    if (!param) {
        param = &def_param;
    }
    lua_pushboolean(L, param->state);
    lua_pushboolean(L, param->state & LUAT_UVC_CTRL_CAP_GET);
    lua_pushboolean(L, param->state & LUAT_UVC_CTRL_CAP_SET);
    lua_pushboolean(L, param->state & LUAT_UVC_CTRL_CAP_DISABLED_AUTO);
    lua_pushboolean(L, (param->flag & _F_RANGE) && (!(param->flag & _F_COMPOSITE)));
    lua_pushinteger(L, param->cur);
    lua_pushinteger(L, param->def);
    lua_pushinteger(L, param->min);
    lua_pushinteger(L, param->max);
    lua_pushinteger(L, param->res);
    return 10;
}

/**
USB摄像头标准控制界面写入CT/PU参数 --本函数于 2026.10.23 新增, 当前仅Air1601可用
@api camera.ctrl_plane_set(app_id, param, value)
@int app_id usb应用id
@int param 参数，必须用camera.UVC_CT_XXX和camera.UVC_PU_XXX定义的常量
@int value 参数值
@return boolean true成功 false失败
*/
static int l_camera_uvc_ctrl_plane_set(lua_State *L)
{
    int ret = luat_usb_camera_ctrl_plane_set(luaL_checkinteger(L, 1), luaL_checkinteger(L, 2), luaL_checkinteger(L, 3));
    lua_pushboolean(L, !ret);
    return 1;
}

/**
USB摄像头标准控制界面刷新全部参数，一般不需要调用，除非出现摄像头识别阶段出错无法读取全部有效数据的情况，才使用 --本函数于 2026.10.23 新增, 当前仅Air1601可用
@api camera.ctrl_plane_refresh(app_id)
@int app_id usb应用id
@return nil
*/
static int l_camera_uvc_ctrl_plane_refresh(lua_State *L)
{
    luat_usb_camera_ctrl_plane_get_all_info(luaL_checkinteger(L, 1));
    return 0;
}

#include "rotable2.h"
static const rotable_Reg_t reg_camera[] =
{
    { "init" ,       ROREG_FUNC(l_camera_init )},
    { "start" ,      ROREG_FUNC(l_camera_start )},
	{ "preview",     ROREG_FUNC(l_camera_preview)},
    { "stop" ,       ROREG_FUNC(l_camera_stop)},
    { "capture",     ROREG_FUNC(l_camera_capture)},
	{ "video",       ROREG_FUNC(l_camera_video)},
	{ "startRaw",    ROREG_FUNC(l_camera_start_raw)},
	{ "getRaw",      ROREG_FUNC(l_camera_get_raw)},
	{ "close",		 ROREG_FUNC(l_camera_close)},
    { "on",          ROREG_FUNC(l_camera_on)},
    { "config",      ROREG_FUNC(l_camera_config)},
    { "pwdn_pin",      ROREG_FUNC(l_camera_set_pwdn_pin)},
    { "reset_pin",      ROREG_FUNC(l_camera_set_reset_pin)},
	{ "get_usb_config",		 ROREG_FUNC(l_camera_get_usb_config)},
	{ "set_usb_config",		 ROREG_FUNC(l_camera_set_usb_config)},
	{ "cache",		 ROREG_FUNC(l_camera_cache)},
	{ "stream",		 ROREG_FUNC(l_camera_stream)},
    { "ctrl_plane_get", ROREG_FUNC(l_camera_uvc_ctrl_plane_get)},
    { "ctrl_plane_set", ROREG_FUNC(l_camera_uvc_ctrl_plane_set)},
    { "ctrl_plane_refresh", ROREG_FUNC(l_camera_uvc_ctrl_plane_refresh)},
#if defined(LUAT_USE_UTEST) && defined(LUAT_USE_CAMERA_SCAN)
	{ "utest_qr_decode", ROREG_FUNC(l_camera_utest_qr_decode)},
#endif
    //@const AUTO number 摄像头工作在自动模式
	{ "AUTO",        ROREG_INT(LUAT_CAMERA_MODE_AUTO)},
    //@const SCAN number 摄像头工作在扫码模式，只输出Y分量
	{ "SCAN",        ROREG_INT(LUAT_CAMERA_MODE_SCAN)},
    //@const USB number 摄像头类型，USB
    { "USB",         ROREG_INT(LUAT_CAMERA_TYPE_USB)},
    //@const DVP number 摄像头类型，DVP
    { "DVP",         ROREG_INT(LUAT_CAMERA_TYPE_DVP)},
    //@const ROTATE_0 number 摄像头预览，画面不旋转
    { "ROTATE_0",    ROREG_INT(LUAT_CAMERA_PREVIEW_ROTATE_0)},
    //@const ROTATE_90 number 摄像头预览，画面旋转90度
    { "ROTATE_90",   ROREG_INT(LUAT_CAMERA_PREVIEW_ROTATE_90)},
    //@const ROTATE_180 number 摄像头预览，画面旋转180度
    { "ROTATE_180",  ROREG_INT(LUAT_CAMERA_PREVIEW_ROTATE_180)},
    //@const ROTATE_270 number 摄像头预览，画面旋转270度
    { "ROTATE_270",  ROREG_INT(LUAT_CAMERA_PREVIEW_ROTATE_270)},

    //@const CONF_H264_QP_INIT number H264编码器初始化QP值
    { "CONF_H264_QP_INIT",          ROREG_INT(LUAT_CAMERA_CONF_H264_QP_INIT)},
    //@const CONF_H264_QP_I_MAX number H264编码器I的最大QP值
    { "CONF_H264_QP_I_MAX",         ROREG_INT(LUAT_CAMERA_CONF_H264_QP_I_MAX)},
    //@const CONF_H264_QP_P_MAX number H264编码器P的最大QP值
    { "CONF_H264_QP_P_MAX",         ROREG_INT(LUAT_CAMERA_CONF_H264_QP_P_MAX)},
    //@const CONF_H264_IMB_BITS number H264编码器IMB_BITS值
    { "CONF_H264_IMB_BITS",         ROREG_INT(LUAT_CAMERA_CONF_H264_IMB_BITS)},
    //@const CONF_H264_PMB_BITS number H264编码器PMB_BITS值
    { "CONF_H264_PMB_BITS",         ROREG_INT(LUAT_CAMERA_CONF_H264_PMB_BITS)},
    //@const CONF_H264_PFRAME_NUMS number H264编码器P帧数量
    { "CONF_H264_PFRAME_NUMS",      ROREG_INT(LUAT_CAMERA_CONF_H264_PFRAME_NUMS)},
    //@const CONF_H264_APPLY number 立即应用H264编码器设置
    { "CONF_H264_APPLY",            ROREG_INT(LUAT_CAMERA_CONF_H264_APPLY)},
    //@const CONF_PREVIEW_ENABLE number 是否启动摄像头预览功能，默认开启
    { "CONF_PREVIEW_ENABLE",        ROREG_INT(LUAT_CAMERA_CONF_PREVIEW_ENABLE)},
    //@const CONF_PREVIEW_ROTATE number 摄像头预览画面的旋转角度
    { "CONF_PREVIEW_ROTATE",        ROREG_INT(LUAT_CAMERA_CONF_PREVIEW_ROTATE)},

    //@const CONF_UVC_FPS number 设置USB摄像头的帧率
    { "CONF_UVC_FPS",               ROREG_INT(LUAT_CAMERA_CONF_UVC_FPS)},
    //@const CONF_LOG_LEVEL number 设置摄像头日志级别
    { "CONF_LOG_LEVEL",             ROREG_INT(LUAT_CAMERA_CONF_LOG_LEVEL)},

    //@const CONF_UVC_FORMAT number USB摄像头数据流类型
    { "CONF_UVC_FORMAT",               ROREG_INT(LUAT_CAMERA_CONF_UVC_FORMAT)},
    //@const CONF_UVC_RESOLUTION number USB摄像头的数据流中具体数据信息，包括图像大小和帧率
    { "CONF_UVC_RESOLUTION",               ROREG_INT(LUAT_CAMERA_CONF_UVC_RESOLUTION)},

    //@const UVC_CT_SCANNING_MODE number USB摄像头的扫描模式：0=隔行 1=逐行
    { "UVC_CT_SCANNING_MODE",       ROREG_INT(LUAT_UVC_CT_SCANNING_MODE_CONTROL)},
    //@const UVC_CT_AE_MODE number USB摄像头的自动曝光模式：1=手动 2=自动 4=快门优先(曝光时间手动) 8=光圈优先(光圈手动) 的组合位图
    { "UVC_CT_AE_MODE",       ROREG_INT(LUAT_UVC_CT_AE_MODE_CONTROL)},
    //@const UVC_CT_AE_PRIORITY number USB摄像头的自动曝光优先级：0=保帧率 1=允许降帧换曝光
    { "UVC_CT_AE_PRIORITY",       ROREG_INT(LUAT_UVC_CT_AE_PRIORITY_CONTROL)},
    //@const UVC_CT_EXPOSURE_ABSOLUTE number USB摄像头的绝对曝光时间，单位100us
    { "UVC_CT_EXPOSURE_ABSOLUTE",       ROREG_INT(LUAT_UVC_CT_EXPOSURE_TIME_ABSOLUTE_CONTROL)},
    //@const UVC_CT_EXPOSURE_RELATIVE number USB摄像头的相对曝光时间：-1/0/1档，写0回到默认值
    { "UVC_CT_EXPOSURE_RELATIVE",       ROREG_INT(LUAT_UVC_CT_EXPOSURE_TIME_RELATIVE_CONTROL)},
    //@const UVC_CT_FOCUS_ABSOLUTE number USB摄像头的绝对对焦位置，单位mm，值越小越近
    { "UVC_CT_FOCUS_ABSOLUTE",       ROREG_INT(LUAT_UVC_CT_FOCUS_ABSOLUTE_CONTROL)},
    //@const UVC_CT_FOCUS_RELATIVE number USB摄像头的相对对焦：复合参数，方向+速度，方向写0才停止
    { "UVC_CT_FOCUS_RELATIVE",       ROREG_INT(LUAT_UVC_CT_FOCUS_RELATIVE_CONTROL)},
    //@const UVC_CT_FOCUS_AUTO number USB摄像头的自动对焦开关：1=自动 0=手动
    { "UVC_CT_FOCUS_AUTO",       ROREG_INT(LUAT_UVC_CT_FOCUS_AUTO_CONTROL)},
    //@const UVC_CT_IRIS_ABSOLUTE number USB摄像头的绝对光圈，值为光圈F值x100，f/2.8=280
    { "UVC_CT_IRIS_ABSOLUTE",       ROREG_INT(LUAT_UVC_CT_IRIS_ABSOLUTE_CONTROL)},
    //@const UVC_CT_IRIS_RELATIVE number USB摄像头的相对光圈：-1/0/1档
    { "UVC_CT_IRIS_RELATIVE",       ROREG_INT(LUAT_UVC_CT_IRIS_RELATIVE_CONTROL)},
    //@const UVC_CT_ZOOM_ABSOLUTE number USB摄像头的绝对变焦，单位mm(物方焦距)
    { "UVC_CT_ZOOM_ABSOLUTE",       ROREG_INT(LUAT_UVC_CT_ZOOM_ABSOLUTE_CONTROL)},
    //@const UVC_CT_ZOOM_RELATIVE number USB摄像头的相对变焦：复合参数，方向+数字变焦开关+速度
    { "UVC_CT_ZOOM_RELATIVE",       ROREG_INT(LUAT_UVC_CT_ZOOM_RELATIVE_CONTROL)},
    //@const UVC_CT_PANTILT_ABSOLUTE number USB摄像头的绝对云台：Pan/Tilt各4字节，单位弧秒
    { "UVC_CT_PANTILT_ABSOLUTE",       ROREG_INT(LUAT_UVC_CT_PANTILT_ABSOLUTE_CONTROL)},
    //@const UVC_CT_PANTILT_RELATIVE number USB摄像头的相对云台：Pan/Tilt各{方向,速度}
    { "UVC_CT_PANTILT_RELATIVE",       ROREG_INT(LUAT_UVC_CT_PANTILT_RELATIVE_CONTROL)},
    //@const UVC_CT_ROLL_ABSOLUTE number USB摄像头的绝对旋转角度，单位度，范围-180~180
    { "UVC_CT_ROLL_ABSOLUTE",       ROREG_INT(LUAT_UVC_CT_ROLL_ABSOLUTE_CONTROL)},
    //@const UVC_CT_ROLL_RELATIVE number USB摄像头的相对旋转：复合参数，方向+速度
    { "UVC_CT_ROLL_RELATIVE",       ROREG_INT(LUAT_UVC_CT_ROLL_RELATIVE_CONTROL)},
    //@const UVC_CT_PRIVACY number USB摄像头的隐私遮挡开关：1=遮挡不出图 0=正常
    { "UVC_CT_PRIVACY",       ROREG_INT(LUAT_UVC_CT_PRIVACY_CONTROL)},
    //@const UVC_CT_FOCUS_SIMPLE number USB摄像头的简易对焦(UVC1.5)：0=全范围 1=微距 2=人物 3=风景
    { "UVC_CT_FOCUS_SIMPLE",       ROREG_INT(LUAT_UVC_CT_FOCUS_SIMPLE_CONTROL)},
    //@const UVC_CT_WINDOW number USB摄像头的数字窗口(UVC1.5)：top/left/bottom/right/steps/step_units共12字节复合参数
    { "UVC_CT_WINDOW",       ROREG_INT(LUAT_UVC_CT_WINDOW_CONTROL)},
    //@const UVC_CT_ROI number USB摄像头的感兴趣区域(ROI)：AE/AF生效的矩形区域，10字节复合参数
    { "UVC_CT_ROI",       ROREG_INT(LUAT_UVC_CT_REGION_OF_INTEREST_CONTROL)},

    //@const UVC_PU_BACKLIGHT number USB摄像头的背光补偿：逆光下提升暗部亮度
    { "UVC_PU_BACKLIGHT",       ROREG_INT(LUAT_UVC_PU_BACKLIGHT_COMPENSATION_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_BRIGHTNESS number USB摄像头的亮度，有符号相对值
    { "UVC_PU_BRIGHTNESS",       ROREG_INT(LUAT_UVC_PU_BRIGHTNESS_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_CONTRAST number USB摄像头的对比度：明暗反差
    { "UVC_PU_CONTRAST",       ROREG_INT(LUAT_UVC_PU_CONTRAST_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_GAIN number USB摄像头的增益：图像信号放大倍数
    { "UVC_PU_GAIN",       ROREG_INT(LUAT_UVC_PU_GAIN_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_POWER_LINE_FREQUENCY number USB摄像头的工频抗闪烁：0=禁用 1=50Hz 2=60Hz 3=自动
    { "UVC_PU_POWER_LINE_FREQUENCY",       ROREG_INT(LUAT_UVC_PU_POWER_LINE_FREQUENCY_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_HUE number USB摄像头的色相，单位度x100
    { "UVC_PU_HUE",       ROREG_INT(LUAT_UVC_PU_HUE_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_SATURATION number USB摄像头的饱和度：色彩浓淡
    { "UVC_PU_SATURATION",       ROREG_INT(LUAT_UVC_PU_SATURATION_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_SHARPNESS number USB摄像头的锐度：边缘增强强度
    { "UVC_PU_SHARPNESS",       ROREG_INT(LUAT_UVC_PU_SHARPNESS_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_GAMMA number USB摄像头的伽马校正，取值=gamma x100
    { "UVC_PU_GAMMA",       ROREG_INT(LUAT_UVC_PU_GAMMA_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_WB_TEMPERATURE number USB摄像头的白平衡色温，单位K
    { "UVC_PU_WB_TEMPERATURE",       ROREG_INT(LUAT_UVC_PU_WHITE_BALANCE_TEMPERATURE_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_WB_TEMPERATURE_AUTO number USB摄像头的自动白平衡(色温模式)开关：1=自动 0=手动
    { "UVC_PU_WB_TEMPERATURE_AUTO",       ROREG_INT(LUAT_UVC_PU_WHITE_BALANCE_TEMPERATURE_AUTO_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_WB_COMPONENT number USB摄像头的分量白平衡：Blue在前Red在后各2字节，共4字节复合参数
    { "UVC_PU_WB_COMPONENT",       ROREG_INT(LUAT_UVC_PU_WHITE_BALANCE_COMPONENT_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_WB_COMPONENT_AUTO number USB摄像头的自动白平衡(分量模式)开关：1=自动 0=手动
    { "UVC_PU_WB_COMPONENT_AUTO",       ROREG_INT(LUAT_UVC_PU_WHITE_BALANCE_COMPONENT_AUTO_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_DIGITAL_MULTIPLIER number USB摄像头的数字倍率，x100，已被规范标记废弃
    { "UVC_PU_DIGITAL_MULTIPLIER",       ROREG_INT(LUAT_UVC_PU_DIGITAL_MULTIPLIER_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_DIGITAL_MULTIPLIER_LIMIT number USB摄像头的数字倍率上限，已被规范标记废弃
    { "UVC_PU_DIGITAL_MULTIPLIER_LIMIT",       ROREG_INT(LUAT_UVC_PU_DIGITAL_MULTIPLIER_LIMIT_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_HUE_AUTO number USB摄像头的自动色相开关：1=自动 0=手动
    { "UVC_PU_HUE_AUTO",       ROREG_INT(LUAT_UVC_PU_HUE_AUTO_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_ANALOG_VIDEO_STANDARD number USB摄像头的模拟视频制式，只读，仅模拟输入设备有效
    { "UVC_PU_ANALOG_VIDEO_STANDARD",       ROREG_INT(LUAT_UVC_PU_ANALOG_VIDEO_STANDARD_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_ANALOG_LOCK_STATUS number USB摄像头的模拟信号锁定状态，只读
    { "UVC_PU_ANALOG_LOCK_STATUS",       ROREG_INT(LUAT_UVC_PU_ANALOG_LOCK_STATUS_CONTROL|LUAT_UVC_PU_MASK)},
    //@const UVC_PU_CONTRAST_AUTO number USB摄像头的对比度自动开关：1=自动 0=手动
    { "UVC_PU_CONTRAST_AUTO",       ROREG_INT(LUAT_UVC_PU_CONTRAST_AUTO_CONTROL|LUAT_UVC_PU_MASK)},
    //@const FORMAT_RAW number USB摄像头数据流类型无压缩原始图像
    { "FORMAT_RAW",               ROREG_INT(LUAT_CAMERA_UVC_FORMAT_RAW)},
    //@const FORMAT_MJPG number USB摄像头的数据流类型mjpg
    { "FORMAT_MJPG",               ROREG_INT(LUAT_CAMERA_UVC_FORMAT_MJPEG)},
    //@const FORMAT_H264 number USB摄像头的数据流类型H264
    { "FORMAT_H264",               ROREG_INT(LUAT_CAMERA_UVC_FORMAT_H264)},
    //@const SCAN_FMT_1D number 扫码格式1D条形码包括(CODABAR Code128 Code93 Code39 Code32 PZN ITF ITF-14 DATABAR EAN_UPC EAN13 EAN8 EAN5 EAN2 UPC ISBN BARCODE TELEPEN DX_FILM_EDGE)
    { "SCAN_FMT_1D",                  ROREG_INT(LUAT_CAMERA_SCAN_CODE_1D)},
    //@const SCAN_FMT_QR number 扫码格式QR Code 消费领域必备
    { "SCAN_FMT_QR",                  ROREG_INT(LUAT_CAMERA_SCAN_CODE_QR_CODE)},
    //@const SCAN_FMT_DM number 扫码格式Data Matrix 常用于电子元件、医疗器械、制造业零部件追踪
    { "SCAN_FMT_DM",                  ROREG_INT(LUAT_CAMERA_SCAN_CODE_DATA_MATRIX)},
    //@const SCAN_FMT_AZTEC number 扫码格式Aztec Code 常用于交通票务、航空登机牌。
    { "SCAN_FMT_AZTEC",                  ROREG_INT(LUAT_CAMERA_SCAN_CODE_AZTEC_CODE)},
    //@const SCAN_FMT_PDF417 number 扫码格式PDF417 常用于身份证、驾照、物流单据、美国邮政
    { "SCAN_FMT_PDF417",                  ROREG_INT(LUAT_CAMERA_SCAN_CODE_PDF417)},
    //@const SCAN_FMT_MAXICODE number 扫码格式MaxiCode 主要用于UPS快递包裹分拣
    { "SCAN_FMT_MAXICODE",                  ROREG_INT(LUAT_CAMERA_SCAN_CODE_MAXICODE)},
    //@const SCAN_FMT_ALL number 扫码格式所有类型
    { "SCAN_FMT_ALL",                  ROREG_INT(LUAT_CAMERA_SCAN_CODE_ALL)},
	{ NULL,          ROREG_INT(0)}
};

LUAMOD_API int luaopen_camera( lua_State *L ) {
    luat_newlib2(L, reg_camera);
    return 1;
}

//------------------------------------------------------
static int32_t l_camera_callback(lua_State *L, void* ptr) {
    rtos_msg_t *msg = (rtos_msg_t *)lua_topointer(L, -1);
    if (camera_idp) {
        if (msg->arg1 < 0) {
            lua_pushinteger(L, 0);
        } else {
            lua_pushinteger(L, msg->arg1);
        }
        luat_cbcwait(L, camera_idp, 1);
        camera_idp = 0;
    }
    return 0;
}

void luat_camera_async_init_result(int result) {
    rtos_msg_t msg = {0};
    msg.handler = l_camera_callback;
    msg.arg1 = result;
    luat_msgbus_put(&msg, 0);
}
