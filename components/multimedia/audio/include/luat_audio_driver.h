#ifndef __LUAT_AUDIO_DRIVER__
#define __LUAT_AUDIO_DRIVER__

/**
 * @file luat_audio_driver.h
 * @brief LuatOS 音频驱动抽象层头文件
 * 
 * 提供音频硬件驱动的抽象接口，允许用户绑定自定义的硬件驱动实现。
 * 通过函数指针表的方式，实现硬件无关的音频框架设计。
 * 
 * @defgroup luat_audio_driver 音频驱动抽象层
 * @ingroup audio
 * @{
 */

#include "luat_base.h"
#include "luat_rtos.h"
#include "luat_mem.h"
#include "luat_common_api.h"
#include "luat_audio_data_codec.h"
#include "luat_audio_define.h"


typedef struct luat_audio_driver_probe
{
    union {
        struct {
            uint8_t tx_bus_type;
            uint8_t tx_bus_id;
            uint8_t rx_bus_type;
            uint8_t rx_bus_id;
        };
        uint32_t probe_id;
    };
} luat_audio_driver_probe_t;

/**
 * @brief 音频驱动控制器结构
 * 
 * 此结构用于管理音频驱动实例，包含回调函数、用户数据和驱动操作函数集。
 */
struct luat_audio_driver_ctrl
{
    const struct luat_audio_driver_opts *opts;  /**< 驱动操作函数集指针 */
    void *driver_data;  /**< 驱动私有数据指针 */
    void *user_data;     /**< 用户自定义数据指针 */
    struct luat_audio_channel *data_channel;  /**< 关联的音频通道指针 */
    luat_audio_driver_probe_t probe;  /**< 驱动匹配结构 */
    union {
        uint32_t *play_buff;  /**< 播放缓冲区指针 */
        uint8_t *play_buff_byte;  /**< 播放缓冲区指针，8位对齐 */
    };
    union {
        uint32_t *record_buff;  /**< 录音缓冲区指针 */
        uint8_t *record_buff_byte;  /**< 录音缓冲区指针，8位对齐 */
    };
    union {
        uint32_t *static_play_buff;  /**< 静态播放缓冲区指针，仅用于通话 */
        uint8_t *static_play_buff_byte;  /**< 静态播放缓冲区指针，8位对齐，仅用于通话 */
    };
    uint8_t *next_play_buff;
    volatile uint32_t current_play_cnt;  /**< 当前播放计数 */
    volatile uint32_t static_play_buffer_cnt;
    volatile uint32_t one_play_block_len;  /**< 1个block播放的音频数据长度 */
    volatile uint32_t one_record_block_len;  /**< 1个block录音的音频数据长度 */
    luat_audio_common_param_t tx_param;  /**< 发送音频参数 */
    luat_audio_common_param_t rx_param;  /**< 接收音频参数 */
    /** 软件消除爆破音相关参数 */
    luat_rtos_timer_t pa_power_on_delay_timer;          /**< PA电源使能延时定时器 */
    luat_rtos_timer_t codec_ready_after_wakeup_timer;   /**< CODEC唤醒后不稳定定时器 */
    uint16_t pa_power_on_delay_time_ms;                 /**< PA电源使能延时时间，单位：毫秒 */
    uint16_t codec_power_off_delay_time_ms;             /**< CODEC电源关闭后延时时间，单位：毫秒 */
    uint32_t codec_ready_after_wakeup_time_ms;          /**< CODEC唤醒后不稳定时间，单位：毫秒 */
    uint8_t driver_work_mode;                           /**< 当前工作模式 */
    uint8_t request_work_mode;                          /**< 请求工作模式 */
    uint8_t pa_power_pin;                               /**< PA电源控制引脚 */
    uint8_t codec_power_pin;                            /**< CODEC电源控制引脚 */
    uint8_t pa_power_ctrl_enable:1;                     /**< 是否使能PA电源控制 */
    uint8_t codec_power_ctrl_enable:1;                  /**< 是否使能CODEC电源控制 */
    uint8_t pa_power_on_level:1;                        /**< PA电源使能电平 */
    uint8_t codec_power_on_level:1;                     /**< CODEC电源使能电平 */
    uint8_t pa_power_state:1;                           /**< PA电源状态 */
    uint8_t codec_power_state:1;                        /**< CODEC电源状态 */
    uint8_t codec_ready_state:1;                        /**< CODEC是否稳定 */
    uint8_t audio_output_enable:1;                      /**< 是否使能音频输出 */
    uint8_t cache_sync_enable:1;                        /**< 是否使能缓存同步 */
    uint8_t is_call_mode:1;                             /**< 是否为通话模式，展锐的audio驱动对通话模式有特殊控制 */
    uint8_t call_extern_source_notify:1;                /**< 是否通话模式下往对方播放额外数据，展锐的audio驱动对通话模式有特殊控制 */
    /** 状态参数 */
    volatile uint8_t state;                             /**< 驱动状态 */
};

