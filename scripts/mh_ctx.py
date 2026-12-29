#!/usr/bin/env python3
import sys

def show(path, start, length):
    with open(path, "rb") as f:
        f.seek(start)
        data = f.read(length)
    base = start
    # UTF-16LE printable strings
    i = 0
    n = len(data)
    while i + 4 <= n:
        # align to even relative to file? strings are 2-byte aligned
        if base + i < 0:
            i += 1
            continue
        j = i
        chars = []
        while j + 1 < n:
            c = data[j] | (data[j+1] << 8)
            if 0x20 <= c < 0x7f:
                chars.append(chr(c))
                j += 2
            else:
                break
        if len(chars) >= 4:
            print("U %08x %s" % (base + i, "".join(chars)[:200]))
            i = j
        else:
            i += 2
    # ASCII strings (skip ones that are just every-other-byte of UTF16)
    i = 0
    while i < n:
        j = i
        chars = []
        while j < n and 0x20 <= data[j] < 0x7f:
            chars.append(chr(data[j]))
            j += 1
        if len(chars) >= 4:
            s = "".join(chars)
            # avoid duplicate of utf16 by checking nulls pattern
            if not (j + 0 < n and j - i >= 4):
                pass
            print("A %08x %s" % (base + i, s[:200]))
            i = j
        else:
            i += 1

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_ctx.py /path/ke/bin [offset_hex] [before_hex] [after_hex]")
        return 1
    path = sys.argv[1]
    off = int(sys.argv[2], 0) if len(sys.argv) > 2 else 0xab40e50
    before = int(sys.argv[3], 0) if len(sys.argv) > 3 else 0x400
    after = int(sys.argv[4], 0) if len(sys.argv) > 4 else 0x400
    show(path, off - before, before + after)
    return 0

if __name__ == "__main__":
    sys.exit(main())
