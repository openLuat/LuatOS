#include "luat_base.h"
#include "luat_audio_channel.h"
#include "luat_audio_define.h"
#include "luat_common_api.h"
#include "luat_rtos.h"
#include "luat_rtos_legacy.h"
#include <stdint.h>
#define LUAT_LOG_TAG "audio_ch"
#include "luat_log.h"

#ifdef LUAT_CSDK_CONFIG_FILE
#include LUAT_CSDK_CONFIG_FILE
#endif

int luat_audio_channel_create_fifo(luat_audio_channel_t *channel, uint32_t play_fifo_size_power, uint32_t record_fifo_size_power, uint32_t low_level, uint32_t high_level)
{
    if (!channel) {
        return -LUAT_ERROR_PARAM_INVALID;
    }
    if (!play_fifo_size_power) {
        play_fifo_size_power = LUAT_AUDIO_CHANNEL_PLAY_FIFO_DEFAULT_SIZE_POWER;
    }
    if (!record_fifo_size_power) {
        record_fifo_size_power = LUAT_AUDIO_CHANNEL_RECORD_FIFO_DEFAULT_SIZE_POWER;
    }
    //luat_mutex_lock(channel->play_lock_mutex);
    if (channel->play_fifo) luat_fifo_destroy(channel->play_fifo);
    if (channel->record_fifo) luat_fifo_destroy(channel->record_fifo);
    if (channel->ref_fifo) luat_fifo_destroy(channel->ref_fifo);
    channel->play_fifo = luat_fifo_create(play_fifo_size_power);
    channel->record_fifo = luat_fifo_create(record_fifo_size_power);
    channel->ref_fifo = luat_fifo_create(record_fifo_size_power);
    channel->play_fifo_low_level = low_level;
    channel->play_fifo_high_level = high_level;
    //luat_mutex_unlock(channel->play_lock_mutex);
    return LUAT_ERROR_NONE;
}

int luat_audio_channel_destroy_fifo(luat_audio_channel_t *channel)
{
    if (!channel) {
        return -LUAT_ERROR_PARAM_INVALID;
    }
    //luat_mutex_lock(channel->play_lock_mutex);
    luat_fifo_destroy(channel->play_fifo);
    luat_fifo_destroy(channel->record_fifo);
    luat_fifo_destroy(channel->ref_fifo);
    channel->play_fifo = NULL;
    channel->record_fifo = NULL;
    channel->ref_fifo = NULL;   
    //luat_mutex_unlock(channel->play_lock_mutex);
    return LUAT_ERROR_NONE;
}

int luat_audio_channel_play(luat_audio_channel_t *channel, uint8_t is_play)
{
    if (!channel) {
        return -LUAT_ERROR_PARAM_INVALID;
    }
    channel->user_play_stop = !is_play;
    return LUAT_ERROR_NONE;
}

int luat_audio_channel_record(luat_audio_channel_t *channel, uint8_t is_record)
{
    if (!channel) {
        return -LUAT_ERROR_PARAM_INVALID;
    }
    channel->user_record_stop = !is_record;
    return LUAT_ERROR_NONE;
}

int luat_audio_channel_set_soft_volume(luat_audio_channel_t *channel,uint32_t volume)
{
    if (!channel || volume > 1000) {
        return -LUAT_ERROR_PARAM_INVALID;
    }
    channel->soft_volume = volume;
    LLOGC(luat_audio_debug_flag,"set soft volume %u", volume);
    return LUAT_ERROR_NONE;
}

static void _audio_channel_play_vol_16bit(int16_t *data, uint32_t len_bytes, uint16_t vol, uint8_t is_signed)
{
    uint32_t i = 0;
    uint32_t pos = 0;
    
    if (is_signed) {
        int32_t temp;
        while(pos < len_bytes) {
            temp = data[i];
            temp = temp * vol / 100;
            if (temp > 32767)
            {
                temp = 32767;
            }
            else if (temp < -32768)
            {
                temp = -32768;
            }
            data[i] = temp;
            i++;
            pos += 2;
        }
    } else {
        uint32_t temp;
        while(pos < len_bytes) {
            temp = data[i];
            temp = temp * vol / 100;
            if (temp > 0xFFFF) {
                temp = 0xFFFF;
            }
            data[i] = temp;
            i++;
            pos += 2;
        }
    }

}

