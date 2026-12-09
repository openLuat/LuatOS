#include "luat_mobile.h"

#ifdef LUAT_USE_MOBILE_APDU
#include <stdbool.h>
#include <string.h>
#include "luat_malloc.h"
#ifndef LUAT_USE_MOBILE_APDU_ASYNC
#include "luat_msgbus.h"
#include "luat_rtos.h"
#endif

typedef struct {
    uint64_t wait_id;
    luat_mobile_apdu_op_t op;
    int status;
    uint16_t input_len;
    uint16_t response_len;
    uint8_t channel;
    char data[]; /* NUL-terminated input followed by the optional response buffer. */
} mobile_apdu_request_t;

#ifndef LUAT_USE_MOBILE_APDU_ASYNC
static luat_rtos_queue_t worker_queue;
#endif
/* Only the Lua task changes this flag, including in the completion handler. */
static int request_busy;
static char completion_token;

static int push_error(lua_State *L, int error) {
    lua_pushnil(L);
    lua_pushinteger(L, error);
    return 2;
}

static int is_hex(char c) {
    return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f');
}

static const char *check_hex(lua_State *L, int index, size_t *len, size_t min, size_t max) {
    if (lua_type(L, index) != LUA_TSTRING) return NULL;
    const char *text = lua_tolstring(L, index, len);
    if (*len < min || *len > max || (*len & 1)) return NULL;
    for (size_t i = 0; i < *len; ++i) {
        if (!is_hex(text[i])) return NULL;
    }
    return text;
}

static int check_channel(lua_State *L, int index) {
    if (!lua_isinteger(L, index)) return 0;
    lua_Integer channel = lua_tointeger(L, index);
    return channel >= 1 && channel <= 19 ? (int)channel : 0;
}

/* The single active SIM interface is numbered 0. */
static bool valid_index(lua_State *L) {
    return lua_isinteger(L, 1) && lua_tointeger(L, 1) == 0;
}

static int has_response(luat_mobile_apdu_op_t op) {
    return op == LUAT_MOBILE_APDU_CSIM || op == LUAT_MOBILE_APDU_CGLA;
}

static char *response_buffer(mobile_apdu_request_t *req) {
    return req->data + req->input_len + 1;
}

static int validate_response(char *response, uint16_t len) {
    if (len < 4 || len >= LUAT_MOBILE_APDU_RSP_BUF_SIZE || (len & 1)) {
        return LUAT_MOBILE_APDU_ERR_RESPONSE;
    }
    for (uint16_t i = 0; i < len; ++i) {
        char c = response[i];
        if (!is_hex(c)) return LUAT_MOBILE_APDU_ERR_RESPONSE;
        if (c >= 'a' && c <= 'f') response[i] = (char)(c - 'a' + 'A');
    }
    return 0;
}

static void validate_result(mobile_apdu_request_t *req) {
    if (req->status != 0) return;
    if (has_response(req->op)) {
        req->status = validate_response(response_buffer(req), req->response_len);
    } else if (req->op == LUAT_MOBILE_APDU_CCHO &&
               (req->channel < 1 || req->channel > 19)) {
        req->status = LUAT_MOBILE_APDU_ERR_RESPONSE;
    }
}

#ifndef LUAT_USE_MOBILE_APDU_ASYNC
static void run_request(mobile_apdu_request_t *req) {
    switch (req->op) {
    case LUAT_MOBILE_APDU_CSIM:
        req->status = luat_mobile_apdu_csim(req->data, req->input_len,
                                           response_buffer(req), &req->response_len);
        break;
    case LUAT_MOBILE_APDU_CCHO:
        req->status = luat_mobile_apdu_ccho(req->data, &req->channel);
        break;
    case LUAT_MOBILE_APDU_CGLA:
        req->status = luat_mobile_apdu_cgla(req->channel, req->data, req->input_len,
                                           response_buffer(req), &req->response_len);
        break;
    case LUAT_MOBILE_APDU_CCHC:
        req->status = luat_mobile_apdu_cchc(req->channel);
        break;
    }
    validate_result(req);
}
#endif

static int push_result(lua_State *L) {
    mobile_apdu_request_t *req = lua_touserdata(L, 1);
    if (has_response(req->op)) {
        lua_pushlstring(L, response_buffer(req), req->response_len);
    } else if (req->op == LUAT_MOBILE_APDU_CCHO) {
        lua_pushinteger(L, req->channel);
    } else {
        lua_pushboolean(L, 1);
    }
    return 1;
}

