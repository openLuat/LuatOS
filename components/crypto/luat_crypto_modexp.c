/*
 * Fixed-window exponentiation and Montgomery reduction adapted from
 * Mbed TLS 3.6.7, library/bignum_core.c (Copyright The Mbed TLS Contributors).
 * LuatOS adaptations include the fused rows and symmetric squaring below.
 * SPDX-License-Identifier: Apache-2.0 OR GPL-2.0-or-later
 *
 * Four 15-bit products with their digit and carry fit in a uint32_t. This
 * avoids operand-dependent long multiplication on Cortex-M3. Control flow and
 * memory addresses depend on public sizes, the modulus and workspace availability.
 */
#include "luat_base.h"

#ifdef LUAT_USE_CRYPTO_ASYNC
#include "luat_crypto_arch.h"
#include "luat_malloc.h"
#include "luat_rtos.h"

#define LIMB_BITS 15u
#define LIMB_MASK 0x7fffu
#define MAX_WINDOW_BITS 6u

/* The second operand is always a 15-bit digit, including neg_inverse.
 * An RV core without M/Zmmul would lower multiplication to a runtime helper
 * that can terminate early. Process exactly 15 bits on those cores. */
#if defined(__riscv) && !defined(__riscv_mul) && !defined(__riscv_zmmul)
static uint32_t limb_product(uint32_t a, uint32_t digit)
{
    uint32_t product = 0;
    for (unsigned bit = 0; bit < LIMB_BITS; ++bit) {
        product += a & (0u - (digit & 1u));
        digit >>= 1;
        a <<= 1;
    }
    return product;
}
#else
#define limb_product(a, digit) ((uint32_t)(a) * (uint32_t)(digit))
#endif

#if defined(LUAT_CRYPTO_MODEXP_RV32)
/* Accumulate two independent pairs before combining them. All four products
 * fit a word and use the low-result instruction shared by M and Zmmul. */
static inline uint32_t dot_four_rv32(uint32_t c0, uint32_t v0, uint32_t c1, uint32_t v1,
                                    uint32_t c2, uint32_t v2, uint32_t c3, uint32_t v3)
{
    uint32_t first, second, product;
    __asm__("mul %0, %3, %4\n"
            "mul %1, %5, %6\n"
            "add %0, %0, %1\n"
            "mul %1, %7, %8\n"
            "mul %2, %9, %10\n"
            "add %1, %1, %2\n"
            "add %0, %0, %1"
            : "=&r"(first), "=&r"(second), "=&r"(product)
            : "r"(c0), "r"(v0), "r"(c1), "r"(v1), "r"(c2), "r"(v2), "r"(c3), "r"(v3));
    return first;
}
#elif defined(LUAT_CRYPTO_MODEXP_RV64) || defined(LUAT_CRYPTO_MODEXP_AARCH64)
/* The high word of (a << 32 | b) * (y << 32 | x) is ax + by.
 * When adding two packed products their low words sum to less than 2^31,
 * so no carry contaminates the four-term dot product in the high word. */
static inline uint64_t pack_digits(uint32_t high, uint32_t low)
{
    return ((uint64_t)high << 32) | low;
}

static inline uint32_t dot_four(uint64_t c01, uint64_t v01, uint64_t c23, uint64_t v23)
{
    uint64_t product;
#if defined(LUAT_CRYPTO_MODEXP_AARCH64)
    __asm__("mul %0, %1, %2\n"
            "madd %0, %3, %4, %0"
            : "=&r"(product) : "r"(c01), "r"(v01), "r"(c23), "r"(v23));
#else
    uint64_t partial;
    __asm__("mul %0, %2, %3\n"
            "mul %1, %4, %5\n"
            "add %0, %0, %1"
            : "=&r"(product), "=&r"(partial) : "r"(c01), "r"(v01), "r"(c23), "r"(v23));
#endif
    return (uint32_t)(product >> 32);
}
#endif

