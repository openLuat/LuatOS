#ifndef LUAT_FFT_ARCH_H
#define LUAT_FFT_ARCH_H

/*
 * FFT 内核的"架构能力探测层"
 *
 * 设计意图
 *   算法代码只按**能力**分支，不直接判断具体芯片型号。这样以后要支持
 *   m3 / m33 / riscv / dsp 等新平台，只需要在这里补一条规则，
 *   内核代码一行都不用改。
 *
 *   - 能力由编译器内建宏推导，汇编器也能用（.S 文件里同样能 #if）
 *   - 任何一项能力缺失都有等价的纯 C 回退路径，保证其它平台照常编过
 *   - 每个能力宏都可以被构建系统用 -D 强制覆盖（见下面的 #ifndef 守卫），
 *     方便做 A/B 实测和给某个平台单独降级
 *
 * 能力宏一览
 *   LUAT_FFT_HAS_FMA      有硬件 FMA（ARM: vfma.f32；RISC-V: fmadd.f32）
 *                         复数乘法的"乘+加"会被编译器融合成一条 vfma.f32，
 *                         少一次舍入也少一条指令。
 *                         注：ARM 上即使不写内联汇编，GCC 默认
 *                         -ffp-contract=fast 也会自动把 a*b+c 融合成
 *                         vfma.f32（已用 objdump 逐条确认）。
 *   LUAT_FFT_HAS_DSP      有 ARM DSP 扩展（SMLAD / SMUAD）
 *                         M4/M7/M33 有，M3 没有
 *   LUAT_FFT_HAS_SSAT     有 SSAT 指令（ARMv7-M / ARMv7E-M / ARMv8-M Mainline）
 *                         Q15 饱和一条指令搞定，不用比较+分支
 *   LUAT_FFT_TWIDDLE_LUT  旋转因子用"查表"实现还是"现场计算"实现
 *                         （由 LUAT_CONF_FFT_LUT + 平台推导，见下文）
 *
 * 已知平台对照（编译器内建宏，实测 arm-none-eabi-gcc 14.2）
 *   Cortex-M0/M0+         __ARM_ARCH_6xx__，无 FPU、无 DSP 扩展
 *   Cortex-M3             __ARM_ARCH_7M__，无 FPU、无 DSP 扩展
 *   Cortex-M4/M7          __ARM_ARCH_7EM__ + __ARM_FEATURE_DSP + __ARM_FEATURE_FMA
 *                         ⚠ 注意：M4/M7 **不**定义 __ARM_ARCH_7M__，只定义
 *                         __ARM_ARCH_7EM__。只判 __ARM_ARCH_7M__ 会漏掉 M4/M7！
 *   Cortex-M33            __ARM_ARCH_8M_MAIN__ + __ARM_FEATURE_DSP
 *   RISC-V                __riscv，F 扩展由 __riscv_flen / __riscv_fma 判定
 *   PC/其他               走纯 C 回退
 */

/* ---------------------------------------------------------------- 架构族 */
#if !defined(LUAT_FFT_ARCH_ARM)
#  if defined(__ARM_ARCH) || defined(__thumb__) || defined(__arm__) || defined(__ARMCC_VERSION)
#    define LUAT_FFT_ARCH_ARM 1
#  endif
#endif

#if !defined(LUAT_FFT_ARCH_RISCV)
#  if defined(__riscv) || defined(__riscv__)
#    define LUAT_FFT_ARCH_RISCV 1
#  endif
#endif

/* ------------------------------------------------------ 旋转因子生成策略 */
/*
 * LUAT_CONF_FFT_LUT —— 固件级配置宏，**存在即生效**（与 LUAT_CONF_ZBUFF_LITE 等同约定），
 * 一般写在各固件的 luat_conf_bsp.h / luat_conf_bsp_types_*.h 里。
 *
 *   1 = 查表实现（老实现）
 *       luat_fft_generate_twiddles 用 double cos/sin 一次性填满 N/2 项旋转因子表，
 *       无表路径 fft_forward_notw 也用 double cos/sin 现算。
 *       全程不引用 cosf/sinf，因此不会把 newlib 的**单精度**三角链
 *       （sf_cos / sf_sin / ef_rem_pio2 / kf_rem_pio2 / kf_cos / kf_sin + two_over_pi）
 *       拉进固件 —— 实测这条链在 Air8000_101 (ec718hm) 上占 4,516 字节 flash
 *       （sf_floor 不算：它由 tiny_jpeg.c.o 的 floorf 引用，无论如何都会留下）。
 *       double 三角链（k_cos / k_sin / e_rem_pio2 / k_rem_pio2）本来就由
 *       lmathlib.c.o（math.sin / math.cos）链入，不额外增加体积。
 *
 *   0 = 现场计算实现（默认）
 *       cosf/sinf + 四分之一周期对称，只在 [0, N/4] 上真算三角函数，
 *       表更准（误差 ~1e-7）、生成更快，代价就是上面那条单精度三角链。
 *
 * 默认值
 *   718pm / 718hm   → 1（查表，省 flash）
 *   其它所有平台     → 0（现场计算）
 *
 * 覆盖方式
 *   - 任何平台想强制查表：定义 LUAT_CONF_FFT_LUT
 *   - 想在 718pm/hm 上临时改回现场计算做 A/B：构建时加 -DLUAT_FFT_TWIDDLE_LUT=0
 *     （下面的 #ifndef 守卫允许构建系统直接覆盖）
 *
 * 注意：TYPE_EC718M 不能当 718pm/hm 的判据 —— ec718um / ec718hm / ec718pm 都定义它。
 */