static int complete_request(lua_State *L, void *arg) {
    mobile_apdu_request_t *req = arg;
    uint64_t wait_id = req->wait_id;
    int error = req->status;

    lua_pushlightuserdata(L, &completion_token);
    if (error == 0) {
        lua_pushcfunction(L, push_result);
        lua_pushlightuserdata(L, req);
        int status = lua_pcall(L, 1, 1, 0);
        if (status != LUA_OK) {
            lua_pop(L, 1);
            error = status == LUA_ERRMEM ? LUAT_MOBILE_APDU_ERR_NO_MEM : LUAT_MOBILE_APDU_ERR_WORKER;
        }
    }

    luat_heap_free(req);
    request_busy = 0;

    /* cwait's Lua argument arrays require a non-nil payload to retain arity. */
    if (error != 0) lua_pushboolean(L, 0);
    lua_pushinteger(L, error);
    luat_cbcwait(L, wait_id, 3);
    return 0;
}

#ifdef LUAT_USE_MOBILE_APDU_ASYNC
static void complete_async_request(lua_State *L, void *context, int status,
                                   uint8_t channel, uint16_t response_len) {
    mobile_apdu_request_t *req = context;
    req->status = status;
    req->channel = channel;
    req->response_len = response_len;
    validate_result(req);
    complete_request(L, req);
}

static int submit_request(mobile_apdu_request_t *req) {
    const char *input = req->input_len ? req->data : NULL;
    char *response = has_response(req->op) ? response_buffer(req) : NULL;
    return luat_mobile_apdu_submit(req->op, req->channel, input, req->input_len,
                                   response, response ? LUAT_MOBILE_APDU_RSP_BUF_SIZE : 0,
                                   complete_async_request, req);
}
#else
static void apdu_worker(void *arg) {
    (void)arg;
    for (;;) {
        mobile_apdu_request_t *req;
        if (luat_rtos_queue_recv(worker_queue, &req, sizeof(req), LUAT_WAIT_FOREVER) != 0) {
            continue;
        }
        run_request(req);
        rtos_msg_t msg = {0};
        msg.handler = complete_request;
        msg.ptr = req;
        while (luat_msgbus_put(&msg, 0) != 0) {
            luat_rtos_task_sleep(1);
        }
    }
}

static int start_worker(void) {
    if (worker_queue) return 0;
    if (luat_rtos_queue_create(&worker_queue, 1, sizeof(mobile_apdu_request_t *)) != 0) {
        worker_queue = NULL;
        return -1;
    }

    luat_rtos_task_handle task;
    if (luat_rtos_task_create(&task, 4096, 50, "mobile_apdu", apdu_worker, NULL, 0) != 0) {
        luat_rtos_queue_delete(worker_queue);
        worker_queue = NULL;
        return -1;
    }
    return 0;
}

static int submit_request(mobile_apdu_request_t *req) {
    if (luat_rtos_queue_send(worker_queue, &req, sizeof(req), 0) != 0) {
        return LUAT_MOBILE_APDU_ERR_WORKER;
    }
    return 0;
}
#endif

static int finish_wait(lua_State *L, int status, lua_KContext ctx) {
    (void)ctx;
    if (status == LUA_ERRMEM) return push_error(L, LUAT_MOBILE_APDU_ERR_NO_MEM);
    if ((status != LUA_OK && status != LUA_YIELD) ||
        lua_touserdata(L, -3) != &completion_token || !lua_isinteger(L, -1)) {
        /* An external resume may wake the task before the transaction completes. */
        return push_error(L, LUAT_MOBILE_APDU_ERR_LUA_STATE);
    }
    int error = (int)lua_tointeger(L, -1);
    if (error != 0) return push_error(L, error);
    lua_pop(L, 1); /* Status. */
    lua_pushnil(L);
    return 2;
}

static int submit(lua_State *L, luat_mobile_apdu_op_t op, uint8_t channel, const char *input, size_t len) {
    if (!lua_isyieldable(L)) return push_error(L, LUAT_MOBILE_APDU_ERR_LUA_STATE);
    if (request_busy) return push_error(L, LUAT_MOBILE_APDU_ERR_BUSY);
    int pub_type = lua_getglobal(L, "sys_pub");
    lua_pop(L, 1);
    if (pub_type != LUA_TFUNCTION) return push_error(L, LUAT_MOBILE_APDU_ERR_LUA_STATE);

    uint64_t wait_id = luat_pushcwait(L);
    if (!wait_id || lua_getfield(L, -1, "wait") != LUA_TFUNCTION) {
        return push_error(L, LUAT_MOBILE_APDU_ERR_LUA_STATE);
    }
#ifndef LUAT_USE_MOBILE_APDU_ASYNC
    if (start_worker() != 0) return push_error(L, LUAT_MOBILE_APDU_ERR_WORKER);
#endif

    size_t response_size = has_response(op) ? LUAT_MOBILE_APDU_RSP_BUF_SIZE : 0;
    mobile_apdu_request_t *req = luat_heap_malloc(sizeof(*req) + len + 1 + response_size);
    if (!req) return push_error(L, LUAT_MOBILE_APDU_ERR_NO_MEM);
    *req = (mobile_apdu_request_t){
        .wait_id = wait_id,
        .op = op,
        .input_len = (uint16_t)len,
        .channel = channel,
    };
    if (len) memcpy(req->data, input, len);
    req->data[len] = '\0';
    if (response_size) memset(response_buffer(req), 0, response_size);

    request_busy = 1;
    int result = submit_request(req);
    if (result != 0) {
        request_busy = 0;
        luat_heap_free(req);
        return push_error(L, result);
    }

    /* Completion owns the request independently of the Lua wait. */
    int status = lua_pcallk(L, 0, 3, 0, 0, finish_wait);
    return finish_wait(L, status, 0);
}

