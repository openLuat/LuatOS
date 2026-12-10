#include "luat_base.h"

#ifdef LUAT_USE_CRYPTO_ASYNC
#include "luat_rtos.h"
#include "mbedtls/platform_util.h"
#include "mbedtls/sha512.h"
#include "mbedtls/version.h"

#define SHA512_DIGEST_BYTES 64u
#define SHA512_BLOCK_BYTES 128u
#define PBKDF2_BATCH_ROUNDS 256u

#if MBEDTLS_VERSION_MAJOR < 3
#define sha512_start  mbedtls_sha512_starts_ret
#define sha512_update mbedtls_sha512_update_ret
#define sha512_finish mbedtls_sha512_finish_ret
#else
#define sha512_start  mbedtls_sha512_starts
#define sha512_update mbedtls_sha512_update
#define sha512_finish mbedtls_sha512_finish
#endif

typedef struct {
    mbedtls_sha512_context inner;
    mbedtls_sha512_context outer;
    mbedtls_sha512_context work;
} pbkdf2_hmac_t;

static int prepare_hmac(pbkdf2_hmac_t *hmac, const uint8_t *password, size_t length)
{
    uint8_t pad[SHA512_BLOCK_BYTES] = {0};
    int ret = 0;
    size_t i;

    if (length > sizeof(pad)) {
        if ((ret = sha512_start(&hmac->work, 0)) != 0 ||
            (ret = sha512_update(&hmac->work, password, length)) != 0 ||
            (ret = sha512_finish(&hmac->work, pad)) != 0)
            goto cleanup;
    } else if (length != 0) {
        memcpy(pad, password, length);
    }
    for (i = 0; i < sizeof(pad); ++i)
        pad[i] ^= 0x36;
    if ((ret = sha512_start(&hmac->inner, 0)) != 0 ||
        (ret = sha512_update(&hmac->inner, pad, sizeof(pad))) != 0)
        goto cleanup;
    for (i = 0; i < sizeof(pad); ++i)
        pad[i] ^= (0x36 ^ 0x5c);
    if ((ret = sha512_start(&hmac->outer, 0)) == 0)
        ret = sha512_update(&hmac->outer, pad, sizeof(pad));
cleanup:
    mbedtls_platform_zeroize(pad, sizeof(pad));
    return ret;
}

/* Append the four-byte block index only for the first HMAC in each block. */
static int pbkdf2_prf(pbkdf2_hmac_t *hmac, const uint8_t *input, size_t length,
                      const uint8_t *index, uint8_t digest[SHA512_DIGEST_BYTES])
{
    int ret;
    mbedtls_sha512_clone(&hmac->work, &hmac->inner);
    if (length && (ret = sha512_update(&hmac->work, input, length)) != 0)
        return ret;
    if (index && (ret = sha512_update(&hmac->work, index, 4)) != 0)
        return ret;
    if ((ret = sha512_finish(&hmac->work, digest)) != 0)
        return ret;
    mbedtls_sha512_clone(&hmac->work, &hmac->outer);
    if ((ret = sha512_update(&hmac->work, digest, SHA512_DIGEST_BYTES)) != 0)
        return ret;
    return sha512_finish(&hmac->work, digest);
}


/* Only the standard mbed TLS 2 software context exposes the chaining words. */
#include "luat_crypto_arch.h"
#if MBEDTLS_VERSION_MAJOR == 2 && !defined(MBEDTLS_SHA512_ALT) && !defined(MBEDTLS_SHA512_PROCESS_ALT) && \
    (defined(LUAT_CRYPTO_SHA512_ARM32) || defined(LUAT_CRYPTO_SHA512_AARCH64) || \
     defined(LUAT_CRYPTO_SHA512_RV32) || defined(LUAT_CRYPTO_SHA512_RV64))
#define PBKDF2_FIXED_SHA512
typedef struct {
    uint64_t w[80], ring[8], constants[80], total[8];
} pbkdf2_fixed_t;

#if defined(LUAT_CRYPTO_SHA512_ARM32)
#include "luat_crypto_sha512_thumb2.h"
#elif defined(LUAT_CRYPTO_SHA512_AARCH64)
#include "luat_crypto_sha512_aarch64.h"
#else
#include "luat_crypto_sha512_riscv.h"
#endif

