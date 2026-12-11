#include "luat_base.h"

#ifdef LUAT_USE_NETDRV_IP_CAPTURE
#include "luat_netdrv_capture.h"
#include "luat_netdrv.h"
#include "luat_mem.h"
#include "luat_mcu.h"
#include "lwip/pbuf.h"

#ifdef _MSC_VER
#include <intrin.h>
#endif

static uint32_t snaplens[NW_ADAPTER_INDEX_LWIP_NETIF_QTY];
static uint32_t sequence;
static uint32_t dropped;

LUAT_WEAK uint32_t luat_netdrv_capture_counter_add(uint32_t *counter) {
#ifdef LUAT_BSP_PC
    (void)counter;
    return 0;
#else
    return __sync_add_and_fetch(counter, 1);
#endif
}

static uint32_t capture_load(uint32_t *value) {
#ifdef _MSC_VER
    return (uint32_t)_InterlockedCompareExchange((volatile long *)value, 0, 0);
#else
    return __atomic_load_n(value, __ATOMIC_ACQUIRE);
#endif
}

static void capture_store(uint32_t *dest, uint32_t value) {
#ifdef _MSC_VER
    _InterlockedExchange((volatile long *)dest, (long)value);
#else
    __atomic_store_n(dest, value, __ATOMIC_RELEASE);
#endif
}

static void put_u16(uint8_t *dest, uint16_t value) {
    dest[0] = (uint8_t)value;
    dest[1] = (uint8_t)(value >> 8);
}

static void put_u32(uint8_t *dest, uint32_t value) {
    for (unsigned i = 0; i < 4; ++i) {
        dest[i] = (uint8_t)(value >> (8 * i));
    }
}

static void put_u64(uint8_t *dest, uint64_t value) {
    for (unsigned i = 0; i < 8; ++i) {
        dest[i] = (uint8_t)(value >> (8 * i));
    }
}

uint32_t luat_netdrv_capture_dropped(void) {
    return capture_load(&dropped);
}

/* PC supplies its own configuration hook; MSVC has no weak definitions. */
#ifndef LUAT_BSP_PC
LUAT_WEAK int luat_netdrv_capture_platform_config(int id, uint16_t snaplen) {
    (void)id;
    (void)snaplen;
    return 0;
}
#endif

int luat_netdrv_capture_config(int id, uint16_t snaplen) {
    if (id <= NW_ADAPTER_INDEX_LWIP_NONE || id >= NW_ADAPTER_INDEX_LWIP_NETIF_QTY
        || snaplen > LUAT_NETDRV_CAPTURE_MAX_LEN) {
        return -1;
    }
    uint32_t previous = capture_load(&snaplens[id]);
    capture_store(&snaplens[id], snaplen);
    int ret = luat_netdrv_capture_platform_config(id, snaplen);
    if (ret) {
        capture_store(&snaplens[id], previous);
        return ret;
    }
    return 0;
}

static uint16_t capture_limit(int id) {
    if (id <= NW_ADAPTER_INDEX_LWIP_NONE || id >= NW_ADAPTER_INDEX_LWIP_NETIF_QTY) {
        return 0;
    }
    return (uint16_t)capture_load(&snaplens[id]);
}

