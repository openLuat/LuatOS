#include "luat_base.h"
#include "luat_audio_device.h"
#include "luat_common_api.h"
#include "luat_malloc.h"
#include "luat_mem.h"
#include "luat_rtos.h"
#include "luat_rtos_legacy.h"
#include "luat_uart.h"
#include <string.h>
#define LUAT_LOG_TAG "air1103"
#include "luat_log.h"

#define AIR1103_MAX_NUMS    2
#define AIR1103_TX_PCM_DATA_LEN (320ul)
enum {
    AIR1103_EVENT_RX_DATA = 1,
};

typedef struct {
	luat_audio_driver_ctrl_t *ctrl;
    luat_rtos_timer_t tx_timer;
    luat_rtos_timer_t rx_check_timer;
    luat_rtos_mutex_t tx_locker;
    union {
        uint8_t *tx_data_byte;
        uint32_t *tx_data;
    };
    uint16_t tx_cache_total_byte;
    uint16_t tx_done_byte;
    uint16_t rx_frame_len;
    uint8_t rx_frame_buff[1600];
    uint8_t tx_frame_buff[400];
	uint8_t bus_id;
    uint8_t speaker_vol;
    uint8_t is_uart_opened:1;
    uint8_t is_tx_half_done:1;
    uint8_t rx_enable:1;
    uint8_t tx_enable:1;
    uint8_t inited:1;
} luat_audio_device_air1103_private_data_t;

static luat_audio_device_air1103_private_data_t *_air1103_data_table[AIR1103_MAX_NUMS];
static luat_rtos_task_handle _air1103_task_handle;

static uint8_t _sum8(const uint8_t *p, uint32_t n)
{
    uint8_t s = 0;
    for (uint32_t i = 0; i < n; i++) {
        s += p[i];
    }
    return s;
}

static int _air1103_packet_tx_frame(luat_audio_device_air1103_private_data_t *air1103, uint16_t len, uint8_t cmd[2], uint8_t *pcm_data)
{
    int ret = -LUAT_ERROR_PERMISSION_DENIED;
    luat_rtos_mutex_lock(air1103->tx_locker, LUAT_WAIT_FOREVER);
    if (air1103->is_uart_opened) {
        air1103->tx_frame_buff[2] = len >> 8;
        air1103->tx_frame_buff[3] = len & 0xff;
        air1103->tx_frame_buff[4] = cmd[0];
        air1103->tx_frame_buff[5] = cmd[1];
        memcpy(air1103->tx_frame_buff + 6, pcm_data, len);
        air1103->tx_frame_buff[len + 6] = _sum8(air1103->tx_frame_buff, len + 6);
        ret = luat_uart_write(air1103->bus_id, air1103->tx_frame_buff, len + 7);
    }
    luat_rtos_mutex_unlock(air1103->tx_locker);
    return ret;
}

static LUAT_RT_RET_TYPE _air1103_rx_check_timeout(LUAT_RT_CB_PARAM)
{
    LLOGD("rx no data");
    struct luat_audio_driver_ctrl *ctrl = (struct luat_audio_driver_ctrl *)param;
    luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
    uint8_t cmd[2] = {0x02, 0x05};
    uint8_t temp[1] = {0x00};
    _air1103_packet_tx_frame(air1103, 1, cmd, temp);
    luat_start_rtos_timer(air1103->rx_check_timer, 3000, 0);
}


static int _air1103_init(struct luat_audio_driver_ctrl *ctrl)
{
    // luat_uart_t uart = {
    //     .id = 0,
    //     .baud_rate = 2000000,
    //     .data_bits = 8,
    //     .stop_bits = 1,
    //     .parity    = 0,
	// 	.bufsz = 0x8000,
    // };
	luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
	air1103->ctrl = ctrl;
    if (!air1103->inited) {
        luat_rtos_timer_create(&air1103->tx_timer);
        air1103->rx_check_timer = luat_create_rtos_timer(_air1103_rx_check_timeout, ctrl, NULL);
        luat_rtos_mutex_create(&air1103->tx_locker);
        air1103->inited = 1;
    }

    // uart.id = private_data->bus_id;
	// return luat_uart_setup(&uart);
    return LUAT_ERROR_NONE;
}

