#include "luat_base.h"

#ifdef LUAT_USE_MOBILE_APDU_ASYNC
#include "luat_mobile.h"
#include "luat_msgbus.h"
#include "luat_timer_engine.h"

#include <stdbool.h>
#include <string.h>

typedef struct {
    luat_mobile_apdu_op_t op;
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
static const int channel_error = -5;

static int complete_apdu(lua_State *L, void *arg)
{
    pc_apdu_request_t request = *(pc_apdu_request_t *)arg;
    pending.done = NULL;
    if (request.timer) luat_timer_engine_delete(request.timer);

    const char *reply = request.reply;
    uint16_t response_len = 0;
    uint8_t channel = request.channel;
    int status = 0;
    const bool active_channel = channel == 1 && channel_open;

    switch (request.op) {
    case LUAT_MOBILE_APDU_CSIM:
        break;
    case LUAT_MOBILE_APDU_CCHO:
        if (channel_open) {
            status = channel_error;
        } else {
            channel_open = true;
            channel = 1;
        }
        break;
    case LUAT_MOBILE_APDU_CGLA:
        if (active_channel) {
            reply = "617d";
        } else {
            status = channel_error;
        }
        break;
    case LUAT_MOBILE_APDU_CCHC:
        if (active_channel) {
            channel_open = false;
        } else {
            status = channel_error;
        }
        break;
    default:
        status = LUAT_MOBILE_APDU_ERR_INVALID;
        break;
    }

    if (reply) {
        size_t len = strlen(reply);
        if (!request.response || len >= request.response_capacity) {
            status = LUAT_MOBILE_APDU_ERR_RESPONSE;
        } else {
            memcpy(request.response, reply, len);
            response_len = (uint16_t)len;
        }
    }
    request.done(L, request.context, status, channel, response_len);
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
            }
        }
    }

    pending = (pc_apdu_request_t) {
        .op = op,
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
    return LUAT_MOBILE_APDU_ERR_WORKER;
}
#endif
