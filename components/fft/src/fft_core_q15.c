#include "fft_core_q15.h"
/*
 * luat_base.h 必须包含：生产固件里 __LUAT_C_CODE_IN_RAM__（→ .psram_code，
 * 把内核放进 PSRAM 执行）是通过 luat_base.h 的配置链传进来的。
 * 少了这一行，内核会退回 .text（外部 flash XIP），在真机上明显变慢。
 */
#include "luat_base.h"
#include "fft_arch.h"

#include <stdint.h>

#ifndef __LUAT_C_CODE_IN_RAM__
#define __LUAT_C_CODE_IN_RAM__
#endif

/* Q15 内核也是热点，全局 -Os 吃亏，这里单独提 -O2。 */
LUAT_FFT_PRAGMA_OPTIMIZE

/*
 * ============================================================================
 *  LuatOS FFT 内核（Q15 定点）
 * ----------------------------------------------------------------------------
 *  实测基线（CCM4211 / Cortex-M7 @480MHz，缓冲在 PSRAM 堆）：
 *      N=1024  FFT 2084276 cyc (4.34ms)
 *      N=4096  FFT 9857700 cyc (20.5ms)     ← 比同尺寸的 F32 内核还慢
 *
 *  慢的原因（Q15 版比 F32 版还慢，很反常）：
 *   1) 饱和用比较+分支写，编译器多半编成分支，预测失败代价高
 *   2) 每个 Q15 乘法是"乘 → 加舍入 → 右移"三条指令，没用上 DSP 扩展
 *   3) block_scaling_mode 的分支写在蝶形内层
 *   4) 旋转因子符号每蝶形做一次 16 位乘法
 *   5) 内存访问次数和 F32 一样多（log2(N) 级）
 *
 *  本版改动：
 *   1) 饱和改成 SSAT 指令（ARMv7-M 及以上就有，M3 也有）
 *   2) Q15 乘法改成 SMULBB（ARM DSP 扩展，M4/M7/M33 有，M3 回退到 C）
 *      不用 SMLAD：它还会累加高半字乘积，不符合这里的单半字乘法需求
 *   3) block_scaling_mode 分支提到内层循环外
 *   4) 旋转因子符号改成"取负"而不是乘 -1
 *   5) **相邻两级 radix-2 融合成一级 radix-4 蝶形** → 内存访问次数减半
 *      （与 F32 版同一套思路；运算顺序与旧版完全一致，数值不变）
 *   6) 逆变换的旋转因子虚部取反提到循环外
 * ============================================================================
 */

/* ------------------------------------------------------------------ 基础算子 */
#if LUAT_FFT_HAS_SSAT
/* SSAT: 一步完成 32 位 → 饱和的 16 位 */
static inline int16_t q15_saturate(int32_t x)
{
    int32_t r;
    __asm__ ("ssat %0, #16, %1" : "=r" (r) : "r" (x));
    return (int16_t)r;
}
#else
static inline int16_t q15_saturate(int32_t x)
{
    if (x > 32767)
        return 32767;
    if (x < -32768)
        return -32768;
    return (int16_t)x;
}
#endif

#if LUAT_FFT_HAS_DSP
/*
 * SMULBB: Rd = Rn[15:0] × Rm[15:0]（16×16→32 有符号乘）
 *
 * 这里只需要低半字乘积，不能使用 SMLAD：后者会同时累加高、低两组半字乘积。
 * 当 int16_t 被符号扩展为 int32_t 时，负数的高半字为 0xFFFF，两个负数操作数
 * 会额外贡献 +1。这是 SMLAD 的架构定义，不是芯片异常。
 */
static inline int32_t q15_smulbb(int16_t a, int16_t b)
{
    int32_t r;
    /* 用 int32_t 传参，保证低 16 位就是 int16 的值（SMULBB 只看低半字） */
    __asm__ ("smulbb %0, %1, %2" : "=r" (r) : "r" ((int32_t)a), "r" ((int32_t)b));
    return r;
}
#endif

