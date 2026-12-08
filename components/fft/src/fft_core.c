#include "fft_core.h"
/*
 * luat_base.h 必须包含：生产固件里 __LUAT_C_CODE_IN_RAM__（→ .psram_code，
 * 把内核放进 PSRAM 执行）是通过 luat_base.h 的配置链传进来的。
 * 少了这一行，内核会退回 .text（外部 flash XIP），在真机上明显变慢。
 */
#include "luat_base.h"
#include "fft_arch.h"

#include <math.h>
#include <stdint.h>
#include <string.h>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#ifndef __LUAT_C_CODE_IN_RAM__
#define __LUAT_C_CODE_IN_RAM__
#endif

/* FFT 内层是寄存器压力最大的浮点蝶形，全局 -Os 会明显吃亏，这里单独提 -O2。
   详见 fft_arch.h 里 LUAT_FFT_PRAGMA_OPTIMIZE 的说明。 */
LUAT_FFT_PRAGMA_OPTIMIZE

/*
 * ============================================================================
 *  LuatOS FFT 内核（float32）
 * ----------------------------------------------------------------------------
 *  旧版：朴素 radix-2。位逆序置换 + 逐级随机步长取旋转因子，每蝶形 4 乘 4 加。
 *
 *  实测（CCM4211 / Cortex-M7 @480MHz，DWT 周期计数，缓冲在 PSRAM 堆）：
 *      N=1024  FFT 1533454 cyc (3.19ms)
 *      N=4096  FFT 7271056 cyc (15.1ms)
 *  把同样的数据放到片内 SRAM2 只要 0.66ms / 3.0ms —— 说明内核是**访存受限**，
 *  不是算力受限（PSRAM 段是 write-through，每次写都要打到 PSRAM）。
 *
 *  新版：**相邻两级 radix-2 融合成一级 radix-4 蝶形**
 *      - 内存遍历次数从 log2(N) 级降到约 log2(N)/2 级 → 写流量减半
 *      - 旋转因子表访问变成"每级步长固定"，下标是 j*step / 2*j*step /
 *        j*step+N/4，全在表内且不需要折回
 *      - 位逆序置换和浮点运算顺序保持不变；旋转因子表相同且编译器的
 *        浮点乘加收缩行为一致时，输出与旧版逐位一致
 *      - 有 FMA 的平台（CM7 的 vfma.f32）由编译器自动融合，舍入可能因此不同
 *
 *  旋转因子生成也从"每点 2 次 double cos/sin"改成单精度 + 四分之一周期对称，
 *  旧版 N=4096 要 14314us，新版见 bench 日志。
 *
 *  旋转因子生成策略由 fft_arch.h 的 LUAT_FFT_TWIDDLE_LUT 选择：
 *      718pm/hm 默认走**老实现**（double cos/sin 逐点填表，不引用 cosf/sinf，
 *      固件里因此少一条 newlib 单精度三角链，实测 4,516 字节 flash）；
 *      其它平台默认走 cosf/sinf + 对称性补齐的现场计算。
 *      两者数值约定一致，差异在 float32 精度量级（~1e-7）。
 *
 *  ⚠ 新旧旋转因子表**不是逐位相同**：新版用 cosf/sinf + 对称性补齐，
 *     与旧表最大差 ~1.5e-7（float32 精度量级）。因此 FFT 输出相对旧版有
 *     ~1e-7 量级的差异 —— 这是"更快"换来的，正常使用完全无感；
 *     需要严格逐位复现旧结果时，请继续用旧表（luat_fft_run_inplace 直接吃外部表）。
 *
 *  数值约定保持不变：Wc[k] = cos(2πk/N)，Ws[k] = -sin(2πk/N)（前向约定）。
 * ============================================================================
 */

/* ------------------------------------------------------------------ 工具 */
static inline int fft_log2(int n)
{
    int l = 0;
    while ((1 << l) < n) l++;
    return l;
}

/*
 * 取 W^{idx} 的实部/虚部（**未**乘 inv_sign）：
 *   ang = -2π·idx/N  →  wr = cos(2π·idx/N)，wi = -sin(2π·idx/N)
 *
 * 两种实现由 fft_arch.h 的 LUAT_FFT_TWIDDLE_LUT 决定：
 *   1 = double cos/sin（718pm/hm 默认，不引用 cosf/sinf，省掉 newlib 单精度三角链）
 *   0 = cosf/sinf（默认，表更准也更快）
 */