static void _audio_channel_play_vol_24bit(int32_t *data, uint32_t len_bytes, uint32_t vol, uint8_t is_signed)
{
    uint32_t i = 0;
    uint32_t pos = 0;
    if (is_signed) {
        int64_t temp;
        while(pos < len_bytes) {
            temp = data[i] << 8;
            temp = temp * vol / 100;
            if (temp > 2147483647)
            {
                temp = 2147483647;
            }
            else if (temp < -2147483648)
            {
                temp = -2147483648;
            }
            data[i] = temp >> 8;
            i++;
            pos += 4;
        }
    } else {
        uint64_t temp;
        while(pos < len_bytes) {
            temp = data[i];
            temp = temp * vol / 100;
            if (temp > 0xFFFFFFFF) {
                temp = 0xFFFFFFFF;
            }
            data[i] = temp;
            i++;
            pos += 4;
        }
    }   
}

static void _audio_channel_play_vol_32bit(int32_t *data, uint32_t len_bytes, uint32_t vol, uint8_t is_signed)
{
    uint32_t i = 0;
    uint32_t pos = 0;
    if (is_signed) {
        int64_t temp;
        while(pos < len_bytes) {
            temp = data[i];
            temp = temp * vol / 100;
            if (temp > 2147483647)
            {
                temp = 2147483647;
            }
            else if (temp < -2147483648)
            {
                temp = -2147483648;
            }
            data[i] = temp;
            i++;
            pos += 4;
        }
    } else {
        uint64_t temp;
        while(pos < len_bytes) {
            temp = data[i];
            temp = temp * vol / 100;
            if (temp > 0xFFFFFFFF) {
                temp = 0xFFFFFFFF;
            }
            data[i] = temp;
            i++;
            pos += 4;
        }
    }   
}

void luat_audio_channel_data_change_signed(luat_data_union_t data_union, uint32_t len_bytes, uint8_t data_align,uint8_t is_need_signed)
{
    if (is_need_signed) {
        switch (data_align) {
            case 1:
                for(uint32_t i = 0; i < len_bytes; i++){
                    data_union.p8[i] ^= 0x80;
                }
                break;
            case 2:
                for(uint32_t i = 0; i < len_bytes >> 1; i++){
                    data_union.p16[i] ^= 0x8000;
                }
                break;
            case 3:
                for(uint32_t i = 0; i < len_bytes >> 2; i++){
                    data_union.p32[i] = data_union.p32[i] ^ 0x800000;
                }
                break;
            case 4:
                for(uint32_t i = 0; i < len_bytes >> 2; i++){
                    data_union.p32[i] ^= 0x80000000;
                }
                break;
            default:
                break;
        }
    } else {
        switch (data_align) {
            case 1:
                for(uint32_t i = 0; i < len_bytes; i++){
                    data_union.i8[i] = data_union.p8[i] - 0x80;
                }
                break;
            case 2:
                for(uint32_t i = 0; i < len_bytes >> 1; i++){
                    data_union.i16[i] = data_union.p16[i] - 0x8000;
                }
                break;
            case 3:
                for(uint32_t i = 0; i < len_bytes >> 2; i++){
                    data_union.i32[i] = (data_union.p32[i]- 0x800000) & 0xffffff; 
                }
                break;
            case 4:
                for(uint32_t i = 0; i < len_bytes >> 2; i++){
                    data_union.i32[i] = data_union.p32[i] - 0x80000000;
                }
                break;
            default:
                break;
        }
    }
}