static int _air1103_config_private_param(struct luat_audio_driver_ctrl *ctrl, uint32_t param, uint32_t value1, uint32_t value2)
{
    if (ctrl->driver_data) {
        luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
        switch (param)
        {
        case LUAT_AUDIO_DRIVER_CONFIG_PARAM_AIR1103_VOL:
            air1103->speaker_vol = value1;
            if (air1103->speaker_vol <= 31) {
                uint8_t cmd_vol[2] = {0x02, 0x03};
                _air1103_packet_tx_frame(air1103, 1, cmd_vol, &air1103->speaker_vol);
                LLOGD("speaker vol %d", air1103->speaker_vol);
            }

            return LUAT_ERROR_NONE;
        default:
            break;
        }
    }
	return -LUAT_ERROR_PERMISSION_DENIED;
}

static void _air1103_uart_recv_callback(int uart_id, uint32_t data_len)
{
    if (data_len > 0) {
        for (uint32_t i = 0; i < AIR1103_MAX_NUMS; i++) {
            if (_air1103_data_table[i] && (_air1103_data_table[i]->bus_id == uart_id)) {
                if (_air1103_data_table[i]->rx_enable) {
                    luat_start_rtos_timer(_air1103_data_table[i]->rx_check_timer, 20, 1);
                }
                luat_rtos_event_send(_air1103_task_handle, AIR1103_EVENT_RX_DATA, uart_id, (uint32_t)_air1103_data_table[i], 0, 0);
                return;
            }
        }
    }
}

static int _air1103_activate(struct luat_audio_driver_ctrl *ctrl)
{
    if (ctrl->driver_data) {
        luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
        if (!air1103->is_uart_opened) {
            luat_uart_t uart = {
                .id = 0,
                .baud_rate = 2000000,
                .data_bits = 8,
                .stop_bits = 1,
                .parity    = 0,
                .bufsz = 0x2000,
                .error_drop = LUAT_UART_RX_ERROR_DROP_DATA,
            };
            uart.id = air1103->bus_id;
            int ret = luat_uart_setup(&uart);
            if (ret) return ret;
            air1103->is_uart_opened = 1;
            luat_uart_ctrl(uart.id, LUAT_UART_SET_RECV_CALLBACK, _air1103_uart_recv_callback);
            return ret;
        }
        LLOGI("air1103 uart already opened");
        return LUAT_ERROR_NONE;
    }
	return -LUAT_ERROR_PERMISSION_DENIED;
}

static int _air1103_modify(struct luat_audio_driver_ctrl *ctrl, uint32_t sample_rate, uint8_t data_bits, uint8_t channel, uint8_t is_rx_dir)
{
	if (is_rx_dir) {
		ctrl->rx_param.sample_rate = 16000;
        ctrl->rx_param.channel_nums = 1;
		ctrl->rx_param.is_signed = 1;
		ctrl->rx_param.data_align = 2;
	} else {
		ctrl->tx_param.sample_rate = 16000;
        ctrl->tx_param.channel_nums = 1;
		ctrl->tx_param.is_signed = 1;
		ctrl->tx_param.data_align = 2;
	}
    return LUAT_ERROR_NONE;
}

