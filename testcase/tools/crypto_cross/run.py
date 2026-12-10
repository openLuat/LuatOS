"""Cross-compile the production crypto sources and run them on QEMU system emulators.

Example: python testcase/tools/crypto_cross/run.py --arch m3 --compiler gcc
Set ARM_GCC, AARCH64_GCC, RISCV_GCC, CLANG or QEMU_DIR for non-PATH tools.
Outputs are isolated under build/crypto-cross. No SDK or physical board is used.
"""
import argparse
import hashlib
import os
from pathlib import Path
import random
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
CRYPTO = ROOT / "components/crypto"
TLS = ROOT / "components/mbedtls"

# name: (ELF architecture, QEMU machine, CPU, load address)
TARGETS = {
    "m3": ("arm", "mps2-an385", "cortex-m3", 0),
    "m4": ("arm", "mps2-an386", "cortex-m4", 0),
    "m7": ("arm", "mps2-an500", "cortex-m7", 0),
    "m33": ("arm", "mps2-an505", "cortex-m33", 0x10000000),
    "a32": ("arm", "virt", "cortex-a15", 0x40200000),
    "r32": ("arm", "mps3-an536", "cortex-r52", 0x10000000),
    "a64": ("aarch64", "virt", "cortex-a53", 0x40200000),
    "rv32": ("riscv32", "virt", "rv32", 0x80010000),
    "rv64": ("riscv64", "virt", "rv64", 0x80010000),
}

def executable(env, default):
    name = os.environ.get(env, default)
    found = shutil.which(name)
    if not found:
        raise RuntimeError(f"Missing {name}. Set {env} to its executable.")
    return found

def generate_vectors(path, large_kdf):
    lines = [
        "struct mod_case { const uint8_t *b,*e,*m,*want; size_t blen,elen,mlen; };",
        "struct kdf_case { const uint8_t *p,*s,*want; size_t plen,slen,count,olen; };",
    ]
    def array(name, data):
        lines.append(f"static const uint8_t {name}[] = {{" +
                     (",".join(map(str, data)) or "0") + "};")
        return name
    rng = random.Random(0x534841)
    mods = [(b"\x05",b"\x03",b"\0\x0f"),(b"\x32",b"\0",b"\x01")]
    for size in (7, 16, 31, 32, 33, 96, 256, 512):
        m = bytearray(rng.randbytes(size))
        m[0] |= 0x80
        m[-1] |= 1
        b = rng.randbytes(size + (size < 256))
        e = rng.randbytes(12)
        if size == 256:
            e = rng.randbytes(256)
            mods.append((b,b"\0"+e,bytes(m)))
            e = b"\x01"+e
        mods.append((b,e,bytes(m)))
    rows=[]
    for i,(b,e,m) in enumerate(mods):
        integers = [int.from_bytes(x,"big") for x in (b,e,m)]
        result = pow(*integers).to_bytes(len(m),"big")
        names = [array(f"mod{i}_{s}",d) for s,d in zip("bemw",(b,e,m,result))]
        rows.append("{"+",".join(names+[str(len(x)) for x in (b,e,m)])+"}")
    lines.append("static const struct mod_case mod_cases[] = {"+",".join(rows)+"};")
    rows=[]
    cases=[(b"",b"",1,1),(b"p"*129,b"\0salt",2,65),(rng.randbytes(32),rng.randbytes(32),257,64)]
    if large_kdf:
        cases.append((b"P\0"*16,b"\0S"*16,100000,64))
    for i,(p,s,c,n) in enumerate(cases):
        result = hashlib.pbkdf2_hmac("sha512",p,s,c,n)
        names=[array(f"kdf{i}_{tag}",x) for tag,x in zip("psw",(p,s,result))]
        rows.append("{"+",".join(names+[str(v) for v in (len(p),len(s),c,n)])+"}")
    lines.append("static const struct kdf_case kdf_cases[] = {"+",".join(rows)+"};")
    path.write_text("\n".join(lines)+"\n")

def prepare(dst, base, large_kdf):
    headers = {
        "stdlib.h": "#include <stddef.h>",
        "string.h": "#include <stddef.h>\nvoid *memset(void *,int,size_t);\nvoid *memcpy(void *,const void *,size_t);",
        "luat_base.h": "#include <stdint.h>\n#include <stddef.h>\n#include <string.h>",
        "luat_malloc.h": "#include <stddef.h>\nvoid *luat_heap_zalloc(size_t);\nvoid luat_heap_free(void *);",
        "luat_rtos.h": "#include <stdint.h>\nvoid luat_rtos_task_sleep(uint32_t);",
        "test_mbedtls.h": "#define MBEDTLS_SHA512_C\n#define MBEDTLS_PLATFORM_NO_STD_FUNCTIONS",
    }
    for name, data in headers.items():
        (dst/name).write_text(data+"\n")
    generate_vectors(dst/"vectors.h",large_kdf)
    (dst/"guest.ld").write_text(f"""ENTRY(_start)
PHDRS {{ code PT_LOAD FLAGS(5); ram PT_LOAD FLAGS(6); }}
SECTIONS {{
  . = {base};
  .text : {{ KEEP(*(.vectors)) KEEP(*(.text.start)) *(.text*) *(.rodata*) }} :code
  . = ALIGN(4096);
  .data : {{ *(.data*) *(.sdata*) }} :ram
  .bss (NOLOAD) : {{ *(.bss*) *(.sbss*) *(COMMON) }}
  . = ALIGN(16); __stack_top = . + 32768;
  /DISCARD/ : {{ *(.ARM.exidx*) *(.eh_frame*) *(.comment*) }}
}}""")

