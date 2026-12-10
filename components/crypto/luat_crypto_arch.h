#ifndef LUAT_CRYPTO_ARCH_H
#define LUAT_CRYPTO_ARCH_H

/* Private dispatch for the async kernels. PC builds double as the C reference.
 * An embedded build can define LUAT_CRYPTO_FORCE_C for differential tests. */
#if defined(LUAT_USE_CRYPTO_ASYNC) && !defined(LUAT_BSP_PC) && !defined(LUAT_CRYPTO_FORCE_C) && \
    (defined(__GNUC__) || defined(__clang__)) && defined(__ELF__) && \
    defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__

#if defined(__arm__) && defined(__ARM_EABI__) && __ARM_ARCH >= 7 && \
    __ARM_ARCH_ISA_THUMB >= 2 && !defined(__ARM_ARCH_8M_BASE__) && \
    !defined(__FDPIC__) && !defined(__ARM_PCS_RWPI)
#define LUAT_CRYPTO_MODEXP_ARM32 1
#define LUAT_CRYPTO_SHA512_ARM32 1
#if !defined(__thumb2__)
#define LUAT_CRYPTO_THUMB_FUNC __attribute__((target("thumb"), noinline))
#endif
#endif
#endif

#ifndef LUAT_CRYPTO_THUMB_FUNC
#define LUAT_CRYPTO_THUMB_FUNC
#endif
#endif