/* low and out are distinct. The unreduced value is below twice modulus. */
static void reduce_once(uint16_t *out, const uint16_t *low, uint32_t high,
                        const uint16_t *modulus, size_t count)
{
    uint32_t borrow = 0;
    for (size_t j = 0; j < count; ++j) {
        uint32_t difference = (uint32_t)low[j] - modulus[j] - borrow;
        out[j] = (uint16_t)(difference & LIMB_MASK);
        borrow = difference >> 31;
    }
    uint32_t keep_low = 0u - (borrow ^ high);
    for (size_t j = 0; j < count; ++j) {
        out[j] = (uint16_t)((out[j] & ~keep_low) | (low[j] & keep_low));
    }
}

/* Fuse two Montgomery rows. Four 15-bit products, one limb and the
 * incoming carry fit in a uint32_t: for B = 2^15 the maximum is
 * 4*(B-1)^2 + (B-1) + 4*B = 4*B^2 - 3*B + 3 < 2^32.
 * Each column writes its reduced limb once for both input digits.
 * count is even, and out may alias a or b. */
static LUAT_CRYPTO_THUMB_FUNC void montgomery_mul(uint16_t *out, const uint16_t *a, const uint16_t *b,
                           const uint16_t *modulus, size_t count,
                           uint32_t neg_inverse, uint16_t *tmp)
{
    uint32_t high = 0;
    memset(tmp, 0, count * sizeof(*tmp));
    for (size_t i = 0; i < count; i += 2) {
        uint32_t a0 = a[i];
        uint32_t a1 = a[i + 1];
        uint32_t low = tmp[0] + limb_product(a0, b[0]);
        uint32_t f0 = (limb_product(low, neg_inverse)) & LIMB_MASK;
        uint32_t carry = (low + limb_product(f0, modulus[0])) >> LIMB_BITS;
        low = tmp[1] + limb_product(a0, b[1]) + limb_product(f0, modulus[1]) + limb_product(a1, b[0]) + carry;
        uint32_t f1 = (limb_product(low, neg_inverse)) & LIMB_MASK;
        carry = (low + limb_product(f1, modulus[0])) >> LIMB_BITS;

        /* Contributions from a1 and f1 are one column to the left of
         * a0 and f0. Folding them into the next carry reuses both loads. */
        carry += limb_product(a1, b[1]) + limb_product(f1, modulus[1]);
#if defined(LUAT_CRYPTO_MODEXP_ARM32)
        /* Four row factors and three advancing pointers must stay in
         * registers. GCC -Os otherwise spills operands inside this loop. */
        const uint16_t *bp = b + 2;
        const uint16_t *np = modulus + 2;
        uint16_t *tp = tmp;
        size_t pairs = count / 2 - 1;
        uint32_t bj, nj, sum;
        if (pairs) {
            __asm__ volatile(
                "1:\n"
                ".rept 2\n"
                "ldrh %[bj], [%[bp]], #2\n"
                "ldrh %[nj], [%[np]], #2\n"
                "ldrh %[sum], [%[tp], #4]\n"
                "add %[sum], %[sum], %[carry]\n"
                "mla %[sum], %[bj], %[a0], %[sum]\n"
                "mla %[sum], %[nj], %[f0], %[sum]\n"
                "mul %[carry], %[bj], %[a1]\n"
                "mla %[carry], %[nj], %[f1], %[carry]\n"
                "add %[carry], %[carry], %[sum], lsr #15\n"
                "ubfx %[sum], %[sum], #0, #15\n"
                "strh %[sum], [%[tp]], #2\n"
                ".endr\n"
                "subs %[pairs], %[pairs], #1\n"
                "bne 1b"
                : [bp] "+&r"(bp), [np] "+&r"(np), [tp] "+&r"(tp),
                  [pairs] "+&r"(pairs), [carry] "+&r"(carry),
                  [bj] "=&r"(bj), [nj] "=&r"(nj), [sum] "=&r"(sum)
                : [a0] "r"(a0), [a1] "r"(a1), [f0] "r"(f0), [f1] "r"(f1)
                : "cc", "memory");
        }
#elif defined(LUAT_CRYPTO_MODEXP_RV64) || defined(LUAT_CRYPTO_MODEXP_AARCH64)
        uint64_t factor0 = pack_digits(a0, f0);
        uint64_t factor1 = pack_digits(a1, f1);
        for (size_t j = 2; j < count; ++j) {
            uint64_t digits = pack_digits(modulus[j], b[j]);
            uint32_t sum = tmp[j] + carry + (uint32_t)((digits * factor0) >> 32);
            tmp[j - 2] = (uint16_t)(sum & LIMB_MASK);
            carry = (sum >> LIMB_BITS) + (uint32_t)((digits * factor1) >> 32);
        }
#else
        for (size_t j = 2; j < count; ++j) {
            uint32_t bj = b[j];
            uint32_t nj = modulus[j];
            uint32_t sum = tmp[j] + carry + limb_product(a0, bj) + limb_product(f0, nj);
            tmp[j - 2] = (uint16_t)(sum & LIMB_MASK);
            carry = (sum >> LIMB_BITS) + limb_product(a1, bj) + limb_product(f1, nj);
        }
#endif
        uint32_t tail = high + carry;
        tmp[count - 2] = (uint16_t)(tail & LIMB_MASK);
        tmp[count - 1] = (uint16_t)((tail >> LIMB_BITS) & LIMB_MASK);
        high = tail >> (2 * LIMB_BITS);
    }
    reduce_once(out, tmp, high, modulus, count);
}