/**
 * @brief 音频驱动操作函数集结构
 * 
 * 定义音频驱动必须实现的核心操作函数。
 * 用户在实现自定义驱动时，需要填充此结构中的函数指针。
 */
typedef struct luat_audio_driver_opts {
    /**
     * @brief 初始化驱动
     * @param ctrl 驱动控制器指针
     * @return int 成功返回LUAT_ERROR_NONE，失败返回负值错误码
     */
    int (*init)(struct luat_audio_driver_ctrl *ctrl);
    
    /**
     * @brief 配置音频驱动的一些特殊参数
     * @param ctrl 驱动控制器指针
     * @param param 配置参数，见LUAT_AUDIO_DRIVER_CONFIG_PARAM_* 枚举
     * @param value1 第一个配置值，根据具体参数而定
     * @param value2 第二个配置值，根据具体参数而定
     * @return int 成功返回0，失败返回负值错误码
     */
    int (*config_private_param)(struct luat_audio_driver_ctrl *ctrl, uint32_t param, uint32_t value1, uint32_t value2);
    
    /**
     * @brief 激活音频驱动, 初始化和配置完成后调用，主要包括退出低功耗，提供I2S MCLK等
     * @param ctrl 驱动控制器指针
     * @return int 成功返回0，失败返回负值错误码
     */
    int (*activate)(struct luat_audio_driver_ctrl *ctrl);
    /**
     * @brief 修改音频通用参数，如果采样率无法支持，返回错误码，data_bits和channel_nums不支持则选择最优值。配置成功后更新ctrl->common_param
     * @param ctrl 驱动控制器指针
     * @param sample_rate 采样率 (Hz)
     * @param data_bits 数据位数 (1,2,3,4对应8,16,24,32)
     * @param channel_nums 声道数量
     * @param is_rx_dir 是否为接收方向，0为发送方向，1为接收方向
     * @return int 成功返回0，失败返回负值错误码
     */
    int (*modify_audio_common_param)(struct luat_audio_driver_ctrl *ctrl, uint32_t sample_rate, uint8_t data_bits, uint8_t channel_nums, uint8_t is_rx_dir);

    /**
     * @brief 对齐音频数据，只有右对齐的DAC驱动才需要
     * @param ctrl 驱动控制器指针
     * @param data 要对齐的数据指针
     * @param len_bytes 要对齐的数据长度 (字节)
     */
    void (*dac_data_align)(struct luat_audio_driver_ctrl *ctrl, const void *data, uint32_t len_bytes, uint8_t input_align);
    /**
     * @brief 填充播放缓存区空白音，确保播放缓存区有数据可播放
     * @param ctrl 驱动控制器指针
     * @param play_buff 播放缓冲区数组指针
     * @param len_bytes 要填充的数据长度 (字节)
     * @return int 成功返回0，失败返回负值错误码
     */
    int (*fill)(struct luat_audio_driver_ctrl *ctrl, uint8_t *play_buff, uint32_t len_bytes, uint8_t is_signed, uint8_t align);
    /**
     * @brief 启动播放循环，必须确保没有未播放完成的数据残留，播放缓存区由驱动生成
     * @param ctrl 驱动控制器指针
     * @param play_buff 播放缓冲区数组指针
     * @param one_play_block_len 单个播放缓冲区块长度 (字节)
     * @param block_num 播放缓冲区块数量
     * @return int 成功返回0，失败返回负值错误码
     */
    int (*start_tx_loop)(struct luat_audio_driver_ctrl *ctrl, uint32_t **play_buff, uint32_t one_block_len, uint32_t block_num);
    
    /**
     * @brief 启动录音循环, 录音缓存区由驱动生成
     * @param ctrl 驱动控制器指针
     * @param record_buff 录音缓冲区数组指针
     * @param one_record_block_len 单个录音缓冲区块长度 (字节)
     * @param block_num 录音缓存区块数量
     * @return int 成功返回0，失败返回负值错误码
     */
    int (*start_rx_loop)(struct luat_audio_driver_ctrl *ctrl, uint32_t **record_buff, uint32_t one_block_len, uint32_t block_num);
    
    /**
     * @brief 启动全双工循环 (同时播放和录音), 播放和录音缓存区由驱动生成
     * @param ctrl 驱动控制器指针
     * @param play_buff 播放缓冲区数组指针
     * @param one_play_block_len 单个播放缓冲区块长度 (字节)
     * @param play_block_num 播放缓冲区块数量
     * @param record_buff 录音缓冲区数组指针
     * @param one_record_block_len 单个录音缓冲区块长度 (字节)
     * @param record_block_num 录音缓存区块数量 
     * @return int 成功返回LUAT_ERROR_NONE，失败返回负值错误码
     */
    int (*start_full_loop)(struct luat_audio_driver_ctrl *ctrl, uint32_t **play_buff, uint32_t one_play_block_len, uint32_t play_block_num,uint32_t **record_buff, uint32_t one_record_block_len, uint32_t record_block_num);
    
    /**
     * @brief 启动全双工循环 (同时播放和录音), 提供播放缓冲区，录音缓存区由驱动生成，目前只有Air780EXX系列在通话时需要
     * @param ctrl 驱动控制器指针
     * @param play_buff 播放缓冲区数组指针
     * @param one_play_block_len 单个播放缓冲区块长度 (字节)
     * @param play_block_num 播放缓冲区块数量
     * @param record_buff 录音缓冲区数组指针
     * @param one_record_block_len 单个录音缓冲区块长度 (字节)
     * @param record_block_num 录音缓存区块数量 
     * @return int 成功返回0，失败返回负值错误码
     */
    int (*start_full_loop_with_play_buff)(struct luat_audio_driver_ctrl *ctrl, uint32_t *play_buff, uint32_t one_play_block_len, uint32_t play_block_num,uint32_t **record_buff, uint32_t one_record_block_len, uint32_t record_block_num);
    
    void (*cache_sync)(struct luat_audio_driver_ctrl *ctrl, void *data, uint32_t len_bytes);
    /**
     * @brief 停止播放循环、录音循环或全双工循环，必须保证成功
     * @param ctrl 驱动控制器指针
     */
    void (*stop)(struct luat_audio_driver_ctrl *ctrl);

    /**
     * @brief 反激活音频驱动，主要包括进入低功耗模式，关闭I2S MCLK等，必须保证成功
     * @param ctrl 驱动控制器指针
     */
    void (*deactivate)(struct luat_audio_driver_ctrl *ctrl);
    /**
     * @brief 反初始化驱动，必须保证成功
     * @param ctrl 驱动控制器指针
     */
    void (*deinit)(struct luat_audio_driver_ctrl *ctrl);

    uint32_t tx_one_block_max_len;  /**< 最大播放单块长度 (字节), 8字节对齐 */
    uint32_t rx_one_block_max_len;  /**< 最大录音单块长度 (字节), 8字节对齐 */
    uint32_t resample_data_rate;    /**< 固定采样率时，数据长度比例，比如驱动数据对应20ms，这里就是50 */
    uint32_t support_tx_loop:1;  /**< 是否支持播放循环，和全双工互斥 */
    uint32_t support_rx_loop:1;  /**< 是否支持录音循环，和全双工互斥 */
    uint32_t support_full_loop:1;  /**< 是否支持全双工循环，双工循环只允许RX回调 */
    uint32_t support_continue:1;  /**< 是否支持继续播放，目前没用 */
    uint32_t is_tx_signed:1;  /**< 是否为播放有符号数据 */
    uint32_t is_rx_signed:1;  /**< 是否为录音有符号数据 */
    uint32_t is_self_aec:1;   /**< 是否自带音频处理能力 */
    uint32_t is_fixed_sample_rate:1;   /**< 是否固定采样率，如果是固定采样率，必须是有符号数据 */
} luat_audio_driver_opts_t;