static LUAT_RT_RET_TYPE _air1103_tx(LUAT_RT_CB_PARAM)
{
    struct luat_audio_driver_ctrl *ctrl = (struct luat_audio_driver_ctrl *)param;
    luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
    if (!air1103->tx_enable) return;
    air1103->is_tx_half_done = !air1103->is_tx_half_done;
    if (!air1103->is_tx_half_done) {
        luat_audio_driver_event_callback(LUAT_AUDIO_DRIVER_EVENT_TX_ONE_BLOCK_DONE, NULL, 0, ctrl);
    }
    air1103->tx_done_byte += AIR1103_TX_PCM_DATA_LEN;
    if (air1103->tx_done_byte >= air1103->tx_cache_total_byte) {
        air1103->tx_done_byte = 0;
    }
    uint8_t cmd[2] = {0x20, 0x81};
    _air1103_packet_tx_frame(air1103, AIR1103_TX_PCM_DATA_LEN, cmd, air1103->tx_data_byte + air1103->tx_done_byte);

}

static int _air1103_tx_loop(struct luat_audio_driver_ctrl *ctrl, uint32_t **play_buff, uint32_t one_block_len, uint32_t block_num)
{
    if (!ctrl->driver_data) {
        LLOGD("no driver data? %x", ctrl->driver_data);
        return -LUAT_ERROR_PERMISSION_DENIED;
    }
    luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
    ctrl->one_play_block_len = 640;
    if (air1103->tx_cache_total_byte != (ctrl->one_play_block_len * block_num)) {
        if (air1103->tx_data) {
            luat_heap_free(air1103->tx_data);
            air1103->tx_data = NULL;
        }
        air1103->tx_cache_total_byte = 0;
        LLOGD("tx buffer %u * %u",ctrl->one_play_block_len, block_num);
        air1103->tx_data = luat_heap_calloc(ctrl->one_play_block_len, block_num);
        if (!air1103->tx_data) {
            return -LUAT_ERROR_NO_MEMORY;
        }
        air1103->tx_cache_total_byte = ctrl->one_play_block_len * block_num;
    }
    air1103->tx_done_byte = 0;
    *play_buff = air1103->tx_data;
    air1103->tx_enable = 1;
    if (air1103->speaker_vol <= 31) {
        uint8_t cmd_vol[2] = {0x02, 0x03};
        _air1103_packet_tx_frame(air1103, 1, cmd_vol, &air1103->speaker_vol); 
        LLOGD("vol %d", air1103->speaker_vol);
    }
    air1103->is_tx_half_done = 0;
    uint8_t cmd[2] = {0x20, 0x81};
    _air1103_packet_tx_frame(air1103, AIR1103_TX_PCM_DATA_LEN, cmd, air1103->tx_data_byte + air1103->tx_done_byte);
    luat_rtos_timer_start(air1103->tx_timer, 10, 1, _air1103_tx, ctrl);
    return LUAT_ERROR_NONE;
}

static int _air1103_rx_loop(struct luat_audio_driver_ctrl *ctrl, uint32_t **record_buff, uint32_t one_block_len, uint32_t block_num)
{
	if (!ctrl->driver_data) {
        return -LUAT_ERROR_PERMISSION_DENIED;
    }
    luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
    uint32_t cr = luat_rtos_entry_critical();
    air1103->rx_frame_len = 0;
    air1103->rx_enable = 1;
    luat_rtos_exit_critical(cr);
    luat_start_rtos_timer(air1103->rx_check_timer, 40, 0);
    return LUAT_ERROR_NONE;
}

static void _air1103_stop(struct luat_audio_driver_ctrl *ctrl)
{
    if (ctrl->driver_data) {
        luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
        air1103->tx_enable = 0;
        luat_rtos_timer_stop(air1103->tx_timer);
        luat_rtos_timer_stop(air1103->rx_check_timer);
        uint32_t cr = luat_rtos_entry_critical();
        air1103->rx_enable = 0;
        luat_rtos_exit_critical(cr);
        ctrl->play_buff = NULL;
        ctrl->record_buff = NULL;
    }

}

static void _air1103_deactivate(struct luat_audio_driver_ctrl *ctrl)
{
	_air1103_stop(ctrl);
    if (ctrl->driver_data) {
        luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
        if (air1103->is_uart_opened) {
            luat_uart_close(air1103->bus_id);
            air1103->is_uart_opened = 0;
        }
    }
}

