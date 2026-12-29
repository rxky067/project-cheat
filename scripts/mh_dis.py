#!/usr/bin/env python3
import sys

def main():
    if len(sys.argv) < 2:
        print("Pakai: python3 mh_dis.py /path/ke/bin [off1 off2 ...]")
        return 1
    path = sys.argv[1]
    offs = [int(a, 0) for a in sys.argv[2:]] or [0x68de2c8, 0x852d834, 0x853c1b8]
    try:
        from capstone import Cs, CS_ARCH_ARM64, CS_MODE_ARM
    except Exception as e:
        print("capstone belum ada:", e)
        return 2
    md = Cs(CS_ARCH_ARM64, CS_MODE_ARM)
    before = 0x60
    after = 0x100
    with open(path, "rb") as f:
        for off in offs:
            start = max(0, off - before)
            end = off + after
            f.seek(start)
            code = f.read(end - start)
            print("=== disasm around file=%#x va=%#x ===" % (off, 0x100000000 + off))
            for ins in md.disasm(code, 0x100000000 + start):
                mark = " <== HIT" if abs(ins.address - (0x100000000 + off)) <= 8 else ""
                print("%#x: %-8s %s%s" % (ins.address, ins.mnemonic, ins.op_str, mark))
    return 0

if __name__ == "__main__":
    sys.exit(main())