/* Add full product columns with four fixed coefficients (15 bits each).
 * y[-3..-1] are the trailing digits of the three preceding columns.
 * Cycling v0..v3 lets four rows share one new load per source column.
 * t is word-aligned. Each stored 16-bit lane has a zero top bit; replacing
 * its low 15 bits retains that zero when writing a pair with one STR.
 * The bound for four products is the same as in montgomery_mul(). */
static LUAT_CRYPTO_THUMB_FUNC uint32_t add_four_rows(uint16_t *t, const uint16_t *y, size_t len, const uint16_t *coeff,
                              uint32_t carry)
{
    uint32_t c0 = coeff[0], c1 = coeff[1], c2 = coeff[2], c3 = coeff[3];
    uint32_t v1 = y[-3], v2 = y[-2], v3 = y[-1];
#if !defined(LUAT_CRYPTO_MODEXP_RV64) && !defined(LUAT_CRYPTO_MODEXP_AARCH64)
    uint32_t v0, sum;
#endif
#if defined(LUAT_CRYPTO_MODEXP_ARM32)
    size_t groups = len / 4;
    uint32_t low;
    if (groups) {
#define LUAT_MONT_SQUARE_COL(newest, p1, p2, p3, old) \
    "ldrh %[" #newest "], [%[yp]], #2\n" \
    old \
    "mla %[sum], %[c0], %[" #newest "], %[sum]\n" \
    "mla %[sum], %[c1], %[" #p1 "], %[sum]\n" \
    "mla %[sum], %[c2], %[" #p2 "], %[sum]\n" \
    "mla %[sum], %[c3], %[" #p3 "], %[sum]\n" \
    "lsr %[carry], %[sum], #15\n"
#define OLD_LOW "ldr %[low], [%[tp]]\nuxth %[sum], %[low]\nadd %[sum], %[sum], %[carry]\n"
#define OLD_HIGH "add %[sum], %[carry], %[low], lsr #16\n"
#define SAVE_LOW "bfi %[low], %[sum], #0, #15\n"
#define SAVE_PAIR "bfi %[low], %[sum], #16, #15\nstr %[low], [%[tp]], #4\n"
        __asm__ volatile(
            "1:\n"
            LUAT_MONT_SQUARE_COL(v0, v3, v2, v1, OLD_LOW) SAVE_LOW
            LUAT_MONT_SQUARE_COL(v1, v0, v3, v2, OLD_HIGH) SAVE_PAIR
            LUAT_MONT_SQUARE_COL(v2, v1, v0, v3, OLD_LOW) SAVE_LOW
            LUAT_MONT_SQUARE_COL(v3, v2, v1, v0, OLD_HIGH) SAVE_PAIR
            "subs %[g], %[g], #1\nbne 1b"
            : [yp] "+&r"(y), [tp] "+&r"(t), [carry] "+&r"(carry), [g] "+&r"(groups), [v0] "=&r"(v0),
              [v1] "+&r"(v1), [v2] "+&r"(v2), [v3] "+&r"(v3), [sum] "=&r"(sum), [low] "=&r"(low)
            : [c0] "r"(c0), [c1] "r"(c1), [c2] "r"(c2), [c3] "r"(c3)
            : "memory", "cc");
#undef SAVE_PAIR
#undef SAVE_LOW
#undef OLD_LOW
#undef OLD_HIGH
#undef LUAT_MONT_SQUARE_COL
    }
#elif defined(LUAT_CRYPTO_MODEXP_RV64) || defined(LUAT_CRYPTO_MODEXP_AARCH64)
    uint64_t c01 = pack_digits(c0, c1), c23 = pack_digits(c2, c3);
    uint64_t older = pack_digits(v1, v2), previous = pack_digits(v2, v3);
    for (size_t j = 0; j < len; ++j) {
        uint64_t newest = (previous << 32) | y[j];
        uint32_t value = t[j] + carry + dot_four(c01, newest, c23, older);
        t[j] = (uint16_t)(value & LIMB_MASK);
        carry = value >> LIMB_BITS;
        older = previous;
        previous = newest;
    }
#elif defined(LUAT_CRYPTO_MODEXP_RV32)
    /* Rotate register roles after each column. len is a multiple of four. */
#define LUAT_RV32_PRODUCT_COLUMN(offset, newest, p1, p2, p3) do { \
        newest = y[j + (offset)]; \
        sum = t[j + (offset)] + carry + dot_four_rv32(c0, newest, c1, p1, c2, p2, c3, p3); \
        t[j + (offset)] = (uint16_t)(sum & LIMB_MASK); \
        carry = sum >> LIMB_BITS; \
    } while (0)
    for (size_t j = 0; j < len; j += 4) {
        LUAT_RV32_PRODUCT_COLUMN(0, v0, v3, v2, v1);
        LUAT_RV32_PRODUCT_COLUMN(1, v1, v0, v3, v2);
        LUAT_RV32_PRODUCT_COLUMN(2, v2, v1, v0, v3);
        LUAT_RV32_PRODUCT_COLUMN(3, v3, v2, v1, v0);
    }
