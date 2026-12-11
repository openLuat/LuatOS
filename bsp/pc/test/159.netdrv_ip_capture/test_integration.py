"""Software integration checks of real netdrv/AirLink capture and the PC sink.

Build output stays under bsp/pc/build. HAL, forwarding destination, mutex and Lua
message dispatch are stubs; packet parsing, record construction, hook placement,
bounded capture queue, disk sink and PCAP writer are current repository code.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import struct
import shutil
import subprocess
from datetime import datetime

HERE = Path(__file__).resolve().parent
DEFAULT_REPO = HERE.parents[3]
GCC = shutil.which('gcc')


def function(text, signature):
    start = text.index(signature)
    brace = text.index('{', start)
    depth, end = 1, brace + 1
    while depth:
        depth += (text[end] == '{') - (text[end] == '}')
        end += 1
    return text[start:end]


HEADERS = {
    'luat_base.h': '''#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#define LUAT_USE_NETDRV_IP_CAPTURE 1
#define LUAT_BSP_PC 1
#define LUAT_USE_AIRLINK_INSTANCE 1
#ifdef _WIN32
#define LUAT_WEAK
#else
#define LUAT_WEAK __attribute__((weak))
#endif
#define __NETDRV_CODE_IN_RAM__
#define __AIRLINK_CODE_IN_RAM__
typedef struct lua_State lua_State;
''',
    'lwip/err.h': '''#pragma once
typedef int err_t;
#define ERR_MEM (-1)
#define ERR_BUF (-2)
#define ERR_IF (-12)
#define ERR_ARG (-16)
''',
    'lwip/pbuf.h': '''#pragma once
#include <stdint.h>
struct pbuf { struct pbuf *next; void *payload; uint16_t len, tot_len, ref; };
uint16_t pbuf_copy_partial(const struct pbuf *, void *, uint16_t, uint16_t);
''',
    'luat_netdrv.h': '''#pragma once
#include "luat_base.h"
#include "lwip/err.h"
#include "lwip/pbuf.h"
#define NW_ADAPTER_INDEX_LWIP_NETIF_QTY 17
#define NW_ADAPTER_INDEX_LWIP_NONE 0
#define NW_ADAPTER_QTY 17
#define NETIF_FLAG_ETHARP 2
#define NETIF_FLAG_ETHERNET 4
#define LUAT_HEAP_PSRAM 1
struct netif;
typedef err_t (*netif_linkoutput_fn)(struct netif *, struct pbuf *);
struct netif { unsigned flags; void *state; netif_linkoutput_fn linkoutput; };
struct luat_netdrv;
typedef void (*luat_netdrv_dataout_cb)(struct luat_netdrv *, void *, uint8_t *, uint16_t);
typedef struct luat_netdrv { int id; struct netif *netif; luat_netdrv_dataout_cb dataout; void *userdata; } luat_netdrv_t;
luat_netdrv_t *luat_netdrv_get(int);
int luat_netdrv_netif_input_proxy(struct netif *, uint8_t *, uint16_t);
''',
    'luat_network_adapter.h': '#pragma once\n#include "luat_netdrv.h"\n',
    'luat_netdrv_event.h': '''#pragma once
#include "luat_base.h"
#include "lwip/pbuf.h"
#define LUAT_NETDRV_CH_HW 0x10
#define LUAT_NETDRV_CH_LWIP 0x20
#define LUAT_NETDRV_CH_NAPT 0x30
int luat_netdrv_has_pkg_cb_on(uint8_t, uint8_t);
void luat_netdrv_fire_pkg_event(uint8_t, uint8_t, uint8_t *, uint16_t);
''',
    'luat_netdrv_napt.h': '''#pragma once
#include <stddef.h>
#include <stdint.h>
int luat_netdrv_napt_pkg_input(int, uint8_t *, size_t);
int luat_netdrv_napt_get_gw_adapter(void);
''',
    'luat_mem.h': '''#pragma once
#include <stddef.h>
void *luat_heap_malloc(size_t);
void luat_heap_free(void *);
void *luat_heap_opt_zalloc(int, size_t);
void luat_heap_opt_free(int, void *);
''',
    'luat_mcu.h': '#pragma once\n#include <stdint.h>\nuint64_t luat_mcu_tick64_ms(void);\n',
    'luat_msgbus.h': '''#pragma once
#include "luat_base.h"
typedef struct { int (*handler)(lua_State *, void *); int arg1, arg2; void *ptr; } rtos_msg_t;
int luat_msgbus_put(rtos_msg_t *, int);
''',
    'luat_rtos.h': '''#pragma once
#include <stdint.h>
typedef struct test_mutex *luat_rtos_mutex_t;
#define LUAT_WAIT_FOREVER UINT32_MAX
int luat_rtos_mutex_create(luat_rtos_mutex_t *);
int luat_rtos_mutex_lock(luat_rtos_mutex_t, uint32_t);
int luat_rtos_mutex_unlock(luat_rtos_mutex_t);
int luat_rtos_mutex_delete(luat_rtos_mutex_t);
''',
    'luat_pc_log.h': '#pragma once\nint luat_log_ensure_dir(void);\nconst char *luat_log_get_dir(void);\n',
    'luat_log.h': '''#pragma once
#define LLOGE(...) ((void)0)
#define LLOGW(...) ((void)0)
#define LLOGI(...) ((void)0)
#define LLOGD(...) ((void)0)
''',
}

PRELUDE = r'''
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>
#include "luat_base.h"
#include "luat_netdrv.h"
#include "luat_netdrv_pkg.h"
#include "luat_netdrv_capture.h"
#include "luat_netdrv_capture_pc.h"
#include "luat_pc_pcap_writer.h"
#include "luat_mem.h"
#include "luat_msgbus.h"
#include "luat_rtos.h"
#include "luat_log.h"

typedef struct luat_airlink_cmd { uint16_t cmd, len; uint8_t data[]; } luat_airlink_cmd_t;
typedef struct { uint64_t total, ok, err, drop; } airlink_statistic_part_t;
typedef struct { airlink_statistic_part_t rx_pkg, tx_pkg, wait_rdy, rx_ip, tx_ip,
    rx_bytes, tx_bytes, rx_napt_ip, rx_napt_bytes, event_timeout, event_rdy_irq, event_new_data;
    struct { uint64_t tx_retx, arq_giveup, arq_nego_timeout, rx_dup, rx_adopt; } arq;
} airlink_statistic_t;
airlink_statistic_t g_airlink_statistic;
uint32_t g_netdrv_debug_enable;
static struct netif netifs[17];
static luat_netdrv_t drivers[17];
static rtos_msg_t messages[256];
static unsigned message_head, message_count, forward_tx, forward_rx, callback_count;
static unsigned live_allocations;
static int reject_message, reject_trylock, reject_capture_alloc, intercept_tx;
static uint64_t tick;
static const char *directory;
static FILE *expected;
static uint8_t refill_bytes[200];
static unsigned refill_remaining, refilling;
static void refill(void);
struct test_mutex { int locked; };

int luat_rtos_mutex_create(luat_rtos_mutex_t *m) { *m = calloc(1, sizeof(**m)); return *m ? 0 : -1; }
int luat_rtos_mutex_lock(luat_rtos_mutex_t m, uint32_t timeout) {
    assert(m); if (!timeout && (reject_trylock || m->locked)) return -1;
    assert(!m->locked); m->locked = 1; return 0;
}
int luat_rtos_mutex_unlock(luat_rtos_mutex_t m) {
    assert(m && m->locked); m->locked = 0;
    /* Deterministically interleave a producer after each drain pop. */
    if (refill_remaining && !refilling) {
        refilling = 1; --refill_remaining; refill(); refilling = 0;
    }
    return 0;
}
int luat_rtos_mutex_delete(luat_rtos_mutex_t m) { free(m); return 0; }
int luat_msgbus_put(rtos_msg_t *msg, int wait) {
    (void)wait; if (reject_message) return -1;
    assert(message_count < 256); messages[(message_head + message_count++) % 256] = *msg; return 0;
}
static void dispatch_messages(void) {
    unsigned guard = 0;
    while (message_count) { assert(++guard < 512); rtos_msg_t m = messages[message_head];
        message_head = (message_head + 1) % 256; --message_count; m.handler(NULL, NULL); }
}
uint64_t luat_mcu_tick64_ms(void) { return ++tick; }
int luat_log_ensure_dir(void) { struct stat s; return stat(directory, &s) || !(s.st_mode & S_IFDIR) ? -1 : 0; }
const char *luat_log_get_dir(void) { return directory; }
void *luat_heap_malloc(size_t n) { if (reject_capture_alloc && n <= 1520) return NULL;
    void *p = malloc(n); assert(p); ++live_allocations; return p; }
void luat_heap_free(void *p) { if (p) { assert(live_allocations); --live_allocations; free(p); } }
void *luat_heap_opt_zalloc(int kind, size_t n) { (void)kind; void *p = calloc(1, n); assert(p); ++live_allocations; return p; }
void luat_heap_opt_free(int kind, void *p) { (void)kind; luat_heap_free(p); }
luat_netdrv_t *luat_netdrv_get(int id) { return id > 0 && id < 17 ? &drivers[id] : NULL; }
int luat_netdrv_has_pkg_cb_on(uint8_t id, uint8_t channel) { (void)id; return intercept_tx && channel == LUAT_NETDRV_CH_LWIP; }
void luat_netdrv_fire_pkg_event(uint8_t id, uint8_t channel, uint8_t *p, uint16_t n) {
    (void)id; (void)channel; (void)p; (void)n; ++callback_count;
}
int luat_netdrv_napt_pkg_input(int id, uint8_t *p, size_t n) { (void)id; (void)p; (void)n; return 0; }
int luat_netdrv_napt_get_gw_adapter(void) { return -1; }
int luat_netdrv_netif_input_proxy(struct netif *n, uint8_t *p, uint16_t len) {
    (void)n; assert(p && len); ++forward_rx; return 0;
}
int luat_airlink_context_link(void) { return -1; }
int luat_airlink_link_adapter(int id, int adapter) { (void)id; return adapter; }
airlink_statistic_t *luat_airlink_link_statistics(int id) { (void)id; return &g_airlink_statistic; }
void luat_airlink_statistics_add(uint64_t *p, uint64_t v) { *p += v; }
int luat_airlink_queue_send_ippkg(uint8_t id, uint8_t *p, size_t n) { assert(id && p && n); ++forward_tx; return 0; }
void luat_airlink_hexdump(const char *s, const uint8_t *p, size_t n) { (void)s; (void)p; (void)n; }
uint16_t pbuf_copy_partial(const struct pbuf *p, void *out, uint16_t n, uint16_t skip) {
    uint16_t done = 0;
    for (; p && n; p = p->next) {
        if (skip >= p->len) { skip -= p->len; continue; }
        uint16_t take = p->len - skip; if (take > n) take = n;
        memcpy((uint8_t *)out + done, (uint8_t *)p->payload + skip, take);
        done += take; n -= take; skip = 0;
    }
    return done;
}
'''

HARNESS = r'''
static size_t packet(uint8_t *p, int ipv6, uint16_t n, uint8_t marker) {
    assert(n >= 48); for (unsigned i = 0; i < n; i++) p[i] = (uint8_t)(i ^ marker);
    if (ipv6) { p[0] = 0x60; p[4] = (n - 40) >> 8; p[5] = n - 40; p[6] = 17; p[7] = 64; }
    else { p[0] = 0x45; p[2] = n >> 8; p[3] = n; p[6] = p[7] = 0; p[9] = 17; }
    return n;
}
static size_t frame(uint8_t *dst, const uint8_t *ip, uint16_t n, int ipv6, int vlan) {
    memset(dst, 0, 14); dst[12] = vlan ? 0x88 : (ipv6 ? 0x86 : 0x08); dst[13] = vlan ? 0xa8 : (ipv6 ? 0xdd : 0);
    unsigned pos = 14;
    if (vlan) { dst[pos++] = 0; dst[pos++] = 7; dst[pos++] = 0x81; dst[pos++] = 0;
        dst[pos++] = 0; dst[pos++] = 9; dst[pos++] = ipv6 ? 0x86 : 0x08; dst[pos++] = ipv6 ? 0xdd : 0; }
    memcpy(dst + pos, ip, n); return pos + n;
}
static void expect(const uint8_t *ip, uint16_t original, uint16_t captured) {
    assert(fwrite(&original, 2, 1, expected) == 1); assert(fwrite(&captured, 2, 1, expected) == 1);
    assert(fwrite(ip, 1, captured, expected) == captured);
}
static void rx(int id, uint8_t *data, uint16_t n) {
    luat_airlink_cmd_t *c = malloc(sizeof(*c) + n + 1); assert(c);
    c->cmd = 0x100; c->len = n + 1; c->data[0] = id; memcpy(c->data + 1, data, n);
    assert(luat_airlink_cmd_exec_ip_pkg(c, NULL) == 0); assert(!memcmp(c->data + 1, data, n)); free(c);
}
static void tx_pbuf(int id, uint8_t *data, uint16_t n) {
    struct pbuf c = {NULL, data + 31, n - 31, n - 31, 2};
    struct pbuf b = {&c, data + 9, 22, n - 9, 2};
    struct pbuf a = {&b, data, 9, n, 2};
    assert(netif_output(&netifs[id], &a) == 0);
    assert(a.payload == data && a.len == 9 && a.tot_len == n && a.ref == 2 && a.next == &b && b.ref == 2 && c.ref == 2);
}
static void tx_raw(int id, uint8_t *data, uint16_t n) {
    assert(luat_netdrv_pkg_output(id, LUAT_NETDRV_CH_HW, data, n) == 0);
}
static void refill(void) { tx_raw(5, refill_bytes, sizeof(refill_bytes)); }
int main(int argc, char **argv) {
    assert(argc == 3); directory = argv[2]; char path[1024];
    snprintf(path, sizeof(path), "%s/expected.bin", directory); expected = fopen(path, "wb"); assert(expected);
    for (int i = 1; i < 17; i++) { drivers[i].id = i; drivers[i].netif = &netifs[i];
        drivers[i].dataout = luat_netdrv_whale_dataout; netifs[i].state = &drivers[i]; }
    netifs[4].flags = NETIF_FLAG_ETHARP;
    assert(luat_netdrv_capture_pc_init() == 0);
    uint32_t counter = 7;
    assert(luat_netdrv_capture_counter_add(&counter) == 0 && counter == 7);
    assert(luat_netdrv_capture_config(0, 128) == -1);
    assert(luat_netdrv_capture_config(5, 1501) == -1);
    uint8_t ip[1500], ethernet[1522]; packet(ip, 0, 200, 11);
    if (!strcmp(argv[1], "off")) {
        rx(5, ip, 200); tx_raw(5, ip, 200); tx_pbuf(5, ip, 200);
        assert(forward_rx == 1 && forward_tx == 2 && !message_count);
    } else if (!strcmp(argv[1], "writer")) {
        luat_pc_pcap_writer_t w; assert(luat_pc_pcap_writer_init(&w, directory, 1234, 1540) == 0);
        packet(ip, 0, 1500, 44); assert(luat_pc_pcap_writer_packet(&w, 1700000000000ULL, ip, 1500, 1500) == 0); expect(ip, 1500, 1500);
        packet(ip, 1, 200, 45); assert(luat_pc_pcap_writer_packet(&w, 1700000000001ULL, ip, 128, 200) == 0); expect(ip, 200, 128);
        assert(luat_pc_pcap_writer_close(&w) == 0);
    } else {
        assert(luat_netdrv_capture_config(5, 128) == 0);
        if (!strcmp(argv[1], "normal")) {
            assert(luat_netdrv_capture_config(4, 128) == 0);
            for (int family = 0; family < 2; family++) for (int eth = 0; eth < 2; eth++) {
                uint16_t original = 200 + family * 20 + eth * 10; packet(ip, family, original, 30 + family * 2 + eth);
                int id = eth ? 4 : 5; uint8_t *bytes = eth ? ethernet : ip;
                uint16_t length = eth ? frame(ethernet, ip, original, family, family) : original;
                rx(id, bytes, length); expect(ip, original, 128);
                tx_pbuf(id, bytes, length); expect(ip, original, 128);
                tx_raw(id, bytes, length); expect(ip, original, 128);
                dispatch_messages();
            }
            unsigned before = forward_tx; intercept_tx = 1; tx_pbuf(5, ip, 220); intercept_tx = 0;
            assert(callback_count == 1 && forward_tx == before);
            rx(6, ip, 220); tx_raw(6, ip, 220); /* Unselected adapter forwards only. */
            assert(luat_netdrv_capture_config(4, 0) == 0); assert(luat_netdrv_capture_config(5, 0) == 0);
            rx(5, ip, 220); tx_pbuf(5, ip, 220); /* Disabled capture forwards only. */
            assert(forward_rx == 6 && forward_tx == 10);
        } else if (!strcmp(argv[1], "queuefull")) {
            for (unsigned i = 0; i < 64; i++) { tx_raw(5, ip, 200); expect(ip, 200, 128); }
            tx_raw(5, ip, 200); tx_pbuf(5, ip, 200); rx(5, ip, 200);
            assert(forward_tx == 66 && forward_rx == 1);
            dispatch_messages();
        } else if (!strcmp(argv[1], "reschedule_full")) {
            for (unsigned i = 0; i < 64; ++i) { tx_raw(5, ip, 200); expect(ip, 200, 128); }
            memcpy(refill_bytes, ip, sizeof(refill_bytes));
            refill_remaining = 64; reject_message = 1;
            dispatch_messages();
            assert(!refill_remaining && !message_count);
            for (unsigned i = 0; i < 64; ++i) expect(ip, 200, 128);
            reject_message = 0;
            tx_raw(5, ip, 200); /* Full queue must still retry the missing notification. */
            assert(message_count == 1);
            dispatch_messages();
            assert(forward_tx == 129);
        } else if (!strcmp(argv[1], "message_fail") || !strcmp(argv[1], "contention") || !strcmp(argv[1], "allocation_fail")) {
            reject_message = !strcmp(argv[1], "message_fail"); reject_trylock = !strcmp(argv[1], "contention");
            reject_capture_alloc = !strcmp(argv[1], "allocation_fail"); tx_raw(5, ip, 200);
            assert(forward_tx == 1);
            reject_message = reject_trylock = reject_capture_alloc = 0;
            tx_pbuf(5, ip, 200); expect(ip, 200, 128); dispatch_messages();
            assert(forward_tx == 2);
        } else if (!strcmp(argv[1], "closed")) {
            tx_raw(5, ip, 200); expect(ip, 200, 128);
            luat_netdrv_capture_pc_stop(); luat_netdrv_capture_pc_stop();
            rx(5, ip, 200); tx_raw(5, ip, 200);
            assert(forward_rx == 1 && forward_tx == 2);
            dispatch_messages();
        } else if (!strcmp(argv[1], "unselected")) {
            rx(6, ip, 200); tx_pbuf(6, ip, 200); assert(forward_rx == 1 && forward_tx == 1 && !message_count);
        } else if (!strcmp(argv[1], "atexit")) {
            rx(5, ip, 200); expect(ip, 200, 128); tx_raw(5, ip, 200); expect(ip, 200, 128);
            tx_pbuf(5, ip, 200); expect(ip, 200, 128); assert(message_count == 1);
            /* Return without dispatching/stopping; the real sink's atexit drains. */
        } else assert(!"unknown scenario");
    }
    assert(!luat_netdrv_capture_dropped());
    assert(!live_allocations); assert(fclose(expected) == 0);
    printf("PASS %s tx=%u rx=%u pending_notifications=%u\n", argv[1], forward_tx, forward_rx, message_count);
    return 0;
}
'''


def parse_pcap(path):
    data = path.read_bytes()
    assert len(data) >= 24, path
    assert struct.unpack_from('<IHHIIII', data) == (0xa1b2c3d4, 2, 4, 0, 0, 1500, 101), path
    offset, records = 24, []
    while offset < len(data):
        assert offset + 16 <= len(data), path
        sec, usec, captured, original = struct.unpack_from('<IIII', data, offset)
        assert sec and usec < 1_000_000 and 0 < captured <= min(original, 1500), path
        packet = data[offset + 16:offset + 16 + captured]
        assert len(packet) == captured and packet[0] >> 4 in (4, 6), path
        records.append((original, captured, packet))
        offset += 16 + captured
    assert offset == len(data), path
    return records


def parse_expected(path):
    data, offset, records = path.read_bytes(), 0, []
    while offset < len(data):
        original, captured = struct.unpack_from('<HH', data, offset)
        packet = data[offset + 4:offset + 4 + captured]
        assert len(packet) == captured
        records.append((original, captured, packet))
        offset += 4 + captured
    assert offset == len(data)
    return records


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--repo', type=Path, default=DEFAULT_REPO)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    if not GCC: raise SystemExit('gcc is required')
    repo = args.repo.resolve()
    net = repo / 'components/network/netdrv'
    pc = repo / 'bsp/pc'
    output = args.output or pc / 'build/netdrv_capture_test'
    build = output / 'build'
    build.mkdir(parents=True, exist_ok=True)
    headers = dict(HEADERS)
    headers['luat_netdrv_capture.h'] = (net / 'include/luat_netdrv_capture.h').read_text(encoding='utf-8')
    headers['luat_netdrv_pkg.h'] = (net / 'include/luat_netdrv_pkg.h').read_text(encoding='utf-8')
    headers['luat_netdrv_capture_pc.h'] = (pc / 'include/luat_netdrv_capture_pc.h').read_text(encoding='utf-8')
    for name, content in headers.items():
        target = build / 'include' / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding='utf-8')
    whale_path = net / 'src/luat_netdrv_whale.c'
    exec_path = repo / 'components/airlink/src/exec/luat_airlink_cmd_exec_ippkg.c'
    whale = whale_path.read_text(encoding='utf-8')
    extracted = '\n\n'.join([
        function(whale, 'void luat_netdrv_whale_dataout('),
        function(whale[whale.index('void luat_netdrv_whale_dataout('):], 'static err_t netif_output('),
        function(exec_path.read_text(encoding='utf-8'), '__AIRLINK_CODE_IN_RAM__ int luat_airlink_cmd_exec_ip_pkg('),
    ])
    source = build / 'harness.c'
    source.write_text(PRELUDE + extracted + HARNESS, encoding='utf-8')
    production = [net / 'src/luat_netdrv_capture.c', net / 'src/luat_netdrv_pkg.c',
                  pc / 'port/network/luat_netdrv_capture_pc.c', pc / 'port/network/luat_pc_pcap_writer.c']
    executable = build / 'pc_capture_harness.exe'
    env = os.environ.copy()
    env['PATH'] = str(Path(GCC).parent) + os.pathsep + env.get('PATH', '')
    command = [str(GCC), '-std=c11', '-O0', '-g', '-Wall', '-Wextra', '-Werror', '-Wno-unused-parameter',
               '-I' + str(build / 'include'), '-I' + str(pc / 'port/network'),
               *map(str, production), str(source), '-o', str(executable)]
    completed = subprocess.run(command, text=True, encoding='utf-8', errors='replace', capture_output=True, env=env)
    (build / 'compile.log').write_text(completed.stdout + completed.stderr, encoding='utf-8')
    if completed.returncode:
        raise RuntimeError(completed.stderr)
    run = output / 'results' / datetime.now().strftime('%Y%m%d_%H%M%S_%f')
    run.mkdir(parents=True)
    summary = []
    for name in ['off', 'normal', 'queuefull', 'reschedule_full', 'message_fail', 'contention', 'allocation_fail',
                 'closed', 'unselected', 'atexit', 'writer']:
        directory = run / name
        directory.mkdir()
        done = subprocess.run([str(executable), name, str(directory)], text=True, encoding='utf-8', errors='replace', capture_output=True, env=env, timeout=15)
        (directory / 'run.log').write_text(done.stdout + done.stderr, encoding='utf-8')
        if done.returncode:
            raise RuntimeError(f'{name} exit {done.returncode}: {done.stdout}\n{done.stderr}')
        paths = sorted(directory.glob('*.pcap'))
        records = [record for path in paths for record in parse_pcap(path)]
        expected = parse_expected(directory / 'expected.bin')
        assert records == expected, (name, len(records), len(expected))
        if name == 'writer': assert len(paths) == 2 and [p.stat().st_size for p in paths] == [1540, 168]
        item = dict(scenario=name, packets=len(records), files=len(paths), output=done.stdout.strip())
        summary.append(item)
        print(json.dumps(item), flush=True)
    provenance = {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in production + [whale_path, exec_path]}
    report = dict(repo=str(repo), gcc=str(GCC), scenarios=summary, sources=provenance,
                  limitation='Software harness; HAL, destination forwarding, mutex and Lua message dispatch are stubs; no physical AirLink validation.')
    (run / 'summary.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
    (output / 'latest-result.txt').write_text(str(run), encoding='utf-8')
    print('PASS all scenarios; report=' + str(run / 'summary.json'))


if __name__ == '__main__':
    main()
