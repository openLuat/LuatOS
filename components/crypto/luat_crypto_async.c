#include "luat_base.h"

#ifdef LUAT_USE_CRYPTO_ASYNC
#include "luat_crypto.h"
#include "luat_mem.h"
#include "luat_msgbus.h"
#include "luat_rtos.h"
#include "mbedtls/platform_util.h"

typedef struct {
    uint64_t wait_id;
    size_t len[3];
    size_t output_len;
    uint32_t iterations; /* zero selects modular exponentiation */
    int status;
    uint8_t data[]; /* copied inputs followed by output */
} crypto_request_t;

static luat_rtos_queue_t worker_queue;
/* Only the Lua thread owns this flag, including the completion handler. */
static int worker_busy;

static uint8_t *output_buffer(crypto_request_t *req) {
    return req->data + req->len[0] + req->len[1] + req->len[2];
}

static void release_request(crypto_request_t *req) {
    mbedtls_platform_zeroize(req->data, req->len[0] + req->len[1] + req->len[2] + req->output_len);
    luat_heap_free(req);
}

static int push_output(lua_State *L) {
    crypto_request_t *req = (crypto_request_t *)lua_touserdata(L, 1);
    lua_pushlstring(L, (const char *)output_buffer(req), req->output_len);
    return 1;
}

static int complete_request(lua_State *L, void *unused) {
    rtos_msg_t *msg = (rtos_msg_t *)lua_touserdata(L, -1);
    crypto_request_t *req = (crypto_request_t *)msg->ptr;
    uint64_t id = req->wait_id;
    const char *error = NULL;
    (void)unused;
    if (req->status != 0) {
        error = "computation_failed";
    } else {
        lua_pushcfunction(L, push_output);
        lua_pushlightuserdata(L, req);
        if (lua_pcall(L, 1, 1, 0) != LUA_OK) {
            lua_pop(L, 1);
            error = "out_of_memory";
        }
    }
    release_request(req);
    worker_busy = 0;
    if (error) {
        lua_pushboolean(L, 0);
        lua_pushstring(L, error);
    }
    luat_cbcwait(L, id, error ? 2 : 1);
    return 0;
}

static void crypto_worker(void *unused) {
    (void)unused;
    for (;;) {
        crypto_request_t *req;
        rtos_msg_t msg = {0};
        if (luat_rtos_queue_recv(worker_queue, &req, sizeof(req), LUAT_WAIT_FOREVER) != 0)
            continue;
        uint8_t *second = req->data + req->len[0];
        if (req->iterations) {
            req->status = luat_crypto_pbkdf2_sha512(req->data, req->len[0], second, req->len[1],
                                                   req->iterations, output_buffer(req), req->output_len);
        } else {
            req->status = luat_crypto_modexp(req->data, req->len[0], second, req->len[1],
                                            second + req->len[1], req->len[2], output_buffer(req));
        }
        msg.handler = complete_request;
        msg.ptr = req;
        while (luat_msgbus_put(&msg, 0) != 0)
            luat_rtos_task_sleep(1);
    }
}

static int start_worker(void) {
    luat_rtos_task_handle task = NULL;
    if (worker_queue) return 0;
    if (luat_rtos_queue_create(&worker_queue, 1, sizeof(crypto_request_t *)) != 0) {
        worker_queue = NULL;
        return -1;
    }
    if (luat_rtos_task_create(&task, 8192, 50, "crypto_async", crypto_worker, NULL, 0) != 0) {
        luat_rtos_queue_delete(worker_queue);
        worker_queue = NULL;
        return -1;
    }
    return 0;
}

static int immediate_error(lua_State *L, const char *reason) {
    lua_pushboolean(L, 0);
    lua_pushstring(L, reason);
    luat_pushcwait_error(L, 2);
    return 1;
}

