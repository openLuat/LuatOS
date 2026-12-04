#ifndef LUAT_NETDRV_NAPT_H
#define LUAT_NETDRV_NAPT_H

#include "lwip/pbuf.h"
#include "lwip/def.h"
#include "lwip/ip.h"
#include "lwip/etharp.h"
#include "lwip/inet_chksum.h"
#include "luat_netdrv.h"
#include "luat_netdrv_pkg.h"
#include <string.h>
// NAPT公共类型别名
#ifndef NAPT_TYPE_ALIASES
#define NAPT_TYPE_ALIASES
#define u32 uint32_t
#define u16 uint16_t
#define u8  uint8_t
#endif

#define NAPT_ETH_HDR_LEN sizeof(struct ethhdr)

// NAPT公共增量校验和更新函数
static inline uint16_t napt_chksum_replace_u16(uint16_t sum_net, uint16_t old_net, uint16_t new_net)
{
    uint32_t acc = (~lwip_ntohs(sum_net) & 0xFFFFU) + (~lwip_ntohs(old_net) & 0xFFFFU) + lwip_ntohs(new_net);
    acc = (acc >> 16) + (acc & 0xFFFFU);
    acc += (acc >> 16);
    return lwip_htons((uint16_t)(~acc));
}

static inline uint16_t napt_chksum_replace_u32(uint16_t sum_net, uint32_t old_net, uint32_t new_net)
{
    const uint16_t *old16 = (const uint16_t *)&old_net;
    const uint16_t *new16 = (const uint16_t *)&new_net;
    sum_net = napt_chksum_replace_u16(sum_net, old16[0], new16[0]);
    sum_net = napt_chksum_replace_u16(sum_net, old16[1], new16[1]);
    return sum_net;
}

// NAPT全量重算L4 checksum(仅原始checksum为0时使用)
// 只用inet_chksum(裸buffer)实现, 不依赖pbuf: 部分平台固件链接的lwIP没有pbuf_alloc_reference
// 算法与lwIP inet_chksum_pseudo完全一致(单段连续buffer, 无需处理奇偶字节交换)
// 注意: 调用前l4_hdr的chksum字段必须为0(调用点已满足)
static inline uint16_t napt_inet_chksum_pseudo(struct ip_hdr *ip_hdr, uint8_t proto, void *l4_hdr, uint16_t l4_len)
{
    uint32_t addr = ip_hdr->src.addr;
    uint32_t acc = (addr & 0xFFFFUL) + ((addr >> 16) & 0xFFFFUL);
    addr = ip_hdr->dest.addr;
    acc += (addr & 0xFFFFUL) + ((addr >> 16) & 0xFFFFUL);
    acc = FOLD_U32T(acc);
    acc = FOLD_U32T(acc);
    // inet_chksum返回的是反码和, 取反还原为累加和后并入
    acc += (uint16_t)~inet_chksum(l4_hdr, l4_len);
    acc += (uint32_t)lwip_htons((uint16_t)proto);
    acc += (uint32_t)lwip_htons(l4_len);
    acc = FOLD_U32T(acc);
    acc = FOLD_U32T(acc);
    uint16_t sum = (uint16_t)~(acc & 0xFFFFUL);
    // chksum计算结果为0时必须按0xFFFF发送, 0表示"无checksum"
    if (sum == 0) {
        sum = 0xFFFF;
    }
    return sum;
}

// 返回值定义（对齐LWIP期望：0=交给LWIP继续，非0=已消费）
#define NAPT_RET_SKIP         0    // 跳过处理，让LWIP继续（0）
#define NAPT_RET_OK           1    // 已处理并转发（1）
#define NAPT_RET_NO_MAPPING  -1    // 未找到映射关系
#define NAPT_RET_NO_MEMORY   -2    // 内存不足
#define NAPT_RET_LOCK_FAIL   -3    // 加锁失败
#define NAPT_RET_INVALID_CTX -4    // NAPT上下文无效

// 哈希表大小（用于加速查找）
// 根据压力测试结果优化：适应高并发场景，负载因子0.5-0.6
#ifndef NAPT_HASH_TABLE_SIZE
#if defined(TYPE_EC718HM)
#define NAPT_HASH_TABLE_SIZE 16384  // 8K映射，单ctx双表约64KB，TCP+UDP约128KB
#elif defined(TYPE_EC718PM)
#define NAPT_HASH_TABLE_SIZE 8192   // 4K映射，单ctx双表约32KB，TCP+UDP约64KB
#else
#define NAPT_HASH_TABLE_SIZE 16384  // 默认提高到16K，满足“增加约128KB内存”目标
#endif
#endif
#define NAPT_HASH_INVALID_INDEX 0xFFFF
#define NAPT_HASH_MAX_PROBE 256     // 提高到256，缓解线性探测冲突深度

