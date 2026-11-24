#!/usr/bin/env python3
"""Turn a raw dump of the first 34 eMMC sectors (MBR + GPT header + entries) into a list of
regions that cover the WHOLE disk with no gaps or overlaps:
    00_head  (sector 0 .. first partition start-1)
    NN_name  (every partition, in LBA order; gaps between them become gapNN regions)
    99_tail  (after the last partition .. total-1, holds the backup GPT)
Output: one line per region, TAB separated: <label> <start_lba> <sector_count>
Read-only helper; never touches the device.
Usage: gpt_regions.py gpt_head.bin TOTAL_SECTORS
"""
import struct, sys, zlib

SECTOR = 512

def main():
    path, total = sys.argv[1], int(sys.argv[2])
    data = open(path, 'rb').read()
    hdr = data[SECTOR:2 * SECTOR]
    if hdr[:8] != b'EFI PART':
        sys.exit('no GPT signature at LBA 1')
    hsize = struct.unpack_from('<I', hdr, 12)[0]
    hcrc = struct.unpack_from('<I', hdr, 16)[0]
    h = bytearray(hdr[:hsize]); h[16:20] = b'\0\0\0\0'
    if zlib.crc32(h) & 0xffffffff != hcrc:
        sys.exit('GPT header CRC mismatch')
    alt_lba, first_use, last_use = struct.unpack_from('<QQQ', hdr, 32)
    ent_lba, n_ent, ent_size, ent_crc = struct.unpack_from('<QIII', hdr, 72)
    ents = data[ent_lba * SECTOR: ent_lba * SECTOR + n_ent * ent_size]
    if len(ents) != n_ent * ent_size:
        sys.exit('entry array not fully contained in dump; read more sectors')
    if zlib.crc32(ents) & 0xffffffff != ent_crc:
        sys.exit('GPT entry array CRC mismatch')
    if alt_lba != total - 1:
        sys.exit(f'backup GPT header LBA {alt_lba} != total-1 ({total - 1})')

    parts = []
    for i in range(n_ent):
        e = ents[i * ent_size:(i + 1) * ent_size]
        if e[:16] == b'\0' * 16:
            continue
        first, last = struct.unpack_from('<QQ', e, 32)
        name = e[56:128].decode('utf-16-le').rstrip('\0')
        parts.append((first, last, name))
    parts.sort()

    regions, pos, n = [], 0, 1
    regions.append(['00_head', 0, parts[0][0]])
    pos = parts[0][0]
    for first, last, name in parts:
        if first < pos:
            sys.exit(f'overlap at {name}')
        if first > pos:
            regions.append([f'gap{n:02d}', pos, first - pos])
        safe = ''.join(c if c.isalnum() or c in '_-' else '_' for c in name)
        regions.append([f'{n:02d}_{safe}', first, last - first + 1])
        pos, n = last + 1, n + 1
    regions.append(['99_tail', pos, total - pos])

    # final self-check: contiguous and complete
    p = 0
    for label, s, c in regions:
        assert s == p and c > 0, (label, s, c, p)
        p = s + c
    assert p == total
    for label, s, c in regions:
        print(f'{label}\t{s}\t{c}')

if __name__ == '__main__':
    main()