static int submit(lua_State *L, int derive) {
    const uint8_t *inputs[3];
    size_t lengths[3] = {0};
    size_t output_len;
    uint32_t iterations = 0;
    int count = derive ? 2 : 3;
    lua_getglobal(L, "sys_cw");
    if (!lua_isfunction(L, -1)) return luaL_error(L, "sys required");
    lua_pop(L, 1);
    if (worker_busy) return immediate_error(L, "busy");
    for (int i = 0; i < count; i++) {
        if (lua_type(L, i + 1) != LUA_TSTRING) return immediate_error(L, "invalid_argument");
        inputs[i] = (const uint8_t *)lua_tolstring(L, i + 1, &lengths[i]);
    }
    if (derive) {
        lua_Integer rounds = lua_tointeger(L, 3);
        lua_Integer bytes = lua_tointeger(L, 4);
        if (!lua_isinteger(L, 3) || !lua_isinteger(L, 4) || rounds <= 0 ||
            (uint64_t)rounds > UINT32_MAX || bytes <= 0 || bytes > 4096 ||
            lengths[0] > 4096 || lengths[1] > 4096)
            return immediate_error(L, "invalid_argument");
        iterations = (uint32_t)rounds;
        output_len = (size_t)bytes;
    } else {
        if (!lengths[0] || lengths[0] > 1024 || !lengths[1] || lengths[1] > 512 ||
            !lengths[2] || lengths[2] > 512 || !(inputs[2][lengths[2] - 1] & 1))
            return immediate_error(L, "invalid_argument");
        output_len = lengths[2];
    }
    if (start_worker() != 0) return immediate_error(L, "worker_unavailable");
    uint64_t id = luat_pushcwait(L);
    if (!id) return luaL_error(L, "cannot create crypto wait object");
    crypto_request_t *req = luat_heap_malloc(sizeof(*req) + lengths[0] + lengths[1] + lengths[2] + output_len);
    if (!req) return immediate_error(L, "out_of_memory");
    req->wait_id = id;
    req->iterations = iterations;
    req->output_len = output_len;
    memcpy(req->len, lengths, sizeof(lengths));
    uint8_t *dst = req->data;
    for (int i = 0; i < count; i++) {
        memcpy(dst, inputs[i], lengths[i]);
        dst += lengths[i];
    }
    worker_busy = 1;
    if (luat_rtos_queue_send(worker_queue, &req, sizeof(req), 0) != 0) {
        worker_busy = 0;
        release_request(req);
        return immediate_error(L, "worker_unavailable");
    }
    return 1;
}

/**
异步计算无符号大端整数的模幂，结果左补零至模数输入长度。奇数模数和指数各最多 512 字节。
@api crypto.modexp(base, exponent, modulus)
@string base 大端底数，1 至 1024 字节
@string exponent 大端指数，零编码为一个零字节
@string modulus 大端正奇数模数
@return cwait 立即调用 .wait() 或 .cb(fn)，成功得到原始字节串，失败得到 false, reason。后台已有计算时 reason 为 busy。
@usage
local result, err = crypto.modexp(base, exponent, modulus).wait()
*/
int luat_crypto_modexp_async(lua_State *L) { return submit(L, 0); }

/**
在后台分批完成 PBKDF2-HMAC-SHA512，与 modexp 共用一个后台线程。
@api crypto.pbkdf2_hmac_sha512(password, salt, iterations, out_len)
@string password 原始口令材料，最多 4096 字节
@string salt 原始盐，最多 4096 字节
@int iterations 正整数轮数，须可表示为 uint32
@int out_len 输出字节数，1 至 4096
@return cwait 立即调用 .wait() 或 .cb(fn)，成功得到原始字节串，失败得到 false, reason。后台已有计算时 reason 为 busy。
@usage
local key, err = crypto.pbkdf2_hmac_sha512(password, salt, 100000, 64).wait()
*/
int luat_crypto_pbkdf2_async(lua_State *L) { return submit(L, 1); }
#endif