/*
在当前 SIM 的基本通道上发送 APDU。需加载 sys 并在可挂起的任务中调用。
四个 APDU 接口一次只处理一个请求，忙时立即返回 nil, mobile.APDU_ERR_BUSY。
等待由底层 SDK 控制。返回保留卡片状态字，不自动处理 61xx 或 6Cxx。
@api mobile.csim(index, apdu)
@int 必填的 SIM 接口编号，双卡单待固定为 0。通过 mobile.simid 切换当前激活的物理卡槽
@string 8 到 520 个 HEX 字符，长度必须为偶数
@return string 大写响应 HEX（含 SW1SW2），失败返回 nil
@return int 错误码，成功返回 nil
@usage
local resp, err = mobile.csim(0, "00A40004023F00")
*/
int luat_mobile_apdu_lua_csim(lua_State *L) {
    if (!valid_index(L)) return push_error(L, LUAT_MOBILE_APDU_ERR_INVALID);
    size_t len;
    const char *apdu = check_hex(L, 2, &len, 8, LUAT_MOBILE_APDU_MAX_HEX_LEN);
    if (!apdu) return push_error(L, LUAT_MOBILE_APDU_ERR_INVALID);
    return submit(L, LUAT_MOBILE_APDU_CSIM, 0, apdu, len);
}

/*
在当前 SIM 上打开逻辑通道并选择 AID。需加载 sys 并在可挂起的任务中调用。
@api mobile.ccho(index, aid)
@int 必填的 SIM 接口编号，双卡单待固定为 0
@string 2 到 32 个 HEX 字符，长度必须为偶数
@return int 逻辑通道号 1 到 19，失败返回 nil
@return int 错误码，成功返回 nil
*/
int luat_mobile_apdu_lua_ccho(lua_State *L) {
    if (!valid_index(L)) return push_error(L, LUAT_MOBILE_APDU_ERR_INVALID);
    size_t len;
    const char *aid = check_hex(L, 2, &len, 2, LUAT_MOBILE_APDU_MAX_AID_HEX_LEN);
    if (!aid) return push_error(L, LUAT_MOBILE_APDU_ERR_INVALID);
    return submit(L, LUAT_MOBILE_APDU_CCHO, 0, aid, len);
}

/*
在已打开的逻辑通道上发送 APDU。需加载 sys 并在可挂起的任务中调用。
返回保留卡片状态字，不自动处理 61xx 或 6Cxx。
@api mobile.cgla(index, channel, apdu)
@int 必填的 SIM 接口编号，双卡单待固定为 0
@int 逻辑通道号 1 到 19
@string 8 到 520 个 HEX 字符，长度必须为偶数
@return string 大写响应 HEX（含 SW1SW2），失败返回 nil
@return int 错误码，成功返回 nil
*/
int luat_mobile_apdu_lua_cgla(lua_State *L) {
    if (!valid_index(L)) return push_error(L, LUAT_MOBILE_APDU_ERR_INVALID);
    int channel = check_channel(L, 2);
    if (!channel) return push_error(L, LUAT_MOBILE_APDU_ERR_INVALID);
    size_t len;
    const char *apdu = check_hex(L, 3, &len, 8, LUAT_MOBILE_APDU_MAX_HEX_LEN);
    if (!apdu) return push_error(L, LUAT_MOBILE_APDU_ERR_INVALID);
    return submit(L, LUAT_MOBILE_APDU_CGLA, (uint8_t)channel, apdu, len);
}

/*
关闭已打开的逻辑通道。需加载 sys 并在可挂起的任务中调用。
@api mobile.cchc(index, channel)
@int 必填的 SIM 接口编号，双卡单待固定为 0
@int 逻辑通道号 1 到 19
@return boolean 成功返回 true，失败返回 nil
@return int 错误码，成功返回 nil
*/
int luat_mobile_apdu_lua_cchc(lua_State *L) {
    if (!valid_index(L)) return push_error(L, LUAT_MOBILE_APDU_ERR_INVALID);
    int channel = check_channel(L, 2);
    if (!channel) return push_error(L, LUAT_MOBILE_APDU_ERR_INVALID);
    return submit(L, LUAT_MOBILE_APDU_CCHC, (uint8_t)channel, NULL, 0);
}
#endif