/**
 * @brief 音频驱动控制器类型定义
 */
typedef struct luat_audio_driver_ctrl luat_audio_driver_ctrl_t;
typedef struct luat_audio_driver_probe luat_audio_driver_probe_t;

/**
 * @brief 配置音频驱动的PA控制
 * @param ctrl 驱动控制器指针
 * @param pa_ctrl_enable 是否启用PA控制
 * @param pa_power_pin PA电源引脚
 * @param pa_power_on_level PA电源电平
 * @param pa_power_on_delay_time_ms PA电源上电延迟时间 (毫秒)
 * @return int 成功返回LUAT_ERROR_NONE，失败返回负值错误码
 */
int luat_audio_driver_config_pa_power_ctrl(struct luat_audio_driver_ctrl *ctrl, uint8_t pa_power_ctrl_enable, uint8_t pa_power_pin,
    uint8_t pa_power_on_level, uint16_t pa_power_on_delay_time_ms);

/**
    * @brief 配置音频驱动的CODEC控制
    * @param ctrl 驱动控制器指针
    * @param codec_power_ctrl_enable 是否启用CODEC控制
    * @param codec_power_pin CODEC电源引脚
    * @param codec_power_on_level CODEC电源电平
    * @param codec_ready_after_wakeup_time_ms CODEC上电后等待时间 (毫秒)
    * @param codec_power_off_delay_time_ms CODEC电源下电延迟时间 (毫秒)
    * @return int 成功返回LUAT_ERROR_NONE，失败返回负值错误码
    */ 
