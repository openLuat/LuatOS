/* SHA-512 uses native rotations on RV64 with Zbb/Zbkb. RV32I and RV64I
 * use immediate shifts and OR, with no optional ISA extension required. */
#ifndef LUAT_CRYPTO_SHA512_RISCV_H
#define LUAT_CRYPTO_SHA512_RISCV_H

#if __riscv_xlen == 32
/* For rotations over 32 bits, exchange the halves before the funnel shift.
 * All SHA-512 rotation counts have a nonzero remainder modulo 32. */
#define LUAT_SHA512_ROR(n)                                                     \
    static inline uint64_t sha512_ror##n(uint64_t x)                           \
    {                                                                          \
        uint32_t lo = (n) < 32 ? (uint32_t)x : (uint32_t)(x >> 32);            \
        uint32_t hi = (n) < 32 ? (uint32_t)(x >> 32) : (uint32_t)x;            \
        uint32_t low, high, tmp;                                                \
        __asm__("srli %[low], %[lo], %[right]\n\t"                             \
                "slli %[tmp], %[hi], %[left]\n\t"                              \
                "or %[low], %[low], %[tmp]\n\t"                                \
                "srli %[high], %[hi], %[right]\n\t"                            \
                "slli %[tmp], %[lo], %[left]\n\t"                              \
                "or %[high], %[high], %[tmp]"                                  \
                : [low] "=&r"(low), [high] "=&r"(high), [tmp] "=&r"(tmp)      \
                : [lo] "r"(lo), [hi] "r"(hi), [right] "i"((n) % 32),           \
                  [left] "i"(32 - (n) % 32));                                  \
        return ((uint64_t)high << 32) | low;                                    \
    }
#elif __riscv_xlen == 64
#if defined(__riscv_zbb) || defined(__riscv_zbkb)
#define LUAT_SHA512_ROR(n)                                                     \
    static inline uint64_t sha512_ror##n(uint64_t x)                           \
    {                                                                          \
        uint64_t r;                                                            \
        __asm__("rori %0, %1, %2" : "=r"(r) : "r"(x), "i"(n));                 \
        return r;                                                              \
    }
#else
#define LUAT_SHA512_ROR(n)                                                     \
    static inline uint64_t sha512_ror##n(uint64_t x)                           \
    {                                                                          \
        uint64_t right, left;                                                  \
        __asm__("srli %0, %2, %3\n\t"                                          \
                "slli %1, %2, %4\n\t"                                          \
                "or %0, %0, %1"                                                \
                : "=&r"(right), "=&r"(left) : "r"(x), "i"(n), "i"(64 - (n)));  \
        return right;                                                          \
    }
#endif
#else
#error Unsupported RISC-V XLEN
#endif

LUAT_SHA512_ROR(1)
LUAT_SHA512_ROR(8)
LUAT_SHA512_ROR(19)
LUAT_SHA512_ROR(61)
LUAT_SHA512_ROR(28)
LUAT_SHA512_ROR(34)
LUAT_SHA512_ROR(39)
LUAT_SHA512_ROR(14)
LUAT_SHA512_ROR(18)
LUAT_SHA512_ROR(41)
#undef LUAT_SHA512_ROR

static inline uint64_t sha512_small0(uint64_t x)
{
    return sha512_ror1(x) ^ sha512_ror8(x) ^ (x >> 7);
}

static inline uint64_t sha512_small1(uint64_t x)
{
    return sha512_ror19(x) ^ sha512_ror61(x) ^ (x >> 6);
}

static inline uint64_t sha512_big0(uint64_t x)
{
    return sha512_ror28(x) ^ sha512_ror34(x) ^ sha512_ror39(x);
}

static inline uint64_t sha512_big1(uint64_t x)
{
    return sha512_ror14(x) ^ sha512_ror18(x) ^ sha512_ror41(x);
}

#include "luat_crypto_sha512_fixed_rounds.h"
#endif
