#include "luat_base.h"

#if !defined(LUAT_USE_TP_PC) && !defined(LUAT_USE_TP_TINY) && !defined(TYPE_EC718PM) && !defined(TYPE_EC718HM)
#include <string.h>
#include "luat_gpio.h"
#include "luat_tp.h"

#define LUAT_LOG_TAG "ft8201v.tp"
#include "luat_log.h"

#define FT8201V_ADDR 0x38
#define FT8201V_POINTS 10
#define FT8201V_RECORD_SIZE 6

static luat_tp_config_t *owner, *irq_listener;
static bool reset_open, irq_open;
static uint32_t generation;

static int read_reg(luat_tp_config_t *cfg, uint8_t reg, uint8_t *data, size_t len)
{
    return luat_i2c_transfer(cfg->i2c_id, cfg->address, &reg, 1, data, len);
}

static int touch_irq(int pin, void *token)
{
    (void)pin;
    luat_tp_config_t *cfg = __atomic_load_n(&irq_listener, __ATOMIC_ACQUIRE);
    uint32_t id = (uint32_t)(uintptr_t)token;
    if (cfg && cfg->read_message_id == id) {
        return luat_rtos_message_send(cfg->task_handle, id, cfg);
    }
    return 0;
}

static int init(luat_tp_config_t *cfg)
{
    if (owner || cfg->soft_i2c || cfg->pin_int == LUAT_GPIO_NONE ||
        cfg->pin_int == cfg->pin_rst || cfg->w <= 0 || cfg->h <= 0 || cfg->tp_num > FT8201V_POINTS) {
        return -1;
    }
    owner = cfg;
    cfg->address = FT8201V_ADDR;
    if (!cfg->tp_num) cfg->tp_num = FT8201V_POINTS;
    int rc = luat_i2c_setup(cfg->i2c_id, I2C_SPEED_FAST);
    if (rc) return rc;
    if (cfg->pin_rst != LUAT_GPIO_NONE) {
        luat_gpio_cfg_t reset = {.pin = cfg->pin_rst, .mode = LUAT_GPIO_OUTPUT,
                                 .pull = LUAT_GPIO_DEFAULT, .irq_type = LUAT_GPIO_NO_IRQ,
                                 .output_level = LUAT_GPIO_LOW};
        rc = luat_gpio_open(&reset);
        if (rc) return rc;
        reset_open = true;
        luat_rtos_task_sleep(20);
        rc = luat_gpio_set(cfg->pin_rst, LUAT_GPIO_HIGH);
        if (rc) return rc;
    }
    /* The touch firmware boots separately from the DSI panel. Match both ID bytes
     * before interpreting touch data; other FocalTech devices also use 0x38. */
    uint8_t high = 0, low = 0;
    for (unsigned attempt = 0; attempt < 5; ++attempt) {
        luat_rtos_task_sleep(attempt ? 40 : 200);
        rc = read_reg(cfg, 0xa3, &high, 1);
        if (!rc) rc = read_reg(cfg, 0x9f, &low, 1);
        if (!rc && high == 0x82 && low == 0xc1) break;
    }
    if (rc || high != 0x82 || low != 0xc1) {
        LLOGE("I2C%u addr=0x38 id=%02X%02X rc=%d", cfg->i2c_id, high, low, rc);
        return rc ? rc : -1;
    }
    if (++generation == 0) ++generation;
    cfg->read_message_id = generation;
    cfg->int_type = LUAT_GPIO_FALLING_IRQ;
    luat_gpio_cfg_t irq = {.pin = cfg->pin_int, .mode = LUAT_GPIO_IRQ,
                           .pull = LUAT_GPIO_PULLUP, .irq_type = cfg->int_type,
                           .irq_cb = touch_irq, .irq_args = (void *)(uintptr_t)generation};
    rc = luat_gpio_open(&irq);
    irq_open = !rc;
    if (!rc) LLOGI("I2C%u addr=0x38 id=82C1", cfg->i2c_id);
    return rc;
}