static inline void fft_twiddle_at(int idx, int N, float* wr, float* wi)
{
    double ang = -2.0 * M_PI * (double)idx / (double)N;
#if LUAT_FFT_TWIDDLE_LUT
    *wr = (float)cos(ang);
    *wi = (float)sin(ang);
#else
    *wr = cosf((float)ang);
    *wi = sinf((float)ang);
#endif
}

/*
 * 旋转因子表：
 *   Wc[k] = cos(2πk/N)
 *   Ws[k] = -sin(2πk/N)      ← 前向 FFT 约定，与旧版完全一致
 */
#if LUAT_FFT_TWIDDLE_LUT
/*
 * 查表实现（老实现，718pm/hm 默认）：
 *   double cos/sin 逐点填满 N/2 项，不引用 cosf/sinf。
 *   代价是每点真算一次三角函数（N/2 次），换来的是固件里少一条单精度三角链。
 */
__LUAT_C_CODE_IN_RAM__ void luat_fft_generate_twiddles(int N, float* Wc, float* Ws)
{
    if (!Wc || !Ws || N < 2) return;

    for (int k = 0; k < N / 2; k++) {
        fft_twiddle_at(k, N, &Wc[k], &Ws[k]);
    }
}
#else
/*
 * 现场计算实现（默认）：
 *   只在 [0, N/4] 上真正调用三角函数，其余用对称性补齐：
 *     cos(π-θ) = -cos θ，sin(π-θ) = sin θ
 *     → Wc[k] = -Wc[N/2-k]，Ws[k] = Ws[N/2-k]
 */
__LUAT_C_CODE_IN_RAM__ void luat_fft_generate_twiddles(int N, float* Wc, float* Ws)
{
    if (!Wc || !Ws || N < 2) return;

    int half = N >> 1;
    int quarter = N >> 2;
    int kmax = (quarter < half) ? quarter : (half - 1);

    for (int k = 0; k <= kmax; k++) {
        double ang = 2.0 * M_PI * (double)k / (double)N;
        Wc[k] = cosf((float)ang);
        Ws[k] = -sinf((float)ang);
    }
    for (int k = kmax + 1; k < half; k++) {
        int kk = half - k;
        Wc[k] = -Wc[kk];
        Ws[k] = Ws[kk];
    }
}
#endif

/* ------------------------------------------------------------------ 置换 */
/* 二进制位逆序置换（与旧版一致，radix-4 融合后不需要改） */
__LUAT_C_CODE_IN_RAM__ static void fft_permute(float* real, float* imag, int N)
{
    if (N <= 2) return;

    for (int i = 1, j = 0; i < N; i++) {
        int bit = N >> 1;
        for (; j & bit; bit >>= 1)
            j &= ~bit;
        j |= bit;
        if (i < j) {
            float tr = real[i]; real[i] = real[j]; real[j] = tr;
            float ti = imag[i]; imag[i] = imag[j]; imag[j] = ti;
        }
    }
}

/* ------------------------------------------------------------------ 蝶形 */
typedef struct {
    float r0, i0, r1, i1, r2, i2, r3, i3;
} fft4_out;

/*
 * radix-4 蝶形 = 相邻两级 radix-2 融合
 *
 * 融合的是尺寸 S 与 2S 的两级 radix-2（S = M/2，融合后的级尺寸为 M）：
 *
 *   阶段 A（尺寸 M/2，twiddle = W^{2j·N/M}）
 *       a1 = a + b·w2 ,  b1 = a - b·w2
 *       c1 = c + d·w2 ,  d1 = c - d·w2
 *   阶段 B（尺寸 M）
 *       X0 = a1 + c1·w1 ,  X2 = a1 - c1·w1           w1 = W^{j·N/M}
 *       X1 = b1 + d1·w3 ,  X3 = b1 - d1·w3           w3 = W^{(j+M/4)·N/M}
 *
 * 运算顺序与旧版两级 radix-2 一致（只是中间结果留在寄存器里）；
 * 编译器采用不同的 FMA 收缩时，舍入可能不同。
 */
