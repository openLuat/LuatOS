#include "luat_base.h"

#ifdef LUAT_USE_MOBILE_APDU_ASYNC
#include "luat_mobile.h"
#include "luat_msgbus.h"
#include "luat_timer_engine.h"

#include <stdbool.h>
#include <string.h>

typedef struct {
    luat_mobile_apdu_op_t op;
    int status;
    uint8_t channel;
    const char *reply;
    char *response;
    uint16_t response_capacity;
    luat_mobile_apdu_done_t done;
    void *context;
    luat_timer_handle_t timer;
} pc_apdu_request_t;

/* Submission, channel state changes and completion run on the Lua thread. */
static pc_apdu_request_t pending;
static bool channel_open;

static int complete_apdu(lua_State *L, void *arg)
{
    pc_apdu_request_t request = *(pc_apdu_request_t *)arg;
    pending.done = NULL;
    if (request.timer) luat_timer_engine_delete(request.timer);

    const char *reply = request.reply;
    luat_mobile_apdu_result_t result = {.status = request.status};
    const bool active_channel = request.channel == 1 && channel_open;

    switch (request.op) {
    case LUAT_MOBILE_APDU_CSIM:
        break;
    case LUAT_MOBILE_APDU_CCHO:
        if (channel_open) {
            result.status = LUAT_MOBILE_APDU_ERR_FAILED;
        } else {
            channel_open = true;
            result.channel = 1;
        }
        break;
    case LUAT_MOBILE_APDU_CGLA:
        if (active_channel) {
            reply = "617d";
        } else {
            result.status = LUAT_MOBILE_APDU_ERR_FAILED;
        }
        break;
    case LUAT_MOBILE_APDU_CCHC:
        if (active_channel) {
            channel_open = false;
        } else {
            result.status = LUAT_MOBILE_APDU_ERR_FAILED;
        }
        break;
    default:
        result.status = LUAT_MOBILE_APDU_ERR_INVALID;
        break;
    }

    if (reply) {
        size_t len = strlen(reply);
        if (!request.response || len >= request.response_capacity) {
            result.status = LUAT_MOBILE_APDU_ERR_FAILED;
        } else {
            memcpy(request.response, reply, len);
            result.response_len = (uint16_t)len;
        }
    }
    request.done(L, request.context, &result);
    return 0;
}

static uint32_t post_completion(pc_apdu_request_t *request)
{
    rtos_msg_t msg = {
        .handler = complete_apdu,
        .ptr = request,
    };
    return luat_msgbus_put(&msg, 0);
}

static void finish_delayed_apdu(void *arg)
{
    pc_apdu_request_t *request = arg;
    if (post_completion(request) != 0) {
        /* The timer engine can retry without blocking other timers. */
        luat_timer_engine_start(request->timer, 1, 0);
    }
}

int luat_mobile_apdu_submit(luat_mobile_apdu_op_t op, uint8_t channel,
                            const char *input, uint16_t input_len,
                            char *response, uint16_t response_capacity,
                            luat_mobile_apdu_done_t done, void *context)
{
    if (!done) return LUAT_MOBILE_APDU_ERR_INVALID;
    if (pending.done) return LUAT_MOBILE_APDU_ERR_BUSY;

    const char *reply = NULL;
    int status = 0;
    bool delayed = false;
    if (op == LUAT_MOBILE_APDU_CSIM) {
        reply = "019000";
        if (input && input_len == 8) {
            if (memcmp(input, "F0000000", 8) == 0) {
                reply = "9000";
                delayed = true;
            } else if (memcmp(input, "F0010000", 8) == 0) {
                reply = "6c7f";
            } else if (memcmp(input, "F0020000", 8) == 0) {
                reply = "900";
            } else if (memcmp(input, "F0030000", 8) == 0) {
                reply = NULL;
                status = LUAT_MOBILE_APDU_ERR_SIM_NOT_READY;
            }
        }
    }

    pending = (pc_apdu_request_t) {
        .op = op,
        .status = status,
        .channel = channel,
        .reply = reply,
        .response = response,
        .response_capacity = response_capacity,
        .done = done,
        .context = context,
    };

    if (delayed) {
        pending.timer = luat_timer_engine_create(finish_delayed_apdu, &pending);
        if (pending.timer) {
            if (luat_timer_engine_start(pending.timer, 150, 0) == 0) return 0;
            luat_timer_engine_delete(pending.timer);
        }
    } else if (post_completion(&pending) == 0) {
        return 0;
    }

    pending.done = NULL;
    return LUAT_MOBILE_APDU_ERR_FAILED;
}
#endif
