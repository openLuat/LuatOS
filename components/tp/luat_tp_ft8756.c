/* FT8756 是 in-cell 触摸 IC，与面板驱动共用一颗芯片。
 * 面板的 DCS 初始化会重启触摸引擎，因此必须在本面板 display.init 之前调用 tp.init，
 * 否则首个触点会延迟约 5 秒。详见 components/display/AGENTS.md「经验教训」。 */

#include "luat_base.h"

#if !defined(LUAT_USE_TP_PC) && !defined(LUAT_USE_TP_TINY) && !defined(TYPE_EC718PM) && !defined(TYPE_EC718HM)
#include <string.h>
#include "luat_tp.h"
#include "luat_gpio.h"

#define LUAT_LOG_TAG "ft8756"
#include "luat_log.h"

#define FT8756_ADDR 0x4b
#define FT8756_SLOTS 5
#define FT8756_RECORD_SIZE 7
#define FT8756_POLL_MS 16
#define FT8756_RETRY_TICKS 8
#define FT8756_RECOVER_TICKS 8
#define FT8756_KICK 1u
#define FT8756_QUEUED 2u
#define FT8756_ACTIVE 4u
#define FT8756_RETRY 8u
#define FT8756_FLAGS (FT8756_KICK | FT8756_QUEUED | FT8756_ACTIVE | FT8756_RETRY)

struct init_op {
    uint8_t page, reg, read_len, value;
};

/* Startup sequence from the M-05120M40I module touch protocol. */
static const struct init_op init_sequence[] = {
    {0x00, 0xe9, 6, 0x00},
    {0x00, 0x23, 4, 0x00},
    {0x00, 0x09, 4, 0x00},
    {0x00, 0xe3, 6, 0x00},
    {0x00, 0x04, 1, 0x00},
    {0x00, 0x05, 1, 0x00},
    {0x00, 0xdd, 6, 0x00},
    {0x00, 0x49, 5, 0x00},
    {0x00, 0x1b, 2, 0x00},
    {0x00, 0x4b, 1, 0x00},
    {0x00, 0x4c, 4, 0x00},
    {0x00, 0x4e, 1, 0x00},
    {0x00, 0x1b, 1, 0x00},
    {0x00, 0x1d, 0, 0xdf},
    {0x00, 0x13, 14, 0x00},
    {0x00, 0x14, 16, 0x00},
    {0x00, 0xd7, 6, 0x00},
    {0x01, 0xe9, 6, 0x00},
    {0x01, 0xe3, 6, 0x00},
    {0x02, 0xe9, 6, 0x00},
    {0x03, 0xe9, 6, 0x00},
    {0x03, 0xe3, 6, 0x00},
    {0x04, 0xe9, 6, 0x00},
    {0x04, 0x13, 4, 0x00},
    {0x04, 0x4c, 1, 0x00},
    {0x04, 0x4d, 1, 0x00},
    {0x04, 0x4c, 0, 0x06},
    {0x04, 0xe3, 6, 0x00},
    {0x05, 0xe9, 6, 0x00},
    {0x05, 0xe3, 6, 0x00},
    {0x06, 0xe9, 6, 0x00},
    {0x07, 0xe9, 6, 0x00},
    {0x08, 0xe9, 6, 0x00},
    {0x09, 0xe9, 6, 0x00},
    {0x00, 0x27, 21, 0x00},
    {0x00, 0x39, 4, 0x00},
    {0x00, 0x39, 3, 0x00},
    {0x00, 0x0e, 0, 0x04},
    {0x00, 0x0d, 1, 0x00},
    {0x00, 0x0d, 0, 0x80},
    {0x00, 0xe9, 6, 0x00},
    {0x00, 0xe3, 6, 0x00},
    {0x00, 0xdd, 6, 0x00},
    {0x00, 0xd7, 6, 0x00},
    {0x01, 0xe9, 6, 0x00},
    {0x01, 0xe3, 6, 0x00},
    {0x02, 0xe9, 6, 0x00},
    {0x03, 0xe9, 6, 0x00},
    {0x01, 0x40, 14, 0x00},
    {0x01, 0x4d, 1, 0x00},
    {0x01, 0x4e, 1, 0x00},
    {0x01, 0x4f, 1, 0x00},
    {0x01, 0x53, 1, 0x00},
    {0x01, 0x53, 1, 0x00},
    {0x01, 0x54, 1, 0x00},
    {0x01, 0x55, 1, 0x00},
    {0x01, 0x2e, 1, 0x00},
    {0x03, 0x08, 3, 0x00},
    {0x03, 0x0b, 1, 0x00},
    {0x03, 0x02, 10, 0x00},
    {0x03, 0x01, 32, 0x00},
    {0x00, 0xef, 1, 0x00},
    {0x00, 0xe9, 6, 0x00},
    {0x00, 0xe3, 6, 0x00},
    {0x00, 0xdd, 6, 0x00},
    {0x00, 0xd7, 6, 0x00},
    {0x00, 0x23, 4, 0x00},
    {0x00, 0x25, 2, 0x00},
    {0x00, 0x24, 1, 0x00},
    {0x00, 0x26, 6, 0x00},
    {0x00, 0x09, 4, 0x00},
    {0x00, 0x05, 1, 0x00},
    {0x00, 0x1d, 0, 0xdf},
    {0x00, 0x0e, 0, 0x04},
    {0x00, 0x0d, 1, 0x00},
    {0x00, 0x0d, 0, 0x81},
};

