#!/usr/bin/env python3
import sys

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_dump.py /path/ke/bin [offset_hex] [len_hex]")
        return 1
    path = sys.argv[1]
    off = int(sys.argv[2], 0) if len(sys.argv) > 2 else 0xbc20240
    length = int(sys.argv[3], 0) if len(sys.argv) > 3 else 0x100
    with open(path, "rb") as f:
        f.seek(off)
        data = f.read(length)
    print("dump off=%#x len=%#x" % (off, len(data)))
    for i in range(0, len(data), 16):
        b = data[i:i+16]
        hexs = " ".join("%02x" % c for c in b)
        asc = "".join(chr(c) if 32 <= c < 127 else "." for c in b)
        u32s = []
        for j in range(0, len(b), 4):
            if j + 4 <= len(b):
                u32s.append("%08x" % int.from_bytes(b[j:j+4], "little"))
        print("%08x  %-47s  %-16s  |%s|" % (off + i, hexs, " ".join(u32s), asc))
    return 0

if __name__ == "__main__":
    sys.exit(main())