void luat_audio_channel_data_change_align(luat_data_union_t data_union, luat_data_union_t new_data_union, uint32_t pcm_data_len, uint8_t data_align, uint8_t new_data_align)
{
    switch (data_align) {
        case 1:
            switch (new_data_align) {
                case 2:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p16[i] = data_union.p8[i] << 8;
                    }
                    break;
                case 3:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p32[i] = data_union.p8[i] << 16;
                    }
                    break;
                case 4:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p32[i] = data_union.p8[i] << 24;
                    }
                    break;
                default:
                    break;
            }
            break;
        case 2:
            switch (new_data_align) {
                case 1:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p8[i] = data_union.p16[i] >> 8;
                    }
                    break;
                case 3:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p32[i] = data_union.p16[i] << 8;
                    }
                    break;
                case 4:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p32[i] = data_union.p16[i] << 16;
                    }
                    break;
                default:
                    break;
            }
            break;
        case 3:
            switch (new_data_align) {
                case 1:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p8[i] = data_union.p32[i] >> 16;
                    }
                    break;
                case 2:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p16[i] = data_union.p32[i] >> 8;
                    }
                    break;
                case 4:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p32[i] = data_union.p32[i] << 8;
                    }
                    break;
                default:
                    break;
            }
            break;
        case 4:
            switch (new_data_align) {
                case 1:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p8[i] = data_union.p32[i] >> 24;
                    }
                    break;
                case 2:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p16[i] = data_union.p32[i] >> 16;
                    }
                    break;
                case 3:
                    for (uint32_t i = 0;i < pcm_data_len;i++){
                        new_data_union.p32[i] = (data_union.p32[i] >> 8) & 0x00FFFFFF;
                    }
                    break;
                default:
                    break;
            }
            break;
        default:
            break;
    }
}

void luat_audio_channel_data_change_channel_nums(luat_data_union_t data_union, luat_data_union_t new_data_union, uint32_t pcm_data_len, uint8_t data_align, uint8_t channel_nums, uint8_t new_channel_nums)
{
    uint32_t i,j;
    uint8_t k;
    if (channel_nums > new_channel_nums) {
        switch (data_align) {
            case 1:
                if (1 == new_channel_nums) {
                    for(i = 0, j = 0; i < pcm_data_len; i += channel_nums, j++){
                        new_data_union.i8[j] = data_union.i8[i];
                    }
                } else {
                    for(i = 0, j = 0; i < pcm_data_len; i += channel_nums, j += new_channel_nums){
                        memcpy(&new_data_union.i8[j], &data_union.i8[i], new_channel_nums);
                    }
                }
                break;
            case 2:
                if (1 == new_channel_nums) {
                    for(i = 0, j = 0; i < pcm_data_len; i += channel_nums, j++){
                        new_data_union.i16[j] = data_union.i16[i];
                    }
                } else {
                    for(i = 0, j = 0; i < pcm_data_len; i += channel_nums, j+= new_channel_nums){
                        memcpy(&new_data_union.i16[j], &data_union.i16[i], new_channel_nums << 1);
                    }
                }
                break;
            case 3:
            case 4:
                if (1 == new_channel_nums) {
                    for(i = 0, j = 0; i < pcm_data_len; i += channel_nums, j++){
                        new_data_union.i32[j] = data_union.i32[i];
                    }
                } else {
                    for(i = 0, j = 0; i < pcm_data_len; i += channel_nums, j+= new_channel_nums){
                        memcpy(&new_data_union.i32[j], &data_union.i32[i], new_channel_nums << 2);
                    }
                }
                break;
            default:
                break;
        }
    } else {
        switch (data_align) {
            case 1:
                if (1 == channel_nums) {
                    if (2 == new_channel_nums) {
                        for(i = 0, j = 0; i < pcm_data_len; i++, j += new_channel_nums){
                            new_data_union.i8[j] = data_union.i8[i];
                            new_data_union.i8[j+1] = data_union.i8[i];
                        }
                    } else {
                        for(i = 0, j = 0; i < pcm_data_len; i++, j += new_channel_nums){
                            for (k = 0; k < new_channel_nums; k++){
                                new_data_union.i8[j+k] = data_union.i8[i];
                            }
                        }
                    }
                } else {
                    for(i = 0, j = 0; i < pcm_data_len; i += channel_nums, j += new_channel_nums){
                        memcpy(&new_data_union.i8[j], &data_union.i8[i], channel_nums);
                        for (k = channel_nums; k < new_channel_nums; k++){
                            new_data_union.i8[j+k] = data_union.i8[i + channel_nums - 1];
                        }
                    }
                }
                break;
            case 2:
                if (1 == channel_nums) {
                    if (2 == new_channel_nums) {
                        for(i = 0, j = 0; i < pcm_data_len; i++, j+= new_channel_nums){
                            new_data_union.i16[j] = data_union.i16[i];
                            new_data_union.i16[j+1] = data_union.i16[i];
                        }
                    } else {
                        for(i = 0, j = 0; i < pcm_data_len; i++, j+= new_channel_nums){
                            for (k = 0; k < new_channel_nums; k++){
                                new_data_union.i16[j+k] = data_union.i16[i];
                            }
                        }
                    }
                } else {
                    for(i = 0, j = 0; i < pcm_data_len; i += channel_nums, j+= new_channel_nums){
                        memcpy(&new_data_union.i16[j], &data_union.i16[i], channel_nums << 1);
                        for (k = channel_nums; k < new_channel_nums; k++){
                            new_data_union.i16[j+k] = data_union.i16[i + channel_nums - 1];
                        }
                    }
                }
                break;
            case 3:
            case 4:
                if (1 == channel_nums) {
                    if (2 == new_channel_nums) {
                        for(i = 0, j = 0; i < pcm_data_len; i++, j+= new_channel_nums){
                            new_data_union.i32[j] = data_union.i32[i];
                            new_data_union.i32[j+1] = data_union.i32[i];
                        }
                    } else {
                        for(i = 0, j = 0; i < pcm_data_len; i++, j+= new_channel_nums){
                            for (k = 0; k < new_channel_nums; k++){
                                new_data_union.i32[j+k] = data_union.i32[i];
                            }
                        }
                    }
                } else {
                    for(i = 0, j = 0; i < pcm_data_len; i += channel_nums, j+= new_channel_nums){
                        memcpy(&new_data_union.i32[j], &data_union.i32[i], channel_nums << 2);
                        for (k = channel_nums; k < new_channel_nums; k++){
                            new_data_union.i32[j+k] = data_union.i32[i + channel_nums - 1];
                        }
                    }
                }
                break;
            default:
                break;
        }        
    }
}

