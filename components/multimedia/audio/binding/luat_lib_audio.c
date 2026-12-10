
/*
@module  audio
@summary 多媒体-音频
@version 1.0
@date    2022.03.11
@demo multimedia
@tag LUAT_USE_AUDIO_V2
*/


#include "lua.h"
#include "luat_audio_driver.h"
#include "luat_base.h"
#include <sys/types.h>
#ifdef LUAT_USE_AUDIO_V2
#include "luat_audio_data_codec.h"
#ifdef LUAT_USE_AUDIO_TTS_PCM
#include "luat_audio_tts_pcm.h"
#endif
#include "luat_audio_define.h"
#include "luat_audio_request.h"
#include "luat_audio_device.h"
#include "luat_malloc.h"
#include "luat_msgbus.h"
#include "luat_zbuff.h"
#include "luat_fs.h"
#include <stdint.h>
#include <stdlib.h>
#define LUAT_LOG_TAG "audio_v2"
#include "luat_log.h"
//#if 1
#include "luat_common_api.h"
#include "luat_audio_core.h"

#include "luat_mem.h"

#ifndef LUAT_AUDIO_REQUEST_MAX
#define LUAT_AUDIO_REQUEST_MAX 16
#endif
#ifndef LUAT_AUDIO_EXTERN_SOURCE_MAX
#define LUAT_AUDIO_EXTERN_SOURCE_MAX 2
#endif
#define LUAT_AUDIO_EXTERN_SOURCE_INDEX_FLAG 0x80

typedef struct {
    luat_llist_head node;
    union {
        char *record_file_path;  // 录音文件路径
        luat_zbuff_t *record_zbuff;  // 录音数据ZBuff
    };
    uint32_t record_timeout_or_callback_frame;  // 录音超时或回调帧数
    uint8_t self_index;
    uint8_t is_busy:1;
    uint8_t is_record_file:1;
    uint8_t is_record_finish:1;
    const luat_audio_speech_feeder_t *speech_feeder;
    void *speech_feeder_ctx;
    luat_audio_request_block_t request;
} l_audio_request_t;


typedef struct {
    luat_llist_head node;
    luat_audio_extern_source_t extern_source;  // 外部音频源
    uint8_t self_index;
    uint8_t is_busy:1;
    uint8_t is_decode_done:1;
} l_audio_extern_source_t;



typedef struct {
    uint64_t target_record_bytes;
    uint64_t total_record_bytes;
    luat_llist_head request_free_list;  // 空闲请求块列表
    luat_llist_head request_busy_list;  // 正在处理请求块列表
    luat_llist_head extern_source_free_list;  // 空闲外部音频源列表
    luat_llist_head extern_source_busy_list;  // 正在处理外部音频源列表
    l_audio_request_t request_table[LUAT_AUDIO_REQUEST_MAX];  // 请求块表
    l_audio_extern_source_t extern_source_table[LUAT_AUDIO_EXTERN_SOURCE_MAX];  // 外部音频源表
    luat_fifo_t *record_fifo;  // 录音数据FIFO
    uint8_t temp[LUAT_AUDIO_DATA_CACHE_LEN];
    int cb_ref; // 回调函数引用
    const luat_audio_speech_feeder_t *pending_speech_feeder;
    void *pending_speech_feeder_ctx;
    luat_audio_pcma_tap_t pcma_tap;
    void *pcma_tap_ctx;
} l_audio_ctrl_t;
static l_audio_ctrl_t _l_audio;

int luat_audio_prepare_speech_feeder(const luat_audio_speech_feeder_t *feeder, void *ctx)
{
    if (!feeder || !feeder->on_record || !feeder->on_need) {
        return -1;
    }
    _l_audio.pending_speech_feeder = feeder;
    _l_audio.pending_speech_feeder_ctx = ctx;
    return 0;
}

void luat_audio_cancel_speech_feeder(void)
{
    _l_audio.pending_speech_feeder = NULL;
    _l_audio.pending_speech_feeder_ctx = NULL;
}

int luat_audio_bind_speech_feeder(uint8_t request_index,
        const luat_audio_speech_feeder_t *feeder, void *ctx)
{
    if (request_index >= LUAT_AUDIO_REQUEST_MAX) {
        return -1;
    }
    if (!feeder || !feeder->on_record || !feeder->on_need) {
        return -1;
    }
    l_audio_request_t *l_req = &_l_audio.request_table[request_index];
    l_req->speech_feeder = feeder;
    l_req->speech_feeder_ctx = ctx;
    return 0;
}

void luat_audio_unbind_speech_feeder(uint8_t request_index)
{
    if (request_index >= LUAT_AUDIO_REQUEST_MAX) {
        return;
    }
    l_audio_request_t *l_req = &_l_audio.request_table[request_index];
    l_req->speech_feeder = NULL;
    l_req->speech_feeder_ctx = NULL;
}

int luat_audio_register_pcma_tap(luat_audio_pcma_tap_t cb, void *ctx)
{
    if (!cb) {
        return -1;
    }
    _l_audio.pcma_tap = cb;
    _l_audio.pcma_tap_ctx = ctx;
    return 0;
}

void luat_audio_unregister_pcma_tap(luat_audio_pcma_tap_t cb)
{
    if (_l_audio.pcma_tap == cb) {
        _l_audio.pcma_tap = NULL;
        _l_audio.pcma_tap_ctx = NULL;
    }
}


static int _l_audio_handler(lua_State *L, void* ptr) {
    (void)ptr;
    luat_data_union_t u_data;
    rtos_msg_t* msg = (rtos_msg_t*)lua_topointer(L, -1);
    u_data.u32 = msg->arg1;
    uint8_t no_callback = 0;
    if (u_data.u8[0] < LUAT_AUDIO_REQUEST_MAX) {
        l_audio_request_t *l_req = &_l_audio.request_table[u_data.u8[0]];
        switch (u_data.u8[1]) {
        case LUAT_AUDIO_REQUEST_EVENT_NEED_NEW_DATA:
            l_req->request.is_data_callback_stop = 0;
            break;
        case LUAT_AUDIO_REQUEST_EVENT_GET_NEW_DATA:
            if (l_req->request.driver_work_mode >= LUAT_AUDIO_DRIVER_MODE_RECORD) {
                _l_audio.total_record_bytes += msg->arg2;
                uint32_t read_size = 0;
                if (l_req->is_record_file) {
                    if (l_req->is_record_finish) {
                        luat_fifo_delete_all(_l_audio.record_fifo);
                        break;
                    }
                    FILE *fd = luat_fs_fopen(l_req->record_file_path, "a+");
                    if (!fd) {
                        LLOGE("open file %s failed", l_req->record_file_path);
                        luat_fifo_delete_all(_l_audio.record_fifo);
                        break;
                    }
                    for(;;) {
                        read_size = luat_fifo_read(_l_audio.record_fifo, _l_audio.temp, sizeof(_l_audio.temp));
                        if (read_size == 0) {
                            break;
                        }

                        luat_fs_fwrite(_l_audio.temp, read_size, 1, fd);
                        _l_audio.total_record_bytes += read_size;
                    }
                    luat_fs_fclose(fd);
                    LLOGC(luat_audio_debug_flag,"lua request %d record file write, total_record_bytes: %llu/%llu", u_data.u8[0], _l_audio.total_record_bytes, _l_audio.target_record_bytes);
                    if (_l_audio.total_record_bytes >= _l_audio.target_record_bytes) {
                        luat_audio_request_record_pause(&l_req->request, 1);
                        if (l_req->request.record_codec.opts->make_head) {
                            luat_buffer_t out_buffer;
                            out_buffer.data = _l_audio.temp;
                            out_buffer.pos = 0;
                            out_buffer.max_len = sizeof(_l_audio.temp);
                            l_req->request.record_codec.opts->make_head(&l_req->request.record_codec, _l_audio.total_record_bytes, &out_buffer);
                            fd = luat_fs_fopen(l_req->record_file_path, "rb+");
                            luat_fs_fseek(fd, 0, SEEK_SET);
                            luat_fs_fwrite(out_buffer.data, out_buffer.pos, 1, fd);
                            luat_fs_fclose(fd);
                        }
                        LLOGC(luat_audio_debug_flag,"lua request %d record end", u_data.u8[0]);
                        luat_audio_request_cancel(&l_req->request);
                        luat_heap_alloc(NULL, l_req->record_file_path, 0, 0);
                        l_req->record_file_path = NULL;
                        l_req->is_record_finish = 1;
                    }
                    no_callback = 1;
                } else {
                    for(;;) {
                        read_size = luat_fifo_read(_l_audio.record_fifo, _l_audio.temp, sizeof(_l_audio.temp));
                        if (read_size == 0) {
                            break;
                        }
                        if ((l_req->record_zbuff->used + read_size) > l_req->record_zbuff->len) {
                            if (__zbuff_resize(l_req->record_zbuff, (l_req->record_zbuff->used + read_size) * 2)) {
                                break;
                            }
                        }
                        memcpy(l_req->record_zbuff->addr + l_req->record_zbuff->used, _l_audio.temp, read_size);
                        l_req->record_zbuff->used += read_size;
                    }
                }
                break;
            }           
            break;
        case LUAT_AUDIO_REQUEST_EVENT_END:
            if (l_req->is_busy) {
                l_req->is_busy = 0;
                luat_llist_del(&l_req->node);
                luat_llist_add_tail(&l_req->node, &_l_audio.request_free_list);
            }
            l_req->speech_feeder = NULL;
            l_req->speech_feeder_ctx = NULL;
            LLOGC(luat_audio_debug_flag,"lua request %d end", u_data.u8[0]);
            break;
        case LUAT_AUDIO_REQUEST_EVENT_DRIVER_START:
            if (l_req->request.driver_work_mode == LUAT_AUDIO_DRIVER_MODE_RECORD) {
                luat_fifo_clear(_l_audio.record_fifo);
                if (l_req->is_record_file) {
                    _l_audio.total_record_bytes = 0;
                    _l_audio.target_record_bytes = l_req->record_timeout_or_callback_frame * l_req->request.record_codec.common_param.sample_rate * l_req->request.record_codec.common_param.data_align * l_req->request.record_codec.common_param.channel_nums;
                    LLOGC(luat_audio_debug_flag,"lua request %d record driver param %u-%u-%u, target record bytes %llu", l_req->self_index, l_req->request.data_channel->driver_ctrl->rx_param.sample_rate, l_req->request.data_channel->driver_ctrl->rx_param.data_align, l_req->request.data_channel->driver_ctrl->rx_param.channel_nums, _l_audio.target_record_bytes);
                    if (l_req->request.record_codec.opts->make_head) {
                        luat_buffer_t out_buffer;
                        out_buffer.data = _l_audio.temp;
                        out_buffer.pos = 0;
                        out_buffer.max_len = sizeof(_l_audio.temp);
                        l_req->request.record_codec.opts->make_head(&l_req->request.record_codec, 0, &out_buffer);
                        FILE *fd = luat_fs_fopen(l_req->record_file_path, "a+");
                        luat_fs_fwrite(out_buffer.data, out_buffer.pos, 1, fd);
                        luat_fs_fclose(fd);
                    }
                }
            }
            break;
        case LUAT_AUDIO_REQUEST_EVENT_EXTERNAL_SOURCE_DECODE_DONE:
            if (_l_audio.extern_source_table[u_data.u8[2]].is_busy) {
                _l_audio.extern_source_table[u_data.u8[2]].is_busy = 0;
                luat_llist_del(&_l_audio.extern_source_table[u_data.u8[2]].node);
                luat_llist_add_tail(&_l_audio.extern_source_table[u_data.u8[2]].node, &_l_audio.extern_source_free_list);
            }
            LLOGC(luat_audio_debug_flag,"lua extern source %d end", u_data.u8[2]);
            break;
        }
        if (_l_audio.cb_ref && !no_callback) {
            lua_geti(L, LUA_REGISTRYINDEX, _l_audio.cb_ref);
            if (lua_isfunction(L, -1)) {
                lua_pushinteger(L, u_data.u8[0]);
                lua_pushinteger(L, u_data.u8[1]);
                lua_pushinteger(L, msg->arg2);
                lua_call(L, 3, 0);
            }
        }
    } else {
        if (LUAT_AUDIO_DEVICE_EVENT_RX_DATA == u_data.u8[1]) {
            if (_l_audio.cb_ref) {
                lua_geti(L, LUA_REGISTRYINDEX, _l_audio.cb_ref);
                if (lua_isfunction(L, -1)) {
                    lua_pushinteger(L, u_data.u8[2]);
                    lua_pushinteger(L, u_data.u8[1]);
                    lua_pushlstring(L, msg->ptr, msg->arg2);
                    luat_heap_free(msg->ptr);
                    lua_call(L, 3, 0);
                }
            }       
        }
    }

    lua_pushinteger(L, 0);
    return 1;
}