// #define IP_NAPT_TIMEOUT_MS_TCP (30*60*1000)
#define IP_NAPT_TIMEOUT_MS_TCP_DISCON (20*1000)
#ifndef NAPT_TCP_MAP_ITEM_MAX
#if defined(TYPE_EC718HM)
#define NAPT_TCP_MAP_ITEM_MAX (8*1024)
#elif defined(TYPE_EC718PM)
#define NAPT_TCP_MAP_ITEM_MAX (4*1024)
#else
#define NAPT_TCP_MAP_ITEM_MAX (2*1024)
#endif
#endif

typedef struct luat_netdrv_napt_icmp
{
    uint8_t  is_vaild;
    uint8_t adapter_id;
    uint16_t inet_id;
    uint16_t wnet_id;
    uint32_t inet_ip;
    uint32_t wnet_ip;
    uint8_t  inet_mac[6];
    uint64_t tm_ms; // 最后通信时间
}luat_netdrv_napt_icmp_t;

typedef struct luat_netdrv_napt_tcpudp
{
    uint8_t  is_vaild;
    uint8_t adapter_id;
    uint32_t inet_ip;
    uint16_t inet_port;
    uint32_t wnet_ip;
    uint16_t wnet_port;
    uint16_t wnet_local_port;
    uint8_t  inet_mac[6];
    uint64_t tm_ms; // 最后通信时间

    // TCP状态记录
    unsigned int fin1 : 1;
    unsigned int fin2 : 1;
    unsigned int finack1 : 1;
    unsigned int finack2 : 1;
    unsigned int synack : 1;
    unsigned int rst : 1;
}luat_netdrv_napt_tcpudp_t;

typedef struct napt_ctx
{
    luat_netdrv_t* net;
    luat_netdrv_t* drv_gw;
    uint8_t* buff;
    size_t len;
    struct eth_hdr* eth;
    struct ip_hdr* iphdr;
    int is_wnet;
}napt_ctx_t;

struct luat_netdrv_napt_llist;
typedef struct luat_netdrv_napt_llist
{
    struct luat_netdrv_napt_llist* next;
    luat_netdrv_napt_tcpudp_t item;
}luat_netdrv_napt_llist_t;

// 哈希表项，用于加速查找（纯线性探测，无链表）
typedef struct {
    uint16_t item_index;  // 映射项在items数组中的索引，NAPT_HASH_INVALID_INDEX表示空槽
} napt_hash_entry_t;

typedef struct luat_netdrv_napt_ctx{
    uint32_t ip_tp;
    size_t clean_tm;
    size_t item_max;
    size_t item_last;
    luat_netdrv_napt_tcpudp_t items[NAPT_TCP_MAP_ITEM_MAX];
    luat_rtos_mutex_t lock;
    uint32_t *port_used;
    // 哈希表用于加速查找（WAN->LAN方向）
    napt_hash_entry_t *hash_table_wan2lan;  // 按(wnet_ip, wnet_port, wnet_local_port)索引
    // 哈希表用于加速查找（LAN->WAN方向）
    napt_hash_entry_t *hash_table_lan2wan;  // 按(inet_ip, inet_port, wnet_ip, wnet_port)索引
}luat_netdrv_napt_ctx_t;

// NAPT公共输出路由函数: WAN→LAN 方向
static inline int napt_output_to_lan(napt_ctx_t* ctx,
                                     luat_netdrv_napt_tcpudp_t* mapping,
                                     struct ip_hdr* ip_hdr,
                                     uint8_t* buff)
{
    luat_netdrv_t* dst = luat_netdrv_get(mapping->adapter_id);
    if (dst == NULL || !dst->netif || !dst->dataout) {
        return 1;
    }
    if (ctx->eth) {
        memcpy(ctx->eth->src.addr, dst->netif->hwaddr, 6);
        memcpy(ctx->eth->dest.addr, mapping->inet_mac, 6);
    }
    if (ctx->eth && dst->netif->flags & NETIF_FLAG_ETHARP) {
        luat_netdrv_pkg_output(dst->id, LUAT_NETDRV_CH_HW, (uint8_t*)ctx->eth, ctx->len);
    }
    else if (!ctx->eth && dst->netif->flags & NETIF_FLAG_ETHARP) {
        memcpy(buff, mapping->inet_mac, 6);
        memcpy(buff + 6, dst->netif->hwaddr, 6);
        memcpy(buff + 12, "\x08\x00", 2);
        memcpy(buff + 14, ip_hdr, ctx->len);
        luat_netdrv_pkg_output(dst->id, LUAT_NETDRV_CH_HW, buff, ctx->len + 14);
    }
    else {
        /* ctx->len includes the received Ethernet header, ip_hdr does not. */
        luat_netdrv_pkg_output(dst->id, LUAT_NETDRV_CH_HW, (uint8_t*)ip_hdr,
                              ctx->len - (ctx->eth ? sizeof(struct eth_hdr) : 0));
    }
    return 1;
}