#undef LUAT_RV32_PRODUCT_COLUMN
#else
    for (size_t j = 0; j < len; ++j) {
        v0 = y[j];
        sum = t[j] + carry + limb_product(c0, v0) + limb_product(c1, v3) + limb_product(c2, v2) + limb_product(c3, v1);
        t[j] = sum & LIMB_MASK;
        carry = sum >> 15;
        v1 = v2;
        v2 = v3;
        v3 = v0;
    }
#endif
    return carry;
}
/* Last three product columns, then the top digit. extra represents a
 * carry into dst[0] from an earlier group; return the new overflow. */
static uint32_t finish_four_rows(uint16_t *dst, const uint16_t *yend, const uint16_t *c,
                                 uint32_t carry, uint32_t extra)
{
    uint32_t s = dst[0] + carry + extra + limb_product(c[1], yend[-1]) + limb_product(c[2], yend[-2]) +
                 limb_product(c[3], yend[-3]);
    dst[0] = (uint16_t)(s & LIMB_MASK);
    s = dst[1] + (s >> 15) + limb_product(c[2], yend[-1]) + limb_product(c[3], yend[-2]);
    dst[1] = (uint16_t)(s & LIMB_MASK);
    s = dst[2] + (s >> 15) + limb_product(c[3], yend[-1]);
    dst[2] = (uint16_t)(s & LIMB_MASK);
    s = dst[3] + (s >> 15);
    dst[3] = s & LIMB_MASK;
    return s >> 15;
}
/* Add the ordinary product of four digits c and len digits y to t.
 * Their top four output digits have not been reached by an earlier group. */
