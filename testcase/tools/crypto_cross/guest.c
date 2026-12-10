/* Runs real native entry points in freestanding QEMU guests.
 * Heap and sleep below model one synchronous request; no board timings. */
#include "luat_base.h"
#include "vectors.h"
#include "luat_crypto_arch.h"

#if !defined(EXPECT_MODEXP) || !defined(EXPECT_SHA512)
#error Run via run.py to select an architecture backend.
#endif

typedef int (*modexp_fn)(const uint8_t *, size_t, const uint8_t *, size_t,
                         const uint8_t *, size_t, uint8_t *);
typedef int (*pbkdf2_fn)(const uint8_t *, size_t, const uint8_t *, size_t,
                         uint32_t, uint8_t *, size_t);
#define DECLARE(prefix) \
  extern int prefix##modexp(const uint8_t *,size_t,const uint8_t *,size_t, \
                            const uint8_t *,size_t,uint8_t *); \
  extern int prefix##pbkdf2_sha512(const uint8_t *,size_t,const uint8_t *, \
                                   size_t,uint32_t,uint8_t *,size_t)
DECLARE(luat_crypto_);
DECLARE(ref_);

#if defined(__riscv) && __riscv_xlen == 64
/* Some multilib installations provide RV64 code generation but only an RV32
 * libgcc. SHA-512's endian conversion can lower to this compiler helper. */
uint64_t __bswapdi2(uint64_t value) {
    uint64_t result = 0;
    for (unsigned i = 0; i < 8; ++i) {
        result = (result << 8) | (value & 255u);
        value >>= 8;
    }
    return result;
}
#endif

void *memcpy(void *d, const void *s, size_t n) {
    uint8_t *a=d; const uint8_t *b=s;
    while(n--) *a++=*b++;
    return d;
}
void *memset(void *d, int c, size_t n) {
    uint8_t *a=d;
    while(n--) *a++=(uint8_t)c;
    return d;
}
static int same(const uint8_t *a, const uint8_t *b, size_t n) {
    while(n--) if(*a++ != *b++) return 0;
    return 1;
}
#ifdef __arm__
void __aeabi_memcpy(void *d,const void *s,size_t n){memcpy(d,s,n);}
void __aeabi_memcpy4(void *d,const void *s,size_t n){memcpy(d,s,n);}
void __aeabi_memcpy8(void *d,const void *s,size_t n){memcpy(d,s,n);}
void __aeabi_memclr(void *d,size_t n){memset(d,0,n);}
void __aeabi_memclr4(void *d,size_t n){memset(d,0,n);}
void __aeabi_memclr8(void *d,size_t n){memset(d,0,n);}
#endif
static uintptr_t host_call(uintptr_t op, uintptr_t value) {
#if defined(__arm__)
    register uintptr_t arg0 __asm__("r0")=op, arg1 __asm__("r1")=value;
#ifdef __thumb__
    __asm__ volatile("bkpt 0xab" : "+r"(arg0) : "r"(arg1) : "memory");
#else
    __asm__ volatile("svc 0x123456" : "+r"(arg0) : "r"(arg1) : "memory");
#endif
#elif defined(__aarch64__)
    register uintptr_t arg0 __asm__("x0")=op, arg1 __asm__("x1")=value;
    __asm__ volatile("hlt 0xf000" : "+r"(arg0) : "r"(arg1) : "memory");
#else
    register uintptr_t arg0 __asm__("a0")=op, arg1 __asm__("a1")=value;
    __asm__ volatile(".balign 4\n\t.option push\n\t.option norvc\n\t"
                     "slli zero,zero,31\n\tebreak\n\tsrai zero,zero,7\n\t.option pop"
                     : "+r"(arg0) : "r"(arg1) : "memory");
#endif
    return arg0;
}
static void finish(const char *msg, unsigned status) {
    uintptr_t args[2]={0x20026,status};
    host_call(4,(uintptr_t)msg);
    host_call(0x20,(uintptr_t)args);
    for(;;) {}
}
static uint64_t arena[8192];
static int occupied;
void *luat_heap_zalloc(size_t n) {
    if(occupied || n>sizeof(arena)) return NULL;
    occupied=1; return memset(arena,0,n);
}
void luat_heap_free(void *p) {
    if(p!=arena||!occupied) finish("allocator mismatch\n",1);
    occupied=0;
}
void luat_rtos_task_sleep(uint32_t ms) {(void)ms;}
void mbedtls_platform_zeroize(void *p,size_t n) {
    volatile uint8_t *b=p;
    while(n--) *b++=0;
}
void guest_main(void) {
    static uint8_t out[512];
    modexp_fn modexp[2]={luat_crypto_modexp,ref_modexp};
    pbkdf2_fn pbkdf2[2]={luat_crypto_pbkdf2_sha512,ref_pbkdf2_sha512};
    for (unsigned impl=0;impl<2;impl++) {
        for (size_t i=0;i<sizeof(mod_cases)/sizeof(*mod_cases);i++) {
            const struct mod_case *v=&mod_cases[i];
            memset(out,0xaa,v->mlen);
            if(modexp[impl](v->b,v->blen,v->e,v->elen,v->m,v->mlen,out) ||
               !same(out,v->want,v->mlen) || occupied)
                finish(impl?"modexp reference failed\n":"modexp native failed\n",1);
        }
        for (size_t i=0;i<sizeof(kdf_cases)/sizeof(*kdf_cases);i++) {
            const struct kdf_case *v=&kdf_cases[i];
            memset(out,0xaa,v->olen);
            if(pbkdf2[impl](v->p,v->plen,v->s,v->slen,v->count,out,v->olen) ||
               !same(out,v->want,v->olen))
                finish(impl?"pbkdf2 reference failed\n":"pbkdf2 native failed\n",1);
        }
    }
    finish("NATIVE_AND_C_PASS\n",0);
}
