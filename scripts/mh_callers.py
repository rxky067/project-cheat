#!/usr/bin/env python3
import re, struct, sys

DEFAULT = [0x48f4438, 0x48f7ef8, 0x880dfc8]

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_callers.py /path/ke/bin [target_off1 ...]")
        return 1
    path = sys.argv[1]
    tgts = [int(a, 0) for a in sys.argv[2:]] or DEFAULT
    targets = {0x100000000 + t for t in tgts}
    calls = {t: [] for t in targets}
    # byte 3 of little-endian BL/B: 0x94-0x97 (BL), 0x14-0x17 (B)
    top_re = re.compile(b"[\x14-\x17\x94-\x97]")
    chunk_size = 16 * 1024 * 1024
    pos = 0
    with open(path, "rb") as f:
        while True:
            chunk = f.read(chunk_size)
            if not chunk:
                break
            # only 4-byte aligned relative to file offset 0
            over = len(chunk) % 4
            if over:
                chunk = chunk[:-over]
            if pos + len(chunk) > 0xb154000:
                chunk = chunk[:max(0, 0xb154000 - pos)]
                chunk = chunk[:len(chunk) - (len(chunk) % 4)]
            if not chunk:
                break
            top = chunk[3::4]
            for m in top_re.finditer(top):
                i = m.start() * 4
                ins = struct.unpack_from("<I", chunk, i)[0]
                op = ins & 0xFC000000
                if op not in (0x14000000, 0x94000000):
                    continue
                imm = ins & 0x03FFFFFF
                if imm & 0x02000000:
                    imm -= 0x04000000
                va = 0x100000000 + pos + i
                tgt = va + imm * 4
                if tgt in calls:
                    calls[tgt].append((pos + i, op == 0x94000000))
            pos += len(chunk)
            print("\rscanned %d MB" % (pos // (1024 * 1024)), end="", flush=True)
    print("\n")
    for t in targets:
        off = t - 0x100000000
        print("=== target off=%#x va=%#x callers=%d ===" % (off, t, len(calls[t])))
        for foff, isbl in calls[t][:40]:
            print("  %s code_file=%#x code_va=%#x" % ("BL" if isbl else "B ", foff, 0x100000000 + foff))
    return 0

if __name__ == "__main__":
    sys.exit(main())