static int _audio_channel_check_channel_nums_param(uint32_t len_bytes, uint32_t *pcm_data_len, uint32_t *new_data_bytes, luat_audio_common_param_t *old_param, luat_audio_common_param_t *new_param)
{
    uint32_t new_data_len;
    switch (old_param->data_align) {
        case 1:
            *pcm_data_len = len_bytes;
            new_data_len = (*pcm_data_len / old_param->channel_nums) * new_param->channel_nums;
            *new_data_bytes = new_data_len;
            break;
        case 2:
            *pcm_data_len = len_bytes >> 1;
            new_data_len = (*pcm_data_len / old_param->channel_nums) * new_param->channel_nums;
            *new_data_bytes = new_data_len << 1;
            break;
        case 3:
        case 4:
            *pcm_data_len = len_bytes >> 2;
            new_data_len = (*pcm_data_len / old_param->channel_nums) * new_param->channel_nums;
            *new_data_bytes = new_data_len << 2;
            break;
        default:
            return -LUAT_ERROR_PARAM_INVALID;
            break;
    }
    return LUAT_ERROR_NONE;
}

static int _audio_channel_check_data_align_param(uint32_t len_bytes, uint32_t *pcm_data_len, uint32_t *new_data_bytes, luat_audio_common_param_t *old_param, luat_audio_common_param_t *new_param)
{
    switch (old_param->data_align) {
        case 1:
            *pcm_data_len = len_bytes;
            break;
        case 2:
            *pcm_data_len = len_bytes >> 1;
            break;
        case 3:
        case 4:
            *pcm_data_len = len_bytes >> 2;
            break;
        default:
            return -LUAT_ERROR_PARAM_INVALID;
            break;
    }
    switch (new_param->data_align) {
        case 1:
            *new_data_bytes = *pcm_data_len;
            break;
        case 2:
            *new_data_bytes = *pcm_data_len << 1;
            break;
        case 3:
        case 4:
            *new_data_bytes = *pcm_data_len << 2;
            break;
        default:
            return -LUAT_ERROR_PARAM_INVALID;
            break;
    }
    return LUAT_ERROR_NONE;
}

