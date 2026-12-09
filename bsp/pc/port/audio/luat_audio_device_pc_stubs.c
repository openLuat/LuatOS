/*
 * PC 模拟器不编译 components/multimedia/audio/device/（air1103 是 UART 外挂
 * 音频硬件驱动，PC 侧无对应物）。这里补上 Lua 绑定 luat_lib_audio.c 引用的
 * 符号，行为与 gmssl stubs 一致：提示未支持并返回失败。
 */
#include "luat_base.h"
#include "luat_audio_device.h"
#define LUAT_LOG_TAG "audio_dev"
#include "luat_log.h"

int luat_audio_device_register_air1103_uart(uint8_t uart_id, uint32_t *probe_id)
{
    (void)uart_id;
    if (probe_id) *probe_id = 0;
    LLOGW("air1103 uart audio device not supported on PC simulator");
    return -1;
}