struct contact {
    uint16_t x, y;
    bool active;
};

static struct {
    luat_tp_config_t *cfg;
    luat_rtos_timer_t timer;
    struct contact contacts[FT8756_SLOTS];
    uint8_t failures;
    uint8_t recover_ticks;
    bool reset_open, irq_open;
} tp;

static uint32_t generation, work;
static luat_tp_config_t *notify_cfg;
static luat_rtos_task_handle notify_task;

static int transfer(luat_tp_config_t *cfg, uint8_t page, uint8_t reg,
                    const uint8_t *value, uint8_t *data, size_t len)
{
    /* Page selection is a separate write ending in STOP. */
    uint8_t select[] = {0xff, page};
    int rc = luat_i2c_send(cfg->i2c_id, FT8756_ADDR, select, sizeof(select), 1);
    if (rc) {
        return rc;
    }
    if (value) {
        uint8_t write[] = {reg, *value};
        return luat_i2c_send(cfg->i2c_id, FT8756_ADDR, write, sizeof(write), 1);
    }
    return luat_i2c_transfer(cfg->i2c_id, FT8756_ADDR, &reg, 1, data, len);
}

static void update_work(uint32_t id, uint32_t set, uint32_t clear)
{
    uint32_t old = __atomic_load_n(&work, __ATOMIC_ACQUIRE);
    while ((old & ~FT8756_FLAGS) == id) {
        uint32_t next = (old & ~clear) | set;
        if (__atomic_compare_exchange_n(&work, &old, next, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            return;
        }
    }
}

static void request_read(uint32_t id, bool edge)
{
    if (edge) {
        update_work(id, FT8756_KICK, 0);
    }
    uint32_t old = __atomic_load_n(&work, __ATOMIC_ACQUIRE);
    while ((old & ~FT8756_FLAGS) == id && !(old & FT8756_QUEUED) &&
           (old & (FT8756_KICK | FT8756_ACTIVE))) {
        luat_tp_config_t *cfg = __atomic_load_n(&notify_cfg, __ATOMIC_RELAXED);
        luat_rtos_task_handle task = __atomic_load_n(&notify_task, __ATOMIC_RELAXED);
        uint32_t next = (old & ~FT8756_KICK) | FT8756_QUEUED;
        if (__atomic_compare_exchange_n(&work, &old, next, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
            if (luat_rtos_message_send(task, id, cfg)) {
                update_work(id, FT8756_KICK, FT8756_QUEUED);
            }
            return;
        }
    }
}

static int touch_irq(int pin, void *token)
{
    (void)pin;
    if (!(__atomic_load_n(&work, __ATOMIC_ACQUIRE) & FT8756_RETRY)) {
        request_read((uint32_t)(uintptr_t)token, true);
    }
    return 0;
}

static void touch_timer(void *token)
{
    static unsigned retry_ticks;
    uint32_t id = (uint32_t)(uintptr_t)token;
    uint32_t state = __atomic_load_n(&work, __ATOMIC_ACQUIRE);
    if ((state & ~FT8756_FLAGS) != id) {
        retry_ticks = 0;
        return;
    }
    bool retry = (state & FT8756_RETRY) != 0;
    if (retry && ++retry_ticks < FT8756_RETRY_TICKS) {
        return;
    }
    retry_ticks = 0;
    request_read(id, retry);
}

/* 硬复位 + 初始化序列。init() 与读失败后的恢复路径共用。 */
static int hw_init(luat_tp_config_t *cfg)
{
    int rc = luat_gpio_set(cfg->pin_rst, LUAT_GPIO_LOW);
    if (rc) {
        LLOGE("reset assert failed: %d", rc);
        return rc;
    }
    luat_rtos_task_sleep(20);
    rc = luat_gpio_set(cfg->pin_rst, LUAT_GPIO_HIGH);
    if (rc) {
        LLOGE("reset GPIO release failed: %d", rc);
        return rc;
    }
    luat_rtos_task_sleep(200);

    static const uint8_t signature[] = {0x23, 0x00, 0x09, 0x00, 0x21, 0x34};
    uint8_t data[32] = {0};
    for (unsigned i = 0; i < sizeof(init_sequence) / sizeof(init_sequence[0]); i++) {
        const struct init_op *op = &init_sequence[i];
        rc = transfer(cfg, op->page, op->reg, op->read_len ? NULL : &op->value, data, op->read_len);
        if (rc) {
            LLOGE("init step=%u page=%02X reg=%02X rc=%d", i, op->page, op->reg, rc);
            return rc;
        }
        if (!i && memcmp(data, signature, sizeof(signature))) {
            LLOGE("unexpected E9 signature %02X%02X%02X%02X%02X%02X",
                  data[0], data[1], data[2], data[3], data[4], data[5]);
            return -1;
        }
    }
    return 0;
}

static int init(luat_tp_config_t *cfg)
{
    if (tp.cfg || cfg->soft_i2c || cfg->w <= 0 || cfg->h <= 0 ||
        cfg->pin_rst == LUAT_GPIO_NONE || cfg->pin_int == LUAT_GPIO_NONE ||
        cfg->pin_rst == cfg->pin_int || cfg->tp_num > FT8756_SLOTS) {
        LLOGE("invalid touch configuration");
        return -1;
    }

    tp.cfg = cfg;
    cfg->tp_num = cfg->tp_num ? cfg->tp_num : FT8756_SLOTS;
    cfg->address = FT8756_ADDR;
    cfg->int_type = LUAT_GPIO_FALLING_IRQ;
    int rc = luat_i2c_setup(cfg->i2c_id, I2C_SPEED_SLOW);
    if (rc) {
        LLOGE("I2C setup failed: %d", rc);
        return rc;
    }
    luat_gpio_cfg_t reset = {
        .pin = cfg->pin_rst, .mode = LUAT_GPIO_OUTPUT, .pull = LUAT_GPIO_DEFAULT,
        .irq_type = LUAT_GPIO_NO_IRQ, .output_level = LUAT_GPIO_LOW,
    };
    rc = luat_gpio_open(&reset);
    if (rc) {
        LLOGE("reset GPIO open failed: %d", rc);
        return rc;
    }
    tp.reset_open = true;
    rc = hw_init(cfg);
    if (rc) {
        return rc;
    }

    generation += FT8756_FLAGS + 1;
    if (!generation) {
        generation = FT8756_FLAGS + 1;
    }
    cfg->read_message_id = generation;
    void *token = (void *)(uintptr_t)generation;
    luat_gpio_cfg_t irq = {
        .pin = cfg->pin_int, .mode = LUAT_GPIO_IRQ, .pull = LUAT_GPIO_PULLUP,
        .irq_type = LUAT_GPIO_FALLING_IRQ, .irq_cb = touch_irq, .irq_args = token,
    };
    rc = luat_gpio_open(&irq);
    if (rc) {
        LLOGE("interrupt GPIO open failed: %d", rc);
        return rc;
    }
    tp.irq_open = true;
    rc = luat_rtos_timer_create(&tp.timer);
    if (rc) {
        return rc;
    }
    return luat_rtos_timer_start(tp.timer, FT8756_POLL_MS, 1, touch_timer, token);
}

static void activate(luat_tp_config_t *cfg)
{
    __atomic_store_n(&notify_cfg, cfg, __ATOMIC_RELAXED);
    __atomic_store_n(&notify_task, cfg->task_handle, __ATOMIC_RELAXED);
    __atomic_store_n(&work, cfg->read_message_id | FT8756_KICK, __ATOMIC_RELEASE);
    LLOGI("ready addr=0x%02X points=%u", cfg->address, cfg->tp_num);
}

static int deinit(luat_tp_config_t *cfg)
{
    if (tp.cfg != cfg) {
        return 0;
    }
    __atomic_store_n(&work, 0, __ATOMIC_RELEASE);
    __atomic_store_n(&notify_cfg, NULL, __ATOMIC_RELAXED);
    __atomic_store_n(&notify_task, NULL, __ATOMIC_RELAXED);
    if (tp.timer) {
        luat_rtos_timer_stop(tp.timer);
        luat_rtos_timer_delete(tp.timer);
    }
    if (tp.irq_open) {
        luat_gpio_close(cfg->pin_int);
    }
    if (tp.reset_open) {
        luat_gpio_close(cfg->pin_rst);
    }
    memset(&tp, 0, sizeof(tp));
    memset(cfg->tp_data, 0, sizeof(cfg->tp_data));
    return 0;
}

/* 连续读失败后当前触点不可信，补一帧全松开，避免上层一直停在按下态。 */
static void release_all(luat_tp_config_t *cfg)
{
    luat_tp_data_t *points = cfg->tp_data;
    uint32_t now = (uint32_t)luat_mcu_ticks();

    memset(points, 0, sizeof(cfg->tp_data));
    for (unsigned i = 0; i < cfg->tp_num && i < LUAT_TP_TOUCH_MAX; i++) {
        if (!tp.contacts[i].active) {
            continue;
        }
        points[i] = (luat_tp_data_t){
            .timestamp = now, .track_id = i,
            .x_coordinate = tp.contacts[i].x, .y_coordinate = tp.contacts[i].y,
            .event = TP_EVENT_TYPE_UP,
        };
    }
    memset(tp.contacts, 0, sizeof(tp.contacts));
}

static int read_failure(int rc, uint8_t reg)
{
    luat_tp_config_t *cfg = tp.cfg;

    if (tp.failures < 3) {
        if (!tp.failures) {
            LLOGW("report reg=0x%02X failed: %d", reg, rc);
        }
        if (++tp.failures == 3) {
            LLOGW("report reg=0x%02X failed repeatedly: %d; will retry", reg, rc);
            release_all(cfg);
            update_work(cfg->read_message_id, FT8756_RETRY, FT8756_KICK);
            /* 返回 0 让上层把这一帧松开事件处理掉 */
            return 0;
        }
        update_work(cfg->read_message_id, FT8756_KICK, 0);
        return LUAT_TP_READ_NO_FRAME;
    }

    /* 重试仍然失败：I2C 或触摸 IC 可能已经卡死，定期硬复位后重新初始化。 */
    if (++tp.recover_ticks < FT8756_RECOVER_TICKS) {
        return LUAT_TP_READ_NO_FRAME;
    }
    tp.recover_ticks = 0;
    if (hw_init(cfg) == 0) {
        LLOGI("report recovered by hardware reset");
        tp.failures = 0;
        update_work(cfg->read_message_id, FT8756_KICK, FT8756_RETRY);
    } else {
        LLOGW("touch hardware reset failed: %d", rc);
    }
    return LUAT_TP_READ_NO_FRAME;
}

static int read_points(luat_tp_config_t *cfg, luat_tp_data_t *points)
{
    uint8_t meta[2], raw[FT8756_SLOTS * FT8756_RECORD_SIZE];
    uint8_t reg = 0x04;
    int rc = transfer(cfg, 0, reg, NULL, meta, sizeof(meta));
    if (!rc) {
        reg = 0x08;
        rc = transfer(cfg, 0, reg, NULL, meta, 1);
    }
    if (!rc) {
        reg = 0x06;
        rc = transfer(cfg, 0, reg, NULL, raw, sizeof(raw));
    }
    if (rc) {
        return read_failure(rc, reg);
    }

    struct contact next[FT8756_SLOTS] = {0};
    for (unsigned i = 0; i < cfg->tp_num; i++) {
        const uint8_t *slot = raw + i * FT8756_RECORD_SIZE;
        if (slot[0] != 1) {
            continue;
        }
        uint16_t x = slot[1] | ((slot[2] & 0x0f) << 8);
        uint16_t y = slot[3] | ((slot[4] & 0x0f) << 8);
        if (x >= cfg->w || y >= cfg->h) {
            return read_failure(-1, reg);
        }
        next[i] = (struct contact){x, y, true};
    }

    if (tp.failures >= 3) {
        LLOGI("report recovered");
        update_work(cfg->read_message_id, 0, FT8756_RETRY);
    }
    tp.failures = 0;
    tp.recover_ticks = 0;
    unsigned count = 0;
    bool changed = false;
    luat_tp_data_t frame[LUAT_TP_TOUCH_MAX] = {0};
    uint32_t now = (uint32_t)luat_mcu_ticks();
    for (unsigned i = 0; i < cfg->tp_num; i++) {
        const struct contact *old = &tp.contacts[i];
        const struct contact *p = &next[i];
        if (!old->active && !p->active) {
            continue;
        }
        changed |= p->active != old->active || p->x != old->x || p->y != old->y;
        count += p->active;
        frame[i] = (luat_tp_data_t){
            .timestamp = now, .track_id = i,
            .x_coordinate = p->active ? p->x : old->x,
            .y_coordinate = p->active ? p->y : old->y,
            .event = p->active ? (old->active ? TP_EVENT_TYPE_MOVE : TP_EVENT_TYPE_DOWN) : TP_EVENT_TYPE_UP,
        };
    }
    if (!changed) {
        return LUAT_TP_READ_NO_FRAME;
    }
    memcpy(tp.contacts, next, sizeof(next));
    memcpy(points, frame, sizeof(frame));
    return count;
}

static void read_done(luat_tp_config_t *cfg)
{
    bool active = false;
    for (unsigned i = 0; i < cfg->tp_num; i++) {
        active |= tp.contacts[i].active;
    }
    uint32_t set = active ? FT8756_ACTIVE : 0;
    if (tp.failures < 3 && luat_gpio_get(cfg->pin_int) == LUAT_GPIO_LOW) {
        set |= FT8756_KICK;
    }
    update_work(cfg->read_message_id, set, FT8756_QUEUED | FT8756_ACTIVE);
}

luat_tp_opts_t tp_config_ft8756 = {
    .name = "ft8756",
    .init = init,
    .activate = activate,
    .read = read_points,
    .read_done = read_done,
    .deinit = deinit,
    .default_pin_int = LUAT_GPIO_NONE,
};
#endif
