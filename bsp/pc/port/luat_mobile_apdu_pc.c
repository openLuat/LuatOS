#include "luat_base.h"

#ifdef LUAT_USE_MOBILE_APDU
#include "luat_mobile.h"
#include "luat_rtos.h"

#include <stdbool.h>
#include <string.h>

/* The simulator has one logical channel. The APDU worker serializes access. */
static bool channel_open;
static const int channel_error = -5;

static int apdu_response(const char *hex, char *response, uint16_t *response_len)
{
    size_t len = strlen(hex);
    memcpy(response, hex, len);
    *response_len = (uint16_t)len;
    return 0;
}

int luat_mobile_apdu_csim(const char *apdu, uint16_t apdu_len, char *response, uint16_t *response_len)
{
    if (apdu_len == 8 && memcmp(apdu, "F0000000", 8) == 0) {
        luat_rtos_task_sleep(150);
        return apdu_response("9000", response, response_len);
    }
    if (apdu_len == 8 && memcmp(apdu, "F0010000", 8) == 0) {
        return apdu_response("6c7f", response, response_len);
    }
    if (apdu_len == 8 && memcmp(apdu, "F0020000", 8) == 0) {
        return apdu_response("900", response, response_len);
    }
    return apdu_response("019000", response, response_len);
}

int luat_mobile_apdu_ccho(const char *aid, uint8_t *session_id)
{
    (void)aid;
    if (channel_open) {
        return channel_error;
    }
    channel_open = true;
    *session_id = 1;
    return 0;
}

int luat_mobile_apdu_cgla(uint8_t session_id, const char *apdu, uint16_t apdu_len,
                         char *response, uint16_t *response_len)
{
    (void)apdu;
    (void)apdu_len;
    if (session_id != 1 || !channel_open) {
        return channel_error;
    }
    return apdu_response("617d", response, response_len);
}

int luat_mobile_apdu_cchc(uint8_t session_id)
{
    if (session_id != 1 || !channel_open) {
        return channel_error;
    }
    channel_open = false;
    return 0;
}
#endif
