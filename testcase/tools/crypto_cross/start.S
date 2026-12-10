/* Freestanding QEMU entry. The emulator loads all ELF segments, including BSS. */
#if defined(__arm__)
.syntax unified
#if defined(__ARM_ARCH_PROFILE) && __ARM_ARCH_PROFILE == 'M'
.section .vectors,"a",%progbits
.word __stack_top, _start
.thumb
#else
.arm
#endif
#endif
.section .text.start,"ax"
.global _start
#if defined(__thumb__)
.thumb_func
#endif
_start:
#if defined(__arm__)
    ldr sp, =__stack_top
    bl guest_main
#elif defined(__aarch64__)
    ldr x0, =__stack_top
    mov sp, x0
    bl guest_main
#elif defined(__riscv)
    la sp, __stack_top
    call guest_main
#endif
#ifdef __riscv
1:  j 1b
#else
1:  b 1b
#endif
