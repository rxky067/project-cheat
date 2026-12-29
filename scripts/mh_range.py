#!/usr/bin/env python3
import sys

def main():
    if len(sys.argv) < 4:
        print("Pakai: python3 mh_range.py /path/ke/bin start_off length_hex")
        return 1
    path = sys.argv[1]
    start = int(sys.argv[2], 0)
    length = int(sys.argv[3], 0)
    try:
        from capstone import Cs, CS_ARCH_ARM64, CS_MODE_ARM
    except Exception as e:
        print("capstone belum ada:", e)
        return 2
    md = Cs(CS_ARCH_ARM64, CS_MODE_ARM)
    with open(path, "rb") as f:
        f.seek(start)
        code = f.read(length)
    for ins in md.disasm(code, 0x100000000 + start):
        print("%#x: %-8s %s" % (ins.address, ins.mnemonic, ins.op_str))
    return 0

if __name__ == "__main__":
    sys.exit(main())