static void _l_audio_request_callback(uint32_t event, uint8_t *data, uint32_t param, struct luat_audio_request_block *request_block) {
    l_audio_request_t *l_req = (l_audio_request_t *)(request_block->user_data);
    l_audio_extern_source_t *l_extern_source;
    luat_data_union_t u_data;
    u_data.u8[0] = l_req->self_index;
    u_data.u8[1] = event;

    switch(event) {
    case LUAT_AUDIO_REQUEST_EVENT_NEED_NEW_DATA:
        request_block->is_data_callback_stop = 1;
        break;
    case LUAT_AUDIO_REQUEST_EVENT_EXTERNAL_SOURCE_DECODE_DONE:
        l_extern_source = (l_audio_extern_source_t *)(data);
        u_data.u8[2] = l_extern_source->self_index;
        l_extern_source->is_decode_done = 1;
        break;
    }

    /* 注册了 feeder 的 speech：GET/NEED 由 audio task 直接喂数，不再投 Lua。
       tap 与 feeder 共用同一份录音 PCMA（对讲时复制到视频 PS）。 */
    if (request_block->driver_work_mode == LUAT_AUDIO_DRIVER_MODE_SPEECH &&
        l_req->speech_feeder) {
        if (event == LUAT_AUDIO_REQUEST_EVENT_GET_NEW_DATA) {
            uint8_t pcma[320];
            uint32_t n;
            while ((n = luat_fifo_read(_l_audio.record_fifo, pcma, sizeof(pcma))) > 0) {
                l_req->speech_feeder->on_record(pcma, n, l_req->speech_feeder_ctx);
                if (_l_audio.pcma_tap) {
                    _l_audio.pcma_tap(pcma, n, _l_audio.pcma_tap_ctx);
                }
            }
            return;
        }
        if (event == LUAT_AUDIO_REQUEST_EVENT_NEED_NEW_DATA) {
            uint32_t free = luat_fifo_check_free_space(request_block->org_input_data_fifo);
            if (free >= 160) {
                uint8_t pcma[320];
                uint16_t want = (uint16_t)(free > 320 ? 320 : free);
                int got = l_req->speech_feeder->on_need(pcma, want, l_req->speech_feeder_ctx);
                if (got > 0) {
                    luat_fifo_write(request_block->org_input_data_fifo, pcma, (uint32_t)got);
                }
            }
            /* 必须清：Lua 路径由 _l_audio_handler 清，这里提前 return 后
               消息不再投递，不清就只回调一次（只播 20ms）。 */
            request_block->is_data_callback_stop = 0;
            return;
        }
    }

    rtos_msg_t msg;
	msg.handler = _l_audio_handler;
	msg.ptr = NULL;
	msg.arg1 = u_data.u32;
	msg.arg2 = param;
	luat_msgbus_put(&msg, 0);
}

void luat_audio_driver_device_data_callback(luat_audio_driver_probe_t probe, uint8_t *rx_data, uint32_t len)
{
    rtos_msg_t msg;
    luat_data_union_t u_data;
    u_data.u8[0] = 0xff;
    u_data.u8[1] = LUAT_AUDIO_DEVICE_EVENT_RX_DATA;
    u_data.u8[2] = probe.rx_bus_type;
	u_data.u8[3] = probe.rx_bus_id;
	msg.handler = _l_audio_handler;
	msg.ptr = luat_heap_malloc(len);
	msg.arg1 = u_data.u32;
	msg.arg2 = len;
    if (msg.ptr) {
        memcpy(msg.ptr, rx_data, len);
        luat_msgbus_put(&msg, 0);
    }
}
/*
播放N个文件。考虑到读SD卡速度比较慢而拖累luavm进程的速度，所以尽量使用本API
@api audio_v2.play(path, err_stop, priority, driver_probe_id, codec_id)
@string/table/zbuff 如果是string，则表示文件名，如果是table，则表示连续播放多个文件，如果是zbuff，则表示播放zbuff中的数据
@boolean 是否在文件解码失败后停止解码，只有在连续播放多个文件时才有用，默认true，遇到解码错误自动停止
@int 优先级，0~255，值越大，优先级越高，默认0
@int 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@int 解码器id，在需要指定解码器时填写，绝大部分情况下都不需要填写，见audio_v2.DATA_CODEC_TYPE_XXX
@return boolean 成功返回true,否则返回false
@return int request_index 请求索引，用于后续操作，如暂停、恢复，回调信息判断等
@usage
audio_v2.play("xxxxxx")		--开始播放某个文件
*/
static int l_audio_play(lua_State *L) {
    int result = -1;
    uint8_t request_index = 0;
    uint8_t is_error_stop = 1;
    uint8_t priority = luaL_optinteger(L, 3, 0);
    luat_audio_driver_probe_t driver_probe = {0};
    uint8_t org_codec_id = luaL_optinteger(L, 5, LUAT_AUDIO_DATA_CODEC_TYPE_MAX);
    uint8_t codec_id = org_codec_id &~LUAT_AUDIO_DATA_CODEC_TYPE_HW;

    if (lua_isboolean(L, 2)) {
        is_error_stop = lua_toboolean(L, 2);
    }
    driver_probe.probe_id = luaL_optinteger(L, 4, 0);
    size_t file_nums = 0;
    size_t path_len = 0;
    luat_audio_play_file_info_t *info = NULL;
    if (lua_istable(L, 1)) {
    	file_nums = lua_rawlen(L, 1); //返回数组的长度
        info = (luat_audio_play_file_info_t *)luat_heap_calloc(file_nums, sizeof(luat_audio_play_file_info_t));
        if (!info) {
            goto DONE;
        }

        for (size_t i = 0; i < file_nums; i++) {
            lua_rawgeti(L, 1, 1 + i);
            info[i].path = (void*)lua_tolstring(L, -1, &path_len);
            info[i].fail_continue = !is_error_stop;
            info[i].rom_data_len = 0;
            lua_pop(L, 1); //将刚刚获取的元素值从栈中弹出
        }
    } else if (LUA_TSTRING == (lua_type(L, (1)))) {
        info = (luat_audio_play_file_info_t *)luat_heap_calloc(1, sizeof(luat_audio_play_file_info_t));
        if (!info) {
            goto DONE;
        }
        info[0].path = (void*)lua_tolstring(L, 1, &path_len);
        info[0].fail_continue = !is_error_stop;
        info[0].rom_data_len = 0;
        file_nums = 1;
    } else if(lua_isuserdata(L, 1)) {
        info = (luat_audio_play_file_info_t *)luat_heap_calloc(1, sizeof(luat_audio_play_file_info_t));
        luat_zbuff_t *buff = ((luat_zbuff_t *)luaL_checkudata(L, 1, LUAT_ZBUFF_TYPE));
        info[0].rom_data = buff->addr;
        info[0].fail_continue = !is_error_stop;
        info[0].rom_data_len = buff->used;
        file_nums = 1;
    } else {
        LLOGE("play unknow input");
    	goto DONE;
    }
    if (luat_llist_empty(&_l_audio.request_free_list)) {
        LLOGE("audio request free list is empty");
        goto DONE;
    }
    l_audio_request_t *l_req = (l_audio_request_t *)_l_audio.request_free_list.next;
    request_index = l_req->self_index;
    luat_llist_del(&l_req->node);
    luat_llist_add_tail(&l_req->node, &_l_audio.request_busy_list);
    result = luat_audio_request_play_files(&l_req->request, 
        (driver_probe.probe_id ? &driver_probe : NULL), 
        (codec_id < LUAT_AUDIO_DATA_CODEC_TYPE_MAX) ? luat_audio_data_codec_find(org_codec_id) : NULL,
        info, file_nums, priority,0, _l_audio_request_callback, l_req, NULL);
    luat_heap_free(info);
    if (result) {
        luat_llist_del(&l_req->node);
        luat_llist_add_tail(&l_req->node, &_l_audio.request_free_list);
    } else {
        LLOGC(luat_audio_debug_flag,"lua request %d start", l_req->self_index);
        l_req->is_busy = 1;
    }
DONE:
    lua_pushboolean(L, !result);
    lua_pushinteger(L, request_index);
    return 2;
}


/*
播放tts语音
@api audio_v2.tts(text, priority, driver_probe_id)
@string/zbuff 需要播放的内容
@int 优先级，0~255，值越大，优先级越高，默认0
@int 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@return boolean 成功返回true,否则返回false
@return int request_index 请求索引，用于后续操作，如暂停、恢复，回调信息判断等
@usage
audio_v2.tts("xxxxxx")		--开始播放某个文本
*/
static int l_audio_tts(lua_State *L) {
    int result = -1;
    uint8_t request_index = 0;
    luat_audio_driver_probe_t driver_probe = {0};
    driver_probe.probe_id = luaL_optinteger(L, 3, 0);
    uint8_t priority = luaL_optinteger(L, 2, 0);
    const char *buf;
    size_t len = 0;
    if (LUA_TSTRING == (lua_type(L, 1))) {
        buf = lua_tolstring(L, 1, &len);//取出字符串数据
    } else if(lua_isuserdata(L, 2)) {
        luat_zbuff_t *buff = ((luat_zbuff_t *)luaL_checkudata(L, 2, LUAT_ZBUFF_TYPE));
        buf = buff->addr;
        len = buff->used;
    } else {
    	goto DONE;
    }
    if (luat_llist_empty(&_l_audio.request_free_list)) {
        LLOGE("audio request free list is empty");
        goto DONE;
    }
    l_audio_request_t *l_req = (l_audio_request_t *)_l_audio.request_free_list.next;
    request_index = l_req->self_index;
    luat_llist_del(&l_req->node);
    luat_llist_add_tail(&l_req->node, &_l_audio.request_busy_list);
    result = luat_audio_request_play_tts(&l_req->request, 
        (driver_probe.probe_id ? &driver_probe : NULL), buf, len, priority, 0,_l_audio_request_callback, l_req, NULL);
    if (result) {
        luat_llist_del(&l_req->node);
        luat_llist_add_tail(&l_req->node, &_l_audio.request_free_list);
    } else {
        LLOGC(luat_audio_debug_flag,"lua request %d start", l_req->self_index);
        l_req->is_busy = 1;
    }
DONE:
    lua_pushboolean(L, !result);
    lua_pushinteger(L, request_index);
    return 2;
}

/*
流模式播放，需要提前指定解码器和音频参数
@api audio_v2.stream(codec_id, sample_rate, data_bits, channel_nums, is_signed, priority, driver_probe_id)
@int 解码器id，见audio_v2.DATA_CODEC_TYPE_XXX，不能留空
@int 采样率，不能留空
@int 数据位数，8,16,24,32，不能留空
@int 通道数，1,2，不能留空
@boolean 是否有符号数据，默认true
@int 优先级，0~255，值越大，优先级越高，默认0
@int 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@return boolean 成功返回true,否则返回false
@return int request_index 请求索引，用于后续操作，如暂停、恢复，回调信息判断等
@usage
audio_v2.stream(audio_v2.DATA_CODEC_TYPE_RAW, 16000, 16, 2, true, 0, nil) --播放16000Hz, 16bit, 2ch, 有符号的PCM数据流
*/
static int l_audio_stream(lua_State *L) {
    int result = -1;
    uint8_t request_index = 0;
    uint8_t priority = luaL_optinteger(L, 6, 0);
    luat_audio_driver_probe_t driver_probe = {0};
    luat_audio_common_param_t common_param = {0};
    driver_probe.probe_id = luaL_optinteger(L, 7, 0);
    uint8_t org_codec_id = luaL_optinteger(L, 1, LUAT_AUDIO_DATA_CODEC_TYPE_MAX);
    uint8_t codec_id = org_codec_id &~LUAT_AUDIO_DATA_CODEC_TYPE_HW;

    if (codec_id >= LUAT_AUDIO_DATA_CODEC_TYPE_MAX) {
        goto DONE;
    }
    const luat_audio_data_codec_opts_t *codec_opts = luat_audio_data_codec_find(org_codec_id);
    if (!codec_opts) {
        LLOGE("codec %d not found", org_codec_id);
        goto DONE;
    }
    common_param.sample_rate = luaL_checkinteger(L, 2);
    uint8_t data_bits = luaL_checkinteger(L, 3);
    common_param.channel_nums = luaL_checkinteger(L, 4);
    common_param.data_align = data_bits / 8;
    if (lua_isboolean(L, 5)) {
        common_param.is_signed = lua_toboolean(L, 5);
    }
    else {
        common_param.is_signed = 1;
    }
    if (luat_llist_empty(&_l_audio.request_free_list)) {
        LLOGE("audio request free list is empty");
        goto DONE;
    }
    l_audio_request_t *l_req = (l_audio_request_t *)_l_audio.request_free_list.next;
    request_index = l_req->self_index;
    luat_llist_del(&l_req->node);
    luat_llist_add_tail(&l_req->node, &_l_audio.request_busy_list);
    result = luat_audio_request_play_stream(&l_req->request, 
        (driver_probe.probe_id ? &driver_probe : NULL), 
        codec_opts, 
        &common_param, 0,
        priority, 0, 
        _l_audio_request_callback, l_req, NULL);
    if (result) {
        luat_llist_del(&l_req->node);
        luat_llist_add_tail(&l_req->node, &_l_audio.request_free_list);
    } else {
        LLOGC(luat_audio_debug_flag,"lua request %d start", l_req->self_index);
        l_req->is_busy = 1;
    }
DONE:
    lua_pushboolean(L, !result);
    lua_pushinteger(L, request_index);
    return 2;
}