static void _audio_channel_resample_prepare(luat_audio_channel_t *channel, luat_audio_resample_op_t *resample_op)
{
    if (resample_op->last_sample_rate != resample_op->input_sample_rate) {
        resample_op->input_param = channel->driver_ctrl->tx_param;
        resample_op->input_param.sample_rate = resample_op->input_sample_rate;
        if (!resample_op->resample_ctx) {
            resample_op->resample_ctx = resample_op->dsp->opts->create_resample_ctx(resample_op->dsp, &resample_op->input_param, &channel->driver_ctrl->tx_param, LUAT_AUDIO_RESAMPLE_DEFAULT_QUALITY);
        } else {
            resample_op->dsp->opts->set_resample_rate(resample_op->dsp, resample_op->resample_ctx, resample_op->input_param.sample_rate, channel->driver_ctrl->tx_param.sample_rate);
        }
        
        resample_op->last_sample_rate = resample_op->input_sample_rate;
        uint32_t one_sec_len = resample_op->input_param.sample_rate * resample_op->input_param.data_align * resample_op->input_param.channel_nums;
        resample_op->input_bytes_max = one_sec_len / channel->driver_ctrl->opts->resample_data_rate;
        LLOGD("new resample %u, input max %u", resample_op->input_sample_rate, resample_op->input_bytes_max);
    }
}

static int _audio_channel_resample(luat_audio_channel_t *channel, luat_audio_resample_op_t *resample_op, uint8_t *input_data, uint32_t input_byte, uint32_t *input_use_bytes, uint32_t *out_bytes)
{
    uint32_t resample_used, resample_output_size = 0;
    if (!resample_op->resample_ctx) return -LUAT_ERROR_PERMISSION_DENIED;
    int ret = resample_op->dsp->opts->resample(resample_op->dsp, 
        &resample_op->input_param, resample_op->resample_ctx,
        (uint32_t *)input_data, input_byte / channel->driver_ctrl->tx_param.data_align, 
        (uint32_t *)resample_op->out_buffer->data, resample_op->out_buffer->max_len / channel->driver_ctrl->tx_param.data_align,
    &resample_used, &resample_output_size);
    *input_use_bytes = resample_used * channel->driver_ctrl->tx_param.data_align;
    *out_bytes = resample_output_size * channel->driver_ctrl->tx_param.data_align;
    //LLOGD("resample pcm %u/%u",resample_used, resample_output_size);
    return ret;
}

