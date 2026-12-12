#include "luat_base.h"

#ifdef LUAT_USE_NETDRV_IP_CAPTURE
#include "luat_netdrv_capture.h"
#include "luat_netdrv_capture_pc.h"
#include "luat_network_adapter.h"
#include "luat_msgbus.h"
#include "luat_mcu.h"
#include "luat_rtos.h"
#include "luat_pc_log.h"
#include "luat_pc_pcap_writer.h"
#include <stdlib.h>
#include <time.h>

#define LUAT_LOG_TAG "netdrv.pcap"
#include "luat_log.h"

#define CAPTURE_QUEUE_LEN 64
typedef struct {
    uint8_t data[LUAT_NETDRV_CAPTURE_HEADER_LEN + LUAT_NETDRV_CAPTURE_MAX_LEN];
} capture_entry_t;

static capture_entry_t queue[CAPTURE_QUEUE_LEN];
static luat_rtos_mutex_t mutex;
static unsigned head, count;
static int notified, accepting, failed;
static uint16_t enabled[NW_ADAPTER_INDEX_LWIP_NETIF_QTY];
static uint64_t epoch_base_ms;
static luat_pc_pcap_writer_t writer;

static uint16_t get16(const uint8_t *p) { return p[0] | ((uint16_t)p[1] << 8); }
static uint64_t get64(const uint8_t *p) {
    uint64_t n = 0;
    for (unsigned i = 0; i < 8; ++i) n |= (uint64_t)p[i] << (8 * i);
    return n;
}

static void write_failed(void) {
    luat_rtos_mutex_lock(mutex, LUAT_WAIT_FOREVER);
    int report = !failed;
    failed = 1;
    luat_rtos_mutex_unlock(mutex);
    if (report) LLOGE("PCAP write failed: %s", writer.path);
}

/* Runs on the existing Lua message loop, never on a network/AirLink callback. */
static int drain(lua_State *L, void *ptr) {
    (void)L; (void)ptr;
    for (unsigned n = 0; n < CAPTURE_QUEUE_LEN; ++n) {
        capture_entry_t entry;
        luat_rtos_mutex_lock(mutex, LUAT_WAIT_FOREVER);
        if (!count) {
            luat_rtos_mutex_unlock(mutex);
            break;
        }
        entry = queue[head];
        head = (head + 1) % CAPTURE_QUEUE_LEN;
        --count;
        int skip = failed;
        luat_rtos_mutex_unlock(mutex);
        uint16_t original = get16(entry.data + 16), captured = get16(entry.data + 18);
        if (skip || luat_pc_pcap_writer_packet(&writer, epoch_base_ms + get64(entry.data + 8),
                entry.data + LUAT_NETDRV_CAPTURE_HEADER_LEN, captured, original)) {
            if (!skip) write_failed();
        }
    }
    if (luat_pc_pcap_writer_flush(&writer)) write_failed();
    luat_rtos_mutex_lock(mutex, LUAT_WAIT_FOREVER);
    notified = 0;
    if (count) {
        rtos_msg_t msg = {0};
        msg.handler = drain;
        if (luat_msgbus_put(&msg, 0) == 0) notified = 1;
        /* A failed notification is retried by the next packet or drained on shutdown. */
    }
    luat_rtos_mutex_unlock(mutex);
    return 0;
}

void luat_netdrv_capture_pc_stop(void) {
    if (!mutex) return;
    luat_rtos_mutex_lock(mutex, LUAT_WAIT_FOREVER);
    accepting = 0;
    luat_rtos_mutex_unlock(mutex);
    drain(NULL, NULL);
    if (luat_pc_pcap_writer_close(&writer)) write_failed();
}

/* Initialize before starting network threads, so callbacks see a fully published mutex. */
int luat_netdrv_capture_pc_init(void) {
    if (luat_rtos_mutex_create(&mutex)) return -1;
    if (atexit(luat_netdrv_capture_pc_stop)) {
        luat_rtos_mutex_delete(mutex);
        mutex = NULL;
        return -1;
    }
    return 0;
}

int luat_netdrv_capture_platform_config(int id, uint16_t snaplen) {
    /* netdrv.ctrl is dispatched by the Lua thread, which also owns writer/drain. */
    if (!mutex) return -1;
    unsigned active = 0;
    for (unsigned i = 1; i < NW_ADAPTER_INDEX_LWIP_NETIF_QTY; ++i) active += enabled[i] != 0;
    if (snaplen && !active) {
        struct timespec ts;
        if (timespec_get(&ts, TIME_UTC) != TIME_UTC || luat_log_ensure_dir()) return -1;
        uint64_t now = (uint64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
        if (luat_pc_pcap_writer_init(&writer, luat_log_get_dir(), now, LUAT_PC_PCAP_FILE_LIMIT)) return -1;
        epoch_base_ms = now - luat_mcu_tick64_ms();
        luat_rtos_mutex_lock(mutex, LUAT_WAIT_FOREVER);
        failed = 0;
        accepting = 1;
        luat_rtos_mutex_unlock(mutex);
        LLOGI("IP capture enabled, PCAP directory: %s (200 MiB/file)", luat_log_get_dir());
    }
    enabled[id] = snaplen;
    active = 0;
    for (unsigned i = 1; i < NW_ADAPTER_INDEX_LWIP_NETIF_QTY; ++i) active += enabled[i] != 0;
    if (!active) luat_netdrv_capture_pc_stop();
    return 0;
}

int luat_netdrv_capture_log_write(const uint8_t *record, size_t len) {
    if (!record || len < LUAT_NETDRV_CAPTURE_HEADER_LEN || len > sizeof(queue[0].data)
        || record[0] != 1 || !get16(record + 18) || get16(record + 18) > get16(record + 16)
        || len != LUAT_NETDRV_CAPTURE_HEADER_LEN + (size_t)get16(record + 18) || !mutex) return -1;
    /* Contention/queue-full drops a snapshot, never waits for disk or changes forwarding. */
    if (luat_rtos_mutex_lock(mutex, 0)) return -1;
    if (!accepting || failed) {
        luat_rtos_mutex_unlock(mutex);
        return -1;
    }
    if (!notified) {
        rtos_msg_t msg = {0};
        msg.handler = drain;
        if (luat_msgbus_put(&msg, 0)) { luat_rtos_mutex_unlock(mutex); return -1; }
        notified = 1;
    }
    /* Retry a lost drain notification even when the queue is still full. */
    if (count == CAPTURE_QUEUE_LEN) {
        luat_rtos_mutex_unlock(mutex);
        return -1;
    }
    capture_entry_t *entry = &queue[(head + count) % CAPTURE_QUEUE_LEN];
    memcpy(entry->data, record, len);
    ++count;
    luat_rtos_mutex_unlock(mutex);
    return 0;
}
#endif