/*
获取播放信息
@api audio_v2.get_play_info(data, codec_id, pos)
@string/zbuff 输入数据
@int 解码器id，见audio_v2.DATA_CODEC_TYPE_XXX，不能留空
@int 当前输入数据在整个文件的位置，单位字节
@return boolean 无错误返回true,否则返回false, 返回true还需要看后续音频数据中采样率是否为0，不为0则说明获取成功了
@return int 需要跳转到的新位置，单位字节，如果获取成功了，则跳转的位置为音频数据的真正起始位置，需要seek这个位置
@return int 需要获取的数据长度，单位字节，如果本次没有获取到有效信息，但是也没有返回false，说明还需要更多数据才能判断
@return int 采样率，如果为0，则说明没有获取到有效信息
@return int 数据位数，8,16,24,32
@return int 通道数，1,2
@return boolean 是否有符号数据，默认true
@usage
local no_error, next_pos, need_len, sample_rate, data_bits, channel_nums, is_signed = audio_v2.get_play_info(data, codec_id, pos)
*/
static int l_audio_get_play_info(lua_State *L) {
    int result = -1;
    uint32_t jump_offset_bytes = 0;
    uint32_t need_len_bytes = 0;
    luat_audio_data_codec_t codec = {0};
    uint8_t codec_id = luaL_checkinteger(L, 2);
    uint32_t pos = luaL_checkinteger(L, 3);
    if (codec_id >= LUAT_AUDIO_DATA_CODEC_TYPE_MAX) {
        goto DONE;
    }
    const luat_audio_data_codec_opts_t *codec_opts = luat_audio_data_codec_find(codec_id);
    if (!codec_opts) {
        LLOGE("codec %d not found", codec_id);
        goto DONE;
    }
    if (!codec_opts->support_detect) {
        LLOGE("codec %d not support detect file info", codec_id);
        goto DONE;
    }
    const char *data = NULL;
    size_t len = 0;
    if (LUA_TSTRING == (lua_type(L, 1))) {
        data = lua_tolstring(L, 1, &len);//取出字符串数据
    } else if(lua_isuserdata(L, 1)) {
        luat_zbuff_t *buff = ((luat_zbuff_t *)luaL_checkudata(L, 1, LUAT_ZBUFF_TYPE));
        data = buff->addr;
        len = buff->used;
    } else {
    	goto DONE;
    }
    luat_buffer_t buffer = {0};
    buffer.data = data;
    buffer.max_len = len;
    buffer.pos = len;
    result = codec_opts->get_play_info(&codec, &buffer, pos, &jump_offset_bytes, &need_len_bytes, &codec.common_param);
DONE:
    lua_pushboolean(L, !result);
    lua_pushinteger(L, jump_offset_bytes);
    lua_pushinteger(L, need_len_bytes);
    lua_pushinteger(L, codec.common_param.sample_rate);
    lua_pushinteger(L, codec.common_param.data_align * 8);
    lua_pushinteger(L, codec.common_param.channel_nums);
    lua_pushboolean(L, codec.common_param.is_signed);
    return 7;
}

/*
流模式播放输入数据
@api audio_v2.input(request_or_source_index, data, is_end)
@int request_or_source_index 请求索引或外部源索引，通过audio_v2.stream或者audio_v2.extern_source返回的索引
@string/zbuff 输入数据，如果为空，则不输入任何数据
@boolean 是否是最后一帧数据，默认false
@return boolean 成功返回true,否则返回false
@return int 实际写入的长度，如果数据为空或者写入失败，则返回0，单位字节。
@return int 输入缓冲的剩余空间，单位字节
@usage
local result, write_len, free_len = audio_v2.input(request_index, data, is_end)
*/
static int l_audio_input(lua_State *L) {
    int result = -1;
    uint32_t rest_len = 0;
    uint32_t input_len = 0;
    l_audio_request_t *l_req = NULL;
    l_audio_extern_source_t *l_extern_source = NULL;
    uint32_t request_or_source_index = luaL_checkinteger(L, 1);
    int request_index = -1;
    int source_index = -1;
    if (request_or_source_index & LUAT_AUDIO_EXTERN_SOURCE_INDEX_FLAG) {
        source_index = (uint8_t)(request_or_source_index & ~LUAT_AUDIO_EXTERN_SOURCE_INDEX_FLAG);
        if (source_index >= LUAT_AUDIO_EXTERN_SOURCE_MAX) {
            goto DONE;
        }
        l_extern_source = &_l_audio.extern_source_table[source_index];
        if (l_extern_source->is_busy) {
            if (l_extern_source->extern_source.decode_input_fifo) {
                rest_len = luat_fifo_check_free_space(l_extern_source->extern_source.decode_input_fifo);
                LLOGC(luat_audio_debug_flag, "lua extern source %d rest_len %d", source_index, rest_len);
            } else {
                rest_len = 0;
            }
        } else {
            LLOGC(luat_audio_debug_flag,"lua extern source %d not busy can not input data", source_index);
            goto DONE;
        }
    } else {
        request_index = (uint8_t)request_or_source_index;
        if (request_index >= LUAT_AUDIO_REQUEST_MAX) {
            goto DONE;
        }
        l_req = &_l_audio.request_table[request_index];
        if (l_req->is_busy) {
            if (l_req->request.org_input_data_fifo) {
                rest_len = luat_fifo_check_free_space(l_req->request.org_input_data_fifo);
            } else {
                rest_len = 0;
            }
        } else {
            LLOGC(luat_audio_debug_flag,"lua request %d not busy can not input data", request_index);
            goto DONE;
        }
    }
    const char *data = NULL;
    uint8_t is_end = 0;
    if (lua_isboolean(L, 3)) {
        is_end = lua_toboolean(L, 3);
    } else {
        is_end = 0;
    }

    if (LUA_TSTRING == (lua_type(L, 2))) {
        size_t len = 0;
        data = lua_tolstring(L, 2, &len);//取出字符串数据
        if (len > rest_len) {
            input_len = rest_len;
        } else {
            input_len = len;
        }

    } else if(lua_isuserdata(L, 2)) {
        luat_zbuff_t *buff = ((luat_zbuff_t *)luaL_checkudata(L, 2, LUAT_ZBUFF_TYPE));
        if (buff->used > rest_len) {
            input_len = rest_len;
        } else {
            input_len = buff->used;
        }
    }
    result = 0;
    luat_rtos_task_suspend_all();
    if (l_req) {
        luat_fifo_write(l_req->request.org_input_data_fifo, data, input_len);
         l_req->request.is_input_end = is_end;
    } else {
        luat_fifo_write(l_extern_source->extern_source.decode_input_fifo, data, input_len);
        l_extern_source->extern_source.is_input_end = is_end;
    }
    luat_rtos_task_resume_all();
DONE:
    lua_pushboolean(L, !result);
    lua_pushinteger(L, input_len);
    if (rest_len) {
        if (l_req) {
            lua_pushinteger(L, luat_fifo_check_free_space(l_req->request.org_input_data_fifo));
        } else {
            lua_pushinteger(L, luat_fifo_check_free_space(l_extern_source->extern_source.decode_input_fifo));
        }
    } else {
        lua_pushinteger(L, rest_len);
    }
    return 3;
}

/*
录音请求，包括2种模式，1. 保存到文件，2. 保存到buffer并回调给用户
@api audio_v2.record(codec_id, save_buffer, record_callback_cnt, priority, sample_rate, data_bits, channel_nums, driver_probe_id)
@string/zbuff 保存路径，string为保存成文件，zbuff为保存到buffer并回调给用户
@int 如果是保存文件，则为整体录音时间，单位秒，时间到后自动停止录音。如果是保存到buffer，则为每次回调的帧数，每一帧时间由编码器决定
@int 编码器id，见audio_v2.DATA_CODEC_TYPE_XXX，如果留空，则直接返回原始PCM数据。如果不留空，会检查sample_rate和data_bits是否符合解码器的要求
@int 优先级，0~255，值越大，优先级越高，默认0
@int 希望的采样率，如果指定了codec_id，则可以留空，由编码器自己决定
@int 希望的数据位数，8,16,24,32，如果指定了codec_id，则可以留空，由编码器自己决定
@int 希望的通道数，1,2，如果指定了codec_id，则可以留空，由编码器自己决定
@int 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@return boolean 成功返回true,否则返回false
@return int request_index 请求索引，用于后续操作，如暂停、恢复，回调信息判断等
@usage
-- 录音到buffer并回调给用户，编码器为AMR_WB，优先级为0，每10帧回调一次
local result, request_index = audio_v2.record(save_buffer, 10, audio_v2.DATA_CODEC_TYPE_AMR_WB)
-- 录音到文件，编码器为AMR_WB，优先级为0，录音10秒结束
local result, request_index = audio_v2.record("/save.amr", 10, audio_v2.DATA_CODEC_TYPE_AMR_WB)
*/
static int l_audio_record(lua_State *L) {
    int result = -1;
    uint8_t request_index = 0;
    uint8_t priority = luaL_optinteger(L, 4, 0);
    luat_audio_driver_probe_t driver_probe = {0};
    luat_audio_common_param_t common_param = {0};
    driver_probe.probe_id = luaL_optinteger(L, 8, 0);
    uint32_t org_codec_id = luaL_optinteger(L, 3, LUAT_AUDIO_DATA_CODEC_TYPE_MAX);
    uint8_t codec_id = org_codec_id &~LUAT_AUDIO_DATA_CODEC_TYPE_HW;
    if (codec_id >= LUAT_AUDIO_DATA_CODEC_TYPE_MAX) {
        LLOGE("codec %d not vaild");
        goto DONE;
    }
    const luat_audio_data_codec_opts_t *codec_opts = luat_audio_data_codec_find(org_codec_id);
    if (!codec_opts) {
        LLOGE("codec %d not found", codec_id);
        goto DONE;
    }
    if (!codec_opts->encode && !codec_opts->encode_with_sync_output_ref && !codec_opts->encode_raw_mode) {
        LLOGE("codec %d not support record", codec_id);
        goto DONE;
    }
    common_param.sample_rate = luaL_optinteger(L, 5, 0);
    uint8_t data_bits = luaL_optinteger(L, 6, 16);
    common_param.channel_nums = luaL_optinteger(L, 7, 1);
    common_param.data_align = data_bits / 8;
    common_param.is_signed = 1;

    if (luat_llist_empty(&_l_audio.request_free_list)) {
        LLOGE("audio request free list is empty");
        goto DONE;
    }
    l_audio_request_t *l_req = (l_audio_request_t *)_l_audio.request_free_list.next;
    request_index = l_req->self_index;
    luat_llist_del(&l_req->node);
    luat_llist_add_tail(&l_req->node, &_l_audio.request_busy_list);
    l_req->record_timeout_or_callback_frame = luaL_optinteger(L, 2, 0);
    l_req->is_record_finish = 0;
    if (lua_isstring(L, 1)) {
        size_t len = 0;
        const char *path = luaL_checklstring(L, 1, &len);
        luat_fs_remove(path);
        l_req->is_record_file = 1;
        FILE *fd = luat_fs_fopen(path, "wb+");
        if (!fd) {
            LLOGE("open file %s failed", path);
            goto DONE;
        }
        luat_fs_fclose(fd);
        l_req->record_file_path = luat_heap_alloc(NULL, NULL, 0, len + 1);
        if (!l_req->record_file_path) {
            LLOGE("malloc file path failed");
            goto DONE;
        }
        memcpy(l_req->record_file_path, path, len);
        l_req->record_file_path[len] = '\0';
        result = luat_audio_request_record(&l_req->request, driver_probe.probe_id?&driver_probe:NULL, codec_opts,&common_param, _l_audio.record_fifo, 5, priority, _l_audio_request_callback, l_req, NULL);
    } else if (lua_isuserdata(L, 1)) {
        l_req->is_record_file = 0;
        l_req->record_zbuff = ((luat_zbuff_t *)luaL_checkudata(L, 1, LUAT_ZBUFF_TYPE));
        result = luat_audio_request_record(&l_req->request, driver_probe.probe_id?&driver_probe:NULL, codec_opts,&common_param, _l_audio.record_fifo, l_req->record_timeout_or_callback_frame, priority, _l_audio_request_callback, l_req, NULL);
    }
    if (result) {
        luat_llist_del(&l_req->node);
        luat_llist_add_tail(&l_req->node, &_l_audio.request_free_list);
    } else {
        LLOGC(luat_audio_debug_flag,"lua request %d start", l_req->self_index);
        l_req->is_busy = 1;
    }
DONE:
    lua_pushboolean(L, !result);
    lua_pushinteger(L, request_index);
    return 2;
}