int luat_audio_channel_write_data(luat_audio_channel_t *channel, luat_buffer_t *input_buffer, luat_buffer_t *data_align_buffer, luat_buffer_t *channel_nums_buffer, luat_audio_resample_op_t *resample_op, uint32_t *written_bytes, luat_audio_common_param_t *codec_param)
{
    // if (!channel || !data || !written_bytes) {
    //     return -LUAT_ERROR_PARAM_INVALID;
    // }
    uint32_t resample_used_bytes, resample_out_bytes;
    uint32_t rest_space = luat_fifo_check_free_space(channel->play_fifo);
    uint32_t one_channel_pcm_len = rest_space / channel->driver_ctrl->tx_param.channel_nums / channel->driver_ctrl->tx_param.data_align;
    uint32_t max_data_bytes = one_channel_pcm_len * codec_param->channel_nums * codec_param->data_align;
    // LLOGC(luat_audio_debug_flag,"input param %d-%d output param %d-%d rest space %u, one_channel_pcm_len %u, max_data_bytes %u, len_bytes %u", 
    //     data_align, channel_nums, channel->driver_ctrl->common_param.data_align, channel->driver_ctrl->common_param.channel_nums, 
    //     rest_space, one_channel_pcm_len, max_data_bytes, len_bytes);
    if (input_buffer->pos > max_data_bytes) {
        *written_bytes = 0;
        return LUAT_ERROR_NONE;
    }
    int ret;
    uint32_t len_bytes = input_buffer->pos;
    *written_bytes = input_buffer->pos;
    luat_data_union_t data_union;
    data_union.p = input_buffer->data;
    // LLOGC(luat_audio_debug_flag,"write data to channel len_bytes %u, is_signed %u, data_align %u, channel_nums %u volume %u", len_bytes, is_signed, data_align, channel_nums, channel->soft_volume);
    if (channel->soft_volume != 100) {     // 音量软件调节
        switch (codec_param->data_align) {
            case 2:
                _audio_channel_play_vol_16bit(data_union.i16, len_bytes, channel->soft_volume, codec_param->is_signed);
                break;
            case 3:
                _audio_channel_play_vol_24bit(data_union.i32, len_bytes, channel->soft_volume, codec_param->is_signed);
                break;
            case 4:
                _audio_channel_play_vol_32bit(data_union.i32, len_bytes, channel->soft_volume, codec_param->is_signed);
                break;
            default:
                return -LUAT_ERROR_PARAM_INVALID;
                break;
        }
    }
    if ((!codec_param->is_signed) != (!channel->driver_ctrl->opts->is_tx_signed)) { // 数据有无符号转换
        luat_audio_channel_data_change_signed(data_union, len_bytes, codec_param->data_align, channel->driver_ctrl->opts->is_tx_signed);
    }

    if (codec_param->data_align == channel->driver_ctrl->tx_param.data_align && codec_param->channel_nums == channel->driver_ctrl->tx_param.channel_nums) {
        //luat_mutex_lock(channel->play_lock_mutex);
        if (channel->driver_ctrl->opts->dac_data_align) {
            channel->driver_ctrl->opts->dac_data_align(channel->driver_ctrl, input_buffer->data, len_bytes, codec_param->data_align);
        }
        //这里看情况加入resample
        if (channel->driver_ctrl->opts->is_fixed_sample_rate && (channel->driver_ctrl->tx_param.sample_rate != resample_op->input_sample_rate)) {
            _audio_channel_resample_prepare(channel, resample_op);
            uint32_t finish_bytes = 0;
            uint32_t deal_bytes;
            int ret;
            while (finish_bytes < len_bytes) {
                deal_bytes = (len_bytes - finish_bytes) > resample_op->input_bytes_max ? resample_op->input_bytes_max : (len_bytes - finish_bytes);
                ret = _audio_channel_resample(channel, resample_op, input_buffer->data + finish_bytes, deal_bytes, &resample_used_bytes, &resample_out_bytes);
                if (ret) {
                    LLOGE("resample failed ,use blank data");
                    finish_bytes += deal_bytes;
                    resample_out_bytes = channel->driver_ctrl->one_play_block_len;
                    memset(resample_op->out_buffer->data, 0, channel->driver_ctrl->one_play_block_len);
                } else {
                    finish_bytes += resample_used_bytes;
                }
                luat_fifo_write(channel->play_fifo, resample_op->out_buffer->data, resample_out_bytes);
            }
        } else {
           
		    luat_fifo_write(channel->play_fifo, input_buffer->data, len_bytes);
        }

		//luat_mutex_unlock(channel->play_lock_mutex);
        return LUAT_ERROR_NONE;
    } else { 
        uint32_t pcm_data_len, new_data_bytes = 0;
        luat_data_union_t new_data_union;
        new_data_union.p = NULL;
        luat_data_union_t new_data_union2;
        new_data_union2.p = NULL;
        void *final_data = input_buffer->data;
        if (codec_param->channel_nums != channel->driver_ctrl->tx_param.channel_nums) {
            // LLOGC(luat_audio_debug_flag,"write channel channel_nums %u change to %u, len_bytes %u, data_align %u", codec_param->channel_nums, channel->driver_ctrl->tx_param.channel_nums, len_bytes, codec_param->data_align);
            ret = _audio_channel_check_channel_nums_param(len_bytes, &pcm_data_len, &new_data_bytes, codec_param, &channel->driver_ctrl->tx_param);
            if (ret != LUAT_ERROR_NONE) {
                return ret;
            }
            if (new_data_bytes > channel_nums_buffer->max_len) {
                LLOGE("channel_nums_buffer max_len %u, new_data_bytes %u", channel_nums_buffer->max_len, new_data_bytes);
                return -LUAT_ERROR_NO_MEMORY;
            }
            new_data_union.p = channel_nums_buffer->data;
            luat_audio_channel_data_change_channel_nums(data_union, new_data_union, pcm_data_len, codec_param->data_align, codec_param->channel_nums, channel->driver_ctrl->tx_param.channel_nums);       
            len_bytes = new_data_bytes;
            final_data = new_data_union.p8;
        }
        uint8_t new_data_align = codec_param->data_align;
        if (codec_param->data_align != channel->driver_ctrl->tx_param.data_align) {
            // LLOGC(luat_audio_debug_flag,"write channel data_align %u change to %u, len_bytes %u, channel_nums %u", codec_param->data_align, channel->driver_ctrl->tx_param.data_align, len_bytes, channel->driver_ctrl->tx_param.channel_nums);
            pcm_data_len = 0;
            new_data_bytes = 0;
            ret = _audio_channel_check_data_align_param(len_bytes, &pcm_data_len, &new_data_bytes, codec_param, &channel->driver_ctrl->tx_param);
            if (ret != LUAT_ERROR_NONE) {
                return ret;
            }
            if (new_data_bytes > data_align_buffer->max_len) {
                LLOGE("data_align_buffer max_len %u, new_data_bytes %u", data_align_buffer->max_len, new_data_bytes);
                return -LUAT_ERROR_NO_MEMORY;
            }
            new_data_union2.p = data_align_buffer->data;
            if (new_data_union.p8) {
                luat_audio_channel_data_change_align(new_data_union, new_data_union2, pcm_data_len, codec_param->data_align, channel->driver_ctrl->tx_param.data_align);
            } else {
                luat_audio_channel_data_change_align(data_union, new_data_union2, pcm_data_len, codec_param->data_align, channel->driver_ctrl->tx_param.data_align);
            }
            final_data = new_data_union2.p8;
            new_data_align = channel->driver_ctrl->tx_param.data_align;
            len_bytes = new_data_bytes;
        }
        if (channel->driver_ctrl->opts->dac_data_align) {
            channel->driver_ctrl->opts->dac_data_align(channel->driver_ctrl, final_data, len_bytes, new_data_align);
        }

        //这里看情况加入resample
        if (channel->driver_ctrl->opts->is_fixed_sample_rate && (channel->driver_ctrl->tx_param.sample_rate != resample_op->input_sample_rate)) {
            _audio_channel_resample_prepare(channel, resample_op);
            uint32_t finish_bytes = 0;
            uint32_t deal_bytes;
            int ret;
            while (finish_bytes < len_bytes) {
                deal_bytes = (len_bytes - finish_bytes) > resample_op->input_bytes_max ? resample_op->input_bytes_max : (len_bytes - finish_bytes);
                ret = _audio_channel_resample(channel, resample_op, final_data + finish_bytes, deal_bytes, &resample_used_bytes, &resample_out_bytes);              
                if (ret) {
                    LLOGE("resample failed ,use blank data");
                    finish_bytes += deal_bytes;
                    resample_out_bytes = channel->driver_ctrl->one_play_block_len;
                    memset(resample_op->out_buffer->data, 0, channel->driver_ctrl->one_play_block_len);
                } else {
                    finish_bytes += resample_used_bytes;
                }
                luat_fifo_write(channel->play_fifo, resample_op->out_buffer->data, resample_out_bytes);
            }
        } else {

		    luat_fifo_write(channel->play_fifo, final_data, len_bytes);
        }
    }
    return LUAT_ERROR_NONE;
}