static inline fft4_out fft4_butterfly(float ar, float ai,
                                      float br, float bi,
                                      float cr, float ci,
                                      float dr, float di,
                                      float w1r, float w1i,
                                      float w2r, float w2i,
                                      float w3r, float w3i)
{
    /* --- 阶段 A --- */
    float tra = w2r * br - w2i * bi;
    float tia = w2r * bi + w2i * br;
    float trb = w2r * dr - w2i * di;
    float tib = w2r * di + w2i * dr;

    float a1r = ar + tra, a1i = ai + tia;
    float b1r = ar - tra, b1i = ai - tia;
    float c1r = cr + trb, c1i = ci + tib;
    float d1r = cr - trb, d1i = ci - tib;

    /* --- 阶段 B --- */
    float trc = w1r * c1r - w1i * c1i;
    float tic = w1r * c1i + w1i * c1r;
    float trd = w3r * d1r - w3i * d1i;
    float tid = w3r * d1i + w3i * d1r;

    fft4_out o;
    o.r0 = a1r + trc; o.i0 = a1i + tic;
    o.r2 = a1r - trc; o.i2 = a1i - tic;
    o.r1 = b1r + trd; o.i1 = b1i + tid;
    o.r3 = b1r - trd; o.i3 = b1i - tid;
    return o;
}

/* ------------------------------------------------------------------ 正变换 */
/*
 * 级尺寸序列（每级吃掉两级 radix-2）：
 *   log2(N) 偶数：4, 16, 64, ... N
 *   log2(N) 奇数：先单独一级 radix-2（尺寸 2），再 8, 32, 128, ... N
 */
__LUAT_C_CODE_IN_RAM__ static void fft_forward(float* real, float* imag, int N,
                                               const float* Wc, const float* Ws, float inv_sign)
{
    fft_permute(real, imag, N);

    int M;
    if (fft_log2(N) & 1) {
        /* 尺寸 2 的 radix-2：相邻两个元素直接相加/相减，twiddle 恒为 1 */
        for (int i = 0; i < N; i += 2) {
            float ar = real[i], ai = imag[i];
            float br = real[i + 1], bi = imag[i + 1];
            real[i] = ar + br;     imag[i] = ai + bi;
            real[i + 1] = ar - br; imag[i + 1] = ai - bi;
        }
        M = 8;
    } else {
        M = 4;
    }

    int quarter = N >> 2;
    for (; M <= N; M <<= 2) {
        int q = M >> 2;          /* M/4 */
        int step = N / M;        /* 本级 twiddle 步长 */
        for (int base = 0; base < N; base += M) {
            float* pr = real + base;
            float* pi = imag + base;
            for (int j = 0; j < q; j++) {
                int i1 = j * step;             /* 阶段 B 第一对：W^{j·N/M}      */
                int i2 = i1 + i1;              /* 阶段 A       ：W^{2j·N/M}     */
                int i3 = i1 + quarter;         /* 阶段 B 第二对：W^{j·N/M+N/4}  */
                float w1r = Wc[i1], w1i = Ws[i1] * inv_sign;
                float w2r = Wc[i2], w2i = Ws[i2] * inv_sign;
                float w3r = Wc[i3], w3i = Ws[i3] * inv_sign;
                fft4_out o = fft4_butterfly(pr[j], pi[j],
                                            pr[j + q], pi[j + q],
                                            pr[j + 2 * q], pi[j + 2 * q],
                                            pr[j + 3 * q], pi[j + 3 * q],
                                            w1r, w1i, w2r, w2i, w3r, w3i);
                pr[j] = o.r0;         pi[j] = o.i0;
                pr[j + q] = o.r1;       pi[j + q] = o.i1;
                pr[j + 2 * q] = o.r2;   pi[j + 2 * q] = o.i2;
                pr[j + 3 * q] = o.r3;   pi[j + 3 * q] = o.i3;
            }
        }
    }
}

/*
 * 没有旋转因子表时的慢速路径：每个蝶形现算三角函数。
 *
 * 只算 W^{j·N/M}，其余两个由它推出：
 *   W^{2j·N/M} = W^{j·N/M}²
 *   W^{j·N/M+N/4} = W^{j·N/M}·(-j·inv_sign)
 * 比算 3 组三角函数便宜得多，误差也只放大 1~2 ulp。
 */