/**
 * @brief 生成音频文件的头信息
 * @api audio_v2.make_head(record_codec_id, total_len, sample_rate, data_bits, channel_nums)
 * @int record_codec_id 录音编码器id，见audio_v2.DATA_CODEC_TYPE_XXX，绝对不可以留空
 * @int total_len 总数据长度，单位字节
 * @int sample_rate 编码器的采样率，如果是固定采样率的编码器，可以留空，由编码器自己决定
 * @int data_bits 编码器的数据位数，8,16,24,32，如果是固定数据位数的编码器，可以留空，由编码器自己决定
 * @int channel_nums 编码器的通道数，1,2，如果是固定通道数的编码器，可以留空，由编码器自己决定
 * @return boolean 成功返回true,否则返回false
 * @return string 头信息,如果失败，返回NIL
 */

static int l_audio_make_head(lua_State *L)
{
    int ret = -1;
    char *head = NULL;
    size_t head_len = 0;
    uint8_t org_record_codec_id = luaL_optinteger(L, 1, LUAT_AUDIO_DATA_CODEC_TYPE_MAX);
    uint8_t codec_id = org_record_codec_id &~LUAT_AUDIO_DATA_CODEC_TYPE_HW;
    if (codec_id >= LUAT_AUDIO_DATA_CODEC_TYPE_MAX) {
        goto DONE;
    }
    const luat_audio_data_codec_opts_t *record_codec_opts = luat_audio_data_codec_find(org_record_codec_id);
    if (!record_codec_opts) {
        LLOGE("codec %d not found", codec_id);
        goto DONE;
    }
    if (!record_codec_opts->make_head) {
        LLOGE("codec %d not support make_head", codec_id);
        goto DONE;
    }
    uint32_t total_len = luaL_optinteger(L, 2, 0);
    luat_audio_data_codec_t codec = {0};
    ret = luat_audio_data_codec_bind(&codec, record_codec_opts, NULL);
    if (ret < 0) {
        LLOGE("bind codec failed");
        goto DONE;
    }

    codec.common_param.sample_rate = luaL_optinteger(L, 3, 0);
    uint8_t data_bits = luaL_optinteger(L, 4, 16);
    codec.common_param.channel_nums = luaL_optinteger(L, 5, 1);
    codec.common_param.data_align = data_bits / 8;
    codec.common_param.is_signed = 1;
    luat_buffer_t head_buf = {0};
    head_buf.data = _l_audio.temp;
    head_buf.max_len = LUAT_AUDIO_DATA_CACHE_LEN;
    ret = record_codec_opts->make_head(&codec, total_len, &head_buf);
    luat_audio_data_codec_unbind(&codec);
    if (ret < 0) {
        LLOGE("make_head failed");
        goto DONE;
    }
    head = head_buf.data;
    head_len = head_buf.pos;
DONE:
    lua_pushboolean(L, !ret);
    if (head) {
        lua_pushlstring(L, head, head_len);
    } else {
        lua_pushnil(L);
    }
    return 2;
}

/*
全双工模式，可用于对讲
@api audio_v2.speech(record_codec_id, save_buffer, record_callback_cnt, play_codec_id, sample_rate, data_bits, channel_nums, driver_probe_id, dsp_type)
@int 录音编码器id，见audio_v2.DATA_CODEC_TYPE_XXX，如果留空，则直接返回原始PCM数据。如果不留空，会检查sample_rate和data_bits是否符合解码器的要求
@zbuff 录音数据回调时保存的buffer
@int 每次录音回调的帧数，每一帧时间由编码器决定
@int 播放解码器id，见audio_v2.DATA_CODEC_TYPE_XXX，如果留空，则和录音编码器相同
@int 希望的采样率，如果指定了codec_id，则可以留空，由编码器自己决定
@int 希望的数据位数，8,16,24,32，如果指定了codec_id，则可以留空，由编码器自己决定
@int 希望的通道数，1,2，如果指定了codec_id，则可以留空，由编码器自己决定
@int 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@int dsp类型，见audio_v2.DSP_TYPE_XXX，如果留空，则由BSP决定具体使用哪个dsp类型
@return boolean 成功返回true,否则返回false
@return int request_index 请求索引，用于后续操作，如暂停、恢复，回调信息判断等
@usage
-- 双工对讲模式，编码器为AMR_WB，每10帧回调一次
local result, request_index = audio_v2.speech(audio_v2.DATA_CODEC_TYPE_AMR_WB, save_buffer, 10)
-- 引擎通过 C API 预注册 feeder 后，本请求的 GET/NEED 事件由 audio task
-- 直接喂数，Lua 回调不再收到这两个事件。
*/
static int l_audio_speech(lua_State *L) {
    int result = -1;
    uint8_t request_index = 0;
    uint8_t dsp_type = luaL_optinteger(L, 9, LUAT_AUDIO_DSP_DEFAULT_TYPE);
    luat_audio_driver_probe_t driver_probe = {0};
    luat_audio_common_param_t common_param = {0};
    driver_probe.probe_id = luaL_optinteger(L, 8, 0);
    uint8_t org_record_codec_id = luaL_optinteger(L, 1, 0);
    uint8_t org_play_codec_id = luaL_optinteger(L, 4, LUAT_AUDIO_DATA_CODEC_TYPE_MAX);
    uint8_t codec_id = org_record_codec_id &~LUAT_AUDIO_DATA_CODEC_TYPE_HW;
    if (codec_id >= LUAT_AUDIO_DATA_CODEC_TYPE_MAX) {
        goto DONE;
    }
    const luat_audio_data_codec_opts_t *play_codec_opts = NULL;
    const luat_audio_data_codec_opts_t *record_codec_opts = luat_audio_data_codec_find(org_record_codec_id);
    if (!record_codec_opts) {
        LLOGE("codec %d not found", codec_id);
        goto DONE;
    }
    if (!record_codec_opts->encode && !record_codec_opts->encode_with_sync_output_ref) {
        LLOGE("codec %d not support record", codec_id);
        goto DONE;
    }
    codec_id = org_play_codec_id &~LUAT_AUDIO_DATA_CODEC_TYPE_HW;
    if (codec_id >= LUAT_AUDIO_DATA_CODEC_TYPE_MAX) {
        play_codec_opts = record_codec_opts;
        LLOGC(luat_audio_debug_flag,"play_codec is record_codec");
    } else {
        play_codec_opts = luat_audio_data_codec_find(org_play_codec_id);
        if (!play_codec_opts) {
            LLOGE("codec %d not found", org_play_codec_id);
            goto DONE;
        }
        if (!play_codec_opts->decode) {
            LLOGE("codec %d not support play", org_play_codec_id);
            goto DONE;
        }
    }

    common_param.sample_rate = luaL_optinteger(L, 5, 0);
    uint8_t data_bits = luaL_optinteger(L, 6, 16);
    common_param.channel_nums = luaL_optinteger(L, 7, 1);
    common_param.data_align = data_bits / 8;
    common_param.is_signed = 1;

    if (luat_llist_empty(&_l_audio.request_free_list)) {
        LLOGE("audio request free list is empty");
        goto DONE;
    }
    l_audio_request_t *l_req = (l_audio_request_t *)_l_audio.request_free_list.next;
    request_index = l_req->self_index;
    luat_llist_del(&l_req->node);
    luat_llist_add_tail(&l_req->node, &_l_audio.request_busy_list);
    l_req->record_timeout_or_callback_frame = luaL_optinteger(L, 3, 0);
    l_req->is_record_file = 0;
    l_req->record_zbuff = ((luat_zbuff_t *)luaL_checkudata(L, 2, LUAT_ZBUFF_TYPE));
    l_req->speech_feeder = _l_audio.pending_speech_feeder;
    l_req->speech_feeder_ctx = _l_audio.pending_speech_feeder_ctx;
    _l_audio.pending_speech_feeder = NULL;
    _l_audio.pending_speech_feeder_ctx = NULL;
    LLOGC(luat_audio_debug_flag,"dsp type: %d", dsp_type);
    result = luat_audio_request_speech(&l_req->request, driver_probe.probe_id?&driver_probe:NULL, play_codec_opts, record_codec_opts, &common_param, _l_audio.record_fifo, l_req->record_timeout_or_callback_frame,
        NULL, 0, 0,_l_audio_request_callback, l_req, luat_audio_dsp_get_opts(dsp_type));
    if (result) {
        l_req->speech_feeder = NULL;
        l_req->speech_feeder_ctx = NULL;
        luat_llist_del(&l_req->node);
        luat_llist_add_tail(&l_req->node, &_l_audio.request_free_list);
    } else {
        LLOGC(luat_audio_debug_flag,"lua request %d start", l_req->self_index);
        l_req->is_busy = 1;
    }
DONE:
    lua_pushboolean(L, !result);
    lua_pushinteger(L, request_index);
    return 2;
}