int luat_audio_driver_config_codec_power_ctrl(struct luat_audio_driver_ctrl *ctrl, uint8_t codec_power_ctrl_enable, uint8_t codec_power_pin,
    uint8_t codec_power_on_level, uint32_t codec_ready_after_wakeup_time_ms, uint16_t codec_power_off_delay_time_ms);

/**
 * @brief 配置音频驱动的私有参数
 * @param ctrl 驱动控制器指针
 * @param param 参数
 * @param value1 参数值1
 * @param value2 参数值2
 * @return int 成功返回LUAT_ERROR_NONE，失败返回负值错误码
 */
int luat_audio_driver_config_private_param(struct luat_audio_driver_ctrl *ctrl, uint32_t param, uint32_t value1, uint32_t value2);

/**
 * @brief 配置音频驱动的音频公共参数
 * @param ctrl 驱动控制器指针
 * @param sample_rate 采样率
 * @param data_align 数据对齐方式 (1-2-3-4对应8-16-24-32位)
 * @param channel_nums 声道数量
 * @param is_rx_dir 是否为接收方向，0为发送方向，1为接收方向
 * @return int 成功返回LUAT_ERROR_NONE，失败返回负值错误码
 */
int luat_audio_driver_config_audio_common_param(struct luat_audio_driver_ctrl *ctrl, uint32_t sample_rate, uint8_t data_align, uint8_t channel_nums, uint8_t is_rx_dir);

/**
 * @brief 改变音频驱动的采样率
 * @param ctrl 驱动控制器指针
 * @param sample_rate 采样率 (Hz)
 * @param is_rx_dir 是否为接收方向，0为发送方向，1为接收方向
 * @return int 成功返回LUAT_ERROR_NONE，失败返回负值错误码
 */
int luat_audio_driver_change_sample_rate(struct luat_audio_driver_ctrl *ctrl, uint32_t sample_rate, uint8_t is_rx_dir);

/**
 * @brief 启动音频驱动的播放循环、录音循环或全双工循环
 * @param ctrl 驱动控制器指针
 * @param tx_param 发送方向参数结构指针
 * @param rx_param 接收方向参数结构指针
 * @param play_buff 播放缓冲区数组指针
 * @param one_block_len 单个缓冲区块长度 (字节)
 * @param block_nums 缓冲区块数量
 * @return int 成功返回LUAT_ERROR_NONE，失败返回负值错误码
 */
int luat_audio_driver_start(struct luat_audio_driver_ctrl *ctrl, luat_audio_common_param_t *tx_param, luat_audio_common_param_t *rx_param, uint32_t *play_buff, uint32_t one_block_len, uint8_t block_nums);
/**
 * @brief 关闭音频驱动的PA电源
 * @param ctrl 驱动控制器指针
 * @return 无
 */
void luat_audio_driver_pa_power_off(struct luat_audio_driver_ctrl *ctrl);
/**
 * @brief 关闭音频驱动的CODEC电源
 * @param ctrl 驱动控制器指针
 * @return 无
 */
void luat_audio_driver_codec_power_off(struct luat_audio_driver_ctrl *ctrl);
/**
 * @brief 停止音频驱动的播放循环、录音循环或全双工循环
 * @param ctrl 驱动控制器指针
 * @return 无
 */
void luat_audio_driver_stop(struct luat_audio_driver_ctrl *ctrl);

/**
 * @brief 反激活音频驱动，主要包括进入低功耗模式，关闭I2S MCLK等
 * @param ctrl 驱动控制器指针
 * @return 无 
 */
void luat_audio_driver_deactivate(struct luat_audio_driver_ctrl *ctrl);

/**
 * @brief 填充默认音频数据到播放缓存
 * @param ctrl 驱动控制器指针
 * @param play_buff 播放缓冲区数组指针
 * @param len_bytes 缓冲区块数量 (字节)
 * @param is_signed 是否为有符号数据
 * @param align 数据对齐方式
 * @return int 成功返回LUAT_ERROR_NONE，失败返回负值错误码
 */
int luat_audio_driver_fill_default(struct luat_audio_driver_ctrl *ctrl, uint8_t *play_buff, uint32_t len_bytes, uint8_t is_signed, uint8_t align);
#endif

/** @} */