/* SHA-512 round constants, FIPS 180-4 section 4.2.3. */
static const uint64_t sha512_k[80] = {
    UINT64_C(0x428A2F98D728AE22), UINT64_C(0x7137449123EF65CD),
    UINT64_C(0xB5C0FBCFEC4D3B2F), UINT64_C(0xE9B5DBA58189DBBC),
    UINT64_C(0x3956C25BF348B538), UINT64_C(0x59F111F1B605D019),
    UINT64_C(0x923F82A4AF194F9B), UINT64_C(0xAB1C5ED5DA6D8118),
    UINT64_C(0xD807AA98A3030242), UINT64_C(0x12835B0145706FBE),
    UINT64_C(0x243185BE4EE4B28C), UINT64_C(0x550C7DC3D5FFB4E2),
    UINT64_C(0x72BE5D74F27B896F), UINT64_C(0x80DEB1FE3B1696B1),
    UINT64_C(0x9BDC06A725C71235), UINT64_C(0xC19BF174CF692694),
    UINT64_C(0xE49B69C19EF14AD2), UINT64_C(0xEFBE4786384F25E3),
    UINT64_C(0x0FC19DC68B8CD5B5), UINT64_C(0x240CA1CC77AC9C65),
    UINT64_C(0x2DE92C6F592B0275), UINT64_C(0x4A7484AA6EA6E483),
    UINT64_C(0x5CB0A9DCBD41FBD4), UINT64_C(0x76F988DA831153B5),
    UINT64_C(0x983E5152EE66DFAB), UINT64_C(0xA831C66D2DB43210),
    UINT64_C(0xB00327C898FB213F), UINT64_C(0xBF597FC7BEEF0EE4),
    UINT64_C(0xC6E00BF33DA88FC2), UINT64_C(0xD5A79147930AA725),
    UINT64_C(0x06CA6351E003826F), UINT64_C(0x142929670A0E6E70),
    UINT64_C(0x27B70A8546D22FFC), UINT64_C(0x2E1B21385C26C926),
    UINT64_C(0x4D2C6DFC5AC42AED), UINT64_C(0x53380D139D95B3DF),
    UINT64_C(0x650A73548BAF63DE), UINT64_C(0x766A0ABB3C77B2A8),
    UINT64_C(0x81C2C92E47EDAEE6), UINT64_C(0x92722C851482353B),
    UINT64_C(0xA2BFE8A14CF10364), UINT64_C(0xA81A664BBC423001),
    UINT64_C(0xC24B8B70D0F89791), UINT64_C(0xC76C51A30654BE30),
    UINT64_C(0xD192E819D6EF5218), UINT64_C(0xD69906245565A910),
    UINT64_C(0xF40E35855771202A), UINT64_C(0x106AA07032BBD1B8),
    UINT64_C(0x19A4C116B8D2D0C8), UINT64_C(0x1E376C085141AB53),
    UINT64_C(0x2748774CDF8EEB99), UINT64_C(0x34B0BCB5E19B48A8),
    UINT64_C(0x391C0CB3C5C95A63), UINT64_C(0x4ED8AA4AE3418ACB),
    UINT64_C(0x5B9CCA4F7763E373), UINT64_C(0x682E6FF3D6B2B8A3),
    UINT64_C(0x748F82EE5DEFB2FC), UINT64_C(0x78A5636F43172F60),
    UINT64_C(0x84C87814A1F0AB72), UINT64_C(0x8CC702081A6439EC),
    UINT64_C(0x90BEFFFA23631E28), UINT64_C(0xA4506CEBDE82BDE9),
    UINT64_C(0xBEF9A3F7B2C67915), UINT64_C(0xC67178F2E372532B),
    UINT64_C(0xCA273ECEEA26619C), UINT64_C(0xD186B8C721C0C207),
    UINT64_C(0xEADA7DD6CDE0EB1E), UINT64_C(0xF57D4F7FEE6ED178),
    UINT64_C(0x06F067AA72176FBA), UINT64_C(0x0A637DC5A2C898A6),
    UINT64_C(0x113F9804BEF90DAE), UINT64_C(0x1B710B35131C471B),
    UINT64_C(0x28DB77F523047D84), UINT64_C(0x32CAAB7B40C72493),
    UINT64_C(0x3C9EBE0A15C9BEBC), UINT64_C(0x431D67C49C100D4C),
    UINT64_C(0x4CC5D4BECB3E42B6), UINT64_C(0x597F299CFC657E2A),
    UINT64_C(0x5FCB6FAB3AD6FAEC), UINT64_C(0x6C44198C4A475817),
};