/*
对讲中附加额外的音频数据，额外音频的参数必须和对讲的参数一致，否则会失败而没有任何作用
@api audio_v2.extern_source(request_index, source, is_add_record, codec_id, is_error_stop, sample_rate, data_bits, channel_nums, is_signed)
@int request_index 请求索引，通过audio_v2.speech返回的
@table/string/zbuff/boolean 输入数据，table表示播放文件（如果只播放一个文件也要用table），string表示播放tts，zbuff表示播放音频数据(文件数据放在了zbuff)，true表示启用流模式播放
@boolean 是否添加到录音通道，false添加到播放通道，true添加到录音通道，默认false
@int 解码器id，见audio_v2.DATA_CODEC_TYPE_XXX，如果留空则通过输入数据自行判断，如果是流模式，则必须指定解码器id
@boolean 是否在文件解码失败后停止解码，只有在连续播放多个文件时才有用，默认true，遇到解码错误自动停止
@int 采样率，如果指定解码器是RAW，不能留空
@int 数据位数，8,16,24,32，如果指定解码器是RAW，不能留空
@int 通道数，1,2，如果指定解码器是RAW，不能留空
@boolean 是否有符号数据，默认true
@return boolean 成功返回true,否则返回false
@return int 外部音频源索引，用于后续操作，如停止播放
@usage
local result, request_index = audio_v2.speech(audio_v2.DATA_CODEC_TYPE_AMR_WB, save_buffer, 10)
audio_v2.extern_source(request_index, {"/test_16k.mp3"})
*/
static int l_audio_extern_source(lua_State *L) {
    int result = -1;
    l_audio_extern_source_t *l_extern_source = NULL;
    const char *data = NULL;
    size_t len = 0;
    size_t file_nums = 0;
    size_t path_len = 0;
    luat_audio_play_file_info_t *info = NULL;
    uint8_t extern_source_index = 0;
    uint8_t request_index = luaL_checkinteger(L, 1);
    uint8_t is_add_record = 0;
    if (lua_isboolean(L, 3)) {
        is_add_record = lua_toboolean(L, 3);
    }
    
    uint8_t is_error_stop = 1;
    luat_audio_common_param_t common_param = {0};
    common_param.sample_rate = luaL_optinteger(L, 6, 0);
    uint8_t data_bits = luaL_optinteger(L, 7, 16);
    common_param.channel_nums = luaL_optinteger(L, 8, 1);
    common_param.data_align = data_bits / 8;
    if (lua_isboolean(L, 9)) {
        common_param.is_signed = lua_toboolean(L, 9);
    }
    else {
        common_param.is_signed = 1;
    }

    if (lua_isboolean(L, 5)) {
        is_error_stop = lua_toboolean(L, 5);
    } else {
        is_error_stop = 1;
    }
    l_audio_request_t *l_req = NULL;
    if (request_index  >= LUAT_AUDIO_REQUEST_MAX) {
        LLOGE("request index %d out of range", request_index);
        goto DONE;
    }
    l_req = &_l_audio.request_table[request_index];
    if (l_req->is_busy) {
        
    } else {
        LLOGC(luat_audio_debug_flag,"lua request %d not busy can not source data", request_index);
        goto DONE;
    }

    if (luat_llist_empty(&_l_audio.extern_source_free_list)) {
        LLOGE("audio extern source free list is empty");
        goto DONE;
    }
    const luat_audio_data_codec_opts_t *codec_opts = NULL;
    uint8_t org_codec_id = luaL_optinteger(L, 4, LUAT_AUDIO_DATA_CODEC_TYPE_MAX);
    uint8_t codec_id = org_codec_id &~ LUAT_AUDIO_DATA_CODEC_TYPE_HW;
    if (codec_id < LUAT_AUDIO_DATA_CODEC_TYPE_MAX) {
        codec_opts = luat_audio_data_codec_find(org_codec_id);
    }
    l_extern_source = (l_audio_extern_source_t *)_l_audio.extern_source_free_list.next;
    luat_llist_del(&l_extern_source->node);
    luat_llist_add_tail(&l_extern_source->node, &_l_audio.extern_source_busy_list);
    l_extern_source->is_busy = 1;

    if (LUA_TSTRING == (lua_type(L, 2))) {
        
        data = lua_tolstring(L, 2, &len);//取出字符串数据
        result = luat_audio_request_add_source_tts(&l_extern_source->extern_source, data, len, is_add_record, l_extern_source);

    } else if(lua_isuserdata(L, 2)) {
        luat_zbuff_t *buff = ((luat_zbuff_t *)luaL_checkudata(L, 2, LUAT_ZBUFF_TYPE));
        info = (luat_audio_play_file_info_t *)luat_heap_calloc(1, sizeof(luat_audio_play_file_info_t));
        if (!info) {
            LLOGE("lua extern source malloc info failed");
            goto DONE;
        }

        info[0].rom_data = buff->addr;
        info[0].fail_continue = !is_error_stop;
        info[0].rom_data_len = buff->used;

        result = luat_audio_request_add_source_files(&l_extern_source->extern_source, info, 1, codec_opts, is_add_record, l_extern_source);

    } else if (lua_istable(L, 2)) {
    	file_nums = lua_rawlen(L, 2); //返回数组的长度
        info = (luat_audio_play_file_info_t *)luat_heap_calloc(file_nums, sizeof(luat_audio_play_file_info_t));
        if (!info) {
            LLOGE("lua extern source malloc info failed");
            goto DONE;
        }
        for (size_t i = 0; i < file_nums; i++) {
            lua_rawgeti(L, 2, 1 + i);
            info[i].path = (void*)lua_tolstring(L, -1, &path_len);
            info[i].fail_continue = !is_error_stop;
            info[i].rom_data_len = 0;
            lua_pop(L, 1); //将刚刚获取的元素值从栈中弹出
        }
        result = luat_audio_request_add_source_files(&l_extern_source->extern_source, info, file_nums, codec_opts, is_add_record, l_extern_source);
    } else if (lua_isboolean(L, 2) && lua_toboolean(L, 2)) {
        if (codec_opts) {
            result = luat_audio_request_add_source_stream(&l_extern_source->extern_source, codec_opts, &common_param, is_add_record, l_extern_source);
            if (result) {
                LLOGE("lua extern source add stream failed, ret %d", result);
                goto DONE;
            }
        } else {
            LLOGE("extern source stream mode must have codec id");
            goto DONE;
        }

    }
DONE:
    if (info) {
        luat_heap_free(info);
    }
    lua_pushboolean(L, !result);
    if (!result) {
        extern_source_index = l_extern_source->self_index|LUAT_AUDIO_EXTERN_SOURCE_INDEX_FLAG;
        LLOGC(luat_audio_debug_flag, "lua extern source add success, index %d", extern_source_index);
    } else {
        LLOGE("lua extern source add failed %d", result);
        if (l_extern_source) {
            luat_llist_del(&l_extern_source->node);
            luat_llist_add_tail(&l_extern_source->node, &_l_audio.extern_source_free_list);
            l_extern_source->is_busy = 0;
        }
        extern_source_index = 0;
    }
    lua_pushinteger(L, extern_source_index);
    return 2;
}

/*
停止指定的音频请求
@api audio_v2.stop(request_index)
@int request_index 请求索引，通过audio_v2.play_files，audio_v2.stream，audio_v2.speech，audio_v2.record, audio_v2.tts或者audio_v2.extern_source返回
@return nil
@usage
local result, index = audio_v2.play("xxxxxx")
audio_v2.stop(index)
*/
static int l_audio_stop(lua_State *L) {
    uint32_t request_index = luaL_checkinteger(L, 1);
    if (request_index & LUAT_AUDIO_EXTERN_SOURCE_INDEX_FLAG) {
        request_index &= ~LUAT_AUDIO_EXTERN_SOURCE_INDEX_FLAG;
        if (request_index >= LUAT_AUDIO_EXTERN_SOURCE_MAX) {
            return 0;
        }
        l_audio_extern_source_t *l_extern_source = &_l_audio.extern_source_table[request_index];
        if (l_extern_source->is_busy) {
            l_extern_source->is_busy = 0;
            luat_audio_request_delete_source(&l_extern_source->extern_source);
            luat_llist_del(&l_extern_source->node);
            luat_llist_add_tail(&l_extern_source->node, &_l_audio.extern_source_free_list);
        } else {
            LLOGC(luat_audio_debug_flag,"lua extern source %d not busy", request_index);
        }
    }
    if (request_index  >= LUAT_AUDIO_REQUEST_MAX) {
        return 0;
    }
    l_audio_request_t *l_req = &_l_audio.request_table[request_index];
    if (l_req->is_busy) {
        l_req->is_busy = 0;
        luat_audio_request_cancel(&l_req->request);
        luat_llist_del(&l_req->node);
        luat_llist_add_tail(&l_req->node, &_l_audio.request_free_list);
    } else {
        LLOGC(luat_audio_debug_flag,"lua request %d not busy", request_index);
    }
    return 0;
}

/*
关闭音频驱动
@api audio_v2.shutdown(driver_power_off, codec_power_off, pa_power_off, driver_probe_id)
@boolean driver_power_off 是否关闭驱动，true关闭驱动，false不关闭驱动
@boolean codec_power_off 是否关闭外部codec，true关闭外部codec，false不关闭外部codec
@boolean pa_power_off 是否关闭pa，true关闭pa，false不关闭pa
@int 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@return nil
@usage
audio_v2.shutdown(true, true, true)
@usage
*/
static int l_audio_shutdown(lua_State *L) {
    uint8_t driver_power_off = lua_toboolean(L, 1);;
    uint8_t codec_power_off = lua_toboolean(L, 2);
    uint8_t pa_power_off = lua_toboolean(L, 3);
    luat_audio_driver_probe_t driver_probe = {0};
    driver_probe.probe_id = luaL_optinteger(L, 4, 0);
    luat_audio_driver_ctrl_t *driver_ctrl = luat_audio_driver_probe(driver_probe.probe_id ? &driver_probe : NULL);
    if (pa_power_off) {
        luat_audio_driver_pa_power_off(driver_ctrl);
    }
    if (codec_power_off) {
        luat_audio_driver_codec_power_off(driver_ctrl);
    }
    if (driver_power_off) {
        luat_audio_driver_stop(driver_ctrl);
        luat_audio_driver_deactivate(driver_ctrl);
    }
    return 0;
}
/*
暂停播放文件或者tts对应的音频通道
@api audio_v2.pause(request_index, pause)
@int request_index 请求索引，通过audio.play_files或audio.tts返回
@boolean pause 是否暂停，默认false
@return nil
@usage
audio_v2.pause(request_index, true)
*/
static int l_audio_pause(lua_State *L) {
    uint8_t request_index = luaL_checkinteger(L, 1);
    l_audio_request_t *l_req = &_l_audio.request_table[request_index];
    uint8_t pause = lua_toboolean(L, 2);
    luat_audio_channel_play(l_req->request.data_channel, !pause);
    return 0;
}

/*
查询基于音频 DMA 实际消费量的播放时钟
@api audio_v2.get_play_clock(request_index)
@int request_index audio_v2.play/stream 返回的请求索引
@return table 播放时钟：played_samples、sample_rate、buffered_samples、underruns、running、pts_ms
*/
static int l_audio_get_play_clock(lua_State *L) {
    uint8_t request_index = luaL_checkinteger(L, 1);
    luat_audio_play_clock_t clock;
    if (request_index >= LUAT_AUDIO_REQUEST_MAX ||
        !_l_audio.request_table[request_index].is_busy ||
        luat_audio_request_get_play_clock(&_l_audio.request_table[request_index].request, &clock)) {
        lua_pushnil(L);
        return 1;
    }
    lua_createtable(L, 0, 6);
    lua_pushinteger(L, (lua_Integer)clock.played_samples);
    lua_setfield(L, -2, "played_samples");
    lua_pushinteger(L, clock.sample_rate);
    lua_setfield(L, -2, "sample_rate");
    lua_pushinteger(L, clock.buffered_samples);
    lua_setfield(L, -2, "buffered_samples");
    lua_pushinteger(L, clock.underruns);
    lua_setfield(L, -2, "underruns");
    lua_pushboolean(L, clock.running);
    lua_setfield(L, -2, "running");
    lua_pushinteger(L, clock.sample_rate ?
        (lua_Integer)(clock.played_samples * 1000ULL / clock.sample_rate) : 0);
    lua_setfield(L, -2, "pts_ms");
    return 1;
}

/*
判断所有请求是否完成
@api audio_v2.is_all_done()
@return boolean 所有请求是否完成
@usage
is_all_done = audio_v2.is_all_done()
*/
#ifdef LUAT_USE_VOIP_AUDIO_PORT
/*
同步停止空闲音频驱动的数据传输，保留驱动供电及I2C配置。
@api audio_v2.stop_driver(driver_probe_id)
@int driver_probe_id 可选驱动ID，默认使用当前驱动
@return boolean 无活动请求且驱动已停止返回true
*/
static int l_audio_stop_driver(lua_State *L) {
    luat_audio_driver_probe_t probe = {0};
    luat_audio_driver_ctrl_t *ctrl;
    if (!luat_llist_empty(&_l_audio.request_busy_list) ||
            !luat_llist_empty(&_l_audio.extern_source_busy_list)) {
        lua_pushboolean(L, 0);
        return 1;
    }
    probe.probe_id = (uint32_t)luaL_optinteger(L, 1, 0);
    ctrl = luat_audio_driver_probe(probe.probe_id ? &probe : NULL);
    if (!ctrl || ctrl->state == LUAT_AUDIO_DRIVER_STATE_IDLE) {
        lua_pushboolean(L, 0);
        return 1;
    }
    lua_pushboolean(L, luat_audio_driver_stop_if_idle(ctrl) == LUAT_ERROR_NONE);
    return 1;
}
#endif

static int l_audio_is_request_all_done(lua_State *L) {
    lua_pushboolean(L, luat_llist_empty(&_l_audio.request_busy_list));
    return 1;
}

/*
设置软件音量增益，0~1000，值越大，音量越高，默认100，1000就是10倍音量
@api audio_v2.soft_volume(volume, driver_probe_id)
@int volume 软件音量增益，0~1000，值越大，音量越高，默认100
@int driver_probe_id 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@return boolean 成功返回true,否则返回false
@usage
audio_v2.soft_volume(75)
*/
static int l_audio_soft_volume(lua_State *L) {
    luat_audio_driver_probe_t driver_probe = {0};
    driver_probe.probe_id = luaL_optinteger(L, 2, 0);
    uint32_t volume = luaL_optinteger(L, 1, 100);
    luat_audio_driver_ctrl_t *driver_ctrl = luat_audio_driver_probe(driver_probe.probe_id ? &driver_probe : NULL);
    if (driver_ctrl) {
        lua_pushboolean(L, !luat_audio_channel_set_soft_volume(driver_ctrl->data_channel, volume));
    } else {
        lua_pushboolean(L, 0);
    }
    return 1;
}
/*
合成音频驱动id
@api audio_v2.make_probe_id(tx_bus_type, tx_bus_id, rx_bus_type, rx_bus_id)
@int tx_bus_type 发送总线类型，见DRIVER_TYPE_xxx常量
@int tx_bus_id 发送总线id，见DRIVER_TYPE_xxx常量
@int rx_bus_type 接收总线类型，见DRIVER_TYPE_xxx常量
@int rx_bus_id 接收总线id，见DRIVER_TYPE_xxx常量
@return int 驱动id
@usage
probe_id = audio_v2.make_probe_id(audio_v2.DRIVER_TYPE_I2S, 0, audio_v2.DRIVER_TYPE_I2S, 0) --i2s0双工
probe_id = audio_v2.make_probe_id(audio_v2.DRIVER_TYPE_DAC, 0, audio_v2.DRIVER_TYPE_NONE, 0) --dac0单工
*/
static int l_audio_make_probe_id(lua_State *L) {
	luat_audio_driver_probe_t probe;
    probe.tx_bus_type = luaL_optinteger(L, 1, LUAT_AUDIO_DRIVER_TYPE_NONE);
    probe.tx_bus_id = luaL_optinteger(L, 2, 0);
    probe.rx_bus_type = luaL_optinteger(L, 3, LUAT_AUDIO_DRIVER_TYPE_NONE);
    probe.rx_bus_id = luaL_optinteger(L, 4, 0);
    LLOGC(luat_audio_debug_flag, "make_probe_id: %d %d %d %d", probe.tx_bus_type, probe.tx_bus_id, probe.rx_bus_type, probe.rx_bus_id);
    lua_pushinteger(L, probe.probe_id);
    return 1;
}