static void _air1103_deinit(struct luat_audio_driver_ctrl *ctrl)
{
    _air1103_deactivate(ctrl);
}

static const luat_audio_driver_opts_t _audio_air1103_uart_opts = {
	.init = _air1103_init,
	.deinit = _air1103_deinit,
	.config_private_param = _air1103_config_private_param,
	.activate = _air1103_activate,
	.modify_audio_common_param = _air1103_modify,
	.dac_data_align = NULL,
	.fill = luat_audio_driver_fill_default,
	.start_tx_loop = _air1103_tx_loop,
	.start_rx_loop = _air1103_rx_loop,
	.stop = _air1103_stop,
	.deactivate = _air1103_deactivate,
	.tx_one_block_max_len = 640,
	.rx_one_block_max_len = 640,
    .resample_data_rate = 50,
	.support_tx_loop = 1,
	.support_rx_loop = 1,
	.support_full_loop = 0,
	.support_continue = 0,
	.is_tx_signed = 1,
	.is_rx_signed = 1,
    .is_self_aec = 1,
    .is_fixed_sample_rate = 1,
};

static void _air1103_task(void *param) 
{
    luat_event_t out_event;
    luat_audio_device_air1103_private_data_t *air1103 = NULL;
    uint8_t uart_id, need_more_data;
    int data_len;
    while (1) {
        luat_rtos_event_recv(_air1103_task_handle, 0, &out_event, NULL, LUAT_WAIT_FOREVER);
        switch (out_event.id) {
        case AIR1103_EVENT_RX_DATA:
            uart_id = out_event.param1;
            air1103 = (luat_audio_device_air1103_private_data_t *)out_event.param2;
            if (air1103->rx_enable) {

                do {
                    data_len = luat_uart_read(uart_id, air1103->rx_frame_buff + air1103->rx_frame_len, 519);
                    air1103->rx_frame_len += data_len;
                    need_more_data = 0;
                    // LLOGD("test rx %d/%d", data_len, air1103->rx_frame_len);
                    do {
                        if (air1103->rx_frame_len < 7) {
                            need_more_data = 1;
                            break;
                        }
                        if (air1103->rx_frame_buff[0] == 0x55 && air1103->rx_frame_buff[1] == 0xAA) {
                            uint16_t len = air1103->rx_frame_buff[2];
                            len = (len << 8) + air1103->rx_frame_buff[3];
                            if (len > 1024) {
                                LLOGE("frame len error %u", len);
                                air1103->rx_frame_len--; //重新开始找0x55,0xAA
                                memmove(air1103->rx_frame_buff, air1103->rx_frame_buff + 1, air1103->rx_frame_len);
                            } else {
                                if (air1103->rx_frame_len >= (len + 7)) {
                                    uint8_t check_sum = _sum8(air1103->rx_frame_buff, len + 6);
                                    if (check_sum != air1103->rx_frame_buff[len + 6]) {
                                        LLOGE("air1103 rx frame error sum %x/%x", check_sum, air1103->rx_frame_buff[len + 6]);
                                        air1103->rx_frame_len--; //重新开始找0x55,0xAA
                                        memmove(air1103->rx_frame_buff, air1103->rx_frame_buff + 1, air1103->rx_frame_len);
                                    } else {
                                        if ((air1103->rx_frame_buff[4] == 0x20) && (air1103->rx_frame_buff[5] == 0x80)) {
                                            luat_audio_driver_event_callback(LUAT_AUDIO_DRIVER_EVENT_RX_ONE_BLOCK_DONE, &air1103->rx_frame_buff[6], len, air1103->ctrl);
                                        } else {
                                            luat_audio_driver_event_callback(LUAT_AUDIO_DRIVER_EVENT_DEVICE_DATA, &air1103->rx_frame_buff[6], len, air1103->ctrl);
                                        }
                                        air1103->rx_frame_len -= (len + 7);
                                        if (air1103->rx_frame_len) memmove(air1103->rx_frame_buff, air1103->rx_frame_buff + len + 7, air1103->rx_frame_len);
                                    }
                                } else {
                                    // LLOGD("air1103 rx frame need more data %u/%u %x,%x", air1103->rx_frame_len, (len + 7), air1103->rx_frame_buff[4], air1103->rx_frame_buff[5]);
                                    need_more_data = 1;
                                }
                            }
                        } else {
                            LLOGD("air1103 rx frame error head %x/%x", air1103->rx_frame_buff[0], air1103->rx_frame_buff[1]);
                            uint16_t index = 1;
                            uint8_t find = 0;
                            while (index < (air1103->rx_frame_len - 1)){
                                if ((air1103->rx_frame_buff[index] == 0x55) && (air1103->rx_frame_buff[index + 1] == 0xAA)) {
                                    LLOGD("air1103 rx frame find head in pos %d", index);
                                    find = 1;
                                    memmove(air1103->rx_frame_buff, air1103->rx_frame_buff + index, air1103->rx_frame_len - index);
                                    air1103->rx_frame_len -= index;
                                    break;
                                }
                                index++;
                            }
                            if (!find) {
                                if (air1103->rx_frame_buff[air1103->rx_frame_len - 1] == 0x55) {
                                    air1103->rx_frame_buff[0] = 0x55;
                                    air1103->rx_frame_len = 1;
                                    need_more_data = 1;
                                } else {
                                    air1103->rx_frame_len = 0;
                                }
                            }
                        }
                    } while (!need_more_data && air1103->rx_frame_len);

                } while (data_len > 0);
            } else {
                luat_uart_clear_rx_cache(uart_id);
            }
            break;
        default:
            break;
        }

    }



}