static void add_product_rows(uint16_t *t, const uint16_t *c, const uint16_t *y, size_t len)
{
    uint32_t s = t[0] + limb_product(c[0], y[0]);
    t[0] = s & LIMB_MASK;
    s = t[1] + (s >> 15) + limb_product(c[0], y[1]) + limb_product(c[1], y[0]);
    t[1] = s & LIMB_MASK;
    s = t[2] + (s >> 15) + limb_product(c[0], y[2]) + limb_product(c[1], y[1]) +
        limb_product(c[2], y[0]);
    t[2] = s & LIMB_MASK;
    s = t[3] + (s >> 15) + limb_product(c[0], y[3]) + limb_product(c[1], y[2]) +
        limb_product(c[2], y[1]) + limb_product(c[3], y[0]);
    t[3] = s & LIMB_MASK;
    uint32_t carry = s >> 15;
    carry = add_four_rows(t + 4, y + 4, len - 4, c, carry);
    (void)finish_four_rows(t + len, y + len, c, carry, 0);
}

/* Write the unreduced square of a. Four-limb blocks split the square
 * into off-diagonal products, each needed only once,
 * and small diagonal squares. All ranges depend on count alone. */
static void square_product(uint16_t *tmp, const uint16_t *a, size_t count)
{
    /* Accumulate one triangle of off-diagonal block products. */
    memset(tmp, 0, 2 * count * sizeof(*tmp));
    for (size_t i = 0; i + 4 < count; i += 4) {
        const uint16_t *c = a + i, *y = c + 4;
        uint16_t *t = tmp + 2 * i + 4;
        size_t len = count - i - 4;
        add_product_rows(t, c, y, len);
    }
    /* Double inter-block products and add each local diagonal square. */
    uint32_t carry = 0;
    for (size_t i = 0; i < count; i += 4) {
        uint16_t *t = tmp + 2 * i;
        const uint16_t *v = a + i;
        uint32_t a0 = v[0], a1 = v[1], a2 = v[2], a3 = v[3];
#define LUAT_MONT_SQUARE_DIAGONAL(index, term) \
    do { \
        uint32_t sum = 2u * t[index] + carry + (term); \
        t[index] = sum & LIMB_MASK; \
        carry = sum >> 15; \
    } while (0)
        LUAT_MONT_SQUARE_DIAGONAL(0, limb_product(a0, a0));
        LUAT_MONT_SQUARE_DIAGONAL(1, 2u * limb_product(a0, a1));
        LUAT_MONT_SQUARE_DIAGONAL(2, 2u * limb_product(a0, a2) + limb_product(a1, a1));
        LUAT_MONT_SQUARE_DIAGONAL(3, 2u * limb_product(a0, a3) + 2u * limb_product(a1, a2));
        LUAT_MONT_SQUARE_DIAGONAL(4, 2u * limb_product(a1, a3) + limb_product(a2, a2));
        LUAT_MONT_SQUARE_DIAGONAL(5, 2u * limb_product(a2, a3));
        LUAT_MONT_SQUARE_DIAGONAL(6, limb_product(a3, a3));
        LUAT_MONT_SQUARE_DIAGONAL(7, 0);
#undef LUAT_MONT_SQUARE_DIAGONAL
    }
}
/* N = 2^k - c, with 0 < c < 2^15, selected using only the public modulus. */
typedef struct {
    uint32_t c;
    size_t top;
    unsigned bits;
} fold_modulus;

static fold_modulus folding_modulus(const uint16_t *n, size_t top, unsigned bits)
{
    fold_modulus fold = {0, top, bits};
    if (top * LIMB_BITS + bits < 32 || n[top] != (1u << bits) - 1u) {
        return fold;
    }
    for (size_t j = 1; j < top; ++j) {
        if (n[j] != LIMB_MASK) {
            return fold;
        }
    }
    fold.c = (1u << LIMB_BITS) - n[0];
    return fold;
}

/* For B = 2^k and T < B^2, T mod N equals (T mod B) + c * (T / B).
 * The first fold is < (c + 1)B, so the next is < B + c^2 < 2N.
 * All ranges and shifts depend on the public modulus alone. */