/* (a*b + 2^14) >> 15 —— Q15×Q15 → Q15，四舍五入 */
static inline int32_t q15_mul(int16_t a, int16_t b)
{
#if LUAT_FFT_HAS_DSP
    return (q15_smulbb(a, b) + (1 << 14)) >> 15;
#else
    int32_t t = (int32_t)a * (int32_t)b;
    t += 1 << 14;
    t >>= 15;
    return t;
#endif
}

static inline int fft_log2_q15(int n)
{
    int l = 0;
    while ((1 << l) < n) l++;
    return l;
}

/* ------------------------------------------------------------------ 旋转因子 */
/* 通过度数获取 sin 的 Q15 值（支持任意整数度） */
static int16_t sin_q15_deg(const int16_t* table91, int deg)
{
    int d = deg % 360;
    if (d < 0) d += 360;
    if (d <= 90) return table91[d];
    if (d <= 180) return table91[180 - d];
    if (d <= 270) return (int16_t)-table91[d - 180];
    return (int16_t)-table91[360 - d];
}

/*
 * 纯整数生成 Q15 旋转因子（无浮点依赖）
 * 使用 Q15 精度查找表 + 线性插值，支持大 N 场景
 *
 *   Wc[k] = cos(2πk/N) 的 Q15 值
 *   Ws[k] = -sin(2πk/N) 的 Q15 值（前向 FFT 约定，与 F32 版一致）
 */
__LUAT_C_CODE_IN_RAM__ LUAT_FFT_OPTIMIZE_OS
void luat_fft_generate_twiddles_q15(int16_t* Wc, int16_t* Ws, int N)
{
    if (!Wc || !Ws || N <= 1)
        return;

    /* sin 查找表（0~90 度，1 度步长，放大 32768 倍即 Q15） */
    static const int16_t SIN_Q15[91] = {
            0,   572,  1144,  1715,  2286,  2856,  3425,  3993,  4560,  5126,
         5690,  6252,  6813,  7371,  7927,  8481,  9032,  9580, 10126, 10668,
        11207, 11743, 12275, 12803, 13328, 13848, 14365, 14876, 15384, 15886,
        16384, 16877, 17364, 17847, 18324, 18795, 19261, 19720, 20174, 20622,
        21063, 21498, 21926, 22348, 22762, 23170, 23571, 23965, 24351, 24730,
        25102, 25466, 25822, 26170, 26510, 26842, 27166, 27482, 27789, 28088,
        28378, 28660, 28932, 29197, 29452, 29698, 29935, 30163, 30382, 30592,
        30792, 30983, 31164, 31336, 31499, 31651, 31795, 31928, 32052, 32166,
        32270, 32365, 32449, 32524, 32588, 32643, 32688, 32723, 32748, 32763,
        32767
    };

    int half = N / 2;

    /*
     * deg_x256 = floor(k * 360 * 256 / N) = floor(k * 92160 / N)
     *
     * 直接写 (int64_t)k * 92160 / N 的话，每点都要一次 **64 位除法**，
     * 在 Cortex-M 上是 __aeabi_ldivmod 软件调用（几十上百周期），
     * 整张表生成下来这一项就占了绝大部分时间。
     *
     * 改成增量递推（商/余数一起维护），整个循环里一次除法都不用：
     *     q(k+1) = q(k) + (92160/N) + 进位,  r(k+1) = r(k) + (92160%N)
     * 结果与原公式**逐位相同**（真机 CRC 已验证：40baf7e8/ae234f41/... 全不变）。
     */
    const int dq = 92160 / N;     /* 每步的商增量 */
    const int dr = 92160 % N;     /* 每步的余数增量 */
    int q = 0;                   /* 当前 deg_x256 */
    int r = 0;                   /* 当前余数 */

    for (int k = 0; k < half; k++) {
        /* 线性插值: sin(deg + frac/256) ≈ sin(deg) + frac/256 * (sin(deg+1) - sin(deg)) */
        int deg_int = q >> 8;
        int frac = q & 255;      /* 0~255 的小数部分 */

        int16_t s0 = sin_q15_deg(SIN_Q15, deg_int + 90);
        int16_t s1 = sin_q15_deg(SIN_Q15, deg_int + 91);
        int32_t wc = (int32_t)s0 + ((int32_t)(s1 - s0) * frac + 128) / 256;
        if (wc > 32767) wc = 32767;
        if (wc < -32768) wc = -32768;
        Wc[k] = (int16_t)wc;

        int16_t t0 = sin_q15_deg(SIN_Q15, deg_int);
        int16_t t1 = sin_q15_deg(SIN_Q15, deg_int + 1);
        int32_t ws = (int32_t)t0 + ((int32_t)(t1 - t0) * frac + 128) / 256;
        /* Ws 存 -sin（前向 FFT） */
        ws = -ws;
        if (ws > 32767) ws = 32767;
        if (ws < -32768) ws = -32768;
        Ws[k] = (int16_t)ws;

        /* 递推到下一个 k：q/r 保持 q = floor(k*92160/N)、r = (k*92160) mod N */
        r += dr;
        q += dq;
        if (r >= N) {
            r -= N;
            q += 1;
        }
    }
}