/*
设置默认音频驱动
@api audio_v2.set_default_driver(driver_probe_id)
@int driver_probe_id 驱动id，驱动id需要通过audio.make_probe_id合成
@return boolean 成功返回true,否则返回false
@usage
local driver_probe_id = audio_v2.make_probe_id(LUAT_AUDIO_DRIVER_TYPE_I2S, 0, LUAT_AUDIO_DRIVER_TYPE_I2S, 0) 
audio_v2.set_default_driver(driver_probe_id)
driver_probe_id = audio_v2.make_probe_id(LUAT_AUDIO_DRIVER_TYPE_DAC, 0, LUAT_AUDIO_DRIVER_TYPE_NONE, 0) --dac0单工
audio_v2.set_default_driver(driver_probe_id)
*/
static int l_audio_set_default_driver(lua_State *L) {
    luat_audio_driver_probe_t probe;
    probe.probe_id = luaL_optinteger(L, 1, 0);
    int ret = luat_audio_driver_set_default(&probe);
    lua_pushboolean(L, !ret);
    return 1;
}

/*
获取音频驱动数量和默认音频驱动索引
@api audio_v2.get_driver_info()
@return int all_nums 所有音频驱动数量
@return int default_driver_index 默认音频驱动索引，从0开始
@usage
local all_nums, default_driver_index = audio_v2.get_driver_info()
log.info(all_nums, default_driver_index)
*/
static int l_audio_get_driver_info(lua_State *L) {
    uint8_t all_nums = 0;
    uint8_t default_driver_index;
    luat_audio_driver_get_ctrl_info(&all_nums, &default_driver_index);
    lua_pushinteger(L, all_nums);
    lua_pushinteger(L, default_driver_index);
    return 2;
}

/*
获取音频驱动id
@api audio_v2.get_driver_id(index)
@int index 驱动索引，从0开始
@return int 驱动id
@usage
-- 打印出默认音频驱动信息
local all_nums, default_driver_index = audio_v2.get_driver_info()
local driver_probe_id = audio_v2.get_driver_id(default_driver_index)
log.info(audio_v2.print_probe_id(driver_probe_id, true))
*/
static int l_audio_get_driver_id(lua_State *L) {
    uint8_t index = luaL_optinteger(L, 1, 0);
    uint8_t all_nums = 0;
    uint8_t default_driver_index;
    luat_audio_driver_ctrl_t *ctrl_table =luat_audio_driver_get_ctrl_info(&all_nums, &default_driver_index);
    if (index >= all_nums) {
        lua_pushinteger(L, 0);
        return 1;
    } else {
        lua_pushinteger(L, ctrl_table[index].probe.probe_id);
        return 1;
    }
}

/*
获取音频驱动参数
@api audio_v2.get_driver_param(driver_probe_id, param)
@int driver_probe_id 驱动id，驱动id需要通过audio.make_probe_id合成，留空就获取默认音频驱动参数
@int param 驱动参数，见DRIVER_PARAM_xxx常量
@return int 驱动参数值
@usage
local result = audio_v2.get_driver_param(driver_probe_id, audio_v2.DRIVER_PARAM_RX_MAX_LEN)
log.info(result)
@*/
static int l_audio_get_driver_param(lua_State *L) {
    luat_audio_driver_probe_t driver_probe = {0};
    driver_probe.probe_id = luaL_optinteger(L, 1, 0);
    uint32_t param = luaL_optinteger(L, 2, 0);
    luat_audio_driver_ctrl_t *driver_ctrl = luat_audio_driver_probe(driver_probe.probe_id ? &driver_probe : NULL);
    if (driver_ctrl) {
        switch (param) {
            case LUAT_AUDIO_DRIVER_PARAM_TX_MAX_LEN:
                lua_pushinteger(L, driver_ctrl->opts->tx_one_block_max_len);
                break;
            case LUAT_AUDIO_DRIVER_PARAM_RX_MAX_LEN:
                lua_pushinteger(L, driver_ctrl->opts->rx_one_block_max_len);
                break;
            default:
                lua_pushinteger(L, 0);
        }
        return 1;
    } else {
        lua_pushinteger(L, 0);
        return 1;
    }
}

/*
分解音频驱动id，并返回详细信息
@api audio_v2.print_probe_id(driver_probe_id, is_string)
@int driver_probe_id 驱动id，驱动id需要通过audio.make_probe_id合成
@boolean is_string 是否返回字符串，true返回字符串，false返回常量
@return any tx_bus_type 发送总线类型，见DRIVER_TYPE_xxx常量。is_string为true时，返回字符串，否则返回常量类型名称
@return any tx_bus_id 发送总线id
@return any rx_bus_type 接收总线类型，见DRIVER_TYPE_xxx常量。is_string为true时，返回字符串，否则返回常量类型名称
@return any rx_bus_id 接收总线id
@usage
local tx_bus_type, tx_bus_id, rx_bus_type, rx_bus_id = audio_v2.print_probe_id(probe_id, true)
log.info(tx_bus_type, tx_bus_id, rx_bus_type, rx_bus_id)
*/
static int l_audio_print_probe_id(lua_State *L) {
    const char *bus_type_str[] = {"NONE", "I2S", "DAC", "ADC", "USB", "Device"};
    luat_audio_driver_probe_t probe;
    probe.probe_id = luaL_optinteger(L, 1, 0);
    if (probe.tx_bus_type >= LUAT_AUDIO_DRIVER_TYPE_BUS_QTY) probe.tx_bus_type = LUAT_AUDIO_DRIVER_TYPE_BUS_QTY;
    if (probe.rx_bus_type >= LUAT_AUDIO_DRIVER_TYPE_BUS_QTY) probe.rx_bus_type = LUAT_AUDIO_DRIVER_TYPE_BUS_QTY;
    uint8_t is_string = lua_toboolean(L, 2);
    if (is_string) {
        lua_pushstring(L, bus_type_str[probe.tx_bus_type]);
        lua_pushinteger(L, probe.tx_bus_id);
        lua_pushstring(L, bus_type_str[probe.rx_bus_type]);
        lua_pushinteger(L, probe.rx_bus_id);
        return 4;
    } else {
        lua_pushinteger(L, probe.tx_bus_type);
        lua_pushinteger(L, probe.tx_bus_id);
        lua_pushinteger(L, probe.rx_bus_type);
        lua_pushinteger(L, probe.rx_bus_id);
        return 4;
    }
}
/*
配置音频驱动的私有参数，采样率和数据位宽是通用参数，不能在这里配置
@api audio_v2.config(config_param, config_value1, config_value2, driver_probe_id)
@int config_param 驱动私有参数索引，见audio_v2.CFG_PARAM_xxx常量
@int config_value1 驱动私有参数值1，见audio_v2.CFG_VALUE_xxx常量或者直接填写数值
@int config_value2 驱动私有参数值2，见audio_v2.CFG_VALUE_xxx常量或者直接填写数值，通常情况下只需要1个参数，不需要填写config_value2
@int driver_probe_id 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@return boolean 成功返回true,否则返回false
@usage
audio_v2.config(audio_v2.CFG_PARAM_I2S_MODE, audio_v2.CFG_VALUE_I2S_MODE_LSB)
audio_v2.config(audio_v2.CFG_PARAM_I2S_FRAME_BITS, 16)
audio_v2.config(audio_v2.CFG_PARAM_I2S_CHANNEL_TYPE, audio_v2.CFG_VALUE_I2S_CHANNEL_TYPE_RIGHT)
*/
static int l_audio_config(lua_State *L) {
    
    luat_audio_driver_probe_t probe;
    probe.probe_id = luaL_optinteger(L, 4, 0);
    luat_audio_driver_ctrl_t *ctrl = luat_audio_driver_probe(probe.probe_id ? &probe : NULL);
    if (!ctrl || !ctrl->opts->config_private_param) {
        lua_pushboolean(L, 0);
        return 1;
    }
    uint32_t config_param = luaL_optinteger(L, 1, 0);
    uint32_t config_value1 = luaL_optinteger(L, 2, 0);
    uint32_t config_value2 = luaL_optinteger(L, 3, 0);
    int ret = ctrl->opts->config_private_param(ctrl, config_param, config_value1, config_value2);
    lua_pushboolean(L, !ret);
    return 1;
}
/*
配置音频驱动的pa电源控制
@api audio_v2.config_pa_power_ctrl(pa_power_ctrl_enable, pa_power_pin, pa_power_on_level, pa_power_on_delay_time_ms, driver_probe_id)
@boolean pa_power_ctrl_enable 是否使能pa电源控制
@int pa_power_pin pa电源引脚
@int pa_power_on_level pa电源电平，1表示高电平，0表示低电平
@int pa_power_on_delay_time_ms pa电源开启延时时间，单位毫秒
@int driver_probe_id 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@return boolean 成功返回true,否则返回false
@usage
audio_v2.config_pa_power_ctrl(true, 12, 1, 100)
*/
static int l_audio_config_pa_power_ctrl(lua_State *L) {
    luat_audio_driver_ctrl_t *ctrl = NULL;
    luat_audio_driver_probe_t probe;
    probe.probe_id = luaL_optinteger(L, 5, 0);
    if (probe.probe_id) {
        ctrl = luat_audio_driver_probe(&probe);
        if (!ctrl) {
            lua_pushboolean(L, 0);
            return 1;
        }
    } else {
        ctrl = luat_audio_driver_probe(NULL);
    }
    uint8_t pa_power_ctrl_enable = lua_toboolean(L, 1);
    uint8_t pa_power_pin = luaL_optinteger(L, 2, 0);
    uint8_t pa_power_on_level = luaL_optinteger(L, 3, 1);
    uint16_t pa_power_on_delay_time_ms = luaL_optinteger(L, 4, 100);
    LLOGC(luat_audio_debug_flag,"lua config pa power ctrl %d %d %d %d", pa_power_ctrl_enable, pa_power_pin, pa_power_on_level, pa_power_on_delay_time_ms);
    int ret = luat_audio_driver_config_pa_power_ctrl(ctrl, pa_power_ctrl_enable, pa_power_pin, pa_power_on_level, pa_power_on_delay_time_ms);
    lua_pushboolean(L, !ret);
    return 1;
}

/*
配置音频驱动的codec电源控制
@api audio_v2.config_codec_power_ctrl(codec_power_ctrl_enable, codec_power_pin, codec_power_on_level, codec_ready_after_wakeup_time_ms, codec_power_off_delay_time_ms, driver_probe_id)
@boolean codec_power_ctrl_enable 是否使能codec电源控制
@int codec_power_pin codec电源引脚
@int codec_power_on_level codec电源电平，1表示高电平，0表示低电平
@int codec_ready_after_wakeup_time_ms codec电源开启延时时间，单位毫秒
@int codec_power_off_delay_time_ms codec电源关闭延时时间，单位毫秒
@int driver_probe_id 驱动id，在不使用默认驱动时填写，绝大部分情况下都不需要填写。驱动id需要通过audio.make_probe_id合成
@return boolean 成功返回true,否则返回false
@usage
audio_v2.config_codec_power_ctrl(true, 11, 1, 200, 10)
*/
static int l_audio_config_codec_power_ctrl(lua_State *L) {
    luat_audio_driver_ctrl_t *ctrl = NULL;
    luat_audio_driver_probe_t probe;
    probe.probe_id = luaL_optinteger(L, 6, 0);
    if (probe.probe_id) {
        ctrl = luat_audio_driver_probe(&probe);
        if (!ctrl) {
            lua_pushboolean(L, 0);
            return 1;
        }
    } else {
        ctrl = luat_audio_driver_probe(NULL);
    }
    uint8_t codec_power_ctrl_enable = lua_toboolean(L, 1);
    uint8_t codec_power_pin = luaL_optinteger(L, 2, 0);
    uint8_t codec_power_on_level = luaL_optinteger(L, 3, 1);
    uint32_t codec_ready_after_wakeup_time_ms = luaL_optinteger(L, 4, 200);
    uint16_t codec_power_off_delay_time_ms = luaL_optinteger(L, 5, 10);
    LLOGC(luat_audio_debug_flag,"lua config codec power ctrl %d %d %d %d %d", codec_power_ctrl_enable, codec_power_pin, codec_power_on_level, codec_ready_after_wakeup_time_ms, codec_power_off_delay_time_ms);
    int ret = luat_audio_driver_config_codec_power_ctrl(ctrl, codec_power_ctrl_enable, codec_power_pin, codec_power_on_level, codec_ready_after_wakeup_time_ms, codec_power_off_delay_time_ms);
    lua_pushboolean(L, !ret);
    return 1;
}