static void fold_product(uint16_t *out, uint16_t *tmp, const uint16_t *n,
                         size_t count, const fold_modulus *fold)
{
    size_t top = fold->top;
    unsigned bits = fold->bits;
    uint32_t c = fold->c;
    uint32_t top_mask = (1u << bits) - 1u;
    uint32_t carry = 0;
    for (size_t j = 0; j <= top; ++j) {
        uint32_t high = ((tmp[top + j] >> bits) |
                        ((uint32_t)tmp[top + j + 1] << (LIMB_BITS - bits))) & LIMB_MASK;
        uint32_t mask = j == top ? top_mask : LIMB_MASK;
        uint32_t value = (tmp[j] & mask) + limb_product(c, high) + carry;
        tmp[j] = (uint16_t)(value & mask);
        carry = value >> (j == top ? bits : LIMB_BITS);
    }
    carry = limb_product(carry, c);
    for (size_t j = 0; j < count; ++j) {
        uint32_t value = (j <= top ? tmp[j] : 0) + carry;
        tmp[j] = (uint16_t)(value & LIMB_MASK);
        carry = value >> LIMB_BITS;
    }
    reduce_once(out, tmp, carry, n, count);
}

static void square_mod(uint16_t *out, const uint16_t *a, const uint16_t *n,
                       size_t count, uint32_t neg_inverse, uint16_t *tmp,
                       const fold_modulus *fold)
{
    square_product(tmp, a, count);
    if (fold->c) {
        fold_product(out, tmp, n, count, fold);
        return;
    }
    uint32_t carry;
    /* Montgomery reduction cancels the four low digits of t per step.
     * extra carries the previous step's overflow into t[count]. */
    uint32_t extra = 0;
    for (size_t i = 0; i < count; i += 4) {
        uint16_t *t = tmp + i, coeff[4];
        uint32_t sum = t[0];
        coeff[0] = (limb_product(sum, neg_inverse)) & LIMB_MASK;
        sum = t[1] + ((sum + limb_product(coeff[0], n[0])) >> 15) + limb_product(coeff[0], n[1]);
        coeff[1] = (limb_product(sum, neg_inverse)) & LIMB_MASK;
        sum = t[2] + ((sum + limb_product(coeff[1], n[0])) >> 15) + limb_product(coeff[0], n[2]) +
              limb_product(coeff[1], n[1]);
        coeff[2] = (limb_product(sum, neg_inverse)) & LIMB_MASK;
        sum = t[3] + ((sum + limb_product(coeff[2], n[0])) >> 15) + limb_product(coeff[0], n[3]) +
              limb_product(coeff[1], n[2]) + limb_product(coeff[2], n[1]);
        coeff[3] = (limb_product(sum, neg_inverse)) & LIMB_MASK;
        carry = (sum + limb_product(coeff[3], n[0])) >> 15;
        carry = add_four_rows(t + 4, n + 4, count - 4, coeff, carry);
        extra = finish_four_rows(t + count, n + count, coeff, carry, extra);
    }
    reduce_once(out, tmp + count, extra, n, count);
}

/* Ordinary product for folding reduction. Four source digits share a row sweep. */
static void multiply_mod(uint16_t *out, const uint16_t *a, const uint16_t *b,
                         const uint16_t *n, size_t count, uint32_t inverse,
                         uint16_t *tmp, const fold_modulus *fold)
{
    if (!fold->c) {
        montgomery_mul(out, a, b, n, count, inverse, tmp);
        return;
    }
    memset(tmp, 0, 2 * count * sizeof(*tmp));
    for (size_t i = 0; i < count; i += 4) {
        add_product_rows(tmp + i, a + i, b, count);
    }
    fold_product(out, tmp, n, count, fold);
}

static void append_bit(uint16_t *value, uint32_t bit, const uint16_t *modulus,
                       size_t count, uint16_t *tmp)
{
    for (size_t j = 0; j < count; ++j) {
        uint32_t sum = 2u * value[j] + bit;
        tmp[j] = (uint16_t)(sum & LIMB_MASK);
        bit = sum >> LIMB_BITS;
    }
    reduce_once(value, tmp, bit, modulus, count);
}