#if !defined(LUAT_FFT_TWIDDLE_LUT)
#  if defined(LUAT_CONF_FFT_LUT)
#    define LUAT_FFT_TWIDDLE_LUT 1
#  elif defined(CHIP_EC718) && (defined(TYPE_EC718PM) || defined(TYPE_EC718HM))
#    define LUAT_FFT_TWIDDLE_LUT 1
#  else
#    define LUAT_FFT_TWIDDLE_LUT 0
#  endif
#endif

/* ---------------------------------------------------------------- 浮点 FMA */
#if !defined(LUAT_FFT_HAS_FMA)
#  if defined(LUAT_FFT_ARCH_ARM)
#    if defined(__ARM_FEATURE_FMA) && defined(__ARM_FP) && (__ARM_FP != 0)
#      define LUAT_FFT_HAS_FMA 1
#    endif
#  elif defined(LUAT_FFT_ARCH_RISCV)
#    if defined(__riscv_fma) && (__riscv_fma >= 1)
#      define LUAT_FFT_HAS_FMA 1
#    endif
#  endif
#endif

/* ------------------------------------------------------------ ARM DSP 扩展 */
/* SMLAD / SMUAD，M4/M7/M33 有，M3 没有 */
#if !defined(LUAT_FFT_HAS_DSP)
#  if defined(LUAT_FFT_ARCH_ARM) && defined(__ARM_FEATURE_DSP)
#    define LUAT_FFT_HAS_DSP 1
#  endif
#endif

/* ------------------------------------------------------------------- SSAT */
/* ARMv7-M(M3) / ARMv7E-M(M4/M7) / ARMv8-M Mainline(M33) 有饱和指令 */
#if !defined(LUAT_FFT_HAS_SSAT)
#  if defined(LUAT_FFT_ARCH_ARM) && (defined(__ARM_ARCH_7M__)   || \
                                     defined(__ARM_ARCH_7EM__)  || \
                                     defined(__ARM_ARCH_8M_MAIN__))
#    define LUAT_FFT_HAS_SSAT 1
#  endif
#endif

/* ---------------------------------------------------------------- 硬件浮点 */
#if !defined(LUAT_FFT_HAS_VFP)
#  if defined(LUAT_FFT_ARCH_ARM) && defined(__ARM_FP) && (__ARM_FP != 0)
#    define LUAT_FFT_HAS_VFP 1
#  endif
#endif

/*
 * 内核热点单独提到 -O2。
 *
 * 全局是 -Os（见各平台 csdk.lua 的 set_optimize("smallest")），对 FFT 这种
 * 寄存器压力大的浮点内层循环 -Os 明显吃亏。本仓库用文件级 pragma 而不是
 * 改各平台的 xmake，这样共享库换平台时不用动构建脚本。
 *
 * 注意：GCC 的 optimize pragma 会覆盖当前优化级别；Clang 不认这个 pragma
 * （只会给个 warning），所以这里按编译器分开处理。
 */
#if defined(__GNUC__) && !defined(__clang__) && !defined(__ICCARM__)
#  define LUAT_FFT_PRAGMA_OPTIMIZE _Pragma("GCC optimize(\"O2\")")
#else
#  define LUAT_FFT_PRAGMA_OPTIMIZE
#endif

/*
 * 单独把某个函数压回 -Os。
 *
 * 用在哪：查表 + 插值这类"分支多、函数小"的代码（Q15 旋转因子生成）。
 * 在 -O2 下编译器会把查表函数内联到多处，代码体积膨胀；
 * 而内核代码是放在 PSRAM 里执行的，取指开销直接吃掉优化收益
 * （实测 Q15 旋转因子生成 -Os 562085 cyc vs -O2 713196 cyc，N=4096）。
 */
#if defined(__GNUC__) && !defined(__clang__) && !defined(__ICCARM__)
#  define LUAT_FFT_OPTIMIZE_OS __attribute__((optimize("Os")))
#else
#  define LUAT_FFT_OPTIMIZE_OS
#endif

#endif /* LUAT_FFT_ARCH_H */
