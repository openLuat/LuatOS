/* Private compression driver for the native-word SHA-512 backends.
 * The caller supplies a complete padded block in w[0..15]. The first eight
 * words may also be the destination. No digest is written until round 80. */
#ifndef LUAT_CRYPTO_SHA512_FIXED_ROUNDS_H
#define LUAT_CRYPTO_SHA512_FIXED_ROUNDS_H

static void sha512_digest_rounds(const uint64_t *prefix, uint64_t *w, uint64_t *digest)
{
    const pbkdf2_fixed_t *fixed = (const pbkdf2_fixed_t *)w;
    uint64_t a = prefix[0], b = prefix[1], c = prefix[2], d = prefix[3];
    uint64_t e = prefix[4], f = prefix[5], g = prefix[6], h = prefix[7];

    for (unsigned t = 16; t < 80; ++t)
        w[t] = sha512_small1(w[t - 2]) + w[t - 7]
             + sha512_small0(w[t - 15]) + w[t - 16];

    for (unsigned t = 0; t < 80; ++t) {
        uint64_t choice = g ^ (e & (f ^ g));
        uint64_t majority = (a & b) ^ (c & (a ^ b));
        uint64_t t1 = h + sha512_big1(e) + choice + fixed->constants[t] + w[t];
        uint64_t t2 = sha512_big0(a) + majority;
        h = g;
        g = f;
        f = e;
        e = d + t1;
        d = c;
        c = b;
        b = a;
        a = t1 + t2;
    }

    digest[0] = prefix[0] + a;
    digest[1] = prefix[1] + b;
    digest[2] = prefix[2] + c;
    digest[3] = prefix[3] + d;
    digest[4] = prefix[4] + e;
    digest[5] = prefix[5] + f;
    digest[6] = prefix[6] + g;
    digest[7] = prefix[7] + h;
}

#endif