#endif

/** Derive RFC 8018 PBKDF2-HMAC-SHA512 output on a background RTOS task. */
int luat_crypto_pbkdf2_sha512(const uint8_t *pw, size_t plen, const uint8_t *salt,
                              size_t slen, uint32_t iterations, uint8_t *out, size_t olen)
{
    pbkdf2_hmac_t hmac;
#ifdef PBKDF2_FIXED_SHA512
    pbkdf2_fixed_t fixed;
#endif
    uint8_t u[SHA512_DIGEST_BYTES], block[SHA512_DIGEST_BYTES], index[4];
    size_t written = 0;
    uint32_t block_id = 1, batch = 0;
    int ret;

    if (!out || !olen || !iterations || (!pw && plen) || (!salt && slen) ||
        (olen - 1) / sizeof(block) >= UINT32_MAX)
        return -1;
    mbedtls_sha512_init(&hmac.inner);
    mbedtls_sha512_init(&hmac.outer);
    mbedtls_sha512_init(&hmac.work);
#ifdef PBKDF2_FIXED_SHA512
    memcpy(fixed.constants, sha512_k, sizeof(fixed.constants));
    fixed.w[8] = UINT64_C(0x8000000000000000);
    memset(fixed.w + 9, 0, 6 * sizeof(*fixed.w));
    fixed.w[15] = (SHA512_BLOCK_BYTES + SHA512_DIGEST_BYTES) * 8;
#endif
    ret = prepare_hmac(&hmac, pw, plen);
    while (ret == 0 && written < olen) {
        size_t count = olen - written;
        uint32_t round;
        if (count > sizeof(block)) count = sizeof(block);
        index[0] = (uint8_t)(block_id >> 24);
        index[1] = (uint8_t)(block_id >> 16);
        index[2] = (uint8_t)(block_id >> 8);
        index[3] = (uint8_t)block_id;
        ret = pbkdf2_prf(&hmac, salt, slen, index, u);
        if (ret != 0) goto cleanup;
#ifdef PBKDF2_FIXED_SHA512
        /* The selected kernels use little-endian words. U1 arrives as raw SHA-512 bytes. */
        for (unsigned i = 0; i < 8; ++i) {
            uint64_t word;
            memcpy(&word, u + 8 * i, sizeof(word));
            fixed.w[i] = __builtin_bswap64(word);
            fixed.total[i] = fixed.w[i];
        }
#else
        memcpy(block, u, sizeof(block));
#endif
        for (round = 0; round < iterations; ++round) {
            if (round != 0) {
#ifdef PBKDF2_FIXED_SHA512
                sha512_digest_rounds(hmac.inner.state, fixed.w, fixed.w);
                sha512_digest_rounds(hmac.outer.state, fixed.w, fixed.w);
                for (unsigned i = 0; i < 8; ++i)
                    fixed.total[i] ^= fixed.w[i];
#else
                ret = pbkdf2_prf(&hmac, u, sizeof(u), NULL, u);
                if (ret != 0) goto cleanup;
                for (size_t i = 0; i < sizeof(block); ++i)
                    block[i] ^= u[i];
#endif
            }
            if (++batch == PBKDF2_BATCH_ROUNDS) {
                luat_rtos_task_sleep(1);
                batch = 0;
            }
        }
#ifdef PBKDF2_FIXED_SHA512
        for (unsigned i = 0; i < 8; ++i) {
            uint64_t word = __builtin_bswap64(fixed.total[i]);
            memcpy(block + 8 * i, &word, sizeof(word));
        }
#endif
        memcpy(out + written, block, count);
        written += count;
        ++block_id;
    }
cleanup:
    if (ret != 0 && written)
        mbedtls_platform_zeroize(out, written);
#ifdef PBKDF2_FIXED_SHA512
    mbedtls_platform_zeroize(&fixed, sizeof(fixed));
#endif
    mbedtls_platform_zeroize(u, sizeof(u));
    mbedtls_platform_zeroize(block, sizeof(block));
    mbedtls_sha512_free(&hmac.work);
    mbedtls_sha512_free(&hmac.outer);
    mbedtls_sha512_free(&hmac.inner);
    return ret;
}
#endif