int luat_audio_channel_read_data(luat_audio_channel_t *channel, uint32_t one_frame_bytes_from_driver, luat_buffer_t *out_buffer, luat_buffer_t *temp_buffer, luat_buffer_t *data_align_buffer, luat_buffer_t *channel_nums_buffer, uint32_t *read_bytes, luat_audio_common_param_t *codec_param, uint8_t is_ref_fifo)
{
    luat_fifo_t *source_fifo = is_ref_fifo ? channel->ref_fifo : channel->record_fifo;
    uint8_t is_driver_signed = is_ref_fifo ? channel->driver_ctrl->opts->is_tx_signed : channel->driver_ctrl->opts->is_rx_signed;
    uint8_t driver_data_align = is_ref_fifo ? channel->driver_ctrl->tx_param.data_align : channel->driver_ctrl->rx_param.data_align;
    uint8_t driver_channel_nums = is_ref_fifo ? channel->driver_ctrl->tx_param.channel_nums : channel->driver_ctrl->rx_param.channel_nums;
    // LLOGC(luat_audio_debug_flag,"read channel data, is ref %d, one_frame_bytes_from_driver %d, check param %d-%d-%d %d-%d-%d", is_ref_fifo, one_frame_bytes_from_driver,
    //     driver_data_align, driver_channel_nums, is_driver_signed, codec_param->data_align, codec_param->channel_nums, codec_param->is_signed);
    uint32_t used_space = luat_fifo_check_used_space(source_fifo);
    *read_bytes = 0;
    if (used_space < one_frame_bytes_from_driver) {
        return LUAT_ERROR_NONE;
    }
    if ((out_buffer->max_len - out_buffer->pos) < codec_param->one_frame_bytes) {
        return LUAT_ERROR_NONE;
    }
    luat_fifo_read(source_fifo, temp_buffer->data, one_frame_bytes_from_driver);
    *read_bytes = one_frame_bytes_from_driver;
    uint32_t len_bytes = one_frame_bytes_from_driver;
    luat_data_union_t data_union;
    data_union.p8 = temp_buffer->data;
    if ((!is_driver_signed) != (!codec_param->is_signed)) { // 数据有无符号转换
        luat_audio_channel_data_change_signed(data_union, len_bytes, codec_param->data_align, codec_param->is_signed);
    }
    if (codec_param->data_align == driver_data_align && codec_param->channel_nums == driver_channel_nums) {
        memcpy(out_buffer->data, data_union.p8, len_bytes);
        out_buffer->pos = len_bytes;
        return LUAT_ERROR_NONE;
    }
    uint32_t pcm_data_len, new_data_bytes = 0;
    luat_data_union_t new_data_union;
    new_data_union.p = NULL;
    luat_data_union_t new_data_union2;
    new_data_union2.p = NULL;
    void *final_data = data_union.p8;
    int ret = 0;
    if (codec_param->channel_nums != driver_channel_nums) {
        // LLOGC(luat_audio_debug_flag,"read channel channel_nums %u change to %u, len_bytes %u, data_align %u", channel->driver_ctrl->rx_param.channel_nums, codec_param->channel_nums, len_bytes, channel->driver_ctrl->rx_param.data_align);
        ret = _audio_channel_check_channel_nums_param(len_bytes, &pcm_data_len, &new_data_bytes, &channel->driver_ctrl->rx_param, codec_param);
        if (ret != LUAT_ERROR_NONE) {
            return ret;
        }
        if (new_data_bytes > channel_nums_buffer->max_len) {
            LLOGE("channel_nums_buffer max_len %u, new_data_bytes %u", channel_nums_buffer->max_len, new_data_bytes);
            return -LUAT_ERROR_NO_MEMORY;
        }
        new_data_union.p = channel_nums_buffer->data;
        luat_audio_channel_data_change_channel_nums(data_union, new_data_union, pcm_data_len, channel->driver_ctrl->rx_param.data_align, channel->driver_ctrl->rx_param.channel_nums, codec_param->channel_nums);       
        len_bytes = new_data_bytes;
        final_data = new_data_union.p8;
    }

    if (codec_param->data_align != driver_data_align) {
        //LLOGC(luat_audio_debug_flag,"read channel data_align %u change to %u, len_bytes %u, channel_nums %u", channel->driver_ctrl->rx_param.data_align, codec_param->data_align, len_bytes, codec_param->channel_nums);
        pcm_data_len = 0;
        new_data_bytes = 0;
        ret = _audio_channel_check_data_align_param(len_bytes, &pcm_data_len, &new_data_bytes, codec_param, &channel->driver_ctrl->rx_param);
        if (ret != LUAT_ERROR_NONE) {
            return ret;
        }
        if (new_data_bytes > data_align_buffer->max_len) {
            LLOGE("data_align_buffer max_len %u, new_data_bytes %u", data_align_buffer->max_len, new_data_bytes);
            return -LUAT_ERROR_NO_MEMORY;
        }
        new_data_union2.p = data_align_buffer->data;
        if (new_data_union.p8) {
            luat_audio_channel_data_change_align(new_data_union, new_data_union2, pcm_data_len, channel->driver_ctrl->rx_param.data_align, codec_param->data_align);
        } else {
            luat_audio_channel_data_change_align(data_union, new_data_union2, pcm_data_len, channel->driver_ctrl->rx_param.data_align, codec_param->data_align);
        }
        final_data = new_data_union2.p8;
        len_bytes = new_data_bytes;
    }
    if (len_bytes != codec_param->one_frame_bytes) {
        LLOGE("read channel data final len bytes %u not equal to one_frame_bytes %u", len_bytes, codec_param->one_frame_bytes);
    }
    memcpy(out_buffer->data, final_data, len_bytes);
    out_buffer->pos = len_bytes;
    return LUAT_ERROR_NONE;
}