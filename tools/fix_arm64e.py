#!/usr/bin/env python3
"""Mark arm64e slices as the current pointer-auth ABI (CPU_SUBTYPE_PTRAUTH_ABI, version 0).
The open-source Apple clang emits modern ptrauth code but leaves the ABI flag unset, which
iOS 14+ dyld rejects ("incompatible architecture")."""
import struct, sys
FAT_MAGIC, FAT_CIGAM = 0xcafebabe, 0xbebafeca
MH_MAGIC_64 = 0xfeedfacf
CPU_ARM64 = 0x0100000c
ARM64E = 2
NEW = 0x80000000 | ARM64E

def patch_thin(buf, off):
    magic, cputype, subtype = struct.unpack_from('<III', buf, off)
    assert magic == MH_MAGIC_64, hex(magic)
    if cputype == CPU_ARM64 and (subtype & 0xff) == ARM64E:
        struct.pack_into('<I', buf, off + 8, NEW)
        return True
    return False

def main(path):
    buf = bytearray(open(path, 'rb').read())
    patched = 0
    if struct.unpack_from('>I', buf, 0)[0] == FAT_MAGIC:
        n = struct.unpack_from('>I', buf, 4)[0]
        for i in range(n):
            base = 8 + i * 20
            cputype, subtype, offset, size, align = struct.unpack_from('>iIIII', buf, base)
            if cputype == CPU_ARM64 and (subtype & 0xff) == ARM64E:
                struct.pack_into('>I', buf, base + 4, NEW)
                patched += patch_thin(buf, offset)
    else:
        patched += patch_thin(buf, 0)
    open(path, 'wb').write(buf)
    print(f'{path}: patched {patched} arm64e slice(s)')
    if not patched:
        sys.exit(1)

for p in sys.argv[1:]:
    main(p)