// 网关MAC兜底补齐（本次修复新增）
// 背景：WiFi STA 在 airlink 架构下（如 Air8000A），网关的 ARP REPLY 可能不经过
//       luat_netdrv_napt_pkg_input()，导致 gw_mac 一直是全 0，LAN→WAN 转发拼出的
//       以太网帧目标 MAC 全 0，包被静默丢弃（表现为“到本机的服务全通、穿过去全断”）。
//       这里在真正转发前，从 lwIP 的 ARP 表兜底查一次；表里没有就补发一次 ARP 请求，
//       等下一个包再查，最多丢几个首包。
static inline void napt_ensure_gw_mac(luat_netdrv_t* gw)
{
    static const uint8_t zero_mac[6] = {0, 0, 0, 0, 0, 0};
    if (gw == NULL || gw->netif == NULL) {
        return;
    }
    if (memcmp(gw->gw_mac, zero_mac, 6) != 0) {
        return;
    }
    struct eth_addr *eth_ret = NULL;
    const ip4_addr_t *ip_ret = NULL;
    if (etharp_find_addr(gw->netif, netif_ip4_gw(gw->netif), &eth_ret, &ip_ret) >= 0 && eth_ret != NULL) {
        memcpy(gw->gw_mac, eth_ret->addr, 6);
    }
    else {
        etharp_request(gw->netif, netif_ip4_gw(gw->netif));
    }
}

// NAPT公共输出路由函数: LAN→WAN 方向
static inline int napt_output_to_wan(napt_ctx_t* ctx,
                                     luat_netdrv_t* gw,
                                     struct ip_hdr* ip_hdr,
                                     uint8_t* buff)
{
    if (!gw || !gw->dataout || !gw->netif) {
        return 1;
    }
    if (gw->netif->flags & NETIF_FLAG_ETHARP) {
        napt_ensure_gw_mac(gw);   // 兜底：gw_mac 为空时从 lwIP ARP 表补齐
        if (ctx->eth) {
            memcpy(ctx->eth->dest.addr, gw->gw_mac, 6);
            memcpy(ctx->eth->src.addr, gw->netif->hwaddr, 6);
            luat_netdrv_pkg_output(gw->id, LUAT_NETDRV_CH_HW, (uint8_t*)ctx->eth, ctx->len);
        }
        else {
            memcpy(buff, gw->gw_mac, 6);
            memcpy(buff + 6, gw->netif->hwaddr, 6);
            memcpy(buff + 12, "\x08\x00", 2);
            memcpy(buff + 14, ip_hdr, ctx->len);
            luat_netdrv_pkg_output(gw->id, LUAT_NETDRV_CH_HW, buff, ctx->len + 14);
        }
    }
    else {
        if (ctx->eth) {
            luat_netdrv_pkg_output(gw->id, LUAT_NETDRV_CH_HW, (uint8_t*)ip_hdr, ctx->len - 14);
        }
        else {
            luat_netdrv_pkg_output(gw->id, LUAT_NETDRV_CH_HW, (uint8_t*)ip_hdr, ctx->len);
        }
    }
    return 1;
}

int luat_napt_icmp_handle(napt_ctx_t* ctx);
int luat_napt_tcp_handle(napt_ctx_t* ctx);
int luat_napt_udp_handle(napt_ctx_t* ctx);

void luat_netdrv_napt_tcp_cleanup(void);
void luat_netdrv_napt_udp_cleanup(void);
void luat_netdrv_napt_icmp_cleanup(void);

int luat_netdrv_napt_pkg_input(int id, uint8_t* buff, size_t len);
/* Synchronous task-context setter; never call from the TCP/IP core/dataout. */
int luat_netdrv_napt_set_sync(int adapter_id);

int luat_netdrv_napt_pkg_input_pbuf(int id, struct pbuf* p);

// 维护影响关系
int luat_netdrv_napt_tcp_wan2lan(napt_ctx_t* ctx, luat_netdrv_napt_tcpudp_t* mapping, luat_netdrv_napt_ctx_t *napt_ctx);
int luat_netdrv_napt_tcp_lan2wan(napt_ctx_t* ctx, luat_netdrv_napt_tcpudp_t* mapping, luat_netdrv_napt_ctx_t *napt_ctx);

// 初始化NAPT上下文（如有需要）
int luat_netdrv_napt_init_contexts(void);

void luat_netdrv_napt_enable(int adapter_id);
void luat_netdrv_napt_disable(void);

extern luat_netdrv_napt_ctx_t *g_napt_tcp_ctx;
extern luat_netdrv_napt_ctx_t *g_napt_udp_ctx;

#endif

void luat_netdrv_napt_set_gw(int adapter_id);
/* Air8000: get current NAPT gateway adapter_id, < 0 when disabled */
int  luat_netdrv_napt_get_gw_adapter(void);