def run_one(arch, family, out, large_kdf):
    isa, machine, cpu, base = TARGETS[arch]
    dst=out/f"{arch}-{family}"
    dst.mkdir(exist_ok=True,parents=True)
    prepare(dst,base,large_kdf)
    emulator="qemu-system-"+isa
    qemu=shutil.which(str(Path(os.environ["QEMU_DIR"])/emulator)) if "QEMU_DIR" in os.environ else shutil.which(emulator)
    if not qemu:
        raise RuntimeError(f"Missing {emulator}. Set QEMU_DIR.")
    rv=isa.startswith("riscv")
    if family=="clang":
        cc=executable("CLANG","clang")
        triple="arm-none-eabi" if isa=="arm" else isa+"-none-elf"
        flags=["--target="+triple]
        link=["-fuse-ld=lld"]
    else:
        if rv: cc=executable("RISCV_GCC","riscv64-unknown-elf-gcc")
        elif isa=="arm": cc=executable("ARM_GCC","arm-none-eabi-gcc")
        else: cc=executable("AARCH64_GCC","aarch64-none-elf-gcc")
        flags=[]
        link=[]
    if rv:
        flags+=["-march="+cpu+"im", "-mabi="+("ilp32" if isa=="riscv32" else "lp64"),
                "-mcmodel=medany","-mno-relax","-msmall-data-limit=0"]
    else:
        flags+=["-mcpu="+cpu]
        if isa=="arm":
            flags+=["-mthumb" if arch.startswith("m") else "-marm","-mfloat-abi=soft","-mno-unaligned-access"]
        else:
            flags+=["-mgeneral-regs-only","-mstrict-align"]
    backend={"arm":"ARM32","aarch64":"AARCH64","riscv32":"RV32","riscv64":"RV64"}[isa]
    metadata=[cc,*flags,"--version"]
    print(f"{arch}/{family}: {subprocess.check_output(metadata,text=True).splitlines()[0]}",flush=True)
    opts=[*flags,"-O2","-g","-ffreestanding","-fno-builtin","-fno-stack-protector",
          "-fno-unwind-tables","-fno-asynchronous-unwind-tables","-ffunction-sections","-fdata-sections",
          "-I"+str(dst),"-I"+str(CRYPTO),"-I"+str(TLS/"include"),'-DMBEDTLS_CONFIG_FILE="test_mbedtls.h"',
          "-DLUAT_USE_CRYPTO_ASYNC","-D__ASSERT_MSG=0"]
    objects=[]
    def compile_file(src, obj, extra=()):
        path=dst/obj
        subprocess.run([cc,*opts,*extra,"-c",str(src),"-o",str(path)],check=True)
        objects.append(str(path))
    # Assert actual dispatch macros using a dedicated preprocessor unit.
    for reference in (False, True):
        macros=subprocess.check_output([cc,*opts,*(["-DLUAT_CRYPTO_FORCE_C"] if reference else []),
                                        "-dM","-E","-include","luat_crypto_arch.h","-x","c","-"],input="",text=True)
        for op in ("MODEXP","SHA512"):
            selected=f"#define LUAT_CRYPTO_{op}_{backend} " in macros
            if selected==reference:
                raise RuntimeError(f"{arch}: wrong dispatch for {op}, reference={reference}")
        for stem in ("modexp","pbkdf2"):
            extra=(["-DLUAT_CRYPTO_FORCE_C","-Dluat_crypto_modexp=ref_modexp",
                    "-Dluat_crypto_pbkdf2_sha512=ref_pbkdf2_sha512"] if reference else [])
            compile_file(CRYPTO/f"luat_crypto_{stem}.c",("ref_" if reference else "")+stem+".o",extra)
    compile_file(TLS/"library/sha512.c","sha512.o")
    compile_file(HERE/"guest.c","guest.o",["-DEXPECT_MODEXP","-DEXPECT_SHA512"])
    compile_file(HERE/"start.S","start.o")
    elf=dst/"guest.elf"
    subprocess.run([cc,*flags,*link,"-nostdlib","-Wl,--gc-sections","-Wl,-T,"+str(dst/"guest.ld"),
                    *objects,*(["-lgcc"] if family=="gcc" else []),"-o",str(elf)],check=True)
    cmd=[qemu,"-M",machine,"-nographic","-monitor","none","-serial","none",
         "-semihosting-config","enable=on,target=native"]
    if rv: cmd+=["-bios","none"]
    if arch=="r32" or machine=="virt": cmd+=["-m","64M"]
    if arch.startswith("m"): cmd+=["-kernel",str(elf)]
    else: cmd+=["-cpu",cpu,"-device",f"loader,file={elf},cpu-num=0"]
    p=subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=300,text=True,errors="replace")
    (dst/"qemu.log").write_text(p.stdout)
    if p.returncode or "NATIVE_AND_C_PASS" not in p.stdout:
        raise RuntimeError(p.stdout[-3500:])
    print(f"PASS {arch}/{family}: native and forced-C match Python",flush=True)

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--arch",nargs="+",choices=TARGETS,default=list(TARGETS))
    ap.add_argument("--compiler",nargs="+",choices=("gcc","clang"),default=["gcc","clang"])
    ap.add_argument("--out",type=Path,default=ROOT/"build/crypto-cross")
    ap.add_argument("--full-pbkdf2",action="store_true")
    args=ap.parse_args()
    for arch in args.arch:
        for family in args.compiler:
            run_one(arch,family,args.out.resolve(),args.full_pbkdf2)

if __name__=="__main__":
    main()
