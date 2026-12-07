#include "luat_audio_device.h"
#include "luat_common_api.h"
#include "luat_malloc.h"
#include "luat_mem.h"
#include "luat_rtos.h"
#include "luat_uart.h"
#define LUAT_LOG_TAG "air1103"
#include "luat_log.h"

typedef struct {
	luat_audio_driver_ctrl_t *ctrl;
    luat_rtos_timer_t tx_timer;
    union {
        uint8_t *tx_data_byte;
        uint32_t *tx_data;
    };
    uint16_t rx_frame_len;
    uint8_t rx_frame_buff[600];
    uint8_t tx_frame_buff[400];
	uint8_t bus_id;
    uint8_t tx_block_nums;
    uint8_t is_uart_opened:1;
    uint8_t rx_enable:1;
} luat_audio_device_air1103_private_data_t;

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
    air1103->tx_frame_buff[2] = len >> 8;
    air1103->tx_frame_buff[3] = len % 0xff;
    air1103->tx_frame_buff[4] = cmd[0];
    air1103->tx_frame_buff[5] = cmd[1];
    memcpy(air1103->tx_frame_buff + 6, pcm_data, len);
    air1103->tx_frame_buff[len + 6] = _sum8(air1103->tx_frame_buff, len + 6);
    return luat_uart_write(air1103->bus_id, air1103->tx_frame_buff, len + 7);
}

static int _air1103_unpack_rx_frame(luat_audio_device_air1103_private_data_t *air1103, uint8_t cmd[2], uint8_t **pcm_data)
{
    uint8_t check_sum = _sum8(air1103->rx_frame_buff, air1103->rx_frame_len - 1);
    uint16_t len = air1103->rx_frame_buff[2];
    len = (len << 8) + air1103->rx_frame_buff[3];
    if ((len != air1103->rx_frame_len - 7) || (check_sum != air1103->rx_frame_buff[air1103->rx_frame_len - 1])) {
        LLOGD("air1103 rx frame error len %u/%u sum %x/%x", len, air1103->rx_frame_len - 6, check_sum, air1103->rx_frame_buff[air1103->rx_frame_len - 1]);
        return -LUAT_ERROR_OPERATION_FAILED;
    }
    cmd[0] = air1103->tx_frame_buff[4];
    cmd[1] = air1103->tx_frame_buff[5];
    if (len) {
        *pcm_data = &air1103->tx_frame_buff[6];
    } else {
        *pcm_data = NULL;
    }
    return len;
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
    int ret = luat_rtos_timer_create(&air1103->tx_timer);
    if (ret) return ret;
    // uart.id = private_data->bus_id;
	// return luat_uart_setup(&uart);
    return LUAT_ERROR_NONE;
}

static void _air1103_uart_recv_callback(int uart_id, uint32_t data_len)
{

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
                .bufsz = 0x8000,
            };
            uart.id = air1103->bus_id;
            int ret = luat_uart_setup(&uart);
            if (ret) return ret;
            air1103->is_uart_opened = 1;
            ret = luat_uart_ctrl(uart.id, LUAT_UART_SET_RECV_CALLBACK, _air1103_uart_recv_callback);
            return ret;
        }
        LLOGI("air1103 uart already opened");
        return LUAT_ERROR_NONE;
    }
	return -LUAT_ERROR_PERMISSION_DENIED;
}

static int _air1103_modify(struct luat_audio_driver_ctrl *ctrl, uint32_t sample_rate, uint8_t data_bits, uint8_t channel, uint8_t is_rx_dir)
{
    if (!ctrl->driver_data) {
        return -LUAT_ERROR_PERMISSION_DENIED;
    }
	if (is_rx_dir) {
		ctrl->rx_param.sample_rate = 16000;
        ctrl->rx_param.channel_nums = 1;
		ctrl->rx_param.is_signed = 1;
		ctrl->rx_param.data_align = 2;
	} else {
		ctrl->rx_param.sample_rate = 16000;
        ctrl->rx_param.channel_nums = 1;
		ctrl->rx_param.is_signed = 1;
		ctrl->rx_param.data_align = 2;
	}
    return LUAT_ERROR_NONE;
}

static LUAT_RT_RET_TYPE _air1103_tx(LUAT_RT_CB_PARAM)
{
    struct luat_audio_driver_ctrl *ctrl = (struct luat_audio_driver_ctrl *)param;
    if (!ctrl->driver_data) {
        LLOGD("");
    }
}