/* Read just the headers from a possibly chained pbuf. Never move its payload. */
static int packet_info(const struct pbuf *p, int ethernet, uint16_t *offset, uint16_t *original) {
    uint8_t header[40];
    uint16_t pos = 0;
    if (ethernet) {
        if (pbuf_copy_partial(p, header, 14, 0) != 14) {
            return -1;
        }
        uint16_t type = ((uint16_t)header[12] << 8) | header[13];
        pos = 14;
        /* Support both single VLAN and provider/customer double tagging. */
        for (unsigned tags = 0; type == 0x8100 || type == 0x88A8; ++tags) {
            if (tags == 2 || pbuf_copy_partial(p, header, 4, pos) != 4) {
                return -1;
            }
            type = ((uint16_t)header[2] << 8) | header[3];
            pos += 4;
        }
        if (type != 0x0800 && type != 0x86DD) {
            return -1;
        }
    }
    if (pbuf_copy_partial(p, header, 1, pos) != 1) {
        return -1;
    }
    uint32_t length;
    if (header[0] >> 4 == 4) {
        if (pbuf_copy_partial(p, header, 20, pos) != 20) {
            return -1;
        }
        unsigned ihl = (header[0] & 15) * 4;
        length = ((uint16_t)header[2] << 8) | header[3];
        if (ihl < 20 || length < ihl) {
            return -1;
        }
    } else if (header[0] >> 4 == 6) {
        if (pbuf_copy_partial(p, header, 40, pos) != 40) {
            return -1;
        }
        length = 40 + (((uint16_t)header[4] << 8) | header[5]);
    } else {
        return -1;
    }
    if ((uint32_t)pos + length > p->tot_len) {
        return -1;
    }
    *offset = pos;
    *original = (uint16_t)length;
    return 0;
}

static uint8_t *capture_record(int id, int tx, uint16_t original, uint16_t length, uint64_t tick) {
    uint32_t seq = luat_netdrv_capture_counter_add(&sequence);
    uint16_t record_len = LUAT_NETDRV_CAPTURE_HEADER_LEN + length;
    uint8_t *data = luat_heap_malloc(record_len);
    if (!data) {
        luat_netdrv_capture_counter_add(&dropped);
        return NULL;
    }
    data[0] = 1;
    data[1] = (uint8_t)id;
    data[2] = tx != 0;
    data[3] = 0;
    put_u32(data + 4, seq);
    put_u64(data + 8, tick);
    put_u16(data + 16, original);
    put_u16(data + 18, length);
    return data;
}

void luat_netdrv_capture_snapshot(int id, int tx, const uint8_t *packet, uint16_t captured,
                                 uint16_t original, uint64_t tick_ms) {
    uint16_t limit = capture_limit(id);
    if (!limit || !packet || !captured || captured > original
        || captured > LUAT_NETDRV_CAPTURE_MAX_LEN
        || !((packet[0] >> 4 == 4 && original >= 20) || (packet[0] >> 4 == 6 && original >= 40))) {
        return;
    }
    uint16_t length = captured < limit ? captured : limit;
    uint8_t *data = capture_record(id, tx, original, length, tick_ms);
    if (!data) return;
    memcpy(data + LUAT_NETDRV_CAPTURE_HEADER_LEN, packet, length);
    if (luat_netdrv_capture_log_write(data, LUAT_NETDRV_CAPTURE_HEADER_LEN + length) != 0) {
        luat_netdrv_capture_counter_add(&dropped);
    }
    luat_heap_free(data);
}

void luat_netdrv_capture_pbuf(int id, int tx, const struct pbuf *p, int ethernet) {
    uint16_t limit = capture_limit(id);
    if (!limit || !p) {
        return;
    }
    uint16_t offset, original;
    if (packet_info(p, ethernet, &offset, &original)) {
        return;
    }
    uint16_t length = original < limit ? original : limit;
    uint16_t record_len = LUAT_NETDRV_CAPTURE_HEADER_LEN + length;
    uint8_t *data = capture_record(id, tx, original, length, luat_mcu_tick64_ms());
    if (!data) return;
    /* The platform copies the record into its existing log buffer before returning. */
    if (pbuf_copy_partial(p, data + LUAT_NETDRV_CAPTURE_HEADER_LEN, length, offset) != length
        || luat_netdrv_capture_log_write(data, record_len) != 0) {
        luat_netdrv_capture_counter_add(&dropped);
    }
    luat_heap_free(data);
}

void luat_netdrv_capture_raw(int id, int tx, const uint8_t *data, uint16_t len, int ethernet) {
    if (!capture_limit(id) || !data) {
        return;
    }
    struct pbuf buffer = {0};
    buffer.payload = (void *)data;
    buffer.len = len;
    buffer.tot_len = len;
    luat_netdrv_capture_pbuf(id, tx, &buffer, ethernet);
}

#endif