static void activate(luat_tp_config_t *cfg)
{
    /* The pin is already configured. Publish only after TP has accepted the device. */
    __atomic_store_n(&irq_listener, cfg, __ATOMIC_RELEASE);
    touch_irq(cfg->pin_int, (void *)(uintptr_t)cfg->read_message_id);
}

static int deinit(luat_tp_config_t *cfg)
{
    if (owner == cfg) {
        __atomic_store_n(&irq_listener, NULL, __ATOMIC_RELEASE);
        if (irq_open) luat_gpio_close(cfg->pin_int);
        if (reset_open) luat_gpio_close(cfg->pin_rst);
        irq_open = reset_open = false;
        owner = NULL;
        memset(cfg->tp_data, 0, sizeof(cfg->tp_data));
    }
    return 0;
}

/* TD_STATUS counts active fingers. Records may also describe fingers just
 * lifted. Match by the controller's tracking ID, not by record position. */
static int parse_report(luat_tp_config_t *cfg, const uint8_t *raw, luat_tp_data_t *points)
{
    unsigned expected = raw[2] & 0x0f;
    if (expected > FT8201V_POINTS) return LUAT_TP_READ_NO_FRAME; /* 0xff while starting */
    luat_tp_data_t next[FT8201V_POINTS] = {0};
    unsigned active = 0;
    uint16_t seen = 0;
    for (unsigned i = 0; expected && i < FT8201V_POINTS; ++i) {
        const uint8_t *p = raw + 3 + i * FT8201V_RECORD_SIZE;
        unsigned id = p[2] >> 4, event = p[0] >> 6;
        if (id == 0xf) break;
        if (id >= FT8201V_POINTS || event == 3 || (seen & (1u << id))) return LUAT_TP_READ_NO_FRAME;
        seen |= 1u << id;
        if (event == 1) continue;
        unsigned x = ((p[0] & 15u) << 8) | p[1];
        unsigned y = ((p[2] & 15u) << 8) | p[3];
        if (x >= cfg->w || y >= cfg->h) return LUAT_TP_READ_NO_FRAME;
        ++active;
        if (id < cfg->tp_num) {
            next[id] = (luat_tp_data_t){.track_id = id, .x_coordinate = x, .y_coordinate = y,
                                       .width = p[5] >> 4, .event = TP_EVENT_TYPE_DOWN};
        }
    }
    if (active != expected) return LUAT_TP_READ_NO_FRAME;
    uint32_t now = (uint32_t)luat_mcu_ticks();
    bool changed = false;
    unsigned reported = 0;
    for (unsigned id = 0; id < cfg->tp_num; ++id) {
        const luat_tp_data_t *old = &points[id];
        bool was_down = old->event == TP_EVENT_TYPE_DOWN || old->event == TP_EVENT_TYPE_MOVE;
        luat_tp_data_t *p = &next[id];
        if (p->event) {
            ++reported;
            if (was_down) p->event = TP_EVENT_TYPE_MOVE;
            changed |= !was_down || p->x_coordinate != old->x_coordinate || p->y_coordinate != old->y_coordinate;
        } else if (was_down) {
            *p = *old;
            p->event = TP_EVENT_TYPE_UP;
            changed = true;
        }
        p->timestamp = now;
    }
    if (!changed) return LUAT_TP_READ_NO_FRAME;
    memcpy(points, next, sizeof(next));
    return reported;
}

static int read_points(luat_tp_config_t *cfg, luat_tp_data_t *points)
{
    uint8_t raw[3 + FT8201V_POINTS * FT8201V_RECORD_SIZE];
    /* One repeated-start transaction keeps TD_STATUS and all contact records
     * in the same scan. An incomplete I2C read must not release active fingers. */
    int rc = read_reg(cfg, 0x00, raw, sizeof(raw));
    if (rc) rc = read_reg(cfg, 0x00, raw, sizeof(raw));
    if (rc) {
        LLOGW("report read rc=%d", rc);
        return LUAT_TP_READ_NO_FRAME;
    }
    return parse_report(cfg, raw, points);
}

luat_tp_opts_t tp_config_ft8201v = {
    .name = "ft8201v", .init = init, .activate = activate, .read = read_points, .deinit = deinit,
    .default_pin_int = LUAT_GPIO_NONE,
};
#endif