/*
获取编解码器的参数
@api audio_v2.get_codec_param(id,param)
@int id 编解码器id
@int param 编解码器参数，见audio_v2.DATA_CODEC_PARAM_xxx常量
@return int codec参数值
@usage
local len = audio_v2.get_codec_param(audio_v2.DATA_CODEC_PARAM_ENCODE_INPUT_LEN)    --获取编码1帧需要的输入数据长度
*/
static int l_audio_get_codec_param(lua_State *L) {
    uint8_t org_codec_id = luaL_optinteger(L, 1, LUAT_AUDIO_DATA_CODEC_TYPE_MAX);
    uint8_t param = luaL_optinteger(L, 2, 0);
    uint8_t codec_id = org_codec_id & ~LUAT_AUDIO_DATA_CODEC_TYPE_HW;
    if (codec_id >= LUAT_AUDIO_DATA_CODEC_TYPE_MAX) {
        lua_pushinteger(L, 0);
        return 1;
    }
    const luat_audio_data_codec_opts_t *codec_opts = luat_audio_data_codec_find(org_codec_id);
    if (!codec_opts) {
        lua_pushinteger(L, 0);
        return 1;
    }
    switch (param) {
        case LUAT_AUDIO_DATA_CODEC_PARAM_ENCODE_INPUT_LEN:
            lua_pushinteger(L, codec_opts->encode_min_input_len);
            break;
        default:
            lua_pushinteger(L, 0);
            break;
    }
    return 1;
}

/*
注册一个外部音频设备作为驱动设备，例如air1103
@api audio_v2.regsiter_device(device_type, is_default_driver, param1, param2)
@int device_type 驱动设备，不同的设备类型会导致param1, param2参数的含义不同，device_type见audio_v2.DEVICE_xxx常量
@boolean is_default_driver 是否设置为默认驱动，即使这里填false，后续也可以用set_default_driver设置成默认驱动
@int param1
@int param2
@return boolean 成功返回true,否则返回false
@returb int 成功返回对应驱动的probe_id，失败返回值无意义
@note
--device_type对应param1,param2含义
--audio_v2.DEVICE_AIR1103，uart接口的air1103，param1为uart_id，param2无意义
@usage
--注册1个air1103设备，使用串口2，并且设置成默认驱动
local ret, driver_probe_id = audio_v2.regsiter_device(audio_v2.DEVICE_AIR1103, true, 2) 

*/
static int l_audio_regsiter_device(lua_State *L) {
    int ret = -LUAT_ERROR_PARAM_INVALID;
    luat_audio_driver_probe_t probe;
    int type = luaL_optinteger(L, 1, 0);
    uint8_t is_default_driver = lua_toboolean(L, 2);
    int param1 = luaL_optinteger(L, 3, 0);
    int param2 = luaL_optinteger(L, 4, 0);
    switch (type) {
        case LUAT_AUDIO_DRIVER_TYPE_AIR1103_UART:
            ret = luat_audio_device_register_air1103_uart(param1, &probe.probe_id);
            break;
        default:
            break;
    }
    if (!ret && is_default_driver) {
        luat_audio_driver_set_default(&probe);
    } 
    lua_pushboolean(L, !ret);
    lua_pushinteger(L, probe.probe_id);
    return 2;
}

/**
注册audio事件回调
@api    audio_v2.on(func)
@function 回调方法
@return nil 无返回值
@usage
audio_v2.on(function(request_index, event, param)
    log.info(request_index, event, param)
end)
--回调函数参数说明
---@param int 请求索引，如果是外部设备非音频数据消息，则为外部设备类型
---@param int 事件类型, 见audio_v2.REQUEST_xxx常量
---@param int or string 附加参数, 根据事件类型不同, 有不同的含义, 有如下组合
event和param可能出现的值
  audio_v2.REQUEST_START 	开始处理请求, param无意义
  audio_v2.REQUEST_NEED_NEW_DATA 	需要新的数据, param无意义
  audio_v2.REQUEST_GET_NEW_DATA 	获取到新数据, param为本次回调获取到的驱动数据大小 int
  audio_v2.REQUEST_DECODE_DONE 	    请求处理完成, param无意义
  audio_v2.REQUEST_END 	请求块处理完成, param无意义
  audio_v2.EXT_SRC_DONE 第三方音频源处理完成, param无意义
  audio_v2.DEVICE_DATA  外部设备音频数据, param为string
*/
static int l_audio_on(lua_State *L) {
	if (_l_audio.cb_ref != 0) {
		luaL_unref(L, LUA_REGISTRYINDEX, _l_audio.cb_ref);
		_l_audio.cb_ref = 0;
	}
	if (lua_isfunction(L, 1)) {
		lua_pushvalue(L, 1);    
		_l_audio.cb_ref = luaL_ref(L, LUA_REGISTRYINDEX);
	}
    return 0;
}
/**
判断请求块是否正在处理
@api audio_v2.is_busy(request_index)
@int request_index 请求索引
@return boolean 是否正在处理
@usage
local is_busy = audio_v2.is_busy(1)    --判断请求块1是否正在处理
*/
static int l_audio_is_request_busy(lua_State *L) {
    uint8_t request_index = luaL_optinteger(L, 1, 0);
    l_audio_request_t *l_req = &_l_audio.request_table[request_index];
    lua_pushboolean(L, l_req->is_busy);
    return 1;
}

/*
配置调试信息输出
@api audio_v2.debug(on_off)
@boolean true开 false关
@return
@usage
audio_v2.debug(true)	--开启调试信息输出
audio_v2.debug(false)	--关闭调试信息输出
*/
static int l_audio_set_debug(lua_State *L) {
	luat_audio_debug_switch(lua_toboolean(L, 1));
    return 0;
}

#ifdef LUAT_USE_AUDIO_TTS_PCM
#define LUAT_AUDIO_TTS_PCM_META "audio_v2.tts_pcm"
#define LUAT_AUDIO_TTS_PCM_READ_MAX 3200

typedef struct {
    luat_audio_tts_pcm_session_t *session;
} l_audio_tts_pcm_t;

static int l_audio_tts_pcm_gc(lua_State *L)
{
    l_audio_tts_pcm_t *handle = luaL_checkudata(L, 1, LUAT_AUDIO_TTS_PCM_META);
    luat_audio_tts_pcm_release(handle->session);
    handle->session = NULL;
    return 0;
}

/* Internal PCM source for exaudio; independent of audio playback request IDs. */
static int l_audio_tts_pcm_start(lua_State *L)
{
    size_t length = 0;
    if (lua_type(L, 1) != LUA_TSTRING) {
        lua_pushboolean(L, 0);
        lua_pushliteral(L, "invalid_text");
        return 2;
    }
    const char *text = lua_tolstring(L, 1, &length);
    /* Allocate the Lua owner before accepting a native worker. */
    l_audio_tts_pcm_t *handle = lua_newuserdata(L, sizeof(*handle));
    memset(handle, 0, sizeof(*handle));
    luaL_getmetatable(L, LUAT_AUDIO_TTS_PCM_META);
    lua_setmetatable(L, -2);
    luat_audio_tts_pcm_reason_t reason = luat_audio_tts_pcm_start(text, length, &handle->session);
    if (reason != LUAT_AUDIO_TTS_PCM_OK) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, luat_audio_tts_pcm_reason_name(reason));
        return 2;
    }
    lua_pushboolean(L, 1);
    lua_insert(L, -2);
    return 2;
}

static int l_audio_tts_pcm_read(lua_State *L)
{
    l_audio_tts_pcm_t *handle = luaL_checkudata(L, 1, LUAT_AUDIO_TTS_PCM_META);
    lua_Integer capacity = luaL_optinteger(L, 2, LUAT_AUDIO_TTS_PCM_READ_MAX);
    luaL_argcheck(L, capacity > 0 && capacity <= LUAT_AUDIO_TTS_PCM_READ_MAX, 2, "expected 1..3200 bytes");
    luaL_argcheck(L, handle->session != NULL, 1, "released TTS session");
    /* Temporary Lua-owned storage avoids a large buffer on the Lua task stack. */
    void *buffer = lua_newuserdata(L, (size_t)capacity);
    luat_audio_tts_pcm_state_t state;
    luat_audio_tts_pcm_reason_t reason;
    size_t length = luat_audio_tts_pcm_read(handle->session, buffer, (size_t)capacity, &state, &reason);
    lua_pushlstring(L, buffer, length);
    lua_pushstring(L, luat_audio_tts_pcm_state_name(state));
    if (reason == LUAT_AUDIO_TTS_PCM_OK) lua_pushnil(L);
    else lua_pushstring(L, luat_audio_tts_pcm_reason_name(reason));
    return 3;
}

static int l_audio_tts_pcm_stop(lua_State *L)
{
    l_audio_tts_pcm_t *handle = luaL_checkudata(L, 1, LUAT_AUDIO_TTS_PCM_META);
    luat_audio_tts_pcm_stop(handle->session);
    lua_pushboolean(L, 1);
    return 1;
}
#endif