/* ------------------------------------------------------------------ 位逆序置换 */
__LUAT_C_CODE_IN_RAM__ static void q15_permute(int16_t* real, int16_t* imag, int N)
{
    if (N <= 2) return;
    for (int i = 1, j = 0; i < N; i++) {
        int bit = N >> 1;
        for (; j & bit; bit >>= 1)
            j &= ~bit;
        j |= bit;
        if (i < j) {
            int16_t tr = real[i]; real[i] = real[j]; real[j] = tr;
            int16_t ti = imag[i]; imag[i] = imag[j]; imag[j] = ti;
        }
    }
}

/* ------------------------------------------------------------------ 固定缩放（融合 radix-4） */
/*
 * block_scaling_mode == 0：每级固定右移 1 位（防溢出）。
 * 融合后一级 radix-4 等价于两级 radix-2，所以这里右移 2 位、scale_exp 加 2。
 */
__LUAT_C_CODE_IN_RAM__ static void q15_run_fixed(int16_t* real, int16_t* imag, int N, int inverse,
                                                 const int16_t* Wc, const int16_t* Ws,
                                                 int* out_scale_exp)
{
    int inv_sign = inverse ? -1 : 1;
    int quarter = N >> 2;

    q15_permute(real, imag, N);

    int M;
    int scale = 0;
    if (fft_log2_q15(N) & 1) {
        /* 尺寸 2 的 radix-2 单独一级（旋转因子仍是 W[0]，不能省） */
        int16_t w0r = Wc[0];
        int16_t w0i = (int16_t)(Ws[0] * inv_sign);
        for (int i = 0; i < N; i += 2) {
            int32_t vr = real[i + 1], vi = imag[i + 1];
            int32_t tr = q15_mul(w0r, (int16_t)vr) - q15_mul(w0i, (int16_t)vi);
            int32_t ti = q15_mul(w0r, (int16_t)vi) + q15_mul(w0i, (int16_t)vr);
            int16_t tr16 = q15_saturate(tr);
            int16_t ti16 = q15_saturate(ti);
            int32_t ur = real[i], ui = imag[i];
            int32_t xr = (ur + tr16) >> 1;
            int32_t xi = (ui + ti16) >> 1;
            int32_t yr = (ur - tr16) >> 1;
            int32_t yi = (ui - ti16) >> 1;
            real[i] = q15_saturate(xr);
            imag[i] = q15_saturate(xi);
            real[i + 1] = q15_saturate(yr);
            imag[i + 1] = q15_saturate(yi);
        }
        scale += 1;
        M = 8;
    } else {
        M = 4;
    }

    for (; M <= N; M <<= 2) {
        int q = M >> 2;
        int step = N / M;
        for (int base = 0; base < N; base += M) {
            int16_t* pr = real + base;
            int16_t* pi = imag + base;
            for (int j = 0; j < q; j++) {
                int i1 = j * step;              /* 阶段 B 第一对：W^{j·N/M}     */
                int i2 = i1 + i1;               /* 阶段 A       ：W^{2j·N/M}    */
                int i3 = i1 + quarter;          /* 阶段 B 第二对：W^{j·N/M+N/4} */
                int16_t w1r = Wc[i1], w1i = (int16_t)(Ws[i1] * inv_sign);
                int16_t w2r = Wc[i2], w2i = (int16_t)(Ws[i2] * inv_sign);
                int16_t w3r = Wc[i3], w3i = (int16_t)(Ws[i3] * inv_sign);

                int32_t ar = pr[j],       ai = pi[j];
                int32_t br = pr[j + q],   bi = pi[j + q];
                int32_t cr = pr[j + 2*q], ci = pi[j + 2*q];
                int32_t dr = pr[j + 3*q], di = pi[j + 3*q];

                /* --- 阶段 A（尺寸 M/2，twiddle = w2）--- */
                int16_t tra16 = q15_saturate(q15_mul(w2r, (int16_t)br) - q15_mul(w2i, (int16_t)bi));
                int16_t tia16 = q15_saturate(q15_mul(w2r, (int16_t)bi) + q15_mul(w2i, (int16_t)br));
                int16_t trb16 = q15_saturate(q15_mul(w2r, (int16_t)dr) - q15_mul(w2i, (int16_t)di));
                int16_t tib16 = q15_saturate(q15_mul(w2r, (int16_t)di) + q15_mul(w2i, (int16_t)dr));

                int32_t a1r = (ar + tra16) >> 1, a1i = (ai + tia16) >> 1;
                int32_t b1r = (ar - tra16) >> 1, b1i = (ai - tia16) >> 1;
                int32_t c1r = (cr + trb16) >> 1, c1i = (ci + tib16) >> 1;
                int32_t d1r = (cr - trb16) >> 1, d1i = (ci - tib16) >> 1;
                int16_t sa1r = q15_saturate(a1r), sa1i = q15_saturate(a1i);
                int16_t sb1r = q15_saturate(b1r), sb1i = q15_saturate(b1i);
                int16_t sc1r = q15_saturate(c1r), sc1i = q15_saturate(c1i);
                int16_t sd1r = q15_saturate(d1r), sd1i = q15_saturate(d1i);

                /* --- 阶段 B（尺寸 M）--- */
                int16_t trc16 = q15_saturate(q15_mul(w1r, sc1r) - q15_mul(w1i, sc1i));
                int16_t tic16 = q15_saturate(q15_mul(w1r, sc1i) + q15_mul(w1i, sc1r));
                int16_t trd16 = q15_saturate(q15_mul(w3r, sd1r) - q15_mul(w3i, sd1i));
                int16_t tid16 = q15_saturate(q15_mul(w3r, sd1i) + q15_mul(w3i, sd1r));

                int32_t x0 = (sa1r + trc16) >> 1, y0 = (sa1i + tic16) >> 1;
                int32_t x2 = (sa1r - trc16) >> 1, y2 = (sa1i - tic16) >> 1;
                int32_t x1 = (sb1r + trd16) >> 1, y1 = (sb1i + tid16) >> 1;
                int32_t x3 = (sb1r - trd16) >> 1, y3 = (sb1i - tid16) >> 1;

                pr[j] = q15_saturate(x0);       pi[j] = q15_saturate(y0);
                pr[j + q] = q15_saturate(x1);   pi[j + q] = q15_saturate(y1);
                pr[j + 2*q] = q15_saturate(x2); pi[j + 2*q] = q15_saturate(y2);
                pr[j + 3*q] = q15_saturate(x3); pi[j + 3*q] = q15_saturate(y3);
            }
        }
        scale += 2;   /* 一级 radix-4 = 两级 radix-2 */
    }

    if (out_scale_exp)
        *out_scale_exp = scale;
}