__LUAT_C_CODE_IN_RAM__ static void fft_forward_notw(float* real, float* imag, int N, float inv_sign)
{
    fft_permute(real, imag, N);

    int M;
    if (fft_log2(N) & 1) {
        for (int i = 0; i < N; i += 2) {
            float ar = real[i], ai = imag[i];
            float br = real[i + 1], bi = imag[i + 1];
            real[i] = ar + br;     imag[i] = ai + bi;
            real[i + 1] = ar - br; imag[i + 1] = ai - bi;
        }
        M = 8;
    } else {
        M = 4;
    }

    for (; M <= N; M <<= 2) {
        int q = M >> 2;
        int step = N / M;
        for (int base = 0; base < N; base += M) {
            float* pr = real + base;
            float* pi = imag + base;
            for (int j = 0; j < q; j++) {
                int i1 = j * step;
                float w1r, w1i;
                fft_twiddle_at(i1, N, &w1r, &w1i);
                w1i *= inv_sign;
                float w2r = w1r * w1r - w1i * w1i;      /* w1² */
                float w2i = w1r * w1i + w1i * w1r;
                float w3r = w1i * inv_sign;            /* w1·(-j·inv_sign) */
                float w3i = -w1r * inv_sign;
                fft4_out o = fft4_butterfly(pr[j], pi[j],
                                            pr[j + q], pi[j + q],
                                            pr[j + 2 * q], pi[j + 2 * q],
                                            pr[j + 3 * q], pi[j + 3 * q],
                                            w1r, w1i, w2r, w2i, w3r, w3i);
                pr[j] = o.r0;         pi[j] = o.i0;
                pr[j + q] = o.r1;       pi[j + q] = o.i1;
                pr[j + 2 * q] = o.r2;   pi[j + 2 * q] = o.i2;
                pr[j + 3 * q] = o.r3;   pi[j + 3 * q] = o.i3;
            }
        }
    }
}

/* ------------------------------------------------------------------ 对外接口 */
__LUAT_C_CODE_IN_RAM__ void luat_fft_run_inplace(float* real, float* imag, int N,
    const float* Wc, const float* Ws)
{
    if (!real || !imag || N < 2) return;
    if (N & (N - 1)) return;   /* N 必须是 2 的幂 */

    if (Wc && Ws) {
        fft_forward(real, imag, N, Wc, Ws, 1.0f);
    } else {
        fft_forward_notw(real, imag, N, 1.0f);
    }
}

/*
 * 逆变换：旋转因子虚部取反 + 1/N 归一化。
 *
 * 归一化因子旧版是 1.0/(double)N（软浮点除法），这里改成 1.0f/(float)N，
 * 对 2 的幂 N 两者结果完全相同。
 */
__LUAT_C_CODE_IN_RAM__ void luat_ifft_run_inplace(float* real, float* imag, int N,
    const float* Wc, const float* Ws)
{
    if (!real || !imag || N < 2) return;
    if (N & (N - 1)) return;

    if (Wc && Ws) {
        fft_forward(real, imag, N, Wc, Ws, -1.0f);
    } else {
        fft_forward_notw(real, imag, N, -1.0f);
    }

    float invN = 1.0f / (float)N;
    for (int i = 0; i < N; i++) {
        real[i] *= invN;
        imag[i] *= invN;
    }
}

/* 频域积分 X(ω) → X(ω)/(jω) */
__LUAT_C_CODE_IN_RAM__ void luat_fft_integral_inplace(float* xr, float* xi, int n, float df)
{
    if (!xr || !xi || n < 2) return;

    const float two_pi_df = (float)(2.0 * M_PI) * df;

    /* 正频率部分（排除直流分量） */
    for (int i = 1; i < n / 2; i++) {
        float omega = two_pi_df * (float)i;
        float inv = 1.0f / omega;          /* 一次除法，后面两次乘法 */
        float xr0 = xr[i];
        float xi0 = xi[i];
        xr[i] = xi0 * inv;
        xi[i] = -xr0 * inv;
    }
    /* 负频率部分 */
    for (int i = n / 2 + 1; i < n; i++) {
        int k = i - n;
        float omega = two_pi_df * (float)k;
        float inv = 1.0f / omega;
        float xr0 = xr[i];
        float xi0 = xi[i];
        xr[i] = xi0 * inv;
        xi[i] = -xr0 * inv;
    }
    /* 直流分量 */
    xr[0] = 0.0f;
    xi[0] = 0.0f;
}
