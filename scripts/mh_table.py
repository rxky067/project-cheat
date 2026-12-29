#!/usr/bin/env python3
import struct, sys

TEXT_MAX = 0xb154000

def entry(f, off):
    f.seek(off)
    b = f.read(16)
    if len(b) < 16:
        return None
    return struct.unpack("<IIII", b)

def name_at(f, off):
    if not (0 < off < TEXT_MAX):
        return ""
    f.seek(off)
    b = f.read(200)
    end = 0
    while end + 1 < len(b):
        if b[end] == 0 and b[end+1] == 0:
            break
        end += 2
    try:
        return b[:end].decode("utf-16le", "replace")
    except Exception:
        return ""

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_table.py /path/ke/bin [center_hex]")
        return 1
    path = sys.argv[1]
    center = int(sys.argv[2], 0) if len(sys.argv) > 2 else 0xbc202b0
    with open(path, "rb") as f:
        # center may point to the name-offset field of an entry; align to 0x10
        base = center & ~0xf
        e = entry(f, base)
        if not e:
            print("cannot read entry at", hex(base))
            return 1
        print("center entry %#x: name=%#x flag=%#x id=%#x z=%#x" %
              (base, e[0], e[1], e[2], e[3]))
        print("  name:", name_at(f, e[0]))
        # walk backward
        start = base
        cur_id = e[2]
        for _ in range(200000):
            prev = start - 16
            pe = entry(f, prev)
            if not pe:
                break
            if pe[1] != e[1] or pe[2] != ((cur_id - 1) & 0xffffffff):
                break
            if not (0 < pe[0] < TEXT_MAX):
                break
            start = prev
            cur_id = pe[2]
        # walk forward
        end = base
        cur_id = e[2]
        for _ in range(200000):
            nxt = end + 16
            ne = entry(f, nxt)
            if not ne:
                break
            if ne[1] != e[1] or ne[2] != ((cur_id + 1) & 0xffffffff):
                break
            if not (0 < ne[0] < TEXT_MAX):
                break
            end = nxt
            cur_id = ne[2]
        se = entry(f, start)
        ee = entry(f, end)
        print("table start=%#x end=%#x count=%d id=%#x..%#x" %
              (start, end + 16, (end - start) // 16 + 1, se[2], ee[2]))
        print("first entry name:", name_at(f, se[0]))
        print("last  entry name:", name_at(f, ee[0]))
        for label, off in (("BEFORE", start - 0x40), ("AFTER", end + 16)):
            print("--- %s %#x ---" % (label, off))
            f.seek(off)
            data = f.read(0x60)
            for i in range(0, len(data), 16):
                b = data[i:i+16]
                vals = struct.unpack_from("<IIII", b, 0) if len(b) == 16 else ()
                asc = "".join(chr(c) if 32 <= c < 127 else "." for c in b)
                print("%08x  %s  |%s|" % (off + i, " ".join("%08x" % v for v in vals), asc))
    return 0

if __name__ == "__main__":
    sys.exit(main())
