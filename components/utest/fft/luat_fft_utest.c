#include "lua.h"
#include "fft_core.h"
#include "fft_core_q15.h"

#include <math.h>
#include <stdint.h>
#include <string.h>

static int case_ifft_without_twiddles(void)
{
    float real[4] = {1.0f, 2.0f, 3.0f, 4.0f};
    float imag[4] = {0.0f};
    const float expected_real[4] = {2.5f, -0.5f, -0.5f, -0.5f};
    const float expected_imag[4] = {0.0f, -0.5f, 0.0f, 0.5f};

    luat_ifft_run_inplace(real, imag, 4, NULL, NULL);
    for (int i = 0; i < 4; ++i) {
        if (fabsf(real[i] - expected_real[i]) > 1e-5f ||
            fabsf(imag[i] - expected_imag[i]) > 1e-5f) {
            return 1;
        }
    }
    return 0;
}

static int case_q15_conditional_scale_exp(void)
{
    int16_t real[8] = {0};
    int16_t imag[8] = {0};
    int16_t wc[4];
    int16_t ws[4];
    int scale_exp = -1;

    luat_fft_generate_twiddles_q15(wc, ws, 8);
    if (luat_fft_inplace_q15(real, imag, 8, 0, wc, ws, 1, &scale_exp) != 0) {
        return 1;
    }
    return scale_exp == 0 ? 0 : 1;
}

int luat_fft_utest(lua_State *L, const char *case_name)
{
    (void)L;
    if (case_name && strcmp(case_name, "ifft_without_twiddles") == 0) {
        return case_ifft_without_twiddles();
    }
    if (case_name && strcmp(case_name, "q15_conditional_scale_exp") == 0) {
        return case_q15_conditional_scale_exp();
    }
    if (!case_name || strcmp(case_name, "all") == 0) {
        return case_ifft_without_twiddles() || case_q15_conditional_scale_exp();
    }
    return -1;
}