/* Repack a big-endian byte string into a zeroed limb buffer. */
static void read_limbs(uint16_t *limbs, size_t count, const uint8_t *data, size_t len)
{
    for (size_t i = 0; i < len; ++i) {
        size_t pos = i * 8u;
        size_t index = pos / LIMB_BITS;
        uint32_t chunk = (uint32_t)data[len - i - 1] << (pos % LIMB_BITS);
        limbs[index] |= (uint16_t)(chunk & LIMB_MASK);
        if (index + 1 < count) {
            limbs[index + 1] |= (uint16_t)(chunk >> LIMB_BITS);
        }
    }
}

/* Volatile reads keep all rows observable even under whole-program LTO. */
static void select_window(uint16_t *selected, const volatile uint16_t *table,
                          size_t count, uint32_t window, size_t rows)
{
    memset(selected, 0, count * sizeof(*selected));
#if defined(LUAT_CRYPTO_MODEXP_ARM32)
    typedef uint32_t alias_word __attribute__((__may_alias__));
    const volatile alias_word *src = (const volatile alias_word *)(const volatile void *)table;
    alias_word *dst = (alias_word *)(void *)selected;
    size_t words = count / 2;
    for (size_t row = 0; row < rows; row += 4) {
        uint32_t masks[4];
        /* Read every row. Four masks share one destination load/store. */
        for (unsigned k = 0; k < 4; ++k) {
            masks[k] = 0u - ((((uint32_t)(row + k) ^ window) - 1u) >> 31);
        }
        const volatile alias_word *s1 = src + words, *s2 = s1 + words, *s3 = s2 + words;
        for (size_t j = 0; j < words; ++j) {
            dst[j] |= (src[j] & masks[0]) | (s1[j] & masks[1]) |
                      (s2[j] & masks[2]) | (s3[j] & masks[3]);
        }
        src += 4 * words;
    }
#else
    for (size_t row = 0; row < rows; ++row) {
        uint32_t mask = 0u - ((((uint32_t)row ^ window) - 1u) >> 31);
        for (size_t j = 0; j < count; ++j) {
            selected[j] |= (uint16_t)(table[j] & mask);
        }
        table += count;
    }
#endif
}

