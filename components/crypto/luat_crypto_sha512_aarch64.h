/* Baseline AArch64. EOR accepts a rotated or shifted second operand. */
#ifndef LUAT_CRYPTO_SHA512_AARCH64_H
#define LUAT_CRYPTO_SHA512_AARCH64_H

#define LUAT_SHA512_SIGMA(name, first, second, op, third)                      \
    static inline uint64_t name(uint64_t x)                                   \
    {                                                                          \
        uint64_t result;                                                       \
        __asm__("ror %0, %1, #" #first "\n\t"                                  \
                "eor %0, %0, %1, ror #" #second "\n\t"                         \
                "eor %0, %0, %1, " #op " #" #third                            \
                : "=&r"(result) : "r"(x));                                     \
        return result;                                                         \
    }

LUAT_SHA512_SIGMA(sha512_small0, 1, 8, lsr, 7)
LUAT_SHA512_SIGMA(sha512_small1, 19, 61, lsr, 6)
LUAT_SHA512_SIGMA(sha512_big0, 28, 34, ror, 39)
LUAT_SHA512_SIGMA(sha512_big1, 14, 18, ror, 41)

#undef LUAT_SHA512_SIGMA
#include "luat_crypto_sha512_fixed_rounds.h"
#endif