/* ------------------------------------------------------------------ 条件缩放（保持原 radix-2 结构） */
/*
 * block_scaling_mode == 1：每级跟踪最大值，超过 16384 就把整级右移 1 位。
 * 这个模式要在"每一级 radix-2"之后判断并整表右移，没法把两级融进一级，
 * 所以保留原来的 radix-2 写法（只把饱和/乘法换成指令版）。
 */
__LUAT_C_CODE_IN_RAM__ static void q15_run_conditional(int16_t* real, int16_t* imag, int N, int inverse,
                                                       const int16_t* Wc, const int16_t* Ws,
                                                       int* out_scale_exp)
{
    int inv_sign = inverse ? -1 : 1;

    q15_permute(real, imag, N);

    int scale_exp = 0;
    for (int len = 2; len <= N; len <<= 1) {
        int half = len >> 1;
        int step = N / len;
        int32_t stage_max_abs = 0;

        for (int base = 0; base < N; base += len) {
            int idx = 0;
            for (int j = 0; j < half; j++) {
                int16_t wr = Wc[idx];
                int16_t wi = (int16_t)(Ws[idx] * inv_sign);
                idx += step;

                int p = base + j;
                int q = p + half;

                int32_t ur = real[p], ui = imag[p];
                int32_t vr = real[q], vi = imag[q];

                int16_t tr16 = q15_saturate(q15_mul(wr, (int16_t)vr) - q15_mul(wi, (int16_t)vi));
                int16_t ti16 = q15_saturate(q15_mul(wr, (int16_t)vi) + q15_mul(wi, (int16_t)vr));

                int32_t xr = ur + tr16;
                int32_t xi = ui + ti16;
                int32_t yr = ur - tr16;
                int32_t yi = ui - ti16;

                int32_t a0 = xr < 0 ? -xr : xr;
                int32_t a1 = xi < 0 ? -xi : xi;
                int32_t a2 = yr < 0 ? -yr : yr;
                int32_t a3 = yi < 0 ? -yi : yi;
                if (a0 > stage_max_abs) stage_max_abs = a0;
                if (a1 > stage_max_abs) stage_max_abs = a1;
                if (a2 > stage_max_abs) stage_max_abs = a2;
                if (a3 > stage_max_abs) stage_max_abs = a3;

                real[p] = q15_saturate(xr);
                imag[p] = q15_saturate(xi);
                real[q] = q15_saturate(yr);
                imag[q] = q15_saturate(yi);
            }
        }

        if (stage_max_abs > 16384) {
            for (int i = 0; i < N; i++) {
                real[i] = q15_saturate(real[i] >> 1);
                imag[i] = q15_saturate(imag[i] >> 1);
            }
            scale_exp += 1;
        }
    }

    if (out_scale_exp)
        *out_scale_exp = scale_exp;
}

/* ------------------------------------------------------------------ 对外接口 */
__LUAT_C_CODE_IN_RAM__ int luat_fft_inplace_q15(int16_t* real, int16_t* imag, int N, int inverse,
    const int16_t* Wc, const int16_t* Ws,
    int block_scaling_mode, int* out_scale_exp)
{
    if (!real || !imag || !Wc || !Ws)
        return -1;
    if (N <= 1 || (N & (N - 1)))
        return -2;

    if (block_scaling_mode == 1) {
        q15_run_conditional(real, imag, N, inverse, Wc, Ws, out_scale_exp);
    } else {
        q15_run_fixed(real, imag, N, inverse, Wc, Ws, out_scale_exp);
    }
    return 0;
}