/** Compute base^exponent mod modulus in a worker task, using big-endian bytes. */
int luat_crypto_modexp(const uint8_t *base, size_t blen, const uint8_t *exp,
                       size_t elen, const uint8_t *mod, size_t mlen, uint8_t *out)
{
    if (!base || !blen || !exp || !elen || !mod || !mlen || !out ||
        mlen > (SIZE_MAX - LIMB_BITS) / 8u || !(mod[mlen - 1] & 1u)) {
        return -1;
    }
    size_t count = (mlen * 8u + LIMB_BITS - 1u) / LIMB_BITS;
    count = (count + 3u) & ~(size_t)3; /* The square kernel groups four consecutive limbs. */
    unsigned width = elen >= 128 && count <= 144 ? MAX_WINDOW_BITS : 4;
    size_t rows = (size_t)1 << width;
    /* Six-bit tables trade temporary RAM for fewer Montgomery products on
     * full-length private exponents. Avoid the extra table at larger sizes. */
    if (count > SIZE_MAX / ((rows + 5u) * sizeof(uint16_t))) {
        return -1;
    }
    size_t bytes = count * (rows + 5u) * sizeof(uint16_t);
    uint16_t *storage = luat_heap_zalloc(bytes);
    /* Retain the four-bit workspace requirement under heap pressure. */
    if (!storage && width > 4) {
        width = 4;
        rows = (size_t)1 << width;
        bytes = count * (rows + 5u) * sizeof(uint16_t);
        storage = luat_heap_zalloc(bytes);
    }
    if (!storage) {
        return -1;
    }
    uint16_t *modulus = storage;
    uint16_t *acc = modulus + count;
    uint16_t *selected = acc + count;
    uint16_t *tmp = selected + count;
    uint16_t *table = tmp + 2 * count;
    uint16_t *base_row = table + count;

    read_limbs(modulus, count, mod, mlen);
    uint32_t inverse = 1;
    for (unsigned i = 0; i < 4; ++i) {
        inverse *= 2u - modulus[0] * inverse;
    }
    uint32_t neg_inverse = (0u - inverse) & LIMB_MASK;

    size_t top = count - 1;
    while (top && modulus[top] == 0) {
        --top;
    }
    unsigned bit = 0;
    while ((modulus[top] >> (bit + 1)) != 0) {
        ++bit;
    }
    size_t top_bit = top * LIMB_BITS + bit;
    fold_modulus fold = folding_modulus(modulus, top, bit + 1);
    size_t radix_bits = count * LIMB_BITS;
    if (fold.c) {
        table[0] = 1;
    } else {
        tmp[top] = (uint16_t)(1u << bit);
        reduce_once(table, tmp, 0, modulus, count);
        for (size_t i = top_bit; i < radix_bits; ++i) {
            append_bit(table, 0, modulus, count, tmp);
            if ((i & 255u) == 255u) {
                luat_rtos_task_sleep(1);
            }
        }
    }

    /* The prefix is < 2^top_bit <= modulus for every base of this size. */
    size_t prefix = top_bit / 8;
    if (prefix > blen) {
        prefix = blen;
    }
    read_limbs(base_row, count, base, prefix);
    for (size_t i = prefix; i < blen; ++i) {
        for (unsigned shift = 8; shift != 0; --shift) {
            append_bit(base_row, (base[i] >> (shift - 1)) & 1u,
                       modulus, count, tmp);
        }
        if ((i & 63u) == 63u) {
            luat_rtos_task_sleep(1);
        }
    }
    if (!fold.c) {
        /* Starting at R, form R^2 mod n using five squarings and public bits. */
        memcpy(selected, table, count * sizeof(*selected));
        for (size_t i = 0; i < (radix_bits >> 5); ++i) {
            append_bit(selected, 0, modulus, count, tmp);
        }
        for (unsigned i = 5; i > 0; --i) {
            square_mod(selected, selected, modulus, count, neg_inverse, tmp, &fold);
            if ((radix_bits >> (i - 1)) & 1u) {
                append_bit(selected, 0, modulus, count, tmp);
            }
        }
        montgomery_mul(base_row, base_row, selected, modulus, count, neg_inverse, tmp);
    }
    for (unsigned row = 2; row < rows; ++row) {
        multiply_mod(table + row * count, table + (row - 1) * count,
                       base_row, modulus, count, neg_inverse, tmp, &fold);
        if ((row & 15u) == 15u) {
            luat_rtos_task_sleep(1);
        }
    }
    unsigned pending = (width - (unsigned)((elen % width) * 8u % width)) % width;
    uint32_t stream = 0;
    uint32_t mask = (1u << width) - 1u;
    int first = 1;
    for (size_t i = 0; i < elen; ++i) {
        stream = (stream << 8) | exp[i];
        pending += 8;
        while (pending >= width) {
            pending -= width;
            uint32_t window = (stream >> pending) & mask;
            if (first) {
                select_window(acc, table, count, window, rows);
                first = 0;
            } else {
                for (unsigned j = 0; j < width; ++j) {
                    square_mod(acc, acc, modulus, count, neg_inverse, tmp, &fold);
                }
                select_window(selected, table, count, window, rows);
                multiply_mod(acc, acc, selected, modulus, count, neg_inverse, tmp, &fold);
            }
        }
        /* Bound work between real sleeps by public operand sizes. */
        size_t batch_mask = count <= 144 ? 7u : 1u;
        if ((i & batch_mask) == batch_mask) {
            luat_rtos_task_sleep(1);
        }
    }
    if (!fold.c) {
        memset(selected, 0, count * sizeof(*selected));
        selected[0] = 1;
        montgomery_mul(acc, acc, selected, modulus, count, neg_inverse, tmp);
    }
    for (size_t i = 0; i < mlen; ++i) {
        size_t pos = i * 8u;
        size_t index = pos / LIMB_BITS;
        uint32_t chunk = acc[index];
        if (index + 1 < count) {
            chunk |= (uint32_t)acc[index + 1] << LIMB_BITS;
        }
        out[mlen - i - 1] = (uint8_t)(chunk >> (pos % LIMB_BITS));
    }
    volatile uint16_t *wipe = storage;
    for (size_t i = 0; i < bytes / sizeof(*storage); ++i) {
        wipe[i] = 0;
    }
    luat_heap_free(storage);
    return 0;
}
#endif