#include "rotable2.h"
static const rotable_Reg_t reg_audio_v2[] =
{
    { "input",			ROREG_FUNC(l_audio_input)},
	{ "play",			ROREG_FUNC(l_audio_play)},
    { "tts",			ROREG_FUNC(l_audio_tts)},
#ifdef LUAT_USE_AUDIO_TTS_PCM
    { "tts_pcm_start",   ROREG_FUNC(l_audio_tts_pcm_start)},
    { "tts_pcm_read",    ROREG_FUNC(l_audio_tts_pcm_read)},
    { "tts_pcm_stop",    ROREG_FUNC(l_audio_tts_pcm_stop)},
#endif
    { "stop",			ROREG_FUNC(l_audio_stop)},
    { "pause",			ROREG_FUNC(l_audio_pause)},
    { "get_play_clock",	ROREG_FUNC(l_audio_get_play_clock)},
    { "stream",			ROREG_FUNC(l_audio_stream)},
    { "record",			ROREG_FUNC(l_audio_record)},
    {"make_head",			ROREG_FUNC(l_audio_make_head)},
    { "speech",			ROREG_FUNC(l_audio_speech)},
    { "extern_source",			ROREG_FUNC(l_audio_extern_source)},
    { "shutdown",			ROREG_FUNC(l_audio_shutdown)},
    { "config",			ROREG_FUNC(l_audio_config)},
    { "get_play_info",		ROREG_FUNC(l_audio_get_play_info)},
    { "is_all_done",			ROREG_FUNC(l_audio_is_request_all_done)},
#ifdef LUAT_USE_VOIP_AUDIO_PORT
    { "stop_driver",          ROREG_FUNC(l_audio_stop_driver)},
#endif
    { "is_busy",			ROREG_FUNC(l_audio_is_request_busy)},
    { "soft_volume",			ROREG_FUNC(l_audio_soft_volume)},
    { "make_probe_id",			ROREG_FUNC(l_audio_make_probe_id)},
    { "set_default_driver",			ROREG_FUNC(l_audio_set_default_driver)},
    { "get_driver_info",			ROREG_FUNC(l_audio_get_driver_info)},
    { "get_driver_id",			ROREG_FUNC(l_audio_get_driver_id)},
    { "get_driver_param",			ROREG_FUNC(l_audio_get_driver_param)},
    { "print_probe_id",			ROREG_FUNC(l_audio_print_probe_id)},
    { "config_pa_power_ctrl",		ROREG_FUNC(l_audio_config_pa_power_ctrl)},
    { "config_codec_power_ctrl",			ROREG_FUNC(l_audio_config_codec_power_ctrl)},
    { "get_codec_param",			ROREG_FUNC(l_audio_get_codec_param)},
    { "regsiter_device",			ROREG_FUNC(l_audio_regsiter_device)},
    { "on",				ROREG_FUNC(l_audio_on)},
    { "debug",			ROREG_FUNC(l_audio_set_debug)},
    //@const REQUEST_START number audio_v2.on回调函数传入消息值，表示开始处理请求块，可以传入更多数据
    { "REQUEST_START",			ROREG_INT(LUAT_AUDIO_REQUEST_EVENT_START)},
    //@const REQUEST_DRIVER_START number audio_v2.on回调函数传入消息值，表示请求块驱动开始
    { "REQUEST_DRIVER_START",			ROREG_INT(LUAT_AUDIO_REQUEST_EVENT_DRIVER_START)},
    //@const REQUEST_TTS_START number audio_v2.on回调函数传入消息值，表示请求块TTS开始
    { "REQUEST_TTS_START",			ROREG_INT(LUAT_AUDIO_REQUEST_EVENT_TTS_START)},
    //@const REQUEST_NEED_NEW_DATA number audio_v2.on回调函数传入消息值，表示请求块需要新的数据，需要传入新的数据
    { "REQUEST_NEED_NEW_DATA",			ROREG_INT(LUAT_AUDIO_REQUEST_EVENT_NEED_NEW_DATA)},
    //@const REQUEST_GET_NEW_DATA number audio_v2.on回调函数传入消息值，表示请求块获取新的数据
    { "REQUEST_GET_NEW_DATA",			ROREG_INT(LUAT_AUDIO_REQUEST_EVENT_GET_NEW_DATA)},
    //@const REQUEST_DECODE_DONE number audio_v2.on回调函数传入消息值，表示请求块解码完成
    { "REQUEST_DECODE_DONE",			ROREG_INT(LUAT_AUDIO_REQUEST_EVENT_DECODE_DONE)},
    //@const REQUEST_END number audio_v2.on回调函数传入消息值，表示请求块处理完成
    { "REQUEST_END",			ROREG_INT(LUAT_AUDIO_REQUEST_EVENT_END)},
    //@const EXT_SRC_DONE number audio_v2.on回调函数传入消息值，表示外部音频源处理完成
    { "EXT_SRC_DONE",			ROREG_INT(LUAT_AUDIO_REQUEST_EVENT_EXTERNAL_SOURCE_DECODE_DONE)},
    //@const DEVICE_DATA number audio_v2.on回调函数传入消息值，表示外部设备传入非音频数据，例如air1103的唤醒词
    { "DEVICE_DATA",			ROREG_INT(LUAT_AUDIO_DEVICE_EVENT_RX_DATA)},    
    //@const DRIVER_TYPE_NONE number 驱动类型无
    { "DRIVER_TYPE_NONE",			ROREG_INT(LUAT_AUDIO_DRIVER_TYPE_NONE)},
    //@const DRIVER_TYPE_I2S number 驱动类型I2S
    { "DRIVER_TYPE_I2S",			ROREG_INT(LUAT_AUDIO_DRIVER_TYPE_I2S)}, 
    //@const DRIVER_TYPE_DAC number 驱动类型DAC
    { "DRIVER_TYPE_DAC",			ROREG_INT(LUAT_AUDIO_DRIVER_TYPE_DAC)},
    //@const DRIVER_TYPE_ADC number 驱动类型ADC
    { "DRIVER_TYPE_ADC",			ROREG_INT(LUAT_AUDIO_DRIVER_TYPE_ADC)},
    //@const DRIVER_TYPE_USB number 驱动类型USB声卡
    { "DRIVER_TYPE_USB",			ROREG_INT(LUAT_AUDIO_DRIVER_TYPE_USB)},
    //@const DRIVER_TYPE_AIR1103_UART number 驱动类型Air1103设备，uart特殊协议
    { "DRIVER_TYPE_AIR1103_UART", ROREG_INT(LUAT_AUDIO_DRIVER_TYPE_AIR1103_UART)},
    //@const DATA_CODEC_TYPE_RAW number 编解码器类型RAW, 用于直接播放PCM数据流
    { "DATA_CODEC_TYPE_RAW",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_RAW)},
    //@const DATA_CODEC_TYPE_VOIP_PCM number SIP/VoIP专用PCM直通编解码器
    { "DATA_CODEC_TYPE_VOIP_PCM",	ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_VOIP_PCM)},
    //@const DATA_CODEC_TYPE_WAV number 编解码器类型WAV
    { "DATA_CODEC_TYPE_WAV",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_WAV)},
    //@const DATA_CODEC_TYPE_AMR_NB number 编解码器类型AMR_NB
    { "DATA_CODEC_TYPE_AMR_NB",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_AMR_NB)},
    //@const DATA_CODEC_TYPE_AMR_WB number 编解码器类型AMR_WB       
    { "DATA_CODEC_TYPE_AMR_WB",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_AMR_WB)},
    //@const DATA_CODEC_TYPE_TTS number 编解码器类型TTS
    { "DATA_CODEC_TYPE_TTS",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_TTS)},
    //@const DATA_CODEC_TYPE_MP3 number 编解码器类型MP3
    { "DATA_CODEC_TYPE_MP3",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_MP3)},
    //@const DATA_CODEC_TYPE_OPUS number 编解码器类型OPUS
    { "DATA_CODEC_TYPE_OPUS",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_OPUS)},
    //@const DATA_CODEC_TYPE_G711_ULAW number 编解码器类型G711_ULAW
    { "DATA_CODEC_TYPE_G711_ULAW",		ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_G711_ULAW)},
    //@const DATA_CODEC_TYPE_G711_ALAW number 编解码器类型G711_ALAW
    { "DATA_CODEC_TYPE_G711_ALAW",		ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_G711_ALAW)},
    //@const DATA_CODEC_TYPE_G729 number 编解码器类型G.729A, 8kHz单声道, 10字节/帧, 裸流无法自动识别需显式指定
    { "DATA_CODEC_TYPE_G729",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_G729)},
    //@const DATA_CODEC_TYPE_G722 number 编解码器类型G.722, 16kHz宽带单声道, 20ms帧: 640字节PCM↔160字节码流, 裸流无法自动识别需显式指定
    { "DATA_CODEC_TYPE_G722",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_G722)},
    //@const DATA_CODEC_TYPE_HW number 编解码器类型-硬件编解码器优先模式
    { "DATA_CODEC_TYPE_HW",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_TYPE_HW)},
    //@const DSP_TYPE_SPEEXDSP number dsp类型speexdsp
    { "DSP_TYPE_SPEEXDSP",			ROREG_INT(LUAT_AUDIO_DSP_TYPE_SPEEXDSP)},
    //@const CONFIG_PARAM_I2S_MODE number 驱动私有参数的I2S模式
    { "CFG_PARAM_I2S_MODE",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_PARAM_I2S_MODE)},
    //@const CONFIG_PARAM_I2S_FRAME_BITS number 驱动私有参数的I2S帧位宽，需要和外部codec匹配
    { "CFG_PARAM_I2S_FRAME_BITS",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_PARAM_I2S_FRAME_BITS)},
    //@const CONFIG_PARAM_I2S_CHANNEL_TYPE number 驱动私有参数的I2S通道类型，需要和外部codec匹配
    { "CFG_PARAM_I2S_CHANNEL_TYPE",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_PARAM_I2S_CHANNEL_TYPE)},
    //@const CONFIG_PARAM_DAC_BIT_WIDTH number 驱动私有参数的DAC位宽
    { "CFG_PARAM_DAC_BIT_WIDTH",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_PARAM_DAC_BIT_WIDTH)},
    //@const CFG_PARAM_AIR1103_VOL number Air1103的播放音量，1~31
    { "CFG_PARAM_AIR1103_VOL",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_PARAM_AIR1103_VOL)},
    //@const CFG_PARAM_ADC_DIG_GAIN number 内置ADC麦克风数字增益参数，取值范围0~0x3f，默认值0x2d
    { "CFG_PARAM_ADC_DIG_GAIN",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_PARAM_ADC_DIG_GAIN)},
    //@const CFG_PARAM_ADC_ANA_GAIN number 内置ADC麦克风模拟增益参数，取值范围0~0x0f，默认值0
    { "CFG_PARAM_ADC_ANA_GAIN",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_PARAM_ADC_ANA_GAIN)},

    //@const CONFIG_VALUE_I2S_MODE_I2S number 驱动私有参数的I2S模式可选值，I2S标准模式
    { "CFG_VALUE_I2S_MODE_I2S",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_VALUE_I2S_MODE_I2S)},
    //@const CONFIG_VALUE_I2S_MODE_LSB number 驱动私有参数的I2S模式可选值，LSB
    { "CFG_VALUE_I2S_MODE_LSB",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_VALUE_I2S_MODE_LSB)},
    //@const CONFIG_VALUE_I2S_MODE_MSB number 驱动私有参数的I2S模式可选值，MSB
    { "CFG_VALUE_I2S_MODE_MSB",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_VALUE_I2S_MODE_MSB)},
    //@const CONFIG_VALUE_I2S_MODE_PCMS number 驱动私有参数的I2S模式可选值，PCMS
    { "CFG_VALUE_I2S_MODE_PCMS",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_VALUE_I2S_MODE_PCMS)},
    //@const CONFIG_VALUE_I2S_MODE_PCML number 驱动私有参数的I2S模式可选值，PCML
    { "CFG_VALUE_I2S_MODE_PCML",			ROREG_INT(LUAT_AUDIO_DRIVER_CONFIG_VALUE_I2S_MODE_PCML)},
    //@const CONFIG_VALUE_I2S_CHANNEL_TYPE_LEFT number 驱动私有参数的I2S通道类型可选值，左声道
    { "CFG_VALUE_I2S_CHANNEL_TYPE_LEFT",			ROREG_INT(LUAT_AUDIO_CHANNEL_LEFT)},
    //@const CONFIG_VALUE_I2S_CHANNEL_TYPE_RIGHT number 驱动私有参数的I2S通道类型可选值，右声道
    { "CFG_VALUE_I2S_CHANNEL_TYPE_RIGHT",			ROREG_INT(LUAT_AUDIO_CHANNEL_RIGHT)},
    //@const CONFIG_VALUE_I2S_CHANNEL_TYPE_STEREO number 驱动私有参数的I2S通道类型可选值，立体声
    { "CFG_VALUE_I2S_CHANNEL_TYPE_STEREO",			ROREG_INT(LUAT_AUDIO_CHANNEL_STEREO)},
    //@const DRIVER_PARAM_TX_MAX_LEN number 驱动放音单个buffer最大长度
    { "DRIVER_PARAM_TX_MAX_LEN",			ROREG_INT(LUAT_AUDIO_DRIVER_PARAM_TX_MAX_LEN)},
    //@const DRIVER_PARAM_RX_MAX_LEN number 驱动录音单个buffer最大长度
    { "DRIVER_PARAM_RX_MAX_LEN",			ROREG_INT(LUAT_AUDIO_DRIVER_PARAM_RX_MAX_LEN)},
    //@const DATA_CODEC_PARAM_ENCODE_INPUT_LEN number 编码1帧需要的输入数据长度
    { "DATA_CODEC_PARAM_ENCODE_INPUT_LEN",			ROREG_INT(LUAT_AUDIO_DATA_CODEC_PARAM_ENCODE_INPUT_LEN)},
    //@const DEVICE_AIR1103 number 外部驱动设备类型Air1103设备，uart特殊协议
    { "DEVICE_AIR1103", ROREG_INT(LUAT_AUDIO_DRIVER_TYPE_AIR1103_UART)},
	{ NULL,            ROREG_INT(0)}
};

LUAMOD_API int luaopen_audio_v2( lua_State *L ) {
#ifdef LUAT_USE_AUDIO_TTS_PCM
    if (luaL_newmetatable(L, LUAT_AUDIO_TTS_PCM_META)) {
        lua_pushcfunction(L, l_audio_tts_pcm_gc);
        lua_setfield(L, -2, "__gc");
    }
    lua_pop(L, 1);
#endif
    luat_newlib2(L, reg_audio_v2);
    return 1;
}

void l_audio_init(void)
{
    LUAT_INIT_LLIST_HEAD(&_l_audio.request_free_list);
    LUAT_INIT_LLIST_HEAD(&_l_audio.request_busy_list);
    for(uint32_t i = 0; i < LUAT_AUDIO_REQUEST_MAX; i++)
    {
        _l_audio.request_table[i].self_index = i;
        luat_llist_add_tail(&_l_audio.request_table[i].node, &_l_audio.request_free_list);
    }
    LUAT_INIT_LLIST_HEAD(&_l_audio.extern_source_free_list);
    LUAT_INIT_LLIST_HEAD(&_l_audio.extern_source_busy_list);
    for(uint32_t i = 0; i < LUAT_AUDIO_EXTERN_SOURCE_MAX; i++)
    {
        _l_audio.extern_source_table[i].self_index = i;
        luat_llist_add_tail(&_l_audio.extern_source_table[i].node, &_l_audio.extern_source_free_list);
    }
    _l_audio.record_fifo = luat_fifo_create(LUAT_AUDIO_CHANNEL_RECORD_FIFO_DEFAULT_SIZE_POWER);
}

#endif