static int _air1103_tx_loop(struct luat_audio_driver_ctrl *ctrl, uint32_t **play_buff, uint32_t one_block_len, uint32_t block_num)
{
    if (!ctrl->driver_data) {
        return -LUAT_ERROR_PERMISSION_DENIED;
    }
    luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
    ctrl->one_play_block_len = 320;
    if (air1103->tx_block_nums != block_num) {
        if (air1103->tx_data) {
            luat_heap_free(air1103->tx_data);
            air1103->tx_data = NULL;
        }
        air1103->tx_block_nums = 0;
        LLOGD("tx buffer %u * %u",ctrl->one_play_block_len, block_num);
        air1103->tx_data = luat_heap_calloc(ctrl->one_play_block_len, block_num);
        if (!air1103->tx_data) {
            return -LUAT_ERROR_NO_MEMORY;
        }
        air1103->tx_block_nums = block_num;
        luat_rtos_timer_start(air1103->tx_timer, 10, 1, _air1103_tx, ctrl);
    }
    return LUAT_ERROR_NONE;
}

static int _air1103_rx_loop(struct luat_audio_driver_ctrl *ctrl, uint32_t **record_buff, uint32_t one_block_len, uint32_t block_num)
{
	if (!ctrl->driver_data) {
        return -LUAT_ERROR_PERMISSION_DENIED;
    }
    luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
    uint32_t cr = luat_rtos_entry_critical();
    air1103->rx_enable = 1;
    luat_rtos_exit_critical(cr);
    return LUAT_ERROR_NONE;
}

static void _air1103_stop(struct luat_audio_driver_ctrl *ctrl)
{
    if (ctrl->driver_data) {
        luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
        luat_rtos_timer_stop(air1103->tx_timer);
        uint32_t cr = luat_rtos_entry_critical();
        air1103->rx_enable = 0;
        luat_rtos_exit_critical(cr);
        ctrl->play_buff = NULL;
        ctrl->record_buff = NULL;
    }

}

static void _air1103_deactivate(struct luat_audio_driver_ctrl *ctrl)
{
	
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
    if (ctrl->driver_data) {
        luat_audio_device_air1103_private_data_t *air1103 = (luat_audio_device_air1103_private_data_t *)ctrl->driver_data;
        _air1103_stop(ctrl);
        _air1103_deactivate(ctrl);
        luat_rtos_timer_delete(air1103->tx_timer);
        luat_heap_free(ctrl->driver_data);
        ctrl->driver_data = NULL;
    }
}

static const luat_audio_driver_opts_t _audio_air1103_uart_opts = {
	.init = _air1103_init,
	.deinit = _air1103_deinit,
	.config_private_param = NULL,
	.activate = _air1103_activate,
	.modify_audio_common_param = _air1103_modify,
	.dac_data_align = NULL,
	.fill = luat_audio_driver_fill_default,
	.start_tx_loop = _air1103_tx_loop,
	.start_rx_loop = _air1103_rx_loop,
	.stop = _air1103_stop,
	.deactivate = _air1103_deactivate,
	.tx_one_block_max_len = 320,
	.rx_one_block_max_len = 320,
	.support_tx_loop = 1,
	.support_rx_loop = 1,
	.support_full_loop = 0,
	.support_continue = 0,
	.is_tx_signed = 1,
	.is_rx_signed = 1,
};

int luat_audio_device_register_air1103_uart(uint8_t uart_id)
{
    struct luat_audio_driver_probe _probe = {
        .tx_bus_type = LUAT_AUDIO_DRIVER_TYPE_AIR1103_UART,
        .tx_bus_id = uart_id,
        .rx_bus_type = LUAT_AUDIO_DRIVER_TYPE_AIR1103_UART,
        .rx_bus_id = uart_id,
    };
    luat_audio_device_air1103_private_data_t *air1103 = luat_heap_calloc(1, sizeof(luat_audio_device_air1103_private_data_t));
    if (!air1103) return -LUAT_ERROR_NO_MEMORY;
    air1103->bus_id = uart_id;
    air1103->tx_frame_buff[0] = 0x55;
    air1103->tx_frame_buff[1] = 0xAA;
    int ret = luat_audio_driver_register(&_audio_air1103_uart_opts, _probe, air1103);
    if (ret) {
        luat_heap_free(air1103);
    }
    return ret;
}