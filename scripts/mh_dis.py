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
    before = 0x400
    after = 0x140
    max_ins = 260
    with open(path, "rb") as f:
        for off in offs:
            start = max(0, off - before)
            end = off + after
            f.seek(start)
            code = f.read(end - start)
            insns = list(md.disasm(code, 0x100000000 + start))
            hit_va = 0x100000000 + off
            # find hit index
            hi = 0
            for k, ins in enumerate(insns):
                if abs(ins.address - hit_va) <= 8:
                    hi = k
                    break
            # find last prologue before hit
            pi = max(0, hi - int(len(insns) * 0.8))
            for k in range(hi - 1, -1, -1):
                ins = insns[k]
                if ins.mnemonic in ("stp", "str") and "x29, x30" in ins.op_str:
                    pi = k
                    break
                if ins.mnemonic in ("stp", "sub") and "sp, sp" in ins.op_str and k < hi - 3:
                    pi = k
                    break
            print("=== disasm around file=%#x va=%#x (start=%#x) ===" % (off, hit_va, insns[pi].address if insns else 0))
            count = 0
            for ins in insns[pi:]:
                mark = " <== HIT" if abs(ins.address - hit_va) <= 8 else ""
                print("%#x: %-8s %s%s" % (ins.address, ins.mnemonic, ins.op_str, mark))
                count += 1
                if ins.mnemonic in ("ret", "br") and ins.address >= hit_va:
                    break
                if count >= max_ins:
                    print("... (dipotong)")
                    break
    return 0

if __name__ == "__main__":
    sys.exit(main())
