#!/usr/bin/env python3
"""Patch Android 17's NetBpfLoad (tethering APEX 370399999, Doze-off Infinity-X 4.2 A17 GSI) for kernel 4.19
without BPF JIT and without BTF VAR/DATASEC support. Every patch site is checked against the expected original
instruction first, so a different build is refused instead of being corrupted.

  1. BTF: when the kernel rejects an object's .BTF ("btf__load_into_kernel retry failed", 4.19 has no BTF_KIND_VAR),
     drop the BTF handle (mov x28, xzr) and continue at the success label. The loader then takes its existing
     no-BTF path and creates the maps without BTF type ids (btf:0).
  2. Same-device check: ElfObject() aborts if the .o is not on the same filesystem as the loader. Our patched copy
     lives on /system and is bind-mounted over /apex/com.android.tethering/bin/netbpfload -> NOP the branch.
  3. JIT: on API >= 36 a program that the kernel did not JIT is rejected (-EOPNOTSUPP). Without CONFIG_BPF_JIT
     programs run in the interpreter, which is what Android <= 15 accepted -> always take the 'accept' branch.

Usage: patch-netbpfload-a17.py <original netbpfload> <output>
Original sha256 3e4a1944843f04be37818ad2a20ae3a470c423c741dcba1722ad3a24ee55fd47
Patched  sha256 printed at the end.
"""
import hashlib, struct, sys

src, dst = sys.argv[1], sys.argv[2]
d = bytearray(open(src, 'rb').read())
w = lambda a: struct.unpack_from('<I', d, a)[0]
b = lambda frm, to: 0x14000000 | (((to - frm) // 4) & 0x3ffffff)            # b <to>
bcond = lambda frm, to, c: 0x54000000 | ((((to - frm) // 4) & 0x7ffff) << 5) | c
MOV_W19_W0, MOV_X28_XZR, NOP = 0x2A0003F3, 0xAA1F03FC, 0xD503201F
patches = [
    (0xc8f4, MOV_W19_W0, MOV_X28_XZR),                       # first BTF load failed (errno != EINVAL)
    (0xc91c, MOV_W19_W0, MOV_X28_XZR),                       # BTF retry failed
    (0xc938, b(0xc938, 0xb694), b(0xc938, 0xabcc)),          # -> continue instead of failing the object
    (0x9868, bcond(0x9868, 0x9ca8, 0x1), NOP),               # b.ne abort (st_dev mismatch)
    (0x102a8, bcond(0x102a8, 0x103b4, 0xb), b(0x102a8, 0x103b4)),  # b.lt -> b: accept non-JIT programs
]
for addr, old, new in patches:
    if w(addr) != old:
        sys.exit(f'unexpected instruction at {addr:#x}: {w(addr):#010x} (expected {old:#010x}); wrong netbpfload build?')
    struct.pack_into('<I', d, addr, new)
open(dst, 'wb').write(d)
print('patched', dst, hashlib.sha256(d).hexdigest())