int luat_audio_device_register_air1103_uart(uint8_t uart_id, uint32_t *probe_id)
{
    struct luat_audio_driver_probe _probe = {
        .tx_bus_type = LUAT_AUDIO_DRIVER_TYPE_AIR1103_UART,
        .tx_bus_id = uart_id,
        .rx_bus_type = LUAT_AUDIO_DRIVER_TYPE_AIR1103_UART,
        .rx_bus_id = uart_id,
    };
    luat_audio_device_air1103_private_data_t *air1103 = NULL;
    luat_rtos_task_suspend_all();
    uint32_t index;
    for (int i = 0; i < AIR1103_MAX_NUMS; i++) {
        if (!_air1103_data_table[i]) {
            air1103 = luat_heap_calloc(1, sizeof(luat_audio_device_air1103_private_data_t));
            if (!air1103) {
                luat_rtos_task_resume_all();
                return -LUAT_ERROR_NO_MEMORY;
            }
            _air1103_data_table[i] = air1103;
            index = i;
            air1103->speaker_vol = 0xff;
            luat_rtos_task_resume_all();
            LLOGD("air1103 device slot %d alloc %x", i, _air1103_data_table[i]);
			goto FIND;
        }
    }
    luat_rtos_task_resume_all();
    LLOGD("air1103 device register failed, no free slot");
    return -LUAT_ERROR_NO_MEMORY;
FIND:
    air1103->bus_id = uart_id;
    air1103->tx_frame_buff[0] = 0x55;
    air1103->tx_frame_buff[1] = 0xAA;
    int ret = luat_audio_driver_register(&_audio_air1103_uart_opts, _probe, air1103);
    if (ret) {
        luat_heap_free(air1103);
        _air1103_data_table[index] = NULL;
    } else {
        *probe_id = _probe.probe_id;
    }
    if (!_air1103_task_handle) {
        luat_rtos_task_create(&_air1103_task_handle, 4096, 95, "air1103", _air1103_task, NULL, 16);
    }
    return ret;
}